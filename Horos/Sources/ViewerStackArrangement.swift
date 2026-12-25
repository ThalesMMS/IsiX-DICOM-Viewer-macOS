//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import IsiXImaging

/// The arrangement of a 2D viewer's slices along their normal, from every
/// slice, once -computeIntervalFlipNow: has settled the stack's direction.
///
/// A 3D reconstruction builds its volume from the first slice up, at one
/// interval. A stack still out of order along its normal is sorted when the
/// viewer flips now, unless Sort By gave it that order - a CT sorted by
/// acquisition date whose first slices share the time of one rotation, two
/// acquisitions numbered alike - and a stack in order gets the mean interval, from its first slice to its last, where the
/// step from slice 1 to 2 measured one gap, or one rounding of the positions.
/// The order is IsiXImaging's SliceStackOrder; here the viewer's slices, files
/// and ROIs are moved.
@MainActor struct ViewerStackArrangement {

    unowned let viewer: ViewerController

    /// The order of `slices` along their normal.
    func order(of slices: [DCMPix]) -> SliceStackOrder {
        SliceStackOrder(origins: slices.map(Self.origin), orientations: slices.map(Self.orientation))
    }

    // A missing position can have been replaced by a synthetic origin long
    // before the user asks for MPR. Keep the source with the frame's list,
    // which survives a flip and goes away when the series is replaced.
    private enum Rule { case spacing, intervalSign, manual }
    private static var ruleKey: UInt8 = 0

    private func rule(_ frame: Int) -> Rule? {
        guard let list = viewer.horos_pixList(at: frame) else { return nil }
        return objc_getAssociatedObject(list, &Self.ruleKey) as? Rule
    }

