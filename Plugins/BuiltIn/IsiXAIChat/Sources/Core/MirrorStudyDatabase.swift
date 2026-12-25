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

// A `StudyDatabase` for a host that hands out copies of its records instead of its Core Data
// store: IsiX DICOM Viewer's plugin API. The studies, series and albums are copied into an
// in-memory store with the entity, attribute and relationship names the tools already use, so
// filters, sorting and distinct values run unchanged. Album changes the tools make go back to the
// host before they are saved here. Nothing in this file talks to the host itself: a
// `MirrorSource` does, and the tests give one of their own.

/// A study as the host gives it.
struct MirrorStudy: Equatable {
    var studyInstanceUID: String
    var patientName: String? = nil
    var patientID: String? = nil
    var dateOfBirth: Date? = nil
    var patientSex: String? = nil
    var date: Date? = nil
    var dateAdded: Date? = nil
    var modalities: [String] = []
    var studyDescription: String? = nil
    var accessionNumber: String? = nil
    var studyID: String? = nil
    var institutionName: String? = nil
    var referringPhysician: String? = nil
    var performingPhysician: String? = nil
    /// The user's comment fields, the first one first; four at most.
    var comments: [String] = []
    var state: Int = 0
    var reportURL: String? = nil
    var isLocked = false
    var numberOfImages: Int = 0
    var seriesCount: Int = 0
}

/// A series as the host gives it.
struct MirrorSeries: Equatable {
    var seriesInstanceUID: String
    var seriesDescription: String? = nil
    var modality: String? = nil
    var seriesNumber: Int? = nil
    var numberOfImages: Int = 0
    var date: Date? = nil
    var sopClassUID: String? = nil
    var comment: String? = nil
}

/// An album as the host gives it, with the studies it holds now (for a smart album, the studies
/// its rule selects now).
struct MirrorAlbum: Equatable {
    var name: String
    var isSmart: Bool
    var studyInstanceUIDs: [String]
}

/// The host's database, as the mirror reads and changes it.
@MainActor
protocol MirrorSource: AnyObject {
    var databaseName: String { get }
    func studies() throws -> [MirrorStudy]
    func series(ofStudy studyInstanceUID: String) throws -> [MirrorSeries]
    func albums() throws -> [MirrorAlbum]
    /// A new regular album with no study.
    func createAlbum(named name: String) throws
    func addStudies(_ studyInstanceUIDs: [String], toAlbum name: String) throws
}

@MainActor
final class MirrorStudyDatabase: @MainActor StudyDatabase {
    let source: MirrorSource
    let context: NSManagedObjectContext
    private let coordinator: NSPersistentStoreCoordinator
    let studyEntity: NSEntityDescription
    let albumEntity: NSEntityDescription
    private let seriesEntity: NSEntityDescription

    /// Studies read at a time during a refresh, between which the main thread gets to run.
    var refreshBatch = 200
    /// Studies by UID, as mirrored.
    private var studies: [String: NSManagedObject] = [:]
    /// What a study's series were read for: a study whose counts change has its series read again.
    private var seriesStamps: [String: String] = [:]
    /// Album members the host has, by album name, of the studies mirrored here: a save sends the others.
    private var hostMembers: [String: Set<String>] = [:]

    var name: String { source.databaseName }
    nonisolated var supportsSmartAlbums: Bool { false }

    /// Runs a block and returns the name and reason of an Objective-C exception it raised, which
    /// Swift cannot catch. Core Data raises one for a predicate it cannot evaluate; the host target
    /// supplies the trap (an Objective-C `@try`), and without one an exception is not caught.
    typealias ExceptionTrap = (_ block: () -> Void) -> (name: String, reason: String)?
    var exceptionTrap: ExceptionTrap?

