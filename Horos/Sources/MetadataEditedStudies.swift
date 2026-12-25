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
import IsiXDICOMFile
import IsiXDICOMNetwork
import IsiXDatabase

/// The studies whose files the metadata window edits.
///
/// The edited files are read again, and the index files them by Study Instance
/// UID and patient: with another name, ID or birth date they made another study,
/// and the one they left was deleted with its report, its ROIs and all that the
/// list does not show. A study whose images all changed patient is the same
/// study: it takes the patient before the files are read again, and so do its
/// files the edit did not list. A study that loses only some of its images
/// keeps the rest, which the person is asked about first (EditedStudyRule).
@MainActor struct MetadataEditedStudies {
    private struct Edited {
        let study: DicomStudy
        /// Its images in the edited files: every frame of a file has a row.
        var images: [(row: DicomImage, path: String)] = []
        /// Its images in other files.
        var others: [DicomImage] = []
        /// Its images among those edited whose files are left as they are: they
        /// cannot be written, and the person chose to go on without them.
        var left: [DicomImage] = []
        /// Whether none of `others` is of a series the list shows.
        var isWhole = true

        var identity: EditedStudyRule.Identity { .init(studyInstanceUID: study.studyInstanceUID, patientUID: study.patientUID) }
    }

    private let database: DicomDatabase
    private let studies: [Edited]
    /// What the studies were filed by before the edits.
    private let identities: [StudyIdentity?]
    /// The studies the server of a shared database corrected before the files
    /// are written: their edited files, and the patient.
    private var corrected: [(paths: [String], patient: StudyPatient)] = []
    /// The images the edits take out of studies of a shared database, or of
    /// their place in them, whose server is to take them out too: the study,
    /// their edited files, and whether these have another Series and another SOP
    /// Instance UID.
    private var parted: [(study: Edited, files: [File], series: Bool, instance: Bool)] = []
    /// The files that were given the Series Instance UID the index had for them,
    /// and their series, with the key each had (`keepUIDs`).
    private var identified: (paths: [String], series: [(row: DicomSeries, key: String?, uid: String?)]) = ([], [])
    /// How many files the server could not give the patient.
    private(set) var filesLeftAtServer = 0

    /// The studies of `rows`, the images an edit is for, whose files are `files`;
    /// without the files of some of `rows` when these are left as they are.
    init(rows: [Any]?, files: [Any]?, database: DicomDatabase) {
        self.database = database
        let files = Set((files ?? []).compactMap { $0 as? String })
        var studies: [DicomStudy] = [], asked = Set<NSManagedObjectID>()
        for case let image as DicomImage in rows ?? [] {
            asked.insert(image.objectID)
            if let study = image.series?.study, !studies.contains(where: { $0 === study }) { studies.append(study) }
        }
        self.studies = studies.map { study in
            var edited = Edited(study: study)
            let shown = (study.imageSeries() as? [DicomSeries]) ?? []
            for case let series as DicomSeries in study.series?.allObjects ?? [] {
                for case let image as DicomImage in series.images ?? [] {
                    guard let path = image.completePath(), !path.isEmpty else { continue }
                    if files.contains(path) {
                        edited.images.append((image, path))
                    } else if asked.contains(image.objectID) {
                        edited.left.append(image)
                    } else {
                        edited.others.append(image)
                        if shown.contains(where: { $0 === series }) { edited.isWhole = false }
                    }
                }
            }
            return edited
        }.filter { $0.left.isEmpty || !$0.images.isEmpty }
        identities = self.studies.map { StudyIdentity(of: $0.study) }
    }

    private func outcome(for edited: Edited, files: [EditedStudyRule.Identity]) -> EditedStudyRule.Outcome {
        EditedStudyRule.outcome(of: edited.identity, files: files, editsEveryImage: edited.isWhole) { patientUID in
            // One that cannot be looked for may be there.
            guard let uid = edited.study.studyInstanceUID, let context = edited.study.managedObjectContext else { return true }
            let request = NSFetchRequest<DicomStudy>(entityName: "Study")
            request.predicate = NSPredicate(format: "studyInstanceUID == %@", uid)
            guard let studies = try? context.fetch(request) else { return true }
            return studies.contains { $0 !== edited.study && ImportMatching.isSamePatient(file: patientUID, study: $0.patientUID) }
        }
    }

