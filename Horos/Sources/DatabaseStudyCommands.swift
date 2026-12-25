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
import IsiXDICOMFile
import UniformTypeIdentifiers

// The target of main menu items on the study selected in the database
// window, an object of MainMenu.xib made with -init and kept, like the nib's
// other top-level objects, for the life of the process; the list's contextual
// menu targets `shared`, since a menu item does not keep its target.
// File > Import > Import Images and PDFs into Selected Study… converts the
// JPEG, PNG, TIFF, HEIC and PDF files chosen in an open panel into new series
// of the selected study (StudyFileImporter). It is enabled only when one row of
// the list is selected and its study can take files: a local database that
// is not read-only, a study neither distant nor locked.
// File > Import > Import Images and PDFs as New Study…, made in code right
// after it (the nib's item stays as it is in every language), asks in a sheet
// for the patient and study the files make (StudyFileImport.NewStudy), then
// for the files: they become a new patient and study of the database shown,
// selected in the list once indexed. It needs no selection, only a local
// database that is not read-only.
// File > Import > Import Studies from Horos or OsiriX… brings the studies of
// an earlier application's data folder (LegacyStudiesImport); it is enabled
// when the database shown is local and can be written.

/// The main menu's commands on the study selected in the database window.
@MainActor @objc(IsiXDatabaseStudyCommands)
final class DatabaseStudyCommands: NSObject, NSMenuItemValidation {

    /// The target of the list's contextual menu item. The object holds no
    /// state, so it serves as well as the nib's.
    static let shared = DatabaseStudyCommands()

    private var browser: BrowserController? { BrowserDatabaseSource.process.processGraph.currentBrowser }

    /// File > Import > Import Images and PDFs into Selected Study…: an open
    /// panel of JPEG, PNG, TIFF, HEIC and PDF files, which go into the selected
    /// study.
    @IBAction @objc(importImagesAndPDFsIntoSelectedStudy:)
    func importImagesAndPDFsIntoSelectedStudy(_ sender: Any?) {
        guard let browser, let study = StudyFileImporter.selectedStudy(in: browser) else {
            NSSound.beep()
            return
        }
        guard let paths = Self.chooseFiles() else { return }
        StudyFileImporter.convert(paths, into: study, browser: browser)
    }

