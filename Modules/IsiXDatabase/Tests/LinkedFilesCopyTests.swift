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
@testable import IsiXDatabase

/// The command that copies the linked files of a selection into the database,
/// with files on the disk and rows in a store that another context reads.
@MainActor @Suite struct LinkedFilesCopyTests {

    /// A database of one folder, whose rows have a path and whether it is in the data folder.
    private struct Rows: LinkedFilesDatabase {
        let context: NSManagedObjectContext
        let folder: String
        func series(of image: NSManagedObject) -> NSManagedObject? { image.value(forKey: "series") as? NSManagedObject }
        func images(of series: NSManagedObject) -> [NSManagedObject] {
            ((series.value(forKey: "images") as? NSSet)?.allObjects ?? []).compactMap { $0 as? NSManagedObject }
        }
        func file(of image: NSManagedObject) -> String? { image.value(forKey: "path") as? String }
        func copy(_ file: String, of image: NSManagedObject) throws -> String {
            let name = "copy-" + (file as NSString).lastPathComponent
            try DatabaseFileCopy.copy(file, to: folder + "/data/" + name, readOnly: false)
            return name
        }
        func open(_ name: String, for image: NSManagedObject) {
            image.setValue(name, forKey: "path")
            image.setValue(true, forKey: "inDatabaseFolder")
        }
        func save() -> Bool { (try? context.save()) != nil }

        /// What another context reads of the store: the path of each image in the data folder, and of each linked.
        func saved() throws -> (copied: [String], linked: [String]) {
            let other = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
            other.persistentStoreCoordinator = context.persistentStoreCoordinator
            let rows = try other.fetch(NSFetchRequest<NSManagedObject>(entityName: "Image"))
            func paths(_ inFolder: Bool) -> [String] {
                rows.filter { ($0.value(forKey: "inDatabaseFolder") as? Bool ?? false) == inFolder }
                    .compactMap { ($0.value(forKey: "path") as? String).map { ($0 as NSString).lastPathComponent } }.sorted()
            }
            return (paths(true), paths(false))
        }
    }

    /// A folder with the files `frames` names, linked by one series with so many images of each.
    private func rows(_ frames: [(file: String, count: Int)]) throws -> (Rows, images: [NSManagedObject]) {
        let folder = (NSTemporaryDirectory() as NSString).appendingPathComponent("linked-files-" + UUID().uuidString)
        try FileManager.default.createDirectory(atPath: folder + "/data", withIntermediateDirectories: true)
        let image = NSEntityDescription(), series = NSEntityDescription()
        (image.name, series.name) = ("Image", "Series")
        let path = NSAttributeDescription(), inFolder = NSAttributeDescription()
        (path.name, path.attributeType, path.isOptional) = ("path", .stringAttributeType, true)
        (inFolder.name, inFolder.attributeType, inFolder.isOptional) = ("inDatabaseFolder", .booleanAttributeType, true)
        let images = NSRelationshipDescription(), ofSeries = NSRelationshipDescription()
        (images.name, images.destinationEntity, images.maxCount, images.isOptional) = ("images", image, 0, true)
        (ofSeries.name, ofSeries.destinationEntity, ofSeries.maxCount, ofSeries.isOptional) = ("series", series, 1, true)
        (images.inverseRelationship, ofSeries.inverseRelationship) = (ofSeries, images)
        (image.properties, series.properties) = ([path, inFolder, ofSeries], [images])
        let model = NSManagedObjectModel()
        model.entities = [image, series]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: URL(fileURLWithPath: folder + "/index.sql"))
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator

