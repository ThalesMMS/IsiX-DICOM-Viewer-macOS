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

/// Publish each copied file under its allocated name only after the reader
/// and writer have both finished. Other imports may use the same folder.
public enum DatabaseFileCopy {
    /// The header is what the indexer opens. Publish it only after its
    /// matching image is in place, retaining both originals on failure.
    public static func movePair(header: String, image: String, to storedHeader: String, beside storedImage: String) throws {
        let manager = FileManager.default
        guard try manager.attributesOfItem(atPath: image)[.type] as? FileAttributeType == .typeRegular else {
            throw CocoaError(.fileReadUnknown)
        }
        try copy(image, to: storedImage, readOnly: false)
        do {
            try manager.moveItem(atPath: header, toPath: storedHeader)
        } catch {
            _ = unlink(storedImage)
            throw error
        }
        _ = unlink(image)
    }

    /// The same for a pair that stays where it is. Neither file is left in the
    /// data folder when the other cannot be copied; `image` is nil when the
    /// header has none beside it, and is then no image.
    public static func copyPair(header: String, image: String?, to storedHeader: String, beside storedImage: String, readOnly: Bool) throws {
        guard let image else { throw CocoaError(.fileNoSuchFile) }
        try copy(image, to: storedImage, readOnly: readOnly)
        do {
            try copy(header, to: storedHeader, readOnly: readOnly)
        } catch {
            _ = unlink(storedImage)
            throw error
        }
    }

    public static func copy(_ source: String, to destination: String, readOnly: Bool) throws {
        let original = URL(fileURLWithPath: source).resolvingSymlinksInPath()
        let info = try original.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize else { throw CocoaError(.fileReadUnknown) }
        try publish(destination) { temporary in
            if readOnly {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/bin/cp")
                task.arguments = [original.path, temporary]
                task.standardError = FileHandle.nullDevice
                try task.run()
                task.waitUntilExit()
                guard task.terminationReason == .exit && task.terminationStatus == 0 else {
                    throw CocoaError(.fileReadUnknown)
                }
            } else {
                try FileManager.default.copyItem(atPath: original.path, toPath: temporary)
            }
            let copied = try URL(fileURLWithPath: temporary).resourceValues(forKeys: [.fileSizeKey])
            guard copied.fileSize == size else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    static func publish(_ destination: String, rename volume: VolumeRename = .system, writer: (String) throws -> Void) throws {
        let folder = (destination as NSString).deletingLastPathComponent
        let temporary = (folder as NSString).appendingPathComponent(".copy-\(UUID().uuidString)")
        defer { _ = unlink(temporary) }
        try writer(temporary)
        let code = volume.withoutReplacing(temporary, destination)
        guard code == 0 else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    }
}

/// The files one copy put in the data folder of a database, one at a time,
/// and has not indexed yet.
///
/// A copy that indexes only now and then, or only at its end, has its files
/// in the data folder with no row for as long as it runs: quitting, a
/// cancellation that stops the indexing part way, or a crash left them so for
/// good. Each file is therefore written down in the journal of the database
/// as soon as it is copied, by one write to a batch that grows
/// (`CopiedFilesJournal.GrowingBatch`): a crash at any point leaves every file
/// whose copy ended written down. Written down after its copy, not before, a
/// file cut short by the crash is not taken for a copy. What was written down
/// is struck out when an indexing ran to its end; what stays is indexed at
/// the next launch.
///
/// The scan of the incoming folder keeps what it moves here too, each file
/// written down before its move: a rename is whole or did not happen, and a
/// file that is not in the data folder is not looked for.
///
/// For one thread: the copy that owns it.
public final class CopiedFilesAwaitingIndex {
    private let journal: CopiedFilesJournal?
    private let preset: String
    /// The batch the files go to as they come, since the last indexing.
    private var batch: CopiedFilesJournal.GrowingBatch?
    /// Every batch written since the last indexing: a batch whose writing
    /// failed is closed and another begun, and both are struck out.
    private var entries: [CopiedFilesJournal.Entry] = []
    /// Files that could not be written down yet: tried again with the next.
    private var notWrittenDown: [String] = []

    /// The files copied and not handed to an indexing that ended.
    public private(set) var files: [String] = []

    /// `journal` is nil for a database with no folder of its own, whose copies
    /// are indexed as they were without it. `preset` names the options the
    /// next launch indexes what is left with.
    public init(journal: CopiedFilesJournal?, preset: String) {
        self.journal = journal
        self.preset = preset
    }

    deinit { batch?.close() }

    public var count: Int { files.count }

    /// Whether every file is written down: false too when the journal could
    /// not be written.
    public var isWrittenDown: Bool { journal != nil && notWrittenDown.isEmpty }

    /// Takes a file just copied, and writes it down.
    public func add(_ file: String) {
        files.append(file)
        notWrittenDown.append(file)
        writeDown()
    }

    /// Writes down the files that are not yet: those whose writing failed,
    /// tried again before an indexing and before leaving them to the next
    /// launch.
    public func writeDown() {
        guard let journal, !notWrittenDown.isEmpty else { return }
        if batch == nil, let begun = journal.begin(preset: preset) {
            batch = begun
            entries.append(begun.entry)
        }
        guard let batch else { return }
        if batch.add(notWrittenDown) {
            notWrittenDown.removeAll(keepingCapacity: true)
        } else {
            // A line may be cut short: the files go on in a batch of their own.
            batch.close()
            self.batch = nil
        }
    }

    /// The indexing of `files` ended: they are no longer this copy's to
    /// index. Struck out when it ran to its end on a thread that was not
    /// cancelled; otherwise they stay written down for the next launch.
    public func settle(ran: Bool, cancelled: Bool) {
        batch?.close()
        batch = nil
        if CopiedFilesJournal.isIndexed(ran: ran, cancelled: cancelled) {
            entries.forEach { journal?.clear($0) }
        }
        entries.removeAll()
        notWrittenDown.removeAll()
        files.removeAll()
    }
}
