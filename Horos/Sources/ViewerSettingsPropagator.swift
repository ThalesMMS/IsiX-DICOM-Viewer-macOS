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

import AppKit
import IsiXImaging
import IsiXPreferences

// The synchronization between 2D viewers, which the "Multi viewport series
// synchronization" block of the former viewer did: the toolbar's "Sync"
// button (within a study it switches the view's syncro mode; across studies
// it locks the series at their current offset) and the settings one viewer
// hands on to the others (4D frame, window level, zoom, pan, rotation). It
// walks the process's ViewerRegistry and keeps the shared state in the
// process's ViewerSyncState. The rules, when the button works across studies
// and what goes to another viewer, are IsiXImaging's ViewerSynchronization and
// SettingsPropagation; this applies them. ViewerController keeps the former
// selectors, which come here.

/// The synchronization of one 2D viewer with the others, made for one call.
@MainActor final class ViewerSettingsPropagator {
    /// Held strongly for the length of a call: forming an unowned or weak
    /// reference to an object being deallocated traps.
    let viewer: ViewerController
    private let registry: ViewerRegistry
    private let sync: ViewerSyncState
    private let preferences: any PreferenceStore
    /// The process's graph, whose application controller publishes the
    /// series lock to its observers under the key SYNCSERIES.
    private let processGraph: ProcessGraph

    static let syncItemImage = "Sync.pdf"
    static let syncLockItemImage = "SyncLock.pdf"

    init(viewer: ViewerController, processGraph: ProcessGraph, preferences: any PreferenceStore) {
        self.viewer = viewer
        registry = processGraph.viewerRegistry
        sync = processGraph.viewerSync
        self.preferences = preferences
        self.processGraph = processGraph
    }

    // MARK: - The Sync button

    /// The "Sync" item of the viewer's toolbar.
    var syncItem: NSToolbarItem? {
        viewer.horos_toolbar?.items.first { viewerIsEqualToString($0.itemIdentifier.rawValue, Self.syncItemImage) }
    }

    /// The series lock changed (OsirixSyncSeriesNotification, with the
    /// sender's "sliceLocation"): across studies, this viewer locks at its
    /// offset from the sender's slice location, in the plane it shows, or
    /// unlocks; within a study, the button shows the view's syncro mode.
    func seriesLockDidChange(sliceLocation: Float) {
        let item = syncItem
        if sync.betweenStudies {
            if sync.seriesLocked {
                if let imageView = viewer.horos_imageView {
                    let current = imageView.dcmPixList?.object(at: Int(imageView.curImage)) as? DCMPix
                    keepLockPlace(of: imageView, offset: Float((current?.sliceLocation ?? 0) - Double(sliceLocation)))
                }
                showSeriesLock()
            } else {
                item?.image = NSImage.toolbarImageNamed(Self.syncItemImage)
                viewer.horos_imageView?.syncSeriesIndex = -1
            }
        } else {
            if viewer.horos_imageView?.syncro() ?? 0 != Int16(syncroOFF) {
                item?.image = NSImage.toolbarImageNamed(Self.syncLockItemImage)
            } else {
                item?.image = NSImage.toolbarImageNamed(Self.syncItemImage)
            }
        }
    }

    /// This viewer as it is locked in the plane it shows: at the offset taken
    /// in that plane, or not locked when the user aligned the series in others
    /// only. Its button shows the same.
    private func showSeriesLock() {
        guard let imageView = viewer.horos_imageView else { return }
        let place = sync.followLockPlace(of: imageView)
        if let place { imageView.syncRelativeDiff = place.offset }
        syncItem?.image = NSImage.toolbarImageNamed(place == nil ? Self.syncItemImage : Self.syncLockItemImage)
        imageView.syncSeriesIndex = place == nil ? -1 : 0
    }

    /// The viewer shows another series or another plane of its study: while
    /// the series of different studies are locked, it goes on with the
    /// alignment of the plane it shows now, if they were locked in it.
    func followSeriesLockPlane() {
        guard sync.betweenStudies, sync.seriesLocked, let imageView = viewer.horos_imageView, sync.hasLockPlaces(imageView) else { return }
        showSeriesLock()
    }

    /// Unlocks the series of different studies, if they are locked.
    func unlockSeriesBetweenStudies() {
        if sync.betweenStudies && sync.seriesLocked {
            sync.seriesLocked = false
            tellSeriesLock()
        }
    }

