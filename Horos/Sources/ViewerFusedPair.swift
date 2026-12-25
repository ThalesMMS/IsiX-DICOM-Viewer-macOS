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
import IsiXImaging
import IsiXPreferences

/// Two views, one of which draws the other's series over its own, while one of
/// them hears where the other is (OsirixSyncNotification). What the pair does
/// is IsiXImaging's FusedPairSync.
@MainActor struct ViewerFusedPair {
    let base: DCMView, overlay: DCMView
    /// Which of the two hears the other.
    let receiver: FusedPairSync.Receiver

    /// Nil unless `other`, which `view` hears, is fused with it.
    init?(_ view: DCMView, hearing other: DCMView?) {
        guard let other else { return nil }
        if view.blending === other {
            (base, overlay, receiver) = (view, other, .base)
        } else if other.blending === view {
            (base, overlay, receiver) = (other, view, .overlay)
        } else {
            return nil
        }
    }

    // MARK: - Whether they are compared

    /// Whether the two follow each other (FusedPairSync.follows). Without
    /// "same study only" every window follows the others by position.
    var follows: Bool {
        FusedPairSync.follows(sameWorld: isOfOneWorld, registered: isRegistered, lockedByHand: isLockedByHand,
                              acceptedByPosition: preferences[ViewerPreferences.sameStudy] == 0 || isAcceptedByPosition)
    }

    /// Whether the two are volumes in parallel planes, so that the place of one
    /// says that of the other; more loosely parallel when locked by hand.
    var comparesPlanes: Bool {
        base.volumicSeries && overlay.volumicSeries &&
            base.sliceSynchronizer.followsByLocation(receiverNormal: horosPlaneNormal(overlay.curDCM), sourceNormal: horosPlaneNormal(base.curDCM),
                                                     manual: isLockedByHand)
    }

    private var preferences: any PreferenceStore { PreferencesSource.process.preferences }
    private var viewers: (base: ViewerController, overlay: ViewerController)? {
        guard let under = base.windowController() as? ViewerController, let over = overlay.windowController() as? ViewerController else { return nil }
        return (under, over)
    }

    /// Whether the overlay is in full screen, which it is by itself.
    private var isOverlayAlone: Bool { viewers.map { Self.isAlone($0.overlay) } ?? false }

    /// A viewer in full screen that has no series fused over its own keeps the
    /// propagation of settings off from entering to leaving.
    private static func isAlone(_ viewer: ViewerController) -> Bool {
        TemporaryPreferenceHolds.standard.isHeld(ViewerPreferences.copySettings, by: viewer)
    }

    private var isLockedByHand: Bool { base.syncSeriesIndex != -1 && overlay.syncSeriesIndex != -1 }

    private var isRegistered: Bool {
        viewers.map { $0.base.registeredViewer() === $0.overlay || $0.overlay.registeredViewer() === $0.base } ?? false
    }

    private var isOfOneWorld: Bool {
        guard base.curImage >= 0, overlay.curImage >= 0 else { return false }
        return ViewerReferenceLines.sameThreeDWorld(destinationFrame: overlay.curDCM?.frameofReferenceUID, sourceFrame: base.curDCM?.frameofReferenceUID,
                                                    destinationStudy: overlay.horosStudyInstanceUID(at: overlay.curImage),
                                                    sourceStudy: base.horosStudyInstanceUID(at: base.curImage),
                                                    useFrameOfReference: preferences[ViewerPreferences.useFrameofReferenceUID])
    }

    /// Whether the user agreed to fuse the two by position as they are.
    private var isAcceptedByPosition: Bool {
        viewers.map { $0.base.sessionGraph.processGraph.viewerSync.isFusionAccepted(of: $0.overlay, over: $0.base) } ?? false
    }

    // MARK: - The layer

    /// Has the layer drawn over the image, or not, by the two images shown
    /// now: hidden when the two series do not follow each other, or when the
    /// fused one shows a slice of another place, or fills the screen alone
    /// with a framing of its own. Series that cannot be compared by their
    /// planes are drawn as they are.
    func checkLayer() {
        let draws = follows && !isOverlayAlone && (!comparesPlanes || FusedPairSync.drawsLayer(distance: distance, sliceInterval: overlay.syncSliceInterval()))
        base.setSyncOnLocationImpossible(!draws)
        overlay.setSyncOnLocationImpossible(!draws)
        base.refreshFusedPixelUnderMouse()
        base.needsDisplay = true
    }

