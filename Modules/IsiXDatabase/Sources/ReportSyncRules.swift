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

/// A report document as a check found it.
public struct ReportDocumentState: Sendable, Equatable {
    /// The signature of its files; nil when they could not be examined.
    public let signature: String?
    /// The digest of what they hold; nil when they could not be read.
    public let contents: String?

    public init(signature: String?, contents: String?) {
        self.signature = signature
        self.contents = contents
    }
}

/// What the application remembers of a report opened in the session between two
/// checks against the DICOM SR the database keeps of it.
public struct ReportSyncRecord: Sendable, Equatable {
    /// The modification date of the report when its SR last matched it; the
    /// distant past until a check has matched.
    public var verifiedModificationDate: Date
    /// The signature of the report and its SR taken before the last check that
    /// found them equal without archiving; nil when the next check has to read
    /// the contents.
    public var signature: String?
    /// For a report of a shared database, the document when its SR last matched
    /// it: other contents say the editor saved since. Nil until a check has
    /// matched, and again once one found that it does not.
    public var document: ReportDocumentState?
    /// For a report of a shared database, the archives of the study that the
    /// document took the place of, each named by its row in the index. An
    /// index that still has one of them was copied before the other computer
    /// took the document's own archive.
    public var replacedArchives: Set<String>
    /// The digest of the report in the SR when the document last matched it:
    /// the version the document goes on from. It outlives an archive that
    /// failed. Until a check has matched, that of the SR the first one read;
    /// nil before it.
    public var archivedContents: String?

    public init(verifiedModificationDate: Date, signature: String?, document: ReportDocumentState? = nil,
                replacedArchives: Set<String> = [], archivedContents: String? = nil) {
        self.verifiedModificationDate = verifiedModificationDate
        self.signature = signature
        self.document = document
        self.replacedArchives = replacedArchives
        self.archivedContents = archivedContents
    }

    /// A report just opened, created or attached: the next check reads it, even
    /// when the archive of its previous session failed.
    public static let unverified = ReportSyncRecord(verifiedModificationDate: .distantPast, signature: nil)
}

/// What the other computer has now as the report a document of a shared
/// database goes on from.
public enum ServerReport: Sendable, Equatable {
    /// An SR with a report of this digest; nil for one that holds none.
    case holds(String?)
    /// The SR is gone: a version of somebody else, which has a file of its own,
    /// took its place, or the report was deleted.
    case missing
    /// It could not be asked, or this index does not name the SR it has.
    case unknown
}

/// When a report opened in the session is archived again as the DICOM SR of its
/// study.
///
/// Each time the application becomes active, before it draws its windows, every
/// report opened in the session is compared with its SR, and archived again when
/// they differ. Reading the SR and comparing the contents costs milliseconds per
/// megabyte of every report, so the comparison is skipped while the signature
/// of the report and its SR (identity, size, mode, modification and status
/// change times of every item, packages included) is the one recorded at the
/// last check that found them equal. A modification date alone is not enough:
/// an editor can keep it, and a document package changes its inner files
/// without touching the date of the package.
///
/// A report of a shared database is a copy of the other computer's, which goes
/// on having versions of its own. Only what the editor saved in the copy since
/// it last matched its SR is archived: a copy nobody touched is older than an
/// SR it differs from, and archiving it would undo the work of someone else.
/// So would archiving a copy that was edited here while somebody else changed
/// the report there: what the other computer has now is asked for first.
public enum ReportSyncRules {

    /// What becomes of a shared report edited here.
    public enum Archiving: Sendable, Equatable {
        case archive
        /// Somebody else changed the report since: the user is asked.
        case conflict
        /// Nothing is known: it stays as it is until the next check.
        case wait
    }

    /// - Parameters:
    ///   - base: the digest of the version the document goes on from.
    ///   - document: that of the document as it is now.
    ///
    /// Dates do not say it: of the two versions the one that would undo the
    /// other is the later.
    public static func archiving(over server: ServerReport, base: String?, document: String?) -> Archiving {
        switch server {
        case .unknown: .wait
        case .missing: .conflict
        case .holds(let contents): contents != nil && (contents == base || contents == document) ? .archive : .conflict
        }
    }

    /// Whether the document opened is not the study's any more, as a version
    /// another computer sent took its place, and was saved since: nothing would
    /// archive what it has. One nobody saved since holds what an SR had.
    public static func isLeftBehind(_ record: ReportSyncRecord, opened: ReportDocumentState?) -> Bool {
        opened.map { $0.contents != nil && $0.contents != record.archivedContents } ?? false
    }

    /// Whether the report has to be compared with its SR: always, unless the
    /// files carry the signature recorded at the last check. A signature that
    /// could not be taken (nil) never matches.
    public static func needsComparison(_ record: ReportSyncRecord, signature: String?) -> Bool {
        guard let signature else { return true }
        return record.signature != signature
    }

    /// Whether the document of a shared report has something its SR may not:
    /// always, unless it holds what it held when they last matched. Its
    /// signature does not say: opening a document is enough to change an
    /// attribute of the file, and the SR may be a newer one of somebody else by
    /// then. Contents that could not be read never match.
    public static func isEdited(_ record: ReportSyncRecord, document: ReportDocumentState) -> Bool {
        guard let contents = document.contents else { return true }
        return record.document?.contents != contents
    }

    /// Whether the document of a shared report opened here stays when the
    /// report is opened again, rather than being replaced by the one the SR of
    /// the index holds: it has changes that are not archived, or `archive`, the
    /// SR of the index, is one the document already took the place of.
    public static func keepsDocument(_ record: ReportSyncRecord, document: ReportDocumentState, archive: String) -> Bool {
        isEdited(record, document: document) || record.replacedArchives.contains(archive)
    }

    /// One check of a report: what to remember of it afterwards.
    ///
    /// - Parameters:
    ///   - modified: the modification date of the report; nil when its file
    ///     cannot be read, which leaves the record as it was.
    ///   - signature: the signature of the report and its SR, taken before the
    ///     comparison, so that a change made during it is seen next time.
    ///   - document: for a report of a shared database, the document alone,
    ///     read before the comparison too.
    ///   - matchesArchive: whether the report and its SR have the same contents.
    ///   - archive: archives the report as a new SR of its study.
    ///
    /// A report that differs is archived and compared again. One that matches
    /// records its date, and its signature unless it was just archived: the new
    /// SR has a signature of its own, which the next check records. One that
    /// still differs, because the archive failed, stays pending: a matching
    /// date is not proof that the document was archived.
    public static func check(_ record: ReportSyncRecord, modified: Date?, signature: String?, document: ReportDocumentState? = nil,
                             matchesArchive: () -> Bool, archive: () -> Void) -> ReportSyncRecord {
        guard let modified, needsComparison(record, signature: signature) else { return record }
        var matches = matchesArchive()
        let archived = !matches
        if archived {
            archive()
            matches = matchesArchive()
        }
        var checked = record
        if matches {
            checked.verifiedModificationDate = modified
            checked.signature = archived ? nil : signature
            checked.document = document
        } else {
            checked.signature = nil
            checked.document = nil
        }
        return checked
    }
}
