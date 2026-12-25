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

// Whether the 2D viewer's series is a volume (every slice of the same matrix
// and orientation), with the same selectors as the former Objective-C
// (-isDataVolumic, -isDataVolumicIn4D:, -isDataVolumicIn4D:checkEverythingLoaded:,
// -isDataVolumicIn4D:checkEverythingLoaded:tryToCorrect:), kept as a façade
// over SeriesVolumeCheck. A first or last slice of another matrix is dropped;
// a first or last slice of another orientation (a scout) is put in line with
// the others and blanked, when the series is a volume once it is. The scans of
// the matrices and orientations are IsiXImaging's VolumeEligibility, the
// extrapolated positions its SeriesConsistency.

public extension ViewerController {

    /// The current time point, waiting for the loading, correcting what can be.
    @objc(isDataVolumic)
    func isDataVolumic() -> Bool {
        return isDataVolumicIn4D(false, checkEverythingLoaded: true, tryToCorrect: true)
    }

    @objc(isDataVolumicIn4D:checkEverythingLoaded:)
    func isDataVolumicIn4D(_ check4D: Bool, checkEverythingLoaded c: Bool) -> Bool {
        return isDataVolumicIn4D(check4D, checkEverythingLoaded: c, tryToCorrect: true)
    }

    @objc(isDataVolumicIn4D:)
    func isDataVolumicIn4D(_ check4D: Bool) -> Bool {
        return isDataVolumicIn4D(check4D, checkEverythingLoaded: true)
    }

    /// Whether the current time point (every time point with `check4D`) has
    /// more than four slices, all of the same matrix and orientation. Without
    /// `c`, NO while the series is still loading; with `tryToCorrect`, a
    /// first or last slice that breaks the volume is dropped or corrected.
    @objc(isDataVolumicIn4D:checkEverythingLoaded:tryToCorrect:)
    func isDataVolumicIn4D(_ check4D: Bool, checkEverythingLoaded c: Bool, tryToCorrect: Bool) -> Bool {
        SeriesVolumeCheck(viewer: self).isVolumic(allTimePoints: check4D, waitForLoading: c, tryToCorrect: tryToCorrect)
    }
}

/// The volume check of a 2D viewer's series and the corrections it makes,
/// made for each call: it holds the viewer for that call only.
@MainActor struct SeriesVolumeCheck {

    let viewer: ViewerController

    /// Whether the current time point (every one with `allTimePoints`) is a
    /// volume; without `waitForLoading`, false while the series is loading.
    func isVolumic(allTimePoints check4D: Bool, waitForLoading c: Bool, tryToCorrect: Bool) -> Bool {
        var volumicData = true
        var firstImage = false, lastImage = false

        if !c {
            if let thread = viewer.horos_loadingThread {
                objc_sync_enter(thread)
                let loading = !thread.isFinished
                objc_sync_exit(thread)
                if loading { return false }
            }
        }

        viewer.checkEverythingLoaded()

        viewer.horos_isDataVolumicIn4DLevel += 1

        var result: Bool?
        let exception = HorosObjCException.caught {
            var x = 0
            while x < Int(viewer.horos_maxMovieIndex) {
                if check4D || x == Int(viewer.horos_curMovieIndex) {
                    if VolumeEligibility.hasVolumicSliceCount(viewer.horos_pixList(at: x)?.count ?? 0) {
                        volumicData = scanTimePoint(x, volumic: volumicData, tryToCorrect: tryToCorrect,
                                                    firstImage: &firstImage, lastImage: &lastImage)
                    } else {
                        volumicData = false
                    }
                }
                x += 1
            }

            if !volumicData && (firstImage || lastImage) {
                if firstImage, let r = correctEndSlice(first: true, check4D: check4D, c: c, tryToCorrect: tryToCorrect) {
                    result = r
                    return
                }
                if lastImage, let r = correctEndSlice(first: false, check4D: check4D, c: c, tryToCorrect: tryToCorrect) {
                    result = r
                    return
                }
            }
        }
        if let result { return result }
        if let exception {
            _N2LogExceptionImpl(exception, true, "-[ViewerController isDataVolumicIn4D:checkEverythingLoaded:tryToCorrect:]")
        }
        viewer.horos_isDataVolumicIn4DLevel -= 1
        return volumicData
    }

