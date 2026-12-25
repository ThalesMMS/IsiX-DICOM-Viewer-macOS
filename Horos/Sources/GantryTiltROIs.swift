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

/// The ROIs of a series corrected for a gantry tilt.
///
/// The correction moves the content of each slice in its plane
/// (DCMPix.gantryTiltShift), and the ROIs keep pixel coordinates: each goes
/// with what it is over, back when the series is reverted, and is stored in
/// the pixels of its file, where a series opened tilted, here or on another
/// computer, has it. A ROI shown on every image is one object on slices that
/// moved by different distances, and stays where it is; the volume lengths
/// are placed in the patient.
@MainActor struct GantryTiltROIs {

    private let viewer: ViewerController
    /// How far the content of each slice was moved.
    private let shifts: [ObjectIdentifier: CGVector]

    /// The ROIs of `viewer` before its slices are corrected or read again. A
    /// save under way ends first: it would write them where they are then.
    init(of viewer: ViewerController) {
        self.viewer = viewer
        viewer.horos_imageView?.stopROIEditingForce(true)
        let images = Set((0..<viewer.horos_movieCount).flatMap { (viewer.horos_fileList(at: $0) ?? []).compactMap { ($0 as? DicomImage).map(ObjectIdentifier.init) } })
        ROISaveJob.finishRunning { images.contains(ObjectIdentifier($0)) }
        shifts = Dictionary((0..<viewer.horos_movieCount).flatMap { viewer.horos_pixArray($0) }.map { (ObjectIdentifier($0), $0.gantryTiltShift) }) { first, _ in first }
    }

    /// Takes the ROIs of each slice where its content is now. The states the
    /// undo would bring back are of the slices before.
    func follow() {
        var moved = false
        for movie in 0..<viewer.horos_movieCount {
            let lists = ViewerROISlices(viewer, movie: movie)
            for (index, pix) in viewer.horos_pixArray(movie).enumerated() {
                let before = shifts[ObjectIdentifier(pix)] ?? .zero, now = pix.gantryTiltShift
                guard before != now else { continue }
                moved = true
                for roi in lists?.rois(at: index) ?? [] where Self.moves(roi) {
                    let file = Self.filePlace(of: roi, movedBy: before)
                    Self.show(roi, from: file, movedBy: now)
                    roi.pixelsMoved()
                }
            }
        }
        guard moved else { return }
        viewer.horos_undoQueue?.removeAllObjects()
        viewer.horos_redoQueue?.removeAllObjects()
    }

    /// The ROIs just read from the report of slice `pix` go where the
    /// correction took what they are over.
    static func read(_ rois: [ROI], on pix: DCMPix?) {
        guard let shift = pix?.gantryTiltShift, shift != .zero else { return }
        for roi in rois where moves(roi) { show(roi, from: roi.pixelPlace, movedBy: shift) }
    }

    /// Runs `body`, which compares and stores the ROIs of slice `pix`, with
    /// `rois` in the pixels of its file. One nobody moved since it was read or
    /// stored is exactly where the report has it.
    static func inFilePixels<Result>(_ rois: [ROI], of pix: DCMPix?, _ body: () -> Result) -> Result {
        guard let shift = pix?.gantryTiltShift, shift != .zero else { return body() }
        let moved = rois.filter(moves).map { roi in
            let shown = roi.pixelPlace, file = filePlace(of: roi, movedBy: shift)
            roi.pixelPlace = file
            roi.tiltedPlace = (shown, file)
            return (roi: roi, shown: shown)
        }
        defer { for (roi, shown) in moved { roi.pixelPlace = shown } }
        return body()
    }

    private static func moves(_ roi: ROI) -> Bool { !roi.isAliased && !(roi is HorosVolumeLengthROI) }

    /// Where `roi` is in the pixels of its file, the content of its slice
    /// being moved by `shift`: where it was before it was moved with it, or,
    /// drawn or edited since, as far the other way.
    private static func filePlace(of roi: ROI, movedBy shift: CGVector) -> ROIPixelPlace {
        let shown = roi.pixelPlace
        if shift == .zero { return shown }
        if let known = roi.tiltedPlace, known.shown == shown { return known.file }
        return shown.moved(by: CGVector(dx: -shift.dx, dy: -shift.dy), spacing: CGSize(width: roi.pixelSpacingX, height: roi.pixelSpacingY))
    }

    private static func show(_ roi: ROI, from file: ROIPixelPlace, movedBy shift: CGVector) {
        if shift == .zero {
            roi.pixelPlace = file
            roi.tiltedPlace = nil
            return
        }
        let shown = file.moved(by: shift, spacing: CGSize(width: roi.pixelSpacingX, height: roi.pixelSpacingY))
        roi.pixelPlace = shown
        roi.tiltedPlace = (shown, file)
    }
}