    /// Locks the series of different studies at their current offset, when
    /// the button works between studies; not the viewers `except`, which show
    /// a plane the series were not aligned in.
    static func lockSeriesBetweenStudies(sync: ViewerSyncState, registry: ViewerRegistry, except: [ViewerController] = []) {
        guard sync.betweenStudies else { return }
        sync.seriesLocked = true

        for viewer in registry.displayedViewers where !except.contains(where: { $0 === viewer }) {
            let propagator = viewer.settingsPropagator
            if let imageView = viewer.horos_imageView { propagator.keepLockPlace(of: imageView, offset: imageView.syncRelativeDiff) }
            propagator.showSeriesLock()
        }
    }

    /// Takes `offset` and where `view` is panned as its place in the alignment
    /// being locked in the plane it shows, which the zoom going on reads. When
    /// the zoom does not go on, the pan only follows from what its own zooms
    /// moved after the lock, from the offset noted now.
    private func keepLockPlace(of view: DCMView, offset: Float) {
        guard sync.keepLockPlace(of: view, offset: offset, pan: SettingsPropagation.imagePan(view.origin, scale: view.scaleValue)) else { return }
        sync.setZoomPan(seeZoomPan(of: view, preferences: propagationPreferences).locked, of: view)
    }

    /// The "Sync" button: across studies it locks or unlocks the series and
    /// tells the others where this one is; in a plane the locked series were
    /// not aligned in, it locks them there, and they keep their alignment in
    /// the others. A viewer that closes only unlocks. Within a study it
    /// switches the view's syncro mode (Option: relative, otherwise by
    /// location).
    func toggleSync() {
        if sync.betweenStudies {
            if sync.seriesLocked, !viewer.horos_windowWillClose, let imageView = viewer.horos_imageView, imageView.syncSeriesIndex == -1 {
                sync.locking(planeOf: imageView) { tellSeriesLock() }
            } else {
                sync.seriesLocked.toggle()
                tellSeriesLock()
            }
        } else {
            guard let imageView = viewer.horos_imageView else { return }
            if imageView.syncro() == Int16(syncroOFF) {
                if NSApplication.shared.currentEvent?.modifierFlags.contains(.option) ?? false {
                    imageView.setSyncro(Int16(syncroREL))
                } else {
                    imageView.setSyncro(Int16(syncroLOC))
                }
            } else {
                imageView.setSyncro(Int16(syncroOFF))
            }
            imageView.becomeMainWindow()
        }
    }

    /// Tells every viewer, this one too, that the series lock changed, with the
    /// slice location this one shows.
    private func tellSeriesLock() {
        var sliceLocation: Float = 0
        if let imageView = viewer.horos_imageView {
            let current = imageView.dcmPixList?.object(at: Int(imageView.curImage)) as? DCMPix
            sliceLocation = Float(current?.sliceLocation ?? 0)
        }
        NotificationCenter.default.post(name: .OsirixSyncSeries, object: viewer,
                                        userInfo: ["sliceLocation": NSNumber(value: sliceLocation)])
        // The layer of a fusion can be drawn, or no more: its two series are told where they are.
        for displayed in registry.displayedViewers where displayed.blending() != nil { displayed.imageView()?.sendSyncMessage(0) }
    }

    /// Works out what the "Sync" button does: across studies when the other
    /// displayed viewers are not all of this one's study, or, with the frame
    /// of reference in use, of its frame within the study. Within one of
    /// these, or on switching to across them, the series are unlocked.
    func updateSyncButtonBehavior() {
        let wasBetweenStudies = sync.betweenStudies
        let others = registry.displayedViewers.filter { $0 !== viewer }

        func world(of viewer: ViewerController) -> ViewerSynchronization.World {
            .init(study: viewer.studyInstanceUID(), frameOfReference: viewer.imageView()?.curDCM?.frameofReferenceUID)
        }
        let betweenStudies = !others.isEmpty && ViewerSynchronization.syncsBetweenWorlds(
            world(of: viewer), others: others.map(world(of:)), usesFrameOfReference: preferences[ViewerPreferences.useFrameofReferenceUID])
        sync.betweenStudies = betweenStudies
        for displayed in others + [viewer] { displayed._SyncButtonBehaviorIsBetweenStudies = betweenStudies }

        if ViewerSynchronization.resetsSeriesLock(betweenStudies: betweenStudies, wasBetweenStudies: wasBetweenStudies) {
            let app = processGraph.appController
            app?.willChangeValue(forKey: "SYNCSERIES")
            sync.seriesLocked = false
            app?.didChangeValue(forKey: "SYNCSERIES")
            NotificationCenter.default.post(name: .OsirixSyncSeries, object: nil, userInfo: nil)

            for other in others { other.horos_imageView?.syncSeriesIndex = -1 }
        }
    }

