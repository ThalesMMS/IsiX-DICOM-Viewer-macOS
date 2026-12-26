/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXDatabase

/// %@ of a value: "(null)" for nil.
private func described(_ value: Any?) -> String {
    guard let value else { return "(null)" }
    return (value as AnyObject).description ?? "(null)"
}

/// One edit of the files: the tag and its value.
private func edit(_ tag: String, _ value: Any) -> [Any] {
    [DICOMAttributeTag(tagString: tag), value]
}

/// The edits of the files: each tag with its value, empty for none.
private func identityEdits(_ tags: [String], _ values: [Any?]) -> [[Any]] {
    StudyMerge.edits(tags: tags, values: values).map { edit($0.tag, $0.value) }
}

/// Identity fields precede the pixel data.
@MainActor private func dicomObject(atPath path: String?) -> DCMObject? {
    guard let path else { return nil }
    return DCMObject.object(contentsOfFile: path, decodingPixelData: false, lastGroup: 0x0028)
}

/// The files of a study, as its set of paths lists them.
@MainActor private func paths(of study: Any?) -> [String] {
    (study as? DicomStudy)?.paths()?.allObjects as? [String] ?? []
}

/// The first file of a study, from which its identity is read.
@MainActor private func firstPath(of study: Any?) -> String? {
    paths(of: study).first
}

/// The identity fields of a file that says it is of `study`; nil when none does.
/// A study that took another in the database alone has files of both, in no order.
@MainActor private func ownHeader(of study: DicomStudy) -> DCMObject? {
    guard let studyUID = study.studyInstanceUID, !studyUID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return dicomObject(atPath: StudyMerge.ownFile(among: paths(of: study), ofStudy: studyUID) { path in
        guard let header = dicomObject(atPath: path), let uid = header.attributeValue(withName: "StudyInstanceUID") as? String,
              !uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (uid, isDocument(header))
    })
}

/// Whether a file is a report or a PDF, those of the application included.
@MainActor private func isDocument(_ header: DCMObject) -> Bool {
    let sopClass = header.attributeValue(withName: "SOPClassUID") as? String
    return DICOMSOPClass.isPDF(sopClass) || DICOMSOPClass.isStructuredReport(sopClass)
}

/// The patient a file says it is of. The dataset reader returns a date for DA,
/// while the tag editor accepts only the DICOM text of each replacement.
@MainActor private func statedPatient(_ header: DCMObject) -> PatientUIDRule.Patient {
    let birthDate = header.attributeValue(withName: "PatientsBirthDate")
    return PatientUIDRule.Patient(name: header.attributeValue(withName: "PatientsName") as? String,
                                  patientID: header.attributeValue(withName: "PatientID") as? String,
                                  birthDate: DICOMCalendarDate.string(from: birthDate, calendarFormat: "%Y%m%d") ?? birthDate as? String)
}

/// The files that say another patient than `patient`, whatever the index has:
/// it alone changes in a unification or a merge of the database only. Together
/// those that said the same, with the edits that give them the patient and keep
/// the one they said as a former one.
@MainActor private func filesOfOthers(among files: [String], than patient: PatientUIDRule.Patient) -> [(files: [String], edits: [[Any]])] {
    func identity(_ patient: PatientUIDRule.Patient) -> StudyMerge.PatientIdentity {
        .init(name: patient.name, patientID: patient.patientID, patientUID: nil, birthDate: nil, identifierDay: nil)
    }
    let others = files.compactMap { path in
        autoreleasepool { () -> (path: String, stated: PatientUIDRule.Patient, former: (names: String, ids: String))? in
            guard let header = dicomObject(atPath: path) else { return nil }
            let stated = statedPatient(header)
            guard !stated.isSame(as: patient) else { return nil }
            return (path, stated, StudyMerge.formerIdentity(otherNames: header.attributeValue(withName: "OtherPatientNames"),
                                                            otherIDs: header.attributeValue(withName: "OtherPatientIDs"),
                                                            name: stated.name, patientID: stated.patientID))
        }
    }
    let groups = Dictionary(grouping: others) { [$0.stated.name, $0.stated.patientID, $0.stated.birthDate, $0.former.names, $0.former.ids] }
    return groups.values.compactMap { group in
        group.first.map { other in
            (group.map(\.path), StudyMerge.patientEdits(from: identity(other.stated), to: identity(patient), values: [patient.patientID, patient.name, patient.birthDate],
                                                        former: other.former).map { edit($0.tag, $0.value) })
        }
    }
}

