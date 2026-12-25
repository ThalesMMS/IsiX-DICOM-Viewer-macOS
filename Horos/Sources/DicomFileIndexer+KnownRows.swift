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
import IsiXDICOMFile
import IsiXPreferences

// What the database already has of the files an import brings.

extension DicomFileIndexer {

    // MARK: The study

    /// What `study` has already, but for the marker of an albums file.
    func known(of study: DicomStudy?) -> StudyFilling.Known {
        let series = (study?.series?.allObjects ?? []).compactMap { $0 as? DicomSeries }
        return .init(seriesKeys: series.filter { !SelectionImages.isNoAutodeletionSeries(name: $0.name, id: $0.id?.int32Value ?? 0) }.map { $0.seriesInstanceUID as String? })
    }

    /// Whether `study` has a series that is neither of reports nor of documents, nor the marker of an albums file.
    func hasImages(_ study: DicomStudy?) -> Bool {
        (study?.series?.allObjects ?? []).lazy.compactMap { $0 as? DicomSeries }.contains {
            !DICOMSOPClass.isStructuredReport($0.seriesSOPClassUID) && !DICOMSOPClass.isPDF($0.seriesSOPClassUID)
                && !SelectionImages.isNoAutodeletionSeries(name: $0.name, id: $0.id?.int32Value ?? 0)
        }
    }

    /// Once the files of the batch are read, the studies with images that were
    /// read again take the earliest date of those the list shows of them now. The
    /// date a correction replaced is in no file any more, and the earliest date
    /// wins file by file: a study corrected to a later day kept the former one.
    func takeDatesReadAgain(of studies: Set<DicomStudy>, defaultDate: Date) {
        for study in studies {
            let shown = (study.series?.allObjects ?? []).lazy.compactMap { $0 as? DicomSeries }.filter {
                DicomStudy.displaySeries(withSOPClassUID: $0.seriesSOPClassUID, andSeriesDescription: $0.name)
            }
            let dates = shown.flatMap { $0.images ?? [] }.map { ($0 as? DicomImage)?.date as Date? }
            if let date = StudyFilling.date(ofImages: dates, undefined: defaultDate), date != study.date { study.date = date }
        }
    }

    // MARK: A rebuild that keeps the index

    /// Reads the rows that `files`, those of a batch, have already, wherever the
    /// list shows them. Only for a rebuild, which reads the files the index has.
    /// In one request for the files known by their number and one for the others:
    /// neither column has an index, and each request reads the whole table.
    func readFiledRows(of files: [String], into cursor: DicomDatabaseImportCursor) {
        guard rebuilding, let context = database.managedObjectContext, let attributes = database.imageEntity()?.attributesByName,
              attributes["pathNumber"] != nil, attributes["pathString"] != nil else { return }
        let dataDirPath = database.dataDirPath()
        var numbers: [NSNumber] = [], names: [String] = []
        for file in files {
            switch DeleteQueueRules.indexName(ofFileAt: file, dataFolder: dataDirPath) {
            case .number(let number): numbers.append(NSNumber(value: number))
            case .name(let name), .path(let name): names.append(name)
            }
        }
        let asked = [numbers.isEmpty ? nil : NSPredicate(format: "pathNumber IN %@", numbers), names.isEmpty ? nil : NSPredicate(format: "pathString IN %@", names)]
        for predicate in asked.compactMap({ $0 }) {
            let request = NSFetchRequest<DicomImage>()
            request.entity = database.imageEntity()
            request.predicate = predicate
            request.returnsObjectsAsFaults = false
            request.relationshipKeyPathsForPrefetching = ["series.study"]
            for image in (try? context.fetch(request)) ?? [] {
                // An image of no series is not in the list, and its file has to be read.
                guard let uid = image.sopInstanceUID(), let series = image.series, let study = series.study else { continue }
                let name: DeleteQueueRules.IndexName
                if let number = image.pathNumber {
                    name = .number(number.int64Value)
                } else if let path = image.pathString {
                    name = path.hasPrefix("/") ? .path(path) : .name(path)
                } else {
                    continue
                }
                cursor.filedRows[name, default: []].append(.init(sopInstanceUID: uid, frame: image.frameID?.intValue ?? 0, studyUID: study.studyInstanceUID,
                                                                 patientUID: study.patientUID, seriesKey: series.seriesInstanceUID))
            }
        }
    }

