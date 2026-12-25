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
import IsiXROI
import simd

extension MSKMeasurement {
    var displayName: String {
        let name = NSLocalizedString(title, comment: "")
        guard let variant else { return name }
        return name + " · " + NSLocalizedString(variant, comment: "")
    }

    func label(for result: MSKResult) -> String {
        let value = result.value.formatted(.number.precision(.fractionLength(decimals)))
        let suffix = result.unit.isEmpty || result.unit == "°" ? result.unit : " " + result.unit
        let warning = !result.calibrated && result.unit != "px"
            ? " · " + NSLocalizedString("Uncalibrated, assumes square pixels", comment: "") : ""
        return displayName + "  " + value + suffix + warning
    }
}

/// A snapshot of one group in one time point. Never retains ROI lists across
/// events. An undo, a paste or a reload can replace the objects in them.
@MainActor struct ViewerMSKConstruction {
    typealias Session = MSKROILink.Session
    struct Member {
        let roi: ROI
        let slice: Int
        let link: MSKROILink
    }

    let session: Session
    let protocolInfo: MSKMeasurement
    private let viewer: ViewerController
    private let view: DCMView
    private let movie: Int
    private let slices: ViewerROISlices
    private let imageAt: (Int) -> DCMPix?
    private let members: [Member]
    let landmarks: [Member]
    let next: Int?
    let ambiguous: Bool
    private let planes: [ROISlicePlane]
    let result: MSKResult?

    init?(_ viewer: ViewerController, movie: Int, session: Session) {
        guard !viewer.windowWillClose(), let view = viewer.horos_imageView,
              let info = MSKMeasurement.named(session.protocolID),
              let images = viewer.horos_pixList(at: movie),
              let slices = ViewerROISlices(viewer, movie: movie) else { return nil }
        self.viewer = viewer
        self.view = view
        self.session = session
        self.movie = movie
        self.protocolInfo = info
        func image(at slice: Int) -> DCMPix? {
            guard slice >= 0, slice < images.count else { return nil }
            return images[slice] as? DCMPix
        }
        self.imageAt = image(at:)
        self.slices = slices
        var found = [Member]()
        for slice in 0..<slices.count {
            for roi in slices.rois(at: slice) {
                guard let link = roi.mskLink, link.session == session else { continue }
                switch (link.role, roi.type) {
                case (.landmark, .t2DPoint), (.guide, .tMesure), (.guide, .tOval), (.result, .tText):
                    found.append(Member(roi: roi, slice: slice, link: link))
                default: break
                }
            }
        }
        members = found
        let points = found.filter { $0.link.role == .landmark }.sorted { $0.link.index < $1.link.index }
        landmarks = points
        let indices = Set(points.map(\.link.index))
        // A partially pasted or duplicated set must never be allowed to
        // redirect edits, cleanup, or calculations to the wrong landmarks.
        ambiguous = Set(found.map(\.link)).count != found.count || !indices.isSubset(of: info.steps.indices)
        next = info.steps.indices.first { !indices.contains($0) }
        var planes = [ROISlicePlane]()
        if !ambiguous, next == nil, let inputs = Self.geometry(points, imageAt: imageAt, info: info, planes: &planes) {
            result = info.compute(inputs)
        } else {
            result = nil
        }
        self.planes = planes
    }

