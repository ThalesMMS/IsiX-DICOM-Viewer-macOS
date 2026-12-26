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

/// A series of `count` images of `study`, whose files have `fileExtension`.
private func addSeries(_ name: String, _ count: Int, fileExtension: String, to study: NSManagedObject,
                       in context: NSManagedObjectContext) -> (series: NSManagedObject, images: [NSManagedObject]) {
    let series = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context)
    series.setValue(name, forKey: "name")
    series.setValue(NSNumber(value: count), forKey: "numberOfImages")
    series.setValue(study, forKey: "study")
    let images = (1...count).map { number -> NSManagedObject in
        let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context)
        image.setValue(NSNumber(value: number), forKey: "instanceNumber")
        image.setValue(fileExtension, forKey: "extension")
        image.setValue(series, forKey: "series")
        return image
    }
    return (series, images)
}

private func images(of series: NSManagedObject) -> Set<NSManagedObject> {
    (series.value(forKey: "images") as? Set<NSManagedObject>) ?? []
}

@Suite @MainActor struct SeriesMergeTests {

    @Test func selectedSeriesAndImagesMustBelongToOnePatient() throws {
        let context = try makeDatabaseContext()
        let first = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        let second = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        let a = addSeries("A", 2, fileExtension: "dcm", to: first, in: context)
        let b = addSeries("B", 1, fileExtension: "dcm", to: first, in: context)
        let c = addSeries("C", 1, fileExtension: "dcm", to: second, in: context)
        try context.save()

        var otherID = "43"
        func selection(_ rows: [NSManagedObject]) -> [NSManagedObject]? {
            SeriesMerge.seriesForMerge(rows, in: context) { study in
                .init(name: "DOE", patientID: study === first ? "42" : otherID, patientUID: "shared", birthDate: nil, identifierDay: nil)
            }
        }
        #expect(selection([]) == nil)
        #expect(selection(a.images) == nil)
        #expect(selection([a.series, b.series]) == [a.series, b.series])
        #expect(selection([a.images[0], b.series, a.images[1]]) == [a.series, b.series, a.series])
        #expect(selection([a.series, c.series]) == nil)
        #expect(selection([a.series, c.images[0], b.series]) == nil)
        #expect(selection([a.series, second, b.series]) == nil)
        otherID = "42"
        #expect(selection([a.series, c.images[0]]) == [a.series, c.series])
        context.delete(c.series)
        #expect(selection([a.series, b.series, c.series]) == nil)
    }

    @Test func anImageStandsForItsSeriesAsTheDestination() throws {
        let context = try makeDatabaseContext()
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        let a = addSeries("A", 3, fileExtension: "dcm", to: study, in: context)
        let b = addSeries("B", 2, fileExtension: "jpg", to: study, in: context)

        // An image of A first, then series B, whose files are not DICOM: the
        // destination is A, the series the image stands for.
        #expect(SeriesMerge.destination(of: [a.images[0], b.series]) === a.series)
        // Only images, as when the thumbnails show a series' images.
        #expect(SeriesMerge.destination(of: [a.images[1], a.images[2]]) === a.series)
        // No DICOM candidate: the series of the first row.
        #expect(SeriesMerge.destination(of: [b.images[0], b.series]) === b.series)
        // The last DICOM candidate wins, an image's series included.
        let c = addSeries("C", 1, fileExtension: "dcm", to: study, in: context)
        #expect(SeriesMerge.destination(of: [c.series, a.images[0]]) === a.series)
        #expect(SeriesMerge.destination(of: [a.images[0], c.series]) === c.series)
        #expect(SeriesMerge.destination(of: []) == nil)
    }

    @Test func mergingIntoAnImagesSeriesMovesTheImagesAndDeletesTheOthers() throws {
        let context = try makeDatabaseContext()
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        let a = addSeries("A", 3, fileExtension: "dcm", to: study, in: context)
        let b = addSeries("B", 2, fileExtension: "jpg", to: study, in: context)
        try context.save()

        let rows = [a.images[0], b.series]
        let destination = try #require(SeriesMerge.destination(of: rows))
        SeriesMerge.merge(rows, into: destination, in: context)
        try context.save()

        #expect(destination === a.series)
        #expect(images(of: a.series) == Set(a.images + b.images))
        #expect(b.series.isDeleted || b.series.managedObjectContext == nil)
        #expect(try fetch("Series", in: context) == [a.series])
        #expect(try fetch("Image", in: context).count == 5)
        #expect((a.series.value(forKey: "numberOfImages") as? NSNumber)?.intValue == 0)
    }

    @Test func eachSeriesMergesOnceAndAStudyRowMergesNothing() throws {
        let context = try makeDatabaseContext()
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        let other = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        let a = addSeries("A", 2, fileExtension: "dcm", to: study, in: context)
        let b = addSeries("B", 2, fileExtension: "dcm", to: study, in: context)
        let kept = addSeries("Kept", 1, fileExtension: "dcm", to: other, in: context)
        try context.save()

        // B twice (the series and one of its images) and a study row.
        let rows = [b.series, b.images[1], other, a.series]
        let destination = try #require(SeriesMerge.destination(of: rows))
        #expect(destination === a.series)
        SeriesMerge.merge(rows, into: destination, in: context)
        try context.save()

        #expect(images(of: a.series) == Set(a.images + b.images))
        #expect(Set(try fetch("Series", in: context)) == [a.series, kept.series])
        #expect(images(of: kept.series) == Set(kept.images))
    }