    // MARK: Before the files are written

    /// Asks before edits that take images out of their study, whose report, ROIs
    /// and annotations do not go with them. False when the person gives up.
    func confirms(_ edits: [Any]) -> Bool {
        guard studies.contains(where: { outcome(for: $0, files: [Self.identity(of: $0, after: edits)]) == .divides }) else { return true }
        return HorosAlertPanel.runInformational(
            title: NSLocalizedString("DICOM Editing", comment: ""),
            message: NSLocalizedString("These changes take the edited images out of their study and make another study of them. The report, the ROIs, the key images and the comments do not go with them.\n\nTo correct the patient's name, ID or birth date in the whole study, choose the Study level.", comment: "Metadata window, before the edits separate images from their study. Study is the title of the item of the Level pop-up"),
            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil) == HorosAlertPanel.defaultResponse
    }

    /// What the import would file the images of a study by once `edits` are
    /// written, as far as the edits say it.
    private static func identity(of edited: Edited, after edits: [Any]) -> EditedStudyRule.Identity {
        var identity = edited.identity
        if let uid = text(of: 0x0020, 0x000D, in: edits) { identity.studyInstanceUID = uid.trimmingCharacters(in: .whitespaces) }
        let present = StudyPatient(of: edited.study)
        var patient = present
        if let name = text(of: 0x0010, 0x0010, in: edits) { patient.name = name }
        if let id = text(of: 0x0010, 0x0020, in: edits) { patient.id = id }
        if let date = text(of: 0x0010, 0x0030, in: edits) { patient.birthDate = DICOMCalendarDate.date(with: date, calendarFormat: "%Y%m%d") as Date? }
        // The stored identifier may have been made with other preferences.
        if let uid = patient.uid, !ImportMatching.isSamePatient(file: uid, study: present.uid) { identity.patientUID = uid }
        return identity
    }

    /// The text of the last edit of an element of the file itself; an empty one for a removal.
    private static func text(of group: UInt16, _ element: UInt16, in edits: [Any]) -> String? {
        let edit = edits.last {
            guard let path = ($0 as? [Any])?.first as? DICOMTagPath else { return false }
            return !path.isNested && path.group == group && path.element == element
        } as? [Any]
        return edit.map { $0.count > 1 ? $0[1] as? String ?? "" : "" }
    }

    /// Whether the edits write anything the import files a study by.
    private static func changesFiling(_ edits: [Any]) -> Bool {
        changesPatient(edits) || text(of: 0x0020, 0x000D, in: edits) != nil
    }

    /// Whether the edits write another Series and another SOP Instance UID: the
    /// import adds the image, and the one it had stays where it was.
    private static func renames(_ edits: [Any]) -> (series: Bool, instance: Bool) {
        (text(of: 0x0020, 0x000E, in: edits) != nil, text(of: 0x0008, 0x0018, in: edits) != nil)
    }

    /// Those of `files`, the edited files of a study as they will be, that the
    /// import files in another study, which it does after the study took the
    /// patient the edits give it, if they do.
    private func leaving(_ edited: Edited, _ files: [File]) -> [File] {
        var study = edited.identity
        if case .keepsImages(let patientUID) = outcome(for: edited, files: files.map(\.identity)) { study.patientUID = patientUID }
        return files.filter {
            $0.identity.studyInstanceUID != study.studyInstanceUID || !ImportMatching.isSamePatient(file: $0.identity.patientUID, study: study.patientUID)
        }
    }

    private static func changesPatient(_ edits: [Any]) -> Bool {
        [0x0010, 0x0020, 0x0030].contains { text(of: 0x0010, $0, in: edits) != nil }
    }

