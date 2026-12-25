//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import CoreData
import IsiXDICOMNetwork

/// The images of a database as the routing decides on them, and what the
/// decision asks the database: the values of `RoutedFile` and `RoutedStudy`
/// read from the Core Data objects, the smart-album filters evaluated on
/// them, the earlier studies of a patient, and the C-FIND of a destination.
///
/// Used on the thread of the database's context, where the images were
/// read, and only there: it keeps the objects it read, by their IDs, to
/// answer about them. An exception raised in the database or the filter is
/// logged and thrown, and the rule that asked sends nothing.
final class DatabaseRoutingCatalog: RoutingCatalog {
    private let database: DicomDatabase
    private var images: [String: DicomImage] = [:]
    private var studies: [String: DicomStudy] = [:]
    private var studyValues: [ObjectIdentifier: RoutedStudy] = [:]
    private let generatedByApp = NSPredicate(format: "generatedByOsiriX == YES")
    private let importedFile = NSPredicate(format: "importedFile == YES")

    /// Whether the rule stops when the thread that applies it is cancelled.
    private let stopsWithThread: Bool
    /// Whether it did: what the rule chose is not whole.
    private(set) var wasStopped = false

    init(database: DicomDatabase, stopsWithThread: Bool = false) {
        self.database = database
        self.stopsWithThread = stopsWithThread
    }

    /// A query stopped halfway answers no study, which would read as a
    /// destination that has none.
    private func checkStop() throws {
        guard stopsWithThread, wasStopped || Thread.current.isCancelled else { return }
        wasStopped = true
        throw RoutingSelectionError("it was stopped")
    }

    /// The values of `images`, in their order.
    func snapshots(of images: [DicomImage]) -> [RoutedFile] {
        images.map(snapshot)
    }

    private func snapshot(_ image: DicomImage) -> RoutedFile {
        let id = image.objectID.uriRepresentation().absoluteString
        images[id] = image
        return RoutedFile(id: id, path: image.completePath(), study: snapshot(image.series?.study),
                          isImageStorage: image.isImageStorage()?.boolValue ?? false,
                          isGeneratedByApp: generatedByApp.evaluate(with: image),
                          isImported: importedFile.evaluate(with: image))
    }

    private func snapshot(_ study: DicomStudy?) -> RoutedStudy {
        guard let study else { return RoutedStudy(id: "") }
        if let known = studyValues[ObjectIdentifier(study)] { return known }
        let id = study.objectID.uriRepresentation().absoluteString
        let values = RoutedStudy(id: id, studyInstanceUID: study.studyInstanceUID, patientID: study.patientID,
                                 patientUID: study.patientUID, patientName: study.name, studyName: study.studyName,
                                 modality: study.modality, date: study.date)
        studies[id] = study
        studyValues[ObjectIdentifier(study)] = values
        return values
    }

    /// What a query throws for the NSException its Objective-C raised, which
    /// the former @catch logged.
    private static func routingFailure(_ exception: NSException) -> RoutingSelectionError {
        LogText.log(exception, stack: true, in: "-[DicomDatabase(Routing) __applyRoutingRules:toImages:]")
        return RoutingSelectionError(raised: exception.reason ?? exception.name.rawValue)
    }

    /// Why `filter` cannot be the filter of a rule, nil when it can: it cannot
    /// be read or, tried in memory on an image of `database` as the routing
    /// applies it, asks for a field that no image has. Each comparison is
    /// tried by itself too, as one may be decided before the next is reached.
    static func problem(ofFilter filter: String, in database: DicomDatabase?) -> String? {
        var problem: NSException?
        var predicate: NSPredicate?
        problem = HorosObjCException.caught { predicate = DicomDatabase.predicate(forSmartAlbumFilter: filter) }
        if problem == nil, let predicate, let database {
            database.performBlockAndWait {
                let request = NSFetchRequest<NSManagedObject>()
                request.entity = database.imageEntity()
                request.fetchLimit = 1
                guard let image = (try? database.managedObjectContext?.fetch(request))?.first else { return }
                let parts = comparisons(of: predicate).lazy.compactMap { failure(of: $0, on: image) }
                    .filter { $0.name == .undefinedKeyException }
                problem = failure(of: predicate, on: image) ?? parts.first
            }
        }
        return problem.map { RoutingSelectionError(raised: $0.reason ?? $0.name.rawValue).reason }
    }

