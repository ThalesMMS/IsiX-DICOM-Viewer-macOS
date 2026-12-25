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
import IsiXDICOMNetwork
import IsiXImaging

/// The patient a file names, or a study of the index: what the import files a
/// study by besides its Study Instance UID. The metadata window gives it to the
/// files of a study it corrects, and the server of a shared database to those
/// of a study a client corrects.
struct StudyPatient: Equatable {
    var name: String?, id: String?, birthDate: Date?

    init(elements: [String: Any]) {
        name = elements["patientName"] as? String
        id = elements["patientID"] as? String
        birthDate = elements["patientBirthDate"] as? Date
    }

    /// The name as the index stores it: the study's accessor changes it.
    init(of study: DicomStudy) {
        study.willAccessValue(forKey: "name")
        name = study.primitiveValue(forKey: "name") as? String
        study.didAccessValue(forKey: "name")
        id = study.patientID
        birthDate = study.dateOfBirth
    }

    init(_ correction: SharedDatabasePatientCorrection) {
        name = correction.name
        id = correction.patientID
        birthDate = correction.birthDate.flatMap { DICOMCalendarDate.date(with: $0, calendarFormat: "%Y%m%d") as Date? }
    }

    /// As a file has it.
    var birthDateText: String? {
        birthDate.flatMap { DICOMCalendarDate.string(from: $0, calendarFormat: "%Y%m%d") }
    }

    /// The identifier the import files this patient by.
    var uid: String? {
        var elements: [String: Any] = [:]
        elements["patientName"] = name
        elements["patientID"] = id
        elements["patientBirthDate"] = birthDate
        return DicomFile.patientUID(elements)
    }

    /// Makes `study` of this patient, whose identifier is `uid`, in its context.
    func assign(to study: DicomStudy, uid: String?) {
        study.name = name
        study.patientID = id
        study.dateOfBirth = birthDate
        study.patientUID = uid
    }

    // MARK: The files

    /// What the import reads of a file, `parsed` when it was read already.
    static func elements(of parsed: DicomFile? = nil, at path: String) -> [String: Any]? {
        var file = parsed
        if file == nil { HorosObjCException.caught { file = DicomFile(path, dicomOnly: true) } }
        return file?.dicomElements() as? [String: Any]
    }

    /// The Study Instance UID the import files a file by that has none: it comes
    /// from the patient's name, so a file whose name is corrected needs it
    /// written, or goes to another study. Nil for a file with its own.
    static func derivedStudyUID(in elements: [String: Any]) -> String? {
        elements["studyIDIsDerived"] as? Bool == true ? elements["studyID"] as? String : nil
    }

    /// The Series Instance UID the index has for a file that has none and is
    /// grouped by the patient's name: with another name it makes another series,
    /// so it needs the UID written too, `indexed` when the index names its series
    /// by one, else the one derived from what groups it now. Nil for a file with
    /// its own, or whose series does not come from the name.
    static func derivedSeriesUID(in elements: [String: Any], indexed: String? = nil) -> String? {
        guard let uid = elements["seriesDICOMUID"] as? String, uid.hasPrefix(DerivedUID.seriesRoot() + "."),
              key(of: elements["seriesID"], in: elements, taking: uid) != nil || key(of: elements["formerSeriesID"], in: elements, taking: uid) != nil else { return nil }
        return DerivedUID.isConformantUID(indexed) ? indexed : uid
    }

    /// The UID to write in the files of `series`, and the key the import finds the
    /// series by once they have it. Nil when the index does not name it by the
    /// patient of `elements`, those of one of its files, or that file has a UID.
    static func identity(of series: DicomSeries, fileElements elements: [String: Any]) -> (uid: String, key: String)? {
        // Named by the UID already, which this file did not take, or is an older copy without.
        if let uid = uidInKey(of: series) { return derivedSeriesUID(in: elements) == nil ? nil : (uid, series.seriesInstanceUID) }
        guard key(of: series.seriesInstanceUID, in: elements, taking: "") != nil,
              let uid = derivedSeriesUID(in: elements, indexed: series.seriesDICOMUID),
              let key = key(of: series.seriesInstanceUID, in: elements, taking: uid) else { return nil }
        return (uid, key)
    }

