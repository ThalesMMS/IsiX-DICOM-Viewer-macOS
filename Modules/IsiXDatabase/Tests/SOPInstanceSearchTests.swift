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
@testable import IsiXDatabase
import Testing

/// A link to one image finds it among the series of its class, in the store of
/// a database: SQLite, which has to answer the predicate itself.
@MainActor struct SOPInstanceSearchTests {
    private static let ct = "1.2.840.10008.5.1.4.1.1.2", mr = "1.2.840.10008.5.1.4.1.1.4"

    /// Six CT series and one MR series of four images each: image 40 + n is
    /// image n of the MR series; one CT image is stored with a zero byte after it.
    private func withDatabase(_ body: (NSManagedObjectContext) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sop-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try makeDatabaseContext(at: folder.appendingPathComponent("Database.sql"))
        for number in 0..<7 {
            let series = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context)
            series.setValue(number == 6 ? Self.mr : Self.ct, forKey: "seriesSOPClassUID")
            for instance in 0..<4 {
                let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context)
                let encoded = number == 6 ? Data([0x23, 0x40 + UInt8(instance)]) : Data([0x23, UInt8(number * 4 + instance + 1)])
                image.setValue(number == 3 && instance == 2 ? encoded + [0] : encoded, forKey: "compressedSopInstanceUID")
                image.setValue(number * 4 + instance, forKey: "instanceNumber")
                image.setValue(series, forKey: "series")
            }
        }
        try context.save()
        context.reset()
        try body(context)
        if let store = context.persistentStoreCoordinator?.persistentStores.first {
            context.reset()
            try context.persistentStoreCoordinator?.remove(store)
        }
    }

    private func number(of encoded: [UInt8], _ sopClassUID: String, in context: NSManagedObjectContext) throws -> Int? {
        try SOPInstanceSearch.image(encoded: Data(encoded), sopClassUID: sopClassUID, in: context)?.value(forKey: "instanceNumber") as? Int
    }

    @Test func theImageIsFoundInWhicheverFormItIsStored() throws {
        try withDatabase { context in
            let found = [try number(of: [0x23, 22], Self.ct, in: context), try number(of: [0x23, 0x41], Self.mr, in: context)]
            #expect(found == [21, 25])
            let terminated = try number(of: [0x23, 15], Self.ct, in: context)
            #expect(terminated == 14, "stored with a zero byte at the end")
        }
    }

    @Test func anImageThatIsNotThereOrOfAnotherClassIsNotFound() throws {
        try withDatabase { context in
            let absent = try number(of: [0x23, 0x7F], Self.ct, in: context), otherClass = try number(of: [0x23, 0x41], Self.ct, in: context)
            #expect(absent == nil && otherClass == nil)
            let unnamed = try number(of: [], Self.ct, in: context)
            #expect(unnamed == nil, "a link that names no instance")
        }
    }

    @Test func noOtherImageIsRead() throws {
        try withDatabase { context in
            let found = try SOPInstanceSearch.image(encoded: Data([0x23, 22]), sopClassUID: Self.ct, in: context)
            #expect(found != nil && context.registeredObjects.filter { $0.entity.name == "Image" }.count == 1)
            context.reset()
            let absent = try SOPInstanceSearch.image(encoded: Data([0x23, 0x7F]), sopClassUID: Self.ct, in: context)
            #expect(absent == nil && context.registeredObjects.isEmpty)
        }
    }
}
