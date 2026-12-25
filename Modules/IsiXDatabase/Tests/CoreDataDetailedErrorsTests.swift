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
import Testing
import IsiXDatabase

@Suite struct CoreDataDetailedErrorsTests {
    /// The error Core Data itself makes for an object that lacks `count` values it needs.
    @MainActor private func refusal(missing count: Int) throws -> NSError {
        let entity = NSEntityDescription(), model = NSManagedObjectModel()
        entity.name = "Account"
        entity.properties = (0..<count).map { index in
            let made = NSAttributeDescription()
            made.name = "value\(index)"
            made.attributeType = .stringAttributeType
            made.isOptional = false
            return made
        }
        model.entities = [entity]
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let account = NSManagedObject(entity: entity, insertInto: context)
        return try #require(#expect(throws: (any Error).self) { try account.validateForInsert() }) as NSError
    }

    @Test @MainActor func severalRefusedValuesAreEachRead() throws {
        let error = try refusal(missing: 2)
        #expect(error.code == NSValidationMultipleErrorsError)
        #expect(error.coreDataDetails.map(\.code) == [NSValidationMissingMandatoryPropertyError, NSValidationMissingMandatoryPropertyError])
    }

    @Test @MainActor func aSingleErrorHasNoDetails() throws {
        #expect(try refusal(missing: 1).coreDataDetails.isEmpty)
    }
}
