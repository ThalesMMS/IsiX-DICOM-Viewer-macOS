//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXPreferences
import IsiXROI

/// Shows a ROI drawn in one 2D viewer on the other series propagated with it,
/// at the same place in the patient, as it is drawn and changed: the phases of
/// a contrast study side by side get the same region on each, and each copy
/// measures its own series.
///
/// It follows 2D Viewer > Sync & Propagate > Propagate Between Series > ROIs,
/// under the same rules as Position: settings propagated between series, the
/// same study in one frame of reference (a series without one is taken to be
/// in it) or registered series, parallel planes. A viewer of the same series
/// is left alone, since its ROIs are those of the series already.
///
/// The ROI that was drawn leads; the copies follow it. A copy changed by hand
/// stays as it is until the ROI it came from changes again, and a copy deleted
/// in its viewer does not come back in that series. A viewer that shows another
/// series gets a copy there as the ROI changes. Deleting the ROI that was drawn deletes
/// its copies; closing its viewer, or showing another series or plane in it,
/// leaves them where they are.
///
/// Which ROI leads which is written in the ROIs themselves (ROISeriesLink): an
/// undo puts other objects in place of the ROIs of a viewer, and opening the
/// study again reads them from their files. ROIs saved without it are taken
/// for a ROI and its copy when they have one type, name and place. Selecting a
/// ROI looks for its copies, and copies nothing.
@MainActor
@objc(HorosROISeriesPropagation)
public final class ROISeriesPropagation: NSObject {

    @objc public static let defaultsKey = ViewerPreferences.propagateROIsBetweenSeries.name
    private static let shared = ROISeriesPropagation()

    /// Starts following the ROIs. Called once at launch; the defaults are read
    /// at every change, so the menu choice takes effect at once.
    @objc public static func start() {
        _ = shared
    }

    /// The copy of a ROI in one viewer.
    private final class Shown {
        weak var roi: ROI?
        /// Not only its address, which another viewer may have later.
        weak var viewer: ViewerController?
        /// Deleted in that viewer: it is not made again.
        var isDeleted = false
        /// Put where its ROI is since it was found: one only found again may be of a series not related any more.
        var follows = false
        let made = ProcessInfo.processInfo.systemUptime
        init(_ roi: ROI, in viewer: ViewerController) {
            self.roi = roi
            self.viewer = viewer
        }
    }

    /// Where a copy is: a viewer goes on to another series, and what was made or
    /// deleted in the former one says nothing of this one.
    private struct Place: Hashable {
        let viewer: ObjectIdentifier
        let series: String?
    }

    private final class Link {
        let id: UUID
        weak var source: ROI?
        weak var sourceViewer: ViewerController?
        /// The viewer shows another series, or another plane, since: the ROI is
        /// not deleted, it is saved, and leads again once read back there.
        var hasLeft = false
        /// One per viewer and series it was shown in.
        var copies: [Place: Shown] = [:]
        /// The viewers whose copy went with the ROI, and comes back with it.
        var returning: Set<ObjectIdentifier> = []
        /// The ROI as its copies have it.
        var look: Look?
        init(_ id: UUID = UUID()) { self.id = id }
    }

    /// What the copies of a ROI take from it.
    private struct Look: Equatable {
        let image: ObjectIdentifier?
        let outline: [NSPoint]
        let name: String?
        let colour: [UInt16]
        let thickness: Float, opacity: Float
        var isLocked: Bool

        @MainActor init(_ roi: ROI) {
            image = (roi.pix as DCMPix?).map(ObjectIdentifier.init)
            outline = ROISeriesPropagation.outline(of: roi)
            name = roi.name
            colour = [roi.rgbcolor.red, roi.rgbcolor.green, roi.rgbcolor.blue]
            (thickness, opacity, isLocked) = (roi.thickness, roi.opacity, roi._locked)
        }
    }

