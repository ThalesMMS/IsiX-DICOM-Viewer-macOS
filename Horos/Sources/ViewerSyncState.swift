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

// The synchronization the 2D viewers share, which the former viewer kept in
// globals: the series lock across studies (SYNCSERIES), what the toolbar's
// "Sync" button does (SyncButtonBehaviorIsBetweenStudies) and the viewer an
// image is dragged from for a fusion; and, kept here, where each view stood
// when the series were locked, in each plane, and the pan its own zooms moved, which
// the pan going between viewers leaves out. The process graph makes one; the
// viewers read and write it on the main actor, through
// ViewerSettingsPropagator and ViewerFusion, and the other windows through
// ViewerController's class methods.

/// The synchronization state of the process's 2D viewers.
@MainActor final class ViewerSyncState {

    /// Whether the series of viewers of different studies are locked at their
    /// offsets (SYNCSERIES). Unlocked, they keep none.
    var seriesLocked = false {
        didSet { if !seriesLocked { locks.removeAllObjects() } }
    }

    /// Whether the "Sync" button works between studies: the other displayed
    /// viewers were not all of the key viewer's study when it was worked out.
    /// It is the C global the former plugin SDK published, which a plugin may set.
    var betweenStudies: Bool {
        get { SyncButtonBehaviorIsBetweenStudies.boolValue }
        set { SyncButtonBehaviorIsBetweenStudies = ObjCBool(newValue) }
    }

    /// Where each view stood when the series were locked, in each plane; a
    /// view that is gone leaves no entry behind.
    private let locks = NSMapTable<DCMView, LockEntry>.weakToStrongObjects()
    /// The plane being locked while the series are locked in others already;
    /// nil when a lock takes every view, whatever it shows.
    private var planeBeingLocked: SIMD3<Float>?

    private final class LockEntry {
        var lock = SeriesLock()
        /// The place of the plane its series was shown in when it was locked,
        /// or since. The images of one series may lie in several planes.
        var followed: SeriesLock.Place?
    }

    /// Where `view` stands in the alignment it goes by; nil when the series
    /// were not locked in the plane it was in when `followLockPlace(of:)` asked.
    func lockPlace(of view: DCMView) -> SeriesLock.Place? {
        locks.object(forKey: view)?.followed
    }

    /// Has `view` go by the alignment locked in the plane it shows now, which
    /// this answers; nil when the series were not locked in that plane.
    func followLockPlace(of view: DCMView) -> SeriesLock.Place? {
        guard let entry = locks.object(forKey: view) else { return nil }
        entry.followed = entry.lock.place(inPlaneOf: horosPlaneNormal(view.curDCM))
        return entry.followed
    }

    /// `view`, another tile of the same window, is the one its viewer goes by
    /// from now on, instead of `former`: the lock goes with it.
    func moveLock(from former: DCMView?, to view: DCMView?) {
        guard seriesLocked, let former, let view, former !== view else { return }
        if let entry = locks.object(forKey: former) {
            locks.setObject(entry, forKey: view)
            locks.removeObject(forKey: former)
        }
        if let zoomPan = zoomPan(of: former) { setZoomPan(zoomPan, of: view) }
        view.syncRelativeDiff = former.syncRelativeDiff
        view.syncSeriesIndex = former.syncSeriesIndex
        former.syncSeriesIndex = -1
    }

    /// Whether `other` is locked and shows the plane `view` does.
    func isLocked(_ other: DCMView, inPlaneOf view: DCMView) -> Bool {
        other.syncSeriesIndex != -1 && SeriesLock.isSamePlane(horosPlaneNormal(other.curDCM), horosPlaneNormal(view.curDCM))
    }

    /// Takes the plane `view` shows, the slice offset and the pan (in pixels
    /// of its image) as its place in the alignment being locked. False when
    /// another plane is being locked: it keeps the places it had.
    @discardableResult
    func keepLockPlace(of view: DCMView, offset: Float, pan: CGPoint) -> Bool {
        let normal = horosPlaneNormal(view.curDCM)
        if let planeBeingLocked, !SeriesLock.isSamePlane(planeBeingLocked, normal) { return false }
        let entry = locks.object(forKey: view) ?? LockEntry()
        let place = SeriesLock.Place(normal: normal, offset: offset, pan: pan)
        entry.lock.keep(place)
        entry.followed = place
        locks.setObject(entry, forKey: view)
        return true
    }

    /// Whether the lock was made with `view` in some plane.
    func hasLockPlaces(_ view: DCMView) -> Bool {
        locks.object(forKey: view)?.lock.places.isEmpty == false
    }

    /// `lock`, which has the views keep their places, for the plane `view`
    /// shows alone: the places of all the views in that plane go first, since
    /// offsets taken at two locks do not compare; those in the other planes stay.
    func locking(planeOf view: DCMView, _ lock: () -> Void) {
        let normal = horosPlaneNormal(view.curDCM)
        for case let entry as LockEntry in locks.objectEnumerator() ?? NSEnumerator() { entry.lock.forget(planeOf: normal) }
        planeBeingLocked = normal
        lock()
        planeBeingLocked = nil
    }

