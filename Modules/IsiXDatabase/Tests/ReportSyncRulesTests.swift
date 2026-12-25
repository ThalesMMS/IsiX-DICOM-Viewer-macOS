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
import Testing
@testable import IsiXDatabase

/// A report and its SR as the check sees them: whether their contents are the
/// same now, whether archiving makes them the same, and what was asked.
private final class ArchivedReport {
    var same: Bool
    let archiveSucceeds: Bool
    var comparisons = 0
    var archives = 0

    init(same: Bool, archiveSucceeds: Bool = true) {
        self.same = same
        self.archiveSucceeds = archiveSucceeds
    }

    func check(_ record: ReportSyncRecord, modified: Date? = Date(timeIntervalSinceReferenceDate: 100),
               signature: String?) -> ReportSyncRecord {
        ReportSyncRules.check(record, modified: modified, signature: signature,
                              matchesArchive: { comparisons += 1; return same },
                              archive: { archives += 1; if archiveSucceeds { same = true } })
    }
}

private let modified = Date(timeIntervalSinceReferenceDate: 100)

@Suite struct ReportSyncRulesTests {

    @Test func aReportJustOpenedIsCompared() {
        #expect(ReportSyncRecord.unverified.verifiedModificationDate == .distantPast)
        #expect(ReportSyncRecord.unverified.signature == nil)
        #expect(ReportSyncRules.needsComparison(.unverified, signature: "a"))
        #expect(ReportSyncRules.needsComparison(.unverified, signature: nil))
    }

    @Test func onlyTheRecordedSignatureSkipsTheComparison() {
        let record = ReportSyncRecord(verifiedModificationDate: modified, signature: "a")
        #expect(!ReportSyncRules.needsComparison(record, signature: "a"))
        #expect(ReportSyncRules.needsComparison(record, signature: "b"))
        // A file that could not be examined has no signature, which never matches.
        #expect(ReportSyncRules.needsComparison(ReportSyncRecord(verifiedModificationDate: modified, signature: nil), signature: nil))
    }

    @Test func aMatchingReportRecordsItsDateAndSignature() {
        let report = ArchivedReport(same: true)
        let checked = report.check(.unverified, signature: "a")
        #expect(checked == ReportSyncRecord(verifiedModificationDate: modified, signature: "a"))
        #expect(report.comparisons == 1)
        #expect(report.archives == 0)
    }

    @Test func anUnchangedReportIsNotReadAgain() {
        let report = ArchivedReport(same: false)
        let recorded = ReportSyncRecord(verifiedModificationDate: modified, signature: "a")
        let checked = report.check(recorded, modified: Date(timeIntervalSinceReferenceDate: 200), signature: "a")
        #expect(checked == recorded)
        #expect(report.comparisons == 0)
        #expect(report.archives == 0)
    }

    @Test func aChangedReportIsArchivedAndItsNewSRIsRecordedNextTime() {
        let report = ArchivedReport(same: false)
        let recorded = ReportSyncRecord(verifiedModificationDate: .distantPast, signature: "a")
        let checked = report.check(recorded, signature: "b")
        #expect(report.archives == 1)
        #expect(report.comparisons == 2)
        // The archive wrote a new SR: its signature is not the one taken before.
        #expect(checked == ReportSyncRecord(verifiedModificationDate: modified, signature: nil))

        let next = report.check(checked, signature: "c")
        #expect(next == ReportSyncRecord(verifiedModificationDate: modified, signature: "c"))
        #expect(report.archives == 1)
    }

    @Test func aFailedArchiveStaysPending() {
        let report = ArchivedReport(same: false, archiveSucceeds: false)
        let recorded = ReportSyncRecord(verifiedModificationDate: Date(timeIntervalSinceReferenceDate: 50), signature: "a")
        let checked = report.check(recorded, signature: "b")
        #expect(report.archives == 1)
        #expect(checked == ReportSyncRecord(verifiedModificationDate: Date(timeIntervalSinceReferenceDate: 50), signature: nil))

        // Pending: the next activation compares and archives again, even with the same files.
        _ = report.check(checked, signature: "b")
        #expect(report.archives == 2)
    }

    @Test func aReportWithoutSignatureIsComparedEveryTime() {
        let report = ArchivedReport(same: true)
        let checked = report.check(.unverified, signature: nil)
        #expect(checked == ReportSyncRecord(verifiedModificationDate: modified, signature: nil))
        _ = report.check(checked, signature: nil)
        #expect(report.comparisons == 2)
    }

    @Test func aReportWhoseFileIsGoneIsLeftAsItWas() {
        let report = ArchivedReport(same: false)
        let recorded = ReportSyncRecord(verifiedModificationDate: modified, signature: "a")
        #expect(report.check(recorded, modified: nil, signature: nil) == recorded)
        #expect(report.comparisons == 0)
        #expect(report.archives == 0)
    }