    /// The Series Instance UID of a series whose key has it.
    static func uidInKey(of series: DicomSeries) -> String? {
        guard let uid = series.seriesDICOMUID, DerivedUID.isConformantUID(uid), let key = series.seriesInstanceUID, key.contains(uid) else { return nil }
        return uid
    }

    private static func key(of series: Any?, in elements: [String: Any], taking uid: String) -> String? {
        DICOMImportRules.seriesKey(series as? String, groupedByName: elements["patientName"] as? String,
                                   seriesNumber: (elements["seriesNumber"] as? NSNumber)?.intValue ?? 0, taking: uid)
    }

    /// Gives the series of `study` that the index names by another name than this
    /// patient's the identity they have once `give` wrote in their files, so that
    /// they are found again with their key images and comments. The UID to write,
    /// by the series. A file is read of those that can be such a series alone.
    func keepSeries(of study: DicomStudy) -> [NSManagedObjectID: String] {
        var uids: [NSManagedObjectID: String] = [:]
        for case let series as DicomSeries in study.series?.allObjects ?? [] {
            if let uid = Self.uidInKey(of: series) {
                uids[series.objectID] = uid
                continue
            }
            for case let image as DicomImage in series.images ?? [] {
                guard let path = image.completePath(), let elements = autoreleasepool(invoking: { Self.elements(at: path) }) else { continue }
                if elements["patientName"] as? String != name, let identity = Self.identity(of: series, fileElements: elements) {
                    (series.seriesDICOMUID, series.seriesInstanceUID) = (identity.uid, identity.key)
                    uids[series.objectID] = identity.uid
                }
                break
            }
        }
        return uids
    }

    /// The patient of the file, nil when it cannot be read.
    static func ofFile(at path: String) -> StudyPatient? {
        autoreleasepool { elements(at: path).map(StudyPatient.init(elements:)) }
    }

    /// Writes the patient into a file: only what the file says otherwise, so
    /// that a character set that takes no name still takes a date. `seriesUID` is
    /// the one the index has for a file without a Series Instance UID.
    func give(toFileAt path: String, seriesUID: String? = nil) -> Bool {
        guard let elements = autoreleasepool(invoking: { Self.elements(at: path) }) else { return false }
        let own = StudyPatient(elements: elements)
        var edits: [[Any]] = [], texts: [String] = []
        func write(_ tag: String, _ value: String?) {
            edits.append([DICOMAttributeTag(tagString: tag)] + (value.map { [$0] } ?? []))
        }
        if own.name != name {
            write("(0010,0010)", name); texts += [name].compactMap { $0 }
            if let uid = Self.derivedStudyUID(in: elements) { write("(0020,000D)", uid) }
            if let uid = Self.derivedSeriesUID(in: elements, indexed: seriesUID) { write("(0020,000E)", uid) }
        }
        if own.id != id { write("(0010,0020)", id); texts += [id].compactMap { $0 } }
        if own.birthDate != birthDate { write("(0010,0030)", birthDateText) }
        guard !edits.isEmpty else { return true }

        var refused: ObjCBool = false, written = false
        HorosObjCException.logged("-[StudyPatient giveToFileAtPath:]", stack: true) {
            let characterSet = XMLController.characterSetToDeclare(forValues: texts, inDicomFile: path, refused: &refused)
            guard !refused.boolValue else { return }
            if let characterSet { edits.insert([DICOMAttributeTag(tagString: StudyMerge.characterSetTag), characterSet], at: 0) }
            written = XMLController.modifyDicom(edits, dicomFiles: [path])
        }
        return written
    }
}

/// The correction of a patient a client of the shared database asks for, on the
/// computer that shares it, where the study has its report, its ROIs and the
/// files the client does not have.
enum SharedPatientCorrection {
    /// The time between two signs of life while the files are written; the
    /// client gives up after 45 s of silence.
    private static let interval: TimeInterval = 5