    /// Writes, before a patient's name is edited, the Study and the Series
    /// Instance UID the index has for the edited files that have none. They were
    /// made from the name (`StudyPatient.derivedStudyUID`, `derivedSeriesUID`),
    /// and with another one the images made another study, without the report, the
    /// ROIs and the rest of this one, or another series, without its key images
    /// and comments. False when a file does not take it: the edits are not
    /// written, and the person is told. With the UIDs alone no file says anything
    /// new, but the index finds a series by its own, and takes it once all the
    /// files of the series have it; when one refuses it, none keeps it.
    mutating func keepUIDs(_ edits: [Any]) -> Bool {
        let editsName = Self.text(of: 0x0010, 0x0010, in: edits) != nil
        // The character set changes the name that is read too.
        guard editsName || Self.text(of: 0x0008, 0x0005, in: edits) != nil else { return true }
        let editsStudyUID = Self.text(of: 0x0020, 0x000D, in: edits) != nil, editsSeriesUID = Self.text(of: 0x0020, 0x000E, in: edits) != nil
        var rows: [String: DicomSeries] = [:]
        for edited in studies where !editsSeriesUID && keepsSeries(edited, edits, editsName: editsName) {
            rows.merge(Self.filesOfSeries(edited)) { first, _ in first }
        }
        var uids: [String: [String: String]] = [:]
        var found: [(path: String, name: String, row: DicomSeries, identity: (uid: String, key: String))] = []
        let edited = Set(studies.flatMap(\.images).map(\.path))
        Self.readElements(edited.union(rows.keys).sorted()) { path, elements in
            if !editsStudyUID, edited.contains(path), let uid = StudyPatient.derivedStudyUID(in: elements) { uids[path] = ["(0020,000D)": uid] }
            if let row = rows[path], let identity = StudyPatient.identity(of: row, fileElements: elements) {
                found.append((path, elements["patientName"] as? String ?? "", row, identity))
            }
        }
        // The same name again, or a character set it reads the same in, leaves the series as they are.
        var changes: [String: Bool] = [:]
        for (path, name, _, _) in found where changes[name] == nil {
            changes[name] = Self.tried(edits, onCopyOf: path).file.map { $0.patient.name != name } ?? true
        }
        found.removeAll { changes[$0.name] == false }
        for file in found { uids[file.path, default: [:]]["(0020,000E)"] = file.identity.uid }
        identified.paths = found.map(\.path)
        for (tags, files) in Dictionary(grouping: uids.keys.sorted(), by: { uids[$0]! })
        where !XMLController.modifyDicom(tags.sorted { $0.key < $1.key }.map { [DICOMAttributeTag(tagString: $0.key), $0.value] }, dicomFiles: files) {
            return refuseUIDs()
        }
        for (_, _, row, identity) in found where !identified.series.contains(where: { $0.row === row }) {
            identified.series.append((row, row.seriesInstanceUID, row.seriesDICOMUID))
            (row.seriesInstanceUID, row.seriesDICOMUID) = (identity.key, identity.uid)
        }
        // The files have them already, whatever becomes of the edits. The index of a shared database is a copy.
        guard found.isEmpty || !database.isLocal() || database.save(nil) else { return refuseUIDs() }
        return true
    }

    /// Whether the series of a study stay in it with their files, whose name the
    /// edits change. Those of a shared database are given their UID there only with
    /// the patient (`correctAtServer`), so here only then too.
    private func keepsSeries(_ edited: Edited, _ edits: [Any], editsName: Bool) -> Bool {
        guard database.isLocal() || (edited.isWhole && editsName) else { return false }
        return outcome(for: edited, files: [Self.identity(of: edited, after: edits)]) != .divides
    }

    private mutating func refuseUIDs() -> Bool {
        forgetSeriesUIDs()
        Self.tell(NSLocalizedString("These changes cannot be written to the files of the study, so nothing was changed.", comment: "Metadata window of a shared database, before anything is written; the reasons may follow"))
        return false
    }

    /// Takes the Series Instance UIDs of `keepUIDs` out again, of the files and
    /// of the index: the edits are not written.
    private mutating func forgetSeriesUIDs() {
        if !identified.paths.isEmpty { _ = XMLController.modifyDicom([[DICOMAttributeTag(tagString: "(0020,000E)")]], dicomFiles: identified.paths) }
        for (row, key, uid) in identified.series { (row.seriesInstanceUID, row.seriesDICOMUID) = (key, uid) }
        identified = ([], [])
    }

