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
import UniformTypeIdentifiers
import IsiXDatabase
import IsiXPreferences
import Synchronization

/// A report the browser opened, created or attached in this session, which the
/// activation of the application checks against the DICOM SR of its study.
struct OpenReport: Identifiable {
    let id = UUID()
    /// The study's row, in the index it was last found in.
    fileprivate(set) var study: DicomStudy
    fileprivate(set) var identity: OpenReportIdentity
    /// The study's database, the main one for a row of an independent one. It
    /// stays open while the report is watched, whatever the browser shows: the
    /// document of a shared database lies in a folder that goes with it.
    let database: DicomDatabase?
    /// Whether the database is shared by another computer, whose index and
    /// whose name for the report can change while the document is open here.
    let isShared: Bool
    /// The document as it was opened.
    let openedFile: String?
    /// The document opened, which the editor goes on saving, where it is now.
    var file: String? { ReportAttachment.document(of: openedFile, fileExists: FileManager.default.fileExists(atPath:)) }
    fileprivate(set) var record: ReportSyncRecord
    /// The digest of the document when it was last copied for a study that its
    /// shared database no longer has.
    fileprivate(set) var recovered: String?
}

/// How a check of the open reports learns what the other computer has of one
/// that was edited here, which it asks before it writes over it.
private enum ReportCheck {
    /// The application became active: from another thread, which comes back with
    /// the answer. The user can be asked.
    case activation
    case answered(ServerReport)
    /// The caller goes on with what was archived, and may be about to close the
    /// database: the answer is waited for, for a while. Nobody is asked.
    case now
}

/// The answer a thread has for the main one, which waits for it.
private final class ServerReportAnswer: Sendable {
    let report = Mutex(ServerReport.unknown)
    let isGiven = DispatchSemaphore(value: 0)
}

/// The reports of shared databases opened in this session, for a conversion
/// that has their studies in another context, or on another thread. That
/// context knows of no document but the one the index names.
struct OpenedSharedReports {
    /// The studies whose SR is the one to convert.
    fileprivate(set) var rowsConvertingTheirSR: Set<NSManagedObjectID> = []
    /// The documents with changes their SR does not have, by study.
    fileprivate(set) var editedDocuments: [NSManagedObjectID: String] = [:]

    /// Makes each edited document the report of its study in the context of
    /// `database`, which is not saved: on the queue of that context.
    func associateEditedDocuments(in database: DicomDatabase?) {
        for case let study as DicomStudy in database?.objects(withIDs: Array(editedDocuments.keys)) ?? [] {
            if let file = editedDocuments[study.objectID] { StudyReports.associate(file, with: study, in: database) }
        }
    }
}

extension OpenReportIdentity {
    init(of study: DicomStudy) {
        self.init(row: study.objectID.uriRepresentation(), studyInstanceUID: study.studyInstanceUID, patientUID: study.patientUID)
    }
}

/// The reports opened in this session, by study.
@MainActor final class OpenReports {
    private(set) var reports: [OpenReport] = []

    /// Checks the report of `study` at the next activation, even when it was
    /// already checked: its previous session may have failed to archive it.
    /// `archives` are those a report just made took the place of.
    func watch(_ study: DicomStudy, replacing archives: Set<String> = []) {
        forget(study)
        let database = Self.database(of: study)
        var record = ReportSyncRecord.unverified
        record.replacedArchives = archives
        reports.append(OpenReport(study: study, identity: OpenReportIdentity(of: study), database: database,
                                  isShared: database.map { !$0.isLocal() } ?? false, openedFile: study.reportURL, record: record))
    }

    func forget(_ study: DicomStudy) {
        reports.removeAll { isReport($0, of: study) }
    }

    /// Forgets the reports of the studies with these rows, once the database
    /// recorded their deletion: nothing is asked of the studies, which are gone.
    func forget(rows: Set<NSManagedObjectID>) {
        reports.removeAll { rows.contains($0.study.objectID) }
    }

    func forget(_ leaving: [OpenReport]) {
        let ids = Set(leaving.map(\.id))
        reports.removeAll { ids.contains($0.id) }
    }

    /// The report of `study` opened in the session, whichever index the row
    /// asked about and the one it was opened from are of.
    func report(of study: DicomStudy) -> OpenReport? {
        reports.first { isReport($0, of: study) }
    }

    /// Keeps what the last check of a report found, unless the report was
    /// forgotten while it was checked.
    func record(_ record: ReportSyncRecord, for report: OpenReport.ID) {
        guard let index = reports.firstIndex(where: { $0.id == report }) else { return }
        reports[index].record = record
    }

    /// Keeps the digest of a document copied for a study that is gone.
    func recovered(_ contents: String?, for report: OpenReport.ID) {
        guard let index = reports.firstIndex(where: { $0.id == report }) else { return }
        reports[index].recovered = contents
    }

    /// The study of `open` in the index its database reads now, which an update
    /// of a shared database replaces and a rebuild makes again: the objects of
    /// the former index answer nothing any more. Nil when this index does not
    /// have the study, deleted by somebody else for one: its object may still
    /// be here, but reading it raises. Throws when the index does not answer,
    /// which says nothing of the study.
    func lookUp(_ open: OpenReport) throws -> DicomStudy? {
        guard let context = open.database?.managedObjectContext else {
            return open.isShared || open.study.managedObjectContext == nil ? nil : open.study
        }
        let isOfThisIndex = open.study.managedObjectContext?.persistentStoreCoordinator === context.persistentStoreCoordinator
        let request = NSFetchRequest<DicomStudy>(entityName: "Study")
        if isOfThisIndex {
            request.predicate = NSPredicate(format: "SELF == %@", open.study.objectID)
        } else if let uid = open.identity.studyInstanceUID {
            request.predicate = NSPredicate(format: "studyInstanceUID == %@", uid)
        } else {
            return nil
        }
        var answer: Result<DicomStudy?, Error> = .success(nil)
        N2ManagedObjectContextPerformAndWait(context) {
            answer = Result {
                if isOfThisIndex { return try context.count(for: request) > 0 ? open.study : nil }
                let studies = try context.fetch(request)
                return open.identity.index(among: studies.map { OpenReportIdentity(of: $0) }).map { studies[$0] }
            }
        }
        let found = try answer.get()
        if !isOfThisIndex, let found, let index = reports.firstIndex(where: { $0.id == open.id }) {
            reports[index].study = found
            reports[index].identity = OpenReportIdentity(of: found)
        }
        return found
    }

    /// The study of `open`, nil too when the index does not answer.
    func study(of open: OpenReport) -> DicomStudy? {
        (try? lookUp(open)) ?? nil
    }

    private func isReport(_ open: OpenReport, of study: DicomStudy) -> Bool {
        // The row alone tells a study that was just deleted or merged into another.
        if open.study.objectID == study.objectID { return true }
        guard let database = Self.database(of: study), database === open.database else { return false }
        return open.identity.isSameStudy(as: OpenReportIdentity(of: study))
    }

    /// The database `study` is a row of, the main one for a row of an
    /// independent one, which may go before the report is closed.
    private static func database(of study: DicomStudy) -> DicomDatabase? {
        guard let database = (study.managedObjectContext as? N2ManagedObjectContext)?.database as? DicomDatabase else { return nil }
        return database.isMainDatabase() ? database : database.mainDatabase as? DicomDatabase
    }
}

/// `[target selector: argument]` of a method returning BOOL, sent as
/// Objective-C sends it: nil answers NO, and a target that does not implement
/// the method raises (through the forwarding machinery). A report plugin's
/// filter is whatever object its principal class's +filter returns.
private func objcSendBool(_ target: AnyObject?, _ selectorName: String, _ argument: AnyObject?) -> Bool {
    guard let target, let targetClass: AnyClass = object_getClass(target) else { return false }
    let selector = NSSelectorFromString(selectorName)
    guard let implementation = class_getMethodImplementation(targetClass, selector) else { return false }
    typealias Send = @convention(c) (AnyObject, Selector, AnyObject?) -> ObjCBool
    return unsafeBitCast(implementation, to: Send.self)(target, selector, argument).boolValue
}

/// The same for a method returning an object.
private func objcSendObject(_ target: AnyObject, _ selectorName: String, _ argument: AnyObject?) -> AnyObject? {
    let selector = NSSelectorFromString(selectorName)
    guard let targetClass: AnyClass = object_getClass(target), let implementation = class_getMethodImplementation(targetClass, selector) else { return nil }
    typealias Send = @convention(c) (AnyObject, Selector, AnyObject?) -> Unmanaged<AnyObject>?
    return unsafeBitCast(implementation, to: Send.self)(target, selector, argument)?.takeUnretainedValue()
}

/// `[object class]`: what the object answers, which is not its isa for a
/// KVO-observed object. Nil for nil.
private func objcClassOf(_ object: Any?) -> AnyClass? {
    guard let object else { return nil }
    return (object as AnyObject).perform(NSSelectorFromString("class"))?.takeUnretainedValue() as? AnyClass
}

/// The image window in front when a report command is chosen in the main menu.
@MainActor private struct FrontImageWindow {
    /// The study the window shows, the one the command acts on; nil when the
    /// window has none, or it was deleted.
    let study: DicomStudy?
    /// The 2D viewer: the window's own, or the one it was opened from.
    let viewer: ViewerController?
}

/// The reports of the studies the browser shows, and of a viewer's study, which
/// can belong to another database: creating and opening them in
/// the editor the preferences choose (Word, TextEdit, Pages or a report
/// plugin), converting them to a DICOM PDF and to a PDF file, deleting them,
/// attaching an existing document, inserting images into them, keeping each
/// report opened in the session archived as the SR of its study, and the
/// report item of the toolbar.
///
/// The browser's window, its menus and the editors' Apple Events are on the
/// main thread, so this lives on the main actor. The browser keeps the
/// selectors its nib, its toolbar, its notifications and the application send,
/// and forwards them here. An Objective-C exception raised by a study, a report
/// plugin or the report generator is caught as the former @try did.
@MainActor final class StudyReports {
    /// The identifier of the report toolbar item.
    private static let toolbarItemIdentifier = "Report.icns"

