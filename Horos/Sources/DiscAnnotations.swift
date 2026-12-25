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
import IsiXDatabase
import IsiXPreferences

/// The ROIs and key images made on a disc that is only being browsed.
///
/// Its studies are read from the disc, through an index in a temporary folder
/// that is deleted once the disc is ejected or the application quits. What is
/// drawn or marked goes there too, and shows again when the series is opened
/// again, as if it were saved. The first one is answered with a notice beside
/// the viewer, which offers to copy the study; ejecting the disc from the
/// Sources list, or quitting, asks about those that were not copied.
///
/// They are found in the index at each save of it, whoever made them, and not
/// where each of them is made. A disc with a database of its own, or a
/// database that opened read-only, is no such disc: what the list scanned is
/// (MountedDatabaseNodeIdentifier.scannedDatabase). The rules are
/// IsiXDatabase's DiscAnnotationLedger. One for the Sources list.
@MainActor final class DiscAnnotations: NSObject {
    /// The annotations of an index, by a name that changes when one is made
    /// again, each with its study.
    private typealias Found = [String: DicomStudy]

    private unowned let list: SourceList
    private var ledger = DiscAnnotationLedger()
    private var volumes: [String: MountedDatabaseNodeIdentifier] = [:]
    private let deferred = DeferredCalls()
    private var notice: NSPanel?
    /// What the button of the notice copies: by their IDs, since a disc shown
    /// again has a new context and the notice may stay open meanwhile.
    private var noticed: (disc: String, studies: [NSManagedObjectID])?

