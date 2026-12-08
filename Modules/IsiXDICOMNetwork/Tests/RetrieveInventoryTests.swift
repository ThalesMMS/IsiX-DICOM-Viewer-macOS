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
import IsiXContracts
@testable import IsiXDICOMNetwork

/// What is here, as the local database would answer: the instances of each
/// series of each study, counted on every read.
private final class StandInLocalSeries: LocalSeriesReading, @unchecked Sendable {
    private let lock = NSLock()
    private var series: [LocalSeriesSnapshot] = []
    private var failing = false
    private(set) var reads = 0

    func set(_ series: [LocalSeriesSnapshot], failing: Bool = false) {
        lock.withLock { self.series = series; self.failing = failing }
    }

    func series(ofStudyInstanceUID studyInstanceUID: String) throws -> [LocalSeriesSnapshot] {
        try lock.withLock {
            reads += 1
            if failing { throw CocoaError(.fileReadUnknown) }
            return series.filter { $0.studyInstanceUID == studyInstanceUID }
        }
    }

    func fileCount(ofStudy study: LocalRecordIdentifier, seriesInstanceUID: String?) throws -> Int { 0 }
}

/// A database folder of its own, removed at the end.
private final class Folder {
    let path = FileManager.default.temporaryDirectory
        .appendingPathComponent("isix-retrieve-inventory-\(UUID().uuidString)", isDirectory: true).path
    deinit { try? FileManager.default.removeItem(atPath: path) }
}

private func listing(_ count: Int, study: String = "1.2", series: String = "1.3") -> [RetrieveListedInstance] {
    (1...count).map { RetrieveListedInstance(sopInstanceUID: "\(study).\($0)", seriesInstanceUID: series) }
}

/// The retrieve inventory: what the node listed, what arrived and what is
/// here, and from them what a retrieve still asks for and how it is judged.
struct RetrieveInventoryTests {