/// The name of a study's patient as it is stored, with its components: the
/// accessors change it to show it, and the documents made for the study say
/// the one the study has.
@MainActor private func storedName(of study: Any?) -> String? {
    if let study = study as? DicomStudy { return FiledStudy(study).patientName }
    return (study as? DCMTKQueryNode)?.nameValue ?? rowValue(study, "name") as? String
}

/// The names and IDs a study's files held besides their own, read from its first
/// file, with the study's present name and ID added: the names to
/// OtherPatientNames, the IDs to OtherPatientIDs.
@MainActor private func formerIdentity(of study: Any?) -> (names: String, ids: String) {
    let own = dicomObject(atPath: firstPath(of: study))
    return StudyMerge.formerIdentity(otherNames: own?.attributeValue(withName: "OtherPatientNames"),
                                     otherIDs: own?.attributeValue(withName: "OtherPatientIDs"),
                                     name: storedName(of: study), patientID: rowValue(study, "patientID"))
}

/// An exception from the reader or editor rejects the whole batch.
@MainActor private func attemptIdentityEdit(_ body: () -> Bool) -> Bool {
    var success = false
    if let raised = HorosObjCException.caught({ success = body() }) {
        NSLog("Study identity edit failed: %@", raised)
        return false
    }
    return success
}

/// Edit private copies only. Declare ISO_IR 192 where the other text is
/// ASCII. Refuse a batch if even one field would keep its old value; `reason`
/// then says why, for the user.
@MainActor private func writeIdentityEdits(_ files: [String], _ tagAndValues: [[Any]], reason: inout String?) -> Bool {
    let values = tagAndValues.compactMap { $0.count > 1 ? $0[1] : nil }

    var plain: [String] = [], declaring: [String] = []
    for file in files {
        var refused: ObjCBool = false
        let charset = XMLController.characterSetToDeclare(forValues: values, inDicomFile: file, refused: &refused, reason: &reason)
        guard !refused.boolValue else { return false }
        if charset != nil { declaring.append(file) } else { plain.append(file) }
    }
    let characterSet = edit(StudyMerge.characterSetTag, StudyMerge.unicodeCharacterSet)
    for (batch, edits) in [(plain, tagAndValues), (declaring, [characterSet] + tagAndValues)] where !batch.isEmpty {
        if let refusals = XMLController.refusals(writing: edits, inDicomFiles: batch) {
            // What was saved comes first: nothing is, the copies are dropped.
            reason = refusals.dropFirst().prefix(3).joined(separator: "\n")
            return false
        }
    }
    return true
}

/// Merging series and studies, and unifying a patient's identity, from the
/// study list: the database, and with it the DICOM files when asked. What
/// decides without the app's classes is IsiXDatabase's StudyMerge and
/// SeriesMerge.
///
/// The study list, its alerts and the viewers live on the main thread, so this
/// does too. The browser keeps the selectors its menus and the thumbnails' menu
/// send, and forwards them here. An Objective-C exception raised while the files
/// are written is caught as the former @try did.
@MainActor final class StudyMergeJob {
    private unowned let browser: BrowserController
    /// Why the files did not take the last change of identity, when known.
    private var refusal: String?
    /// Whether the person gave the last change up, or was told already why it was not made.
    private var givenUp = false

    init(browser: BrowserController) {
        self.browser = browser
    }

    private var outline: MyOutlineView? { browser.horos_databaseOutline }

