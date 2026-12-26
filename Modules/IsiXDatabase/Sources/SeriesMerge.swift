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

/// "Merge Series" of the browser, as written to the database. The selected
/// rows are series, or the images of a series the thumbnails show; a row
/// stands for its series.
public enum SeriesMerge {

    /// The series a row stands for: a series itself, the series of an image
    /// (its to-one relationship `series`), and, when `studies` is set, one of
    /// the series of a study.
    static func series(of row: NSManagedObject, studies: Bool) -> NSManagedObject? {
        switch row.entity.name {
        case "Series":
            return row
        case "Image":
            return row.value(forKey: "series") as? NSManagedObject
        case "Study" where studies:
            return (row.value(forKey: "series") as? NSSet)?.anyObject() as? NSManagedObject
        default:
            return nil
        }
    }

    private static func study(of series: NSManagedObject) -> NSManagedObject? {
        series.value(forKey: "study") as? NSManagedObject
    }

    /// Resolve every selected image or series before allowing a merge. Keep
    /// row order because the last DICOM series is the destination.
    public static func seriesForMerge(_ rows: [NSManagedObject], in context: NSManagedObjectContext,
                                      identity: (NSManagedObject) -> StudyMerge.PatientIdentity) -> [NSManagedObject]? {
        guard rows.count > 1 else { return nil }
        func available(_ object: NSManagedObject) -> Bool { object.managedObjectContext === context && !object.isDeleted }
        var selection: [NSManagedObject] = [], studies: [NSManagedObject] = []
        for row in rows {
            guard available(row), let series = series(of: row, studies: false), available(series),
                  let study = study(of: series), available(study) else { return nil }
            selection.append(series)
            studies.append(study)
        }
        guard selection.contains(where: { $0 !== selection[0] }),
              StudyMerge.sharePatient(StudyMerge.distinctStudies(studies), identity: identity) else { return nil }
        return selection
    }

    /// The series the others merge into: of the series the rows stand for,
    /// the last whose image is a DICOM file (StudyMerge.destinationSeries);
    /// otherwise the series of the first row.
    public static func destination(of rows: [NSManagedObject]) -> NSManagedObject? {
        let candidates = rows.map { series(of: $0, studies: true) }
        if let index = StudyMerge.destinationSeries(
            count: candidates.count,
            isSeries: { candidates[$0] != nil },
            imageExtension: { index in
                let image = (candidates[index]?.value(forKey: "images") as? NSSet)?.anyObject() as? NSManagedObject
                return image?.value(forKey: "extension")
            }) {
            return candidates[index]
        }
        return rows.first.flatMap { series(of: $0, studies: true) }
    }

    /// The series a merge of `rows` into `destination` takes the images of,
    /// each once: those the rows stand for. A study row merges nothing.
    public static func sources(of rows: [NSManagedObject], into destination: NSManagedObject) -> [NSManagedObject] {
        var found = Set<ObjectIdentifier>()
        return rows.compactMap { series(of: $0, studies: false) }.filter { $0 !== destination && found.insert(ObjectIdentifier($0)).inserted }
    }

    /// The studies a merge of `sources` into `destination` leaves without a
    /// series that `isImageSeries`, each once. The destination's study is not
    /// one of them. They would stay in the list with nothing to open, and what
    /// they have besides goes to the study of the destination.
    public static func studiesEmptied(by sources: [NSManagedObject], into destination: NSManagedObject,
                                      isImageSeries: (NSManagedObject) -> Bool) -> [NSManagedObject] {
        let leaving = Set(sources)
        return otherStudies(of: sources, than: destination).filter { study in
            !objects(study, "series").contains { !leaving.contains($0) && isImageSeries($0) }
        }
    }