    /// The open panel of the JPEG, PNG, TIFF, HEIC and PDF files to import; nil
    /// when none was chosen.
    private static func chooseFiles() -> [String]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = StudyFileImport.acceptedTypes
        panel.prompt = NSLocalizedString("Import", comment: "")
        panel.message = NSLocalizedString("Import Images and PDFs", comment: "")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return nil }
        return panel.urls.map(\.path)
    }

    /// File > Import > Import Images and PDFs as New Study…: a sheet for the
    /// patient and the study, then the open panel of the files, which become
    /// that new study of the database shown, selected in the list.
    @IBAction @objc(importImagesAndPDFsAsNewStudy:)
    func importImagesAndPDFsAsNewStudy(_ sender: Any?) {
        guard let browser, Self.takesNewStudies(browser.database) else {
            NSSound.beep()
            return
        }
        NewStudySheet().begin(for: browser.window) { typed in
            // The database shown may have changed while the sheet was open.
            guard let typed, let database = browser.database, Self.takesNewStudies(database),
                  let paths = Self.chooseFiles() else { return }
            Self.importFiles(paths, asNewStudy: typed, into: database, selectingIn: browser)
        }
    }

    /// What the command does without its sheet, its panel and its alert, for
    /// scripts and checks: converts `paths` into a new study of the database
    /// shown, of the patient and study given, selects it and answers how many
    /// objects were indexed, -1 when the database takes no new study or the
    /// name or the ID is missing.
    @objc(importFilesAtPaths:asNewStudyOfPatient:patientID:studyDescription:)
    func importFiles(atPaths paths: [String], asNewStudyOfPatient patientName: String, patientID: String,
                     studyDescription: String) -> Int {
        guard let browser, let database = browser.database, Self.takesNewStudies(database) else { return -1 }
        let typed = StudyFileImport.NewStudy(patientName: patientName, patientID: patientID, studyDate: Date(),
                                             studyDescription: studyDescription)
        return Self.importFiles(paths, asNewStudy: typed, into: database, selectingIn: browser)?.indexedCount ?? -1
    }

    @discardableResult
    private static func importFiles(_ paths: [String], asNewStudy typed: StudyFileImport.NewStudy, into database: DicomDatabase,
                                    selectingIn browser: BrowserController) -> StudyFileImporter.Outcome? {
        guard let outcome = StudyFileImporter.convert(paths, intoNewStudy: typed, database: database) else {
            NSSound.beep()
            return nil
        }
        if let first = outcome.firstIndexed {
            browser.selectStudy(withObjectID: first)
        }
        return outcome
    }

    /// Whether a new study can be made in `database`: a local database that
    /// is not read-only.
    private static func takesNewStudies(_ database: DicomDatabase?) -> Bool {
        guard let database else { return false }
        return database.isLocal() && !database.isReadOnly
    }

    /// What the command does without its panel and its alert, for scripts
    /// and checks: converts `paths` into the study selected in the database
    /// window and answers how many objects were indexed, -1 when no study
    /// can take them.
    @objc(importFilesAtPathsIntoSelectedStudy:)
    func importFilesIntoSelectedStudy(_ paths: [String]) -> Int {
        guard let browser, let study = StudyFileImporter.selectedStudy(in: browser), let database = browser.database else {
            return -1
        }
        return StudyFileImporter(study: study, database: database).convert(paths).indexedCount
    }

    /// File > Import > Import Studies from Horos or OsiriX…: the studies of
    /// an earlier application's data folder come into the database shown
    /// (LegacyStudiesImport).
    @IBAction @objc(importStudiesFromEarlierApplication:)
    func importStudiesFromEarlierApplication(_ sender: Any?) {
        guard let browser else {
            NSSound.beep()
            return
        }
        LegacyStudiesImport.shared.run(in: browser)
    }

    /// The same without its dialog, for scripts and checks: the number of
    /// files handed to the import, -1 when nothing can be imported.
    @objc(importStudiesFromFolderAtPath:copying:)
    func importStudies(fromFolderAtPath path: String, copying: Bool) -> Int {
        guard let browser else { return -1 }
        return LegacyStudiesImport.shared.importFolder(atPath: path, copying: copying, into: browser)
    }

    /// The items of the list's contextual menu that the browser does not
    /// answer, aimed at `shared`, which validates them; the menu hides them
    /// when they do not apply.
    static func addContextualItems(to menu: NSMenu) {
        let item = NSMenuItem(title: NSLocalizedString("Import Images and PDFs into Selected Study…", comment: ""),
                              action: #selector(importImagesAndPDFsIntoSelectedStudy(_:)), keyEquivalent: "")
        item.target = shared
        menu.addItem(item)
        let newStudy = newStudyItem()
        newStudy.target = shared
        menu.addItem(newStudy)
    }

    /// An item of Import Images and PDFs as New Study….
    private static func newStudyItem() -> NSMenuItem {
        NSMenuItem(title: NSLocalizedString("Import Images and PDFs as New Study…",
                                            comment: "File > Import and the study list's contextual menu: images and PDFs become a new patient and study, typed in a sheet"),
                   action: #selector(importImagesAndPDFsAsNewStudy(_:)), keyEquivalent: "")
    }

    /// Adds File > Import > Import Images and PDFs as New Study… right after
    /// Import Images and PDFs into Selected Study…, sent to the same object,
    /// once.
    static func installMenuItem() {
        var owner: NSMenu?
        if ViewerROIInterchange.findItem(NSApp.mainMenu, #selector(importImagesAndPDFsAsNewStudy(_:)), &owner) != nil { return }
        guard let anchor = ViewerROIInterchange.findItem(NSApp.mainMenu, #selector(importImagesAndPDFsIntoSelectedStudy(_:)), &owner),
              let owner else {
            NSLog("Import Images and PDFs as New Study: its place in File > Import was not found; the item is not installed")
            return
        }
        let item = newStudyItem()
        item.target = anchor.target ?? shared
        owner.insertItem(item, at: owner.index(of: anchor) + 1)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(importImagesAndPDFsIntoSelectedStudy(_:)):
            return browser.flatMap { StudyFileImporter.selectedStudy(in: $0) } != nil
        case #selector(importImagesAndPDFsAsNewStudy(_:)):
            return Self.takesNewStudies(browser?.database)
        case #selector(importStudiesFromEarlierApplication(_:)):
            return LegacyStudiesImport.canImport(into: browser)
        default:
            return true
        }
    }
}

/// The sheet of File > Import > Import Images and PDFs as New Study…: the
/// patient's name and ID, which a new study needs, the study's date (today
/// unless changed) and its description. Continue stays dimmed until the name
/// and the ID are typed.
@MainActor
private final class NewStudySheet: NSObject, NSTextFieldDelegate {
    private let alert = NSAlert()
    private let patientName = NSTextField(string: "")
    private let patientID = NSTextField(string: "")
    private let studyDate = NSDatePicker()
    private let studyDescription = NSTextField(string: "")

    override init() {
        super.init()
        alert.messageText = NSLocalizedString("Import Images and PDFs", comment: "")
        alert.informativeText = NSLocalizedString("The images and PDFs you choose next become a new study of this patient. The patient name and ID are required.",
                                                  comment: "The sheet of Import Images and PDFs as New Study…, above its fields: patient name, patient ID, study date, study description")
        alert.addButton(withTitle: NSLocalizedString("Continue", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))

        studyDate.datePickerStyle = .textFieldAndStepper
        studyDate.datePickerElements = .yearMonthDay
        studyDate.dateValue = Date()
        for field in [patientName, patientID, studyDescription] {
            field.delegate = self
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
        }
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: NSLocalizedString("Patient Name", comment: "")), patientName],
            [NSTextField(labelWithString: NSLocalizedString("Patient ID", comment: "")), patientID],
            [NSTextField(labelWithString: NSLocalizedString("Study Date", comment: "")), studyDate],
            [NSTextField(labelWithString: NSLocalizedString("Study Description", comment: "")), studyDescription],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).width = 260
        grid.cell(for: studyDate)?.xPlacement = .leading
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)
        alert.accessoryView = grid
        updateContinue()
    }

    /// What was typed.
    var typed: StudyFileImport.NewStudy {
        StudyFileImport.NewStudy(patientName: patientName.stringValue, patientID: patientID.stringValue,
                                 studyDate: studyDate.dateValue, studyDescription: studyDescription.stringValue)
    }

    /// Shows the sheet on `window` (a modal alert without one); `then` gets
    /// what was typed, or nil when the sheet was cancelled.
    func begin(for window: NSWindow?, then: @escaping @MainActor (StudyFileImport.NewStudy?) -> Void) {
        alert.layout()
        alert.window.initialFirstResponder = patientName
        let finish: @MainActor (NSApplication.ModalResponse) -> Void = { [self] response in
            then(response == .alertFirstButtonReturn && typed.isComplete ? typed : nil)
        }
        guard let window else {
            finish(alert.runModal())
            return
        }
        alert.beginSheetModal(for: window) { response in finish(response) }
    }

    func controlTextDidChange(_ notification: Notification) {
        updateContinue()
    }

    private func updateContinue() {
        alert.buttons.first?.isEnabled = typed.isComplete
    }
}
