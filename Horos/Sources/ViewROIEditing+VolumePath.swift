//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Cocoa
import IsiXROI

/// The key of the mark of a ROI that went from one image to another while drawn.
private let drawnAcrossImagesKey = IdentityToken()

// An open polygon drawn through several images of a series is, while it is
// drawn, one ROI of the image shown: its points are pixels of that image, and
// each remembers the image it was clicked on. Finished, it would stay on the
// last image with every point drawn there, as if the whole path lay in that
// plane. So the end of the drawing turns it into the path those clicks mean
// in the patient (VolumePathROI), which every image of the series, and of its
// reslices, shows where it reaches them.
//
// Only a polygon that went with the image while drawn is turned: one drawn on
// a single image stays the planar ROI it is, and so does a ROI read from an
// archive, whose image numbers are those of the series as it was listed then.

extension ViewROIEditing {

    /// Notes that `roi`, being drawn, went with the image shown.
    static func noteDrawnAcrossImages(_ roi: ROI) {
        objc_setAssociatedObject(roi, drawnAcrossImagesKey.key, NSNumber(value: true), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// The edition of `roi` ended in `view`, which lets it go. An open polygon
    /// whose drawing ended with points on several images becomes the path
    /// through them.
    static func editingEnded(_ roi: ROI, in view: DCMView) {
        view.horos_curROI = nil
        drawingEnded = ProcessInfo.processInfo.systemUptime
        guard roi.roImode != Int(ROI_drawing), objc_getAssociatedObject(roi, drawnAcrossImagesKey.key) != nil else { return }
        objc_setAssociatedObject(roi, drawnAcrossImagesKey.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        guard let list = view.horos_curRoiList, list.indexOfObjectIdentical(to: roi) != NSNotFound,
              let viewer = view.windowController() as? ViewerController, let path = volumePath(of: roi, in: view) else { return }

        // The planar ROI leaves its image; the path takes its place on every
        // image, in the same step of the undo queue the drawing opened.
        ROIEventEmitter.willRemove(roi)
        list.removeObject(identicalTo: roi)
        ROIEventEmitter.removedFromList()
        for other in rois(list) { other.roImode = Int(ROI_sleep) }
        viewer.add(path)
        path.roImode = Int(ROI_selected)
        ROIEventEmitter.selected(path)
        view.needsDisplay = true
    }

    /// The path in the patient of the open polygon `roi` of the image `view`
    /// shows: each point where its pixel lies on the image it was clicked on.
    /// nil unless its points are on more than one image, all of them with
    /// patient geometry in one frame of reference.
    private static func volumePath(of roi: ROI, in view: DCMView) -> VolumePathROI? {
        guard view.is2DViewer(), Int(roi.type.rawValue) == ROIPathAcrossSlices.tool, !(roi is HorosVolumeLengthROI), !roi.isAliased,
              let pixList = view.horos_dcmPixList, let shown = view.curDCM, HorosVolumeLengthROI.validGeometry(shown) else { return nil }
        let drawn = points(roi.points)
        let images = (roi.zPositions as? [NSNumber] ?? []).map(\.intValue)
        guard drawn.count >= 2, images.count == drawn.count, Set(images).count > 1 else { return nil }

        var vertices: [ROIPatientSpacePath.Point] = []
        for (point, image) in zip(drawn, images) {
            guard image >= 0, image < pixList.count, let pix = pixList.object(at: image) as? DCMPix,
                  pix.frameofReferenceUID == shown.frameofReferenceUID,
                  let patient = HorosVolumeLengthROI.patientPoint(point, pix: pix) as? [NSNumber], patient.count == 3 else { return nil }
            vertices.append(ROIPatientSpacePath.Point(patient[0].doubleValue, patient[1].doubleValue, patient[2].doubleValue))
        }

        let temporalIndex = Int(inputMessages(view.windowController())?.inputCurMovieIndex() ?? 0)
        guard let payload = VolumePathROI.payload(of: ROIPatientSpacePath(vertices: vertices, smoothed: roi.isSpline),
                                                  pix: shown, temporalIndex: temporalIndex),
              let path = VolumePathROI(type: roi.type, Float(shown.pixelSpacingX), Float(shown.pixelSpacingY),
                                       DCMPix.originCorrected(accordingToOrientation: shown)) else { return nil }
        path.volumeLength = payload
        // The smoothing is the path's own; the points are only what an image shows of it.
        path.isSpline = false
        path.showPoints(drawn)
        path.name = roi.name
        path.comments = roi.comments
        path.rgbcolor = roi.rgbcolor
        path.thickness = roi.thickness
        path.opacity = roi.opacity
        path.displayTextualData = roi.displayTextualData
        path.offsetTextBox_x = roi.offsetTextBox_x
        path.offsetTextBox_y = roi.offsetTextBox_y
        return path
    }
}
