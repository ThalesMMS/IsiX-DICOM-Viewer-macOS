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

/// The pixel spacing typed in the Calibrate Resolution sheet, on the images of
/// a viewer and on their ROIs. The sheet also sets the interval and the
/// orientation alone: an image whose spacing stays keeps the source of its scale.
@MainActor struct ViewerTypedSpacing {
    enum Outcome { case unchanged, calibrated, ultrasoundRegions }

    let viewer: ViewerController

    /// Gives `stacks`, the images of each time point, the spacing of `typed`,
    /// before they get its interval, orientation and origin: the notes of a
    /// measure between slices that these move lose its millimetres. Answers
    /// `ultrasoundRegions` when an image it changed has regions, which keep the
    /// scales of their own.
    func apply(_ typed: SliceIntervalCorrection.Sheet, to stacks: [[DCMPix]]) -> Outcome {
        var outcome = Outcome.unchanged
        for (movie, stack) in stacks.enumerated() {
            if moves(stack, typed) { ViewerUndoQueue.expireMeasures(ofMovie: movie, in: viewer) }
            let rois = ViewerROISlices(viewer, movie: movie)
            for (index, pix) in stack.enumerated() where typed.changesSpacing(fromX: pix.pixelSpacingX, y: pix.pixelSpacingY) {
                pix.pixelSpacingX = Double(typed.spacingX)
                pix.pixelSpacingY = Double(typed.spacingY)
                if pix.hasUSRegions() {
                    outcome = .ultrasoundRegions
                } else {
                    pix.measurementScaleSource = .manual
                    if outcome == .unchanged { outcome = .calibrated }
                }
                // Now: waiting for a draw would leave the ROIs of the images not shown on the former scale.
                for roi in rois?.rois(at: index) ?? [] {
                    roi.pixelSpacingX = pix.pixelSpacingX
                    roi.pixelSpacingY = pix.pixelSpacingY
                    ViewerIntersliceMeasure.expire(roi)
                }
            }
        }
        return outcome
    }

    /// Whether the interval, the orientation or the origin of `typed` are not those of `stack`, as the sheet showed them.
    private func moves(_ stack: [DCMPix], _ typed: SliceIntervalCorrection.Sheet) -> Bool {
        guard let first = stack.first else { return false }
        var orientation = [Float](repeating: 0, count: 9)
        first.orientation(&orientation)
        return typed.movesSlices(at: stack.map { [$0.originX, $0.originY, $0.originZ] }, orientation: orientation,
                                 interval: first.sliceInterval != 0 ? first.sliceInterval : first.spacingBetweenSlices)
    }

    /// Has every measurement of the viewer read again, and says when the
    /// spacing typed is not the one that measures an ultrasound image.
    func announce(_ outcome: Outcome) {
        guard outcome != .unchanged else { return }
        postViewerNotification(.OsirixRecomputeROI, viewer)
        guard outcome == .ultrasoundRegions else { return }
        HorosAlertPanel.runInformational(title: NSLocalizedString("Calibrate Resolution", comment: ""),
                                         message: NSLocalizedString("Measurements in ultrasound regions keep the scale of each region. To calibrate them, draw a length and use Recalibrate in ROI Info.", comment: "After the Calibrate Resolution sheet changed the pixel spacing of an ultrasound image"),
                                         defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }
}
