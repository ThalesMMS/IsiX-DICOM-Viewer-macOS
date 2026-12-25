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

/// What the imports of one database have told the person, which the window
/// reads whichever context imported: the files the last import refused, and
/// whether the volume being too full to import into was said. A main database
/// shares its log with its independent databases, so that two contexts neither
/// lose a refusal nor say the same full volume twice.
public final class ImportFeedbackLog: Sendable {
    private struct State {
        /// What was refused and could be DICOM, one entry each time an import said it.
        var refusals: [String] = []
        /// The other files refused: a disc brings its viewer and its leaflets.
        var otherFiles: [String] = []
        /// All that was refused, what is not kept to be shown included.
        var said: Set<String> = []
        /// The imports under way.
        var ongoing: Set<UUID> = []
        var lastActivity: Date?
        var importIdentifier = UUID().uuidString
        var storageWarningShown = false

        /// A refusal, or an import with files of its own, that comes when none
        /// was under way for a while starts anew.
        mutating func arrive(at now: Date) {
            if ongoing.isEmpty, lastActivity.map({ now.timeIntervalSince($0) >= ImportFeedbackLog.idleInterval }) ?? true {
                forget()
                importIdentifier = UUID().uuidString
            }
            lastActivity = now
        }

        mutating func forget() {
            refusals = []
            otherFiles = []
            said = []
        }
    }

    /// How long no file arrives before the next import is another one, whose
    /// refusals replace those shown. What a node sends is taken in many scans, and
    /// a folder in many batches: each is no import of its own.
    public static let idleInterval: TimeInterval = 60
    /// The most characters shown: the window has them in one line.
    static let longestSummary = 2_000
    /// How many of the files that are not DICOM are named.
    static let otherFilesNamed = 3

    private let state = Mutex(State())

    public init() {}

    /// What the last import refused, its refusals joined by "; ", those of the
    /// files that are not DICOM last.
    public var refusalSummary: String? {
        state.withLock { state in
            var parts = state.refusals + state.otherFiles.prefix(Self.otherFilesNamed)
            if state.otherFiles.count > Self.otherFilesNamed { parts.append("…") }
            guard !parts.isEmpty else { return nil }
            let summary = parts.joined(separator: "; ")
            return summary.count > Self.longestSummary ? summary.prefix(Self.longestSummary - 1) + "…" : summary
        }
    }

    /// An import that has files begins: it is under way until `importEnds` is
    /// called with the same `pass`, and what it refuses adds up meanwhile. Asked
    /// again for the same pass, it goes on.
    public func importBegins(_ pass: UUID, at now: Date = Date()) {
        state.withLock { state in
            state.arrive(at: now)
            state.ongoing.insert(pass)
        }
    }

    /// The import `pass` ended; nothing for one that never began, as a scan
    /// that found no file to take.
    public func importEnds(_ pass: UUID, at now: Date = Date()) {
        state.withLock { state in
            if state.ongoing.remove(pass) != nil { state.lastActivity = now }
        }
    }

    /// The import under way, or the last one: the files that arrive one after the
    /// other, in however many scans, are of the same.
    public var importIdentifier: String {
        state.withLock { $0.importIdentifier }
    }

    /// Adds the refusals of one batch, of files that are or may be DICOM or, with
    /// `ofDICOM` false, of others. An empty summary adds nothing, nor does one
    /// already there: a file that cannot be read stays in the incoming folder and
    /// is refused again by every scan.
    public func addRefusals(_ summary: String?, ofDICOM: Bool = true, at now: Date = Date()) {
        guard let summary, !summary.isEmpty else { return }
        state.withLock { state in
            guard !state.said.contains(summary) else { return }
            state.arrive(at: now)
            state.said.insert(summary)
            // Those past the end of the line are only counted as said.
            if ofDICOM {
                if state.refusals.count < Self.longestSummary { state.refusals.append(summary) }
            } else if state.otherFiles.count <= Self.otherFilesNamed {
                state.otherFiles.append(summary)
            }
        }
    }

    /// Replaces the refusals; nil leaves none.
    public func setRefusalSummary(_ summary: String?, at now: Date = Date()) {
        state.withLock { state in
            state.forget()
            guard let summary, !summary.isEmpty else { return }
            state.refusals = [summary]
            state.said = [summary]
            state.lastActivity = now
        }
    }

    /// Whether the full volume was said and not yet followed by room again.
    public var storageWarningShown: Bool {
        state.withLock { $0.storageWarningShown }
    }

    /// Records whether the volume is too full now; answers whether that
    /// changed, which starts or ends an episode of the warning.
    public func recordStorage(unavailable: Bool) -> Bool {
        state.withLock { state in
            let changed = state.storageWarningShown != unavailable
            state.storageWarningShown = unavailable
            return changed
        }
    }
}
