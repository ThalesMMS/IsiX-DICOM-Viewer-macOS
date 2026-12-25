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

/// An image as a ROI on it is measured. It gives other values when its slab
/// has other slices, or when it is made colour or grey, and only the view the
/// user works in is told of that: the others of a divided viewer find it here.
struct ROIDrawnImage: Equatable {
    private let image: ObjectIdentifier, pixels: UnsafeMutablePointer<Float>?, isRGB: Bool
    private let slices: Int16, mode: Int16, direction: Int16

    init?(_ image: DCMPix?) {
        guard let image else { return nil }
        self.image = ObjectIdentifier(image)
        (pixels, isRGB) = (image.horos_fImage, image.horos_isRGB)
        (slices, mode, direction) = (image.stack, image.stackMode, image.stackDirection)
    }
}

extension ROI {
    /// Supply a whole-structure measurement only for this planar draw.
    /// Other views can draw the same ROI using their own image geometry.
    @MainActor func draw(_ scale: Float, in view: DCMView, viewer: ViewerController?) {
        curView = view
        let image = view.curDCM
        drawnImage = ROIDrawnImage(image)
        if let link = structureLink, let viewer, !hidden, link.showsAxes || isTextualDataDisplayed {
            structureMeasurements = viewer.sessionGraph.structureMeasurements.value(for: link.group(named: name), in: viewer)
        }
        defer { structureMeasurements = nil }
        draw(scale, Float(Double(image?.pwidth ?? 0) / 2.0), Float(Double(image?.pheight ?? 0) / 2.0),
             Float(image?.pixelSpacingX ?? 0), Float(image?.pixelSpacingY ?? 0))
    }
}

/// The values a background volume needs of one slice of a group.
struct ROIGroupSlice: Sendable {
    let area: Double
    let origin: (Double, Double, Double)
    let normal: (Double, Double, Double)
    let count: Int
    let spacing: Double
    let section: ROIVolumeDiameters.Section?

    /// Brush bytes belong to the editable ROI. Only the copy may outlive
    /// this turn of the main thread, including when a user invokes Undo.
    @MainActor static func boundary(of roi: ROI) -> ROIVolumeDiameters.Boundary? {
        if roi.type == .tPlain {
            let width = Int(roi.textureWidth), height = Int(roi.textureHeight)
            guard width > 0, height > 0, let buffer = roi.textureBuffer else { return nil }
            let corner = CGPoint(x: Int(roi.textureUpLeftCornerX), y: Int(roi.textureUpLeftCornerY))
            return .brush(corner: corner, width: width, height: height,
                          pixels: Array(UnsafeBufferPointer(start: buffer, count: width * height)))
        }
        guard let points = roi.splinePoints(), points.count >= 3 else { return nil }
        return .contour(ROI.points(of: points))
    }

    @MainActor static func snapshot(_ bySlice: [Int: [ROI]], images: [DCMPix],
                                    areaOf: (ROI) -> Double) -> [ROIGroupSlice] {
        var slices = [ROIGroupSlice]()
        for (index, rois) in bySlice.sorted(by: { $0.key < $1.key }) {
            guard images.indices.contains(index) else { return [] }
            let pix = images[index]
            var o = [Double](repeating: 0, count: 9)
            pix.orientationDouble(&o)
            let area = rois.reduce(0.0) { $0 + areaOf($1) }
            let boundaries = rois.compactMap { ROIGroupSlice.boundary(of: $0) }
            let section = pix.isOriginDefined && boundaries.count == rois.count ? ROIVolumeDiameters.Section(
                origin: SIMD3(pix.originX, pix.originY, pix.originZ),
                row: SIMD3(o[0], o[1], o[2]), column: SIMD3(o[3], o[4], o[5]),
                spacingX: pix.pixelSpacingX, spacingY: pix.pixelSpacingY, boundaries: boundaries) : nil
            slices.append(ROIGroupSlice(area: area, origin: (pix.originX, pix.originY, pix.originZ),
                normal: (o[6], o[7], o[8]), count: rois.count, spacing: pix.spacingBetweenSlices, section: section))
        }
        return slices
    }

    @MainActor static func origins(_ images: [DCMPix]) -> [SIMD3<Double>] {
        images.map { SIMD3($0.originX, $0.originY, $0.originZ) }
    }
}

/// Shared by the planar label and the manager. The worker only reads
/// snapshots of a single phase, never an editable ROI or a viewer.
struct ROIGroupMeasurements: Sendable {
    let volume: Double
    /// The intervals between two ROIs of the group with slices without any.
    /// They are left out of the volume, never filled: the slices may have been
    /// skipped, or the group may be of parts that do not touch.
    let gapCount: Int
    let diameters: ROIVolumeDiameters?