    /// The study of each selected row, in row order.
    private func selectedRowStudies(_ rows: some Sequence<Int>) -> [Any?] {
        rows.map { browser.studyOfRow(outline?.item(atRow: $0)) }
    }

    func studiesForUnification(_ rows: some Sequence<Int>) -> [NSObject]? {
        guard let studies = selectedRowStudies(rows) as? [NSObject] else { return nil }
        return StudyMerge.studiesForUnification(studies) { .init(of: $0) }
    }

    /// Shows a study selected and in view, once the list is drawn again.
    private func refresh(selecting study: Any?) {
        browser.outlineViewRefresh()

        if let outline {
            OutlineSelectionRestore.select(study, in: outline, extending: false)
            outline.scrollRowToVisible(outline.selectedRow)
        }

        browser.refreshMatrix(browser)
    }

    // MARK: Series

    func seriesForMerge(_ rows: [Any?]) -> [NSManagedObject]? {
        guard let context = browser.horos_databaseIvar?.managedObjectContext,
              let rows = rows as? [NSManagedObject] else { return nil }
        return SeriesMerge.seriesForMerge(rows, in: context) { .init(of: $0) }
    }

    /// Merges these series, or the series of these images, into one, after asking.
    ///
    /// Images that come from another study take their ROIs with them. A study
    /// that is left without a series of images is merged with that of the
    /// destination, as when the studies are (mergeSelectedStudies): it would
    /// stay in the list with nothing to open, and hold a report and annotations
    /// that whoever deleted it would lose.
    func mergeSeries(_ seriesArray: [Any?], fromList: Bool = false) {
        guard let database = browser.horos_databaseIvar, let context = database.managedObjectContext,
              let rows = seriesForMerge(seriesArray), let destSeries = SeriesMerge.destination(of: rows) as? DicomSeries,
              let destStudy = destSeries.study else { return }
        let sources = SeriesMerge.sources(of: rows, into: destSeries)
        let emptied = SeriesMerge.studiesEmptied(by: sources, into: destSeries) {
            DicomStudy.displaySeries(withSOPClassUID: ($0 as? DicomSeries)?.seriesSOPClassUID, andSeriesDescription: ($0 as? DicomSeries)?.name)
        }.compactMap { $0 as? DicomStudy }
        var contents: StudyMergeContents?
        if !emptied.isEmpty {
            contents = StudyMergeContents(database: database, destination: destStudy, merging: emptied)
        }

        let title = NSLocalizedString("Merge Series", comment: "")
        let result = HorosAlertPanel.runInformational(
            title: title,
            message: NSLocalizedString("Merge the selected series?\r\rThis cannot be undone.", comment: "") + reportsNotice(contents),
            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil)

        guard result == HorosAlertDefaultResponse, seriesForMerge(rows) != nil else { return }

        // The viewers save the ROIs of the images in the study they are in.
        if fromList || sources.contains(where: { ($0 as? DicomSeries)?.study !== destStudy }) { ViewerController.closeAllWindows() }
        if let contents, !putReportsInSeries(of: contents, title: title) { return }

        NSLog("MERGING SERIES: %@", described(destSeries))

        // TODO: when merging multiframe series, we should reevaluate the instanceNumbers in order to have a well-sorted [DicomSeries sortedImages] array
        let former = identities(of: emptied)
        let merged = changeIdentity(of: [], to: destSeries, merging: true, writeFiles: false) {
            let changed = SeriesMerge.merge(rows, into: destSeries, in: context)
            if let contents { take(contents, of: emptied, into: destStudy, in: context) }
            for case let study as DicomStudy in changed where !study.isDeleted { study.modality = study.modalities() }
        }
        guard merged else {
            contents?.removeReportPDFs()
            reportFailure(title, writingFiles: false)
            return
        }
        if contents != nil { followInPortal(former, into: destStudy) }

        if let contents { follow(contents, of: emptied, into: destStudy) } else { refresh(selecting: destStudy) }
    }