    private func record(_ rule: Rule?, frame: Int) {
        guard let list = viewer.horos_pixList(at: frame) else { return }
        objc_setAssociatedObject(list, &Self.ruleKey, rule, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    func recordManualPositions() {
        for frame in 0..<viewer.horos_movieCount { record(.manual, frame: frame) }
    }

    /// Whether the slices are where the user typed, and not where their files say.
    var hasManualPositions: Bool {
        (0..<viewer.horos_movieCount).contains { rule($0) == .manual }
    }

    /// The slices were read again from their files.
    func forgetManualPositions() {
        for frame in 0..<viewer.horos_movieCount where rule(frame) == .manual { record(nil, frame: frame) }
    }

    /// A new launch can be refused before computing any interval. Retain
    /// origin provenance but do not attribute an earlier flip to this launch.
    func beginReconstruction() {
        for frame in 0..<viewer.horos_movieCount where rule(frame) == .intervalSign {
            record(nil, frame: frame)
        }
    }

    // The mark of an order chosen with Sort By, which goes away with the list as the rule does.
    private static var chosenOrderKey: UInt8 = 0

    /// Whether the slices are in an order chosen with Sort By.
    var hasChosenOrder: Bool {
        (0..<viewer.horos_movieCount).contains { frame in
            viewer.horos_pixList(at: frame).map { objc_getAssociatedObject($0, &Self.chosenOrderKey) != nil } ?? false
        }
    }

    /// The slices are in an order chosen with Sort By, in which they stay
    /// until something takes them as a volume. A slab fuses each slice with
    /// the ones beside it, which such an order may take from all over the
    /// series: one that is on goes off.
    func keepChosenOrder() {
        for list in (0..<viewer.horos_movieCount).compactMap({ viewer.horos_pixList(at: $0) }) {
            objc_setAssociatedObject(list, &Self.chosenOrderKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        if viewer.horos_activatedFusion?.state == .on, case .unordered = order(of: viewer.horos_pixArray(Int(viewer.horos_curMovieIndex))).arrangement {
            viewer.setFusionMode(0)
        }
    }

    func forgetChosenOrder() {
        for list in (0..<viewer.horos_movieCount).compactMap({ viewer.horos_pixList(at: $0) }) {
            objc_setAssociatedObject(list, &Self.chosenOrderKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }

    /// Only record a fallback when the actual computation applies it.
    /// In particular the second and third slices may change after a flip.
    func recordDirection(order: SliceStackOrder?, correction: SliceIntervalCorrection, sameSize: Bool) {
        let frame = Int(viewer.horos_curMovieIndex)
        if correction.stacksWithoutPosition {
            record(.spacing, frame: frame)
        } else if correction.flipsNow, rule(frame) != .manual, rule(frame) != .spacing {
            let usedSign = sameSize && order?.uncertainty != nil && correction.interval.isFinite && correction.interval != 0
            record(usedSign ? .intervalSign : nil, frame: frame)
        }
    }

    /// Called only at reconstruction entry. Check all frames independently,
    /// after the volume eligibility checks have had a chance to fix scouts.
    /// A slice whose file a shared database did not give has the orientation
    /// and the position every image starts with, which are not its own: the
    /// others are judged. The launcher says how many are missing.
    func warning() -> String? {
        for frame in 0..<viewer.horos_movieCount {
            let all = viewer.horos_pixArray(frame), slices = all.filter { !$0.lacksSharedFile }
            let isWhole = slices.count == all.count
            guard isWhole || slices.count > 1 else { continue }
            let applied = rule(frame)
            let stack = order(of: slices)
            var cause = stack.uncertainty
            if applied != .manual, cause != .missingOrientation, cause != .inconsistentOrientation,
               (applied == .spacing && isWhole) || slices.contains(where: { !$0.isOriginDefined }) {
                cause = .insufficientGeometry
            }
            guard let cause else { continue }
            let reason: String
            switch cause {
            case .missingOrientation:
                reason = NSLocalizedString("Slice orientation is missing.", comment: "")
            case .inconsistentOrientation:
                reason = NSLocalizedString("Slice orientations differ.", comment: "")
            case .repeatedPosition:
                reason = NSLocalizedString("Multiple slices share the same position.", comment: "")
            case .insufficientGeometry:
                reason = NSLocalizedString("There is insufficient geometry to order these slices.", comment: "")
            }
            let criterion: String
            switch applied {
            case .spacing:
                criterion = NSLocalizedString("Positions were estimated from the spacing between slices.", comment: "")
            case .intervalSign:
                criterion = NSLocalizedString("The sign of a single slice interval determined the direction.", comment: "")
            case .manual:
                criterion = NSLocalizedString("The positions were entered manually.", comment: "")
            case nil:
                criterion = NSLocalizedString("The current order cannot be verified from slice positions.", comment: "")
            }
            let prefix = viewer.horos_movieCount > 1
                ? String(format: NSLocalizedString("Frame %ld", comment: ""), frame + 1) + " · " : ""
            return prefix + reason + " " + criterion
        }
        return nil
    }

    /// Gives every slice of every movie frame `interval`.
    func setSliceInterval(_ interval: Double) {
        for x in 0..<viewer.horos_movieCount {
            for pix in viewer.horos_pixArray(x) { pix.sliceInterval = interval }
        }
    }

    /// Sorts a stack out of order when `flipNow`, unless the user chose its
    /// order; gives a stack in order the interval a volume of it is built with.
    func arrange(flipNow: Bool) {
        let current = Int(viewer.horos_curMovieIndex)
        let slices = viewer.horos_pixArray(current), stack = order(of: slices)
        if flipNow, case .unordered = stack.arrangement {
            // The step from one slice shown to the next is not the distance between slices.
            guard !hasChosenOrder else { return setSliceInterval(stack.meanInterval3D) }
            ViewerUndoQueue.keepingRedo(in: viewer) { sortAlongNormal() }
            setSliceInterval(order(of: viewer.horos_pixArray(current)).meanInterval3D)
            ViewerThickSlab(viewer: viewer, preferences: viewer.sessionGraph.preferences).imagesMoved()
            NSLog("---- slices sorted along their normal for a 3D reconstruction")
            return
        }
        // Slices of several sizes that descend are not reversed and have no interval.
        guard let measured = slices.first?.sliceInterval, measured != 0 else { return }
        let interval = stack.volumeInterval(measured: measured)
        if interval != measured { setSliceInterval(interval) }
    }

    /// Sorts each movie frame whose slices are out of order along their
    /// normal, by its own positions: its volume buffer, slices, files, ROIs
    /// and ROIs as read move together, as -reverseSeries: moves them. The
    /// image on screen stays on screen.
    private func sortAlongNormal() {
        let current = Int(viewer.horos_curMovieIndex)
        let shown = Int(viewer.horos_imageView?.curImage ?? 0)
        var places: [Int]?
        for x in 0..<viewer.horos_movieCount {
            let slices = viewer.horos_pixArray(x)
            guard case .unordered(let sorting) = order(of: slices).arrangement, let pixList = viewer.horos_pixList(at: x),
                  let first = slices.first, let volume = first.fImage,
                  slices.allSatisfy({ $0.pheight == first.pheight && $0.pwidth == first.pwidth }) else { continue }
            let count = sorting.count, sliceFloats = first.pwidth * first.pheight
            SliceStack.reorderSlices(volume, order: sorting, sliceFloatCount: sliceFloats)
            for (place, slice) in sorting.enumerated() { slices[slice].relocatePixels(to: volume + place * sliceFloats) }
            for list in [pixList, viewer.horos_fileList(at: x), viewer.horos_roiList(at: x), viewer.horos_copyRoiList(at: x)] {
                guard let list, list.count == count else { continue }
                list.setArray(sorting.map { list.object(at: $0) })
            }
            for i in 0..<count {
                guard let pix = pixList.object(at: i) as? DCMPix else { continue }
                viewerSetArrayPix(pix, pixList, Int(truncatingIfNeeded: i))
                pix.id = i
            }
            let moves = SliceStackOrder.inverse(of: sorting)
            slicesMoved(frame: x, to: moves)
            if x == current { places = moves }
        }

        guard let places else { return }
        if places.indices.contains(viewer.horos_subCtrlMaskID) { viewer.horos_subCtrlMaskID = places[viewer.horos_subCtrlMaskID] }
        if places.indices.contains(shown) {
            viewer.horos_imageView?.setIndex(Int(truncatingIfNeeded: places[shown]))
            viewer.adjustSlider()
        }
    }

    /// The slices of movie frame `frame` were moved among themselves, the one
    /// at `i` to `places[i]`: what knows them by their position follows, the
    /// ROIs shown on every image and the states to undo or do again.
    func slicesMoved(frame: Int, to places: [Int]) {
        moveAliases(frame: frame, to: places)
        ViewerUndoQueue.slicesMoved(in: viewer, movie: frame, to: places) { Self.moveAliases(in: $0, to: places) }
    }

    /// The slices of movie frame `frame` moved with their ROIs, the one at `i`
    /// to `places[i]`. A ROI shown on every image knows by its position the
    /// one it was drawn on, which it is saved and exported with: it follows
    /// that image, once, though it is in the list of every slice. One that an
    /// earlier time point has too, propagated there, moved with that one.
    func moveAliases(frame: Int, to places: [Int]) {
        func slices(_ frame: Int) -> [[Any]] { (viewer.horos_roiList(at: frame) ?? []).map { $0 as? [Any] ?? [] } }
        Self.moveAliases(in: slices(frame), to: places, except: (0..<frame).flatMap(slices))
    }

    private static func moveAliases(in slices: [[Any]], to places: [Int], except moved: [[Any]] = []) {
        var moved = Set(moved.joined().map { ObjectIdentifier($0 as AnyObject) })
        for rois in slices {
            for case let roi as ROI in rois where roi.isAliased && moved.insert(ObjectIdentifier(roi)).inserted {
                let home = Int(roi.originalIndexForAlias)
                if places.indices.contains(home) { roi.originalIndexForAlias = Int32(places[home]) }
            }
        }
    }

    private static func origin(_ pix: DCMPix) -> [Double] {
        [pix.originX, pix.originY, pix.originZ]
    }

    private static func orientation(_ pix: DCMPix) -> [Double] {
        var vectors = [Double](repeating: 0, count: 9)
        pix.orientationDouble(&vectors)
        return vectors
    }
}