    init(list: SourceList) {
        self.list = list
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(contextDidSave(_:)), name: .NSManagedObjectContextDidSave, object: nil)
    }

    // MARK: The discs

    /// The studies of `volume` can be browsed: those annotations it has came with it.
    func began(_ volume: MountedDatabaseNodeIdentifier) {
        guard let database = volume.scannedDatabase, let disc = database.baseDirPath else { return }
        volumes[disc] = volume
        ledger.began(disc, holding: Set(Self.annotations(in: database).keys))
    }

    /// `volume` left the list, with its index.
    func ended(_ volume: MountedDatabaseNodeIdentifier) {
        guard let disc = volume.scannedDatabase?.baseDirPath, volumes.removeValue(forKey: disc) != nil else { return }
        ledger.ended(disc)
        if noticed?.disc == disc { closeNotice() }
    }

    /// The ROI reports the application wrote in the index and the images marked
    /// in it. A report left without ROIs is none.
    private static func annotations(in database: DicomDatabase) -> Found {
        var found: Found = [:]
        N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
            func images(_ format: String) -> [DicomImage] {
                (database.objects(forEntity: database.imageEntity(), predicate: NSPredicate(format: format)) ?? []).compactMap { $0 as? DicomImage }
            }
            for report in images("series.name == 'OsiriX ROI SR' AND scale > 0") {
                // One changed on a disk that takes files is on that disk.
                guard report.inDatabaseFolder()?.boolValue == true, let study = report.series?.study, let path = report.completePath() else { continue }
                // Written again over the same file when its ROIs change.
                let written = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
                found["\(path) \(written?.timeIntervalSinceReferenceDate ?? 0)"] = study
            }
            for image in images("storedIsKeyImage == YES") {
                guard let study = image.series?.study else { continue }
                found["key image " + image.objectID.uriRepresentation().absoluteString] = study
            }
        }
        return found
    }

    /// The annotations of `disc` that are nowhere else.
    private func unkept(_ disc: String) -> Found {
        guard let database = volumes[disc]?.scannedDatabase else { return [:] }
        let found = Self.annotations(in: database)
        let unkept = ledger.unkept(disc, holding: Set(found.keys))
        return found.filter { unkept.contains($0.key) }
    }

    // MARK: The notice

    /// On the thread of the save, from which only the index it went to is taken.
    @objc nonisolated private func contextDidSave(_ notification: Notification) {
        guard let saved = (notification.object as? NSManagedObjectContext)?.persistentStoreCoordinator else { return }
        let index = ObjectIdentifier(saved)
        DispatchQueue.main.async { [weak self] in self?.indexSaved(index) }
    }

    private func indexSaved(_ index: ObjectIdentifier) {
        guard let disc = volumes.first(where: { disc, volume in
            ledger.awaitsNotice(disc) && volume.scannedDatabase?.managedObjectContext?.persistentStoreCoordinator.map { ObjectIdentifier($0) } == index
        })?.key, !deferred.isWaiting(disc) else { return }
        // A series that opens or closes saves more than once.
        deferred.perform(disc, after: 0.3) { [weak self] in self?.look(at: disc) }
    }

    private func look(at disc: String) {
        guard let volume = volumes[disc], let database = volume.scannedDatabase, ledger.awaitsNotice(disc) else { return }
        let found = Self.annotations(in: database)
        let studies = Set(unkept(disc).values)
        guard ledger.tells(disc, holding: Set(found.keys)) else { return }
        showNotice(of: disc, named: volume.description ?? "", studies: Array(studies))
    }

    /// Beside the viewer of the study, which stays in use: the panel takes no key.
    private func showNotice(of disc: String, named name: String, studies: [DicomStudy]) {
        closeNotice()
        let title = NSTextField(wrappingLabelWithString: NSLocalizedString("The annotations made on this disc are not kept", comment: "Notice beside a viewer that shows a study read from a disc"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let text = NSTextField(wrappingLabelWithString: NSLocalizedString("ROIs and key images are deleted when the disc is ejected or IsiX DICOM Viewer quits. To keep them, copy the study to the database.", comment: "Notice beside a viewer that shows a study read from a disc"))
        let button = NSButton(title: NSLocalizedString("Copy This Study to the Database", comment: "Button of the notice about annotations made on a disc"), target: self, action: #selector(copyNoticed(_:)))
        let stack = NSStackView(views: [title, text, button])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        for label in [title, text] { label.preferredMaxLayoutWidth = 340 }

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 372, height: 120), styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = name
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize)
        if let frame = Self.window(showing: studies)?.frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - panel.frame.height - 90))
        } else {
            panel.center()
        }
        panel.orderFront(nil)
        notice = panel
        noticed = (disc, studies.map(\.objectID))
    }

    private static func window(showing studies: [DicomStudy]) -> NSWindow? {
        let shown = Set(studies.map(\.objectID))
        let viewer = (ViewerController.viewerRegistry.viewers ?? []).first { viewer in
            guard let image = viewer.horos_fileList(at: 0)?.lastObject as? DicomImage, let study = image.series?.study else { return false }
            return shown.contains(study.objectID)
        }
        return viewer?.window
    }

    private func closeNotice() {
        notice?.close()
        notice = nil
        noticed = nil
    }

    @objc private func copyNoticed(_ sender: Any?) {
        guard let (disc, noticedStudies) = noticed else { return }
        closeNotice()
        let studies = (volumes[disc]?.scannedDatabase?.objects(withIDs: noticedStudies) ?? []).compactMap { $0 as? DicomStudy }
        copy(studies, of: disc) { _ in }
    }

    // MARK: Copying

    /// Copies `studies`, their images, ROIs and key images, to the active local
    /// database, as a drop on it does. `ended` is told whether all of it
    /// arrived; what did not is said by the copy itself.
    private func copy(_ studies: [DicomStudy], of disc: String, ended: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard let browser = list.browser, let database = volumes[disc]?.scannedDatabase else { return ended(false) }
        // What the open viewers have not written yet goes too.
        ViewerROIAutosave.saveNow(studiesOf: studies)
        let copied = Set(studies.map(\.objectID))
        let names = Set(unkept(disc).filter { copied.contains($0.value.objectID) }.keys)
        // The reports refer to images: these are indexed first.
        let images = (DicomImage.dicomImages(in: studies) ?? []).compactMap { $0 as? DicomImage }
        let isReport = images.map { $0.series?.seriesSOPClassUID?.hasPrefix("1.2.840.10008.5.1.4.1.1.88.") == true }
        let ordered = zip(images, isReport).filter { !$1 }.map(\.0) + zip(images, isReport).filter { $1 }.map(\.0)
        let started = SourceCopyJob.initiate(images: ordered, of: database, to: list.source(for: DicomDatabase.activeLocal()), from: browser,
                                             preferences: list.preferences) { [weak self] isWhole in
            if isWhole { self?.ledger.copied(names, of: disc) }
            ended(isWhole)
        }
        if !started { ended(false) }
    }

    // MARK: Leaving

    /// Whether `volume` may be ejected now. If not, the user cancelled, or its
    /// annotations are being copied: `goOn` is called once they were.
    func mayEject(_ volume: MountedDatabaseNodeIdentifier, goOn: @escaping @MainActor @Sendable () -> Void) -> Bool {
        guard let disc = volume.scannedDatabase?.baseDirPath else { return true }
        return mayLeave([disc], goOn: goOn)
    }

    /// Whether the application may quit now. Annotations the user wants copied
    /// are copied first; then, with `goesOn`, the Quit command is given again.
    func allowsQuit(goesOn: Bool) -> Bool {
        mayLeave(volumes.keys.sorted()) {
            if goesOn { PreferencesSource.process.processGraph.appController?.terminate(nil) }
        }
    }

    private func mayLeave(_ discs: [String], goOn: @escaping @MainActor @Sendable () -> Void) -> Bool {
        var annotated: [(disc: String, studies: Int)] = []
        for disc in discs {
            guard let database = volumes[disc]?.scannedDatabase else { continue }
            ViewerROIAutosave.saveNow(studiesOf: database.objects(forEntity: database.studyEntity()) ?? [])
            let studies = Set(unkept(disc).values).count
            if studies > 0 { annotated.append((disc, studies)) }
        }
        guard !annotated.isEmpty else { return true }

        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Copy the studies annotated on the disc to the database?", comment: "Before ejecting a disc or quitting")
        alert.informativeText = String(format: NSLocalizedString("Studies with ROIs or key images made while browsing %@: %ld. These annotations are not on the disc and are lost if the studies are not copied.", comment: "Before ejecting a disc or quitting; the name of the disc, then how many studies"),
                                       annotated.compactMap { volumes[$0.disc]?.description }.joined(separator: ", "), annotated.reduce(0) { $0 + $1.studies })
        alert.addButton(withTitle: NSLocalizedString("Copy", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Don't Copy", comment: "")).hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            copyAnnotated(annotated.map(\.disc), goOn: goOn)
            return false
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    /// The annotated studies of one disc after the other, and `goOn` only when
    /// all of them were copied.
    private func copyAnnotated(_ discs: [String], goOn: @escaping @MainActor @Sendable () -> Void) {
        guard let disc = discs.first else {
            // Once the thread of the copy is out of the Activity list, which a quit asks about.
            deferred.perform("go on", after: 0.5) { goOn() }
            return
        }
        let rest = Array(discs.dropFirst())
        copy(Array(Set(unkept(disc).values)), of: disc) { [weak self] isWhole in
            if isWhole { self?.copyAnnotated(rest, goOn: goOn) }
        }
    }
}