    private static func geometry(_ points: [Member], imageAt: (Int) -> DCMPix?, info: MSKMeasurement,
                                 planes: inout [ROISlicePlane]) -> [MSKLandmark]? {
        var inputs = [MSKLandmark]()
        let several = Set(points.map(\.slice)).count > 1
        var reference: String?
        for point in points {
            guard let pix = imageAt(point.slice) else { return nil }
            let usable = ImageScaleSource.usable(pix.pixelSpacingX, pix.pixelSpacingY)
            let source = pix.measurementScaleSource
            let calibrated = usable && source != .pixels && source != .ultrasound
            if several {
                guard calibrated, pix.isOriginDefined, let uid = pix.frameofReferenceUID,
                      !uid.isEmpty, reference == nil || uid == reference else { return nil }
                reference = uid
            }
            var orientation = [Double](repeating: 0, count: 9)
            pix.orientationDouble(&orientation)
            let x = SIMD3(orientation[0], orientation[1], orientation[2])
            let y = SIMD3(orientation[3], orientation[4], orientation[5])
            let oriented = abs(simd_length(x) - 1) < 0.0001 && abs(simd_length(y) - 1) < 0.0001 && abs(simd_dot(x, y)) < 0.0001
            guard oriented || (!several && info.id != "hip.femver") else { return nil }
            let plane = ROISlicePlane(origin: several ? SIMD3(pix.originX, pix.originY, pix.originZ) : .zero,
                                      rowDirection: oriented ? x : SIMD3(1, 0, 0), columnDirection: oriented ? y : SIMD3(0, 1, 0),
                                      columnSpacing: calibrated ? pix.pixelSpacingX : 1, rowSpacing: calibrated ? pix.pixelSpacingY : 1)
            let position = ViewerPointsBetween.patientPoint(of: point.roi, on: plane)
            inputs.append(MSKLandmark(point: position, normal: plane.normal, calibrated: calibrated))
            planes.append(plane)
        }
        return inputs
    }

    var label: String? { result.map(protocolInfo.label(for:)) }
    var hasPoints: Bool { !landmarks.isEmpty }
    var canClear: Bool { !ambiguous && !members.isEmpty && !members.contains { $0.roi.locked } }

    private func attach(_ roi: ROI, ordinal: Int) {
        roi.name = Self.letter(ordinal)
        roi.textNameOnly = true
        roi.mskLink = MSKROILink(session, .landmark, index: ordinal)
    }

    static func letter(_ ordinal: Int) -> String {
        String(UnicodeScalar(65 + ordinal)!)
    }

    /// Only a point just created by a mouse click in the bound viewer can
    /// enter the manual sequence. A pasted ROI or plugin notification cannot.
    func take(_ point: ROI, slice: Int) -> Bool {
        guard !ambiguous, let next, point.type == .t2DPoint, point.mskLink == nil,
              let pix = imageAt(slice),
              slices.rois(at: slice).contains(where: { $0 === point }) else { return false }
        point.pix = pix
        attach(point, ordinal: next)
        return true
    }

    private func make(_ type: ToolMode, slice: Int) -> ROI? {
        guard let pix = imageAt(slice),
              slices.list(at: slice) != nil,
              let roi = ROI(type: type, Float(pix.pixelSpacingX), Float(pix.pixelSpacingY),
                            DCMPix.originCorrected(accordingToOrientation: pix)) else { return nil }
        roi.pix = pix
        view.roiSet(roi)
        return roi
    }

    private func insert(_ roi: ROI, slice: Int) {
        guard let list = slices.list(at: slice) else { return }
        viewerArrayAdd(roi, to: list)
        ROIEventEmitter.added(roi, to: view, slice: Int32(slice))
        ROIEventEmitter.changed(roi)
    }

    private func remove(_ items: [Member]) {
        guard !items.isEmpty else { return }
        for item in items {
            guard let list = slices.list(at: item.slice),
                  list.indexOfObjectIdentical(to: item.roi) != NSNotFound else { continue }
            ROIEventEmitter.willRemove(item.roi)
            list.removeObject(identicalTo: item.roi)
        }
        ROIEventEmitter.removedFromList()
        view.needsDisplay = true
    }