    /// The edited files of a study, each with its series, and the other files of
    /// those series the index does not name by a UID: a series stays one.
    private static func filesOfSeries(_ edited: Edited) -> [String: DicomSeries] {
        var rows: [String: DicomSeries] = [:]
        for (row, path) in edited.images { rows[path] = row.series }
        let series = Set(rows.values.filter { StudyPatient.uidInKey(of: $0) == nil })
        for row in edited.others {
            if let owner = row.series, series.contains(owner), let path = row.completePathResolved(), FileManager.default.fileExists(atPath: path) { rows[path] = owner }
        }
        return rows
    }

    /// Has the computer that shares the database give its studies the patient
    /// the edits give all their images, in its index and in its files. The
    /// index here is a copy and the edited files are only sent there, where
    /// they made another study beside the one with the former patient, the
    /// report and the ROIs. An image that goes to another study, or gets another
    /// Series or SOP Instance UID, is only added there, so that computer is first
    /// asked whether it can take the former one out (`namePartedImages`). False,
    /// with nothing written here, when the edits cannot be tried or that computer
    /// cannot or did not do it, which the person is told.
    mutating func correctAtServer(_ edits: [Any]) -> Bool {
        guard let server = database as? RemoteDicomDatabase, !correct(edits, at: server) else { return true }
        forgetSeriesUIDs()
        return false
    }

    private mutating func correct(_ edits: [Any], at server: RemoteDicomDatabase) -> Bool {
        // All are tried before the first is corrected there.
        var tried: [(study: Edited, files: [File])] = []
        let renames = Self.renames(edits), renamesImages = renames.series || renames.instance
        for edited in studies where edited.isWhole || Self.changesFiling(edits) || renamesImages {
            let (read, reasons) = Self.read(Array(Set(edited.images.map(\.path))), after: edits)
            guard let files = read else {
                let message = NSLocalizedString("These changes cannot be written to the files of the study, so nothing was changed.", comment: "Metadata window of a shared database, before anything is written; the reasons may follow")
                Self.tell(([message] + (reasons.isEmpty ? [] : [reasons.joined(separator: "\n")])).joined(separator: "\n\n"))
                return false
            }
            tried.append((edited, files))
        }
        for (edited, files) in tried where Self.changesFiling(edits) || renamesImages {
            let leaving = Self.changesFiling(edits) ? leaving(edited, files) : []
            guard !leaving.isEmpty || renamesImages, let uid = edited.study.studyInstanceUID else { continue }
            guard server.removeReplacedImages(.init(studyInstanceUID: uid, patientUID: edited.study.patientUID, images: [])) == .done else {
                Self.tell(leaving.isEmpty
                    ? NSLocalizedString("The computer that shares this database cannot replace the edited images, so nothing was changed. The study may have changed there, or the version of the application on that computer cannot do it.", comment: "Metadata window of a shared database, before another Series or SOP Instance UID is written")
                    : NSLocalizedString("The computer that shares this database cannot take the edited images out of their study, so nothing was changed. The study may have changed there, or the version of the application on that computer cannot do it.", comment: "Metadata window of a shared database, before anything is written"))
                return false
            }
            parted.append((edited, renamesImages ? files : leaving, renames.series, renames.instance))
        }
        for (edited, files) in tried where edited.isWhole {
            guard let uid = edited.study.studyInstanceUID,
                  case .keepsImages(let patientUID) = outcome(for: edited, files: files.map(\.identity)) else { continue }
            let own = files.filter { $0.identity.studyInstanceUID == uid }
            // An index made in another time zone can have another birth date for
            // the same patient, which edits of something else do not correct.
            // And its series can be named by the name its files have.
            let namesSeries = identified.series.contains { $0.row.study === edited.study }
            guard let patient = own.first?.patient, patient != StudyPatient(of: edited.study) || namesSeries,
                  Self.changesPatient(edits) || !ImportMatching.isSamePatient(file: own.first?.identity.patientUID, study: edited.study.patientUID) else { continue }
            let answer = server.correctPatient(.init(studyInstanceUID: uid, formerPatientUID: edited.study.patientUID, name: patient.name,
                                                     patientID: patient.id, birthDate: patient.birthDateText))
            guard case .corrected(let left) = answer else {
                Self.tell(NSLocalizedString("The computer that shares this database did not correct the patient, so the changes were not applied. The study may have changed there, or the version of the application on that computer cannot do it.", comment: "Metadata window of a shared database, before anything is written"))
                return false
            }
            // How many is not known when the connection ended first.
            filesLeftAtServer += left ?? 1
            // So that the files find the study in the copy of the index too.
            patient.assign(to: edited.study, uid: patientUID)
            corrected.append((own.map(\.path), patient))
        }
        return true
    }