    private unowned let browser: BrowserController
    private let preferences: any PreferenceStore
    /// The reports the activation checks against their SR.
    let openReports = OpenReports()
    /// The second check after an activation.
    private let laterCheck = DeferredCalls()
    /// The reports whose server is being asked, and those the user is being asked of.
    private var asked: Set<OpenReport.ID> = [], conflicts: Set<OpenReport.ID> = []
    /// Whether the database is being let go for a quit the user agreed to
    /// before the gate of the imports closes: to install an update, for one.
    var isLeavingToQuit = false
    /// What the report toolbar item shows: the editor of the preferences (0 to
    /// 3), the templates menu (-1), or the time a study's own report was shown,
    /// which differs from every earlier value so that the item is rebuilt. The
    /// seconds since 2001 overflowed the former int around 2069.
    private var toolbarItemType = 0

    init(browser: BrowserController, preferences: any PreferenceStore) {
        self.browser = browser
        self.preferences = preferences
    }

    /// The editor of new reports: 0 Word, 1 TextEdit, 2 Pages, 3 a report plugin, 5 OpenDocument.
    private var reportsMode: Int { preferences[DatabasePreferences.reportsMode] }

    /// The report plugin the preferences choose.
    private var selectedReportPlugin: Bundle? {
        guard let name = preferences[DatabasePreferences.reportsPlugin] else { return nil }
        return PluginManager.reportPlugins()?.object(forKey: name) as? Bundle
    }

    /// `[[plugin principalClass] filter]`: nil for a bundle without a principal
    /// class; a class that does not answer +filter raises.
    private static func filter(of plugin: Bundle) -> AnyObject? {
        guard let principal: AnyClass = plugin.principalClass else { return nil }
        return (principal as AnyObject).perform(NSSelectorFromString("filter"))?.takeUnretainedValue()
    }

    /// The study of a row of the list: the study itself, or the series' study.
    private static func study(of item: Any?) -> DicomStudy? {
        if let study = item as? DicomStudy { return study }
        return (item as? DicomSeries)?.study
    }

    /// The database of `study`'s report: the shared database the study is a
    /// row of (the main one for an independent database of it), else the
    /// database it belongs to, else the browser's. A viewer's study can belong
    /// to another database than the one the browser shows; for the selected
    /// study both are the same.
    private func reportDatabase(of study: DicomStudy?) -> DicomDatabase? {
        if let shared = RemoteDicomDatabase.database(of: study) { return shared }
        return ((study?.managedObjectContext as? N2ManagedObjectContext)?.database as? DicomDatabase) ?? browser.database
    }

    /// The item of the first selected row of the list.
    private var firstSelectedItem: AnyObject? {
        guard let outline = browser.horos_databaseOutline, let row = outline.selectedRowIndexes.first else { return nil }
        return outline.item(atRow: row) as AnyObject?
    }

    /// The image window whose study a command acts on, not the selection of the
    /// list: the one in front, a 2D viewer or an MPR, curved MPR, volume or
    /// PET-CT window, when `sender` is an item of the main menu. The selection
    /// may then be another study of the patient, or another patient. Nil for
    /// the menu of the list, the toolbars and the plugins, and with the
    /// database window in front.
    private func frontImageWindow(for sender: Any?) -> FrontImageWindow? {
        guard var menu = (sender as? NSMenuItem)?.menu else { return nil }
        while let parent = menu.supermenu { menu = parent }
        guard menu === NSApp.mainMenu else { return nil }
        let study: DicomStudy?, viewer: ViewerController?
        switch NSApp.mainWindow?.windowController {
        case let front as ViewerController: (study, viewer) = (front.currentStudy(), front)
        case let front as Window3DController: (study, viewer) = (front.currentStudy() ?? front.viewer()?.currentStudy(), front.viewer())
        default: return nil
        }
        return FrontImageWindow(study: study?.managedObjectContext == nil ? nil : study, viewer: viewer)
    }

    /// The study a command acts on: that of the image window in front, or that
    /// of the first selected row of the list.
    private func study(for sender: Any?) -> DicomStudy? {
        if let front = frontImageWindow(for: sender) { return front.study }
        return Self.study(of: firstSelectedItem)
    }

    /// Whether a report command of the main menu applies to the study of the
    /// image window in front; nil when `item` is another command, or acts on
    /// the selection of the list, which the browser validates.
    func appliesToFrontImageWindow(_ item: NSMenuItem) -> Bool? {
        let commands = [#selector(BrowserController.generateReport(_:)), #selector(BrowserController.deleteReport(_:)),
                        #selector(BrowserController.convertReportToPDF(_:)), #selector(BrowserController.convertReportToDICOMSR(_:)),
                        #selector(BrowserController.attachExistingReport(_:)), #selector(BrowserController.insertSelectedImagesIntoReport(_:))]
        guard let action = item.action, commands.contains(action), let front = frontImageWindow(for: item) else { return nil }
        guard let study = front.study, reportDatabase(of: study)?.isReadOnly == false else { return false }
        let report: String? = study.reportURL
        switch action {
        case #selector(BrowserController.convertReportToPDF(_:)), #selector(BrowserController.convertReportToDICOMSR(_:)):
            return report != nil
        case #selector(BrowserController.attachExistingReport(_:)):
            return isUnlockedAndLocal(study)
        case #selector(BrowserController.insertSelectedImagesIntoReport(_:)):
            guard isUnlockedAndLocal(study), let report, !report.isEmpty else { return false }
            return FileManager.default.fileExists(atPath: report) && ReportImageInsertion.kind(ofReportPath: report) != .unsupported
        default:
            return true
        }
    }

    private func reportError(_ message: String) {
        HorosAlertPanel.run(title: NSLocalizedString("Report Error", comment: ""), message: message,
                            defaultButton: nil, alternateButton: nil, otherButton: nil)
    }

    /// The toolbar item follows a conversion or a deletion once the action has
    /// returned, on the run loop's default mode, as -performSelector:afterDelay: did.
    private func updateToolbarIconSoon() {
        let timer = Timer(timeInterval: 0.1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateToolbarIcon() }
        }
        RunLoop.main.add(timer, forMode: .default)
    }

    // MARK: Keeping the reports archived

    /// Archives again, as the SR of its study, each report opened in the session
    /// that changed since its last check (ReportSyncRules), in the study's own
    /// database, whichever the browser shows. Runs each time the application
    /// becomes active, before it draws its windows. A report of a shared
    /// database is archived once its server said that nobody changed it since.
    func synchronizeOpenReports() {
        // Archiving and importing can post notifications that change the list.
        for open in openReports.reports {
            synchronize(open)
        }
    }

    private func checkOpenReports() {
        for open in openReports.reports { synchronize(open, .activation) }
    }

    /// The application becomes active: the open reports are checked, and once
    /// more shortly after. An editor saves when it loses the focus, which is
    /// this moment, and may end after the first check.
    func applicationBecameActive() {
        checkOpenReports()
        laterCheck.cancel("reports")
        guard !openReports.reports.isEmpty else { return }
        laterCheck.perform("reports", after: 4) { [weak self] in self?.checkOpenReports() }
    }

    /// Before images leave the database, for a node, a folder or a disc: the
    /// report of each of their studies is archived when its SR does not hold
    /// what the document has now. An editor may have saved it after the last
    /// check, or while the application was closed. An SR that was there is
    /// written over in its own file. One that had to be made is added to the
    /// images answered when its study goes whole.
    func archivingReports(of images: [DicomImage]) -> [DicomImage] {
        var studies: [DicomStudy] = [], leaving: [DicomStudy: Set<DicomSeries>] = [:]
        var last: DicomSeries?
        for image in images {
            guard let series = image.series, series !== last, let study = series.study else { continue }
            last = series
            if leaving[study] == nil { studies.append(study) }
            leaving[study, default: []].insert(series)
        }
        var added: [DicomImage] = []
        for study in studies {
            let hadSR = study.reportImage() != nil
            if let raised = HorosObjCException.caught({
                if let open = openReports.report(of: study) { synchronize(open) } else { archiveReportNotOpened(of: study) }
            }) {
                _N2LogExceptionImpl(raised, true, "-[StudyReports archivingReportsOfImages:]")
                continue
            }
            guard !hadSR, let made = study.reportImage(), let madeIn = made.series else { continue }
            let others = (study.series?.allObjects ?? []).compactMap { $0 as? DicomSeries }.filter { $0 !== madeIn && ($0.images?.count ?? 0) > 0 }
            if others.allSatisfy({ leaving[study]?.contains($0) ?? false }) { added.append(made) }
        }
        return images + added
    }

    /// Archives the report of a study nobody opened in this session, when its
    /// SR differs. That of a shared database is the other computer's: the
    /// document here, if any, may be older than its SR.
    private func archiveReportNotOpened(of study: DicomStudy) {
        guard let database = reportDatabase(of: study), database.isLocal(), !database.isReadOnly,
              let file = ReportFileUse.follow(study.reportURL, of: study, inDatabaseAt: database.baseDirPath) else { return }
        _ = ReportSyncRules.check(.unverified, modified: Self.modificationDate(of: file), signature: nil,
                                  matchesArchive: { Self.report(file, matchesTheSROf: study) },
                                  archive: { study.archiveReportAsDICOMSR() })
    }

    /// Archives the reports of the database the browser now shows that have no
    /// SR: those whose name begins with a hyphen, which earlier versions could
    /// not archive. One at a time, with a pause, so that the list stays usable.
    /// The index alone answers when there is none left.
    func archiveReportsLeftOut(in database: DicomDatabase?) {
        laterCheck.cancel(Self.leftOutCall)
        guard preferences[DatabasePreferences.archiveReportsAndAnnotationsAsDICOMSR],
              let database, database.isLocal(), !database.isReadOnly, let context = database.managedObjectContext else { return }
        let request = NSFetchRequest<NSManagedObjectID>(entityName: "Study")
        request.resultType = .managedObjectIDResultType
        request.predicate = ReportFileUse.leftOutOfArchive
        do {
            let studies = try context.fetch(request)
            if !studies.isEmpty { NSLog("---- %ld reports have no DICOM SR, and are archived now", studies.count) }
            archive(leftOut: studies[...], of: context)
        } catch {
            NSLog("***** the reports without a DICOM SR could not be looked for: %@", error.localizedDescription as NSString)
        }
    }

    private static let leftOutCall = "reports left out"