    /// Moves the images of the series the rows stand for into `destination`
    /// and deletes those series, each once; a study row merges nothing. The
    /// destination's image count is reset for the database to recount.
    ///
    /// The ROIs of the images that come from another study, which are looked
    /// for in the study of an image, go with them, and the counts of the
    /// studies whose images changed are reset too. Answers those studies, the
    /// destination's first; none when all the series are of one. Not saved.
    @discardableResult
    public static func merge(_ rows: [NSManagedObject], into destination: NSManagedObject, in context: NSManagedObjectContext) -> [NSManagedObject] {
        let sources = sources(of: rows, into: destination)
        let study = destination.value(forKey: "study") as? NSManagedObject
        let others = otherStudies(of: sources, than: destination)
        for series in sources {
            let images = objects(series, "images")
            let former = series.value(forKey: "study") as? NSManagedObject
            for image in images { image.setValue(destination, forKey: "series") }
            // A study lists a deleted series until the context processes its changes, and would count its modality.
            series.setValue(nil, forKey: "study")
            context.delete(series)
            if let study, let former, former !== study { moveROIReports(of: images, from: former, to: study, in: context) }
        }
        destination.setValue(NSNumber(value: 0), forKey: "numberOfImages")
        guard let study, !others.isEmpty else { return [] }
        for changed in [study] + others { changed.setValue(NSNumber(value: 0), forKey: "numberOfImages") }
        return [study] + others
    }

    private static func objects(_ owner: NSManagedObject, _ relationship: String) -> [NSManagedObject] {
        (owner.value(forKey: relationship) as? NSSet)?.allObjects as? [NSManagedObject] ?? []
    }

    /// The studies of `sources` that are not the destination's, each once.
    private static func otherStudies(of sources: [NSManagedObject], than destination: NSManagedObject) -> [NSManagedObject] {
        guard let own = study(of: destination) else { return [] }
        return StudyMerge.distinctStudies(sources.map(study(of:))).filter { $0 !== own }
    }

    // MARK: The ROIs

    /// The series of the reports the ROIs of a study are in, one per image.
    private static func roiSeries(of study: NSManagedObject) -> [NSManagedObject] {
        objects(study, "series").filter {
            !$0.isDeleted && $0.value(forKey: "name") as? String == "OsiriX ROI SR" && ($0.value(forKey: "id") as? NSNumber)?.intValue == 5002
        }
    }

    /// Moves the reports of the ROIs of `images` from the study they were in to
    /// the ROI series of `study`, or to one made as the one they were in. A
    /// report names its image in its comment, by SOP Instance UID and frame.
    private static func moveROIReports(of images: [NSManagedObject], from former: NSManagedObject, to study: NSManagedObject,
                                       in context: NSManagedObjectContext) {
        let references = Set(images.compactMap { image in
            (image.value(forKey: "sopInstanceUID") as? String).map { "\($0)-\((image.value(forKey: "frameID") as? NSNumber)?.int32Value ?? 0)" }
        })
        for series in roiSeries(of: former) {
            let reports = objects(series, "images"), moving = reports.filter { ($0.value(forKey: "comment") as? String).map(references.contains) ?? false }
            guard !moving.isEmpty else { continue }
            let taking = roiSeries(of: study).first ?? copy(of: series, in: study, context)
            for report in moving { report.setValue(taking, forKey: "series") }
            taking.setValue(NSNumber(value: 0), forKey: "numberOfImages")
            if moving.count == reports.count { context.delete(series) } else { series.setValue(NSNumber(value: 0), forKey: "numberOfImages") }
        }
    }

    /// A series of `study` with the attributes of `series`, and no image. As
    /// they are stored: the accessors of a series change some and archive others.
    private static func copy(of series: NSManagedObject, in study: NSManagedObject, _ context: NSManagedObjectContext) -> NSManagedObject {
        let made = NSManagedObject(entity: series.entity, insertInto: context)
        for (name, attribute) in series.entity.attributesByName where !attribute.isTransient {
            series.willAccessValue(forKey: name)
            let value = series.primitiveValue(forKey: name)
            series.didAccessValue(forKey: name)
            made.willChangeValue(forKey: name)
            made.setPrimitiveValue(value, forKey: name)
            made.didChangeValue(forKey: name)
        }
        made.setValue(study, forKey: "study")
        return made
    }
}