    /// Gives the study the patient, in the index of `database`, on the queue of
    /// its context, and then in all the files the database keeps of it: the
    /// images the client sends next find the study, one that never arrives has
    /// the right patient here, and a rebuild does not part them. `accepted` is
    /// called once the index has the patient, `working` while the files are
    /// written. The number of files that did not take it, or nil, with nothing
    /// changed, when the study is not there or the index has that one already.
    static func apply(_ correction: SharedDatabasePatientCorrection, in database: DicomDatabase,
                      accepted: () -> Void, working: () -> Void) -> Int? {
        let patient = StudyPatient(correction)
        var left: Int?
        HorosObjCException.logged("+[SharedPatientCorrection apply:]", stack: true) {
            guard let context = database.managedObjectContext, let uid = patient.uid else { return }
            let request = NSFetchRequest<DicomStudy>(entityName: "Study")
            request.predicate = NSPredicate(format: "studyInstanceUID == %@", correction.studyInstanceUID)
            guard let found = try? context.fetch(request),
                  // Else one that has the patient already: the answer to the first request was lost.
                  let study = found.first(where: { $0.patientUID == correction.formerPatientUID })
                    ?? found.first(where: { ImportMatching.isSamePatient(file: uid, study: $0.patientUID) }),
                  case .keepsImages(let patientUID) = EditedStudyRule.outcome(
                    of: .init(studyInstanceUID: study.studyInstanceUID, patientUID: study.patientUID),
                    files: [.init(studyInstanceUID: study.studyInstanceUID, patientUID: uid)], editsEveryImage: true,
                    isTaken: { uid in found.contains { $0 !== study && ImportMatching.isSamePatient(file: uid, study: $0.patientUID) } }) else { return }
            // Not the files of images linked where they are, which are not the database's to change.
            var files: [String: NSManagedObjectID] = [:]
            for case let series as DicomSeries in study.series?.allObjects ?? [] {
                for case let image as DicomImage in series.images ?? [] {
                    if let path = image.completePath(), DatabaseCopyRule.isManagedFile(path, in: database.dataDirPath()) { files[path] = series.objectID }
                }
            }
            let seriesUIDs = patient.keepSeries(of: study)
            let former = StudyIdentity(of: study)
            patient.assign(to: study, uid: patientUID)
            guard database.save(nil) else {
                context.rollback()
                return
            }
            PortalLinkFollowing.follow([StudyIdentityChange(from: former, to: StudyIdentity(of: study))].compactMap { $0 }, savedIn: context)
            // From here on the study is corrected, whatever becomes of its files.
            left = files.count
            accepted()
            var last = ProcessInfo.processInfo.systemUptime
            for (path, series) in files.sorted(by: { $0.key < $1.key }) {
                if patient.give(toFileAt: path, seriesUID: seriesUIDs[series]) { left! -= 1 }
                let now = ProcessInfo.processInfo.systemUptime
                if now - last >= interval {
                    working()
                    last = now
                }
            }
        }
        if let left, left > 0 { NSLog("---- shared database: %d file(s) of a corrected study keep the former patient", Int32(left)) }
        return left
    }
}

/// The images a client of the shared database gave to another study, or other
/// identifiers, taken out of the place they were in on the computer that shares
/// it, where an upload only adds.
enum SharedReplacedImages {
    private typealias Identifiers = SharedDatabaseReplacedImages.Image.Identifiers

