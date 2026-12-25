//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import Testing
import IsiXDatabase

@Suite struct SharedIndexRowsTests {

    /// Images saved in a copy of an index of its own.
    @MainActor private func copy(images count: Int) throws -> (context: NSManagedObjectContext, rows: [NSManagedObjectID]) {
        let context = try makeDatabaseContext()
        let images = (0..<count).map { _ in NSEntityDescription.insertNewObject(forEntityName: "Image", into: context) }
        try context.save()
        return (context, images.map(\.objectID))
    }

    @Test @MainActor func whatIsKnownOfARowIsOfItsCopyOfTheIndex() throws {
        let rows = SharedIndexRows<String>()
        let first = try copy(images: 3)
        rows.set("803.dcm", of: first.rows.prefix(2))
        #expect(first.rows.map { rows[$0] } == ["803.dcm", "803.dcm", nil])
        rows.set("1303.dcm", of: first.rows.prefix(1))
        #expect(first.rows.map { rows[$0] } == ["1303.dcm", "803.dcm", nil])
        // An update brings another copy, whose rows have the same numbers.
        let second = try copy(images: 3)
        #expect(second.rows.map { rows[$0] } == [nil, nil, nil])
        rows.set("7.dcm", of: second.rows.suffix(1))
        #expect(first.rows.map { rows[$0] } == ["1303.dcm", "803.dcm", nil])
        #expect(second.rows.map { rows[$0] } == [nil, nil, "7.dcm"])
    }

    @Test @MainActor func aRowThatIsNotSavedIsOfNoCopy() throws {
        let rows = SharedIndexRows<Bool>()
        let context = try makeDatabaseContext()
        let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context)
        rows.set(true, of: [image.objectID])
        #expect(rows[image.objectID] == nil)
    }

    @Test func theAlbumOfAnEditIsAKeyOfItsStudy() throws {
        let row = SharedAlbum.row(try #require(URL(string: "x-coredata://5A/Album/p3"))), named = SharedAlbum.named("Álbum row 3")
        for album in [row, named] { #expect(SharedAlbum(key: album.key) == album) }
        #expect(row.parameter == ("albumUID", "x-coredata://5A/Album/p3") && named.parameter == ("albumName", "Álbum row 3"))
        for key in ["comment", "stateText", "lockedStudy", "albums"] { #expect(SharedAlbum(key: key) == nil) }
        // Put in and then taken out before the update: only the last waits.
        func edit(_ album: SharedAlbum, _ isMember: Bool) -> SharedRowEdit {
            SharedRowEdit(instance: Data([1]), frame: 0, row: .study, key: album.key, value: .number(NSNumber(value: isMember)))
        }
        var edits = SharedRowEdits()
        for each in [edit(row, true), edit(named, true), edit(row, false)] { edits.add(each) }
        #expect(edits.take() == [edit(named, true), edit(row, false)])
    }
}
