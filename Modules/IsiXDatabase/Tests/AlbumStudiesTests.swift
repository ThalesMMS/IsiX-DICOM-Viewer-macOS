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
import IsiXDatabase
import Testing

@MainActor @Suite struct AlbumStudiesTests {

    /// The albums and the studies of a database, in a SQLite file, which
    /// answers the request for the albums as the database's does.
    private final class Store {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)

        init() throws {
            func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
                let made = NSAttributeDescription()
                (made.name, made.attributeType, made.isOptional) = (name, type, true)
                return made
            }
            func many(_ name: String, to destination: NSEntityDescription) -> NSRelationshipDescription {
                let made = NSRelationshipDescription()
                (made.name, made.destinationEntity, made.isOptional) = (name, destination, true)
                (made.minCount, made.maxCount, made.deleteRule) = (0, 0, .nullifyDeleteRule)
                return made
            }
            let album = NSEntityDescription(), study = NSEntityDescription()
            (album.name, study.name) = ("Album", "Study")
            let studies = many("studies", to: study), albums = many("albums", to: album)
            (studies.inverseRelationship, albums.inverseRelationship) = (albums, studies)
            album.properties = [attribute("name", .stringAttributeType), attribute("smartAlbum", .booleanAttributeType), studies]
            study.properties = [attribute("name", .stringAttributeType), albums]
            let model = NSManagedObjectModel()
            model.entities = [album, study]
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
            try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: folder.appendingPathComponent("Database.sql"))
            context.persistentStoreCoordinator = coordinator
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func album(_ name: String, smart: Bool?) -> NSManagedObject {
            let made = NSEntityDescription.insertNewObject(forEntityName: "Album", into: context)
            made.setValue(name, forKey: "name")
            made.setValue(smart, forKey: "smartAlbum")
            return made
        }

        func study() -> NSManagedObject { NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) }
    }

    private func count(_ album: NSManagedObject) -> Int { album.mutableSetValue(forKey: "studies").count }

    @Test func aCopiedDiscGoesIntoAnAlbumAndNotIntoASmartOne() throws {
        let store = try Store()
        let smart = store.album("Today CT", smart: true), plain = store.album("Teaching", smart: false), old = store.album("Old", smart: nil)
        let studies = [store.study(), store.study()]
        #expect(!AlbumStudies.add(studies, to: smart))
        #expect(count(smart) == 0)
        for album in [plain, old] {
            #expect(AlbumStudies.add([studies[0]], to: album))
            #expect(AlbumStudies.add(studies, to: album))
            #expect(!AlbumStudies.add(studies, to: album))
            #expect(count(album) == 2)
        }
    }

    /// As the automatic cleanup reads whether a study is in an album.
    private func spaceCandidates(_ studies: [NSManagedObject], now: Date) throws -> [Int] {
        let rows = studies.enumerated().map { index, study in
            CleanupStudyRow(id: index, patientUID: "\(index)", date: now - 9_000_000, dateOpened: nil, dateAdded: now - 9_000_000,
                            isLocked: false, isInAlbum: study.mutableSetValue(forKey: "albums").count > 0)
        }
        return try AutoCleanupPolicy.spaceCandidates(in: rows, preferences: AutoCleanupPreferences(), now: now).map(\.id).sorted()
    }

    @Test func opensADatabaseWithStudiesTiedToASmartAlbum() throws {
        let store = try Store()
        let smart = store.album("Today CT", smart: true), plain = store.album("Teaching", smart: false)
        let studies = [store.study(), store.study(), store.study()]
        smart.mutableSetValue(forKey: "studies").addObjects(from: [studies[0], studies[1]])
        #expect(AlbumStudies.add([studies[1]], to: plain))
        try store.context.save()
        #expect(try spaceCandidates(studies, now: Date()) == [2])

        #expect(try AlbumStudies.releaseFromSmartAlbums(in: store.context) == 1)
        try store.context.save()
        store.context.reset()
        let albums = try store.context.fetch(NSFetchRequest<NSManagedObject>(entityName: "Album"))
        #expect(albums.map(count).sorted() == [0, 1])
        #expect(try AlbumStudies.releaseFromSmartAlbums(in: store.context) == 0)
        let kept = try store.context.fetch(NSFetchRequest<NSManagedObject>(entityName: "Study"))
        #expect(try spaceCandidates(kept, now: Date()).count == 2)
    }
}