    /// The distance from the plane the base shows, the one in the middle of a
    /// thick slab, to what the overlay shows, an image or a slab; between their
    /// slice locations, each from the offset of the lock, for series locked by
    /// hand across two worlds.
    private var distance: Float {
        let slab = SyncedSlab(shownIn: overlay)
        guard let under = SyncedSlab(shownIn: base).middle ?? base.curDCM, let near = slab.nearEnd ?? overlay.curDCM,
              let far = slab.farEnd ?? overlay.curDCM else { return SliceSynchronizer.noDistance }
        if isLockedByHand && !isRegistered && !isOfOneWorld {
            return FusedPairSync.distance(from: Float(under.sliceLocation) - base.syncRelativeDiff + overlay.syncRelativeDiff,
                                          toSlabFrom: Float(near.sliceLocation), to: Float(far.sliceLocation))
        }
        var centre = [Float](repeating: 0, count: 3)
        under.convertX(Float(under.pwidth / 2), pixY: Float(under.pheight / 2), toDICOMCoords: &centre)
        // Along the normal of the overlay, from its first plane.
        let normal = horosPlaneNormal(near), origin = horosPlaneOrigin(near)
        return FusedPairSync.distance(from: ((SIMD3(centre[0], centre[1], centre[2]) - origin) * normal).sum(),
                                      toSlabFrom: 0, to: ((horosPlaneOrigin(far) - origin) * normal).sum())
    }

    // MARK: - The flips

    /// The views `overlay` is drawn over, each the current one of its 2D
    /// viewer; none when `overlay` is not the current one of its own. A window
    /// in full screen is among them.
    private static func bases(under overlay: DCMView) -> [DCMView] {
        guard let viewer = overlay.windowController() as? ViewerController, viewer.imageView() === overlay else { return [] }
        return viewer.sessionGraph.registry.aliveViewers
            .filter { $0 !== viewer && !$0.horos_windowWillClose && $0._blendingController.holds(viewer) }
            .compactMap { $0.imageView() }.filter { $0.blending === overlay }
    }

    /// The view under the fused series that `view` shows; nil when it is not
    /// drawn over any. Its flips count when what was saved is shown again.
    static func base(under view: DCMView) -> DCMView? { bases(under: view).first }

    /// `view` was flipped: so are the series fused over it and the ones it is
    /// fused over. Each is drawn with the flips of its own view, and with two
    /// different ones the uptake of the right side is over the left.
    static func flipAlong(with view: DCMView, horizontal: Bool) {
        guard let viewer = view.windowController() as? ViewerController, viewer.imageView() === view else { return }
        for other in [view.blending].compactMap({ $0 }) + bases(under: view) { flip(other, as: view, horizontal: horizontal) }
    }

    /// `view` was fused, or became the current one of its viewer: the series
    /// drawn over another takes the flips of that one.
    static func settleFlips(of view: DCMView) {
        for horizontal in [true, false] {
            if let base = base(under: view) { flip(view, as: base, horizontal: horizontal) }
            if let overlay = view.blending { flip(overlay, as: view, horizontal: horizontal) }
        }
    }

    /// Only what differs is written: a flip is saved, and flips the pair again.
    private static func flip(_ view: DCMView, as other: DCMView, horizontal: Bool) {
        if horizontal {
            if view.xFlipped != other.xFlipped { view.xFlipped = other.xFlipped }
        } else if view.yFlipped != other.yFlipped {
            view.yFlipped = other.yFlipped
        }
    }

    // MARK: - The framing

    /// `view` was framed by the application: fitted, resized with its window
    /// or its tile, restored with its series. The one it is fused with takes
    /// the same framing: the layer is drawn with the scale and the pan of its
    /// own view, and each window is fitted to the content of its own series.
    /// `fresh`: a fit, whose pan is nobody's zoom or pan.
    /// Not while its window is hidden, as it is until its tiles are all laid
    /// out: what hides it frames the pair when it is done.
    static func frameAlong(with view: DCMView, fresh: Bool) {
        guard view.window?.isVisible == true, let viewer = view.windowController() as? ViewerController, viewer.imageView() === view else { return }
        frame(with: viewer, fresh: fresh)
    }