    /// Whether the file being read stays where the index has it, and not where its
    /// `field`s say: the user merged, split or corrected the exam in the database
    /// alone, and the file read again would bring back what that undid.
    func isFiledElsewhere(_ field: (String) -> Any?, cursor: DicomDatabaseImportCursor) -> Bool {
        guard rebuilding, !cursor.filedRows.isEmpty, let file = cursor.newFile,
              let rows = cursor.filedRows[DeleteQueueRules.indexName(ofFileAt: file, dataFolder: database.dataDirPath())] else { return false }
        var instances: [ImportMatching.FiledInstance] = []
        for index in 0..<max((field("numberOfSeries") as? NSNumber)?.intValue ?? 0, 0) {
            let suffix = index == 0 ? "" : "\(index)"
            guard let uid = field("SOPUID" + suffix) as? String else { return false }
            instances.append(.init(sopInstanceUID: uid, seriesKeys: ["seriesID", "formerSeriesID"].compactMap { field($0 + suffix) as? String }))
        }
        return ImportMatching.isFiledElsewhere(rows, instances: instances, frames: (field("numberOfFrames") as? NSNumber)?.intValue ?? 1,
                                               studyUID: field("studyID") as? String, patientUID: field("patientUID") as? String)
    }

    // MARK: A file that takes the place of another

    /// Writes in the study and in the series what the file being read says of them,
    /// when it takes the row of `image`, not changed yet, from another file: with
    /// "Replace existing files with the newly received files", an exam corrected at
    /// its node and sent again under the same UIDs. What the file does not say
    /// stays, and so does what was made here: comments, state, report, albums and
    /// lock. Each field once a batch, from the first file that says it.
    func takeCorrections(_ field: (String) -> Any?, seriesNum: String, importedDate: Date?, replacing image: DicomImage, cursor: DicomDatabaseImportCursor) {
        guard preferences[DatabasePreferences.replacesWithNewIncomingFile] else { return }
        func isFirst(_ key: String, of object: NSManagedObject) -> Bool {
            cursor.correctedFields[object.objectID, default: []].insert(key).inserted
        }
        func take(_ key: String, _ kind: ImportMatching.StudyText = .plain, of object: NSManagedObject, _ write: (String) -> Void) {
            guard let value = field(key) as? String, ImportMatching.studyTakes(value, kind), isFirst(key, of: object) else { return }
            write(value)
        }
        if let study = cursor.study {
            take("accessionNumber", of: study) { study.accessionNumber = $0 }
            take("studyDescription", .description, of: study) { study.studyName = $0 }
            take("studyNumber", .studyID, of: study) { study.id = $0 }
            take("patientSex", of: study) { study.patientSex = $0 }
            take("referringPhysiciansName", of: study) { study.referringPhysician = $0 }
            take("performingPhysiciansName", of: study) { study.performingPhysician = $0 }
            take("institutionName", of: study) { study.institutionName = $0 }
        }
        if let series = cursor.series as? DicomSeries {
            take("seriesDescription" + seriesNum, .description, of: series) { series.name = $0 }
            take("protocolName", of: series) { series.seriesDescription = $0 }
            // The reader gives OT and 0 to a file without a modality or a number.
            if field("modality") as? String != "OT" { take("modality", of: series) { series.modality = $0 } }
            if let number = field("seriesNumber" + seriesNum) as? NSNumber, number.intValue != 0, isFirst("seriesNumber", of: series) { series.id = number }
            // Each image has its own date, and the series that of its first file: only a date that was corrected says another.
            if let importedDate, importedDate != image.date, isFirst("date", of: series) { series.date = importedDate }
        }
    }
}