    /// Whether a command that needs every time point to be a volume would find
    /// one, correcting what it can: for a menu, which only asks. It waits for no
    /// load, the answer being no until the series is loaded, reads no file and
    /// changes nothing. `isVolumic` does even when it is not to correct: it
    /// computes the interval, which may sort the slices, and moves an end slice
    /// to try it in line.
    func canBeVolumic() -> Bool {
        guard viewer.isEverythingLoaded() else { return false }
        var timePoints: [VolumeEligibility.TimePoint] = []
        for x in 0..<max(Int(viewer.horos_maxMovieIndex), 0) {
            let slices = viewer.horos_pixArray(x)
            // Asked of the stored pixels: fImage would load a slice without any.
            if slices.contains(where: { $0.horos_fImage == nil }) { return false }
            timePoints.append(.init(matrices: matrices(ofTimePoint: x, count: slices.count), orientations: slices.map(floatOrientation)))
        }
        return VolumeEligibility.canBeVolumic(timePoints)
    }

    /// The checks of one time point: the matrix of every file (a single
    /// first or last slice of another one is dropped, with `tryToCorrect`, and
    /// the slices left are checked),
    /// then the orientation of every slice, which marks a first or last slice
    /// of another orientation.
    private func scanTimePoint(_ x: Int, volumic: Bool, tryToCorrect: Bool, firstImage: inout Bool, lastImage: inout Bool) -> Bool {
        var slices = viewer.horos_pixArray(x)

        // A slice without pixels, whose file a shared database's server did
        // not give, has the orientation every image starts with: it is no
        // scout to correct, and there is nothing in it to blank or to move.
        if slices.contains(where: { $0.fImage == nil }) { return false }

        // Check for non continuous matrix
        var matrices = self.matrices(ofTimePoint: x, count: slices.count)
        var scan = VolumeEligibility.scanMatrices(matrices)
        if tryToCorrect, scan.droppableSlice != nil, dropEndSlice() {	// First or last image with different matrix
            // The slices left are what is checked, not those there were.
            slices = viewer.horos_pixArray(x)
            matrices = self.matrices(ofTimePoint: x, count: slices.count)
            scan = VolumeEligibility.scanMatrices(matrices)
        }

        // Check for non same orientation
        let orientations = VolumeEligibility.scanOrientations(matrices, orientations: slices.map(floatOrientation),
                                                              volumic: volumic && scan.consistent)
        if orientations.firstSliceOffAxis { firstImage = true }
        if orientations.lastSliceOffAxis { lastImage = true }
        return orientations.volumic
    }

    /// Takes the first or last slice of another matrix from every time point,
    /// with the ROIs of the others kept; false, with the series as it was,
    /// when the time points do not all have it (4D phases go together, slice by
    /// slice) or when the viewer cannot change its series, which another window
    /// uses. The slices left are copies, and the first one is shown.
    func dropEndSlice() -> Bool {
        let timePoints = (0..<max(Int(viewer.horos_maxMovieIndex), 0)).map { viewer.horos_pixArray($0) }
        guard !timePoints.joined().contains(where: { $0.fImage == nil }),
              let wrong = VolumeEligibility.droppableSlice(ofTimePoints: timePoints.enumerated().map { x, slices in
                  matrices(ofTimePoint: x, count: slices.count)
              }) else { return false }
        return ViewerSortedFrame.leaveOut(slice: wrong, of: viewer)
    }