    // MARK: The app's own reports

    /// The structured reports the app keeps in the studies whose images are all
    /// edited (ROIs, annotations, report, window layout), when the edits say
    /// more of the patient or of the study than the patient's name, ID and birth
    /// date, which reach all the files of a study another way (`takePatient`,
    /// `correctAtServer`). The list does not show them, so
    /// they are not among the images edited; sent with the images, they would
    /// have another accession number.
    func ownReports(reachedBy edits: [Any]) -> [DicomImage] {
        guard !Self.studyEdits(edits).isEmpty else { return [] }
        let own = ExportSeriesFilter.ownReports(reportClasses: DICOMSOPClass.structuredReportSyntaxes())
        return studies.filter(\.isWhole).flatMap(\.others).filter { own.evaluate(with: $0) }
    }

    /// The edits of the patient and of the study, but for who the patient is.
    private static func studyEdits(_ edits: [Any]) -> [Any] {
        edits.filter { edit in
            guard let path = (edit as? [Any])?.first as? DICOMTagPath, !path.isNested else { return false }
            return EditedStudyRule.isOfStudy(group: path.group, element: path.element)
                && !EditedStudyRule.identifiesPatient(group: path.group, element: path.element)
        }
    }

    /// Writes the edits of the study in `reports`, its own reports, once its
    /// images have them; not when these went to another study. Returns the files
    /// to send to the server of a shared database, and how many did not take the
    /// edits. A study of this computer does not read them again: they say nothing
    /// new of it. Those sent take the patient of the images sent with them, whether
    /// or not the edits say it: the server files them by it, and may have corrected
    /// its study to what the images say (`correctAtServer`).
    func write(_ edits: [Any], in reports: [DicomImage]) -> (toSend: [String], refused: Int) {
        let isShared = !database.isLocal(), isFiledAgain = Self.changesFiling(edits)
        let edits = Self.studyEdits(edits)
        let staying = studies.filter { edited in
            guard isFiledAgain else { return true }
            return outcome(for: edited, files: Self.read(Array(Set(edited.images.map(\.path)))).map(\.identity)) != .divides
        }
        var toSend: [String] = [], refused = 0
        for edited in staying {
            let own = Set(reports.filter { $0.series?.study === edited.study }.compactMap { $0.completePathResolved() }).sorted()
            let patient = isShared && !own.isEmpty ? edited.images.first.flatMap { StudyPatient.ofFile(at: $0.path) } : nil
            for path in own {
                guard Self.write(edits, toFileAt: path), !isShared || patient?.give(toFileAt: path) == true else { refused += 1; continue }
                if isShared { toSend.append(path) }
            }
        }
        return (toSend, refused)
    }

    private static func write(_ edits: [Any], toFileAt path: String) -> Bool {
        let texts = edits.compactMap { edit in (edit as? [Any]).flatMap { $0.count > 1 ? $0[1] as? String : nil } }
        var refused: ObjCBool = false
        let characterSet = XMLController.characterSetToDeclare(forValues: texts, inDicomFile: path, refused: &refused)
        guard !refused.boolValue else { return false }
        let declared: [Any] = characterSet.map { [[DICOMAttributeTag(tagString: StudyMerge.characterSetTag), $0]] } ?? []
        return XMLController.modifyDicom(declared + edits, dicomFiles: [path])
    }