    func guarded<T>(_ what: String, _ body: () throws -> T) throws -> T {
        guard let exceptionTrap else { return try body() }
        var result: Result<T, Error>?
        if let exception = exceptionTrap({ result = Result { try body() } }) {
            // `what` is English, such as "use the local database"; the user reads its translation.
            throw ToolError(english: L10n.english("The search raised %@ while trying to %@: %@", exception.name, what, exception.reason),
                            localized: L10n.format("The search raised %@ while trying to %@: %@",
                                                   exception.name, L10n.string(what), exception.reason))
        }
        return try result!.get()
    }

    init(source: MirrorSource) throws {
        self.source = source
        let model = Self.model()
        studyEntity = model.entitiesByName["Study"]!
        seriesEntity = model.entitiesByName["Series"]!
        albumEntity = model.entitiesByName["Album"]!
        coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        context.undoManager = nil
    }

    nonisolated func lock() {}
    nonisolated func unlock() {}

    /// The predicate the mirror stores for a smart album: membership as the host reported it.
    nonisolated static func membershipPredicate(album name: String) -> String {
        NSPredicate(format: "ANY albums.name == %@", name).predicateFormat
    }

    nonisolated func smartAlbumPredicate(_ predicateString: String) -> NSPredicate? {
        guard !predicateString.isEmpty else { return NSPredicate(value: false) }
        // Only strings `membershipPredicate` wrote are stored.
        return NSPredicate(format: predicateString)
    }

    // MARK: Reading from the host

    func refresh() async throws {
        let records = try source.studies()
        var seen = Set<String>()
        for (index, record) in records.enumerated() {
            guard !record.studyInstanceUID.isEmpty, seen.insert(record.studyInstanceUID).inserted else { continue }
            let study = studies[record.studyInstanceUID] ?? insertStudy(record.studyInstanceUID)
            apply(record, to: study)
            let stamp = "\(record.seriesCount)/\(record.numberOfImages)"
            if seriesStamps[record.studyInstanceUID] != stamp {
                try replaceSeries(of: study, with: source.series(ofStudy: record.studyInstanceUID))
                seriesStamps[record.studyInstanceUID] = stamp
            }
            if (index + 1) % refreshBatch == 0 {
                await Task.yield()
                try Task.checkCancellation()
            }
        }
        for (uid, study) in studies where !seen.contains(uid) {
            context.delete(study)
            studies[uid] = nil
            seriesStamps[uid] = nil
        }
        try refreshAlbums()
        try context.save()
    }

    private func insertStudy(_ uid: String) -> NSManagedObject {
        let study = NSManagedObject(entity: studyEntity, insertInto: context)
        study.setValue(uid, forKey: "studyInstanceUID")
        studies[uid] = study
        return study
    }

    private func setIfChanged(_ object: NSManagedObject, _ key: String, _ value: Any?) {
        let old = object.value(forKey: key) as? NSObject
        let new = value as? NSObject
        if old != new { object.setValue(value, forKey: key) }
    }

    private func apply(_ record: MirrorStudy, to study: NSManagedObject) {
        func comment(_ index: Int) -> String? {
            index < record.comments.count && !record.comments[index].isEmpty ? record.comments[index] : nil
        }
        let values: [String: Any?] = [
            "name": record.patientName, "patientID": record.patientID, "dateOfBirth": record.dateOfBirth,
            "patientSex": record.patientSex, "date": record.date, "dateAdded": record.dateAdded,
            "modality": record.modalities.isEmpty ? nil : record.modalities.joined(separator: "\\"),
            "studyName": record.studyDescription, "accessionNumber": record.accessionNumber, "id": record.studyID,
            "institutionName": record.institutionName, "referringPhysician": record.referringPhysician,
            "performingPhysician": record.performingPhysician,
            "comment": comment(0), "comment2": comment(1), "comment3": comment(2), "comment4": comment(3),
            "stateText": NSNumber(value: record.state), "reportURL": record.reportURL,
            "lockedStudy": NSNumber(value: record.isLocked), "numberOfImages": NSNumber(value: record.numberOfImages),
        ]
        for (key, value) in values { setIfChanged(study, key, value ?? nil) }
    }

