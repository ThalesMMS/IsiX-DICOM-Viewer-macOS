//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// Why each file of a DICOM send did or did not arrive.
///
/// A send that lost files told the user `Errors ! 3 of 40 files generated
/// errors.` and, if they opened the alert, `Unsuccessful Store Encountered, see
/// Applications/Utilities/Console.app for more detailed informations.` The
/// detailed information was `fprintf(stderr, …)`, which a released application
/// has nowhere to put, and it named a file without saying which of three quite
/// different things had gone wrong:
///
/// - the **file** could not be read, or carries no SOP Class and SOP Instance
///   UID, so no C-STORE could name it;
/// - the **negotiation** produced no presentation context the node would accept
///   for that SOP class in that transfer syntax;
/// - the **DIMSE message** was answered with a failure status, or the
///   transmission itself failed.
///
/// The first two are properties of one file; the association is unharmed and the
/// rest of the send can go on. A transmission that failed is not, and going on
/// would only produce more failures.
@objc(HorosStoreReport)
public final class StoreReport: NSObject {
    enum Outcome {
        case sent(statusText: String)
        case unreadable(reason: String)
        case withoutIdentity
        case notStorage(sopClassUID: String)
        case noPresentationContext(sopClassUID: String, transferSyntax: String)
        case onlyLossyContext(sopClassUID: String, transferSyntax: String)
        case unconvertible(transferSyntax: String)
        case withoutCopy(reason: String)
        case rejected(statusText: String)
        case transportFailure(reason: String)

        /// Whether the association survives it, so the remaining files can still
        /// be sent.
        var isFileLevel: Bool {
            switch self {
            case .sent, .transportFailure: return false
            default: return true
            }
        }

        var succeeded: Bool {
            if case .sent = self { return true }
            return false
        }

        /// Whether the file may arrive on another try: the node refused it,
        /// which a node short of room or busy does, the connection lost it, or
        /// the disk of its converted copy was full or gone.
        var retriable: Bool {
            switch self {
            case .withoutCopy, .rejected, .transportFailure: return true
            default: return false
            }
        }
    }

    private var entries: [(path: String, outcome: Outcome)] = []

    @objc public func reset() {
        entries.removeAll()
    }

    // The record methods dispatch through the Objective-C runtime, as when the
    // send was Objective-C++: the native send diagnostics attribute each
    // reported path to its send by observing them.
    @objc(recordSentPath:statusText:)
    public dynamic func recordSent(path: String, statusText: String) {
        entries.append((path, .sent(statusText: statusText)))
    }

    @objc(recordUnreadablePath:reason:)
    public dynamic func recordUnreadable(path: String, reason: String) {
        entries.append((path, .unreadable(reason: reason)))
    }

    @objc(recordPathWithoutIdentity:)
    public dynamic func recordWithoutIdentity(path: String) {
        entries.append((path, .withoutIdentity))
    }

    @objc(recordNonStoragePath:sopClassUID:)
    public dynamic func recordNonStorage(path: String, sopClassUID: String) {
        entries.append((path, .notStorage(sopClassUID: sopClassUID)))
    }

    @objc(recordNoPresentationContextPath:sopClassUID:transferSyntax:)
    public dynamic func recordNoPresentationContext(path: String, sopClassUID: String,
                                            transferSyntax: String) {
        entries.append((path, .noPresentationContext(sopClassUID: sopClassUID,
                                                     transferSyntax: transferSyntax)))
    }

    /// The node takes the class only in a lossy syntax, which would change
    /// the values the file's pixels stand for.
    @objc(recordOnlyLossyContextPath:sopClassUID:transferSyntax:)
    public dynamic func recordOnlyLossyContext(path: String, sopClassUID: String, transferSyntax: String) {
        entries.append((path, .onlyLossyContext(sopClassUID: sopClassUID, transferSyntax: transferSyntax)))
    }

    /// The node takes the class of the file but not in the syntax it is held
    /// in, `transferSyntax`, and the file could not be converted: a video, or a
    /// compressed image whose stream does not decode.
    @objc(recordUnconvertiblePath:transferSyntax:)
    public dynamic func recordUnconvertible(path: String, transferSyntax: String) {
        entries.append((path, .unconvertible(transferSyntax: transferSyntax)))
    }