    // MARK: Series of two studies

    /// A study with an image series for each of `counts`, whose images are
    /// "<name>.<series>.<number>", and a report of the ROIs of each of `drawn`.
    private func study(_ name: String, _ counts: [Int], drawn: [String], in context: NSManagedObjectContext) -> (study: NSManagedObject, series: [NSManagedObject]) {
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        study.setValue(name, forKey: "name")
        study.setValue(NSNumber(value: counts.reduce(0, +)), forKey: "numberOfImages")
        let series = counts.enumerated().map { index, count in
            let made = addSeries("CT", count, fileExtension: "dcm", to: study, in: context)
            for (number, image) in made.images.enumerated() {
                image.setValue("\(name).\(index + 1).\(number + 1)", forKey: "sopInstanceUID")
                image.setValue(NSNumber(value: 0), forKey: "frameID")
            }
            return made.series
        }
        if !drawn.isEmpty {
            let reports = addSeries("OsiriX ROI SR", drawn.count, fileExtension: "dcm", to: study, in: context)
            reports.series.setValue(NSNumber(value: 5002), forKey: "id")
            reports.series.setValue("UID of \(name)", forKey: "seriesInstanceUID")
            for (report, image) in zip(reports.images, drawn) { report.setValue(image + "-0", forKey: "comment") }
        }
        return (study, series)
    }

    /// The images of the reports of the ROIs of a study, as a viewer looks for them there.
    private func drawn(_ study: NSManagedObject) -> Set<String> {
        let series = (study.value(forKey: "series") as? Set<NSManagedObject> ?? []).filter { $0.value(forKey: "name") as? String == "OsiriX ROI SR" }
        return Set(series.flatMap { images(of: $0) }.compactMap { $0.value(forKey: "comment") as? String })
    }

    private func count(_ study: NSManagedObject) -> Int? { (study.value(forKey: "numberOfImages") as? NSNumber)?.intValue }

    @Test func theROIsOfAnImageFollowItToAnotherStudy() throws {
        for ownROIs in [[], ["B.1.1"]] {
            let context = try makeDatabaseContext()
            let a = study("A", [2, 1], drawn: ["A.1.1", "A.1.2", "A.2.1"], in: context), b = study("B", [1], drawn: ownROIs, in: context)
            try context.save()

            // The second series of A stays there, with its ROIs.
            let changed = SeriesMerge.merge([a.series[0], b.series[0]], into: b.series[0], in: context)
            try context.save()

            #expect(changed == [b.study, a.study])
            #expect(images(of: b.series[0]).count == 3)
            #expect(drawn(b.study) == Set((ownROIs + ["A.1.1", "A.1.2"]).map { $0 + "-0" }))
            #expect(drawn(a.study) == ["A.2.1-0"])
            #expect(count(a.study) == 0 && count(b.study) == 0)
            let reports = try #require((b.study.value(forKey: "series") as? Set<NSManagedObject>)?.first { $0.value(forKey: "name") as? String == "OsiriX ROI SR" })
            #expect((reports.value(forKey: "id") as? NSNumber)?.intValue == 5002)
            #expect(reports.value(forKey: "seriesInstanceUID") as? String == (ownROIs.isEmpty ? "UID of A" : "UID of B"))
            #expect(try fetch("Image", in: context).count == 4 + 3 + ownROIs.count)
        }
    }

    /// The modalities of the studies are listed again before the merge is saved.
    @Test func aStudyNoLongerListsASeriesThatWasMergedBeforeTheSave() throws {
        let context = try makeDatabaseContext()
        let a = study("A", [1, 1], drawn: [], in: context), b = study("B", [1, 1], drawn: [], in: context)
        try context.save()
        _ = SeriesMerge.merge([a.series[0], b.series[1], b.series[0]], into: b.series[0], in: context)
        #expect(a.study.value(forKey: "series") as? Set<NSManagedObject> == [a.series[1]])
        #expect(b.study.value(forKey: "series") as? Set<NSManagedObject> == [b.series[0]])
        try context.save()
        #expect(try fetch("Series", in: context).count == 2 && images(of: b.series[0]).count == 3)
    }

    @Test func aStudyLeftWithoutImageSeriesIsTold() throws {
        let context = try makeDatabaseContext()
        let a = study("A", [1], drawn: ["A.1.1"], in: context), b = study("B", [1], drawn: [], in: context), c = study("C", [1, 1], drawn: [], in: context)
        func emptied(_ rows: [NSManagedObject]) -> [NSManagedObject] {
            SeriesMerge.studiesEmptied(by: SeriesMerge.sources(of: rows, into: b.series[0]), into: b.series[0]) {
                $0.value(forKey: "name") as? String == "CT"
            }
        }
        #expect(emptied([a.series[0], b.series[0], c.series[0]]) == [a.study])
        #expect(emptied([c.series[0], c.series[1], c.series[0], b.series[0]]) == [c.study])
        #expect(emptied([b.series[0], a.study]).isEmpty)
    }

    @Test func seriesOfOneStudyLeaveItsReportsAndItsCountAlone() throws {
        let context = try makeDatabaseContext()
        let a = study("A", [1, 1], drawn: ["A.1.1", "A.2.1"], in: context)
        try context.save()
        #expect(SeriesMerge.merge(a.series, into: a.series[1], in: context).isEmpty)
        try context.save()
        #expect(drawn(a.study) == ["A.1.1-0", "A.2.1-0"] && count(a.study) == 2 && images(of: a.series[1]).count == 2)
    }
}
