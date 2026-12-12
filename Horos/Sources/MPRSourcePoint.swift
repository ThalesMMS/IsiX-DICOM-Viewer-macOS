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

/// A point marked with the Point tool in a plane of the 3D MPR or of the
/// curved MPR. The window keeps none of its own: the point becomes a point
/// ROI of the 2D viewer the window was opened from, on the image of the
/// series nearest to it, and each plane shows the points of the series that
/// lie in it.
@MainActor enum MPRSourcePoint {

    /// Adds the point at `patient` (mm) to `viewer`, on the image nearest to
    /// it of time point `phase`: the one the window shows, which need not be
    /// the one the viewer shows, and is the one whose points the planes read
    /// back. A point put in the viewer's own time point went to another
    /// phase of a series in 4D and was gone from the plane it was marked in.
    /// Nothing past either end of the series.
    ///
    /// The viewer's observers and the plugins are told of a new ROI, then of
    /// its change, as for a point drawn in the viewer itself: the change
    /// alone reached them as a ROI they had never been given.
    static func add(at patient: UnsafePointer<Float>, to viewer: ViewerController, phase: Int) {
        let movie = ROIPropagationPlan.movieIndex(phase, movieCount: Int(viewer.horos_maxMovieIndex))
        guard let images = viewer.horos_pixList(at: movie), let slices = ViewerROISlices(viewer, movie: movie),
              let first = images.firstObject as? DCMPix else { return }
        var point = [patient[0], patient[1], patient[2]], position = [Float](repeating: 0, count: 3)
        first.convertDICOMCoords(&point, toSliceCoords: &position, pixelCenter: true)
        let x = Float(Double(position[0]) / first.pixelSpacingX), y = Float(Double(position[1]) / first.pixelSpacingY)
        let slice = Float(round(Double(Float(Double(position[2]) / first.sliceInterval))))
        guard slice >= 0, slice < Float(images.count), let list = slices.list(at: Int(slice)),
              let roi = ROI(type: .t2DPoint, Float(first.pixelSpacingX), Float(first.pixelSpacingY),
                            DCMPix.originCorrected(accordingToOrientation: first)) else { return }
        roi.rect = NSRect(x: CGFloat(x), y: CGFloat(y), width: 0, height: 0)
        let view = viewer.imageView()
        view?.roiSet(roi)
        viewerArrayAdd(roi, to: list)
        if let view { ROIEventEmitter.added(roi, to: view, slice: Int32(slice)) }
        ROIEventEmitter.changed(roi)
    }

    /// Removes `roi`, a point of time point `phase`, from `viewer`: what a
    /// plane does to the point of the series under the one it shows, when
    /// that one is picked up to be moved and when it is deleted. The viewer's
    /// own removal looks only in the time point it shows: with the window at
    /// another phase the point stayed, and the moved one was added beside it.
    static func remove(_ roi: ROI, from viewer: ViewerController, phase: Int) {
        viewer.horos_imageView?.stopROIEditingForce(true)
        let movie = ROIPropagationPlan.movieIndex(phase, movieCount: Int(viewer.horos_maxMovieIndex))
        ViewerROIEdits.remove(from: viewer, movie: movie) { $0 === roi }
    }
}