    /// Revalidate the edited preview before replacing anything. A correction
    /// can collapse a segment, or a manual point may have appeared since the
    /// user last saw the Accept button.
    func apply(_ proposed: [(slice: Int, point: NSPoint)], replacing: Bool) -> Bool {
        guard proposed.count == protocolInfo.steps.count, members.isEmpty || (replacing && canClear) else { return false }
        var prepared = [Member]()
        for (index, mark) in proposed.enumerated() {
            guard mark.point.x.isFinite, mark.point.y.isFinite,
                  let roi = make(.t2DPoint, slice: mark.slice),
                  mark.point.x >= 0, mark.point.x < CGFloat(roi.pix.pwidth),
                  mark.point.y >= 0, mark.point.y < CGFloat(roi.pix.pheight) else { return false }
            roi.rect = NSRect(origin: mark.point, size: .zero)
            attach(roi, ordinal: index)
            guard let link = roi.mskLink else { return false }
            prepared.append(Member(roi: roi, slice: mark.slice, link: link))
        }
        var planes = [ROISlicePlane]()
        guard let inputs = Self.geometry(prepared, imageAt: imageAt, info: protocolInfo, planes: &planes),
              protocolInfo.compute(inputs) != nil else { return false }
        viewer.add(toUndoQueue: "roi")
        remove(members)
        for member in prepared { insert(member.roi, slice: member.slice) }
        view.needsDisplay = true
        return true
    }

    func clear(lastOnly: Bool) {
        guard canClear else { return }
        viewer.add(toUndoQueue: "roi")
        remove(lastOnly ? members.filter { $0.link.role != .landmark || $0.roi === landmarks.last?.roi } : members)
    }

    /// Retain each ordinary ROI while the same primitive exists. Its identifier,
    /// label placement, color and other presentation edits survive a recompute.
    func refresh() {
        guard !ambiguous else { return }
        var stale = members.filter { $0.link.role != .landmark }
        func draw(_ link: MSKROILink, type: ToolMode, slice: Int, edit: (ROI, Bool) -> Void) {
            if let i = stale.firstIndex(where: { $0.link == link && $0.slice == slice && $0.roi.type == type }) {
                let roi = stale.remove(at: i).roi
                edit(roi, false)
                ROIEventEmitter.changed(roi)
            } else if let roi = make(type, slice: slice) {
                edit(roi, true)
                roi.mskLink = link
                insert(roi, slice: slice)
            }
        }

        if let result, let label, let first = landmarks.first {
            for (index, primitive) in result.primitives.enumerated() {
                let plane = planes[primitive.host]
                let slice = landmarks[primitive.host].slice
                func pixel(_ position: SIMD3<Double>) -> NSPoint {
                    let p = plane.pixel(of: position)
                    return NSPoint(x: p.column + 0.5, y: p.row + 0.5)
                }
                let a = pixel(primitive.a), b = pixel(primitive.b)
                let link = MSKROILink(session, .guide, index: index)
                draw(link, type: primitive.kind == .circle ? .tOval : .tMesure, slice: slice) { roi, created in
                    if created {
                        roi.name = protocolInfo.displayName
                        roi.displayTextualData = false
                    }
                    if primitive.kind == .circle {
                        let radius = simd_distance(primitive.a, primitive.b)
                        roi.rect = NSRect(x: a.x, y: a.y, width: radius / plane.columnSpacing, height: radius / plane.rowSpacing)
                    } else {
                        let extensionRatio: CGFloat = primitive.kind == .line ? 0.25 : 0
                        let dx = (b.x - a.x) * extensionRatio, dy = (b.y - a.y) * extensionRatio
                        let points = [NSPoint(x: a.x - dx, y: a.y - dy), NSPoint(x: b.x + dx, y: b.y + dy)]
                        roi.points = ViewerROIInterchange.myPoints(points)
                    }
                }
            }
            draw(MSKROILink(session, .result), type: .tText, slice: first.slice) { roi, created in
                if created {
                    let anchor = first.roi.rect.origin
                    roi.rect = NSRect(x: anchor.x, y: min(anchor.y + 12, CGFloat(roi.pix.pheight) - 1), width: 0, height: 0)
                }
                if roi.name != label { roi.name = label }
            }
        }
        remove(stale)
        view.needsDisplay = true
    }
}
