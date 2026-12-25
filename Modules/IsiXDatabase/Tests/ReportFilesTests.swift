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

@Suite struct ReportFilesTests {
    private let chest = "1.2.840.10008.1", abdomen = "1.2.840.10008.2"

    @Test func studiesOfOnePatientAndAccessionHaveNamesOfTheirOwn() {
        let first = ReportFileName.name(patientAndAccession: "DOE JANE-42-19700101-A77", studyInstanceUID: chest)
        #expect(first == "DOE JANE-42-19700101-A77-08a65d6d4c4c107f")
        #expect(first != ReportFileName.name(patientAndAccession: "DOE JANE-42-19700101-A77", studyInstanceUID: abdomen))
        #expect(!first.contains("/"))
    }

    @Test func aLongNameStaysWithinWhatAVolumeTakesAndStillSaysTheStudy() {
        let long = String(repeating: "山", count: 100)
        let first = ReportFileName.name(patientAndAccession: long, studyInstanceUID: chest)
        let second = ReportFileName.name(patientAndAccession: long, studyInstanceUID: abdomen)
        #expect(first.utf8.count <= ReportFileName.longest && first.utf8.count > ReportFileName.longest - 4)
        #expect(first.hasPrefix("山") && first != second)
    }

    @Test func aNewReportTakesThePlaceOfNoFile() {
        let taken: Set = ["/base/REPORTS/a.b.rtf", "/base/REPORTS/a.b-2.rtf"]
        #expect(ReportFileName.unused("/base/REPORTS/a.b.rtf", fileExists: taken.contains) == "/base/REPORTS/a.b-3.rtf")
        #expect(ReportFileName.unused("/base/REPORTS/a.b.pages", fileExists: taken.contains) == "/base/REPORTS/a.b.pages")
    }

    @Test func aFormerNameIsOfOneStudyOnlyWhenNoOtherOfThePatientHadIt() {
        #expect(ReportFileName.isOfOneStudy(formerName: "DOE-A77", others: []))
        #expect(ReportFileName.isOfOneStudy(formerName: "DOE-A77", others: ["DOE-A78", "DOE-1"]))
        #expect(!ReportFileName.isOfOneStudy(formerName: "DOE-A77", others: ["DOE-A78", "doe-a77"]))
    }

    /// Studies with these reports, over an in-memory store. The context is on the
    /// main queue and belongs to the main actor, as DatabaseTestStore's.
    @MainActor private func studies(_ reports: [String?]) throws -> (NSManagedObjectContext, [NSManagedObject]) {
        let report = NSAttributeDescription()
        report.name = "reportURL"
        report.attributeType = .stringAttributeType
        report.isOptional = true
        let entity = NSEntityDescription()
        entity.name = "Study"
        entity.properties = [report]
        let model = NSManagedObjectModel()
        model.entities = [entity]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let made = reports.map { stored in
            let study = NSManagedObject(entity: entity, insertInto: context)
            study.setPrimitiveValue(stored, forKey: "reportURL")
            return study
        }
        try context.save()
        return (context, made)
    }

    @MainActor @Test func aFileIsUsedWhereverTheIndexSaysItIs() throws {
        let (context, made) = try studies(["REPORTS/a.rtf", "/elsewhere/b.rtf", nil, "https://host/c.rtf"])
        #expect(!ReportFileUse.isUsed("/base/REPORTS/a.rtf", besides: made[0], in: context))
        #expect(ReportFileUse.isUsed("/base/REPORTS/a.rtf", besides: made[2], in: context))
        #expect(ReportFileUse.isUsed("/base/TEMP.noindex/a.rtf", in: context))
        #expect(ReportFileUse.isUsed("/elsewhere/b.rtf", besides: made[2], in: context))
        #expect(!ReportFileUse.isUsed("/base/REPORTS/xa.rtf", in: context))
    }