    private static func comparisons(of predicate: NSPredicate) -> [NSPredicate] {
        guard let compound = predicate as? NSCompoundPredicate else { return [predicate] }
        return compound.subpredicates.flatMap { ($0 as? NSPredicate).map(comparisons(of:)) ?? [] }
    }

    /// What evaluating `predicate` on `image` raises, but for a DICOM
    /// attribute that this image does not have and another may.
    private static func failure(of predicate: NSPredicate, on image: NSManagedObject) -> NSException? {
        guard let raised = HorosObjCException.caught({ _ = predicate.evaluate(with: image) }) else { return nil }
        return isMissingAttribute(raised) ? nil : raised
    }

    /// Whether `raised` says that the image read has no value of a DICOM
    /// attribute, and not that the name is no attribute.
    private static func isMissingAttribute(_ raised: NSException) -> Bool {
        raised.name == .undefinedKeyException && DICOMKeyword.standardTag(for: raised.userInfo?["NSUnknownUserInfoKey"] as? String) != nil
    }

    /// Whether `predicate` is true of `image`: nil when that hangs on a DICOM
    /// attribute the image does not have, whose comparison raises. AND and OR
    /// are still decided by their other conditions when those can; NOT of what
    /// is not known is not known.
    private static func matches(_ predicate: NSPredicate, _ image: DicomImage) throws -> Bool? {
        guard let compound = predicate as? NSCompoundPredicate else {
            var result = false
            guard let raised = HorosObjCException.caught({ result = predicate.evaluate(with: image) }) else { return result }
            guard isMissingAttribute(raised) else { throw routingFailure(raised) }
            return nil
        }
        let parts = compound.subpredicates.compactMap { $0 as? NSPredicate }
        if compound.compoundPredicateType == .not {
            guard let part = parts.first, let result = try matches(part, image) else { return nil }
            return !result
        }
        let deciding = compound.compoundPredicateType == .or
        var known = true
        for part in parts {
            let result = try matches(part, image)
            if result == deciding { return deciding }
            if result == nil { known = false }
        }
        return known ? !deciding : nil
    }

    // MARK: RoutingCatalog

    func files(_ files: [RoutedFile], matchingFilter filter: String) throws -> [RoutedFile] {
        guard let predicate = try HorosObjCException.throwing(Self.routingFailure, { DicomDatabase.predicate(forSmartAlbumFilter: filter) })
        else { return files }
        // Each image by itself: one without the attribute the filter asks for
        // does not match, and the others are sent.
        return try files.filter { file in try images[file.id].flatMap { try Self.matches(predicate, $0) } ?? false }
    }

    func studies(ofPatientUID patientUID: String) throws -> [RoutedStudy] {
        try checkStop()
        return try HorosObjCException.throwing(Self.routingFailure) {
            let found = database.objects(forEntity: database.studyEntity(),
                                         predicate: NSPredicate(format: "patientUID == %@", patientUID)) ?? []
            return found.compactMap { $0 as? DicomStudy }.map(snapshot)
        }
    }

    func files(of study: RoutedStudy) throws -> [RoutedFile] {
        try checkStop()
        return try HorosObjCException.throwing(Self.routingFailure) {
            var files: [RoutedFile] = []
            for case let series as DicomSeries in studies[study.id]?.series?.allObjects ?? [] {
                for case let image as DicomImage in series.images ?? [] {
                    files.append(snapshot(image))
                }
            }
            return files
        }
    }

    func fileCount(ofStudyOf file: RoutedFile) throws -> Int32 {
        try HorosObjCException.throwing(Self.routingFailure) { studies[file.study.id]?.noFiles()?.int32Value ?? 0 }
    }

    func remoteImageCounts(ofStudyInstanceUID studyInstanceUID: String, on node: DICOMNode) throws -> [Int32] {
        try checkStop()
        let counts: [Int32] = try HorosObjCException.throwing(Self.routingFailure) {
            let answers = QueryController.queryStudyInstanceUID(studyInstanceUID, server: node.propertyList, showErrors: false) ?? []
            return answers.map { ($0 as? DCMTKQueryNode)?.numberImages()?.int32Value ?? 0 }
        }
        try checkStop()
        return counts
    }
}
