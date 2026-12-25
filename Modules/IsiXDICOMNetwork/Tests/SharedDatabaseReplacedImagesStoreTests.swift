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

@Suite struct SharedDatabaseReplacedImagesStoreTests {
    typealias Queue = SharedDatabaseReplacedImagesQueue

    private func image(_ number: Int) -> Queue.Image {
        let uids = SharedDatabaseReplacedImages.Image.Identifiers(series: "1.2.1", instance: "9.\(number)")
        return .init(path: "/db/\(number).dcm", image: .init(former: uids, new: uids), studyInstanceUID: "1.2", patientUID: "A")
    }

    /// A folder for one server; `run` is its store as another run of the application opens it.
    private func inFolder(_ body: (_ folder: URL, _ run: (Set<String>) -> SharedDatabaseReplacedImagesStore) -> Void) {
        let folder = URL.temporaryDirectory.appending(path: "replaced-images-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        body(folder) { SharedDatabaseReplacedImagesStore(directory: folder, waiting: $0) }
    }

    @Test func theImagesToTakeOutOutliveTheRun() {
        inFolder { folder, run in
            let first = run([])
            for number in 1...3 { first.add(image(number), goingTo: "1.2", patientUID: "B") }
            // The server is away: the files of two wait on disk, the third was never written there.
            #expect(first.filed([]).isEmpty)
            let second = run(["/db/1.dcm", "/db/2.dcm"])
            #expect(!second.hasArrived && second.filed([]).isEmpty, "an image is taken out before its file arrived")
            // It fails again, and one arrives at the run after.
            let third = run(["/db/1.dcm", "/db/2.dcm"])
            #expect(third.filed(["/db/1.dcm", "/db/3.dcm"]) == [image(1)])
            // That run ends before the answer.
            let fourth = run(["/db/2.dcm"])
            #expect(fourth.hasArrived && fourth.filed(["/db/2.dcm"]) == [image(1), image(2)])
            fourth.ended([image(1), image(2)], answered: false)
            #expect(fourth.hasArrived)
            let fifth = run([])
            let all = fifth.filed([])
            #expect(all == [image(1), image(2)])
            fifth.ended(all, answered: true)
            #expect(!fifth.hasArrived && !run([]).hasArrived)
            #expect((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) == [], "what was done stays on disk")
        }
    }

    @Test func theDatabasesOfAServerShareItsStore() {
        inFolder { folder, _ in
            let store = SharedDatabaseReplacedImagesStore.opened(in: folder, waiting: [])
            store.add(image(1), goingTo: "1.2", patientUID: "B")
            // Opened again while the file is on its way, which does not wait on disk yet.
            let again = SharedDatabaseReplacedImagesStore.opened(in: folder, waiting: [])
            #expect(again === store && again.filed(["/db/1.dcm"]) == [image(1)])
            #expect(SharedDatabaseReplacedImagesStore.opened(in: folder.appending(path: "other"), waiting: []) !== store)
            #expect(SharedDatabaseReplacedImagesStore.opened(in: nil, waiting: []) !== SharedDatabaseReplacedImagesStore.opened(in: nil, waiting: []))
        }
    }
}