    /// The file had to be converted for the node and the converted copy could
    /// not be written: no temporary folder could be made for it, or the disk
    /// was full or went.
    @objc(recordPathWithoutCopy:reason:)
    public dynamic func recordWithoutCopy(path: String, reason: String) {
        entries.append((path, .withoutCopy(reason: reason)))
    }

    @objc(recordRejectedPath:statusText:)
    public dynamic func recordRejected(path: String, statusText: String) {
        entries.append((path, .rejected(statusText: statusText)))
    }

    @objc(recordTransportFailurePath:reason:)
    public dynamic func recordTransportFailure(path: String, reason: String) {
        entries.append((path, .transportFailure(reason: reason)))
    }

    /// Whether the last thing that went wrong was about one file rather than
    /// about the association, so the send can carry on with the next file.
    @objc public var lastFailureIsFileLevel: Bool {
        guard let last = entries.last(where: { !$0.outcome.succeeded }) else { return true }
        return last.outcome.isFileLevel
    }

    @objc public var sentCount: Int { return entries.filter { $0.outcome.succeeded }.count }
    @objc public var failedCount: Int { return entries.count - sentCount }
    @objc public var isComplete: Bool { return failedCount == 0 }

    /// The files that did not arrive, in the order they were attempted.
    @objc public var failedPaths: [String] {
        return entries.filter { !$0.outcome.succeeded }.map { $0.path }
    }

    /// The files of `files` a new try of the send may deliver, in their
    /// order: those not reached, and those the node refused or lost on the
    /// way or whose copy could not be written. A file that could not be read, has
    /// no identity, is no storage object, found no presentation context or could
    /// not be converted would fail the same way again.
    func filesToTryAgain(of files: [String]) -> [String] {
        var settled = Set<String>()
        for entry in entries where entry.outcome.succeeded || !entry.outcome.retriable {
            settled.insert(entry.path)
        }
        return files.filter { !settled.contains($0) }
    }

    /// The report of the files a new try leaves out (`filesToTryAgain(of:)`):
    /// those that arrived and those that would fail the same way again. Nil
    /// when none of them failed.
    func settled() -> StoreReport? {
        let settled = StoreReport()
        settled.entries = entries.filter { $0.outcome.succeeded || !$0.outcome.retriable }
        return settled.isComplete ? nil : settled
    }

    /// One line naming how many failed and of what kind, so a user who reads
    /// only the notification knows where to look. In English, as the log has it.
    @objc public var summary: String { summary(localized: { $0 }) }

    /// The summary with each sentence as `localized` gives it: the identity
    /// for the English of the log, the app's catalogs for the alert. Each is
    /// one key, its English, whose counts and names are arguments.
    private func summary(localized: (String) -> String) -> String {
        if entries.isEmpty {
            return localized("Nothing was sent.")
        }
        if isComplete {
            return String(format: localized("%ld of %ld sent."), sentCount, sentCount)
        }
        var kinds: [String] = []
        func count(_ label: String, _ matching: (Outcome) -> Bool) {
            let n = entries.filter { matching($0.outcome) }.count
            if n > 0 { kinds.append(String(format: localized(label), n)) }
        }
        count("%ld the file could not be read or names no SOP Instance") {
            if case .unreadable = $0 { return true }
            if case .withoutIdentity = $0 { return true }
            if case .notStorage = $0 { return true }
            return false
        }
        count("%ld the node accepted no presentation context") {
            if case .noPresentationContext = $0 { return true }
            if case .onlyLossyContext = $0 { return true }
            return false
        }
        count("%ld could not be converted for the node") {
            if case .unconvertible = $0 { return true }
            return false
        }
        count("%ld the converted copy could not be written") {
            if case .withoutCopy = $0 { return true }
            return false
        }
        count("%ld the node refused the C-STORE") {
            if case .rejected = $0 { return true }
            return false
        }
        count("%ld the transmission failed") {
            if case .transportFailure = $0 { return true }
            return false
        }
        return String(format: localized("%ld of %ld sent; %ld failed — %@."), sentCount, entries.count, failedCount,
                      kinds.joined(separator: ", "))
    }

    /// A line per file that did not arrive, saying which of the three things
    /// happened. Bounded, because a large send fails largely.
    @objc(detailWithLimit:)
    public func detail(limit: Int) -> String {
        detail(limit: limit, localized: { $0 }) { _, path in (path as NSString).lastPathComponent }
    }