    // MARK: - Settings

    /// What the preferences let go on to another viewer.
    private var propagationPreferences: SettingsPropagation.Preferences {
        SettingsPropagation.Preferences(
            propagates: preferences[ViewerPreferences.copySettings],
            copiesWindowLevel: !preferences[ViewerPreferences.dontCopyWindowLevelSettings],
            copiesZoom: !preferences[ViewerPreferences.dontCopyZoomSettings],
            copiesPan: !preferences[ViewerPreferences.dontCopyPanSettings],
            copiesRotation: !preferences[ViewerPreferences.dontCopyRotationSettings],
            alwaysPropagatesZoom: preferences[ViewerPreferences.alwaysPropagateScaleLevel],
            parallelPlaneTolerance: preferences[ViewerPreferences.parallelPlaneTolerance])
    }

    /// `viewer` as the propagation rules see it: its view's window and
    /// viewport, its image, and `orientation`, the planes' comparison. Only
    /// the frames when the settings do not go on (`full` false).
    private func snapshot(of viewer: ViewerController, movieIndex: Int, orientation: () -> [Float], full: Bool) -> SettingsPropagation.Viewer {
        let maxMovieIndex = Int(viewer.horos_maxMovieIndex)
        guard full else {
            return SettingsPropagation.Viewer(windowLevel: nil, viewport: nil, pixelSpacing: 0, image: nil, isRGB: false, suvConverted: false,
                                              modality: nil, subtraction: false, colourTable: nil, orientation: [],
                                              keepsSettingsInSeries: false, studyInstanceUID: nil,
                                              movieIndex: movieIndex, maxMovieIndex: maxMovieIndex)
        }
        let view = viewer.imageView()
        let pix = view?.curDCM
        var windowLevel: WindowLevelState?
        if let view {
            var level: Float = 0, width: Float = 0
            view.getWLWW(&level, &width)
            windowLevel = WindowLevelState(level: level, width: width)
        }
        let modality = viewer.modality()
        let locked = sync.betweenStudies && sync.seriesLocked && view?.syncSeriesIndex != -1
        let zoomPan = view.flatMap { sync.zoomPan(of: $0) }
        let study = (viewer.horos_fileList(at: Int(viewer.horos_curMovieIndex))?.firstObject as? DicomImage)?.series?.study
        return SettingsPropagation.Viewer(
            windowLevel: windowLevel,
            viewport: view.map { ViewportState(scale: $0.scaleValue, origin: $0.origin, rotation: $0.rotation) },
            pixelSpacing: view?.pixelSpacing ?? 0,
            image: pix.map { SettingsPropagation.Image(rect: $0.rectCoordinates(), hasOrigin: $0.isOriginDefined) },
            isRGB: pix?.isRGB ?? false, suvConverted: pix?.suvConverted ?? false,
            modality: modality, subtraction: viewer.subtractionActivated(), colourTable: viewer.curCLUTMenu(),
            orientation: orientation(), keepsSettingsInSeries: DCMView.noPropagateSettingsInSeries(forModality: modality),
            studyInstanceUID: viewer.studyInstanceUID(), movieIndex: movieIndex, maxMovieIndex: maxMovieIndex,
            seriesLockPan: locked ? view.map { sync.lockPlace(of: $0)?.pan ?? .zero } : nil,
            zoomPanOffset: zoomPan?.offset ?? .zero, lockZoomPanOffset: zoomPan?.lockOffset ?? .zero,
            mrSignal: pix.map { SettingsPropagation.MRSignal(repetitionTime: $0.repetitiontime, echoTime: $0.echotime, imageType: $0.imageType) },
            isMask: viewer.horos_postprocessed && viewer.imageViewsState.isMask,
            hasOtherValues: ViewerImageViews.hasOtherValues(viewer),
            patient: study.map { SeriesLoadRules.Patient(uid: $0.patientUID, id: $0.patientID) })
    }

