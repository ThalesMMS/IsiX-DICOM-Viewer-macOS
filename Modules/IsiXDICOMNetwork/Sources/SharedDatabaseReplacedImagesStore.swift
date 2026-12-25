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

/// The queue of the images replaced in one server's studies
/// (`SharedDatabaseReplacedImagesQueue`), kept on disk beside the files that
/// wait for the server: both outlive the database, which is let go of when the
/// server leaves the network, and the application. The files alone, sent at the
/// next opening, left the images in the two studies.
public final class SharedDatabaseReplacedImagesStore: Sendable {
    public typealias Queue = SharedDatabaseReplacedImagesQueue

    private struct State {
        var queue = Queue()
        /// The images of requests that are on their way.
        var asked: [Queue.Image] = []
        /// What is on disk.
        var written = Queue()
    }

    private let state: Mutex<State>
    private let file: URL?

    private static let ofServers = Mutex<[URL: SharedDatabaseReplacedImagesStore]>([:])

    /// The store of the server whose files wait in `directory`, one for every
    /// database opened of it. `waiting` are the files that wait there, by where
    /// each was when it was sent first: an image that the file of an earlier run
    /// was to replace stays when that file is not among them.
    public static func opened(in directory: URL?, waiting: Set<String>) -> SharedDatabaseReplacedImagesStore {
        guard let directory else { return SharedDatabaseReplacedImagesStore(directory: nil, waiting: []) }
        return ofServers.withLock { stores in
            if let store = stores[directory] { return store }
            let store = SharedDatabaseReplacedImagesStore(directory: directory, waiting: waiting)
            stores[directory] = store
            return store
        }
    }

    /// Without a directory, the images are known only as long as the store lives.
    init(directory: URL?, waiting: Set<String>) {
        file = directory?.appending(path: "replaced.json")
        var state = State()
        if let file, let data = try? Data(contentsOf: file), let queue = try? JSONDecoder().decode(Queue.self, from: data) {
            (state.queue, state.written) = (queue, queue)
            state.queue.forget(waitingFor: waiting)
        }
        self.state = Mutex(state)
    }

    /// Whether files arrived whose former images the server still has.
    public var hasArrived: Bool { state.withLock { $0.queue.hasArrived } }

    /// As the queue's. It is on disk once an upload ended, as its files are.
    public func add(_ image: Queue.Image, goingTo studyInstanceUID: String?, patientUID: String?) {
        state.withLock { $0.queue.add(image, goingTo: studyInstanceUID, patientUID: patientUID) }
    }

    /// An upload ended, of which the server filed the files at `paths`: the
    /// images to ask it for now, each of which is to come back in `ended`.
    public func filed(_ paths: [String]) -> [Queue.Image] {
        state.withLock { state in
            state.queue.filed(paths)
            let images = state.queue.take()
            state.asked += images
            write(&state)
            return images
        }
    }

    /// The request for `images` ended; without an answer they wait for the next.
    public func ended(_ images: [Queue.Image], answered: Bool) {
        state.withLock { state in
            for image in images { state.asked.firstIndex(of: image).map { _ = state.asked.remove(at: $0) } }
            if !answered { state.queue.keep(images) }
            write(&state)
        }
    }

    private func write(_ state: inout State) {
        guard let file else { return }
        // What the server has not answered is asked again if the run ends now.
        var queue = state.queue
        queue.keep(state.asked)
        guard queue != state.written else { return }
        do {
            if queue.isEmpty {
                try FileManager.default.removeItem(at: file)
            } else {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(queue).write(to: file, options: .atomic)
            }
            state.written = queue
        } catch {
            NSLog("---- shared database: the images replaced on the server could not be written down: %@ %ld", (error as NSError).domain, (error as NSError).code)
        }
    }
}