    private func replaceSeries(of study: NSManagedObject, with records: [MirrorSeries]) throws {
        let current = study.mutableSetValue(forKey: "series")
        for case let series as NSManagedObject in current.allObjects { context.delete(series) }
        for record in records {
            let series = NSManagedObject(entity: seriesEntity, insertInto: context)
            series.setValue(record.seriesInstanceUID, forKey: "seriesInstanceUID")
            series.setValue(record.seriesDescription, forKey: "seriesDescription")
            series.setValue(record.modality, forKey: "modality")
            series.setValue(record.seriesNumber.map { NSNumber(value: $0) }, forKey: "id")
            series.setValue(NSNumber(value: record.numberOfImages), forKey: "numberOfImages")
            series.setValue(record.date, forKey: "date")
            series.setValue(record.sopClassUID, forKey: "seriesSOPClassUID")
            series.setValue(record.comment.flatMap { $0.isEmpty ? nil : $0 }, forKey: "comment")
            series.setValue(study, forKey: "study")
        }
    }

    private func albumObjects() throws -> [String: NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Album")
        return Dictionary(try context.fetch(request).map { (($0.value(forKey: "name") as? String) ?? "", $0) },
                          uniquingKeysWith: { first, _ in first })
    }

    private func refreshAlbums() throws {
        var existing = try albumObjects()
        hostMembers = [:]
        for (index, record) in try source.albums().enumerated() {
            let album = existing.removeValue(forKey: record.name) ?? {
                let album = NSManagedObject(entity: albumEntity, insertInto: context)
                album.setValue(record.name, forKey: "name")
                return album
            }()
            setIfChanged(album, "smartAlbum", NSNumber(value: record.isSmart))
            setIfChanged(album, "predicateString", record.isSmart ? Self.membershipPredicate(album: record.name) : nil)
            setIfChanged(album, "index", NSNumber(value: index))
            // The host can have put a study in the album after its list of studies was read.
            let members = Set(record.studyInstanceUIDs).filter { studies[$0] != nil }
            let wanted = NSSet(array: members.compactMap { studies[$0] })
            if album.mutableSetValue(forKey: "studies") as NSSet != wanted {
                album.setValue(wanted, forKey: "studies")
            }
            hostMembers[record.name] = members
        }
        for album in existing.values { context.delete(album) }
    }

    // MARK: Writing to the host

    /// Sends the albums and the album members added in the context to the host, then saves the context.
    /// A member missing here is never taken out of the host's album: no tool removes one. When the host
    /// refuses one, the error is thrown before anything is saved here; the caller undoes its change.
    func save() throws {
        let albums = (context.insertedObjects.union(context.updatedObjects)).filter { $0.entity == albumEntity }
        for album in albums.sorted(by: { ($0.value(forKey: "name") as? String ?? "") < ($1.value(forKey: "name") as? String ?? "") }) {
            guard let name = album.value(forKey: "name") as? String, !name.isEmpty else { continue }
            if (album.value(forKey: "smartAlbum") as? NSNumber)?.boolValue == true {
                if album.isInserted {
                    throw ToolError(localized: "%@ does not let plugins create smart albums. Create a regular album instead.", HostApp.name)
                }
                continue
            }
            let members = Set(((album.value(forKey: "studies") as? NSSet)?.allObjects ?? [])
                .compactMap { ($0 as? NSManagedObject)?.value(forKey: "studyInstanceUID") as? String })
            let before: Set<String>
            if let known = hostMembers[name] {
                before = known
            } else {
                try source.createAlbum(named: name)
                hostMembers[name] = []
                before = []
            }
            let added = members.subtracting(before).sorted()
            if !added.isEmpty {
                do { try source.addStudies(added, toAlbum: name) } catch {
                    guard before.isEmpty && album.isInserted else {
                        throw ToolError(english: L10n.modelText(of: error), localized: error.localizedDescription)
                    }
                    let key = "%@ created the album “%@” but did not add its studies: %@"
                    throw ToolError(english: L10n.english(key, HostApp.name, name, L10n.modelText(of: error)),
                                    localized: L10n.format(key, HostApp.name, name, error.localizedDescription))
                }
            }
            hostMembers[name] = before.union(members)
        }
        if context.hasChanges { try context.save() }
    }

