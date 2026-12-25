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

// The transforms of the 2D viewer's data set are implemented in Swift: a
// Swift extension of ViewerController, which stays Objective-C, with the same
// selectors (-vertFlipDataSet:, -horzFlipDataSet:, -rotateDataSet:,
// -squareDataSet:, +orientation:, -replaceSeriesWith:::). What they do to
// the pixels and to the geometry of each slice is in the IsiXImaging module
// (SeriesTransforms, SeriesRotation, SeriesReorientation); DataSetTransform
// applies it to the slices of every time point, and the viewer redraws. The
// series a copy of the viewer opens with (-copyViewerWindow, which
// ViewerController.m keeps: a copy-family method written in Swift would return
// its result retained) is made here too.

/// A transform of the actual matrices, including the brushes attached to
/// them. Nothing changes until every slice of every time point is accounted for.
@MainActor private struct DataSetTransform {
    private let operation: SeriesTransforms.Operation
    private var buffers: [SeriesTransforms.Buffer] = []
    private var slices: [DCMPix] = []
    private var contours: [ObjectIdentifier: Contour] = [:]
    private var canReverseStacks = true

    static func perform(on viewer: ViewerController, _ operation: SeriesTransforms.Operation) {
        // A normal load check may reverse the series before validation.
        ViewerLoadingWait(viewer: viewer, computesInterval: false).waitUntilLoaded()
        guard !viewer.horos_windowWillClose, !viewer.horos_requestLoadingCancel else { return }
        guard let transform = DataSetTransform(viewer: viewer, operation: operation), transform.apply() else {
            NSLog("Cannot transform series with missing or incompatible image buffers")
            NSSound.beep()
            return
        }
        viewer.setPostprocessed(true)
        if transform.canReverseStacks { viewer.computeInterval() }
        else { viewer.computeIntervalFlipNow(NSNumber(value: false)) }
        viewer.updateImage(viewer)
        for contour in transform.contours.values { contour.roi.postChange() }
    }

    init?(viewer: ViewerController, operation: SeriesTransforms.Operation) {
        self.operation = operation
        guard viewer.horos_movieCount > 0 else { return nil }
        for movie in 0..<viewer.horos_movieCount {
            let stack = viewer.horos_pixArray(movie)
            guard let first = stack.first, let data = viewer.volumeData(movie) else { return nil }
            let volume = UnsafeRawBufferPointer(start: data.bytes, count: data.length)
            let lists = ViewerROISlices(viewer, movie: movie)
            var next = first.fImage
            for (index, pix) in stack.enumerated() {
                let width = pix.pwidth, height = pix.pheight
                guard let image = pix.fImage,
                      let buffer = SeriesTransforms.Buffer(pixels: image, width: width, height: height, volume: volume) else { return nil }
                // The interval calculation may reverse each stack with a
                // constant stride. Only a packed, uniform stack permits this.
                if next != image || width != first.pwidth || height != first.pheight { canReverseStacks = false }
                next = image + width * height
                buffers.append(buffer)
                slices.append(pix)

                for roi in lists?.rois(at: index) ?? [] {
                    let key = ObjectIdentifier(roi)
                    if let previous = contours[key] {
                        // Show on All Images shares a single ROI object.
                        guard previous.mapping == operation.mapping(width: width, height: height),
                              previous.pix.pixelSpacingX == pix.pixelSpacingX,
                              previous.pix.pixelSpacingY == pix.pixelSpacingY else { return nil }
                        if roi._pix === pix { contours[key]?.pix = pix }
                    } else {
                        guard let contour = Contour(roi: roi, pix: pix, operation: operation, buffers: &buffers) else { return nil }
                        contours[key] = contour
                    }
                }
            }
        }
    }

