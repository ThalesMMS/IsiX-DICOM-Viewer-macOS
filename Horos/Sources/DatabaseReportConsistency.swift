/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import CoreData
import Foundation
import IsiXDatabase

/// What the reports of a database's studies have to agree with: their
/// structured reports, and the report files of the database's folder.
struct DatabaseReportConsistency {
    let database: DicomDatabase

    /// Archives again, as a DICOM structured report, every study that has a
    /// report. One whose file is lost gets back the document its SR holds.
    func archiveReportsAsDICOMSR() {
        // Find all studies with reportURL
        N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {

        if let exception = HorosObjCException.caught({
            let predicate = NSPredicate(format: "reportURL != NIL")
            let dbRequest = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
            dbRequest.predicate = predicate

            let studiesArray = ((try? database.managedObjectContext?.fetch(dbRequest)) ?? nil) ?? []

            for case let s as DicomStudy in studiesArray where !recoverReport(of: s) {
                archive(s)
            }
        }) {
            DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase checkReportsConsistencyWithDICOMSR]")
        }
        }
    }

    /// reportURL answers nil for a report inside the database while the browser
    /// has no database, as during a rebuild. The archive would take that for a
    /// report that was deleted and drop the link, so that study waits for the next
    /// check.
    private func archive(_ study: DicomStudy?) {
        if study?.reportURL != nil { study?.archiveReportAsDICOMSR() }
    }

    /// Puts back in the reports folder the document the report SR of `study`
    /// holds, and links it, when the file the index has is lost: the folder did
    /// not come with a backup, or the file was moved. False when it is not, and
    /// when the document cannot be brought back; the link and the SR stay.
    func recoverReport(of study: DicomStudy) -> Bool {
        let files = FileManager.default
        guard database.isLocal(), let linked = linkedReport(of: study),
              !ReportAttachment.isReachable(ReportAttachment.document(of: linked, fileExists: files.fileExists(atPath:)), fileExists: files.fileExists(atPath:)),
              ReportAttachment.absence(of: linked, isArchived: { study.hasArchivedReport }, fileExists: files.fileExists(atPath:)) == .archived,
              let archive = study.reportImage(), let folder = database.reportsDirPath() else { return false }
        var failure: NSError?
        let extracted: String? = DicomDatabase.extractReportSR(archive.completePathResolved(), contentDate: archive.date, error: &failure)
        var report = extracted
        if let extracted, extracted.hasPrefix("/") {
            report = formerReport(of: study, withContentsOf: extracted)
                ?? DicomDatabasePrepareImportedReport(database.managedObjectContext, extracted, folder,
                                                      ReportFileName.imported((extracted as NSString).lastPathComponent), &failure)
            // Moved, or left where it was extracted.
            if files.fileExists(atPath: extracted) {
                try? files.removeItem(atPath: extracted)
                DicomDatabaseCleanReportExtractionParent(extracted)
            }
        }
        guard let report, !report.isEmpty else {
            NSLog("---- the file of a report is missing, and its SR could not be extracted: %@ (%@)", linked, failure?.localizedDescription ?? "")
            return false
        }
        study.willChangeValue(forKey: "reportURL")
        study.setPrimitiveValue(report, forKey: "reportURL")
        study.didChangeValue(forKey: "reportURL")
        NSLog("---- the file of a report was missing, and was recovered from its SR: %@ -> %@", linked, report)
        do {
            try study.managedObjectContext?.save()
        } catch {
            NSLog("---- the report recovered could not be saved in the index: %@", error as NSError)
        }
        return true
    }

    /// Attaches to a study whose own report cannot be reached the report file
    /// of the reports folder that has its name, if there is one no other study
    /// has. A former name does not say the study: its file is taken only while
    /// no other study of the index can claim it, so what brings studies in
    /// leaves `formerNames` out until all of them are there. Who archives every
    /// report right after leaves `archives` out: off the main thread the SR is
    /// indexed through another context, so until this one is refreshed the study
    /// is without it, and a second archive would be another SR of the same report.
    func attachExistingReport(to study: NSManagedObject?, formerNames: Bool = true, archives: Bool = true) {
        // #ifndef OSIRIX_LIGHT (compiled)
        // The stored value and not reportURL, which depends on the browser's database.
        if hasReachableReport(study) { return }
        if let exception = HorosObjCException.caught({ // is there a report?
            guard let study = study as? DicomStudy, let context = study.managedObjectContext else { return }
            let ownName: String? = Reports.getUniqueFilename(study)
            let filenames = [ownName].compactMap { $0 } + (formerNames ? Reports.formerFilenames(study) : [])
            for filename in filenames {
                for `extension` in ReportAttachment.fileExtensions {
                    guard let reportPath = DicomDatabaseObjC.appending(database.reportsDirPath(), String(format: "%@.%@", filename, `extension`)),
                          DicomDatabaseObjC.fileExists(reportPath),
                          !ReportFileUse.isUsed(reportPath, besides: study, in: context),
                          filename == ownName || isFormerName(filename, of: study, aloneIn: context) else { continue }
                    study.willChangeValue(forKey: "reportURL")
                    study.setPrimitiveValue(ReportAttachment.storedPath(reportPath, inDatabaseAt: database.baseDirPath), forKey: "reportURL")
                    study.didChangeValue(forKey: "reportURL")
                    if archives { archive(study) }
                    return
                }
            }
        }) {
            DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase checkForExistingReportForStudy:]")
        }
    }

    /// The value of the index, and not reportURL. A row not read yet has none until it is.
    private static func storedReport(of study: NSManagedObject?) -> String? {
        study?.willAccessValue(forKey: "reportURL")
        defer { study?.didAccessValue(forKey: "reportURL") }
        return study?.primitiveValue(forKey: "reportURL") as? String
    }

    private func hasReachableReport(_ study: NSManagedObject?) -> Bool {
        ReportAttachment.isReachable(stored: Self.storedReport(of: study), inDatabaseAt: database.baseDirPath, fileExists: FileManager.default.fileExists(atPath:))
    }

    /// Links again, at the end of a complete rebuild, the documents the former
    /// index had for its studies (`marks`), to those the files brought none for,
    /// as while reports are not archived, or an older one: that of an SR the
    /// document was edited after. The check of the reports archives it then.
    /// The name of a document cannot be asked: it says the patient and the
    /// accession number the study had when it was made, or what the user called
    /// a file. Before any name is looked for, so that no study takes by its name
    /// what was the report of another.
    func attachReports(of marks: [StudyMarks]) {
        let reports = Dictionary(grouping: marks.filter { $0.report != nil }, by: \.studyInstanceUID)
        if reports.isEmpty { return }
        if let exception = HorosObjCException.caught({
            let studies = (database.objects(forEntity: database.studyEntity()) ?? []).compactMap { $0 as? DicomStudy }
            let withUID = Dictionary(grouping: studies) { ($0.studyInstanceUID as String?) ?? "" }
            for (uid, marks) in reports {
                let found = withUID[uid] ?? []
                for study in found {
                    guard let stored = StudyMarks.report(ofStudy: uid, patientUID: study.patientUID, isTheOnlyStudy: found.count == 1, in: marks) else { continue }
                    // A rich text document that took a picture is beside the name the index had.
                    let isInside = !stored.hasPrefix("/") && !stored.hasPrefix("http://") && !stored.hasPrefix("https://")
                    let path = isInside ? ((database.baseDirPath ?? "") as NSString).appendingPathComponent(stored) : stored
                    let document = ReportAttachment.document(of: path, fileExists: FileManager.default.fileExists(atPath:)) ?? path
                    let report = isInside ? ReportAttachment.storedPath(document, inDatabaseAt: database.baseDirPath) : document
                    guard ReportAttachment.isReachable(stored: report, inDatabaseAt: database.baseDirPath, fileExists: FileManager.default.fileExists(atPath:)),
                          !hasReachableReport(study) || isReport(document, of: study) else { continue }
                    study.willChangeValue(forKey: "reportURL")
                    study.setPrimitiveValue(report, forKey: "reportURL")
                    study.didChangeValue(forKey: "reportURL")
                }
            }
        }) {
            DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase rebuild:]")
        }
    }

    /// Whether `document`, which the former index had as the report of `study`,
    /// is so rather than the file its SRs, or its name, gave it in the new one.
    private func isReport(_ document: String, of study: DicomStudy) -> Bool {
        guard let linked = linkedReport(of: study) else { return true }
        if document == linked || DicomDatabaseReportsHaveSameContents(document, linked) { return false }
        if isEdited(document, of: study) { return true }
        // The other was edited too, but no SR says it is of this study.
        guard isEdited(linked, of: study), let contents = ReportContents.digest(ofPath: document) else { return false }
        return Self.documents(inArchives: reportArchives(of: study)).contains { $0.contents == contents }
    }

    /// The document the index has for `study`, whatever database the browser shows.
    private func linkedReport(of study: DicomStudy) -> String? {
        guard let stored = Self.storedReport(of: study), !stored.isEmpty else { return nil }
        return stored.hasPrefix("/") ? stored : ((database.baseDirPath ?? "") as NSString).appendingPathComponent(stored)
    }

    /// Whether the report `study` has was edited since it was last archived:
    /// it is newer than every report SR of the study, those of `archives` too,
    /// and none of them holds it. One an SR holds was not edited, whatever the
    /// clock of the computer that sends another version says.
    func hasEditedReport(_ study: DicomStudy, archivedIn archives: [String]) -> Bool {
        linkedReport(of: study).map { isEdited($0, of: study, archivedIn: archives) } ?? false
    }

    private func isEdited(_ document: String, of study: DicomStudy, archivedIn archives: [String] = []) -> Bool {
        let files = FileManager.default
        guard let path = ReportAttachment.document(of: document, fileExists: files.fileExists(atPath:)), files.fileExists(atPath: path) else { return false }
        let archives = Array(Set(archives + reportArchives(of: study))), versions = archives.compactMap(SRAnnotation.version)
        // The items of a package change without its own date.
        let items = [path] + (files.subpaths(atPath: path) ?? []).map { (path as NSString).appendingPathComponent($0) }
        guard let modified = items.compactMap({ (try? files.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }).max(),
              !versions.isEmpty, versions.allSatisfy({ $0.isOlder(thanDocumentModifiedAt: modified) }),
              let contents = ReportContents.digest(ofPath: path) else { return false }
        return !Self.documents(inArchives: archives).contains { $0.contents == contents }
    }

    /// Archives again the reports an import left to their studies, each edited
    /// after the SR that came: over that one, once the index with it is saved.
    func archiveEdited(_ studies: [DicomStudy]) {
        for study in studies { archive(study) }
    }

    /// Copies `received`, the document of an SR that came for a study whose report was
    /// edited here after it, to the recovered reports: the one edited here is archived
    /// over that SR, which alone has it. Not when one of `archives`, the report SRs the
    /// study had, holds the same: a client that corrects the study sends back the
    /// version the edit was made from. `telling` gets the copy once the import is
    /// saved, and an import that is not takes it away. False when it could not be made,
    /// and the SR has to stay as it came.
    func keepReceived(_ received: String?, archivedIn archives: [String], telling: @escaping (String) -> Void) -> Bool {
        // The SR of a report that was deleted, or that is a web address, has no document.
        guard let received, received.hasPrefix("/") else { return true }
        if let contents = ReportContents.digest(ofPath: received), Self.documents(inArchives: archives).contains(where: { $0.contents == contents }) { return true }
        do {
            let copy = try RecoveredReport.keep(received, in: recoveredReports)
            let context = database.managedObjectContext as? N2ManagedObjectContext
            context?.perform(afterDiscardingChanges: { try? FileManager.default.removeItem(atPath: copy) })
            context?.perform(afterNextSuccessfulSave: { telling(copy) })
            NSLog("--- the report an SR brought is older than the one edited here, and is kept as %@", copy)
            return true
        } catch {
            NSLog("--- the report an SR brought is older than the one edited here, which is not archived over it: it could not be copied: %@", error.localizedDescription)
            return false
        }
    }

    private var recoveredReports: String {
        ((database.baseDirPath ?? "") as NSString).appendingPathComponent(RecoveredReport.folderName)
    }

    /// The report file that holds what the SR of `study`, extracted to
    /// `archived`, does, as the index stores it: the document the SR was made
    /// from or another import made from it, by the name it has in the SR, or one
    /// with a former name, whoever else could have had it. A complete rebuild
    /// links it again; beside a copy it would be of nobody, and go to a study
    /// that comes later. Nil when another study has it.
    func formerReport(of study: DicomStudy?, withContentsOf archived: String) -> String? {
        guard let study, let context = study.managedObjectContext, let folder = database.reportsDirPath() else { return nil }
        func isIt(_ name: String) -> Bool {
            let path = (folder as NSString).appendingPathComponent(name)
            return DicomDatabaseReportsHaveSameContents(path, archived) && !ReportFileUse.isUsed(path, besides: study, in: context)
        }
        let archivedName = (archived as NSString).lastPathComponent, original = ReportFileName.beforeImports(archivedName)
        let formerNames = Reports.formerFilenames(study).flatMap { name in ReportAttachment.fileExtensions.map { "\(name).\($0)" } }
        guard let name = ([archivedName] + formerNames).first(where: isIt)
                ?? Self.documents(inFolder: folder).first(where: { ReportFileName.beforeImports($0) == original && isIt($0) }) else { return nil }
        return ReportAttachment.storedPath((folder as NSString).appendingPathComponent(name), inDatabaseAt: database.baseDirPath)
    }

    // MARK: Documents that were replaced

    /// The files of the reports folder: not the hidden ones, nor those Word
    /// makes beside a document that is open.
    private static func documents(inFolder folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") && !$0.hasPrefix("~$") }
    }

    /// The files of the report SRs of `study`, not of the last one alone.
    /// Asked in the middle of an import: reportSRSeries() would merge the series
    /// there.
    func reportArchives(of study: DicomStudy?) -> [String] {
        (study?.series ?? []).compactMap { $0 as? DicomSeries }.filter { $0.name == "OsiriX Report SR" }.flatMap { series in
            (series.images ?? []).compactMap { image in
                DicomImage.completePath(forLocalPath: (image as? DicomImage)?.path(), directory: database.dataBaseDirPath)
            }
        }
    }

    /// The name and the digest (ReportContents) of the document in each of these
    /// report SRs. One that names a web address, or does not read, has none.
    private static func documents(inArchives archives: [String]) -> [(archive: String, name: String, contents: String)] {
        archives.compactMap { archive in
            autoreleasepool {
                let extracted: String? = DicomDatabase.extractReportSR(archive, contentDate: nil, error: nil)
                guard let extracted, extracted.hasPrefix("/") else { return nil }
                defer {
                    try? FileManager.default.removeItem(atPath: extracted)
                    DicomDatabaseCleanReportExtractionParent(extracted)
                }
                return ReportContents.digest(ofPath: extracted).map { (archive, (extracted as NSString).lastPathComponent, $0) }
            }
        }
    }

    /// Takes out of the reports folder, once the import under way is saved, the
    /// document a study had before an SR brought another: `stored`, as the index
    /// had it. `archives` are the report SRs the study had, which still have
    /// their files: the document goes when one of those left by the save holds
    /// it, and to the recovered reports when none does. A version of an SR
    /// takes the place of the one before it, whose file goes: what that one held,
    /// which may be an edit the newer version never had, is then only here.
    /// `telling` gets the copy of one that no SR of the study ever had: it was
    /// edited here, and nobody chose between the two.
    func retireReport(_ stored: String?, archivedIn archives: [String], telling: @escaping (String) -> Void) {
        guard let path = pathInReportsFolder(stored), let context = database.managedObjectContext as? N2ManagedObjectContext else { return }
        let archived = Self.documents(inArchives: archives)
        // After the import takes away the file of an SR it replaced, which it asked for before.
        context.perform(afterNextSuccessfulSave: { [weak database, weak context] in
            guard let database, let context else { return }
            let files = FileManager.default
            let left = Set(archived.filter { files.fileExists(atPath: $0.archive) }.map(\.contents))
            // A rich text document that took a picture is beside the name the index had.
            let document = ReportAttachment.document(of: path, fileExists: files.fileExists(atPath:)) ?? path
            if document != path, ReportFileUse.isUsed(path, in: context) { return }
            let contents = ReportContents.digest(ofPath: document)
            if let copy = DatabaseReportConsistency(database: database).retire(document, archived: left, in: context),
               !archived.contains(where: { $0.contents == contents }) { telling(copy) }
        })
    }

    /// The path of the document the index has as `stored`, when it is in the
    /// reports folder: a report elsewhere is the user's own file.
    private func pathInReportsFolder(_ stored: String?) -> String? {
        guard let stored, !stored.isEmpty, !stored.hasPrefix("http://"), !stored.hasPrefix("https://"), let folder = database.reportsDirPath() else { return nil }
        let path = stored.hasPrefix("/") ? stored : ((database.baseDirPath ?? "") as NSString).appendingPathComponent(stored)
        return ((path as NSString).deletingLastPathComponent as NSString).standardizingPath == (folder as NSString).standardizingPath ? path : nil
    }

    /// Takes out of the reports folder the document `study` had, `stored`, once
    /// the index is saved with the one an import attached in its place. It goes
    /// when a report SR of the study holds it, and to the recovered reports when
    /// none does: the new report is archived over the SR the former one came in.
    /// While it is not archived yet, that SR is still to be written over, and what
    /// it holds does not count.
    func retireReport(_ stored: String?, replacedIn study: DicomStudy) {
        guard let path = pathInReportsFolder(stored), let context = study.managedObjectContext else { return }
        // A rich text document that took a picture is beside the name the index had.
        let document = ReportAttachment.document(of: path, fileExists: FileManager.default.fileExists(atPath:)) ?? path
        if document != path, ReportFileUse.isUsed(path, in: context) { return }
        let current = Set([linkedReport(of: study).flatMap(ReportContents.digest(ofPath:))].compactMap { $0 })
        let archived = Set(Self.documents(inArchives: reportArchives(of: study)).map(\.contents))
        retire(document, archived: current.isSubset(of: archived) && !current.isEmpty ? archived : current, in: context)
    }

    /// The path of the copy, when what the document holds is nowhere else.
    @discardableResult private func retire(_ path: String, archived: Set<String>, in context: NSManagedObjectContext) -> String? {
        do {
            if case let .recovered(copy) = try FormerReport.retire(path, archived: archived, recoveringIn: recoveredReports, in: context) {
                NSLog("--- a report was replaced by another; the former one, %@, is in no SR and is kept as %@", (path as NSString).lastPathComponent, copy)
                return copy
            }
        } catch {
            NSLog("--- a report that was replaced stays as %@: %@", path, error.localizedDescription)
        }
        return nil
    }

    /// Retires the documents of the reports folder that no study has, after a
    /// complete rebuild: those an SR replaced before, or while the files were
    /// read. Only one that is of a study with another report for certain: its
    /// name says the study, or is the one the document has in an SR of this
    /// study alone. Any other file stays.
    func retireLooseReports() {
        guard let folder = database.reportsDirPath(), let context = database.managedObjectContext else { return }
        if let exception = HorosObjCException.caught({
            let studies = (database.objects(forEntity: database.studyEntity()) ?? []).compactMap { $0 as? DicomStudy }
            let stored = Self.storedReport
            func folded(_ name: String) -> String { name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
            let used = Set(studies.compactMap { stored($0).map { folded(($0 as NSString).lastPathComponent) } })
            let loose = Self.documents(inFolder: folder).filter { !used.contains(folded($0)) }
            if loose.isEmpty { return }

            // Two studies can have one UID, each of its patient.
            var byKey: [String: [DicomStudy]] = [:]
            for study in studies {
                guard let uid: String = study.studyInstanceUID else { continue }
                for key in ReportFileName.keys(ofStudy: uid) { byKey[key, default: []].append(study) }
            }
            var owners: [String: [DicomStudy]] = [:], archived: [NSManagedObjectID: Set<String>] = [:]
            for name in loose { owners[name] = ReportFileName.keys(inFileNamed: name).lazy.compactMap { byKey[$0] }.first }
            // A name that says no study is looked for in the SRs of all.
            let unnamed = Dictionary(grouping: loose.filter { owners[$0] == nil }, by: ReportFileName.beforeImports)
            for study in unnamed.isEmpty ? [] : studies {
                let documents = Self.documents(inArchives: reportArchives(of: study))
                archived[study.objectID] = Set(documents.map(\.contents))
                for original in Set(documents.map { ReportFileName.beforeImports($0.name) }) {
                    for name in unnamed[original] ?? [] { owners[name, default: []].append(study) }
                }
            }

            for name in loose {
                guard let owner = owners[name], owner.count == 1, let study = owner.first, let report = stored(study),
                      ReportAttachment.isReachable(stored: report, inDatabaseAt: database.baseDirPath, fileExists: FileManager.default.fileExists(atPath:)) else { continue }
                let formerName = (ReportFileName.withoutImportIdentifiers(name) as NSString).deletingPathExtension
                if Reports.formerFilenames(study).contains(where: { $0.caseInsensitiveCompare(formerName) == .orderedSame }),
                   !isFormerName(formerName, of: study, aloneIn: context) { continue }
                let inArchives = archived[study.objectID] ?? Set(Self.documents(inArchives: reportArchives(of: study)).map(\.contents))
                let linked = report.hasPrefix("/") ? report : ((database.baseDirPath ?? "") as NSString).appendingPathComponent(report)
                retire((folder as NSString).appendingPathComponent(name), archived: inArchives.union([ReportContents.digest(ofPath: linked)].compactMap { $0 }), in: context)
            }
        }) {
            DicomDatabaseObjC.log(exception, stack: true, "-[DicomDatabase rebuild:]")
        }
    }

    /// Whether no other study of the patient could have had a report named
    /// `filename`. Asked only for a file that is there: comparing the patient
    /// without case reads every study.
    private func isFormerName(_ filename: String, of study: DicomStudy, aloneIn context: NSManagedObjectContext) -> Bool {
        let request = NSFetchRequest<DicomStudy>(entityName: "Study")
        request.predicate = NSPredicate(format: "patientUID ==[cd] %@", study.patientUID ?? "")
        guard let studies = try? context.fetch(request) else { return false }
        let others = studies.filter { $0.objectID != study.objectID }.flatMap(Reports.formerFilenames)
        return ReportFileName.isOfOneStudy(formerName: filename, others: others)
    }
}
