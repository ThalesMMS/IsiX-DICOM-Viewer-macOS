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
import IsiXROI

extension ViewerController {
    @objc(showMSKMeasurements:)
    func showMSKMeasurements(_ sender: Any?) {
        ViewerMSKMeasurements.shared.open(in: self)
    }
}

/// Coordinates point placement and persistent measurements, also when the
/// palette has been dismissed. Notifications only schedule work: the ROI may
/// still be changing or leaving the list at the time of the notification.
@MainActor final class ViewerMSKMeasurements: NSObject, NSMenuItemValidation {
    typealias Session = MSKROILink.Session
    static let shared = ViewerMSKMeasurements()
    static var title: String { NSLocalizedString("Musculoskeletal Measurements", comment: "") }

    private var panels = [ObjectIdentifier: ViewerMSKPanel]()
    private var pending = Set<Session>()
    private var recalibrated = Set<ObjectIdentifier>()

    func install() {
        let action = #selector(show(_:))
        var menu: NSMenu?
        guard ViewerROIInterchange.findItem(NSApp.mainMenu, action, &menu) == nil,
              let anchor = ViewerROIInterchange.findItem(NSApp.mainMenu, ViewerLengthRatio.action, &menu),
              let menu else { return }
        let item = NSMenuItem(title: Self.title, action: action, keyEquivalent: "")
        item.target = self
        menu.insertItem(item, at: menu.index(of: anchor) + 1)
        let center = NotificationCenter.default
        for name: Notification.Name in [.OsirixROIChange, .OsirixRemoveROI] {
            center.addObserver(self, selector: #selector(edited(_:)), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(imageChanged(_:)), name: .OsirixDCMUpdateCurrentImage, object: nil)
        center.addObserver(self, selector: #selector(recompute(_:)), name: .OsirixRecomputeROI, object: nil)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        StudyViewers.active2DViewer() != nil
    }

    @objc(showMusculoskeletalMeasurements:)
    private func show(_ sender: Any?) {
        if let viewer = StudyViewers.active2DViewer() { open(in: viewer) }
    }

    func open(in viewer: ViewerController) {
        MSKSpineSuggestions.cancelInactiveRequests(keeping: viewer)
        let key = ObjectIdentifier(viewer)
        if let old = panels[key] {
            if old.isCurrent {
                old.showWindow(nil)
                return
            }
            old.close()
        }
        guard let panel = ViewerMSKPanel(viewer: viewer) else { NSSound.beep(); return }
        panels[key] = panel
        panel.showWindow(nil)
    }

    func closed(_ panel: ViewerMSKPanel) {
        panels = panels.filter { $0.value !== panel }
    }

    func placing(in view: DCMView) -> Session? {
        guard !panels.isEmpty, let viewer = view.windowController() as? ViewerController,
              viewer.horos_imageView === view, let panel = panels[ObjectIdentifier(viewer)],
              panel.placing, panel.isCurrent else { return nil }
        return panel.session
    }

    func bindNewPoint(_ point: ROI, in view: DCMView) {
        guard let viewer = view.windowController() as? ViewerController, viewer.horos_imageView === view,
              let panel = panels[ObjectIdentifier(viewer)], panel.isCurrent, panel.placing,
              let model = panel.model, model.take(point, slice: view.curImage) else { return }
        schedule(panel.session)
    }

    func changedTool(in view: DCMView) {
        guard let viewer = view.windowController() as? ViewerController, viewer.horos_imageView === view,
              let panel = panels[ObjectIdentifier(viewer)], panel.placing else { return }
        panel.pause()
    }

    @objc private func imageChanged(_ note: Notification) {
        guard !panels.isEmpty, let view = note.object as? DCMView,
              let viewer = view.windowController() as? ViewerController,
              let panel = panels[ObjectIdentifier(viewer)], !panel.isCurrent else { return }
        panel.close()
    }

    @objc private func edited(_ note: Notification) {
        guard let point = note.object as? ROI, let link = point.mskLink, link.role == .landmark else { return }
        schedule(link.session)
    }

    /// Ruler calibration changes every image's scale without editing any
    /// landmark. Refresh the measurements of the affected viewer only.
    @objc private func recompute(_ note: Notification) {
        guard let viewer = note.object as? ViewerController else { return }
        schedule(nil, viewer: viewer)
    }

    private func schedule(_ session: Session?, viewer: ViewerController? = nil) {
        let first = pending.isEmpty && recalibrated.isEmpty
        if let session { pending.insert(session) }
        if let viewer { recalibrated.insert(ObjectIdentifier(viewer)) }
        guard first else { return }
        DispatchQueue.main.async { self.flush() }
    }

    private func flush() {
        let changes = pending
        let viewers = recalibrated
        pending.removeAll()
        recalibrated.removeAll()
        for case let viewer as ViewerController in ViewerController.getDisplayed2DViewers() ?? [] where !viewer.windowWillClose() {
            let all = viewers.contains(ObjectIdentifier(viewer))
            guard all || !changes.isEmpty else { continue }
            let panel = panels[ObjectIdentifier(viewer)]
            for movie in 0..<max(Int(viewer.horos_maxMovieIndex), 1) {
                guard let slices = ViewerROISlices(viewer, movie: movie) else { continue }
                var present = Set<Session>()
                for index in 0..<slices.count {
                    for roi in slices.rois(at: index) {
                        if let session = roi.mskLink?.session, all || changes.contains(session) { present.insert(session) }
                    }
                }
                for session in present {
                    ViewerMSKConstruction(viewer, movie: movie, session: session)?.refresh()
                }
                if let panel, panel.movie == movie, all || changes.contains(panel.session) {
                    panel.update()
                }
            }
        }
    }
}