    private func archive(leftOut studies: ArraySlice<NSManagedObjectID>, of context: NSManagedObjectContext) {
        guard let next = studies.first else { return }
        laterCheck.perform(Self.leftOutCall, after: 1) { [weak self, weak context] in
            // The index was made again, or the browser shows another database: its own turn comes when it is shown.
            guard let self, let context, !self.isQuitting, self.browser.database?.managedObjectContext === context else { return }
            if let raised = HorosObjCException.caught({
                if let study = (try? context.existingObject(with: next)) as? DicomStudy { self.archiveReportNotOpened(of: study) }
            }) {
                _N2LogExceptionImpl(raised, true, "-[StudyReports archiveReportsLeftOut:]")
            }
            self.archive(leftOut: studies.dropFirst(), of: context)
        }
    }

    private static func modificationDate(of file: String?) -> Date? {
        file.flatMap { try? FileManager.default.attributesOfItem(atPath: $0) }?[.modificationDate] as? Date
    }

    private func synchronize(_ open: OpenReport, _ check: ReportCheck = .now) {
        // A database whose folder is gone, on a volume taken out for one, takes no archive.
        if !open.isShared, let folder = open.database?.baseDirPath, !FileManager.default.fileExists(atPath: folder) {
            openReports.forget([open])
            return
        }
        let found: DicomStudy?
        do {
            found = try openReports.lookUp(open)
        } catch {
            NSLog("***** the study of an open report could not be read: %@", error.localizedDescription as NSString)
            return
        }
        guard let study = found else {
            if open.isShared { recover(open) } else { openReports.forget([open]) }
            return
        }
        // Each time the other computer takes a new version of a shared report it
        // gives the file another name, and the editor goes on saving the document
        // that was opened here.
        let file: String? = open.isShared ? open.file : ReportFileUse.follow(study.reportURL, of: study, inDatabaseAt: open.database?.baseDirPath)
        if !open.isShared, isLeftBehind(open, by: file) {
            if case .now = check { return }
            return askOfConflict(open.id)
        }
        let document = open.isShared ? Self.document(file, since: open.record) : nil
        if let document, !ReportSyncRules.isEdited(open.record, document: document) {
            var record = open.record
            record.document = document
            openReports.record(record, for: open.id)
            return
        }

        let modified = Self.modificationDate(of: file)
        let archived: String? = study.reportImage()?.completePathResolved()
        let signature = file.flatMap { ReportFileSignature.signature(ofPaths: [$0] + (archived.map { [$0] } ?? [])) }
        var replaced: Set<String> = []
        // What the SR held at the last comparison, and whether it was the document.
        var archive: (contents: String?, isSame: Bool) = (nil, false), isInConflict = false
        var record = ReportSyncRules.check(open.record, modified: modified, signature: signature, document: document,
                                           matchesArchive: {
            archive.isSame = Self.report(file, matchesTheSROf: study, contents: &archive.contents)
            return archive.isSame
        }, archive: {
            switch archiving(open, of: study, base: open.record.archivedContents ?? archive.contents, document: document?.contents, check) {
            case .archive: break
            case .wait: return
            case .conflict: return isInConflict = true
            }
            replaced = [Self.archive(of: study)]
            if open.isShared && study.reportURL != file {
                // Which archives it.
                study.reportURL = file
            } else {
                study.archiveReportAsDICOMSR()
            }
            replaced.insert(Self.archive(of: study))
        })
        // An archive that failed took the place of nothing.
        if archive.isSame || replaced.count > 1 { record.replacedArchives.formUnion(replaced) }
        // Until they match, what the first comparison read: a later index may name the SR of somebody else.
        if archive.isSame || record.archivedContents == nil { record.archivedContents = archive.contents }
        openReports.record(record, for: open.id)
        if isInConflict, case .answered = check { askOfConflict(open.id) }
    }

    // MARK: Two people with one report

    /// What to do with a report edited here, once its server said what it has.
    /// The two versions made of one are the same report for it: it would keep
    /// the later, this one, and nobody would know of the other. `base` is the
    /// version the document goes on from. A report of this computer's database,
    /// or that has no SR yet, or with the archive off, is archived as it was.
    private func archiving(_ open: OpenReport, of study: DicomStudy, base: String?, document: String?, _ check: ReportCheck) -> ReportSyncRules.Archiving {
        guard let shared = open.database as? RemoteDicomDatabase, let archive = study.reportImage(),
              preferences[DatabasePreferences.archiveReportsAndAnnotationsAsDICOMSR], study.hasDICOM?.boolValue == true else { return .archive }
        let path = shared.pathOnServer(ofReport: archive, unless: open.record.replacedArchives.contains(Self.archive(of: study)))
        let server: ServerReport
        switch check {
        case .answered(let answer): server = answer
        case .activation:
            if let path { ask(shared, forReportAt: path, of: open.id) }
            return .wait
        case .now:
            guard let path else { return .wait }
            let answer = ServerReportAnswer(), other = UncheckedSendableBox(shared)
            let thread = ActivityThread.startUnlisted(name: Self.askingActivity) { _ in
                let report = other.value.report(onServerAt: path)
                answer.report.withLock { $0 = report }
                answer.isGiven.signal()
            }
            if answer.isGiven.wait(timeout: .now() + 10) == .timedOut { thread.cancel() }
            server = answer.report.withLock { $0 }
        }
        return ReportSyncRules.archiving(over: server, base: base, document: document)
    }

    private static let askingActivity = "Reports: the version of the shared database"

    /// Asks away from the main thread, which a server that is off would hold for
    /// long, and checks the report again with the answer.
    private func ask(_ shared: RemoteDicomDatabase, forReportAt path: String, of report: OpenReport.ID) {
        guard asked.insert(report).inserted else { return }
        let shared = UncheckedSendableBox(shared)
        _ = ActivityThread.startUnlisted(name: Self.askingActivity) { _ in
            let answer = shared.value.report(onServerAt: path)
            onMainRunLoop { [weak self] in
                guard let self else { return }
                self.asked.remove(report)
                guard let open = self.openReports.reports.first(where: { $0.id == report }) else { return }
                self.synchronize(open, .answered(answer))
            }
        }
    }

    /// Whether the document opened from a database of this computer was saved
    /// after a client's version of the report took its place: `file` is what
    /// the study has now, and nothing else would archive the other.
    private func isLeftBehind(_ open: OpenReport, by file: String?) -> Bool {
        guard let file, let opened = open.file, FileManager.default.fileExists(atPath: opened),
              (opened as NSString).standardizingPath != (file as NSString).standardizingPath else { return false }
        return ReportSyncRules.isLeftBehind(open.record, opened: Self.document(opened, since: open.record))
    }

    /// Asks what becomes of a version nobody may lose, on the main run loop. The
    /// document stays as it is, and is asked of again, until one of the answers
    /// is carried out.
    private func askOfConflict(_ report: OpenReport.ID) {
        guard !isQuitting, conflicts.insert(report).inserted else { return }
        onMainRunLoop { [weak self] in
            guard let self else { return }
            var goesOn = false
            defer { if !goesOn { self.conflicts.remove(report) } }
            @MainActor func current() -> (open: OpenReport, study: DicomStudy, file: String)? {
                guard let open = self.openReports.reports.first(where: { $0.id == report }), let study = self.openReports.study(of: open),
                      let file = open.file, FileManager.default.fileExists(atPath: file) else { return nil }
                return (open, study, file)
            }
            guard let asked = current() else { return }
            let message = Self.naming(asked.study, in: NSLocalizedString("Somebody else changed this report on another computer after you opened it. Your version was not sent, so as not to replace theirs.\n\nKeep both in the study, with yours as its report, or open the other version. A copy of yours is kept then.\n\nPatient: %@\nStudy date: %@", comment: "A report two people edited at once; followed by the name of the patient and the date of the study"))
            let answer = HorosAlertPanel.run(title: NSLocalizedString("Report", comment: ""), message: message,
                                             defaultButton: NSLocalizedString("Keep Both", comment: "button: two people edited one report, and the study keeps both versions"),
                                             alternateButton: NSLocalizedString("Open Other Version", comment: "button: two people edited one report; opens the version of the other"),
                                             otherButton: nil)
            // The index may have been replaced while the alert was there.
            guard let now = current() else { return }
            if answer == HorosAlertPanel.alternateResponse {
                goesOn = self.openOtherVersion(of: now.open, now.study, insteadOf: now.file)
            } else {
                self.keepBoth(now.open, now.study, now.file)
            }
        }
    }

    /// The document becomes the report of its study in an SR of its own, and the
    /// SR of the other version stays beside it.
    private func keepBoth(_ open: OpenReport, _ study: DicomStudy, _ file: String) {
        let former = Self.archive(of: study)
        var isKept = false
        if let raised = HorosObjCException.caught({ isKept = study.archiveAsAnotherReport(file) }) {
            _N2LogExceptionImpl(raised, true, "-[StudyReports keepBoth:]")
        }
        guard isKept else {
            reportError(NSLocalizedString("Your version of the report could not be kept in the study. It is still in the document, and you will be asked again.", comment: "A report two people edited at once"))
            return
        }
        Self.associate(file, with: study, in: open.database)
        if !open.isShared { _ = open.database?.save(nil) }
        openReports.watch(study, replacing: [former, Self.archive(of: study)])
        updateToolbarIcon()
    }

    /// The report the study has now opens in the place of `file`, of which a copy
    /// is kept in the folder of recovered reports. Answers whether it goes on
    /// after this, while a server is asked: nobody is asked again meanwhile.
    private func openOtherVersion(of open: OpenReport, _ study: DicomStudy, insteadOf file: String) -> Bool {
        guard let shared = open.database as? RemoteDicomDatabase else {
            guard let current: String = study.reportURL, keepCopy(of: file, in: open.database?.baseDirPath) else { return false }
            NSWorkspace.shared.openReport(atPath: current)
            openReports.watch(study)
            return false
        }
        // The index here may name the version that is gone: that of now says which one there is.
        let identity = open.identity, report = open.id, other = UncheckedSendableBox(shared)
        _ = ActivityThread.startUnlisted(name: Self.askingActivity) { _ in
            let current = other.value.currentReport(of: identity)
            onMainRunLoop { [weak self] in
                defer { if let current { try? FileManager.default.removeItem(atPath: current.file) } }
                self?.conflicts.remove(report)
                guard let self, let open = self.openReports.reports.first(where: { $0.id == report }), let study = self.openReports.study(of: open) else { return }
                guard let current, let image = study.reportImage(), let brought = other.value.take(current, for: image) else {
                    return self.reportError(NSLocalizedString("The report could not be refreshed from the remote database. Any existing local copy has been kept.", comment: ""))
                }
                self.openBrought(brought, dated: image.date, of: study, in: other.value, insteadOf: file)
            }
        }
        return true
    }