    /// The study of `replaced`, nil when the index has none, and those of its
    /// images that another one takes the place of: one of the new identifiers,
    /// or, for an image that kept its own, one in another study. An image without
    /// it stays, whatever the client says: the edited file did not come, or was
    /// filed in the same place. So does an image of another series that has the
    /// same SOP Instance UID as one that left: some equipment gives it to two.
    /// Nil when the index cannot be read.
    private static func find(_ replaced: SharedDatabaseReplacedImages, in context: NSManagedObjectContext) -> (study: DicomStudy?, leaving: [DicomImage])? {
        let studies = NSFetchRequest<DicomStudy>(entityName: "Study")
        studies.predicate = NSPredicate(format: "studyInstanceUID == %@", replaced.studyInstanceUID)
        guard let found = try? context.fetch(studies) else { return nil }
        guard let study = found.first(where: { $0.patientUID == replaced.patientUID })
            ?? found.first(where: { ImportMatching.isSamePatient(file: replaced.patientUID, study: $0.patientUID) }) else { return (nil, []) }
        guard !replaced.images.isEmpty else { return (study, []) }

        let encoded = Set(replaced.images.flatMap { [$0.former.instance, $0.new.instance] }).compactMap { DicomImage.sopInstanceUIDEncode($0) }
        let named = NSFetchRequest<DicomImage>(entityName: "Image")
        // The index can have a zero byte after an identifier.
        named.predicate = NSPredicate(format: "compressedSopInstanceUID IN %@", encoded + encoded.map { $0 + [0] })
        guard let images = try? context.fetch(named) else { return nil }
        var own: [(image: DicomImage, identifiers: Identifiers)] = [], present = Set<Identifiers>(), elsewhere = Set<String>()
        for image in images {
            guard let instance = image.sopInstanceUID() as String?, let owner = image.series?.study as DicomStudy? else { continue }
            let identifiers = Identifiers(series: image.series?.seriesDICOMUID ?? "", instance: instance)
            present.insert(identifiers)
            if owner === study { own.append((image, identifiers)) } else { elsewhere.insert(instance) }
        }
        let leaving = Set(replaced.images.filter { $0.isRenamed ? present.contains($0.new) : elsewhere.contains($0.new.instance) }.map(\.former))
        return (study, own.filter { leaving.contains($0.identifiers) }.map(\.image))
    }

    /// The series `remove` takes images out of, on the queue of the context of `database`.
    static func series(losing replaced: SharedDatabaseReplacedImages, in database: DicomDatabase) -> Set<URL> {
        var series = Set<URL>()
        guard !replaced.images.isEmpty, let context = database.managedObjectContext else { return series }
        HorosObjCException.logged("+[SharedReplacedImages seriesLosing:]", stack: true) {
            series = Set((find(replaced, in: context)?.leaving ?? []).compactMap { $0.series?.objectID.uriRepresentation() })
        }
        return series
    }

    /// Closes the viewers of `series` on this computer, as a local edit does,
    /// which saves the ROIs they have not saved. False while one is closing, with
    /// a question about ROIs that could not be saved: its images stay for now.
    @MainActor static func closeViewers(of series: Set<URL>) -> Bool {
        // Not the displayed ones, which leave out a viewer that is closing.
        let viewers = ((ViewerController.get2DViewers() as? [Any]) ?? []).compactMap { $0 as? ViewerController }.filter { viewer in
            // Each point in time of a 4D viewer can be a series.
            (0..<max(Int(viewer.maxMovieIndex()), 1)).contains { time in
                let shown = (viewer.fileList(time)?.firstObject as? DicomImage)?.series
                return shown.map { series.contains($0.objectID.uriRepresentation()) } ?? false
            }
        }
        guard !viewers.contains(where: { $0.windowWillClose() }) else { return false }
        for viewer in viewers where !viewer.windowWillClose() { viewer.window?.close() }
        return true
    }

    /// Deletes the images of the study that others take the place of (`find`),
    /// with their files, on the queue of the context of `database`, and what they
    /// leave without anything (XMLController.delete). Whether the index has the
    /// study; nil when it could not be read or saved, and the client asks again.
    static func remove(_ replaced: SharedDatabaseReplacedImages, in database: DicomDatabase) -> Bool? {
        var known: Bool?
        // Not while an import holds the rows.
        database.databaseWriterGate.withExclusiveWrite {
            HorosObjCException.logged("+[SharedReplacedImages remove:]", stack: true) {
                guard let context = database.managedObjectContext, !database.databaseWriterGate.isRetired(context.persistentStoreCoordinator) else { return }
                // The viewers that closed may have saved ROIs in the study.
                context.refreshAllObjects()
                guard let (study, leaving) = find(replaced, in: context) else { return }
                guard study != nil, !leaving.isEmpty else {
                    if study != nil, !replaced.images.isEmpty {
                        NSLog("---- shared database: no other image takes the place of the %d a client replaced", Int32(replaced.images.count))
                    }
                    known = study != nil
                    return
                }
                guard XMLController.delete(leaving, from: database) else { return }
                known = true
                // Clients that updated between the upload and now update again.
                let modified = Date.timeIntervalSinceReferenceDate
                database.timeOfLastModification = modified
                (database.mainDatabase as? DicomDatabase)?.timeOfLastModification = modified
            }
        }
        return known
    }
}
