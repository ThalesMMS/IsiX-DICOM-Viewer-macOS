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

import Foundation
import IsiXImaging
import IsiXPreferences
import IsiXROI

/// The volume of the ROIs named like a given one through the images of the
/// time point shown: optionally the missing ROIs morphed in between first,
/// then the volume of the planes by the physical trapezoid
/// (HorosROIVolumeGeometry), the contour points of the surface in patient
/// coordinates and the statistics of the pixel values under the ROIs. The
/// ROIs and images are read here, on the main thread; IsiXROI's ROIVolumeJob
/// takes their values and decides the rest. The viewer passes itself to each
/// call: nothing here keeps it.
@MainActor enum ViewerROIVolume {

    /// What a measure answers: the volume in cm³, the surface's points, the
    /// statistics when they were asked for (only the volume, "volume", and the
    /// indices of the images without a contour, "missingImages", when there
    /// are such images), and why there is no volume.
    struct Measurement {
        var volume: Float = 0
        var points: [ROIVolumeJob.Point] = []
        var statistics: [String: Any]?
        var failure: ROIVolumeJob.Failure?

        /// The points as the surface renderer reads them: three NSNumber floats each.
        var surface: [[NSNumber]] {
            points.map { [NSNumber(value: $0.x), NSNumber(value: $0.y), NSNumber(value: $0.z)] }
        }
    }

    /// Measures the volume of the ROIs named like `selected`. With
    /// `generateMissingROIs`, ROIs are morphed into the images between two
    /// ROIs of that name first. Unless `keepsGenerated` is set, unlocked
    /// generated contours are replaced. `generated` receives each new one.
    /// `surface` asks for the contour points, `values` for the statistics.
    static func measure(_ selected: ROI?, in viewer: ViewerController, phase: Int? = nil, surface: Bool, values: Bool,
                        generateMissingROIs: Bool, keepsGenerated: Bool, generated: (ROI) -> Void) -> Measurement {
        let movie = phase ?? Int(viewer.horos_curMovieIndex)
        let images = viewer.horos_pixList(at: movie) as? [Any] ?? []
        let lists = ViewerROISlices(viewer, movie: movie)
        let name = selected?.name
        var measurement = Measurement()

        NSLog("computeVolume started")

        // Explicit interpolation only. Occupied-only volume is HorosROIVolumeGeometry.
        if generateMissingROIs {
            // Surface preparation keeps its temporary additions. Keep existing
            // interpolated contours: deleting them here and then removing their
            // replacements changes the source ROI and its volume. The explicit
            // Generate Missing ROIs command still regenerates them.
            if !keepsGenerated {
                viewer.roiDeleteGeneratedROIs(forName: name)
            }
            if let lists {
                morphMissingROIs(named: name, in: viewer, lists: lists, images: images, generated: generated)
            }
            NSLog("generated ROI done")
        }

        var job = ROIVolumeJob()
        var measured: [(roi: ROI, pix: DCMPix)] = []
        var volumeSlices: [ROIVolumeSlice] = []
        let seriesOrigins = images.compactMap { ($0 as? DCMPix).map { ROIPatientPoint(x: Double($0.originX), y: Double($0.originY), z: Double($0.originZ)) } }
        var first: (roi: ROI, image: Int)?, last: (roi: ROI, image: Int)?

        for x in 0..<images.count {
            guard let pic = images[x] as? DCMPix else { continue }
            var imageCount = 0
            var sliceArea = 0.0

            for curROI in lists?.rois(at: x) ?? [] {
                guard viewerIsEqualToString(curROI.name, name), curROI.isValidForVolume() else { continue }

                if first == nil { first = (curROI, x) }
                last = (curROI, x)
                imageCount += 1

                let curArea = curROI.roiArea()
                curROI.pix = pic
                do {
                    try job.addROI(onImage: x, area: curArea)
                } catch {
                    measurement.failure = error
                    measurement.points = job.points
                    return measurement
                }

                sliceArea += Double(curArea)
                if surface { job.addContour(contour(of: curROI, on: pic)) }
                measured.append((curROI, pic))
            }

            if imageCount > 0 {
                var orientation = [Float](repeating: 0, count: 9)
                pic.orientation(&orientation)
                volumeSlices.append(ROIVolumeSlice(areaCm2: sliceArea,
                                                   originX: Double(pic.originX), originY: Double(pic.originY), originZ: Double(pic.originZ),
                                                   normalX: Double(orientation[6]), normalY: Double(orientation[7]), normalZ: Double(orientation[8]),
                                                   componentCount: imageCount, maskPixelCount: 0, pixelAreaMm2: 0,
                                                   spacingBetweenSlicesMm: Double(pic.spacingBetweenSlices)))
            }
        }

        let result = ROIVolumeGeometry.volume(from: volumeSlices, seriesOrigins: seriesOrigins, interpolateMissing: false, meshPointCount: 0)
        if let failure = ROIVolumeJob.failure(volumeCm3: result?.volumeCm3, occupiedPlaneCount: result?.occupiedPlaneCount ?? 0) {
            measurement.failure = failure
            measurement.points = job.points
            return measurement
        }
        let volume = result?.volumeCm3 ?? 0

        NSLog("********")

        if surface {
            // Close the floor and the ceiling of the volume: three points
            // around the centroid of the first and of the last ROI, one
            // image further out.
            if let first, let last {
                let caps = ROIVolumeJob.capImages(first: first.image, last: last.image, imageCount: images.count)
                for (roi, index) in [(first.roi, caps.floor), (last.roi, caps.ceiling)] {
                    guard let pic = images[index] as? DCMPix else { continue }
                    let centroid = roi.centroid()
                    var location = [Float](repeating: 0, count: 3)
                    pic.convertX(Float(centroid.x), pixY: Float(centroid.y), toDICOMCoords: &location, pixelCenter: true)
                    job.addCap(around: ROIVolumeJob.Point(location[0], location[1], location[2]))
                }
            }

            if let failure = job.surfaceFailure {
                measurement.failure = failure
                return measurement
            }
        }

        NSLog("volume computation done")

        if surface {
            NSLog("number of points: %d", Int32(truncatingIfNeeded: job.points.count))
            // Display-only decimation. The source volume is HorosROIVolumeGeometry, already stored.
            measurement.points = job.displayedPoints
            if measurement.points.count != job.points.count {
                NSLog("too much points, reducing from: %d, to: %d", Int32(truncatingIfNeeded: job.points.count),
                      Int32(truncatingIfNeeded: measurement.points.count))
            }
        }

        if values {
            // A gap that generateMissingROIs left, as where the structure
            // splits, is not measured: no statistics, and a partial volume.
            let missing = job.missingImages
            measurement.statistics = missing.isEmpty
                ? statistics(of: measured, volume: volume, preferences: viewer.sessionGraph.preferences)
                : ["volume": NSNumber(value: abs(volume)), "missingImages": missing.map { NSNumber(value: $0) }]
        }

        NSLog("data computation done")

        if let failure = job.countFailure {
            measurement.failure = failure
            return measurement
        }

        measurement.volume = Float(abs(volume))
        return measurement
    }

