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
@testable import IsiXDICOMNetwork

/// What a retrieve left out, kept by study: the mark of the study list and the
/// notice before a study leaves incomplete.
struct IncompleteStudiesTests {

    /// A database folder of its own, removed at the end.
    private final class Folder {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("isix-incomplete-\(UUID().uuidString)", isDirectory: true).path
        deinit { try? FileManager.default.removeItem(atPath: path) }
    }

    /// Series 1.3 with the instances `first` to 8, and 1.4 with 9 to 12.
    private func listing(_ first: Int = 1) -> [RetrieveListedInstance] {
        (first...12).map { RetrieveListedInstance(sopInstanceUID: "1.2.\($0)", seriesInstanceUID: $0 <= 8 ? "1.3" : "1.4") }
    }

    /// A retrieve of the study 1.1, or of one of its series, that ends with
    /// the instances `here` in the database.
    @discardableResult
    private func retrieve(_ store: RetrieveInventoryStore, _ folder: Folder, series: String = "", from endpoint: String = "PACS@localhost:104",
                          _ instances: [RetrieveListedInstance]? = nil, confirmed: Bool = true, here: ClosedRange<Int>,
                          _ during: (RetrieveInventory) -> Void = { _ in }) -> RetrieveInventory {
        let listed = instances ?? listing().filter { series.isEmpty || $0.seriesInstanceUID == series }
        let inventory = store.begin(study: "1.1", series: series, endpoint: endpoint, database: folder.path, instances: listed, confirmed: confirmed)
        during(inventory)
        inventory.updateImportedUIDs(here.map { "1.2.\($0)" })
        inventory.finish()
        return inventory
    }

    private func mark(_ folder: Folder) -> IncompleteStudy.Mark? {
        // A store of its own reads what another left on disk, as the next launch does.
        IncompleteStudyStore().study("1.1", database: folder.path)?.mark
    }

    @Test func aRetrieveThatLeavesInstancesOutMarksItsStudy() throws {
        let folder = Folder(), store = RetrieveInventoryStore()
        retrieve(store, folder, here: 1...8)
        let mark = try #require(mark(folder))
        #expect(mark.here == 8 && mark.expected == 12 && mark.missingCount == 4)
        #expect(mark.missing == ["1.4": ["1.2.9", "1.2.10", "1.2.11", "1.2.12"]])
        // A selection that leaves the incomplete series out misses nothing.
        #expect(mark.missingCount(ofSeries: ["1.3"], wholeStudy: false) == 0)
        #expect(mark.missingCount(ofSeries: ["1.4"], wholeStudy: false) == 4)
        #expect(mark.missingCount(ofSeries: ["1.3"], wholeStudy: true) == 4)
        #expect(IncompleteStudyStore().studies(database: folder.path).map(\.study) == ["1.1"])
    }

    @Test func whatIsNotToArriveIsNotMissing() {
        let store = RetrieveInventoryStore()
        // A node that lists no instance.
        let unlisted = Folder()
        retrieve(store, unlisted, [], confirmed: false, here: 1...8)
        #expect(mark(unlisted) == nil)
        // Instances the node cannot send, or of classes this end does not take.
        let unsendable = Folder()
        var rows = listing()
        rows[8].offered = false
        retrieve(store, unsendable, rows, here: 1...8) { inventory in
            for i in 10...12 { inventory.recordPeerFailedUID("1.2.\(i)", requestStatus: 0xB000) }
        }
        #expect(mark(unsendable) == nil)
        // A series the node's rules leave out.
        let excluded = Folder()
        retrieve(store, excluded, here: 1...8) { $0.exclude(series: ["1.4": ["Dose", "dose"]]) }
        #expect(mark(excluded) == nil)
        // Of those and of others, the others are.
        let some = Folder()
        retrieve(store, some, rows, here: 1...8)
        #expect(mark(some)?.missingCount == 3 && mark(some)?.expected == 11)
    }

