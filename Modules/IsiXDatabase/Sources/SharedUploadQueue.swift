//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Synchronization

/// A file a client of a shared database sends to its server.
public struct SharedUpload: Sendable, Equatable {
    /// Where the file is.
    public var path: String
    /// Where the file was when it was sent first, which is how what waits for it names it.
    public internal(set) var origin: String
    /// Whether the viewer made it.
    public let generatedByViewer: Bool
    /// How many images it has in the index here, one per frame.
    public let images: Int
    /// How many times the server answered that it filed fewer images than the
    /// request had: a server that cannot save its index, or that takes no such
    /// file.
    public internal(set) var refusals = 0
    /// Whether the file goes with the database, whose temporary folder it is
    /// in: it is copied when it has to wait.
    public let isTemporary: Bool
    /// The name of a file that is not DICOM, which the server reads it by; nil
    /// for a DICOM file, which says what it is.
    public let name: ImportedFileOrigin?
    /// What is written down of it, once it waits on disk.
    var record: URL?
    /// What a file the person has elsewhere was when it began to wait.
    var state: FileState?

    /// The size of a file and when it last changed.
    struct FileState: Sendable, Equatable, Codable {
        var size: Int
        var changed: Date

        init?(ofFileAt path: String) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path), let size = attributes[.size] as? Int,
                  let changed = attributes[.modificationDate] as? Date else { return nil }
            (self.size, self.changed) = (size, changed)
        }
    }

    public init(path: String, generatedByViewer: Bool, images: Int = 1, isTemporary: Bool = false, name: ImportedFileOrigin? = nil) {
        self.path = path
        self.origin = path
        self.generatedByViewer = generatedByViewer
        self.images = max(images, 1)
        self.isTemporary = isTemporary
        self.name = name
    }

    /// The name to send with the file at `path`, which is not DICOM:
    /// the one it arrived with, unless that says another format.
    public static func name(ofFileAt path: String) -> ImportedFileOrigin {
        func format(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }
        guard let written = ImportedFileOrigin.written(at: path), format(written.name) == format(path) else { return ImportedFileOrigin(inPlace: path) }
        return written
    }

    /// Whether the file is still there, as it was when it began to wait: another
    /// one may have come to its path since, on a disk mounted there for one.
    public var isStillThere: Bool {
        guard let state else { return FileManager.default.fileExists(atPath: path) }
        return FileState(ofFileAt: path) == state
    }
}

/// How far an upload went.
public struct SharedUploadTally: Sendable {
    /// How many images each file has; one for a file it says nothing of.
    private let images: [Int]
    /// The files of the requests the server answered are the first of the upload.
    private var next = 0
    /// The places of the files the server said it filed.
    public private(set) var confirmed = IndexSet()
    /// The places of the files of a request the server answered with fewer
    /// images than it had: there is no telling which file it did not take.
    public private(set) var refused = IndexSet()
    /// How many files, among those of the requests it answered, the server said
    /// that it did not file.
    public private(set) var unfiled = 0

    /// How many files are of the requests the server answered.
    public var answered: Int { next }

    public init(images: [Int] = []) { self.images = images }

    /// The server answered a request of the next `files` files with a number
    /// for each image it filed. `filedFiles` is how many files those are of,
    /// when the numbers say it.
    public mutating func answered(files: Int, filed: Int, filedFiles: Int? = nil) {
        unfiled += max(0, files - (filedFiles ?? files))
        let places = next ..< next + files
        next = places.upperBound
        if filed >= places.reduce(0, { $0 + ($1 < images.count ? images[$1] : 1) }) {
            confirmed.insert(integersIn: places)
        } else {
            refused.insert(integersIn: places)
        }
    }
}

/// The files a client of a shared database could not send: they wait for the
/// next update of the index, which sends them again. A server that gives no
/// answer is asked again at every update; one that answers and does not file a
/// file is sent it `attempts` times in all, or a server that never takes it
/// would be sent it for ever.
///
/// They wait on disk, in the folder of the server, until the server has them.
/// The queue of a server is one for every database opened of it, and lives as
/// long as the application: a sending that outlives its database keeps what
/// fails for the next one.
public final class SharedUploadQueue: Sendable {
    /// How many times a file the server answers it did not file is sent.
    public static let attempts = 3

    /// What the person is to be told after a sending.
    public enum Notice: Sendable, Equatable {
        /// Files did not arrive, and are sent again.
        case sentAgain
        /// The server does not take a file, which is not sent again.
        case notTaken
    }

