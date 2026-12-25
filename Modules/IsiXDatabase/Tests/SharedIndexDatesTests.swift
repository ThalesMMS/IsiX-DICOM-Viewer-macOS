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
import IsiXDatabase

@Suite struct SharedIndexDatesTests {
    /// The dates of a client whose index has the date 10.
    private func opened() -> SharedIndexDates {
        var dates = SharedIndexDates()
        dates.downloaded(to: "/a.sql", dated: 10)
        dates.opened("/a.sql")
        return dates
    }

    private func downloads(_ dates: inout SharedIndexDates, _ date: TimeInterval, editsWait: Bool = false) -> Bool {
        dates.needsDownload(serverDate: date, editsWait: editsWait)
    }

    @Test func anIndexOfTheSameDateIsDownloadedOnlyOnceInSoManyUpdates() {
        var dates = opened()
        let answers = (0..<SharedIndexDates.updatesPerDownload).map { _ in downloads(&dates, 10) }
        #expect(answers == Array(repeating: false, count: SharedIndexDates.updatesPerDownload - 1) + [true])
        // It stays due until an index is opened.
        #expect(downloads(&dates, 10) == true)
        dates.downloaded(to: "/b.sql", dated: 10)
        dates.opened("/b.sql")
        #expect(downloads(&dates, 10) == false)
    }

    @Test func anotherDateOrEditsThatWaitDownloadIt() {
        var dates = opened()
        #expect(downloads(&dates, 11) == true)
        #expect(downloads(&dates, 9) == true)
        #expect(downloads(&dates, 10, editsWait: true) == true)
        var none = SharedIndexDates()
        #expect(downloads(&none, 0) == true)
    }

    @Test func anIndexOpenViewersDroppedIsDownloadedAgain() {
        var dates = opened()
        dates.downloaded(to: "/b.sql", dated: 11)
        #expect(downloads(&dates, 11) == true)
        dates.opened("/b.sql")
        #expect(downloads(&dates, 11) == false)
        // Another download ended before this one was opened: its date is not known.
        dates.downloaded(to: "/d.sql", dated: 13)
        dates.opened("/c.sql")
        #expect(downloads(&dates, 13) == true)
    }

    @Test func aServerDatesItsIndexByTheLastSaveToo() throws {
        let index = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("index".utf8).write(to: index)
        defer { try? FileManager.default.removeItem(at: index) }
        func save(at seconds: TimeInterval) throws {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceReferenceDate: seconds)], ofItemAtPath: index.path)
        }
        try save(at: 1_000)
        #expect(SharedIndexDates.date(lastImport: 2_000, indexAt: index.path) == 2_000)
        // A comment, a lock, an album or a deletion saves the index, and is no import.
        try save(at: 3_000)
        #expect(SharedIndexDates.date(lastImport: 2_000, indexAt: index.path) == 3_000)
        #expect(SharedIndexDates.date(lastImport: 2_000, indexAt: index.path + ".none") == 2_000)
        #expect(SharedIndexDates.date(lastImport: 2_000, indexAt: nil) == 2_000)
    }
}