    /// Notes `view` as the settings see it now. When the zoom does not go on,
    /// the pan that a change of its zoom moved since they last went from or to
    /// it goes into its offset (ZoomPan), which the pan going between viewers
    /// leaves out.
    /// `view` framed afresh, its pan put back to the image's centre with a new
    /// scale (Scale to Fit, Actual Size, the fit on opening or resizing): no
    /// pan its own zooms moved before is kept, and the new pan goes between
    /// viewers as a pan. Seen as a zoom, the centring stayed out of the pan
    /// that goes on, and two series opened and tiled side by side showed
    /// different points.
    func reframed(_ view: DCMView) {
        sync.setZoomPan(SettingsPropagation.ZoomPan(scale: view.scaleValue, origin: view.origin), of: view)
    }

    /// `change`, a framing the user asks for in `view` (Scale to Fit, Actual
    /// Size, the zoom tool's double click): seen as that view's own zoom, as
    /// any change of its scale is, and not as a fresh framing.
    func zoomedAlone(_ view: DCMView, _ change: () -> Void) {
        let before = sync.zoomPan(of: view)
        change()
        if let before { sync.setZoomPan(before, of: view) }
    }

    /// `view` framed afresh (`reframed(_:)`) when a 2D viewer shows it.
    static func reframed(_ view: DCMView) {
        (view.windowController() as? ViewerController)?.settingsPropagator.reframed(view)
    }

    /// `change` as `view`'s own zoom (`zoomedAlone(_:_:)`) in a 2D viewer, as it is elsewhere.
    static func zoomedAlone(_ view: DCMView, _ change: () -> Void) {
        guard let viewer = view.windowController() as? ViewerController else { return change() }
        viewer.settingsPropagator.zoomedAlone(view, change)
    }

    @discardableResult
    private func seeZoomPan(of view: DCMView, preferences: SettingsPropagation.Preferences) -> SettingsPropagation.ZoomPan {
        let seen = sync.zoomPan(of: view)?.seen(scale: view.scaleValue, origin: view.origin, keepsZoomMoves: !preferences.copiesZoom)
            ?? SettingsPropagation.ZoomPan(scale: view.scaleValue, origin: view.origin)
        sync.setZoomPan(seen, of: view)
        return seen
    }

    /// The pixels of the screen in a point that the scale and the pan of
    /// `viewer` are measured in; nil when it is in no window. A view brought to
    /// another screen has them in those of the former one until it is drawn
    /// (DCMView's -drawRect:). A series fused over another is drawn in that
    /// one's view with its own scale and pan, which are then in the pixels of
    /// that one's screen, wherever its own window is. That one may be in full
    /// screen, which the displayed viewers leave out.
    func backingScale(of viewer: ViewerController) -> Double? {
        let host = registry.aliveViewers.first { $0 !== viewer && !$0.horos_windowWillClose && $0.blending() === viewer } ?? viewer
        guard let view = host.imageView() else { return nil }
        if view.horos_previousScalingFactor > 0 { return Double(view.horos_previousScalingFactor) }
        return view.window.map { Double($0.backingScaleFactor) }
    }

    /// Whether this viewer and `other`, which open together, open at one scale.
    func sharesOpeningScale(with other: ViewerController) -> Bool {
        other.imageView()?.shouldPropagate() ?? false && propagation(to: other, preferences: propagationPreferences).sharesOpeningScale
    }

    /// What `other` takes from this viewer, on the image it shows now.
    private func plan(for other: ViewerController, preferences: SettingsPropagation.Preferences) -> PropagationPlan {
        propagation(to: other, preferences: preferences).plan()
    }

    /// This viewer and `other` as they are now, for the rules.
    private func propagation(to other: ViewerController, preferences: SettingsPropagation.Preferences) -> SettingsPropagation {
        let full = preferences.propagates
        // The planes are compared by the middle slice of this viewer's first
        // frame and of the other's current one (zeros without slices).
        var source = snapshot(of: viewer, movieIndex: Int(viewer.horos_curMovieIndex), orientation: { [viewer] in
            var orientation = [Float](repeating: 0, count: 9)
            if let slices = viewer.horos_pixList(at: 0), slices.count > 0 { (slices.object(at: slices.count / 2) as? DCMPix)?.orientation(&orientation) }
            return orientation
        }, full: full)
        var target = snapshot(of: other, movieIndex: Int(other.curMovieIndex()), orientation: {
            var orientation = [Float](repeating: 0, count: 9)
            if let slices = other.pixList(), slices.count > 0 { (slices.object(at: slices.count / 2) as? DCMPix)?.orientation(&orientation) }
            return orientation
        }, full: full)
        if full {
            let mine = backingScale(of: viewer), its = backingScale(of: other)
            source.backingScale = mine ?? its ?? 1
            target.backingScale = its ?? mine ?? 1
        }
        var originDelta: CGPoint?
        if full, let otherPix = other.imageView()?.curDCM, let pix = viewer.horos_imageView?.curDCM {
            originDelta = DCMPix.originDeltaBetween(otherPix, and: pix)
        }
        let registered = viewer.registeredViewer() == other || other.registeredViewer() == viewer
        return SettingsPropagation(source: source, target: target, registered: registered,
                                   navigatorShown: NavigatorWindowController.navigatorWindowController() != nil,
                                   originDelta: originDelta, preferences: preferences)
    }

