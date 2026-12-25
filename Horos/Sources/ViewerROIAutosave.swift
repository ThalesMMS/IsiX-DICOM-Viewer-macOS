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
import IsiXPreferences
import IsiXROI

/// The automatic save of the ROIs of a 2D viewer while it shows its series.
///
/// The ROIs reached the disk only when the window closed or changed series:
/// an application that crashed, or was killed, took every measure and brush
/// drawn since the series was opened. The changes of the viewer's ROIs are
/// noted here, and ROIAutosaveSchedule says when they are saved: during a
/// pause, and when the application stops being the active one.
///
/// ROISaveJob writes them, a few images at a time and only those that changed.
/// Nothing is announced meanwhile, since the notification of the index can
/// load a viewer's series again: the last file is announced when the viewer
/// leaves the series, as a save made then would have done. A series with
/// lengths across slices is written all at once and one of a shared database
/// goes over the network, so both wait until the application is left.
///
/// One per viewer, made when it first shows a series and kept by it.
@MainActor final class ViewerROIAutosave: NSObject {
    private weak var viewer: ViewerController?
    private var schedule = ROIAutosaveSchedule()
    private let calls = DeferredCalls()
    /// The last file indexed without a word, and its database.
    private var unannounced: (path: String, database: DicomDatabase)?
    /// The ROIs that images computed from the series were given as copies of
    /// those of the files, while nobody changed them.
    private let copies = NSHashTable<ROI>(options: [.weakMemory, .objectPointerPersonality])