    /// Frames alike the series fused over that of `viewer`, or `viewer` and
    /// the ones it is drawn over. The one in full screen gives its framing,
    /// then `viewer` when it `leads`, as the one whose settings go on (a pinch
    /// in a window that is not the main one), then the one in the main window,
    /// where the user works, and otherwise the series underneath, which always
    /// gives it when the application opens or restores windows (`baseLeads`).
    ///
    /// The image underneath carries the fused series, whatever moves it. The
    /// shift between the two is the user's: it changes when he pans the fused
    /// series in its own window, told from `before`, how the settings last saw
    /// the view of `viewer`; when a workspace or a command puts the two where
    /// they are (`takesShown`); and there is none when he has just asked for
    /// the fusion of `viewer` (`starts`).
    static func frame(with viewer: ViewerController, fresh: Bool, baseLeads: Bool = false, leads: Bool = false, starts: Bool = false,
                      takesShown: Bool = false, before: SettingsPropagation.ZoomPan? = nil) {
        let alive = viewer.sessionGraph.registry.aliveViewers.filter { !$0.horos_windowWillClose }
        for overlay in alive where overlay === viewer || viewer._blendingController.holds(overlay) {
            // Full screen, it is shown alone, and the ones it is drawn over wait as they were.
            if isAlone(overlay) { continue }
            let bases = alive.filter { $0 !== overlay && $0._blendingController.holds(overlay) }
            guard let under = bases.first(where: { $0 === viewer }) ?? bases.first else { continue }
            let members = baseLeads ? [] : bases + [overlay]
            // Drawn over another already, the series stays where the user put it there.
            let lead = starts && bases.count > 1 ? overlay : members.first { $0.imageView()?.window is NSFullScreenWindow }
                ?? members.first { leads ? $0 === viewer : $0.imageView()?.window?.isKeyWindow == true }
                // Two windows say they are the main one for a while after one of them was hidden and shown.
                ?? members.first { $0.imageView()?.window?.isMainWindow == true } ?? under
            // A pan alone: with another zoom it is the zoom that moved the pan.
            let panned = leads && viewer === overlay && overlay.imageView().map { view in
                before.map { $0.scale == view.scaleValue && $0.origin != view.origin } ?? false
            } ?? false
            let shifts = bases.map { base in
                base.settingsPropagator.shiftOfFused(overlay, starts: starts && base === viewer, takesShown: takesShown || panned)
            }
            if let led = bases.firstIndex(where: { $0 === lead }) {
                lead.settingsPropagator.frameFused(overlay, shift: shifts[led], isFused: false, fresh: fresh)
            }
            for (base, shift) in zip(bases, shifts) where base !== lead {
                overlay.settingsPropagator.frameFused(base, shift: shift, isFused: true, fresh: fresh)
            }
            // A fit writes the pan without a word (`followChange`), and the views under the fused one drew
            // its former one. Not at every frame: a viewer beside the pair that is scrolled or plays asks too.
            for base in bases.compactMap({ $0.imageView() }) where fresh {
                base.refreshFusedPixelUnderMouse()
                base.needsDisplay = true
            }
        }
    }

    // MARK: - A change of one of the two

    /// `view` shows something else: another zoom, pan, image, window or colour
    /// table. The layer is a picture of the fused view that the view under it
    /// draws, and nothing redrew that one when only the fused series changed:
    /// it kept the former picture on screen until something else redrew it. A
    /// slice shown without a message to the other windows can also have left
    /// the place of the other series, whose layer then goes.
    static func followChange(of view: DCMView) {
        guard let viewer = view.windowController() as? ViewerController, viewer.imageView() === view else { return }
        checkLayers(of: viewer)
    }