    /// Puts the first (or last) slice of the first time point checked in
    /// line with the slices next to it, and keeps it so, blanked, when the
    /// series is then a volume; nil when no time point is checked.
    private func correctEndSlice(first: Bool, check4D: Bool, c: Bool, tryToCorrect: Bool) -> Bool? {
        var x = 0
        while x < Int(viewer.horos_maxMovieIndex) {
            if check4D || x == Int(viewer.horos_curMovieIndex) {
                let slices = viewer.horos_pixArray(x)
                guard let pix = first ? slices.first : slices.last else { return nil }
                let neighbour = slices[first ? 2 : slices.count - 3]

                // Correct origin
                let savedOrigin = floatOrigin(of: pix)
                var origin = first
                    ? SeriesConsistency.extrapolatedFirstOrigin(second: floatOrigin(of: slices[1]), third: floatOrigin(of: neighbour))
                    : SeriesConsistency.extrapolatedLastOrigin(penultimate: floatOrigin(of: slices[slices.count - 2]),
                                                               antepenultimate: floatOrigin(of: neighbour))
                pix.setOrigin(&origin)

                // Correct orientation
                var orientation = floatOrientation(of: slices[1])
                var savedOrientation = floatOrientation(of: pix)
                let savedSides = pix.patientOrientation
                pix.setOrientation(&orientation)

                var r = false
                if viewer.horos_isDataVolumicIn4DLevel < 4 {
                    r = viewer.isDataVolumicIn4D(check4D, checkEverythingLoaded: c, tryToCorrect: false)
                }

                if r && tryToCorrect {
                    blank(pix, of: slices)
                    pix.pixelSpacingX = neighbour.pixelSpacingX
                    pix.pixelSpacingY = neighbour.pixelSpacingY
                } else {
                    var restored = savedOrigin
                    pix.setOrigin(&restored)
                    pix.setOrientation(&savedOrientation)
                    pix.patientOrientation = savedSides
                }

                viewer.horos_isDataVolumicIn4DLevel -= 1
                return r
            }
            x += 1
        }
        return nil
    }

    /// Fills a corrected slice with the lowest value of the series (zero for
    /// RGB), found once the slice no longer holds its own values.
    private func blank(_ pix: DCMPix, of slices: [DCMPix]) {
        let count = Int(Int32(truncatingIfNeeded: pix.pwidth &* pix.pheight))
        if !pix.isRGB {
            // Set this image to maxValueOfSeries, to find the true minValueOfSeries
            var m = pix.maxValueOfSeries
            pix.fImage.update(repeating: m, count: max(count, 0))
            pix.computePixMinPixMax()

            // Then recompute minValueOfSeries
            for p in slices { p.minValueOfSeries = 0 }
            for p in slices { _ = p.minValueOfSeries }

            m = pix.minValueOfSeries
            pix.fImage.update(repeating: m, count: max(count, 0))

            // Then recompute maxValueOfSeries
            for p in slices { p.maxValueOfSeries = 0 }
            for p in slices { _ = p.maxValueOfSeries }
        } else {
            let bytes = Int(Int32(truncatingIfNeeded: pix.pwidth &* pix.pheight &* 4))
            memset(pix.fImage, 0, max(bytes, 0))
        }
        pix.pixelsWereEdited()
        pix.overlayLayer = nil
        pix.kill8bitsImage()
        viewer.refresh()
        viewer.horos_imageView?.needsDisplay = true
    }

    /// The files of time point `x`.
    private func files(ofTimePoint x: Int) -> [Any] {
        viewer.horos_fileList(at: x).map { Array($0) } ?? []
    }

    /// The matrix of the first `count` files of time point `x`, as the
    /// database gives it for each image.
    private func matrices(ofTimePoint x: Int, count: Int) -> VolumeEligibility.Matrices {
        let files = files(ofTimePoint: x)
        var widths: [Int32] = [], heights: [Int32] = []
        for j in 0..<count {
            let image = j < files.count ? files[j] as? DicomImage : nil
            widths.append(image?.width()?.int32Value ?? 0)
            heights.append(image?.height()?.int32Value ?? 0)
        }
        return VolumeEligibility.Matrices(widths: widths, heights: heights)
    }
}

/// The nine orientation values of a slice, in float.
fileprivate func floatOrientation(of pix: DCMPix) -> [Float] {
    var o = [Float](repeating: 0, count: 9)
    pix.orientation(&o)
    return o
}

/// The origin of a slice, in float.
fileprivate func floatOrigin(of pix: DCMPix) -> [Float] {
    var o = [Float](repeating: 0, count: 3)
    pix.origin(&o)
    return o
}