    @Test func completenessFollowsWhatIsHereNotWhatArrived() throws {
        let folder = Folder(), store = RetrieveInventoryStore()
        let inventory = store.begin(study: "1.1", series: "", endpoint: "PACS@localhost:104", database: folder.path,
                                    instances: listing(10), confirmed: true)
        for i in 1...8 { inventory.record(uid: "1.2.\(i)", status: 0) }
        inventory.record(uid: "1.2.1", status: 0)
        inventory.record(uid: "1.2.9", status: 0xa900)
        inventory.updateImportedUIDs((1...8).map { "1.2.\($0)" } + ["9.8", "9.9"])
        #expect(inventory.importedCount == 8 && inventory.localUniqueCount == 10 && !inventory.isComplete && inventory.needsAttention)
        #expect(inventory.missingUIDs == ["1.2.10", "1.2.9"] && inventory.duplicateUIDs == ["1.2.1"])
        #expect(inventory.rejectedUIDs == ["1.2.9"] && inventory.unexpectedUIDs == ["9.8", "9.9"])
        // A second pass asks only for what neither arrived nor is here.
        #expect(inventory.retrySeries(afterRound: 0, cancelled: false) == ["1.3": ["1.2.10", "1.2.9"]])
        #expect(inventory.retrySeries(afterRound: 2, cancelled: false).isEmpty)
        #expect(inventory.retrySeries(afterRound: 0, cancelled: true).isEmpty)
        inventory.finish()
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: inventory.path))) as? [String: Any]
        #expect(manifest?["missingUIDs"] as? [String] == inventory.missingUIDs)
        #expect(manifest?["unlistedCount"] as? Int == 0)
    }

    @Test func anInstanceWithoutItsUIDOrSeriesLeavesTheListingUnconfirmed() {
        let folder = Folder(), store = RetrieveInventoryStore()
        var rows = listing(3)
        rows.append(RetrieveListedInstance(sopInstanceUID: "1.2.9", seriesInstanceUID: ""))
        let inventory = store.begin(study: "2.1", series: "", endpoint: "PACS", database: folder.path, instances: rows, confirmed: true)
        #expect(!inventory.inventoryConfirmed && inventory.expectedCount == 3 && inventory.needsAttention)
        #expect(inventory.retrySeries(afterRound: 0, cancelled: false).isEmpty)
        inventory.finish()
    }

    @Test func everyRetrieveOfTheSameStudySharesOneInventoryUntilNoOneHoldsIt() {
        let folder = Folder(), store = RetrieveInventoryStore()
        let first = store.begin(study: "5.1", series: "", endpoint: "PACS", database: folder.path, instances: listing(3), confirmed: true)
        let second = store.begin(study: "5.1", series: "", endpoint: "PACS", database: folder.path, instances: listing(3), confirmed: true)
        #expect(first === second)
        #expect(store.load(study: "5.1", series: "", endpoint: "PACS", database: folder.path) === first)
        #expect(store.load(study: "5.1", series: "1.3", endpoint: "PACS", database: folder.path) == nil)
        first.finish()
        second.finish()
        weak var released: RetrieveInventory?
        autoreleasepool {
            let temporary = store.begin(study: "4.1", series: "", endpoint: "PACS", database: folder.path, instances: listing(3), confirmed: true)
            released = temporary
            temporary.record(uid: "1.2.1", status: 0)
            temporary.finish()
        }
        #expect(released == nil)
        // Read again from its manifest, with what it had received.
        let again = store.load(study: "4.1", series: "", endpoint: "PACS", database: folder.path)
        #expect(again?.expectedCount == 3 && again?.inventoryConfirmed == true)
    }

    @Test func storesTheListenerCompletesReachOnlyTheInventoriesThatReceive() {
        let folder = Folder(), store = RetrieveInventoryStore()
        let receiving = store.begin(study: "3.1", series: "", endpoint: "PACS", database: folder.path, instances: listing(3), confirmed: true)
        let other = store.begin(study: "3.2", series: "", endpoint: "PACS", database: folder.path,
                                instances: listing(3, study: "3.2"), confirmed: true)
        other.finish()
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            store.storeCompleted(uid: "1.2.1", status: 0, study: "3.1", series: "1.3")
        }
        store.storeCompleted(uid: "3.2.1", status: 0, study: "3.2", series: "1.3")
        #expect(receiving.duplicateUIDs == ["1.2.1"] && receiving.receivedAwaitingImportCount == 1)
        #expect(other.receivedAwaitingImportCount == 0)
        // A failed store of a listed instance counts without its study.
        store.storeCompleted(uid: "1.2.2", status: 0xa700, study: "", series: "")
        #expect(receiving.rejectedUIDs == ["1.2.2"])
        receiving.finish()
    }

    @Test func aRefreshReadsWhatIsHereOnlyAfterTheDatabaseChanged() throws {
        let folder = Folder(), store = RetrieveInventoryStore(), local = StandInLocalSeries()
        let inventory = store.begin(study: "1.2", series: "1.3", endpoint: "PACS", database: folder.path, instances: listing(3), confirmed: true)
        #expect(inventory.beginImportRefresh() && !inventory.beginImportRefresh())
        store.databaseChanged()
        #expect(inventory.beginImportRefresh() && !inventory.beginImportRefresh())
        inventory.invalidateImportRefresh()
        #expect(inventory.beginImportRefresh())

        local.set([LocalSeriesSnapshot(studyInstanceUID: "1.2", seriesInstanceUID: "1.3", sopInstanceUIDs: ["1.2.1", "1.2.2"]),
                   LocalSeriesSnapshot(studyInstanceUID: "1.2", seriesInstanceUID: "1.4", sopInstanceUIDs: ["1.2.3"])])
        #expect(try inventory.refreshImported(from: local))
        // Only its series is read as here.
        #expect(inventory.importedCount == 2 && inventory.missingUIDs == ["1.2.3"])
        #expect(try !inventory.refreshImported(from: local))
        local.set([], failing: true)
        #expect(throws: CocoaError.self) { try inventory.refreshImported(from: local) }
        #expect(inventory.importedCount == 2)
        inventory.finish()
    }

    @Test func whatThePeerCannotSendIsAnExpectedAbsenceNotAskedForAgain() {
        let folder = Folder(), store = RetrieveInventoryStore()
        var rows = listing(4)
        rows[3].offered = false
        rows[3].sopClassUID = "1.2.840.10008.5.1.4.1.1.4.1"
        let inventory = store.begin(study: "6.1", series: "", endpoint: "PACS", database: folder.path, instances: rows, confirmed: true)
        inventory.record(uid: "1.2.1", status: 0)
        // The C-GET asked for three, one failed and none was refused here.
        #expect(!inventory.recordUnsent(requested: ["1.2.1", "1.2.2", "1.2.3"], series: "", status: 0xB000, failed: 2, remaining: 0))
        #expect(inventory.recordUnsent(requested: ["1.2.4"], series: "", status: 0xB000, failed: 1, remaining: 0))
        inventory.updateImportedUIDs(["1.2.1", "1.2.2", "1.2.3"])
        #expect(inventory.unsendableUIDs == ["1.2.4"] && inventory.isSatisfied && !inventory.isComplete)
        #expect(inventory.nothingLeftToAsk && inventory.expectedAbsenceCount == 1)
        #expect(inventory.unsendableClasses == ["1.2.840.10008.5.1.4.1.1.4.1": 1])
        #expect(inventory.summary.hasPrefix("Complete but for expected absences: 3 of 4 unique instances imported"))
        inventory.forgetPeerFailures()
        #expect(inventory.unsendableUIDs.isEmpty && !inventory.isSatisfied)
        inventory.finish()
    }

    /// A study of three series, two instances each: 1.2.1 and 1.2.2 in 1.3,
    /// 1.2.3 and 1.2.4 in 1.4, 1.2.5 and 1.2.6 in 1.5.
    private func threeSeries() -> [RetrieveListedInstance] {
        var rows = listing(6)
        for index in 2...3 { rows[index].seriesInstanceUID = "1.4" }
        for index in 4...5 { rows[index].seriesInstanceUID = "1.5" }
        return rows
    }

    @Test func theLevelAfterTheImageLevelAsksOnlyTheSeriesWithSomethingLeft() {
        let folder = Folder(), store = RetrieveInventoryStore()
        let inventory = store.begin(study: "10.1", series: "", endpoint: "PACS", database: folder.path,
                                    instances: threeSeries(), confirmed: true)
        // Nothing here, nothing arrived: the node's own request repeats nothing.
        inventory.updateImportedUIDs([])
        #expect(inventory.fallback == .whole)
        // One instance was here, and the IMAGE level brought a series: the
        // series none of which arrived is asked by itself, and the one partly
        // here, which has no other level to come by.
        inventory.updateImportedUIDs(["1.2.1"])
        inventory.record(uid: "1.2.3", status: 0)
        inventory.record(uid: "1.2.4", status: 0)
        #expect(inventory.fallback == .series(["1.3", "1.5"]))
        // What arrived is not asked for before it is in the index either.
        inventory.record(uid: "1.2.2", status: 0)
        #expect(inventory.fallback == .series(["1.5"]))
        // The node named the rest as failed: no request brings it.
        inventory.recordPeerFailedUID("1.2.5", requestStatus: 0xC000)
        #expect(inventory.fallback == .series(["1.5"]))
        inventory.recordPeerFailedUID("1.2.6", requestStatus: 0xC000)
        #expect(inventory.fallback == .nothing && inventory.nothingLeftToAsk)
        inventory.finish()
    }

    @Test func theLevelAfterTheImageLevelIsTheNodesOwnRequestWithoutAListingOrForOneSeries() {
        let folder = Folder(), store = RetrieveInventoryStore()
        let unconfirmed = store.begin(study: "10.2", series: "", endpoint: "PACS", database: folder.path,
                                      instances: threeSeries(), confirmed: false)
        unconfirmed.updateImportedUIDs(["1.2.1"])
        #expect(unconfirmed.fallback == .whole)
        unconfirmed.finish()
        // A retrieve of one series asks that series, or nothing.
        let series = store.begin(study: "10.3", series: "1.3", endpoint: "PACS", database: folder.path,
                                 instances: listing(3), confirmed: true)
        series.updateImportedUIDs(["1.2.1"])
        #expect(series.fallback == .whole)
        series.record(uid: "1.2.2", status: 0)
        series.record(uid: "1.2.3", status: 0)
        #expect(series.fallback == .nothing)
        series.finish()
        // A series the node's rules leave out is not asked for.
        let ruled = store.begin(study: "10.4", series: "", endpoint: "PACS", database: folder.path,
                                instances: threeSeries(), confirmed: true)
        ruled.updateImportedUIDs(["1.2.1", "1.2.2"])
        ruled.exclude(series: ["1.4": ["Scout", "no scouts"]])
        #expect(ruled.fallback == .series(["1.5"]))
        ruled.finish()
    }

    @Test func whatTheNodeNamedInARequestItFailedIsNotAskedAgainInTheSameRetrieve() {
        let folder = Folder(), store = RetrieveInventoryStore()
        let inventory = store.begin(study: "11.1", series: "", endpoint: "PACS", database: folder.path,
                                    instances: threeSeries(), confirmed: true)
        inventory.updateImportedUIDs(["1.2.1", "1.2.2"])
        // Two requests the node failed, each naming its instance, and a third
        // that ended in the warning that some sub-operations failed: the
        // node tried them all, and names them again if asked again.
        inventory.recordPeerFailedUID("1.2.3", requestStatus: 0xC000)
        inventory.recordPeerFailedUID("1.2.5", requestStatus: 0xA900)
        inventory.recordPeerFailedUID("1.2.6", requestStatus: 0xB000)
        #expect(inventory.retrySeries(afterRound: 0, cancelled: false) == ["1.4": ["1.2.4"]])
        // A name without the status of its request, a cancellation, a
        // pending response and sub-operations refused for want of resources,
        // which may pass, keep the instance in the second pass.
        inventory.recordPeerFailedUID("1.2.4")
        inventory.recordPeerFailedUID("1.2.4", requestStatus: 0xFE00)
        inventory.recordPeerFailedUID("1.2.4", requestStatus: 0xFF00)
        inventory.recordPeerFailedUID("1.2.4", requestStatus: 0xA702)
        #expect(inventory.retrySeries(afterRound: 1, cancelled: false) == ["1.4": ["1.2.4"]])
        // They are still missing, and the retrieve is told incomplete.
        #expect(inventory.needsAttention && inventory.missingUIDs == ["1.2.3", "1.2.4", "1.2.5", "1.2.6"])
        inventory.finish()
        // The next retrieve knows them as what the node cannot send, as before.
        let next = store.begin(study: "11.1", series: "", endpoint: "PACS", database: folder.path,
                               instances: threeSeries(), confirmed: true)
        next.updateImportedUIDs(["1.2.1", "1.2.2"])
        #expect(next.retrySeries(afterRound: 0, cancelled: false).isEmpty && next.nothingLeftToAsk)
        // A forced retrieve asks for everything again.
        next.forgetPeerFailures()
        next.recordPeerFailedUID("1.2.3", requestStatus: 0xC000)
        next.forgetPeerFailures()
        #expect(next.retrySeries(afterRound: 0, cancelled: false).values.reduce(0) { $0 + $1.count } == 4)
        next.finish()
    }

    /// A node that ends a C-GET at its first failure, as the warning
    /// (0xB000) or the failure (0xC000) of that sub-operation, names it and
    /// counts every one it did not reach as failed. Two series stop so: the
    /// first, 7.1, at 7.2 with 7.7 and 7.8 unsent; the second, 7.3, at 7.3
    /// with 7.4 unsent. 7.1 was here; the series of 7.5 and 7.6 arrived.
    @Test(arguments: [UInt(0xB000), UInt(0xC000)])
    func aRequestThatStopsAtItsFirstFailureLeavesTheRestToBeAskedAgain(status: UInt) {
        let folder = Folder(), store = RetrieveInventoryStore()
        let series = ["1": "7.1", "2": "7.1", "7": "7.1", "8": "7.1", "3": "7.3", "4": "7.3", "5": "7.5", "6": "7.6"]
        let rows = series.keys.sorted().map { RetrieveListedInstance(sopInstanceUID: "7.\($0)", seriesInstanceUID: series[$0] ?? "") }
        let inventory = store.begin(study: "12.1", series: "", endpoint: "PACS", database: folder.path, instances: rows, confirmed: true)
        inventory.updateImportedUIDs(["7.1"])
        // The IMAGE level, as the C-GET answers it: the names, then the counts.
        func answer(asked: [String], completed: UInt, failed: UInt, named: [String]) {
            inventory.record(operation: "C-GET", status: status, completed: completed, failed: failed, warnings: 0, remaining: 0)
            for uid in named { inventory.recordPeerFailedUID(uid, requestStatus: status) }
            inventory.recordUnsent(requested: asked, series: "", status: status, failed: failed, remaining: 0, named: named)
        }
        answer(asked: ["7.2", "7.7", "7.8"], completed: 0, failed: 3, named: ["7.2"])
        inventory.record(uid: "7.5", status: 0)
        inventory.record(uid: "7.6", status: 0)
        answer(asked: ["7.3", "7.4"], completed: 0, failed: 2, named: ["7.3"])
        // What the node did not name is left to ask: the level after the
        // IMAGE level asks the two series, and the recovery what they still
        // miss, never what the node named.
        #expect(!inventory.nothingLeftToAsk)
        #expect(inventory.unsendableUIDs == ["7.2", "7.3"])
        #expect(inventory.fallback == .series(["7.1", "7.3"]))
        // The series level stops at the same failures and names them again.
        inventory.record(uid: "7.1", status: 0)
        inventory.record(operation: "C-GET", status: status, completed: 1, failed: 3, warnings: 0, remaining: 0)
        inventory.recordPeerFailedUID("7.2", requestStatus: status)
        inventory.record(operation: "C-GET", status: status, completed: 0, failed: 2, warnings: 0, remaining: 0)
        inventory.recordPeerFailedUID("7.3", requestStatus: status)
        #expect(inventory.retrySeries(afterRound: 0, cancelled: false) == ["7.1": ["7.7", "7.8"], "7.3": ["7.4"]])
        for uid in ["7.4", "7.7", "7.8"] { inventory.record(uid: uid, status: 0) }
        #expect(inventory.retrySeries(afterRound: 1, cancelled: false).isEmpty)
        #expect(inventory.nothingLeftToAsk && inventory.needsAttention)
        inventory.finish()
    }

    @Test func aPeerThatNamesNoFailureIsReadByItsCounts() {
        let folder = Folder(), store = RetrieveInventoryStore()
        let inventory = store.begin(study: "12.2", series: "", endpoint: "PACS", database: folder.path,
                                    instances: listing(3), confirmed: true)
        inventory.record(uid: "1.2.1", status: 0)
        // Without a list, the failed count names what did not arrive.
        inventory.recordUnsent(requested: ["1.2.1", "1.2.2", "1.2.3"], series: "", status: 0xB000, failed: 2, remaining: 0)
        #expect(inventory.unsendableUIDs == ["1.2.2", "1.2.3"] && inventory.nothingLeftToAsk)
        // An empty name is no name.
        let named = store.begin(study: "12.3", series: "", endpoint: "PACS", database: folder.path,
                                instances: listing(2), confirmed: true)
        named.recordUnsent(requested: ["1.2.1", "1.2.2"], series: "", status: 0xB000, failed: 2, remaining: 0, named: [""])
        #expect(named.unsendableUIDs == ["1.2.1", "1.2.2"])
        named.finish()
        inventory.finish()
    }

    @Test func theProgressOfAnOperationCountsWhatArrivedOfWhatItAskedFor() {
        let folder = Folder(), store = RetrieveInventoryStore()
        var rows = listing(4)
        rows[2].seriesInstanceUID = "1.4"
        rows[3].seriesInstanceUID = "1.4"
        let inventory = store.begin(study: "7.1", series: "", endpoint: "PACS", database: folder.path, instances: rows, confirmed: true)
        inventory.record(uid: "1.2.1", status: 0)
        inventory.record(uid: "1.2.3", status: 0)
        #expect(inventory.arrivals(requested: [], series: "") == [2, 4])
        #expect(inventory.arrivals(requested: [], series: "1.4") == [1, 2])
        #expect(inventory.arrivals(requested: ["1.2.1"], series: "") == [1, 1])
        inventory.exclude(series: ["1.4": ["Scout", "no scouts"]])
        #expect(inventory.scopeExpectedCount == 2 && inventory.arrivals(requested: [], series: "") == [1, 2])
        #expect(inventory.unreceivedSeries == ["1.3": ["1.2.2"]])
        inventory.finish()
    }

    @Test func aCopyUnderANewUIDStandsForTheInstanceItCameFrom() {
        let folder = Folder(), store = RetrieveInventoryStore()
        var rows = listing(2)
        rows[0].sopClassUID = "1.2.840.10008.5.1.4.1.1.2"
        rows[0].instanceNumber = " 7 "
        let inventory = store.begin(study: "8.1", series: "", endpoint: "PACS", database: folder.path, instances: rows, confirmed: true)
        inventory.record(uid: "9.9.1", status: 0, series: "1.3", sopClass: "1.2.840.10008.5.1.4.1.1.2", instanceNumber: "7")
        inventory.record(uid: "9.9.2", status: 0, sources: ["1.2.2"])
        inventory.updateImportedUIDs(["9.9.1", "9.9.2"])
        #expect(inventory.isComplete && inventory.unexpectedUIDs.isEmpty)
        #expect(inventory.sourceUIDs(ofDerived: ["9.9.1", "9.9.2", "x"]) == ["1.2.1", "1.2.2"])
        inventory.finish()
    }

    @Test func theWaitEndsOnceWhatArrivedIsHere() {
        let folder = Folder(), store = RetrieveInventoryStore()
        let inventory = store.begin(study: "9.1", series: "", endpoint: "PACS", database: folder.path, instances: listing(2), confirmed: true)
        inventory.updateImportedUIDs([])
        inventory.record(uid: "1.2.1", status: 0)
        inventory.record(uid: "1.2.2", status: 0)
        var refreshes = 0
        #expect(inventory.waitForReceivedImports(refreshing: {
            refreshes += 1
            if refreshes == 3 { inventory.updateImportedUIDs(["1.2.1", "1.2.2"]) }
        }, patience: 5, cancelled: { false }))
        #expect(refreshes == 3 && inventory.isComplete)
        inventory.updateImportedUIDs([])
        #expect(!inventory.waitForReceivedImports(refreshing: {}, patience: 5, cancelled: { true }))
        inventory.finish()
    }

    // Each look asks for a pass, which starts at once and ends quickly with
    // nothing to do. An instance that never reaches the index must still end
    // the wait: that pass is not an import worth waiting for.
    @Test func thePassEachLookAsksForDoesNotHoldTheWait() {
        let folder = Folder(), store = RetrieveInventoryStore()
        let inventory = store.begin(study: "9.1", series: "", endpoint: "PACS", database: folder.path, instances: listing(1), confirmed: true)
        inventory.updateImportedUIDs([])
        inventory.record(uid: "1.2.1", status: 0)
        var passEnds = 0.0
        var gaveUp = false
        let start = ProcessInfo.processInfo.systemUptime
        #expect(!inventory.waitForReceivedImports(refreshing: {
            passEnds = ProcessInfo.processInfo.systemUptime + 0.05
        }, importInProgress: {
            ProcessInfo.processInfo.systemUptime < passEnds
        }, patience: 0.5, cancelled: {
            gaveUp = ProcessInfo.processInfo.systemUptime - start > 5
            return gaveUp
        }))
        #expect(!gaveUp)
        inventory.finish()
    }

    @Test func anImportThatOutlastsTheLookKeepsTheWait() {
        let folder = Folder(), store = RetrieveInventoryStore()
        let inventory = store.begin(study: "9.1", series: "", endpoint: "PACS", database: folder.path, instances: listing(1), confirmed: true)
        inventory.updateImportedUIDs([])
        inventory.record(uid: "1.2.1", status: 0)
        let start = ProcessInfo.processInfo.systemUptime
        var imported = false
        #expect(inventory.waitForReceivedImports(refreshing: {
            if ProcessInfo.processInfo.systemUptime - start > 1 {
                inventory.updateImportedUIDs(["1.2.1"])
                imported = true
            }
        }, importInProgress: { true }, patience: 0.3, cancelled: { false }))
        #expect(imported)
        inventory.finish()
    }

    @Test func aManifestOfAnUnknownVersionIsNotRead() throws {
        let folder = Folder(), store = RetrieveInventoryStore()
        let path = RetrieveInventoryStore.path(study: "10.1", series: "", endpoint: "PACS", database: folder.path)
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(#"{"version":2,"study":"10.1","series":"","expected":{},"inventoryConfirmed":true}"#.utf8)
            .write(to: URL(fileURLWithPath: path))
        #expect(store.load(study: "10.1", series: "", endpoint: "PACS", database: folder.path) == nil)
    }
}