    /// Hands this viewer's settings on to `other`: its 4D frame (same number
    /// of frames, no navigator), and with "propagate settings" on its window
    /// level (same colour table, images of one kind, of one patient unless the
    /// two series are locked), and between parallel
    /// planes its zoom, pan (same study or registered, overlapping images, or
    /// series locked across studies) and rotation. A fused viewer passes them on to its fusion.
    func propagateSettings(to other: ViewerController) {
        let preferences = propagationPreferences
        // What each view's own zooms moved since the settings last saw it.
        if let view = viewer.imageView() { seeZoomPan(of: view, preferences: preferences) }
        if let otherView = other.imageView() { seeZoomPan(of: otherView, preferences: preferences) }
        var plan = plan(for: other, preferences: preferences)

        // The frame first: the rest is worked out on the image the other
        // viewer shows once it is there.
        if let movieIndex = plan.movieIndex {
            other.setMovieIndex(Int16(truncatingIfNeeded: movieIndex))
            if let otherView = other.imageView() { seeZoomPan(of: otherView, preferences: preferences) }
            plan = self.plan(for: other, preferences: preferences)
        }

        if let otherView = other.imageView() {
            if let window = plan.window { otherView.setWLWW(window.level, window.width) }
            if let scale = plan.scale { otherView.scaleValue = scale }
            if let origin = plan.origin { otherView.origin = origin }
            if let rotation = plan.rotation { otherView.rotation = rotation }

            // The other is where the settings put it. With the zoom going on
            // the two views are aligned again: neither keeps a pan its own
            // zooms moved, nor the one it had at a lock.
            let aligned = preferences.copiesZoom && plan.origin != nil
            if aligned, let view = viewer.imageView() {
                sync.setZoomPan(SettingsPropagation.ZoomPan(scale: view.scaleValue, origin: view.origin), of: view)
            }
            var otherZoomPan = (aligned ? nil : sync.zoomPan(of: otherView)) ?? SettingsPropagation.ZoomPan(scale: 0, origin: .zero)
            otherZoomPan.scale = otherView.scaleValue
            otherZoomPan.origin = otherView.origin
            sync.setZoomPan(otherZoomPan, of: otherView)
        }

        if let fusion = other.blending() {
            if fusion != viewer {
                // By the image under it, and not by this one: between two exams
                // the zoom goes on and the pan does not, and the shift between
                // the two series of the other fusion has to grow with the zoom.
                if fusesApart(other) { ViewerFusedPair.frame(with: other, fresh: false, baseLeads: true) }
                propagateSettings(to: fusion)
            } else {
                other.refresh()
            }
        }
    }

    /// Whether `other` is under a fusion this viewer has no part in: one it
    /// shares is framed by this viewer, whose settings go on.
    private func fusesApart(_ other: ViewerController) -> Bool {
        guard let fusion = other.blending() else { return false }
        return fusion !== viewer && fusion !== viewer.blending()
    }

    /// Frames the view of `other`, fused with this viewer, as this one is
    /// framed now (SettingsPropagation.fusedFraming), with the `shift` the user
    /// gave the fused series over the image: that of `other`, or this viewer's
    /// when it `isFused` over the other.
    func frameFused(_ other: ViewerController, shift: CGPoint, isFused: Bool, fresh: Bool) {
        guard let view = other.imageView(), let framing = fusion(with: other).fusedFraming(shift: shift, sourceIsFused: isFused) else { return }
        let preferences = propagationPreferences
        // The two frame each other in turn: what the rounding of one way and
        // back changes is no change, and would redraw the image at each pan.
        if abs(view.scaleValue - framing.scale) > framing.scale * 1e-5 { view.scaleValue = framing.scale }
        if abs(view.origin.x - framing.origin.x) > 0.01 || abs(view.origin.y - framing.origin.y) > 0.01 { view.origin = framing.origin }
        if view.rotation != framing.rotation { view.rotation = framing.rotation }
        if fresh { reframed(view) } else { seeZoomPan(of: view, preferences: preferences) }
        // What it has now is no pan the user makes next.
        if let own = viewer.imageView() { seeZoomPan(of: own, preferences: preferences) }
    }