    @Test func imagesDeletedLaterAreNotMissing() {
        let folder = Folder(), store = RetrieveInventoryStore()
        let inventory = retrieve(store, folder, here: 1...12)
        #expect(mark(folder) == nil)
        inventory.updateImportedUIDs((1...5).map { "1.2.\($0)" })
        #expect(mark(folder) == nil)
        // Nor those of a study already marked, which keeps its count.
        retrieve(store, folder, here: 1...8)
        store.incompleteStudies.arrived(["1.2.1"], study: "1.1", database: folder.path)
        #expect(mark(folder)?.here == 8 && mark(folder)?.missingCount == 4)
    }

    @Test func theMarkGoesWhenTheInstancesArrive() {
        let folder = Folder(), store = RetrieveInventoryStore()
        retrieve(store, folder, here: 1...8)
        // By an import, some and then the others.
        #expect(store.incompleteStudies.arrived(["1.2.9", "1.2.10", "7.7"], study: "1.1", database: folder.path))
        #expect(mark(folder)?.here == 10 && mark(folder)?.expected == 12)
        #expect(store.incompleteStudies.arrived(["1.2.11", "1.2.12"], study: "1.1", database: folder.path))
        #expect(mark(folder) == nil && IncompleteStudyStore().studies(database: folder.path).isEmpty)
        // By another retrieve, of the study from another node or of the series alone.
        retrieve(store, folder, here: 1...8)
        retrieve(store, folder, from: "OTHER@localhost:105", here: 1...12)
        #expect(mark(folder) == nil)
        retrieve(store, folder, here: 1...8)
        retrieve(store, folder, series: "1.4", here: 9...12)
        #expect(mark(folder) == nil)
        // With the study.
        retrieve(store, folder, here: 1...8)
        store.incompleteStudies.forget(study: "1.1", database: folder.path)
        #expect(IncompleteStudyStore().study("1.1", database: folder.path) == nil)
    }

    @Test func aDismissedMarkComesBackOnlyForSomethingElse() {
        let folder = Folder(), store = RetrieveInventoryStore()
        retrieve(store, folder, here: 1...8)
        store.incompleteStudies.dismiss(study: "1.1", database: folder.path)
        #expect(mark(folder) == nil)
        // An auto-query asks again, and the node leaves out the same.
        retrieve(store, folder, here: 1...9)
        #expect(mark(folder) == nil)
        retrieve(store, folder, here: 1...7)
        #expect(mark(folder)?.missingCount == 5)
    }

    @Test func seriesRetrievedByThemselvesAddUp() {
        let folder = Folder(), store = RetrieveInventoryStore()
        retrieve(store, folder, series: "1.3", here: 1...6)
        retrieve(store, folder, series: "1.4", here: 9...11)
        #expect(mark(folder)?.here == 9 && mark(folder)?.expected == 12)
        // The study has 500 images of other series: they are here too.
        let among = mark(folder)?.counting(imagesOfStudy: 509)
        #expect(among?.here == 509 && among?.expected == 512 && among?.missingCount == 3)
        // The whole study from the same node then says it all.
        retrieve(store, folder, here: 1...11)
        #expect(mark(folder)?.here == 11 && mark(folder)?.expected == 12)
        #expect(mark(folder)?.counting(imagesOfStudy: 509) == mark(folder))
        #expect(IncompleteStudyStore().study("1.1", database: folder.path)?.retrieves.count == 1)
        // And one of its series, asked for again, is counted in it.
        retrieve(store, folder, series: "1.4", here: 9...10)
        #expect(mark(folder)?.here == 10 && mark(folder)?.expected == 12)
    }

    @Test func aChangeIsToldOnceWithItsDatabase() {
        let folder = Folder(), store = RetrieveInventoryStore()
        final class Told: @unchecked Sendable { var databases: [String] = [] }
        let told = Told(), path = folder.path
        let observer = NotificationCenter.default.addObserver(forName: IncompleteStudyStore.didChangeNotification, object: nil, queue: nil) { note in
            if let database = note.userInfo?["database"] as? String, database == path { told.databases.append(database) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        retrieve(store, folder, here: 1...12)
        #expect(told.databases.isEmpty)
        retrieve(store, folder, here: 1...8)
        retrieve(store, folder, here: 1...8)
        #expect(told.databases == [path])
    }
}