/// The summary a notice shows is the log's English, sentence by sentence,
/// through the catalogs of the user's language: every word of it passes
/// through the translation, and the identifiers and numbers go in as they are.
struct RetrieveInventorySummaryLanguageTests {
    /// A translation that marks each sentence it is asked for, and keeps
    /// its format: what is left outside the marks was not translated.
    private static func marked(_ key: String) -> String { "<" + key + ">" }

    /// What is left of `text` once each marked sentence is taken out, the
    /// ones a sentence holds as its argument first.
    private static func unmarked(_ text: String) -> String {
        var left = text
        while true {
            let next = left.replacingOccurrences(of: #"<[^<>]*>"#, with: "", options: .regularExpression)
            if next == left { return left }
            left = next
        }
    }

    private static func record(confirmed: Bool) -> RetrieveInventoryRecord {
        RetrieveInventoryRecord(study: "1.1", series: "", expected: confirmed ? ["1.1.1": "1.2", "1.1.2": "1.2", "1.1.3": "1.3"] : [:],
                                inventoryConfirmed: confirmed)
    }

    @Test func everyListingOfAnUnconfirmedInventoryIsTranslatedWhole() {
        for discovery in [nil, "failed", "cancelled", "in progress", "not supported", "not implemented", "empty"] {
            for status in [nil, 0xA900] as [Int?] {
                var record = Self.record(confirmed: false)
                record.discovery = discovery
                record.listingStatus = status
                record.imported = ["1.1.1"]
                let state = RetrieveInventoryState(record: record)
                #expect(state.summary(localized: { $0 }) == state.summary, "\(discovery ?? "none")")
                let shown = state.summary(localized: Self.marked)
                #expect(Self.unmarked(shown).trimmingCharacters(in: .whitespaces).isEmpty, "\(shown)")
                #expect(shown.hasPrefix("<Inventory unconfirmed: 1 local unique instances; 0 UIDs announced.>"), "\(shown)")
                if discovery == "not implemented" && status != nil {
                    #expect(shown.contains("(C-FIND status 0xA900).>"), "\(shown)")
                }
            }
        }
        var judged = Self.record(confirmed: false)
        judged.discovery = "empty"
        judged.completeness = RetrieveCountersVerdict(operations: 1, completed: 5, received: 5, indexed: 5, reported: 5)
        let shown = RetrieveInventoryState(record: judged).summary(localized: Self.marked)
        #expect(Self.unmarked(shown).trimmingCharacters(in: .whitespaces).isEmpty, "\(shown)")
        #expect(shown.hasSuffix("<Completeness was judged by the server's counters, not by an inventory: 5 sub-operations completed, none failed, with a warning or left; 5 instances arrived, all of them in the index.>"))
    }

    @Test func aConfirmedInventoryWithEveryDetailIsTranslatedWhole() {
        var record = Self.record(confirmed: true)
        record.imported = ["1.1.1"]
        record.reported = 5
        record.seriesReported = ["1.2": 2, "1.3": 1, "1.4": 2]
        record.seriesListed = ["1.2": 2, "1.3": 1]
        record.tlsUntrusted = ["1.1.2": "untrusted"]
        record.peerFailed = ["1.1.3"]
        record.sopClasses = ["1.1.3": "1.2.840.10008.5.1.4.1.1.2"]
        record.unoffered = ["1.1.3"]
        record.excluded = ["1.9": ["Scout", "scout"]]
        let state = RetrieveInventoryState(record: record)
        let english = state.summary
        #expect(state.summary(localized: { $0 }) == english)
        for fragment in ["Incomplete: 1 of 3 unique instances imported; 2 missing (1 the server cannot send)",
                         "1 not retrieved because the server's certificate is not trusted.",
                         "Not sent by the server: 1 of 1.2.840.10008.5.1.4.1.1.2, a class this retrieve does not offer to receive.",
                         "1 series left out by the node's rules, intentionally: \"Scout\" (rule \"scout\").",
                         "The server reports 5: 2 it counts but does not list (1 series with no instances listed)."] {
            #expect(english.contains(fragment), "\(english)")
        }
        let shown = state.summary(localized: Self.marked)
        // Only the separators of the sentences and of the lists are left.
        #expect(Self.unmarked(shown).allSatisfy { " ;,".contains($0) }, "\(shown)")
        #expect(shown.contains("<\"Scout\" (rule \"scout\")>") && shown.contains("<1 of 1.2.840.10008.5.1.4.1.1.2, a class this retrieve does not offer to receive>"))
    }

    @Test func eachStandingOfAConfirmedInventoryIsOneSentence() {
        var complete = Self.record(confirmed: true)
        complete.imported = ["1.1.1", "1.1.2", "1.1.3"]
        var satisfied = Self.record(confirmed: true)
        satisfied.imported = ["1.1.1", "1.1.2"]
        satisfied.peerFailed = ["1.1.3"]
        var leftOut = Self.record(confirmed: true)
        leftOut.excluded = ["1.2": ["Scout", "scout"], "1.3": ["Localizer", "localizer"]]
        for (record, start) in [(complete, "Complete: 3 of 3"), (satisfied, "Complete but for expected absences: 2 of 3"),
                                (leftOut, "Not retrieved: the node's rules leave out every series: 0 of 3")] {
            let state = RetrieveInventoryState(record: record)
            #expect(state.summary.hasPrefix(start), "\(state.summary)")
            let shown = state.summary(localized: Self.marked)
            #expect(shown.hasPrefix("<" + start), "\(shown)")
            #expect(Self.unmarked(shown).allSatisfy { " ;,".contains($0) }, "\(shown)")
        }
    }

    private static let listener = RetrieveInventoryState.MoveDestinationAddress(title: "MACD", port: "11112")

    /// A confirmed inventory of three instances whose last request is a
    /// C-MOVE the server answered with `status` and `completed`.
    private static func moved(status: UInt, completed: UInt, failed: UInt = 0, operation: String = "C-MOVE") -> RetrieveInventoryRecord {
        var record = Self.record(confirmed: true)
        record.peerResponses = [["operation": operation, "status": String(status), "completed": String(completed),
                                 "failed": String(failed), "warnings": "0", "remaining": "0"]]
        return record
    }

    @Test func aMoveTheServerCouldNotSendIsIncompleteAndSaysWhatTheServerNeeds() {
        var record = Self.moved(status: 0xA702, completed: 0, failed: 3)
        var state = RetrieveInventoryState(record: record)
        // The server named all three as failed under 0xA702: they are
        // missing, not absences to expect, and the summary says why.
        for uid in record.expected.keys { state.recordPeerFailedUID(uid, requestStatus: 0xA702) }
        #expect(state.unsendableUIDs.isEmpty && !state.isSatisfied && !state.nothingLeftToAsk)
        #expect(state.rejectedUIDs.count == 3 && state.missingUIDs.count == 3)
        #expect(state.nothingArrivedAnswer == .couldNotSend(failed: 3))
        let english = state.summary(localized: { $0 }, listener: Self.listener)
        #expect(english.hasPrefix("Incomplete: 0 of 3 unique instances imported; 3 missing (0 the server cannot send)"), "\(english)")
        #expect(english.hasSuffix(" The server answered that it could not send the 3 instances (status 0xA702), as when it cannot reach this computer: in the server's Locations, the node with the AE title MACD needs the address of this computer and the port 11112."), "\(english)")
        let shown = state.summary(localized: Self.marked, listener: Self.listener)
        #expect(Self.unmarked(shown).allSatisfy { " ;,".contains($0) }, "\(shown)")
        // Unnamed, the count says the same.
        record = Self.moved(status: 0xA702, completed: 0, failed: 3)
        state = RetrieveInventoryState(record: record)
        let onlyUnoffered = state.recordUnsent(requested: [], series: "", status: 0xA702, failed: 3, remaining: 0)
        #expect(!onlyUnoffered)
        #expect(state.unsendableUIDs.isEmpty && !state.isSatisfied && state.rejectedUIDs.count == 3)
    }

    @Test func whatTheServerDeferredIsAskedAgainUntilItFailsItForGood() {
        let folder = Folder(), store = RetrieveInventoryStore()
        let inventory = store.begin(study: "13.1", series: "", endpoint: "PACS", database: folder.path,
                                    instances: listing(3), confirmed: true)
        inventory.updateImportedUIDs(["1.2.1"])
        inventory.recordPeerFailedUID("1.2.2", requestStatus: 0xA702)
        inventory.recordPeerFailedUID("1.2.3", requestStatus: 0)
        #expect(inventory.retrySeries(afterRound: 0, cancelled: false).values.reduce(0) { $0 + $1.count } == 2)
        #expect(!inventory.isSatisfied && inventory.unsendableUIDs.isEmpty)
        // Failed for good later, it becomes an absence to expect, and a
        // deferral after that does not take it back.
        inventory.recordPeerFailedUID("1.2.2", requestStatus: 0xC000)
        inventory.recordPeerFailedUID("1.2.2", requestStatus: 0xA702)
        #expect(inventory.unsendableUIDs == ["1.2.2"] && !inventory.isSatisfied)
        inventory.finish()
        // The next retrieve asks again for what was only deferred.
        let next = store.begin(study: "13.1", series: "", endpoint: "PACS", database: folder.path,
                               instances: listing(3), confirmed: true)
        next.updateImportedUIDs(["1.2.1"])
        #expect(next.retrySeries(afterRound: 0, cancelled: false).values.flatMap { $0 } == ["1.2.3"])
        next.forgetPeerFailures()
        #expect(next.rejectedUIDs.isEmpty)
        next.finish()
    }

    @Test func aMoveTheServerCouldNotAddressSaysWhatTheServerNeeds() {
        let state = RetrieveInventoryState(record: Self.moved(status: 0xA801, completed: 0))
        #expect(state.nothingArrivedAnswer == .unknownDestination)
        let english = state.summary(localized: { $0 }, listener: Self.listener)
        #expect(english.hasSuffix(" The server answered that it does not know this computer as a destination (status 0xA801): in the server's Locations, a node needs the AE title MACD, the address of this computer and the port 11112."), "\(english)")
        let shown = state.summary(localized: Self.marked, listener: Self.listener)
        #expect(Self.unmarked(shown).allSatisfy { " ;,".contains($0) }, "\(shown)")
    }

    @Test func aMoveTheServerSentElsewhereSaysWhereToLook() {
        for status in [0, 0xB000] as [UInt] {
            let state = RetrieveInventoryState(record: Self.moved(status: status, completed: 3))
            #expect(state.nothingArrivedAnswer == .sentElsewhere(completed: 3))
            let english = state.summary(localized: { $0 }, listener: Self.listener)
            #expect(english.hasSuffix(" The server says it sent 3 instances, but none arrived at this computer's listener: on the server, the node with the AE title MACD points to another computer, or another node has the same AE title."), "\(english)")
            let shown = state.summary(localized: Self.marked, listener: Self.listener)
            #expect(Self.unmarked(shown).allSatisfy { " ;,".contains($0) }, "\(shown)")
        }
    }

    @Test func noSentenceOnTheAnswerWhenSomethingArrivedOrTheAnswerSaysNothing() {
        var arrived = Self.moved(status: 0, completed: 3)
        arrived.received = ["1.1.1": 1]
        var imported = Self.moved(status: 0xA801, completed: 0)
        imported.imported = ["1.1.2"]
        var unconfirmed = Self.moved(status: 0xA801, completed: 0)
        unconfirmed.inventoryConfirmed = false
        var earlierMove = Self.moved(status: 0xA801, completed: 0)
        earlierMove.peerResponses?.append(["operation": "C-GET", "status": "0", "completed": "0", "failed": "0",
                                           "warnings": "0", "remaining": "0"])
        let records = [arrived, imported, unconfirmed, earlierMove, Self.moved(status: 0, completed: 0),
                       Self.moved(status: 0xA701, completed: 0), Self.moved(status: 0xA801, completed: 0, operation: "C-GET"),
                       Self.moved(status: 0xA702, completed: 0), Self.moved(status: 0xA702, completed: 1, failed: 2),
                       Self.record(confirmed: true)]
        for record in records {
            let state = RetrieveInventoryState(record: record)
            #expect(state.nothingArrivedAnswer == nil, "\(record.peerResponses ?? [])")
            let english = state.summary(localized: { $0 }, listener: Self.listener)
            #expect(!english.contains("MACD"), "\(english)")
        }
    }
}