    /// Plan all pairs before inserting anything. A retained contour, including
    /// a locked one, anchors its own component on that plane. The separate
    /// regions of two brushes are paired each on its own, and what is made of
    /// them on a plane is one brush.
    static func morphMissingROIs(named name: String?, in viewer: ViewerController, lists: ViewerROISlices,
                                 images: [Any], generated: (ROI) -> Void) {
        let sources = images.indices.map { index in
            lists.rois(at: index).filter { viewerIsEqualToString($0.name, name) && $0.isValidForVolume() }
        }
        let gaps = ROIMissingGeneration.gaps(in: sources, regions: ViewerBrushROIs.regions(of:)) { roi in
            (roi.splinePoints() ?? []).compactMap { ($0 as? MyPoint).map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) } }
        }
        for gap in gaps {
            for index in (gap.from + 1)..<gap.to {
                let ratio = Float(index - gap.from) / Float(gap.to - gap.from)
                guard let list = lists.list(at: index), let pix = images[index] as? DCMPix else { continue }
                let parts = gap.pairs.compactMap { viewer.roiMorphingBetween($0.first, and: $0.last, ratio: ratio) }
                guard let roi = parts.first else { continue }
                for part in parts.dropFirst() {
                    // The union of two masks leaves out their last row and column.
                    part.isUnlistedCopy = true
                    part.addMargin(toBuffer: 1)
                    roi.addMargin(toBuffer: 1)
                    roi.merge(withTexture: part)
                }
                roi.comments = "morphing generated"
                roi.name = name
                viewer.horos_imageView?.roiSet(roi)
                roi.pix = pix
                // Made for the image shown.
                roi.takePixels(of: pix)
                list.add(roi)
                generated(roi)
                postViewerNotification(.OsirixAddROI, viewer, ["ROI": roi, "sliceNumber": NSNumber(value: index)])
            }
        }
    }

    /// The contour of `roi` on `pix` in patient coordinates: the outline of
    /// a brush ROI's mask (100 points), the spline of the others.
    static func contour(of roi: ROI, on pix: DCMPix) -> [ROIVolumeJob.Point] {
        let points: [Any]
        var offset: (x: Float, y: Float) = (0, 0)
        if roi.type == .tPlain {
            // The contour of a mask is open where it touches the edge: it is traced with a pixel of margin.
            let mask = ROIBrushMask.addingMargin(1, to: roi.textureBuffer, width: roi.textureWidth, height: roi.textureHeight)
            defer { free(mask) }
            points = ITKSegmentation3D.extractContour(mask, width: Int(roi.textureWidth) + 2, height: Int(roi.textureHeight) + 2,
                                                      numPoints: 100, largestRegion: false) as? [Any] ?? []
            offset = (Float(roi.textureUpLeftCornerX - 1), Float(roi.textureUpLeftCornerY - 1))
        } else {
            points = roi.splinePoints() as? [Any] ?? []
        }

        return points.compactMap { $0 as? MyPoint }.map { point in
            if roi.type == .tPlain { point.move(offset.x, offset.y) }
            var location = [Float](repeating: 0, count: 3)
            pix.convertX(point.x, pixY: point.y, toDICOMCoords: &location, pixelCenter: true)
            return ROIVolumeJob.Point(location[0], location[1], location[2])
        }
    }

    /// The statistics of the values under the measured ROIs, with the volume
    /// and the ROIs, under the keys -computeVolume:... has always used. The
    /// values are those the label of each ROI is of; where the file maps the
    /// pixels to them, "quantity" and "unit" say what they are. Values that
    /// cannot be put together have no statistics, and "valuesProblem" says why:
    /// the volume, which is of the contours alone, stands.
    static func statistics(of measured: [(roi: ROI, pix: DCMPix)], volume: Double, preferences: any PreferenceStore) -> [String: Any] {
        var values: [Float] = []
        var agreement = QuantitativeAgreement()
        for (roi, pix) in measured {
            let samples = pix.measuredSamples(roi)
            if let quantitative = samples.quantitative {
                agreement.add(quantitative)
            } else if !samples.values.isEmpty {
                agreement.addPixels()
            }
            values.append(contentsOf: samples.measured)
        }
        // The mutable list the dictionary has always held.
        let rois = NSMutableArray(array: measured.map(\.roi))
        // Without any value the statistics would be zeros.
        let nothing = values.isEmpty && !measured.isEmpty && measured.allSatisfy { $0.pix.quantitativePlane != nil }
        if let problem = agreement.problem?.message ?? (nothing ? NSLocalizedString("Not available", comment: "") : nil) {
            return ["volume": NSNumber(value: abs(volume)), "rois": rois, "valuesProblem": problem]
        }

        let skewnessAndKurtosis = preferences[ViewerPreferences.roiComputesSkewnessAndKurtosis]
        let statistics = ROIVolumeJob.statistics(of: values)
        var skewness = 0.0, kurtosis = 0.0
        if skewnessAndKurtosis, !values.isEmpty {
            values.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                skewness = Double(DCMPix.skewness(base, length: buffer.count, mean: statistics.mean))
                kurtosis = Double(DCMPix.kurtosis(base, length: buffer.count, mean: statistics.mean))
            }
        }

        var data: [String: Any] = ["min": NSNumber(value: statistics.min), "max": NSNumber(value: statistics.max),
                                   "mean": NSNumber(value: statistics.mean), "total": NSNumber(value: statistics.total),
                                   "dev": NSNumber(value: statistics.deviation),
                                   "volume": NSNumber(value: abs(volume)),
                                   "rois": rois]
        if let scale = agreement.scale, scale.isMapped {
            data["quantity"] = scale.quantity
            data["unit"] = scale.unit
        }
        if skewnessAndKurtosis {
            data["skewness"] = NSNumber(value: skewness)
            data["kurtosis"] = NSNumber(value: kurtosis)
        }
        return data
    }
}