    private struct State {
        var waiting: [SharedUpload] = []
        /// The files the server did not take, which are kept and not sent.
        var notTaken: [SharedUpload] = []
        /// How many sendings under way have a file, by where it was when it was
        /// sent first.
        var sending: [String: Int] = [:]
        /// Whether the person knows that files wait.
        var told = false
    }

    private let state: Mutex<State>
    private let folder: SharedUploadsFolder?

    private static let ofServers = Mutex<[URL: SharedUploadQueue]>([:])

    /// The queue of the server at `address` and `port`, for a database that
    /// opens: with what an earlier one, or an earlier run, left there. What the
    /// server did not take is sent to it once more.
    public static func opened(address: String?, port: Int, root: URL = SharedUploadsFolder.root) -> SharedUploadQueue {
        guard let address, !address.isEmpty else { return SharedUploadQueue(folder: nil) }
        let folder = SharedUploadsFolder(root: root, address: address, port: port)
        let queue = ofServers.withLock { queues in
            if let queue = queues[folder.folder] { return queue }
            let queue = SharedUploadQueue(folder: folder)
            queues[folder.folder] = queue
            return queue
        }
        queue.state.withLock { state in
            state.waiting += state.notTaken
            state.notTaken = []
            state.told = false
        }
        return queue
    }

    /// Without a folder, what waits is known only as long as the queue lives.
    init(folder: SharedUploadsFolder?) {
        self.folder = folder
        state = Mutex(State(waiting: folder?.uploads() ?? []))
    }

    /// Where what else waits for the server is written down; nil without a folder.
    public var directory: URL? { folder?.folder }

    /// The files that wait or that the server did not take, by where each was
    /// when it was sent first.
    public var origins: Set<String> {
        state.withLock { Set(($0.waiting + $0.notTaken).map(\.origin)) }
    }

    /// A sending of `uploads` begins. Its files are pending until it ended, after
    /// what it did not deliver was kept.
    public func began(_ uploads: [SharedUpload]) {
        state.withLock { state in uploads.forEach { state.sending[$0.origin, default: 0] += 1 } }
    }

    /// The sending of `uploads` ended.
    public func ended(_ uploads: [SharedUpload]) {
        state.withLock { state in
            for upload in uploads {
                let left = (state.sending[upload.origin] ?? 1) - 1
                state.sending[upload.origin] = left > 0 ? left : nil
            }
        }
    }

    /// Whether what the file at `path` has may be nowhere else: it is being
    /// sent, waits, or the server did not take it. The server's version of it, if
    /// it has one, is an earlier one.
    public func isPending(fileAt path: String) -> Bool {
        state.withLock { state in
            state.sending[path] != nil || state.waiting.contains { $0.origin == path } || state.notTaken.contains { $0.origin == path }
        }
    }

    /// Files of one sending that the server does not have, after it: those that
    /// got no answer, and those that got one without them.
    public func keep(unanswered: [SharedUpload], refused: [SharedUpload]) -> Notice? {
        // One that cannot be written down waits where it is.
        let unanswered = unanswered.map { folder?.keep($0) ?? $0 }
        let refused = refused.map { upload in
            var upload = upload
            upload.refusals += 1
            return folder?.keep(upload) ?? upload
        }
        return state.withLock { state in
            let given = refused.filter { $0.refusals >= Self.attempts }
            let again = unanswered + refused.filter { $0.refusals < Self.attempts }
            state.notTaken += given
            state.waiting += again
            if !given.isEmpty, state.waiting.isEmpty { state.told = false }
            // The person knows of one that was not taken before this opening.
            if given.contains(where: { $0.refusals == Self.attempts }) { return .notTaken }
            guard !again.isEmpty, !state.told else { return nil }
            state.told = true
            return .sentAgain
        }
    }

    /// The files that wait, which no longer do: an attempt keeps again what
    /// fails, and two attempts never send the same file. What is on disk stays
    /// there until `forget`.
    public func takeAll() -> [SharedUpload] {
        state.withLock { state in
            defer { state.waiting = [] }
            return state.waiting
        }
    }

    /// Files the server has now, or that are gone from where they were.
    public func forget(_ uploads: [SharedUpload]) {
        uploads.forEach(SharedUploadsFolder.remove)
    }

    /// A sending arrived whole: with nothing waiting, the next failure is told.
    public func arrived() {
        state.withLock { state in
            if state.waiting.isEmpty { state.told = false }
        }
    }
}