    // MARK: Reports of a shared database

    private func state(_ contents: String) -> ReportDocumentState {
        ReportDocumentState(signature: "of " + contents, contents: contents)
    }

    @Test func aSharedReportIsEditedUntilItMatchesItsSRAndOnceItIsSavedAgain() {
        #expect(ReportSyncRules.isEdited(.unverified, document: state("d")))
        let report = ArchivedReport(same: true)
        let checked = ReportSyncRules.check(.unverified, modified: modified, signature: "a", document: state("d"),
                                            matchesArchive: { report.same }, archive: {})
        #expect(checked.document == state("d"))
        #expect(!ReportSyncRules.isEdited(checked, document: state("d")))
        #expect(ReportSyncRules.isEdited(checked, document: state("e")))
        // Opening it is enough to change an attribute of the file.
        #expect(!ReportSyncRules.isEdited(checked, document: ReportDocumentState(signature: "other", contents: "d")))
        // A document that could not be read may have been saved.
        #expect(ReportSyncRules.isEdited(checked, document: ReportDocumentState(signature: "d", contents: nil)))
    }

    @Test func aSharedReportWhoseArchiveFailedStaysEdited() {
        let verified = ReportSyncRecord(verifiedModificationDate: modified, signature: "a", document: state("d"))
        let failed = ReportSyncRules.check(verified, modified: modified, signature: "b", document: state("e"),
                                           matchesArchive: { false }, archive: {})
        #expect(ReportSyncRules.isEdited(failed, document: state("e")))
        // The SR may have taken the change: going back to the former text is one too.
        #expect(ReportSyncRules.isEdited(failed, document: state("d")))
        #expect(ReportSyncRules.keepsDocument(failed, document: state("e"), archive: "sr"))

        let report = ArchivedReport(same: false)
        let archived = ReportSyncRules.check(failed, modified: modified, signature: "b", document: state("e"),
                                             matchesArchive: { report.same }, archive: { report.same = true })
        #expect(!ReportSyncRules.isEdited(archived, document: state("e")))
    }

    @Test func aSharedReportOpenedAgainIsReplacedOnlyByAnSRItHasNotReplaced() {
        var record = ReportSyncRecord(verifiedModificationDate: modified, signature: nil, document: state("d"))
        #expect(!ReportSyncRules.keepsDocument(record, document: state("d"), archive: "first"))
        // An index copied before the other computer took the document's archive.
        record.replacedArchives = ["first"]
        #expect(ReportSyncRules.keepsDocument(record, document: state("d"), archive: "first"))
        #expect(!ReportSyncRules.keepsDocument(record, document: state("d"), archive: "second"))
    }

    // MARK: A report two people changed

    @Test func aReportTheServerHasAsItWasIsArchived() {
        #expect(ReportSyncRules.archiving(over: .holds("v0"), base: "v0", document: "mine") == .archive)
        // It has the change already: an answer was lost, or both wrote the same.
        #expect(ReportSyncRules.archiving(over: .holds("mine"), base: "v0", document: "mine") == .archive)
    }

    @Test func aReportSomebodyElseChangedIsNotWrittenOver() {
        #expect(ReportSyncRules.archiving(over: .holds("theirs"), base: "v0", document: "mine") == .conflict)
        #expect(ReportSyncRules.archiving(over: .holds("theirs"), base: nil, document: "mine") == .conflict)
        // The version sent there has a file of its own, and that of the former went.
        #expect(ReportSyncRules.archiving(over: .missing, base: "v0", document: "mine") == .conflict)
        // What cannot be read is not known to be the version the document goes on from.
        #expect(ReportSyncRules.archiving(over: .holds(nil), base: nil, document: nil) == .conflict)
    }

    @Test func aServerThatDoesNotAnswerIsNoConflict() {
        #expect(ReportSyncRules.archiving(over: .unknown, base: "v0", document: "mine") == .wait)
    }

    @Test func aDocumentThatIsNotTheStudysAnyMoreIsToldOnceItIsSaved() {
        let record = ReportSyncRecord(verifiedModificationDate: modified, signature: "a", archivedContents: "v0")
        #expect(ReportSyncRules.isLeftBehind(record, opened: state("mine")))
        #expect(!ReportSyncRules.isLeftBehind(record, opened: state("v0")))
        #expect(!ReportSyncRules.isLeftBehind(record, opened: nil))
        #expect(!ReportSyncRules.isLeftBehind(record, opened: ReportDocumentState(signature: "s", contents: nil)))
    }
}