    /// Checks and redraws the layer of the fusions `viewer` is part of. While
    /// one of the two answers a message, it is only redrawn: the message
    /// checks it at its end, and reads until then which one had its layer.
    static func checkLayers(of viewer: ViewerController) {
        for (overlay, bases) in fusions(of: viewer) {
            for base in bases {
                if overlay.horos_avoidRecursiveSync > 0 || base.horos_avoidRecursiveSync > 0 {
                    base.needsDisplay = true
                } else {
                    ViewerFusedPair(overlay, hearing: base)?.checkLayer()
                }
            }
        }
    }

    /// Puts the two series of a fusion on one place again after `viewer` took
    /// another slice without a message to the other windows. The fused series
    /// goes where the one under it is, the one with the layer when it is drawn
    /// over several; with `leads`, the others go where `viewer` is, whose
    /// window is in front.
    static func place(with viewer: ViewerController, leads: Bool = false) {
        for (overlay, bases) in fusions(of: viewer) where !isAlone(viewer) {
            if leads && viewer.imageView() === overlay {
                for base in bases { base.hearSync(of: overlay) }
            } else if let base = bases.first(where: { $0 === viewer.imageView() }) ?? bases.first(where: { !$0.horos_syncOnLocationImpossible }) ?? bases.first {
                overlay.hearSync(of: base)
            }
        }
        checkLayers(of: viewer)
    }

    /// The fusions `viewer` is part of: the view of each fused series, and the
    /// current views it is drawn over.
    private static func fusions(of viewer: ViewerController) -> [(overlay: DCMView, bases: [DCMView])] {
        viewer.sessionGraph.registry.aliveViewers.filter { !$0.horos_windowWillClose && ($0 === viewer || viewer._blendingController.holds($0)) }
            .compactMap { $0.imageView() }.map { (overlay: $0, bases: bases(under: $0)) }.filter { !$0.bases.isEmpty }
    }

    // MARK: - After a message

    /// The base heard the message of `sender`: the series over it goes where
    /// the base went, or stays with the sender when it is fused with that one
    /// too, and the layer over this base is checked.
    func takeOverlayAlong(baseMoved: Bool, after sender: AnyObject?) {
        let told = ViewerFusedPair(overlay, hearing: sender as? DCMView)
        let senderPlacesOverlay = told.map { $0.follows && $0.comparesPlanes } ?? false
        if FusedPairSync.takesOverlayAlong(baseMoved: baseMoved, senderPlacesOverlay: senderPlacesOverlay) {
            overlay.hearSync(of: base)
        } else if senderPlacesOverlay {
            checkLayer()
        }
    }

    /// The series of `overlay` may have moved with the message of `sender`. A
    /// window it is not fused with moved it: it goes back to the series it is
    /// drawn over. Drawn over more than one, it is where the last one that
    /// told is, and the layer of the others is checked.
    static func settle(_ overlay: DCMView, moved: Bool, after sender: AnyObject?) {
        guard let viewer = overlay.windowController() as? ViewerController, viewer.imageView() === overlay, sender !== overlay else { return }
        let bases = viewer.sessionGraph.registry.displayedViewers.filter { $0._blendingController.holds(viewer) }
            .compactMap { $0.imageView() }.filter { $0.blending === overlay }
        guard let first = bases.first else { return }
        // Asked of the sender: a window in full screen is not among the displayed ones.
        if ViewerFusedPair(overlay, hearing: sender as? DCMView) == nil {
            guard FusedPairSync.returnsToBase(moved: moved, bases: bases.count) else { return }
            // The one with the layer is the one it was with. Checks the others when it is done.
            return overlay.hearSync(of: bases.first { !$0.horos_syncOnLocationImpossible } ?? first)
        }
        for base in bases where base !== sender { ViewerFusedPair(overlay, hearing: base)?.checkLayer() }
    }
}

extension DCMView {
    /// The fused view while its series is drawn over the image, by the rule
    /// the drawing goes by. What gives a value of the fused series with the
    /// image asks this one: hidden, that series shows a slice of another
    /// place, and `blending` is still its view.
    @objc final var fusedViewShown: DCMView? {
        PlanarPresentation.drawsFusion(hasFusedSeries: self.blending != nil, locationsInSync: !self.horos_syncOnLocationImpossible,
                                       isKeyView: self.isKeyView, is2DViewer: self.is2DViewer()) ? self.blending : nil
    }
}