    /// Over a store in a file: the index answers this in SQL.
    @MainActor @Test func theReportsZipRefusedAreThoseLeftOutOfTheArchive() throws {
        func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
            let made = NSAttributeDescription()
            (made.name, made.attributeType, made.isOptional) = (name, type, true)
            return made
        }
        let study = NSEntityDescription(), series = NSEntityDescription()
        (study.name, series.name) = ("Study", "Series")
        let toSeries = NSRelationshipDescription(), toStudy = NSRelationshipDescription()
        (toSeries.name, toSeries.destinationEntity, toSeries.inverseRelationship, toSeries.isOptional) = ("series", series, toStudy, true)
        (toStudy.name, toStudy.destinationEntity, toStudy.inverseRelationship, toStudy.isOptional) = ("study", study, toSeries, true)
        toStudy.maxCount = 1
        study.properties = [attribute("reportURL", .stringAttributeType), attribute("hasDICOM", .booleanAttributeType), toSeries]
        series.properties = [attribute("name", .stringAttributeType), toStudy]
        let model = NSManagedObjectModel()
        model.entities = [study, series]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("reports-left-out-\(UUID().uuidString).sql")
        defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + end) } }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: file)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        func insert(_ report: String?, hasDICOM: Bool = true, series names: [String] = ["CT"]) {
            let made = NSManagedObject(entity: study, insertInto: context)
            made.setValue(report, forKey: "reportURL")
            made.setValue(hasDICOM, forKey: "hasDICOM")
            for name in names {
                let one = NSManagedObject(entity: series, insertInto: context)
                one.setValue(name, forKey: "name")
                one.setValue(made, forKey: "study")
            }
        }
        insert("REPORTS/-12345-19700101-ACC1.pages")
        insert("/elsewhere/-12345-19700101-ACC2.rtf")
        insert("REPORTS/-12345-19700101-ACC3.pages", series: ["CT", "OsiriX Report SR"])
        insert("REPORTS/DOE-12345-19700101-ACC4.pages")
        insert("https://reports.example/-5")
        insert("REPORTS/-12345-19700101-ACC6.pages", hasDICOM: false)
        insert(nil)
        try context.save()
        let request = NSFetchRequest<NSManagedObject>(entityName: "Study")
        request.predicate = ReportFileUse.leftOutOfArchive
        let found = try context.fetch(request).compactMap { $0.value(forKey: "reportURL") as? String }
        #expect(found.sorted() == ["/elsewhere/-12345-19700101-ACC2.rtf", "REPORTS/-12345-19700101-ACC1.pages"])
        try coordinator.remove(store)
    }

    @MainActor @Test func aFileGoesWithTheLastStudyThatHasIt() throws {
        let file = NSTemporaryDirectory() + "report-\(UUID().uuidString).rtf"
        #expect(FileManager.default.createFile(atPath: file, contents: Data("report".utf8)))
        defer { try? FileManager.default.removeItem(atPath: file) }
        let (context, made) = try studies([file, file])
        ReportFileUse.remove(file, besides: made[0], in: context)
        #expect(FileManager.default.fileExists(atPath: file))
        context.delete(made[0])
        try context.save()
        ReportFileUse.remove(file, besides: made[1], in: context)
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    @Test func theDigestOfAReportFollowsWhatItHoldsAndNothingElse() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent("report-digest-" + UUID().uuidString)
        defer { try? files.removeItem(at: base) }
        let package = base.appendingPathComponent("DOE.rtfd"), inner = package.appendingPathComponent("TXT.rtf")
        try files.createDirectory(at: package, withIntermediateDirectories: true)
        for (document, written) in [(base.appendingPathComponent("DOE.rtf"), base.appendingPathComponent("DOE.rtf")), (package, inner)] {
            try Data("first".utf8).write(to: written)
            let first = ReportContents.digest(ofPath: document.path)
            #expect(first != nil)
            try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1), .posixPermissions: 0o600], ofItemAtPath: written.path)
            #expect(ReportContents.digest(ofPath: document.path) == first)
            try Data("other".utf8).write(to: written)
            #expect(ReportContents.digest(ofPath: document.path) != first)
        }
        let before = ReportContents.digest(ofPath: package.path)
        try files.moveItem(at: inner, to: package.appendingPathComponent("TXT2.rtf"))
        #expect(ReportContents.digest(ofPath: package.path) != before)
        #expect(ReportContents.digest(ofPath: base.path + "/missing.rtf") == nil)
    }

    @Test func aRecoveredReportTakesThePlaceOfNoOtherAndAFailureLeavesNothing() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent("recovered-report-" + UUID().uuidString)
        defer { try? files.removeItem(at: base) }
        try files.createDirectory(at: base.appendingPathComponent("DOE-1.rtfd"), withIntermediateDirectories: true)
        let document = base.appendingPathComponent("DOE-1.rtfd/TXT.rtf")
        let folder = base.appendingPathComponent(RecoveredReport.folderName).path

        try Data("first".utf8).write(to: document)
        let first = try RecoveredReport.keep(base.appendingPathComponent("DOE-1.rtfd").path, in: folder)
        try Data("second".utf8).write(to: document)
        let second = try RecoveredReport.keep(base.appendingPathComponent("DOE-1.rtfd").path, in: folder)

        #expect(try String(contentsOfFile: first + "/TXT.rtf", encoding: .utf8) == "first")
        #expect(try String(contentsOfFile: second + "/TXT.rtf", encoding: .utf8) == "second")
        #expect(throws: (any Error).self) { try RecoveredReport.keep(base.path + "/missing.rtf", in: folder) }
        #expect(try files.contentsOfDirectory(atPath: folder).sorted() == ["DOE-1-2.rtfd", "DOE-1.rtfd"])
    }

    @Test func theNameOfAReportSaysItsStudyWhateverCameBeforeIt() {
        let name = ReportFileName.name(patientAndAccession: "DOE JANE-42-19700101-A-77", studyInstanceUID: chest)
        let digest = String(name.suffix(16)), first = UUID().uuidString, second = UUID().uuidString
        #expect(ReportFileName.keys(ofStudy: chest) == [digest, chest])
        for file in ["\(name).pages", "\(first)-\(name).pages", "\(second)-\(first)-\(name).pages", "ROE-7-A-77-\(digest).rtf"] {
            #expect(ReportFileName.keys(inFileNamed: file).first == digest, "\(file)")
        }
        #expect(ReportFileName.keys(inFileNamed: name + "-2.pages") == ["2", digest])
        #expect(ReportFileName.keys(inFileNamed: "DOE-42-19700101-\(chest).docx") == [chest])
        #expect(ReportFileName.keys(inFileNamed: "notes.pages").isEmpty)
        #expect(ReportFileName.withoutImportIdentifiers("\(second)-\(first)-Attached-\(first).pdf") == "Attached-\(first).pdf")
        #expect(ReportFileName.withoutImportIdentifiers(first + ".pdf") == first + ".pdf")
    }

    @Test func aReportThatComesAndGoesKeepsOneIdentifierInAName() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("imported-names-" + UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let document = "DOE JANE-42-19700101-A77-08a65d6d4c4c107f.pages"
        // As a former version left it after some trips, at the limit of a volume.
        var name = (0..<5).map { _ in UUID().uuidString + "-" }.joined() + document
        for _ in 0..<10 {
            name = ReportFileName.imported(name)
            #expect(name.count == 37 + document.count && name.hasSuffix("-" + document))
            // A new file each time: withoutOverwriting fails on one that is there.
            try Data().write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
        }
        #expect(try files.contentsOfDirectory(atPath: folder.path).count == 10)
    }

    @Test func anImportedNameFitsAVolumeAndStillSaysTheStudy() throws {
        let files = FileManager.default
        for letter in ["n", "é", "山"] {
            let name = ReportFileName.name(patientAndAccession: String(repeating: letter, count: 240), studyInstanceUID: chest)
            for document in [name + ".pages", name + "-2.docx"] {
                let imported = ReportFileName.imported(document)
                #expect(ReportFileName.keys(inFileNamed: imported) == ReportFileName.keys(inFileNamed: document))
                #expect((imported as NSString).pathExtension == (document as NSString).pathExtension)
                #expect(ReportFileName.beforeImports(imported) == ReportFileName.beforeImports(document))
                let file = files.temporaryDirectory.appendingPathComponent(imported)
                try Data().write(to: file, options: .withoutOverwriting)
                try files.removeItem(at: file)
            }
        }
        let long = String(repeating: "n", count: 250)
        #expect(ReportFileName.beforeImports(long + ".rtf") == long.prefix(214) + ".rtf")
        #expect(ReportFileName.beforeImports("DOE-A77.rtf") == "DOE-A77.rtf")
    }

    @MainActor @Test func aReplacedReportGoesOnlyWhenAnSRHoldsItAndNoStudyHasIt() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent("former-report-" + UUID().uuidString)
        defer { try? files.removeItem(at: base) }
        try files.createDirectory(at: base, withIntermediateDirectories: true)
        let folder = base.appendingPathComponent(RecoveredReport.folderName).path
        let (context, _) = try studies(["REPORTS/linked.rtf"])
        func write(_ name: String, _ text: String) throws -> String {
            let file = base.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            return file.path
        }
        let linked = try write("linked.rtf", "archived"), copy = try write("copy.rtf", "archived"), edited = try write("edited.rtf", "one more sentence")
        let archived: Set = [try #require(ReportContents.digest(ofPath: linked))]
        func retire(_ path: String, in folder: String) throws -> FormerReport.Outcome {
            try FormerReport.retire(path, archived: archived, recoveringIn: folder, in: context)
        }
        #expect(try retire(linked, in: folder) == .left && files.fileExists(atPath: linked))
        #expect(try retire(copy, in: folder) == .removed && !files.fileExists(atPath: copy) && !files.fileExists(atPath: folder))
        #expect(throws: (any Error).self) { try retire(edited, in: linked + "/no-folder") }
        #expect(files.fileExists(atPath: edited))
        #expect(try retire(edited, in: folder) == .recovered(folder + "/edited.rtf") && !files.fileExists(atPath: edited))
        #expect(try String(contentsOfFile: folder + "/edited.rtf", encoding: .utf8) == "one more sentence")
        #expect(try retire(edited, in: folder) == .left)
    }

    @Test func onlyACopyMadeWhileQuittingIsToldAtTheNextLaunch() {
        #expect(RecoveredReport.telling(ofCopies: ["/a.rtf"], whileQuitting: true) == .atNextLaunch)
        #expect(RecoveredReport.telling(ofCopies: [], whileQuitting: true) == .now)
        #expect(RecoveredReport.telling(ofCopies: ["/a.rtf"], whileQuitting: false) == .now)
        #expect(RecoveredReport.telling(ofCopies: [], whileQuitting: false) == .now)
    }
}