    /// Opens the document of the SR at `archive` under a name of its own: the
    /// editor still has `file`.
    private func openBrought(_ archive: String, dated date: Date?, of study: DicomStudy, in database: DicomDatabase, insteadOf file: String) {
        let extracted: String? = DicomDatabase.extractReportSR(archive, contentDate: date)
        guard let extracted, extracted.hasPrefix("/") else {
            return reportError(NSLocalizedString("The report could not be refreshed from the remote database. Any existing local copy has been kept.", comment: ""))
        }
        defer {
            try? FileManager.default.removeItem(atPath: extracted)
            HorosCleanReportExtractionParent(extracted)
        }
        let name = ((file as NSString).deletingPathExtension as NSString).appendingPathExtension((extracted as NSString).pathExtension) ?? file
        let destination = ReportFileName.unused(name, fileExists: FileManager.default.fileExists(atPath:))
        var failure: NSError?
        guard HorosReplaceReportFile(extracted, destination, &failure) else {
            return reportError(failure?.localizedDescription ?? "")
        }
        guard keepCopy(of: file, in: DicomDatabase.defaultBaseDirPath()) else {
            try? FileManager.default.removeItem(atPath: destination)
            return
        }
        Self.associate(destination, with: study, in: database)
        NSWorkspace.shared.openReport(atPath: destination)
        openReports.watch(study)
        updateToolbarIcon()
    }

    /// Keeps a copy of the version the other one takes the place of, and says
    /// where; without it nothing is replaced.
    private func keepCopy(of file: String, in database: String?) -> Bool {
        do {
            let copy = try RecoveredReport.keep(file, in: ((database ?? "") as NSString).appendingPathComponent(RecoveredReport.folderName))
            Self.showRecovery(String(format: NSLocalizedString("The other version of the report opens now. A copy of yours was kept:\n\n%@\n\nClose your version in the application it is open in: what you save there from now on is not sent.", comment: "A report two people edited at once; followed by the path of the copy"), copy as NSString), copies: [copy])
            return true
        } catch {
            reportError(String(format: NSLocalizedString("A copy of your version of the report could not be kept, and the other version was not opened: %@", comment: "A report two people edited at once; followed by the reason"), error.localizedDescription as NSString))
            return false
        }
    }

    /// The document of a shared report as it is now, read only when its files
    /// changed since the check that made `record`.
    private static func document(_ file: String?, since record: ReportSyncRecord) -> ReportDocumentState {
        let signature = file.flatMap { ReportFileSignature.signature(ofPaths: [$0]) }
        if let signature, let verified = record.document, verified.signature == signature { return verified }
        return ReportDocumentState(signature: signature, contents: file.flatMap { ReportContents.digest(ofPath: $0) })
    }

    /// The SR of the study's report, as this index names it: a new version of it
    /// has another file or another date. Empty when there is none.
    private static func archive(of study: DicomStudy?) -> String {
        guard let image = study?.reportImage() else { return "" }
        let path: String? = image.path()
        let date: Date? = image.date
        return "\(path ?? "")|\(date?.timeIntervalSinceReferenceDate ?? 0)"
    }

    /// A shared database no longer has the study of `open`: the other computer
    /// deleted it, for one. What the editor saved since the last archive has no
    /// study to go to: a copy is kept, and the user told.
    private func recover(_ open: OpenReport) {
        do {
            guard let copy = try keepChanges(of: open) else { return }
            tellRecovery(String(format: NSLocalizedString("The study of this report is no longer in the shared database, and the changes saved in the report could not be sent. A copy of the report was kept:\n\n%@", comment: "Report of a study that another computer deleted from the shared database; followed by the path of the copy"), copy as NSString), copies: [copy])
        } catch {
            NSLog("***** the report of a study that its shared database no longer has could not be copied: %@", error.localizedDescription as NSString)
            tellRecovery(String(format: NSLocalizedString("The study of this report is no longer in the shared database, and the changes saved in the report could not be sent. A copy of the report could not be kept: %@\n\nBefore you close the database, save the report in another folder from the application it is open in.", comment: "Report of a study that another computer deleted from the shared database; followed by the reason"), error.localizedDescription as NSString), copies: [])
        }
    }

    /// The browser leaves its database, after the last synchronization of the
    /// reports, to show `next`, whose reports and the others' go on being
    /// checked: what the editor saves later is archived in the study's own
    /// database. Without one, the application quits and every report is
    /// forgotten, with the databases they keep open; or the index of the
    /// database left is about to be made again, and only its reports are.
    func leaveDatabase(toShow next: DicomDatabase?) {
        guard next == nil else { return }
        let left = openReports.reports.filter { isQuitting || $0.database === browser.database }
        keepReportsNotArchived(left)
        openReports.forget(left)
    }

    /// The reports of the databases on a volume about to be unmounted are
    /// checked a last time and forgotten: an open index keeps the volume busy.
    func leaveVolume(atPath path: String) {
        let folder = path.hasSuffix("/") ? path : path + "/"
        let left = openReports.reports.filter { $0.database?.baseDirPath?.hasPrefix(folder) ?? false }
        left.forEach { synchronize($0) }
        openReports.forget(left)
    }

    private var isQuitting: Bool { isLeavingToQuit || IncomingImportGate.shared.isStopped }