    /// This viewer and `other`, fused, for the rules of their framing.
    private func fusion(with other: ViewerController) -> SettingsPropagation {
        var compared = propagationPreferences
        compared.propagates = true
        var pair = propagation(to: other, preferences: compared)
        pair.preferences = propagationPreferences
        return pair
    }

    /// The shift of `overlay` over this viewer's image. It is the user's, and
    /// changes only when he moves the fused series in its own window
    /// (`takesShown`): what moves the image takes the series along. None when
    /// the fusion `starts`, and none while a pan of the one goes on to the other.
    func shiftOfFused(_ overlay: ViewerController, starts: Bool, takesShown: Bool) -> CGPoint {
        let pair = fusion(with: overlay)
        // Locked by hand, the lock places the two, and once it is off they stay as it had them.
        if pair.fusedPanGoesOn, let locked = pair.fusedShiftOfLock {
            sync.setFusedShift(locked, of: overlay, over: viewer)
            return .zero
        }
        var shift = CGPoint.zero
        if !starts && !pair.fusedPanGoesOn {
            let known = takesShown ? nil : sync.fusedShift(of: overlay, over: viewer)
            // Fused by the application: in place where the positions compare, else as the two are.
            shift = known ?? (takesShown || !pair.isPlaced ? pair.fusedShift : nil) ?? .zero
        }
        sync.setFusedShift(shift, of: overlay, over: viewer)
        return shift
    }

    /// The "Propagate settings" command: hands the settings on now, and redraws.
    func copySettingsToOthers() {
        propagateSettings()

        viewer.horos_imageView?.needsDisplay = true
    }

    /// Hands this viewer's settings on to every other displayed 2D viewer that
    /// takes them, and refreshes the fusion of the volume renderings fused
    /// with it.
    func propagateSettings() {
        if let first = viewer.horos_fileList(at: 0)?.firstObject as? DicomImage,
           viewerIsEqualToString((first.completePath() as NSString?)?.lastPathComponent, "Empty.tif") { return }

        if viewer.horos_windowWillClose { return }

        // What the preferences keep to each viewer still goes between the two
        // of a fusion. A pan of the fused series that does not go on, by the
        // preferences or because the two are of two studies, is told from the
        // view as the settings saw it before; the pan that goes on without the
        // zoom is worked out from the zooms as they were.
        let preferences = propagationPreferences
        let before = viewer.imageView().flatMap { sync.zoomPan(of: $0) }
        let framesFirst = !preferences.panGoesOn || preferences.copiesZoom
        if framesFirst { ViewerFusedPair.frame(with: viewer, fresh: false, leads: true, before: before) }

        // The images under a fusion before the series over them, which follow.
        let others = registry.displayedViewers.filter { $0 !== viewer }
        let overlays = others.filter { other in others.contains { $0 !== other && $0.blending() === other } }
        for other in others.filter({ other in !overlays.contains { $0 === other } }) + overlays {
            if other.imageView()?.shouldPropagate() ?? false {
                propagateSettings(to: other)
            }
        }

        // Each of the two series of another fusion can have taken the pan by itself.
        for other in others where fusesApart(other) { ViewerFusedPair.frame(with: other, fresh: false, baseLeads: true) }
        if !framesFirst { ViewerFusedPair.frame(with: viewer, fresh: false, leads: true, before: before) }

        // VR Viewers
        var volumeRenderings: [VRController] = []
        for window in NSApp.windows {
            guard let controller = window.windowController else { continue }
            let nib = controller.windowNibName
            if viewerIsEqualToString(nib, "VR") || viewerIsEqualToString(nib, "VRPanel"),
               controller != viewer, let vr = controller as? VRController {
                volumeRenderings.append(vr)
            }
        }
        for vr in volumeRenderings where vr.blendingController() != nil {
            vr.updateBlendingImage()
        }
    }
}
