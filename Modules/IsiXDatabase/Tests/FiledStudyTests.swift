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

@Suite @MainActor struct FiledStudyTests {
    private let folder = "/db/DATABASE.noindex"

    private func study(_ uid: String, _ name: String, files: [Int], in context: NSManagedObjectContext) -> NSManagedObject {
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        study.setValuesForKeys(["studyInstanceUID": uid, "name": name, "patientUID": name + "-1-", "patientID": "1", "id": "S1", "studyName": "CT"])
        let series = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context)
        series.setValue(study, forKey: "study")
        for number in files {
            // Two frames of each file.
            for _ in 0..<2 {
                let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context)
                image.setValue(NSNumber(value: number), forKey: "pathNumber")
                image.setValue(series, forKey: "series")
            }
        }
        return study
    }

    private func filed(_ path: String, saying uid: String?, last: NSManagedObject? = nil, in context: NSManagedObjectContext) throws -> FiledStudy? {
        try FiledStudy.having(images: FiledStudy.images(ofFileAt: path, dataFolder: folder), studyInstanceUID: uid, last: last?.objectID, in: context)
    }

    @Test func aFileIsOfTheStudyThatHasItWhateverItSays() throws {
        let context = try makeDatabaseContext()
        // A copy of the same study for another patient, as an anonymized one that keeps its UIDs.
        let kept = study("1.2", "KEPT", files: [11, 12], in: context), copy = study("1.2", "COPY", files: [13], in: context)
        try context.save()
        #expect(try filed(folder + "/10000/11.dcm", saying: "1.2", in: context)?.objectID == kept.objectID)
        #expect(try filed(folder + "/10000/13.dcm", saying: "1.2", last: kept, in: context)?.patientName == "COPY")
        // An image a merge of the index alone brought says the study that is gone.
        #expect(try filed(folder + "/10000/12.dcm", saying: "1.9", in: context)?.objectID == kept.objectID)
        #expect(try filed(folder + "/10000/12.dcm", saying: "1.9", last: kept, in: context)?.objectID == kept.objectID)
        #expect(try filed(folder + "/10000/13.dcm", saying: nil, last: kept, in: context)?.objectID == copy.objectID)
        #expect(try filed(folder + "/10000/14.dcm", saying: "1.2", last: kept, in: context) == nil)
        // The same number in another folder is not the file of the database.
        #expect(try filed("/tmp/11.dcm", saying: "1.2", in: context) == nil)
    }

    @Test func aFileOfTwoStudiesTellsNone() throws {
        let context = try makeDatabaseContext()
        let kept = study("1.2", "KEPT", files: [11], in: context)
        _ = study("1.2", "COPY", files: [11], in: context)
        try context.save()
        #expect(try filed(folder + "/10000/11.dcm", saying: "1.2", in: context) == nil)
        #expect(try filed(folder + "/10000/11.dcm", saying: "1.9", in: context) == nil)
        #expect(try filed(folder + "/10000/11.dcm", saying: "1.2", last: kept, in: context) == nil)
    }

    @Test func aLinkedFileIsFoundByItsPath() throws {
        let context = try makeDatabaseContext()
        let linked = study("1.2", "LINKED", files: [], in: context), date = Date(timeIntervalSinceReferenceDate: 1000)
        linked.setValuesForKeys(["patientSex": "F", "date": date])
        let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context)
        image.setValue("/Volumes/CD/IM1", forKey: "pathString")
        image.setValue((linked.value(forKey: "series") as? Set<NSManagedObject>)?.first, forKey: "series")
        try context.save()
        let found = try filed("/Volumes/CD/IM1", saying: "1.2", in: context)
        #expect(found?.objectID == linked.objectID && found?.patientSex == "F" && found?.date == date)
        #expect(try filed("/Volumes/CD/IM2", saying: "1.2", in: context) == nil)
    }
}