    /// Before these reports are forgotten: a change of a shared one that could
    /// not be archived (no space for the SR, archiving turned off, a study
    /// without DICOM files) is only in the document, whose folder goes with the
    /// database: a copy is kept, and the user told.
    private func keepReportsNotArchived(_ leaving: [OpenReport]) {
        var copies: [String] = []
        var failures: [String] = []
        for open in leaving where open.isShared {
            do {
                if let copy = try keepChanges(of: open) { copies.append(copy) }
            } catch {
                NSLog("***** a report of a shared database that is not archived could not be copied: %@", error.localizedDescription as NSString)
                failures.append("\(open.file ?? "")\n\(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            // At once: the documents are there only until the database is left.
            _ = HorosAlertPanel.run(title: NSLocalizedString("Report", comment: ""),
                                    message: String(format: NSLocalizedString("Changes saved in reports of the shared database could not be sent, and copies of the reports could not be kept:\n\n%@\n\nThe reports are deleted once you close this message. Before that, save them in another folder from the application they are open in.", comment: "Reports of a shared database that is being closed; followed by the path of each report and the reason"), failures.joined(separator: "\n\n") as NSString),
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
        if !copies.isEmpty {
            tellRecovery(Self.recoveryMessage(copies), copies: copies)
        }
    }

    private static func recoveryMessage(_ copies: [String]) -> String {
        String(format: NSLocalizedString("Changes saved in reports of the shared database could not be sent. Copies of the reports were kept:\n\n%@", comment: "Reports of a shared database that is being closed; followed by the paths of the copies"), copies.joined(separator: "\n") as NSString)
    }

    /// At launch: says once which copies were made while the application last
    /// quit. They are forgotten once the user has answered, not before.
    func tellCopiesKeptWhileQuitting() {
        guard let copies = preferences[DatabasePreferences.recoveredReportsToTell], !copies.isEmpty else { return }
        // The application may have quit to move the folder of the default database, with the copies.
        let folder = ((DicomDatabase.defaultBaseDirPath() ?? "") as NSString).appendingPathComponent(RecoveredReport.folderName) as NSString
        let found = copies.map { copy in
            let moved = folder.appendingPathComponent((copy as NSString).lastPathComponent)
            return !FileManager.default.fileExists(atPath: copy) && FileManager.default.fileExists(atPath: moved) ? moved : copy
        }
        Self.showRecovery(Self.recoveryMessage(found), copies: found)
        let left = (preferences[DatabasePreferences.recoveredReportsToTell] ?? []).filter { !copies.contains($0) }
        preferences.set(left.isEmpty ? nil : left, for: DatabasePreferences.recoveredReportsToTell)
    }

    /// Copies the document of `open`, which lies in the temporary folder of its
    /// shared database, to the folder of the default database, when the editor
    /// saved in it something that is neither archived nor copied yet; the path
    /// of the copy, or nil when there was nothing to keep.
    private func keepChanges(of open: OpenReport) throws -> String? {
        guard let file = open.file, FileManager.default.fileExists(atPath: file) else { return nil }
        let document = Self.document(file, since: open.record)
        guard ReportSyncRules.isEdited(open.record, document: document),
              document.contents == nil || document.contents != open.recovered else { return nil }
        let folder = ((DicomDatabase.defaultBaseDirPath() ?? "") as NSString).appendingPathComponent(RecoveredReport.folderName)
        let copy = try RecoveredReport.keep(file, in: folder)
        openReports.recovered(document.contents, for: open.id)
        return copy
    }

    /// Says what became of reports that could not be sent, once whatever asked
    /// for the check is over: an update of the index is one. Quitting closes the
    /// gate of the imports first, or says that it lets the database go, and does
    /// not come back to the run loop for long enough: a copy that was kept is then
    /// told at the next launch, and changes that could not be kept are told at once.
    private func tellRecovery(_ message: String, copies: [String]) {
        let quitting = isQuitting
        switch RecoveredReport.telling(ofCopies: copies, whileQuitting: quitting) {
        case .atNextLaunch:
            NSLog("---- quitting: %@", message as NSString)
            preferences.set((preferences[DatabasePreferences.recoveredReportsToTell] ?? []) + copies, for: DatabasePreferences.recoveredReportsToTell)
        case .now where quitting:
            Self.showRecovery(message, copies: copies)
        case .now:
            onMainRunLoop { Self.showRecovery(message, copies: copies) }
        }
    }

    private static func showRecovery(_ message: String, copies: [String]) {
        let answer = HorosAlertPanel.run(title: NSLocalizedString("Report", comment: ""), message: message,
                                         defaultButton: NSLocalizedString("OK", comment: ""),
                                         alternateButton: copies.isEmpty ? nil : NSLocalizedString("Reveal In Finder", comment: ""), otherButton: nil)
        if !copies.isEmpty, answer == HorosAlertPanel.alternateResponse {
            NSWorkspace.shared.activateFileViewerSelecting(copies.map { URL(fileURLWithPath: $0) })
        }
    }

    /// Whether the document has the contents of the study's archived SR, which
    /// is extracted for the comparison and removed afterwards. Files can change
    /// without a new date, and document packages inside without changing the
    /// date of the package, so the contents are compared.
    private static func report(_ file: String?, matchesTheSROf study: DicomStudy) -> Bool {
        var contents: String?
        return report(file, matchesTheSROf: study, contents: &contents)
    }

    /// `contents` receives the digest of what the SR holds.
    private static func report(_ file: String?, matchesTheSROf study: DicomStudy, contents: inout String?) -> Bool {
        let srPath: String? = study.reportImage()?.completePathResolved()
        let extracted: String? = DicomDatabase.extractReportSR(srPath, contentDate: nil, error: nil)
        var same = false
        let raised = HorosObjCException.caught {
            same = HorosReportsHaveSameContents(file, extracted)
        }
        contents = extracted.flatMap { ReportContents.digest(ofPath: $0) }
        if let extracted, !extracted.isEmpty, !extracted.hasPrefix("http://"), !extracted.hasPrefix("https://") {
            try? FileManager.default.removeItem(atPath: extracted)
            HorosCleanReportExtractionParent(extracted)
        }
        if let raised { raised.raise() }
        return same
    }

    // MARK: Converting and deleting

    /// Writes the report of the study of the image window in front, or those of
    /// the selected studies, as DICOM PDFs into their database, indexed together
    /// once, and names the studies whose report could not be converted.
    func convertToDICOMPDF(sender: Any?) {
        var studies: [DicomStudy] = []
        var database = browser.database
        if let front = frontImageWindow(for: sender) {
            guard let study = front.study else { return }
            studies = [study]
            database = reportDatabase(of: study)
        } else {
            for object in browser.databaseSelection() ?? [] {
                if let study = Self.study(of: object), !studies.contains(study) {
                    studies.append(study)
                }
            }
        }

        var written: [String] = []
        var failures: [String] = []
        for study in studies {
            if let raised = HorosObjCException.caught({
                let fromItsSR = convertsItsSR(of: study)
                let filename: String? = database?.uniquePathForNewDataFile(withExtension: "dcm")
                StudyDocumentError.raisingForObjectiveC { try study.writeReportAsDicom(atPath: filename, fromItsSR: fromItsSR) }
                if let filename, FileManager.default.fileExists(atPath: filename) {
                    written.append(filename)
                }
            }) {
                NSLog("***** exception in %@: %@", "-[BrowserController convertReportToDICOMSR:]" as NSString, raised)
                _ = raised.printStackTrace()
                failures.append(String(format: "%@: %@", (study.name ?? "") as NSString, (raised.reason ?? raised.name.rawValue) as NSString))
            }
        }

        // Once, with what the loop wrote: indexing inside the loop reread every file already written.
        if !written.isEmpty, let database {
            DatabaseIngest.process.index(written, preset: .generated, in: database)
        }

        // A report that could not become a PDF is not silently left out.
        if !failures.isEmpty {
            reportError(failures.joined(separator: "\n"))
        }

        updateToolbarIconSoon()
    }

    /// Saves the report of the study the command acts on as a PDF file the user names.
    func exportReportAsPDF(sender: Any?) {
        guard let study = study(for: sender) else { return }
        if let raised = HorosObjCException.caught({
            let panel = NSSavePanel()
            panel.canSelectHiddenExtension = true
            panel.allowedContentTypes = [UTType(filenameExtension: "pdf")!]
            let name: String? = study.name
            panel.nameFieldStringValue = String(format: NSLocalizedString("%@-Report.pdf", comment: ""), (name ?? "(null)") as NSString)
            if panel.runModal() == .OK {
                let fromItsSR = convertsItsSR(of: study)
                StudyDocumentError.raisingForObjectiveC { try study.writeReportPDF(atPath: panel.url?.path, fromItsSR: fromItsSR) }
            }
        }) {
            NSLog("***** exception in %@: %@", "-[BrowserController convertReportToPDF:]" as NSString, raised)
            _ = raised.printStackTrace()
            // No PDF was written: say so, rather than leave the user with nothing and no reason.
            reportError(raised.reason ?? raised.name.rawValue)
        }
        updateToolbarIconSoon()
    }

    /// Deletes the report of the study the command acts on, after asking.
    func deleteReport(sender: Any?) {
        guard let study = study(for: sender) else { return }
        deleteReport(of: study)
    }

    /// What is asked before a report is deleted, for good: whose it is, and of
    /// which exam, since a patient can have several open.
    private static func deletionQuestion(of study: DicomStudy?) -> String {
        naming(study, in: NSLocalizedString("Are you sure you want to delete this report?\n\nPatient: %@\nStudy date: %@", comment: "Alert before a report is deleted; followed by the name of the patient and the date of the study"))
    }

    /// `format` with the name of the patient of `study` and the date of the study.
    private static func naming(_ study: DicomStudy?, in format: String) -> String {
        let name: String? = study?.name, date: Date? = study?.date
        return String(format: format, (name ?? "") as NSString, (date.flatMap { UserDefaults.dateTimeFormatter()?.string(from: $0) } ?? "") as NSString)
    }

    /// Deletes the report of `study`, after asking: the report plugin's, when it
    /// knows the report or the study has no other, or the document and its
    /// association, which the shared database the study is a row of is told to
    /// drop too, whatever the browser shows. A document that is the report of
    /// another study too stays for that study. The person is told of a report
    /// the plugin did not delete.
    func deleteReport(of study: DicomStudy?) {
        var pluginMissing = false
        if let raised = HorosObjCException.caught({
            let answer = HorosAlertPanel.runInformational(title: NSLocalizedString("Delete report", comment: ""),
                                                          message: Self.deletionQuestion(of: study),
                                                          defaultButton: NSLocalizedString("OK", comment: ""),
                                                          alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil)
            guard answer == HorosAlertPanel.defaultResponse else { return }
            if handler(ofReportOf: study) == .plugin {
                guard let plugin = selectedReportPlugin else {
                    reportError(NSLocalizedString("Report Plugin not available.", comment: ""))
                    pluginMissing = true
                    return
                }
                let filter = Self.filter(of: plugin)
                PluginManager.startProtectForCrash(withFilter: filter)
                let deleted = objcSendBool(filter, "deleteReportForStudy:", study)
                PluginManager.endProtectForCrash()
                if !deleted && isPluginReport(of: study) {
                    reportError(NSLocalizedString("The report plugin did not delete the report, which is still in the study.", comment: "After Delete Report, with a report plugin that refused"))
                }
            } else if let study, let attached = study.reportURL {
                openReports.forget(study)
                let database = reportDatabase(of: study)
                let reportURL = ReportFileUse.follow(attached, of: study, inDatabaseAt: database?.baseDirPath) ?? attached
                ReportFileUse.remove(reportURL, besides: study, in: study.managedObjectContext)
                if !(database?.isLocal() ?? false) {
                    (database as? RemoteDicomDatabase)?.object(study, setValue: nil, forKey: "reportURL")
                }
                study.reportURL = nil
                browser.horos_databaseOutline?.reloadData()
            }
            NotificationCenter.default.post(name: .OsirixDeletedReport, object: nil, userInfo: nil)
        }) {
            _N2LogExceptionImpl(raised, true, "-[BrowserController deleteReport:]")
        }
        if pluginMissing { return }
        updateToolbarIconSoon()
    }

    // MARK: Creating and opening

    /// Who opens and deletes the report of `study`: the report itself says it,
    /// and the preferences only for a new one (StudyReportHandler).
    private func handler(ofReportOf study: DicomStudy?) -> StudyReportHandler {
        StudyReportHandler.of(editor: reportsMode, hasDocument: hasDocument(study), isPluginReport: { isPluginReport(of: study) })
    }

    /// Whether the report plugin of the preferences knows a report of `study`:
    /// it gives it a date, which the list shows. The plugin may raise.
    private func isPluginReport(of study: DicomStudy?) -> Bool {
        guard let study, let plugin = selectedReportPlugin else { return false }
        var hasDate = false
        if let raised = HorosObjCException.caught({
            guard let filter = Self.filter(of: plugin) else { return }
            PluginManager.startProtectForCrash(withFilter: filter)
            hasDate = objcSendObject(filter, "reportDateForStudy:", study) != nil
            PluginManager.endProtectForCrash()
        }) {
            PluginManager.endProtectForCrash()
            _N2LogExceptionImpl(raised, true, "-[StudyReports isPluginReportOfStudy:]")
        }
        return hasDate
    }

    /// Whether `study` has a web address or a document that is there. That of a
    /// shared database is there once it was opened, and comes from its SR.
    private func hasDocument(_ study: DicomStudy?) -> Bool {
        guard let study, let report: String = study.reportURL, !report.isEmpty else { return false }
        if report.hasPrefix("http://") || report.hasPrefix("https://") { return true }
        let isThere = ReportAttachment.document(of: report, fileExists: FileManager.default.fileExists(atPath:)).map(FileManager.default.fileExists(atPath:)) ?? false
        return isThere || (!(reportDatabase(of: study)?.isLocal() ?? false) && study.reportImage() != nil)
    }

    /// Has the report plugin of the preferences make or open the report of `study`.
    private func createWithPlugin(_ study: DicomStudy?) {
        guard let plugin = selectedReportPlugin else {
            reportError(NSLocalizedString("Report Plugin not available.", comment: ""))
            return
        }
        if let raised = HorosObjCException.caught({
            NSLog("generate report with plugin")
            let filter = Self.filter(of: plugin)
            PluginManager.startProtectForCrash(withFilter: filter)
            _ = objcSendBool(filter, "createReportForStudy:", study)
            PluginManager.endProtectForCrash()
            NSLog("end generate report with plugin")
        }) {
            _N2LogExceptionImpl(raised, true, "-[BrowserController generateReport:]")
        }
    }

    /// Opens the report of the study the command acts on, or creates it.
    func generateReport(sender: Any?) {
        guard let study = study(for: sender) else {
            reportModeChanged()
            return
        }
        generateReport(of: study, sender: sender)
    }

    /// Opens the report of `study`, whatever application made it, or creates it:
    /// from the template `sender` names when it is an item of a templates menu,
    /// with the report plugin, or in the editor of the preferences, in the
    /// study's own database whatever the browser shows. A report the plugin
    /// knows is the plugin's to open. A web report opens in the web browser.
    func generateReport(of study: DicomStudy?, sender: Any?) {
        let mode = reportsMode
        let handler = handler(ofReportOf: study)
        let reportURL: String? = study?.reportURL
        if handler == .plugin {
            createWithPlugin(study)
        } else if let reportURL, reportURL.hasPrefix("http://") || reportURL.hasPrefix("https://") {
            if let url = URL(string: reportURL) {
                NSWorkspace.shared.open(url)
            }
        } else if let raised = HorosObjCException.caught({ openOrCreateReport(of: study, mode: mode, sender: sender) }) {
            _N2LogExceptionImpl(raised, true, "-[BrowserController generateReport:]")
        }

        reportModeChanged()
    }

    /// The toolbar item and the viewers follow a report opened or created.
    private func reportModeChanged() {
        updateToolbarIconSoon()
        NotificationCenter.default.post(name: .OsirixReportModeChanged, object: nil, userInfo: nil)
    }

    /// The reports the application opens itself, and those it makes (in every
    /// mode but the plugin's), in the database of the study's report.
    private func openOrCreateReport(of study: DicomStudy?, mode: Int, sender: Any?) {
        let database = reportDatabase(of: study)
        var localReportFile: String? = study?.reportURL
        var keepsDocument = false

        if let study, database?.isLocal() ?? false {
            localReportFile = ReportFileUse.follow(localReportFile, of: study, inDatabaseAt: database?.baseDirPath)
        } else {
            if let study, let opened = documentOpened(of: study) {
                keepsDocument = opened.keeps
                // The document opened before stays the study's, under whatever
                // name the other computer has the report now: the editor may
                // still have it open. A report of another kind has its own.
                if keepsDocument || localReportFile.map({ ($0 as NSString).pathExtension == (opened.file as NSString).pathExtension }) ?? false {
                    Self.associate(opened.file, with: study, in: database)
                    localReportFile = opened.file
                }
            }
            if !keepsDocument, let file = localReportFile, let reportSR = study?.reportImage() {
                refreshSharedReport(file, from: reportSR, of: database)
            }
        }

        // Is there a report? If yes, open it; if no, create a new one.
        if let file = localReportFile {
            if FileManager.default.fileExists(atPath: file) {
                // A Pages report in the Pages that fills, converts and takes
                // images; any other in the application the user opens it with.
                NSWorkspace.shared.openReport(atPath: file)
            } else {
                NSLog("***** reportURL contains a path, but file doesnt exist.")
                if let study, let database, database.isLocal(),
                   ReportAttachment.absence(of: file, isArchived: { study.hasArchivedReport }, fileExists: FileManager.default.fileExists(atPath:)) == .archived {
                    let answer = askAboutLostReport()
                    guard answer != HorosAlertPanel.alternateResponse else { return }
                    if answer == HorosAlertPanel.defaultResponse {
                        openRecoveredReport(of: study, in: database)
                        return
                    }
                    localReportFile = nil
                } else if HorosAlertPanel.runInformational(title: NSLocalizedString("Report", comment: ""),
                                                    message: NSLocalizedString("Report file is not found... Should I create a new one?", comment: ""),
                                                    defaultButton: NSLocalizedString("OK", comment: ""),
                                                    alternateButton: NSLocalizedString("Cancel", comment: ""),
                                                    otherButton: nil) == HorosAlertPanel.defaultResponse {
                    localReportFile = nil
                }
            }
        }

        var replaced: Set<String> = []
        if localReportFile == nil {
            if mode == StudyReportHandler.pluginEditor { return createWithPlugin(study) }
            // Only a new report needs the editor: one the study has opens in its own application.
            if mode == 0 && NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.Word") == nil {
                reportError(NSLocalizedString("Microsoft Word is required to open/generate '.doc' reports. You can change it to TextEdit in the Preferences.", comment: ""))
                return
            }
            let name: String? = study?.name
            NSLog("New report for: %@", (name ?? "(null)") as NSString)

            let report = Reports()
            // A template inside a folder of the templates menu is sent by its
            // own item, which holds its path. Any other menu item that asks for
            // a report holds none, and its title is not a template: the report
            // is then made from the first template of the list.
            if let item = sender as? NSMenuItem {
                if item.representedObject is String, let template = ReportTemplateMenu.templateName(for: item) {
                    report.setTemplateName(template)
                }
            } else if let senderClass = objcClassOf(sender), let popUpClass = objcClassOf(browser.horos_reportTemplatesListPopUpButton),
                      ObjectIdentifier(senderClass) == ObjectIdentifier(popUpClass) {
                report.setTemplateName(ReportTemplateMenu.templateName(for: sender))
            }

            let destination = !(database?.isLocal() ?? false)
                ? String(format: "%@/TEMP.noindex/", (database?.baseDirPath as NSString?) ?? ("(null)" as NSString))
                : String(format: "%@/", (database?.reportsDirPath() as NSString?) ?? ("(null)" as NSString))
            if mode == 0 {
                createWordReport(report, of: study, destination: destination, in: database)
            } else {
                replaced = [Self.archive(of: study)]
                report.createNewReport(study, destination: destination, type: Int32(mode))
                replaced.insert(Self.archive(of: study))
                localReportFile = study?.reportURL
            }
        }

        if !keepsDocument, let file = localReportFile, FileManager.default.fileExists(atPath: file), let study {
            // Verify against the SR on the next synchronization, even after
            // reopening a report whose last session failed to archive.
            openReports.watch(study, replacing: replaced)
        }
    }

    /// The file of a report is lost, and the study has a copy: a new report would
    /// take its place. Bringing it back is the first answer, a new report the last.
    private func askAboutLostReport() -> Int {
        HorosAlertPanel.runInformational(title: NSLocalizedString("Report", comment: ""),
                                         message: NSLocalizedString("The file of this report was not found, but the study has an archived copy of it. Do you want to recover the copy?\n\nA new report would replace it.", comment: "Report button: the document was moved or deleted outside the app, and its DICOM SR has a copy"),
                                         defaultButton: NSLocalizedString("Recover Copy", comment: "button: brings back the archived copy of a report"),
                                         alternateButton: NSLocalizedString("Cancel", comment: ""),
                                         otherButton: NSLocalizedString("New Report", comment: "button: makes a new report"))
    }

    private func openRecoveredReport(of study: DicomStudy, in database: DicomDatabase) {
        guard DatabaseReportConsistency(database: database).recoverReport(of: study), let report: String = study.reportURL else {
            reportError(NSLocalizedString("The archived copy of the report could not be recovered. It was left as it is.", comment: "Report button: the document could not be taken out of the DICOM SR of the study"))
            return
        }
        if report.hasPrefix("http://") || report.hasPrefix("https://") {
            if let url = URL(string: report) { NSWorkspace.shared.open(url) }
            return
        }
        NSWorkspace.shared.openReport(atPath: report)
        openReports.watch(study)
    }

    /// The document of a shared database's study that was opened before in the
    /// session, once what the editor saved in it is archived, and whether it
    /// stays as it is: its changes could not be archived, or the index was
    /// copied before the other computer took them, and the SR it names would
    /// bring back an older text.
    private func documentOpened(of study: DicomStudy) -> (file: String, keeps: Bool)? {
        guard let open = openReports.report(of: study), let file = open.file, FileManager.default.fileExists(atPath: file) else { return nil }
        synchronize(open)
        guard let record = openReports.report(of: study)?.record else { return nil }
        return (file, ReportSyncRules.keepsDocument(record, document: Self.document(file, since: record), archive: Self.archive(of: study)))
    }

    /// Before a report is converted: a document of a shared database that has
    /// what the SR of the index does not is the one to convert, under whatever
    /// name the other computer has the report now. True when the document
    /// opened here has nothing the SR lacks: the SR is the one to convert, since
    /// the other computer may have changed the report after it was opened.
    func convertsItsSR(of study: DicomStudy?) -> Bool {
        sharedDocument(of: study).map { !$0.keeps } ?? false
    }

    private func sharedDocument(of study: DicomStudy?) -> (file: String, keeps: Bool)? {
        guard let study, let database = reportDatabase(of: study), !database.isLocal(),
              let opened = documentOpened(of: study) else { return nil }
        if opened.keeps { Self.associate(opened.file, with: study, in: database) }
        return opened
    }

    /// What `convertsItsSR` says and does of every report open here, for a
    /// conversion that has the studies in another context or on another thread.
    /// `images` are those a burn window took: an update of a shared database
    /// since then gave their studies other rows, and the answer is given for
    /// the rows the window has too.
    func openedSharedReports(for images: [DicomImage] = []) -> OpenedSharedReports {
        var reports = OpenedSharedReports()
        let taken = Set(images.compactMap { $0.series?.study })
        for open in openReports.reports where open.isShared {
            guard let study = openReports.study(of: open), let document = sharedDocument(of: study) else { continue }
            for row in [study.objectID] + taken.filter({ openReports.report(of: $0)?.id == open.id }).map(\.objectID) {
                if document.keeps {
                    reports.editedDocuments[row] = document.file
                } else {
                    reports.rowsConvertingTheirSR.insert(row)
                }
            }
        }
        return reports
    }

    /// The rows of the studies whose SR is the one to convert.
    func rowsConvertingTheirSR() -> Set<NSManagedObjectID> { openedSharedReports().rowsConvertingTheirSR }

    /// Makes `file` the report of `study` in this copy of the index, without
    /// archiving it as the setter of the report does.
    nonisolated fileprivate static func associate(_ file: String, with study: DicomStudy, in database: DicomDatabase?) {
        guard study.reportURL != file else { return }
        study.willChangeValue(forKey: "reportURL")
        study.setPrimitiveValue(ReportAttachment.storedPath(file, inDatabaseAt: database?.baseDirPath), forKey: "reportURL")
        study.didChangeValue(forKey: "reportURL")
    }

    /// A shared database's report: the local copy is replaced by the one its
    /// SR holds, and kept when that cannot be read.
    private func refreshSharedReport(_ file: String, from reportSR: DicomImage, of database: DicomDatabase?) {
        let source: String?
        if reportSR.inDatabaseFolder()?.boolValue ?? false {
            source = (database as? RemoteDicomDatabase)?.refreshCacheData(for: reportSR)
        } else {
            source = reportSR.completePathResolved()
        }
        let reportPath: String? = source != nil ? DicomDatabase.extractReportSR(source, contentDate: reportSR.date) : nil

        guard let reportPath else {
            HorosAlertPanel.run(title: NSLocalizedString("Report refresh", comment: ""),
                                message: NSLocalizedString("The report could not be refreshed from the remote database. Any existing local copy has been kept.", comment: ""),
                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }
        if reportPath.utf16.count > 8 && (reportPath.hasPrefix("http://") || reportPath.hasPrefix("https://")) {
            NSLog("**** generateReport: We should not be here....")
            return
        }
        var replacementError: NSError?
        if !HorosReplaceReportFile(reportPath, file, &replacementError) {
            NSLog("Report refresh failed; the previous report was preserved: %@", (replacementError?.localizedDescription as NSString?) ?? ("(null)" as NSString))
            HorosAlertPanel.run(title: NSLocalizedString("Report refresh", comment: ""),
                                message: NSLocalizedString("The report could not be updated. The existing local copy has been preserved.", comment: ""),
                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
        try? FileManager.default.removeItem(atPath: reportPath)
        HorosCleanReportExtractionParent(reportPath)
    }

    /// A Word report is made once macOS lets the application drive Word, which
    /// it may ask the user first.
    private func createWordReport(_ report: Reports, of study: DicomStudy?, destination: String, in database: DicomDatabase?) {
        let previousURL: String? = study?.reportURL
        WordReportAutomation.requestConsent { error in
            if let raised = HorosObjCException.caught({
                if let error {
                    HorosAlertPanel.runCritical(title: NSLocalizedString("Microsoft Word", comment: ""), message: error.localizedDescription,
                                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                    return
                }
                // The user can delete the study, or associate another report,
                // while the system asks: cancel stale work. The report goes
                // into the study's own database, whichever the browser shows
                // by then.
                if self.reportDatabase(of: study) !== database || (study?.isDeleted ?? false) || study?.managedObjectContext == nil { return }
                let currentURL: String? = study?.reportURL
                if currentURL != previousURL { return }
                let archive = Self.archive(of: study)
                if report.createNewReport(study, destination: destination, type: 0) {
                    let created: String? = study?.reportURL
                    if let created, FileManager.default.fileExists(atPath: created), let study {
                        self.openReports.watch(study, replacing: [archive, Self.archive(of: study)])
                    }
                    self.updateToolbarIcon()
                    NotificationCenter.default.post(name: .OsirixReportModeChanged, object: nil)
                }
            }) {
                _N2LogExceptionImpl(raised, true, "-[BrowserController generateReport:]_block_invoke")
            }
        }
    }

    // MARK: Attaching a document and inserting images

    /// Copies the document into the reports folder under a new name and makes
    /// it the report of the study with this UID. The previous document stays
    /// on disk; if the database cannot be saved, the study keeps its previous
    /// report and the copy is removed.
    func attachReport(atPath path: String?, toStudyWithUID uid: String?) throws {
        try Self.attach(path, toStudyWithUID: uid, in: browser.database)
    }

    /// The same in any writable local database, on the thread of the caller.
    /// `path` may also be the web address of a report. An import (`importing`)
    /// brings a locked study with the report it had, and leaves no other document
    /// of the study in the reports folder; a user who attaches one is told that
    /// the previous one stays there.
    nonisolated static func attach(_ path: String?, toStudyWithUID uid: String?, in database: DicomDatabase?, importing: Bool = false) throws {
        guard let database, database.isLocal(), !database.isReadOnly, let path, !path.isEmpty, let uid, !uid.isEmpty,
              let context = database.managedObjectContext else {
            throw NSError(domain: "HorosReportImport", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("Choose a report and a study in a writable local database.", comment: "")])
        }
        var failure: Error?
        var saved = false
        N2ManagedObjectContextPerformAndWait(context) {
            var destination: String?
            var previous: String?
            var study: DicomStudy?
            var associated = false
            let raised = HorosObjCException.caught({
                let request = NSFetchRequest<DicomStudy>(entityName: "Study")
                request.predicate = NSPredicate(format: "studyInstanceUID == %@", uid)
                let studies: [DicomStudy]
                do {
                    studies = try context.fetch(request)
                } catch {
                    failure = error
                    return
                }
                guard studies.count == 1, let found = studies.first, found.lockedStudy?.boolValue != true || importing else {
                    failure = NSError(domain: "HorosReportImport", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("The study is missing, ambiguous, or locked. Select one unlocked study.", comment: "")])
                    return
                }
                study = found
                previous = found.reportURL
                var target = path
                if !path.hasPrefix("http://"), !path.hasPrefix("https://") {
                    // A new name preserves the old document even if saving fails.
                    var name = "Attached-" + UUID().uuidString
                    let pathExtension = (path as NSString).pathExtension
                    if !pathExtension.isEmpty {
                        name = (name as NSString).appendingPathExtension(pathExtension) ?? name
                    }
                    target = ((database.reportsDirPath() ?? "") as NSString).appendingPathComponent(name)
                    destination = target
                    var replaceError: NSError?
                    guard HorosReplaceReportFile(path, target, &replaceError) else {
                        failure = replaceError
                        return
                    }
                }
                do {
                    try takeLinkedArchive(of: found, into: database)
                } catch {
                    failure = error
                    return
                }
                found.reportURL = target
                associated = true
                do {
                    try context.save()
                    saved = true
                } catch {
                    failure = error
                    return
                }
                if importing { DatabaseReportConsistency(database: database).retireReport(previous, replacedIn: found) }
            })
            if raised != nil {
                failure = NSError(domain: "HorosReportImport", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("The report could not be attached. The previous report has been kept.", comment: "")])
            }
            if !saved {
                if associated { study?.reportURL = previous }
                if let destination { try? FileManager.default.removeItem(atPath: destination) }
            }
        }
        if !saved {
            throw failure ?? NSError(domain: "HorosReportImport", code: 3,
                                     userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("The report could not be attached. The previous report has been kept.", comment: "")])
        }
    }

    /// Copies the report SR of `study` into the data folder when it is only
    /// linked where it was. The study's next report is archived over its SR,
    /// and a linked file belongs to the folder or the application it is in.
    /// Answers whether it was copied.
    @discardableResult
    nonisolated static func takeLinkedArchive(of study: DicomStudy, into database: DicomDatabase) throws -> Bool {
        guard let archive: DicomImage = study.reportImage(), archive.inDatabaseFolder()?.boolValue != true,
              let linked: String = archive.completePath(), FileManager.default.fileExists(atPath: linked) else { return false }
        guard let copy: String = database.uniquePathForNewDataFile(withExtension: "dcm") else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.copyItem(atPath: linked, toPath: copy)
        archive.setInDatabaseFolder(true)
        archive.setPath((copy as NSString).lastPathComponent)
        archive.series?.mountedVolume = false
        // Saved now: the SR is indexed again through another context.
        try study.managedObjectContext?.save()
        return true
    }

    /// The study selected alone in the list, local and not locked.
    private func singleUnlockedLocalStudy() -> DicomStudy? {
        guard let database = browser.database, database.isLocal(), !database.isReadOnly,
              let outline = browser.horos_databaseOutline, outline.selectedRowIndexes.count == 1,
              let row = outline.selectedRowIndexes.first, let item = outline.item(atRow: row) else { return nil }
        if isDistantRow(item) { return nil }
        guard let study = Self.study(of: item), study.lockedStudy?.boolValue != true else { return nil }
        return study
    }

    /// Whether a document can be put in `study`: of a local database that can
    /// be written, and not locked.
    private func isUnlockedAndLocal(_ study: DicomStudy) -> Bool {
        guard let database = reportDatabase(of: study) else { return false }
        return database.isLocal() && !database.isReadOnly && study.lockedStudy?.boolValue != true
    }

    /// The study a document or images go into: that of the image window in
    /// front, or the one selected alone in the list, when it takes them.
    private func unlockedLocalStudy(for sender: Any?) -> DicomStudy? {
        guard let front = frontImageWindow(for: sender) else { return singleUnlockedLocalStudy() }
        return front.study.flatMap { isUnlockedAndLocal($0) ? $0 : nil }
    }

    /// Copies a chosen document into the study the command acts on, as its report.
    func attachExistingReport(sender: Any?) {
        guard let study = unlockedLocalStudy(for: sender) else { return }
        let uid: String? = study.studyInstanceUID
        let panel = NSOpenPanel()
        panel.title = NSLocalizedString("Attach existing report", comment: "")
        panel.prompt = NSLocalizedString("Attach", comment: "")
        // The study can be that of the window in front, and not the one selected in the list.
        panel.message = Self.naming(study, in: NSLocalizedString("Choose a report to copy into this study. The original file will be kept.\n\nPatient: %@\nStudy date: %@", comment: "Panel that chooses the file of a report; followed by the name of the patient and the date of the study that receives it"))
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "pdf")!, UTType(filenameExtension: "rtf")!, UTType(filenameExtension: "rtfd")!, UTType(filenameExtension: "doc")!, UTType(filenameExtension: "docx")!, UTType(filenameExtension: "pages")!, UTType(filenameExtension: "odt")!, UTType(filenameExtension: "txt")!]
        guard panel.runModal() == .OK else { return }
        let current: String? = study.reportURL
        if !(current ?? "").isEmpty,
           HorosAlertPanel.runInformational(title: NSLocalizedString("Replace report association", comment: ""),
                                            message: NSLocalizedString("Attach this document instead of the current report? The previous document will be kept on disk.", comment: ""),
                                            defaultButton: NSLocalizedString("Attach", comment: ""),
                                            alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil) != HorosAlertPanel.defaultResponse {
            return
        }
        do {
            try Self.attach(panel.url?.path, toStudyWithUID: uid, in: reportDatabase(of: study))
        } catch {
            let message = (error as NSError).localizedDescription
            _ = HorosAlertPanel.run(title: NSLocalizedString("Report attachment failed", comment: ""),
                                    message: message.isEmpty ? NSLocalizedString("The report could not be attached.", comment: "") : message,
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }
        openReports.watch(study)
        browser.horos_databaseOutline?.reloadData()
        updateToolbarIcon()
    }

    private func imageInsertionAlert(_ message: String) {
        _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Report", comment: ""), message: message,
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    /// Inserts the image of the front viewer on this study, or the selected
    /// thumbnails, into the study's Pages or Word report. For the study of the
    /// image window in front, the image is that of its viewer.
    func insertSelectedImages(sender: Any?) {
        guard let study = unlockedLocalStudy(for: sender) else { return }
        let report: String? = study.reportURL
        guard let report, !report.isEmpty, FileManager.default.fileExists(atPath: report) else {
            imageInsertionAlert(NSLocalizedString("Choose a Pages or Word report before inserting images. Open or attach a report first. No document has been changed.", comment: ""))
            return
        }
        guard ReportImageInsertion.kind(ofReportPath: report) != .unsupported else {
            imageInsertionAlert(NSLocalizedString("Images can be inserted into a Pages or Word report. This report is a different format. No document has been changed.", comment: ""))
            return
        }
        let directory = ExportWorkspace.figures.location()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            imageInsertionAlert(error.localizedDescription)
            return
        }
        defer { try? FileManager.default.removeItem(at: directory) }
        let rendered = renderedJPEGPaths(for: study, front: frontImageWindow(for: sender), in: directory.path)
        guard !rendered.paths.isEmpty else {
            imageInsertionAlert(rendered.unreadable > 0
                ? NSLocalizedString("The selected images could not be read. No document has been changed.", comment: "Images selected to be inserted in a report, none of which has a readable file")
                : NSLocalizedString("Select one or more images to insert into the report. No document has been changed.", comment: ""))
            return
        }
        if rendered.beyondLimit > 0 {
            let selected = rendered.paths.count + rendered.unreadable + rendered.beyondLimit
            guard HorosAlertPanel.runInformational(title: NSLocalizedString("Report", comment: ""),
                                                   message: String(format: NSLocalizedString("Only %1$ld of the %2$ld selected images will be inserted, the first ones: a report takes no more at a time.", comment: "Before images are inserted in a report; the number that will be inserted, then the number selected"), rendered.paths.count, selected),
                                                   defaultButton: NSLocalizedString("Insert", comment: "button: inserts the images in the report"),
                                                   alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil) == HorosAlertPanel.defaultResponse else { return }
        }
        guard ReportImageInsertion.insert(reportPath: report, sources: rendered.paths) else {
            let message = ReportImageInsertion.lastErrorMessage()
            imageInsertionAlert(message.isEmpty ? NSLocalizedString("The selected images could not be inserted. The original report and the source images have been preserved.", comment: "") : message)
            return
        }
        // The copy the exam leaves with gets the images now, as nobody may open
        // the report before it does. The next activations check it again, for
        // an archive that failed.
        study.archiveReportAsDICOMSR()
        openReports.watch(study)
        if rendered.unreadable > 0 {
            imageInsertionAlert(String(format: NSLocalizedString("Selected images that could not be read, and were not inserted in the report: %ld.", comment: "After images were inserted in a report; the number of those left out"), rendered.unreadable))
        }
    }

    /// JPEGs of the images to insert, in a new temporary folder: the front
    /// viewer's image when it shows this study, else the selected thumbnails,
    /// sixteen at most: a thumbnail of a series is all its images, hundreds of
    /// them. With them, how many of the selected images were left out: those
    /// whose file could not be read, and those beyond the sixteen. The
    /// thumbnails are of the study selected in the list: never for the study
    /// of `front`, which can be another patient's.
    private func renderedJPEGPaths(for study: DicomStudy, front: FrontImageWindow?, in directory: String) -> (paths: [String], unreadable: Int, beyondLimit: Int) {
        var paths: [String] = []
        let viewer = front.map { $0.viewer } ?? ViewerController.frontMostDisplayed2DViewer()
        let viewerUID: String? = viewer?.currentStudy()?.studyInstanceUID
        let studyUID: String? = study.studyInstanceUID
        if let viewer, let viewerUID, !viewerUID.isEmpty, let studyUID, !studyUID.isEmpty, BrowserObjC.literallyEqual(viewerUID, studyUID) {
            let path = (directory as NSString).appendingPathComponent("0001.jpg")
            if let image = viewer.imageView()?.nsimage(false), ReportImageInsertion.writeJPEG(image, to: path) {
                paths.append(path)
            }
            return (paths, 0, 0)
        }
        if front != nil { return (paths, 0, 0) }
        // The browser fills the list of the selected images it is handed.
        let objects = NSMutableArray()
        _ = browser.files(forDatabaseMatrixSelection: objects, onlyImages: true)
        let images = objects.compactMap { $0 as? DicomImage }
        var unreadable = 0
        for image in images {
            if paths.count == 16 { break }
            let path = (directory as NSString).appendingPathComponent(String(format: "%04ld.jpg", paths.count + 1))
            if let picture = image.imageWithPixels(), ReportImageInsertion.writeJPEG(picture, to: path) {
                paths.append(path)
            } else {
                unreadable += 1
            }
        }
        return (paths, unreadable, images.count - paths.count - unreadable)
    }

    // MARK: The toolbar item

    /// The icon of the editor the preferences choose, recording which it is.
    private func modeIcon() -> NSImage? {
        var iconName = "Report.icns"
        switch reportsMode {
        case 0:
            // Microsoft Word
            iconName = "ReportWord.icns"
            toolbarItemType = 0
        case 1:
            // TextEdit (RTF)
            iconName = "ReportRTF.icns"
            toolbarItemType = 1
        case 2:
            // Pages
            iconName = "ReportPages.icns"
            toolbarItemType = 2
        default:
            // A report plugin, or OpenOffice / LibreOffice (5), whose icon is the default.
            toolbarItemType = 3
        }
        return NSImage.toolbarImageNamed(iconName)
    }

    /// Rebuilds the report toolbar item when what it shows changed.
    func updateToolbarIcon() {
        let previousType = toolbarItemType

        setToolbarIcon(for: nil)

        if toolbarItemType != previousType {
            let toolbar = browser.horos_toolbar
            let items = toolbar?.items ?? []

            AppController.checkForPreferencesUpdate(false)
            for (index, item) in items.enumerated() where item.itemIdentifier.rawValue == Self.toolbarItemIdentifier {
                toolbar?.removeItem(at: index)
                toolbar?.insertItem(withItemIdentifier: NSToolbarItem.Identifier(Self.toolbarItemIdentifier), at: index)
            }
            AppController.checkForPreferencesUpdate(true)
        }
    }

    /// What the report toolbar item shows for the selected study: the templates
    /// menu when the study has no report and the editor has more than one
    /// template, else the icon of the study's report or of the editor. `item`
    /// is nil when only the kind of item is wanted.
    func setToolbarIcon(for item: NSToolbarItem?) {
        if let raised = HorosObjCException.caught({
            let mode = reportsMode
            let templates: Int
            switch mode {
            case 5:
                templates = Reports.openDocumentTemplatesList()?.count ?? 0
            case 2:
                templates = Reports.pagesTemplatesList()?.count ?? 0
            case 0:
                templates = Reports.wordTemplatesList()?.count ?? 0
            default:
                templates = 0
            }

            let study = Self.study(of: firstSelectedItem)
            let reportURL: String? = study?.reportURL

            if reportURL == nil && templates > 1 {
                let imageView = browser.horos_reportTemplatesImageView
                switch mode {
                case 5:
                    imageView?.image = NSImage.toolbarImageNamed("Report.icns")
                case 2:
                    imageView?.image = NSImage(named: "ReportPages")
                case 0:
                    imageView?.image = NSImage(named: "ReportWord")
                default:
                    break
                }

                let templatesView = browser.horos_reportTemplatesView
                item?.view = templatesView
                let size = ToolbarPolicy.designedSize(of: templatesView)
                ToolbarPolicy.constrainView(of: item, minimum: size, maximum: size)

                toolbarItemType = -1
            } else {
                var icon: NSImage?

                if let reportURL {
                    if reportURL.hasPrefix("http://") || reportURL.hasPrefix("https://") {
                        icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: "download") ?? .data) // Safari document
                    } else if FileManager.default.fileExists(atPath: reportURL) {
                        icon = NSWorkspace.shared.icon(forFile: reportURL)
                    }
                    if icon != nil {
                        // To force the update.
                        toolbarItemType = Int(Date.timeIntervalSinceReferenceDate)
                    }
                }

                if icon == nil {
                    // Also when item is nil: it records the kind of item (updateToolbarIcon).
                    icon = modeIcon()
                }

                if let current = icon {
                    let iconSize = current.size
                    if iconSize.width > 32 || iconSize.height > 32 {
                        icon = current.copy() as? NSImage
                        icon?.size = NSMakeSize(32, 32)
                    }
                }
                item?.image = icon
            }
        }) {
            _N2LogExceptionImpl(raised, true, "-[BrowserController setToolbarReportIconForItem:]")
        }
    }