    static func measure(_ slices: [ROIGroupSlice], origins: [SIMD3<Double>]) -> Self {
        let points = origins.map { ROIPatientPoint(x: $0.x, y: $0.y, z: $0.z) }
        let volumeSlices = slices.map {
            ROIVolumeSlice(areaCm2: $0.area, originX: $0.origin.0, originY: $0.origin.1, originZ: $0.origin.2,
                           normalX: $0.normal.0, normalY: $0.normal.1, normalZ: $0.normal.2,
                           componentCount: $0.count, maskPixelCount: 0, pixelAreaMm2: 0, spacingBetweenSlicesMm: $0.spacing)
        }
        let result = ROIVolumeGeometry.volume(from: volumeSlices, seriesOrigins: points, interpolateMissing: false, meshPointCount: 0)
        let volume = result.map { $0.occupiedPlaneCount >= 2 ? $0.volumeCm3 : 0 } ?? 0
        let sections = slices.compactMap(\.section)
        let diameters = sections.count == slices.count ? ROIVolumeDiameters.measure(sections) : nil
        return Self(volume: volume, gapCount: result?.gapCount ?? 0, diameters: diameters)
    }

    /// The volume, and whether slices without ROI leave part of the group out
    /// of it; why there is none, when they leave everything out.
    var volumeText: String? {
        guard volume.isFinite, volume > 0 else {
            return gapCount > 0 ? NSLocalizedString("Slices without ROI", comment: "In place of the volume of a ROI group, when every interval between its ROIs has slices without ROI") : nil
        }
        let text = String(format: volume < 10 ? "%.3f cm³" : "%.1f cm³", locale: Locale.current, volume)
        guard gapCount > 0 else { return text }
        return String(format: NSLocalizedString("%@ (incomplete)", comment: "Volume of a ROI group that has slices without ROI between its ROIs"), text)
    }

    /// What the volume leaves out; nil when it is of the whole group.
    var gapText: String? {
        guard gapCount > 0 else { return nil }
        return String(format: NSLocalizedString("Intervals left out of the volume because they have slices without ROI: %ld", comment: "ROI Manager, tool tip of the volume of a ROI group"), gapCount)
    }

    var dimensionsText: String? {
        guard let d = diameters else { return nil }
        return String(format: "%.1f × %.1f × %.1f", locale: Locale.current, d.longest, d.transverse, d.thickness)
    }
}

/// Only structures seen in this viewer's current phase need a measurement.
/// Invalidating an entry also cancels any result from an older mask, e.g.
/// when undo replaces the ROI objects while a calculation is in progress.
@MainActor final class ViewerStructureMeasurements: NSObject {
    typealias Group = ROIStructureLink.Group
    private weak var series: AnyObject?
    private var values: [Group: ROIGroupMeasurements] = [:]
    private var jobs: [Group: Task<Void, Never>] = [:]

    override init() {
        super.init()
        let center = NotificationCenter.default
        for name: Notification.Name in [.OsirixROIChange, .OsirixAddROI, .OsirixRemoveROI,
                                       .OsirixROIRemovedFromArray, .OsirixRecomputeROI] {
            center.addObserver(self, selector: #selector(changed(_:)), name: name, object: nil)
        }
    }

    @objc private func changed(_ note: Notification) {
        if let roi = (note.userInfo?["ROI"] ?? note.object) as? ROI {
            guard let id = roi.structureLink?.id else { return }
            // A rename can change both the old and new groups.
            for key in jobs.keys where key.id == id { jobs.removeValue(forKey: key)?.cancel() }
            for key in values.keys where key.id == id { values[key] = nil }
        } else if note.object == nil || note.name == .OsirixRecomputeROI {
            reset()
        }
    }

    private func reset() {
        for job in jobs.values { job.cancel() }
        jobs.removeAll()
        values.removeAll()
    }

    func value(for group: Group, in viewer: ViewerController) -> ROIGroupMeasurements? {
        guard let current = viewer.pixList() else { return nil }
        if series !== current {
            reset()
            series = current
        }
        if let value = values[group] { return value }
        if jobs[group] == nil {
            // Wait until the renderer has released the current frame's ROI lock.
            jobs[group] = Task { [weak self, weak viewer] in
                guard !Task.isCancelled, let viewer else { return }
                self?.start(group, in: viewer)
            }
        }
        return nil
    }

    private func start(_ group: Group, in viewer: ViewerController) {
        guard series === viewer.pixList(), let images = viewer.pixList() as? [DCMPix],
              let lists = ViewerROISlices(viewer, movie: Int(viewer.horos_curMovieIndex)) else {
            jobs[group] = nil
            return
        }
        var members = [Int: [ROI]]()
        for index in 0..<lists.count {
            for roi in lists.rois(at: index) where roi.type == .tPlain && roi.structureLink?.group(named: roi.name) == group {
                members[index, default: []].append(roi)
            }
        }
        let slices = ROIGroupSlice.snapshot(members, images: images) { Double($0.roiArea()) }
        let origins = ROIGroupSlice.origins(images)
        jobs[group] = Task.detached(priority: .userInitiated) { [weak self, weak viewer] in
            let result = ROIGroupMeasurements.measure(slices, origins: origins)
            guard !Task.isCancelled else { return }
            await self?.finish(result, for: group, in: viewer)
        }
    }

    private func finish(_ result: ROIGroupMeasurements, for group: Group, in viewer: ViewerController?) {
        guard !Task.isCancelled else { return }
        jobs[group] = nil
        guard let viewer, !viewer.windowWillClose(), series === viewer.pixList() else { return }
        values[group] = result
        viewer.needsDisplayUpdate()
    }
}