    /// Menu validation and execution both skip placeholders without a row.
    func selectedThumbnailRows() -> [Any] {
        let matrixViewArray = browser.horos_matrixViewArray ?? []
        let tags = (browser.horos_oMatrix?.selectedCells ?? []).filter(\.isEnabled).map(\.tag)
        return ThumbnailCellTag.rows(tags: tags, of: matrixViewArray)
    }

    func mergeSelectedThumbnails() {
        mergeSeries(selectedThumbnailRows())
    }

    // MARK: Studies

    /// Read the destination once for all the studies the user confirmed.
    /// Merge also copies the study tags, so the file read is one that says it
    /// is of the destination study. Unify preserves each study's UID.
    /// A merge leaves no file of another patient in the study, its own
    /// included: they keep the one they had when the index alone took another.
    private func changeIdentity(of studies: [NSObject], to destination: NSObject, merging: Bool,
                                writeFiles: Bool, updateIndex: () -> Void) -> Bool {
        guard let database = browser.horos_databaseIvar, let context = database.managedObjectContext else { return false }
        (refusal, givenUp) = (nil, false)
        var groups: [[String]] = []
        var edits: [[[Any]]] = []
        if writeFiles {
            let prepared = attemptIdentityEdit {
                let ownFiles = paths(of: destination), kept = Set(ownFiles)
                guard let destination = destination as? DicomStudy else { return false }
                let read = merging ? ownHeader(of: destination) : dicomObject(atPath: kept.first)
                if merging, read == nil {
                    refusal = NSLocalizedString("The studies were not merged: no DICOM file of the study that stays says that it belongs to that study. They can still be merged with “Database only”.", comment: "Merging studies with Database & DICOM, after an earlier merge in the database only. Database only is the title of the other button of the question")
                }
                guard let header = read else { return false }
                var patient = statedPatient(header)
                guard let name = patient.name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                patient.patientID = destination.patientID
                let keptPatient = StudyMerge.PatientIdentity(of: destination), record = FiledStudy(destination)
                // The files of the study kept say another patient when it took its own in the index alone.
                let day = record.dateOfBirth.map { StoredBirthDate.day(of: $0, identifierDay: patient.birthDate, readIn: .current) }
                patient = PatientUIDRule.mergedPatient(inFile: patient, ofStudy: .init(name: record.patientName, patientID: record.patientID, birthDate: day),
                                                       studyUID: record.patientUID, settings: DicomFile.currentImportSettings()) ?? patient
                var studyEdits: [[Any]] = []
                if merging {
                    guard let uid = destination.studyInstanceUID else { return false }
                    // The PDF the application makes of a report has a Study ID of its own.
                    let studyID = isDocument(header) ? record.studyID : header.attributeValue(withName: "StudyID")
                    studyEdits = identityEdits(StudyMerge.studyTags, [studyID, uid, header.attributeValue(withName: "StudyDescription")])
                }
                for study in studies {
                    let files = paths(of: study)
                    guard !files.isEmpty, kept.isDisjoint(with: files) else { return false }
                    let former = StudyMerge.PatientIdentity(of: study)
                    if !merging {
                        let changes = StudyMerge.patientEdits(from: former, to: keptPatient, values: [patient.patientID, patient.name, patient.birthDate],
                                                              former: formerIdentity(of: study)).map { edit($0.tag, $0.value) }
                        groups.append(files)
                        edits.append(changes + studyEdits)
                    } else {
                        guard !StudyMerge.changesPatient(from: former, to: keptPatient) else { return false }
                        let others = filesOfOthers(among: files, than: patient), changed = Set(others.flatMap(\.files))
                        for (files, changes) in [(files.filter { !changed.contains($0) }, [])] + others where !files.isEmpty {
                            groups.append(files)
                            edits.append(changes + studyEdits)
                        }
                    }
                }
                if merging {
                    for (files, changes) in filesOfOthers(among: ownFiles, than: patient) {
                        groups.append(files)
                        edits.append(changes + studyEdits)
                    }
                }
                return true
            }
            guard prepared else { return false }
            // Files that cannot be changed are named before the first is; without them, when the person goes on.
            let title = merging ? NSLocalizedString("Merge Studies", comment: "") : NSLocalizedString("Unify Patient Identity", comment: "")
            guard let taking = XMLController.filesTakingAnotherPatient(among: groups.flatMap { $0 }, title: title).map({ Set($0) }) else {
                givenUp = true
                return false
            }
            let changed = zip(groups, edits).map { ($0.filter(taking.contains), $1) }.filter { !$0.0.isEmpty }
            (groups, edits) = (changed.map { $0.0 }, changed.map { $0.1 })
        }

        return StudyIdentityTransaction.run(groups: groups, edit: { index, copies in
            attemptIdentityEdit { writeIdentityEdits(copies, edits[index], reason: &refusal) }
        }, commit: {
            // Do not roll back unrelated changes if saving the merge fails.
            guard !context.hasChanges || database.save(nil) else { return false }
            var saved = false
            if let raised = HorosObjCException.caught({
                updateIndex()
                saved = database.save(nil)
            }) {
                NSLog("Study identity update failed: %@", raised)
            }
            if !saved {
                // A study keeps the modalities last asked beside the values the
                // rollback restores: as a fault, it looks for them again.
                let changed = context.updatedObjects.filter { $0 is DicomStudy }
                context.rollback()
                changed.forEach { context.refresh($0, mergeChanges: false) }
            }
            return saved
        })
    }