    private init(viewer: ViewerController) {
        self.viewer = viewer
        super.init()
        let center = NotificationCenter.default
        for name: Notification.Name in [.OsirixAddROI, .OsirixROIChange, .OsirixRemoveROI, .OsirixROIRemovedFromArray] {
            center.addObserver(self, selector: #selector(roisChanged(_:)), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(applicationIsLeft(_:)), name: NSApplication.didResignActiveNotification, object: nil)
    }

    /// The viewer shows a series, whose ROIs were just read.
    static func seriesShown(in viewer: ViewerController) {
        let autosave = existing(viewer) ?? {
            let made = ViewerROIAutosave(viewer: viewer)
            objc_setAssociatedObject(viewer, autosaveKey.key, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return made
        }()
        autosave.forget()
    }

    /// The viewer is about to leave its series, or to close, and saves the
    /// ROIs itself. Asks for nothing of a viewer being deallocated.
    static func seriesLeaves(_ viewer: ViewerController) {
        existing(viewer)?.forget()
    }

    /// The ROIs of the series were saved: the database hears now of what was
    /// saved before.
    static func seriesLeft(_ viewer: ViewerController) {
        guard let autosave = existing(viewer), let (path, database) = autosave.unannounced else { return }
        autosave.unannounced = nil
        guard FileManager.default.fileExists(atPath: path) else { return }
        _ = ViewerROIArchives.completes { DatabaseIngest.process.index([path], preset: .generated, in: database) }
    }

    private static func existing(_ viewer: ViewerController) -> ViewerROIAutosave? {
        objc_getAssociatedObject(viewer, autosaveKey.key) as? ViewerROIAutosave
    }

    /// The viewer was just given resampled images, with copies of the ROIs of the series.
    static func noteCopies(in viewer: ViewerController) {
        guard let autosave = existing(viewer) else { return }
        for movie in 0..<max(Int(viewer.horos_maxMovieIndex), 0) {
            let slices = viewer.horos_pixArray(movie)
            for (index, rois) in (viewer.horos_roiList(at: movie) ?? []).enumerated() where index < slices.count && slices[index].generated {
                for case let roi as ROI in rois as? [Any] ?? [] { autosave.copies.add(roi) }
            }
        }
    }

    /// Whether `roi` is such a copy, as it was made.
    static func isUntouchedCopy(_ roi: ROI, in viewer: ViewerController) -> Bool {
        existing(viewer)?.copies.contains(roi) ?? false
    }

    private func forget() {
        copies.removeAllObjects()
        calls.cancelAll()
        schedule = ROIAutosaveSchedule()
    }

    /// Files of the studies of `rows` (studies, series or images) are about to
    /// leave the database, for a node, a folder, a disc, a mail or another
    /// source: what the open viewers of those studies changed in their ROIs is
    /// written first, all of it, with the saves of the series they left. Asked
    /// before the files are listed: the first ROIs of a study make the series
    /// that holds them. Quiet as the automatic save is, which leaves the
    /// selection, and the images the viewers show, alone.
    static func saveNow(studiesOf rows: [Any]) {
        let studies = Set(rows.compactMap { ViewerOpener.study(of: $0 as? NSManagedObject)?.objectID })
        guard !studies.isEmpty else { return }
        func isLeaving(_ image: DicomImage) -> Bool {
            guard let study = image.series?.study else { return false }
            return studies.contains(study.objectID)
        }
        for viewer in ViewerController.viewerRegistry.viewers ?? [] where !viewer.horos_windowWillClose {
            let shown = (0..<max(Int(viewer.horos_maxMovieIndex), 0)).contains { movie in
                (viewer.horos_fileList(at: movie) ?? []).contains { ($0 as? DicomImage).map(isLeaving) ?? false }
            }
            if shown { existing(viewer)?.save(viewer) }
        }
        ROISaveJob.finishRunning(where: isLeaving)
    }

    // MARK: Changes

    /// Any thread: a plugin may change ROIs on its own.
    @objc nonisolated private func roisChanged(_ note: Notification) {
        if Thread.isMainThread {
            assumeMainActor(note) { note in
                if let roi = note.object as? ROI { self.copies.remove(roi) }
                // Added: the view, with the ROI beside it; changed or removed: the ROI.
                self.edited(in: note.object as? DCMView ?? (note.object as? ROI)?.curView)
            }
        } else {
            onMainActor { self.edited(in: nil) }
        }
    }

    /// A ROI of `view` changed. One of no view may be of any viewer: the save
    /// finds what changed, and writes nothing when nothing did.
    private func edited(in view: DCMView?) {
        guard let viewer, !viewer.horos_windowWillClose, viewer.sessionGraph.preferences[ROINameCatalog.savesROIs] else { return }
        if let view, (view.windowController() as AnyObject?) !== viewer { return }
        schedule.edited(at: Self.now)
        // A call that waits finds the later edits when it comes.
        if !calls.isWaiting(Self.call) { ask(after: ROIAutosaveSchedule.pause) }
    }

    @objc private func applicationIsLeft(_ note: Notification) {
        guard schedule.hasEdits else { return }
        calls.cancel(Self.call)
        saveIfTime(isAway: true)
    }

    // MARK: Saving

    private static let call = "save"
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func ask(after delay: TimeInterval) {
        calls.perform(Self.call, after: delay) { [weak self] in self?.saveIfTime(isAway: !NSApp.isActive) }
    }

    private func saveIfTime(isAway: Bool) {
        guard let viewer, !viewer.horos_windowWillClose else { return }
        let decision = schedule.decide(at: Self.now, isDragging: Self.isDragging(in: viewer), isAway: isAway,
                                       onlyWhenAway: Self.waitsForTheEnd(viewer))
        switch decision {
        case .nothing: break
        case .wait(let delay): ask(after: delay)
        case .save: save(viewer)
        }
    }

    private static func isDragging(in viewer: ViewerController) -> Bool {
        NSEvent.pressedMouseButtons != 0 || (viewer.imageViews() ?? []).contains { ($0 as? DCMView)?.mouseDragging == true }
    }

    private static func waitsForTheEnd(_ viewer: ViewerController) -> Bool {
        RemoteDicomDatabase.database(of: viewer.horos_fileList(at: 0)?.lastObject as? NSManagedObject) != nil
            || (0..<Int(viewer.horos_maxMovieIndex)).contains { !ViewerVolumeLengths.anchors(of: viewer, movieIndex: $0).isEmpty }
    }

    /// The ROIs read to be compared are no edits: heard as such, each save
    /// would ask for the next one, without end.
    private func save(_ viewer: ViewerController) {
        ROISaveJob.readingSilently {
            for movie in 0..<Int(viewer.horos_maxMovieIndex) {
                ViewerROIArchives.saveWhileShown(viewer, movieIndex: movie, isBusy: { [weak viewer] in viewer.map(Self.isDragging) ?? false }) { [weak self] path, database in
                    // Adding a file to a shared database sends it: announced later,
                    // it would replace what the server got from others meanwhile.
                    if database.isLocal() { self?.unannounced = (path, database) }
                }
            }
        }
    }
}

private let autosaveKey = IdentityToken()