    /// Tells of the own reports that did not take the edits.
    static func tell(ofReportsNotEdited reports: Int) {
        guard reports > 0 else { return }
        NSLog("---- metadata edit: %d report(s) of the app keep the former values", Int32(reports))
        tell(NSLocalizedString("The images were changed, but the ROIs, annotations or report kept with the study could not take the changes. When the study is sent or exported, they still have the former values.", comment: "Metadata window, after the edits were written in the images"))
    }

    // MARK: Once the files are written

    /// Before the edited files are sent, names the images they replace in the
    /// studies they were in: once the server has filed them, it is asked to take
    /// those out. A file that did not take the edits replaces nothing. Nor do
    /// files that now have the identifiers of one another, or of an image that
    /// was there: the server has one image of them all, and keeps the former ones.
    func namePartedImages() {
        typealias Image = SharedDatabaseReplacedImages.Image
        guard let server = database as? RemoteDicomDatabase else { return }
        func identifiers(_ row: DicomImage) -> Image.Identifiers? {
            (row.sopInstanceUID() as String?).map { .init(series: row.series?.seriesDICOMUID ?? "", instance: $0) }
        }
        for (edited, files, hasNewSeries, hasNewInstance) in parted {
            guard let uid = edited.study.studyInstanceUID else { continue }
            let former = Dictionary(edited.images.map { ($0.path, identifiers($0.row)) }, uniquingKeysWith: { first, _ in first })
            var replaced: [(file: File, image: Image)] = []
            for file in Self.read(files.map(\.path)) {
                guard let known = former[file.path] ?? nil else { continue }
                // The index may name a series by what the file does not say.
                let new = Image.Identifiers(series: hasNewSeries ? file.series ?? known.series : known.series,
                                            instance: hasNewInstance ? file.instance ?? known.instance : known.instance)
                let leaves = file.identity.studyInstanceUID != uid || !ImportMatching.isSamePatient(file: file.identity.patientUID, study: edited.study.patientUID)
                if leaves || new != known { replaced.append((file, .init(former: known, new: new))) }
            }
            let given = Dictionary(replaced.map { ($0.image.new, 1) }, uniquingKeysWith: +)
            let taken = replaced.contains { $0.image.isRenamed } ? Set(former.values.compactMap { $0 } + (edited.others + edited.left).compactMap(identifiers)) : []
            for (file, image) in replaced where !image.isRenamed || (given[image.new] == 1 && !taken.contains(image.new)) {
                server.replace(.init(path: file.path, image: image, studyInstanceUID: uid, patientUID: edited.study.patientUID), with: file.identity)
            }
        }
    }

    /// The edited files of the studies the server corrected that did not take
    /// the patient. The server has them corrected: sent as they are, they would
    /// make a study of the former patient there.
    func filesOfFormerPatient() -> [String] {
        corrected.flatMap { study in study.paths.filter { StudyPatient.ofFile(at: $0) != study.patient } }
    }

    /// Gives the studies whose images all changed patient that patient, in the
    /// index and in their other files, before the edited files are read again:
    /// the import then finds the study it knows, and a rebuild does not part
    /// them. The index is saved, or rolled back, with the files read again.
    /// Returns the files that did not take the patient. The studies of a shared
    /// database are its server's to correct (`correctAtServer`).
    func takePatient() -> [String] {
        guard database.isLocal() else { return [] }
        var refused: [String] = []
        for edited in studies where edited.isWhole {
            let files = Self.read(Array(Set(edited.images.map(\.path))))
            guard case .keepsImages(let patientUID) = outcome(for: edited, files: files.map(\.identity)),
                  let patient = files.first(where: { $0.identity.studyInstanceUID == edited.study.studyInstanceUID })?.patient,
                  patient != StudyPatient(of: edited.study) else { continue }
            let seriesUIDs = patient.keepSeries(of: edited.study)
            var others: [String: String?] = [:]
            for image in edited.others {
                if let path = image.completePathResolved(), FileManager.default.fileExists(atPath: path) { others[path] = (image.series?.objectID).flatMap { seriesUIDs[$0] } }
            }
            refused += others.filter { !patient.give(toFileAt: $0.key, seriesUID: $0.value) }.map(\.key)
            edited.study.patientUID = patientUID
        }
        return refused.sorted()
    }