    /// Once the index is saved: who was given these studies in the web portal, by
    /// the identity each had before, has them by the one they have now, or has
    /// the study they were `merged` into.
    private func followInPortal(_ former: [(study: DicomStudy, identity: StudyIdentity?)], into merged: DicomStudy? = nil) {
        PortalLinkFollowing.follow(former.compactMap { StudyIdentityChange(from: $0.identity, to: StudyIdentity(of: merged ?? $0.study)) },
                                   savedIn: browser.horos_databaseIvar?.managedObjectContext)
    }

    /// The studies of the index among `studies`: one of a node was given to nobody.
    private func identities(of studies: [NSObject]) -> [(study: DicomStudy, identity: StudyIdentity?)] {
        studies.compactMap { $0 as? DicomStudy }.map { ($0, StudyIdentity(of: $0)) }
    }

    private func reportFailure(_ title: String, writingFiles: Bool) {
        guard !givenUp else { return }
        let failed = writingFiles ? NSLocalizedString("Failed to change the DICOM files", comment: "") : NSLocalizedString("Error", comment: "")
        HorosAlertPanel.runCritical(title: title, message: [failed, refusal].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n"),
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    /// Gives the selected studies the identity of the one the user keeps: in
    /// the database, and in their files when asked.
    func unifySelectedStudies() {
        // The selected studies in row order, each once (a selected series stands
        // for its study). The alert lists their identities, starts on the one of
        // the last selected row, and gives back the study whose identity is kept.
        guard let outline, let selectedStudies = studiesForUnification(outline.selectedRowIndexes),
              let preferred = browser.studyOfRow(outline.item(atRow: outline.selectedRow)) as? NSObject,
              selectedStudies.contains(where: { $0 === preferred }) else { return }

        ViewerController.closeAllWindows()
        var chosenStudy: NSObject? = preferred
        let result = PatientIdentityChoice.runUnifyAlert(for: selectedStudies, preferred: preferred, chosen: &chosenStudy)
        guard result == HorosAlertDefaultResponse || result == HorosAlertAlternateResponse, let dest = chosenStudy else { return }

        // Use the same studies the alert listed, even if presenting it
        // changed the selection. Each distinct study is edited only once.
        let others = selectedStudies.filter {
            $0 !== dest && isRowType($0, "Study") && !PatientIdentityChoice.study($0, hasIdentityOf: dest)
        }
        guard !others.isEmpty else { return }
        let writeFiles = result == HorosAlertDefaultResponse
        let wait = writeFiles ? WaitRendering(NSLocalizedString("Updating files...", comment: "")) : nil
        wait?.showWindow(browser)
        let former = identities(of: others)
        let changed = changeIdentity(of: others, to: dest, merging: false, writeFiles: writeFiles) {
            for study in others {
                takeIdentity(of: dest, into: study)
            }
        }
        wait?.close()
        guard changed else {
            reportFailure(NSLocalizedString("Unify Patient Identity", comment: ""), writingFiles: writeFiles)
            return
        }
        followInPortal(former)

        refresh(selecting: dest)

        browser.refreshPACSOnDemandResults(browser)
    }

    /// The patient ID, patient UID, name and date of birth of `dest`, or the
    /// lack of one, given to `study`: through the accessors of a study of the
    /// database, by key for a study of a node, whose date can only be read.
    private func takeIdentity(of dest: NSObject, into study: NSObject) {
        let patientID = rowValue(dest, "patientID"), patientUID = rowValue(dest, "patientUID"), name = storedName(of: dest)
        if let study = study as? DicomStudy {
            study.patientID = patientID as? String
            study.patientUID = patientUID as? String
            study.name = name
            study.dateOfBirth = rowValue(dest, "dateOfBirth") as? Date
        } else {
            study.setValue(patientID, forKey: "patientID")
            study.setValue(patientUID, forKey: "patientUID")
            study.setValue(name, forKey: "name")
        }
    }

    /// Resolve series to their parent studies for both menu validation and
    /// execution. Dropping an unresolved row could permit a partial merge.
    func studiesForMerge(_ rows: [Any?]) -> [DicomStudy]? {
        guard let context = browser.horos_databaseIvar?.managedObjectContext,
              let studies = rows.map({ browser.studyOfRow($0) }) as? [DicomStudy],
              studies.allSatisfy({ $0.managedObjectContext === context && !$0.isDeleted }) else { return nil }
        return StudyMerge.studiesForMerge(studies) { .init(of: $0) }
    }

    /// Merges the selected studies into the last selected one, after asking,
    /// in the database and in their files when asked; a selection of series
    /// only merges the series. The study takes the report, the lock and the
    /// annotations of the others too (StudyMergeContents); when more than one
    /// has a report the question says which stays and that the others become
    /// PDF series, and nothing is merged unless they do.
    func mergeSelectedStudies() {
        let outline = self.outline
        let rows = (outline?.selectedRowIndexes ?? IndexSet()).map { outline?.item(atRow: $0) as Any? }
        guard rows.count > 1 else { return }

        if StudyMerge.mergesSeriesOnly(rows.lazy.map { isRowType($0, "Series") }) {
            mergeSeries(rows, fromList: true)
            return
        }

        guard let database = browser.horos_databaseIvar, let context = database.managedObjectContext,
              let studies = studiesForMerge(rows),
              let destStudy = browser.studyOfRow(outline?.item(atRow: outline?.selectedRow ?? 0)) as? DicomStudy,
              studies.contains(where: { $0 === destStudy }) else { return }
        let merging = studies.filter { $0 !== destStudy }

        ViewerController.closeAllWindows()
        let nameAndStudy = String(format: "%@ / %@", described(rowValue(destStudy, "name")), described(rowValue(destStudy, "studyName")))
        let contents = StudyMergeContents(database: database, destination: destStudy, merging: merging)

        let result = HorosAlertPanel.runInformational(
            title: NSLocalizedString("Merge Studies", comment: ""),
            message: String(format: NSLocalizedString("Merge the selected studies into this study?\r\r%@\r\rThis cannot be undone.\r\rYou can update just the database or also update the DICOM file headers.", comment: ""), nameAndStudy) + reportsNotice(contents),
            defaultButton: NSLocalizedString("Database & DICOM", comment: ""), alternateButton: NSLocalizedString("Database only", comment: ""),
            otherButton: NSLocalizedString("Cancel", comment: ""))

        guard result == HorosAlertDefaultResponse || result == HorosAlertAlternateResponse else { return }

        let writeFiles = result == HorosAlertDefaultResponse
        let title = NSLocalizedString("Merge Studies", comment: "")
        if writeFiles {
            for _ in merging {
                let confirm = HorosAlertPanel.runInformational(
                    title: title,
                    message: String(format: NSLocalizedString("Do you confirm to DEFINITIVELY change this study identity to this new identity:\r\r%@ / %@ ?", comment: ""),
                                    described(rowValue(destStudy, "name")), described(rowValue(destStudy, "studyName"))),
                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil)
                guard confirm == HorosAlertDefaultResponse else { return }
            }
        }

        // A modal confirmation can run while the database receives edits.
        guard studiesForMerge(studies) != nil, putReportsInSeries(of: contents, title: title) else { return }

        let former = identities(of: merging)
        let merged = changeIdentity(of: merging, to: destStudy, merging: true, writeFiles: writeFiles) {
            take(contents, of: merging, into: destStudy, in: context)
        }
        guard merged else {
            contents.removeReportPDFs()
            reportFailure(title, writingFiles: writeFiles)
            return
        }
        followInPortal(former, into: destStudy)

        follow(contents, of: merging, into: destStudy)
    }

    // MARK: What a merged study has besides its images

    /// What the question of a merge says of the reports, when more than one study has one.
    private func reportsNotice(_ contents: StudyMergeContents?) -> String {
        guard let contents, let owner = contents.reportOwner, !contents.reportsInSeries.isEmpty else { return "" }
        let study = [owner.name, owner.studyName, owner.date.flatMap { UserDefaults.dateFormatter()?.string(from: $0) }].compactMap { $0 }
        return "\r\r" + String(format: NSLocalizedString("More than one of these studies has a report. The merged study keeps the report of %@. Each of the other reports becomes a PDF series of the study, which cannot be edited.", comment: "Merging studies: %@ is the patient's name, the study description and the date of the study whose report stays"), study.joined(separator: " / "))
    }

    /// Makes a series of each report that does not stay; false, and said, when
    /// one could not be made, and nothing is merged.
    private func putReportsInSeries(of contents: StudyMergeContents, title: String) -> Bool {
        do {
            try contents.putReportsInSeries()
            return true
        } catch {
            HorosAlertPanel.runCritical(title: title,
                                        message: NSLocalizedString("The studies were not merged: a report could not be converted to PDF.", comment: "Followed by the reason on its own line")
                                            + "\r\r" + (StudyDocumentError.exception(of: error).reason ?? ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return false
        }
    }

    /// Gives `destStudy` all that the studies have, and deletes them. In the
    /// index alone, for the caller to save or roll back. The study then has the
    /// modalities of all its series and, as after an import, the earliest real date.
    private func take(_ contents: StudyMergeContents, of studies: [DicomStudy], into destStudy: DicomStudy, in context: NSManagedObjectContext) {
        contents.take()
        let undefinedDate = DicomDatabaseUndefinedStudyDate()
        for study in studies {
            if ImportMatching.takesStudyDate(study.date, over: destStudy.date, undefined: undefinedDate) { destStudy.date = study.date }
            for case let series as DicomSeries in study.series?.allObjects ?? [] where !contents.isLeftBehind(series, of: study) {
                series.study = destStudy
            }
            context.delete(study)
        }
        // Resetting the count also drops the modalities the study kept from before.
        destStudy.numberOfImages = NSNumber(value: 0)
        destStudy.modality = destStudy.modalities()
    }

    /// Once the merge is saved: the annotations, the open reports and the window.
    private func follow(_ contents: StudyMergeContents, of studies: [DicomStudy], into destStudy: DicomStudy) {
        contents.archiveAnnotations()
        // Each activation archives the open reports again: no longer those of the
        // studies that are gone, and from now on the one this study took.
        let openReports = browser.horos_reportFilesToCheck
        studies.forEach { openReports?.forget($0) }
        if let owner = contents.reportOwner, owner !== destStudy { openReports?.watch(destStudy) }

        refresh(selecting: destStudy)
        browser.updateReportToolbarIcon(nil)
        browser.refreshAlbums()
    }
}
