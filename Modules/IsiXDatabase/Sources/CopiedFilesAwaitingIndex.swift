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