    /// Tells of the files that could not be changed, by `takePatient` or by the
    /// server of a shared database.
    static func tell(ofFilesThatKeepTheirPatient files: Int) {
        guard files > 0 else { return }
        NSLog("---- metadata edit: %d file(s) of the study keep the former patient", Int32(files))
        tell(NSLocalizedString("The patient was corrected, but files of the study other than its images, such as its ROIs, annotations, report or key objects, could not take the new name, ID or birth date. They are still in the study, but a rebuild of the database will put them in another one.", comment: "Metadata window, after the patient of a whole study was corrected"))
    }

    private static func tell(_ message: String) {
        HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Editing", comment: ""), message: message,
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    /// The rows of the edited files that `images`, what the import made of those
    /// files, took the place of: the images are now in another series or study.
    /// A row whose file could not be read again is not one of them.
    func rowsReplaced(by images: [Any]?) -> [DicomImage] {
        let read = (images ?? []).compactMap { $0 as? DicomImage }.map { (row: $0.objectID, path: $0.completePath() ?? "") }
        let edited = studies.flatMap(\.images)
        let replaced = Set(EditedStudyRule.replacedRows(of: edited.map { (row: $0.row.objectID, path: $0.path) }, by: read))
        return edited.map(\.row).filter { replaced.contains($0.objectID) }
    }

    /// The studies that are filed by another identity once the index has saved
    /// `images`, what the import made of the edited files: those that took
    /// another patient, and those that are gone, for the study that has all their
    /// images now. None for a shared database: its server has the accounts of its
    /// own portal follow the patient it corrects.
    func identityChanges(readAgain images: [Any]?) -> [StudyIdentityChange] {
        guard database.isLocal() else { return [] }
        let owners = Dictionary((images ?? []).compactMap { $0 as? DicomImage }.map { ($0.completePath() ?? "", $0.series?.study) }, uniquingKeysWith: { first, _ in first })
        return zip(studies, identities).compactMap { edited, former in
            var study: DicomStudy? = edited.study
            if edited.study.isDeleted || edited.study.managedObjectContext == nil {
                let takers = Set(edited.images.map { owners[$0.path] ?? nil })
                study = takers.count == 1 ? takers.first ?? nil : nil
            }
            guard let study, !study.isDeleted else { return nil }
            return StudyIdentityChange(from: former, to: StudyIdentity(of: study))
        }
    }

    // MARK: The files

    private typealias File = (path: String, identity: EditedStudyRule.Identity, patient: StudyPatient, series: String?, instance: String?)

    /// What the files that can be read say, read as the import reads them.
    private static func read(_ paths: [String]) -> [File] {
        var files: [File] = []
        readElements(paths) { path, elements in
            files.append((path, .init(studyInstanceUID: elements["studyID"] as? String, patientUID: elements["patientUID"] as? String), StudyPatient(elements: elements),
                          elements["seriesDICOMUID"] as? String, elements["SOPUID"] as? String))
        }
        return files
    }

    private static func readElements(_ paths: [String], _ found: (String, [String: Any]) -> Void) {
        var parsed = ParsedDICOMFiles()
        for index in paths.indices {
            if !parsed.holds(index) { parsed.parse(paths as NSArray, from: index, to: paths.count) }
            let file = parsed.take(index)
            autoreleasepool {
                if let elements = StudyPatient.elements(of: file, at: paths[index]) { found(paths[index], elements) }
            }
        }
    }

    /// What the file at `path` will say once `edits` are written, which they are in
    /// a copy of it. Nil, and the reasons, when the copy does not take them.
    private static func tried(_ edits: [Any], onCopyOf path: String) -> (file: File?, reasons: [String]) {
        let copy = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(UUID().uuidString + ".dcm")
        defer { try? FileManager.default.removeItem(atPath: copy) }
        var reasons: NSArray?
        guard (try? FileManager.default.copyItem(atPath: path, toPath: copy)) != nil,
              XMLController.modifyDicom(edits, dicomFiles: [copy], declaresCharacterSet: true, reasons: &reasons), let edited = read([copy]).first else { return (nil, reasons as? [String] ?? []) }
        return (edited, [])
    }

    /// What the files that can be read will say once `edits` are written, which
    /// they are in a copy of one: an element that takes the edit reads the same
    /// in all of them. No files, and the reasons, when the copy does not take them.
    private static func read(_ paths: [String], after edits: [Any]) -> (files: [File]?, reasons: [String]) {
        let files = read(paths)
        let study = text(of: 0x0020, 0x000D, in: edits) != nil, name = text(of: 0x0010, 0x0010, in: edits) != nil
        let id = text(of: 0x0010, 0x0020, in: edits) != nil, birthDate = text(of: 0x0010, 0x0030, in: edits) != nil
        guard study || name || id || birthDate, let sample = files.first else { return (files, []) }

        let (edited, reasons) = tried(edits, onCopyOf: sample.path)
        guard let edited else { return (nil, reasons) }
        return (files.map { file in
            var file = file
            if study { file.identity.studyInstanceUID = edited.identity.studyInstanceUID }
            if name { file.patient.name = edited.patient.name }
            if id { file.patient.id = edited.patient.id }
            if birthDate { file.patient.birthDate = edited.patient.birthDate }
            if name || id || birthDate { file.identity.patientUID = file.patient.uid }
            return file
        }, [])
    }
}

/// The studies the edits are written in at the Patient level, in the database
/// of the study shown (EditedPatientRule); that study alone when the others
/// cannot be looked for.
@MainActor struct MetadataPatientStudies {
    /// The study shown and the others of its patient.
    let edited: [DicomStudy]
    /// Studies with the same Patient ID that are of another patient.
    let leftOut: [DicomStudy]