    /// Fills the templates menu of the report toolbar item as it opens:
    /// folders of the templates folder are submenus, and each template creates
    /// the selected study's report from it.
    func templatesWillPopUp(_ notification: Notification?) {
        guard let popUp = browser.horos_reportTemplatesListPopUpButton,
              (notification?.object as AnyObject?)?.isEqual(popUp) == true else { return }
        popUp.removeAllItems()
        popUp.addItem(withTitle: "")

        // OpenDocument templates sit in the database folder itself, which has
        // no folder of templates to show.
        var templates: [String] = []
        var folder: String?
        switch reportsMode {
        case 5:
            templates = (Reports.openDocumentTemplatesList() as? [String]) ?? []
        case 2:
            templates = (Reports.pagesTemplatesList() as? [String]) ?? []
            folder = Reports.databasePagesTemplatesDirPath()
        case 0:
            templates = (Reports.wordTemplatesList() as? [String]) ?? []
            folder = Reports.resolvedDatabaseWordTemplatesDirPath()
        default:
            break
        }
        if let menu = popUp.menu {
            ReportTemplateMenu.populate(menu, templates: templates, folder: folder, target: browser,
                                        action: #selector(BrowserController.generateReport(_:)))
        }

        popUp.action = #selector(BrowserController.generateReport(_:))
    }
}