    /// What the settings last saw of each view's zoom and pan, and how far the
    /// zooms kept to it have moved its pan; a view that is gone leaves no
    /// entry behind.
    private let zoomPans = NSMapTable<NSView, ZoomPanEntry>.weakToStrongObjects()

    private final class ZoomPanEntry {
        let zoomPan: SettingsPropagation.ZoomPan
        init(_ zoomPan: SettingsPropagation.ZoomPan) { self.zoomPan = zoomPan }
    }

    /// Nil for a view the settings have not seen yet.
    func zoomPan(of view: NSView) -> SettingsPropagation.ZoomPan? {
        zoomPans.object(forKey: view)?.zoomPan
    }

    func setZoomPan(_ zoomPan: SettingsPropagation.ZoomPan, of view: NSView) {
        zoomPans.setObject(ZoomPanEntry(zoomPan), forKey: view)
    }

    /// The viewer fused over each one by position although of another study or
    /// frame of reference, as the user agreed for the two spaces they showed.
    /// It counts while the two are fused; a fusion the application undoes for
    /// a while and makes again is not asked about twice.
    private let acceptedFusions = NSMapTable<ViewerController, AcceptedFusion>.weakToStrongObjects()

    private final class AcceptedFusion {
        weak var overlay: ViewerController?
        let spaces: [String?]
        init(overlay: ViewerController, spaces: [String?]) { (self.overlay, self.spaces) = (overlay, spaces) }
    }

    func isFusionAccepted(of overlay: ViewerController, over base: ViewerController) -> Bool {
        acceptedFusions.object(forKey: base)?.overlay === overlay
    }

    /// Whether the user agreed to it for `spaces`, the study and the frame of
    /// reference of each of the two.
    func isFusionAccepted(of overlay: ViewerController, over base: ViewerController, in spaces: [String?]) -> Bool {
        isFusionAccepted(of: overlay, over: base) && acceptedFusions.object(forKey: base)?.spaces == spaces
    }

    /// `overlay` was fused over `base`: agreed to by position for `spaces`, or nil with nothing to agree to.
    func setFusionAccepted(of overlay: ViewerController, over base: ViewerController, in spaces: [String?]?) {
        acceptedFusions.removeObject(forKey: base)
        if let spaces { acceptedFusions.setObject(AcceptedFusion(overlay: overlay, spaces: spaces), forKey: base) }
    }

    /// How far the user moved the series fused over each viewer, by that
    /// series: in pixels of its image, from where the two images say they are.
    /// It holds for the planes and the patient spaces the two showed; a fusion
    /// the application undoes for a while and makes again has it still.
    private let fusedShifts = NSMapTable<ViewerController, NSMapTable<ViewerController, FusedShift>>.weakToStrongObjects()

    @MainActor private final class FusedShift {
        private let shift: SettingsPropagation.FusedShift, spaces: [String?], normals: [SIMD3<Float>]
        init(_ shift: CGPoint, _ pair: [ViewerController]) {
            self.shift = .init(shift, pixelSpacing: Self.pixelSpacing(pair), rows: Self.rows(pair))
            (spaces, normals) = (Self.spaces(pair), Self.normals(pair))
        }
        /// That of the fused image, which the shift is in pixels of.
        static func pixelSpacing(_ pair: [ViewerController]) -> Double { pair.last?.imageView()?.pixelSpacing ?? 0 }
        static func rows(_ pair: [ViewerController]) -> [SIMD3<Float>] {
            pair.map { viewer in
                var orientation = [Float](repeating: 0, count: 9)
                viewer.imageView()?.curDCM?.orientation(&orientation)
                return SIMD3(orientation[0], orientation[1], orientation[2])
            }
        }
        static func spaces(_ pair: [ViewerController]) -> [String?] {
            pair.flatMap { [$0.studyInstanceUID(), $0.imageView()?.curDCM?.frameofReferenceUID] }
        }
        static func normals(_ pair: [ViewerController]) -> [SIMD3<Float>] { pair.map { horosPlaneNormal($0.imageView()?.curDCM) } }
        func shift(for pair: [ViewerController]) -> CGPoint? {
            guard spaces == Self.spaces(pair), zip(normals, Self.normals(pair)).allSatisfy({ SeriesLock.isSamePlane($0, $1) }) else { return nil }
            return shift.shift(pixelSpacing: Self.pixelSpacing(pair), rows: Self.rows(pair))
        }
    }

    func fusedShift(of overlay: ViewerController, over base: ViewerController) -> CGPoint? {
        fusedShifts.object(forKey: base)?.object(forKey: overlay)?.shift(for: [base, overlay])
    }

    func setFusedShift(_ shift: CGPoint, of overlay: ViewerController, over base: ViewerController) {
        let ofBase = fusedShifts.object(forKey: base) ?? .weakToStrongObjects()
        ofBase.setObject(FusedShift(shift, [base, overlay]), forKey: overlay)
        fusedShifts.setObject(ofBase, forKey: base)
    }

    /// The viewer an image is dragged from, to fuse it with the viewer it is
    /// dropped on; not retained, and nil once that viewer is gone.
    weak var draggedViewer: ViewerController?

    /// Made with the process graph, from any thread.
    nonisolated init() {}
}