    init(of study: DicomStudy?) {
        guard let study else { (edited, leftOut) = ([], []); return }
        var sameID: [DicomStudy] = []
        if let id = study.patientID, let context = study.managedObjectContext {
            let request = NSFetchRequest<DicomStudy>(entityName: "Study")
            request.predicate = NSPredicate(format: "patientID == %@", id)
            HorosObjCException.logged("-[XMLController arrayOfFiles]", stack: true) { sameID = (try? context.fetch(request)) ?? [] }
        }
        (edited, leftOut) = EditedPatientRule.studies(of: study, among: sameID.filter { $0 !== study }) {
            .init(patientID: $0.patientID, patientUID: $0.patientUID)
        }
    }

    /// Asks before edits are written in more than one study, or in fewer than
    /// have the Patient ID: whose they are, how many studies and files, and how
    /// many are left out. `rows` are the images edited, in so many `files`.
    /// False when the person gives up.
    func confirms(rows: [Any]?, files: Int) -> Bool {
        let studies = Set((rows ?? []).compactMap { ($0 as? DicomImage)?.series?.study })
        guard studies.count > 1 || !leftOut.isEmpty else { return true }
        // Preferences may leave the name out of what tells patients apart, and a common ID then has many.
        let names = Set(studies.map { study in (study.name as String?).flatMap { $0.isEmpty ? nil : $0 } ?? NSLocalizedString("Unnamed", comment: "") }).sorted()
        let listed = names.prefix(20).joined(separator: "; ") + (names.count > 20 ? "; … (+\(names.count - 20))" : "")
        var message = String(format: NSLocalizedString("The changes will be written to the files of these studies. This cannot be undone.\n\nPatient: %@\nStudies: %d\nFiles: %d", comment: "Metadata window, before edits at the Patient level are written: the patient's name, or the names, and the numbers of studies and of files"),
                             listed as NSString, Int32(studies.count), Int32(files))
        if !leftOut.isEmpty {
            message += "\n\n" + String(format: NSLocalizedString("Studies with the same Patient ID but another name or birth date, which will not change: %d", comment: "Metadata window, before edits at the Patient level are written"), Int32(leftOut.count))
        }
        return HorosAlertPanel.runInformational(title: NSLocalizedString("DICOM Editing", comment: ""), message: message,
                                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""),
                                                otherButton: nil) == HorosAlertPanel.defaultResponse
    }
}