        let shown = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context)
        var firsts: [NSManagedObject] = []
        for (file, count) in frames {
            let path = folder + "/" + file
            try Data(file.utf8).write(to: URL(fileURLWithPath: path))
            for frame in 0..<count {
                let row = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context)
                row.setValue(path, forKey: "path")
                row.setValue(shown, forKey: "series")
                if frame == 0 { firsts.append(row) }
            }
        }
        try context.save()
        return (Rows(context: context, folder: folder), firsts)
    }

    @Test func aFileThatCannotBeReadStaysLinkedAndIsCounted() throws {
        let (rows, images) = try rows([("a.dcm", 1), ("b.dcm", 1), ("c.dcm", 3)])
        defer { try? FileManager.default.removeItem(atPath: rows.folder) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: rows.folder + "/b.dcm")
        let copy = LinkedFilesCopy(into: rows)
        images.forEach(copy.copy)
        copy.finish()
        #expect(copy.failures == 1)
        // Every frame of the multiframe file opens the copy, and another context reads it so.
        let saved = try rows.saved()
        #expect(saved.copied == ["copy-a.dcm", "copy-c.dcm", "copy-c.dcm", "copy-c.dcm"])
        #expect(saved.linked == ["b.dcm"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: rows.folder + "/data").sorted() == ["copy-a.dcm", "copy-c.dcm"])
    }

    @Test func whatWasCopiedIsSavedOnTheWayAndWhenItIsCancelled() throws {
        let (rows, images) = try rows([("a.dcm", 1), ("b.dcm", 2), ("c.dcm", 1)])
        defer { try? FileManager.default.removeItem(atPath: rows.folder) }
        // Every file is a batch.
        let onTheWay = LinkedFilesCopy(into: rows, saveInterval: 0)
        onTheWay.copy(images[0])
        #expect(try rows.saved().copied == ["copy-a.dcm"])
        // Cancelled after the second file: the images of the third are as they were.
        let cancelled = LinkedFilesCopy(into: rows, saveInterval: 3600)
        cancelled.copy(images[1])
        #expect(try rows.saved().copied == ["copy-a.dcm"])
        cancelled.finish()
        #expect(try rows.saved().copied == ["copy-a.dcm", "copy-b.dcm", "copy-b.dcm"])
        #expect(try rows.saved().linked == ["c.dcm"])
        #expect(cancelled.failures == 0)
    }

    @Test func theImagesOfAFileAreFoundInOneReadingOfTheSeries() {
        // Files of one frame, one of three, two whose names are the same text
        // written in two ways, and an image without a file.
        let files: [String?] = ["/cd/1.dcm", "/cd/multi.dcm", "/cd/\u{e9}.dcm", "/cd/multi.dcm", "/cd/2.dcm", "/cd/e\u{301}.dcm", nil, "/cd/multi.dcm"]
        var read = 0
        let images = LinkedFileImages(Array(files.indices)) { read += 1; return files[$0] }
        #expect(read == files.count)
        #expect(images["/cd/1.dcm"] == [0])
        #expect(images["/cd/2.dcm"] == [4])
        #expect(images["/cd/multi.dcm"] == [1, 3, 7])
        #expect(images["/cd/\u{e9}.dcm"] == [2])
        #expect(images["/cd/e\u{301}.dcm"] == [5])
        #expect(images["/cd/3.dcm"] == nil)
        #expect(read == files.count)
    }

    /// A series that only counts how often it is read.
    private final class CountedSeries: LinkedFilesDatabase {
        let files: [String]
        var readings = 0, paths = 0, opened: [Int: String] = [:]
        init(_ files: [String]) { self.files = files }
        func series(of image: Int) -> Int? { 0 }
        func images(of series: Int) -> [Int] { readings += 1; return Array(files.indices) }
        func file(of image: Int) -> String? { paths += 1; return opened[image] ?? files[image] }
        func copy(_ file: String, of image: Int) throws -> String { "copy of " + file }
        func open(_ name: String, for image: Int) { opened[image] = name }
        func save() -> Bool { true }
    }

    @Test func aLongSeriesIsReadOnce() {
        let count = 4_000
        let series = CountedSeries((0..<count).map { "/Volumes/CD/STUDY/SERIES/IM\($0)" })
        let copy = LinkedFilesCopy(into: series)
        let spent = ContinuousClock().measure { (0..<count).forEach(copy.copy) }
        #expect(series.opened.count == count && copy.failures == 0)
        #expect(series.opened[count - 1] == "copy of /Volumes/CD/STUDY/SERIES/IM\(count - 1)")
        #expect(series.readings == 1)
        // Once each to group them, and once each as its file is copied.
        #expect(series.paths == 2 * count)
        #expect(spent < .milliseconds(500), "\(count) images found in \(spent)")
    }
}