    func apply() -> Bool {
        guard operation.apply(to: buffers) else { return false }
        var regions = UltrasoundRegionTurn(operation)
        for dcm in slices {
            // Before the width and the height change. Each image gets a list of
            // its own: the one it has can be that of a copy in another window.
            if let calibrated = dcm.horos_usRegions {
                dcm.horos_usRegions = NSMutableArray(array: regions.moved(calibrated.compactMap { $0 as? USRegion },
                                                                          width: dcm.pwidth, height: dcm.pheight))
            }
            if operation.swapsAxes {
                let sx = dcm.pixelSpacingX, sy = dcm.pixelSpacingY
                dcm.pixelSpacingX = sy
                dcm.pixelSpacingY = sx
                dcm.pixelRatio = sy > 0 ? sx / sy : 1
                let width = dcm.pwidth
                dcm.pwidth = dcm.pheight
                dcm.pheight = width
            }
            var vectors = [Double](repeating: 0, count: 9)
            dcm.orientationDouble(&vectors)
            vectors = operation.orientation(vectors)
            let sides = dcm.patientOrientation(movedBy: operation)
            dcm.setOrientationDouble(&vectors)
            dcm.patientOrientation = sides
            dcm.seriesMoves.append(operation)
            dcm.sliceInterval = 0
            let offset = operation.originPixel(width: dcm.pwidth, height: dcm.pheight)
            var origin = [Double](repeating: 0, count: 3)
            dcm.convertDoubleX(offset.x, pixY: offset.y, toDICOMCoords: &origin, pixelCenter: false)
            dcm.setOriginDouble(&origin)
            dcm.computeSliceLocation()
            dcm.turnAnnotations()
            // The samples the file's values are read from are not turned.
            dcm.pixelsWereEdited()
            dcm.overlayLayer = dcm.overlayLayer?.turned(by: operation)
            dcm.needToCompute8bitRepresentation = true
        }
        for contour in contours.values { contour.apply(swapsAxes: operation.swapsAxes) }
        return true
    }

    private struct Contour {
        let roi: ROI
        var pix: DCMPix
        let mapping: CGAffineTransform
        private var brushFrame: CGRect?

        init?(roi: ROI, pix: DCMPix, operation: SeriesTransforms.Operation, buffers: inout [SeriesTransforms.Buffer]) {
            self.roi = roi
            self.pix = pix
            mapping = operation.mapping(width: pix.pwidth, height: pix.pheight)
            guard roi.type == .tPlain else { return }
            let mask = roi.mask
            if mask.width == 0 && mask.height == 0 { return }
            let width = Int(mask.width), height = Int(mask.height)
            guard let bytes = mask.buffer,
                  let buffer = SeriesTransforms.Buffer(mask: bytes, width: width, height: height) else { return nil }
            let frame = CGRect(x: Int(mask.upLeftX), y: Int(mask.upLeftY), width: width, height: height).applying(mapping)
            guard [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy({ Int32(exactly: $0) != nil }) else { return nil }
            brushFrame = frame
            buffers.append(buffer)
        }

        /// Moving the image also moves locked and hidden contours. Preserve
        /// each ROI's native representation, editing state and point order.
        func apply(swapsAxes: Bool) {
            switch roi.type {
            case .tPlain:
                if let frame = brushFrame {
                    var mask = roi.mask
                    // Some brushes store the last sample, others the far edge.
                    let dx: Int32 = mask.downRightX == mask.upLeftX &+ mask.width ? 0 : 1
                    let dy: Int32 = mask.downRightY == mask.upLeftY &+ mask.height ? 0 : 1
                    mask.upLeftX = Int32(frame.minX)
                    mask.upLeftY = Int32(frame.minY)
                    mask.downRightX = Int32(frame.maxX) - (swapsAxes ? dy : dx)
                    mask.downRightY = Int32(frame.maxY) - (swapsAxes ? dx : dy)
                    mask.width = Int32(frame.width)
                    mask.height = Int32(frame.height)
                    roi.mask = mask
                    roi.textureBufferHasChanged()
                }
            case .tROI:
                roi.rect = roi.rect.applying(mapping)
            case .tOval, .t2DPoint, .tText:
                var rect = roi.rect
                rect.origin = rect.origin.applying(mapping)
                if roi.type == .tOval && swapsAxes {
                    rect.size = CGSize(width: rect.height, height: rect.width)
                }
                roi.rect = rect
            default:
                for case let point as MyPoint in roi.points ?? [] {
                    point.point = point.point.applying(mapping)
                }
            }
            roi.pix = pix
            roi.pixelSpacingX = pix.pixelSpacingX
            roi.pixelSpacingY = pix.pixelSpacingY
            roi.imageOrigin = DCMPix.originCorrected(accordingToOrientation: pix)
            roi.recompute()
        }
    }
}

public extension ViewerController {