    private var links: [UUID: Link] = [:]
    private var updating = false

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(roiChanged(_:)), name: .OsirixROIChange, object: nil)
        center.addObserver(self, selector: #selector(roiAdded(_:)), name: .OsirixAddROI, object: nil)
        center.addObserver(self, selector: #selector(roiRemoved(_:)), name: .OsirixRemoveROI, object: nil)
        center.addObserver(self, selector: #selector(roisRestored(_:)), name: ViewerUndoQueue.restoredROIs, object: nil)
    }

    /// The viewer is about to let go of its series, whose ROIs are announced
    /// as removed. What keeps one of them past the change lets go of it when
    /// the viewer already shows the other series, and an undo there has none of
    /// them either: neither is a ROI deleted. The copies in it are saved and
    /// found again by their link once read back there; only those the user
    /// deleted are remembered, not to be made again.
    static func seriesLeaves(_ viewer: ViewerController) {
        for link in shared.links.values {
            if link.sourceViewer === viewer { link.hasLeft = true }
            link.copies = link.copies.filter { $0.value.viewer !== viewer || $0.value.isDeleted }
        }
    }

    private var isOn: Bool {
        let preferences = PreferencesSource.process.preferences
        return preferences[ViewerPreferences.propagateROIsBetweenSeries] && preferences[ViewerPreferences.copySettings]
    }

    private static func rectKind(of type: ToolMode) -> ROISeriesTransfer.RectKind? {
        switch type {
        case .tOval: return .centreAndRadii
        case .tROI: return .cornerAndExtent
        case .t2DPoint, .tText: return .point
        case .tMesure, .tOPolygon, .tCPolygon, .tAngle, .tArrow, .tPencil, .tAxis, .tDynAngle: return .pointsOnly
        // Brushes are bitmaps, layers images, 3D points belong to volumes.
        default: return nil
        }
    }

    private static func outline(of roi: ROI) -> [NSPoint] {
        guard let kind = rectKind(of: roi.type) else { return [] }
        let points = kind == .pointsOnly ? (roi.points as NSArray? ?? NSArray()).compactMap { ($0 as? MyPoint)?.point } : []
        return ROISeriesTransfer.outline(points: points, rect: roi.rect, kind: kind)
    }

    // MARK: - Notifications

    @objc private func roiChanged(_ note: Notification) {
        guard !updating, isOn, let roi = note.object as? ROI,
              Self.rectKind(of: roi.type) != nil,
              let view = roi.curView, view.is2DViewer(),
              // The marker of a two-click Length's first point is the view's
              // own hint, not a ROI of the series: copied, it showed the hint
              // as a point with coordinates in the other viewers.
              roi !== view.horos_lengthPendingMarker,
              let viewer = view.windowController() as? ViewerController, !viewer.windowWillClose(),
              // An undo tells of every ROI it puts back: roisRestored has them all.
              viewer !== ViewerUndoQueue.restoring
        else { return }
        updating = true
        defer { updating = false }
        pruneLinks()
        guard let link = link(of: roi, in: viewer) else { return }
        let isSelection = note.userInfo?[OsirixROIChangeUserInfoChangeKey] as? String == OsirixROIChangeUserInfoROIModeValue
        for other in Self.viewers(besides: viewer) {
            guard show(roi, from: viewer, in: other, link: link, creating: !isSelection) else { return }
        }
        if isSelection, var look = link.look {
            look.isLocked = roi._locked
            link.look = look
        } else {
            link.look = Look(roi)
        }
    }

    /// A ROI pasted has the link of the one that was copied, and is another
    /// ROI wherever it is pasted: it loses it at once, before the states of an
    /// undo and its file have it. One just drawn is told of too, and may lead
    /// its copies already.
    @objc private func roiAdded(_ note: Notification) {
        guard let roi = note.userInfo?["ROI"] as? ROI, let tie = roi.seriesTie?.link else { return }
        if let link = links[tie.id], link.source === roi || link.copies.values.contains(where: { $0.roi === roi }) { return }
        roi.seriesTie = nil
    }

    @objc private func roiRemoved(_ note: Notification) {
        guard !updating, let roi = note.object as? ROI, let tie = roi.seriesTie?.link, let link = links[tie.id] else { return }
        switch tie {
        case .source:
            // Closing the viewer releases its ROIs too; their copies stay.
            guard link.source == nil || link.source === roi,
                  let viewer = link.sourceViewer, !viewer.windowWillClose(), viewer !== ViewerUndoQueue.restoring,
                  // Its series left: only one read back since is deleted.
                  !link.hasLeft || Self.lists(roi, in: viewer) else { return }
            link.hasLeft = false
            updating = true
            defer { updating = false }
            withdraw(link)
        case .copy:
            // One read from an archive only to compare it has no view.
            guard let viewer = roi.curView?.windowController() as? ViewerController, !viewer.windowWillClose(),
                  viewer !== ViewerUndoQueue.restoring else { return }
            // One back with its series is in the link once it or its ROI is
            // touched: deleted before that, as with every ROI of the series,
            // it is deleted all the same.
            let known = shown(of: link, in: viewer)
            guard known.map({ $0.roi == nil || $0.roi === roi }) ?? Self.lists(roi, in: viewer) else { return }
            let deleted = known ?? Shown(roi, in: viewer)
            deleted.isDeleted = true
            link.copies[Self.place(of: viewer)] = deleted
        }
    }

    /// An undo or a redo put other objects in place of every ROI of a viewer.
    /// The links go on with them, and only a ROI that is not as its copies
    /// have it, or that left or came back, changes the other viewers.
    @objc private func roisRestored(_ note: Notification) {
        guard !updating, let viewer = note.object as? ViewerController, let rois = note.userInfo?["rois"] as? [ROI] else { return }
        let recorded = note.userInfo?["recorded"] as? TimeInterval ?? .infinity
        updating = true
        defer { updating = false }
        var tied: [ROISeriesLink: ROI] = [:]
        for roi in rois {
            if let link = roi.seriesTie?.link, tied[link] == nil { tied[link] = roi }
        }
        for link in Array(links.values) {
            if link.sourceViewer === viewer {
                if let roi = tied[.source(link.id)] {
                    link.source = roi
                    link.hasLeft = false
                    let look = Look(roi), hasChanged = isOn && look != link.look, returning = link.returning
                    for other in Self.viewers(besides: viewer) where hasChanged || returning.contains(ObjectIdentifier(other)) {
                        _ = show(roi, from: viewer, in: other, link: link, creating: true)
                    }
                    link.returning = []
                    if hasChanged { link.look = look }
                } else if !link.hasLeft {
                    withdraw(link)
                }
            } else if let shown = shown(of: link, in: viewer) {
                if let roi = tied[.copy(of: link.id)] {
                    shown.roi = roi
                    shown.isDeleted = false
                } else if !shown.isDeleted {
                    if recorded < shown.made, let source = link.source, let from = link.sourceViewer {
                        // It is no part of what was undone: the state is older than the copy.
                        link.copies[Self.place(of: viewer)] = nil
                        _ = show(source, from: from, in: viewer, link: link, creating: true)
                    } else {
                        shown.isDeleted = true
                    }
                }
            }
        }
    }

    // MARK: - Links

    private static func viewers(besides viewer: ViewerController) -> [ViewerController] {
        ((ViewerController.getDisplayed2DViewers() as NSArray?) ?? NSArray()).compactMap { $0 as? ViewerController }.filter { $0 !== viewer }
    }

    /// A link is of no use once its ROI, its viewer and its copies are gone.
    private func pruneLinks() {
        links = links.filter { _, link in link.sourceViewer != nil || link.copies.values.contains { $0.roi != nil } }
    }

    private static func place(of viewer: ViewerController) -> Place {
        Place(viewer: ObjectIdentifier(viewer), series: seriesUID(viewer))
    }

    private func shown(of link: Link, in viewer: ViewerController) -> Shown? {
        link.copies[Self.place(of: viewer)].flatMap { $0.viewer === viewer ? $0 : nil }
    }

    /// The link `roi` leads, with nothing in it before it is propagated; nil
    /// for a copy, which follows. A ROI pasted has the link of the one that was
    /// copied, which goes on with it: the ROI pasted is another one.
    private func link(of roi: ROI, in viewer: ViewerController) -> Link? {
        let new = Link()
        (new.source, new.sourceViewer) = (roi, viewer)
        guard let tie = roi.seriesTie?.link else { return new }
        let link = links[tie.id] ?? Link(tie.id)
        switch tie {
        case .source:
            if link.source !== roi {
                if Self.isLed(link) || Self.roi(in: viewer, besides: roi, where: { $0.id == tie.id }) != nil {
                    roi.seriesTie = nil
                    return new
                }
                (link.source, link.sourceViewer, link.hasLeft) = (roi, viewer, false)
                links[link.id] = link
            }
            return link
        case .copy:
            let known = shown(of: link, in: viewer)?.roi
            if known === roi { return nil }
            if known.map({ Self.lists($0, in: viewer) }) ?? (Self.roi(in: viewer, besides: roi, where: { $0.id == tie.id }) != nil) {
                roi.seriesTie = nil
                return new
            }
            link.copies[Self.place(of: viewer)] = Shown(roi, in: viewer)
            links[link.id] = link
            return nil
        }
    }

    /// Gives `roi` its link, which the states of it already recorded for an
    /// undo have too.
    private static func tie(_ roi: ROI, _ link: ROISeriesLink) {
        if let tie = roi.seriesTie, tie.link == nil {
            tie.link = link
        } else if roi.seriesTie?.link != link {
            roi.seriesTie = ROISeriesTie(link)
        }
    }

    private static func lists(of viewer: ViewerController) -> [NSMutableArray] {
        (0..<Int(max(viewer.horos_maxMovieIndex, 1))).flatMap { movie in
            ((viewer.horos_roiList(at: movie) as NSArray?) ?? NSArray()).compactMap { $0 as? NSMutableArray }
        }
    }

    private static func lists(_ roi: ROI, in viewer: ViewerController) -> Bool {
        lists(of: viewer).contains { $0.indexOfObjectIdentical(to: roi) != NSNotFound }
    }

    /// Whether the ROI that leads is in a viewer that stays open.
    private static func isLed(_ link: Link) -> Bool {
        guard let source = link.source, let viewer = link.sourceViewer, !viewer.windowWillClose() else { return false }
        return lists(source, in: viewer)
    }

    /// A ROI of the viewer, other than `roi`, whose link `matches`.
    private static func roi(in viewer: ViewerController, besides roi: ROI? = nil, where matches: (ROISeriesLink) -> Bool) -> ROI? {
        for list in lists(of: viewer) {
            for case let listed as ROI in list where listed !== roi {
                if let link = listed.seriesTie?.link, matches(link) { return listed }
            }
        }
        return nil
    }

    /// The copies of a ROI that left its viewer leave theirs.
    private func withdraw(_ link: Link) {
        link.source = nil
        for (place, shown) in link.copies {
            guard !shown.isDeleted, let roi = shown.roi else { continue }
            remove(roi)
            link.copies[place] = nil
            link.returning.insert(place.viewer)
        }
    }

    // MARK: - Copies

    private static func studyUID(_ viewer: ViewerController) -> String? {
        ((viewer.fileList() as NSArray?)?.firstObject as? NSObject)?.value(forKeyPath: "series.study.studyInstanceUID") as? String
    }

    private static func seriesUID(_ viewer: ViewerController) -> String? {
        ((viewer.fileList() as NSArray?)?.firstObject as? NSObject)?.value(forKeyPath: "series.seriesInstanceUID") as? String
    }

    /// Whether a position in the patient is one place in both images: those of
    /// a patient moved between two series of the study (supine and prone) are
    /// in two frames of reference.
    private static func sharesPatientSpace(_ viewer: ViewerController, _ pix: DCMPix, with other: ViewerController, _ otherPix: DCMPix) -> Bool {
        if other.registeredViewer() === viewer || viewer.registeredViewer() === other { return true }
        return ViewerReferenceLines.sameThreeDWorld(destinationFrame: otherPix.frameofReferenceUID, sourceFrame: pix.frameofReferenceUID,
                                                    destinationStudy: studyUID(other), sourceStudy: studyUID(viewer),
                                                    useFrameOfReference: PreferencesSource.process.preferences[ViewerPreferences.useFrameofReferenceUID])
    }

    /// Puts the copy of `roi` in `other` where the ROI is, making it when there
    /// is none; without `creating`, only finds the copy there is. False when
    /// `roi` turns out to be itself the copy of a ROI of `other`.
    private func show(_ roi: ROI, from viewer: ViewerController, in other: ViewerController, link: Link, creating: Bool) -> Bool {
        guard !other.windowWillClose(), Self.seriesUID(other) != Self.seriesUID(viewer),
              let sourcePix = roi.pix, let kind = Self.rectKind(of: roi.type) else { return true }
        let otherKey = Self.place(of: other), shown = shown(of: link, in: other)
        let target = place(roi, sourcePix: sourcePix, in: other, kind: kind)
        let lists = other.horos_roiList(at: Int(other.horos_curMovieIndex))
        let list = target.flatMap { target in lists.flatMap { target.index < $0.count ? $0[target.index] as? NSMutableArray : nil } }

        var found = shown?.roi
        if let copy = found, list?.indexOfObjectIdentical(to: copy) ?? NSNotFound == NSNotFound, !Self.lists(copy, in: other) { found = nil }
        if found == nil, roi.seriesTie?.link != nil { found = Self.roi(in: other) { $0 == .copy(of: link.id) } }
        // Deleted there: the copies that left with their series are not in the link any more.
        if found == nil, shown != nil { return true }

        let image = target?.pix ?? other.horos_pixList(at: Int(other.horos_curMovieIndex))?.firstObject as? DCMPix
        let isRelated = image.map { Self.sharesPatientSpace(viewer, sourcePix, with: other, $0) } ?? false
        guard let target, let list, isRelated else {
            // A copy read from a file stays when the series only are not
            // related any more, as registered series opened again.
            if creating, let found, isRelated || shown?.follows == true {
                remove(found)
                link.copies[otherKey] = nil
            }
            return true
        }

        if found == nil {
            switch untied(roi, from: viewer, in: other, list: list, target: target, kind: kind) {
            case .copy(let copy): found = copy
            case .source: return false
            case nil: break
            }
        }
        guard creating || found != nil else { return true }

        let copy: ROI
        if let found {
            copy = found
            // The ROI it follows moved to another plane.
            if creating, list.indexOfObjectIdentical(to: copy) == NSNotFound {
                for listed in Self.lists(of: other) { listed.remove(copy) }
                list.add(copy)
            }
        } else {
            guard let made = roi.copy() as? ROI else { return true }
            copy = made
            copy.isAliased = false
            copy.roImode = Int(ROI_sleep)
            list.add(copy)
        }
        Self.tie(copy, .copy(of: link.id))
        Self.tie(roi, .source(link.id))
        links[link.id] = link
        if let shown, shown.roi === copy {
            shown.isDeleted = false
        } else {
            link.copies[otherKey] = Shown(copy, in: other)
        }
        guard creating else {
            // Selected: the lock, which changes without a notice, may be another since.
            if let look = link.look, look.isLocked != roi._locked { copy.locked = roi._locked }
            return true
        }

        link.copies[otherKey]?.follows = true
        let pix = target.pix
        copy.pix = pix
        copy.curView = other.imageView()
        copy.pixelSpacingX = pix.pixelSpacingX
        copy.pixelSpacingY = pix.pixelSpacingY
        copy.imageOrigin = DCMPix.originCorrected(accordingToOrientation: pix)
        copy.name = roi.name
        copy.rgbcolor = roi.rgbcolor
        copy.thickness = roi.thickness
        copy.opacity = roi.opacity
        // Following is not an edit: a locked copy, which takes no points,
        // moves too, and then has the lock of the ROI. A hidden ROI answers
        // that it is locked whatever its lock.
        copy.locked = false
        if kind == .pointsOnly {
            copy.points = target.points
        } else {
            copy.rect = target.rect
        }
        copy.locked = roi._locked
        copy.recompute()
        other.imageView()?.needsDisplay = true
        return true
    }

    private enum Untied { case copy(ROI), source }

    /// The ROI on `list` of the type and the name of `roi` where its copy
    /// would be, when nothing says whose it is: one saved by a version that
    /// did not write the link, or whose ROI is gone. When it leads a ROI that
    /// `viewer` lacks, `roi` is that one.
    private func untied(_ roi: ROI, from viewer: ViewerController, in other: ViewerController, list: NSMutableArray,
                        target: Placement, kind: ROISeriesTransfer.RectKind) -> Untied? {
        let outline = ROISeriesTransfer.outline(points: target.points.compactMap { ($0 as? MyPoint)?.point }, rect: target.rect, kind: kind)
        for case let same as ROI in list where same.type == roi.type && same.name == roi.name
            && ROISeriesTransfer.isSamePlace(outline, Self.outline(of: same)) {
            switch same.seriesTie?.link {
            case nil:
                return .copy(same)
            case .copy(let id):
                if let link = links[id], Self.isLed(link) { continue }
                return .copy(same)
            case .source(let id):
                guard roi.seriesTie?.link == nil, Self.roi(in: viewer, where: { $0.id == id }) == nil else { continue }
                let owner = links[id] ?? Link(id)
                if owner.source == nil { (owner.source, owner.sourceViewer) = (same, other) }
                Self.tie(roi, .copy(of: id))
                owner.copies[Self.place(of: viewer)] = Shown(roi, in: viewer)
                links[id] = owner
                return .source
            }
        }
        return nil
    }

    private struct Placement {
        let index: Int
        let pix: DCMPix
        let points: NSMutableArray
        let rect: NSRect
    }

    /// Where the ROI falls in the other viewer's series, or nil when it falls
    /// outside it or on a plane that is not parallel.
    private func place(_ roi: ROI, sourcePix: DCMPix, in other: ViewerController, kind: ROISeriesTransfer.RectKind) -> Placement? {
        let movie = Int(other.horos_curMovieIndex)
        guard let pixList = other.horos_pixList(at: movie) as NSArray?, pixList.count > 0 else { return nil }
        let images = pixList.compactMap { $0 as? DCMPix }
        guard images.count == pixList.count else { return nil }

        let sourcePoints = kind == .pointsOnly ? (roi.points as NSArray? ?? NSArray()).compactMap { ($0 as? MyPoint)?.point } : []
        let anchors = kind == .pointsOnly ? sourcePoints : [roi.rect.origin]
        guard !anchors.isEmpty else { return nil }

        // A ROI's points are counted from the corner of the first pixel, whose
        // centre the image's position gives.
        func patient(_ p: NSPoint) -> [Double] {
            var d = [Double](repeating: 0, count: 3)
            sourcePix.convertDoubleX(Double(p.x), pixY: Double(p.y), toDICOMCoords: &d, pixelCenter: sourcePix.originIsFirstPixelCentre)
            return d
        }
        func local(_ d: [Double], on pix: DCMPix) -> [Double] {
            var patient = d
            var s = [Double](repeating: 0, count: 3)
            pix.convertDICOMCoordsDouble(&patient, toSliceCoords: &s, pixelCenter: pix.originIsFirstPixelCentre)
            return s
        }

        let centre = anchors.reduce(NSPoint.zero) { NSPoint(x: $0.x + $1.x / CGFloat(anchors.count), y: $0.y + $1.y / CGFloat(anchors.count)) }
        let centrePatient = patient(centre)
        let first = images[0]
        let spacing = max(first.sliceThickness, abs(first.sliceInterval))
        let tolerance = (spacing > 0 ? spacing / 2 : 0.5) + 0.01
        let current = Int(other.imageView()?.curImage ?? 0)
        guard let index = ROISeriesTransfer.targetImage(distances: images.map { local(centrePatient, on: $0)[2] },
                                                         current: current, tolerance: tolerance) else { return nil }
        let pix = images[index]

        func map(_ p: NSPoint) -> NSPoint {
            let s = local(patient(p), on: pix)
            let sx = pix.pixelSpacingX != 0 ? pix.pixelSpacingX : 1
            let sy = pix.pixelSpacingY != 0 ? pix.pixelSpacingY : 1
            return NSPoint(x: s[0] / sx, y: s[1] / sy)
        }

        // A ROI kept as a rectangle has one anchor, which is at one depth on
        // any plane: its plane is probed along both axes of its image.
        let probe = kind == .pointsOnly ? anchors :
            ROISeriesTransfer.planeProbe(rect: roi.rect, spacingX: sourcePix.pixelSpacingX, spacingY: sourcePix.pixelSpacingY)
        let depths = probe.map { local(patient($0), on: pix)[2] }
        guard ROISeriesTransfer.isFlat(depths: depths, tolerance: tolerance) else { return nil }

        let points = NSMutableArray()
        for p in sourcePoints { points.add(MyPoint(point: map(p))) }
        return Placement(index: index, pix: pix, points: points, rect: ROISeriesTransfer.mapRect(roi.rect, kind: kind, map: map))
    }

    private func remove(_ copy: ROI) {
        guard let viewer = copy.curView?.windowController() as? ViewerController else { return }
        for list in Self.lists(of: viewer) { list.remove(copy) }
        viewer.imageView()?.needsDisplay = true
    }
}