    /// `detail(limit:)` in the user's language, for the alert of the send;
    /// `detail(limit:)` and `logDetail(limit:)` are the English of the log.
    /// The names of the files, the SOP classes, the transfer syntaxes, the
    /// DIMSE statuses and the DCMTK conditions stay as they are.
    public func localizedDetail(limit: Int) -> String {
        detail(limit: limit, localized: Self.translated) { _, path in (path as NSString).lastPathComponent }
    }

    /// A sentence of the report from the catalogs of the user's language, by its English.
    private static func translated(_ key: String) -> String {
        NSLocalizedString(key, comment: "a DICOM send: what became of the files that did not arrive, in the alert of the send")
    }

    /// `detail(limit:)` as the log may write it: each file told by its place
    /// among the files of the send and the shape of its name, not by the name.
    ///
    /// The system log is readable by every process of the user and travels in
    /// sysdiagnose reports. A file the database copied is named by a number,
    /// but one it indexed where it lies, or one a plugin handed over, keeps the
    /// name its owner gave it, and people name files after patients. The rest
    /// of a line is technical: a DCMTK condition, a DIMSE status, a SOP class
    /// and a transfer syntax.
    @objc(logDetailWithLimit:)
    public func logDetail(limit: Int) -> String {
        detail(limit: limit, localized: { $0 }) { position, path in "file \(position) \(Self.logName(ofFileAtPath: path))" }
    }

    /// The name of a file as the log may write it: how long it is.
    @objc(logNameOfFileAtPath:)
    public static func logName(ofFileAtPath path: String) -> String {
        let length = (path as NSString).lastPathComponent.count
        return "<name of \(length) character\(length == 1 ? "" : "s")>"
    }

    /// The summary and a line per file that did not arrive, each file told by
    /// `naming` from its place among the files attempted, from 1, and its path,
    /// and each sentence as `localized` gives it.
    private func detail(limit: Int, localized: (String) -> String, naming: (Int, String) -> String) -> String {
        let heading = summary(localized: localized)
        let failed = entries.enumerated().filter { !$0.element.outcome.succeeded }
        if failed.isEmpty {
            return heading
        }
        let shown = failed.prefix(max(limit, 0))
        var lines = shown.map { entry in
            "  " + sentence(naming: naming(entry.offset + 1, entry.element.path), entry.element.outcome, localized: localized)
        }
        if failed.count > shown.count {
            lines.append("  " + String(format: localized("… and %ld more"), failed.count - shown.count))
        }
        return ([heading] + lines).joined(separator: "\n")
    }

    /// What happened to a file, told as `name`, in a sentence as `localized`
    /// gives it.
    private func sentence(naming name: String, _ outcome: Outcome, localized: (String) -> String) -> String {
        func say(_ key: String, _ arguments: any CVarArg...) -> String {
            String(format: localized(key), arguments: [name] + arguments)
        }
        switch outcome {
        // Never listed: the detail tells only the files that did not arrive.
        case .sent(let statusText):
            return "\(name): sent, \(statusText)."
        case .unreadable(let reason):
            return say("%@: the file could not be read as DICOM — %@.", reason)
        case .withoutIdentity:
            return say("%@: the file has no SOP Class and SOP Instance UID, so no C-STORE could name what it holds.")
        case .notStorage(let sopClassUID):
            return say("%@: %@ is not a storage SOP class, so it cannot be sent with a C-STORE.", sopClassUID)
        case .noPresentationContext(let sopClassUID, let transferSyntax):
            return say("%@: the node accepted no presentation context for %@ in %@. The association is up — a successful C-ECHO says nothing about which SOP classes and transfer syntaxes it will take.",
                       sopClassUID, transferSyntax)
        case .onlyLossyContext(let sopClassUID, let transferSyntax):
            return say("%@: not sent, because the node takes %@ only in %@, whose lossy compression would change the segment numbers or measurements its pixels hold. Choose an uncompressed or lossless transfer syntax for this node.",
                       sopClassUID, transferSyntax)
        case .unconvertible(let transferSyntax):
            return say("%@: not sent, because it is in %@ and could not be converted to a transfer syntax the node accepts.", transferSyntax)
        case .withoutCopy(let reason):
            return say("%@: not sent, because it has to be converted for this node and the converted copy could not be written to a temporary folder — %@.", reason)
        case .rejected(let statusText):
            return say("%@: the node answered the C-STORE with %@.", statusText)
        case .transportFailure(let reason):
            return say("%@: the transmission failed — %@.", reason)
        }
    }
}