    /// The axis (0 x, 1 y, 2 z) the normal of these orientation vectors
    /// (6…8) is closest to, 0 when no component is the largest.
    @objc(orientation:)
    class func orientation(_ vectors: UnsafeMutablePointer<Double>!) -> Int32 {
        return Int32(SliceStack.dominantAxis(vectors[6], vectors[7], vectors[8]) ?? 0)
    }

    /// Turns every slice upside down.
    @objc(vertFlipDataSet:)
    @IBAction func vertFlipDataSet(_ sender: Any!) {
        DataSetTransform.perform(on: self, .flipVertically)
    }

    /// Turns every slice left to right.
    @objc(horzFlipDataSet:)
    @IBAction func horzFlipDataSet(_ sender: Any!) {
        DataSetTransform.perform(on: self, .flipHorizontally)
    }

    /// Turns every slice clockwise by the vImage rotation constant
    /// (kRotate90DegreesClockwise, kRotate180DegreesClockwise or
    /// kRotate270DegreesClockwise).
    @objc(rotateDataSet:)
    func rotateDataSet(_ constant: Int32) {
        guard let rotation = SeriesRotation(vImageConstant: Int(constant)) else { return }
        DataSetTransform.perform(on: self, .rotate(rotation))
    }

    /// Resamples the time points whose pixels are not square, shrinking the
    /// larger spacing.
    @objc(squareDataSet:)
    @IBAction func squareDataSet(_ sender: Any!) {
        // The count is read again after each time point, which a resampling replaces.
        var movie = 0
        while movie < Int(horos_maxMovieIndex) {
            defer { movie += 1 }
            guard let curPix = horos_pixArray(movie).first, curPix.pixelSpacingX != curPix.pixelSpacingY else { continue }
            if curPix.pixelSpacingX < curPix.pixelSpacingY {
                resampleData(withXFactor: 1.0, yFactor: Float(curPix.pixelSpacingX / curPix.pixelSpacingY), zFactor: 1.0)
            } else {
                resampleData(withXFactor: Float(curPix.pixelSpacingY / curPix.pixelSpacingX), yFactor: 1.0, zFactor: 1.0)
            }
            setPostprocessed(true)
        }
    }

    /// Shows these slices in place of the series.
    @objc(replaceSeriesWith:::)
    func replaceSeries(with newPixList: NSMutableArray!, _ newDcmList: NSMutableArray!, _ newData: NSData!) {
        changeImageData(newPixList, newDcmList, newData, false)
        setPostprocessed(true)

        computeInterval()
        setWindowTitle(self)
        horos_imageView?.setIndex((newPixList?.count ?? 0) / 2)
        horos_imageView?.sendSyncMessage(0)
        adjustSlider()
    }

    /// A new viewer of a copy of every time point of the series (the files
    /// are the same), without ROIs, marked as post-processed when this one
    /// is; nil when none could be copied. The body of -copyViewerWindow.
    @objc(horosDuplicatedViewerWindow)
    func horosDuplicatedViewerWindow() -> ViewerController? {
        var new2DViewer: ViewerController?

        var v: Int32 = 0
        while v < Int32(maxMovieIndex()) {
            defer { v += 1 }
            var vD: NSData?
            var newPixList: NSMutableArray?
            copyVolumeData(&vD, andDCMPix: &newPixList, forMovieIndex: v)
            guard let vD else { continue }

            if let new2DViewer {
                new2DViewer.addMovieSerie(newPixList, fileList(Int(v)), vD)
            } else {
                new2DViewer = newWindow(newPixList, fileList(Int(v)), vD)
                // -newWindow::: hands over the +1 of the viewer's alloc, which the
                // former code kept: the viewer releases itself when it closes.
                if let new2DViewer { _ = Unmanaged.passRetained(new2DViewer) }
                if let new2DViewer { ViewerROIEdits.startWithoutROIs(new2DViewer, sender: self) }
            }
        }

        // The slices of a post-processed series are not those of the files
        // they are named after, in the copy either: a revert or a key image
        // would go to other images. Once every time point is in it, since a
        // viewer given a series takes it for one of its files.
        new2DViewer?.setPostprocessed(horos_postprocessed)
        new2DViewer?.geometryState.planeChangeOriginals.keep(geometryState.planeChangeOriginals.images(of: horos_pixList(at: 0)),
                                                             of: new2DViewer?.horos_pixList(at: 0))
        return new2DViewer
    }
}