    // MARK: Model

    /// The entities the tools read, with the names and types of the Horos model they were written
    /// for, limited to what the host's plugin API gives.
    nonisolated static func model() -> NSManagedObjectModel {
        func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
            let attribute = NSAttributeDescription()
            attribute.name = name
            attribute.attributeType = type
            attribute.isOptional = true
            return attribute
        }
        func entity(_ name: String) -> NSEntityDescription {
            let entity = NSEntityDescription()
            entity.name = name
            entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
            return entity
        }
        let study = entity("Study"), series = entity("Series"), album = entity("Album")
        var studyProperties: [NSPropertyDescription] = [
            attribute("name", .stringAttributeType), attribute("patientID", .stringAttributeType),
            attribute("dateOfBirth", .dateAttributeType), attribute("patientSex", .stringAttributeType),
            attribute("date", .dateAttributeType), attribute("dateAdded", .dateAttributeType),
            attribute("modality", .stringAttributeType), attribute("studyName", .stringAttributeType),
            attribute("accessionNumber", .stringAttributeType), attribute("id", .stringAttributeType),
            attribute("studyInstanceUID", .stringAttributeType), attribute("institutionName", .stringAttributeType),
            attribute("referringPhysician", .stringAttributeType), attribute("performingPhysician", .stringAttributeType),
            attribute("comment", .stringAttributeType), attribute("comment2", .stringAttributeType),
            attribute("comment3", .stringAttributeType), attribute("comment4", .stringAttributeType),
            attribute("numberOfImages", .integer32AttributeType), attribute("stateText", .integer16AttributeType),
            attribute("lockedStudy", .booleanAttributeType), attribute("reportURL", .stringAttributeType),
        ]
        var seriesProperties: [NSPropertyDescription] = [
            attribute("modality", .stringAttributeType), attribute("seriesDescription", .stringAttributeType),
            attribute("id", .integer32AttributeType), attribute("date", .dateAttributeType),
            attribute("numberOfImages", .integer32AttributeType), attribute("seriesInstanceUID", .stringAttributeType),
            attribute("seriesSOPClassUID", .stringAttributeType), attribute("comment", .stringAttributeType),
        ]
        var albumProperties: [NSPropertyDescription] = [
            attribute("name", .stringAttributeType), attribute("smartAlbum", .booleanAttributeType),
            attribute("predicateString", .stringAttributeType), attribute("index", .integer32AttributeType),
        ]
        func relationship(_ name: String, _ destination: NSEntityDescription, toMany: Bool) -> NSRelationshipDescription {
            let relationship = NSRelationshipDescription()
            relationship.name = name
            relationship.destinationEntity = destination
            relationship.minCount = 0
            relationship.maxCount = toMany ? 0 : 1
            relationship.isOptional = true
            return relationship
        }
        let studySeries = relationship("series", series, toMany: true)
        studySeries.deleteRule = .cascadeDeleteRule
        let seriesStudy = relationship("study", study, toMany: false)
        studySeries.inverseRelationship = seriesStudy
        seriesStudy.inverseRelationship = studySeries
        let studyAlbums = relationship("albums", album, toMany: true)
        let albumStudies = relationship("studies", study, toMany: true)
        studyAlbums.inverseRelationship = albumStudies
        albumStudies.inverseRelationship = studyAlbums
        studyProperties += [studySeries, studyAlbums]
        seriesProperties.append(seriesStudy)
        albumProperties.append(albumStudies)
        study.properties = studyProperties
        series.properties = seriesProperties
        album.properties = albumProperties
        let model = NSManagedObjectModel()
        model.entities = [study, series, album]
        return model
    }
}
