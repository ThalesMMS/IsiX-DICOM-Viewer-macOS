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

/*
 ViewerController+ROIEnhancement.m
 Horos
*/

import AppKit
import IsiXImaging
import IsiXROI

/// pix.acquisitionTime, or nil without an acquisition time. The property is an
/// NSCalendarDate, which Swift does not import, so it is read through its
/// getter by key.
fileprivate func roiEnhancementAcquisitionDate(_ pix: DCMPix) -> Date? {
    pix.value(forKey: "acquisitionTime") as? Date
}

/// The ViewerController (ROIEnhancement) category, in Swift: the
/// selectors and <Horos/ViewerController+ROIEnhancement.h> are those of the
/// former category, which also adopted ROIEnhancementViewerProcessing.
/// ROIEnhancementFilter sends -roiEnhancementProcessCurrentSeries by selector.
/// The curves are ViewerROIEnhancement's.
extension ViewerController: @MainActor ROIEnhancementViewerProcessing {

    @objc(roiEnhancementPixAtMovie:slice:)
    func roiEnhancementPix(atMovie movie: Int, slice: Int) -> DCMPix? {
        ViewerROIEnhancement.pix(atMovie: movie, slice: slice, in: self)
    }

    @objc(roiEnhancementProcessCurrentSeries)
    public func roiEnhancementProcessCurrentSeries() -> NSDictionary {
        ViewerROIEnhancement.curves(of: self)
    }
}

/// The time-attenuation curves of the ROIs of the image shown, across the
/// time points of a dynamic series: for each phase, the minimum, mean and
/// maximum of each ROI with an area, as ROIEnhancementEngine records them.
@MainActor enum ViewerROIEnhancement {

    /// The curves of the image shown with what a chart says beside them, or
    /// the reason there are none, in the user's language.
    struct Measurement {
        var code = ROIEnhancement.ErrorCode.success
        var reason = ""
        var curves: [ROIEnhancement.Curve] = []
        /// The colour of the ROI of each curve, opaque.
        var colours: [NSColor] = []
        /// Whether the times of the curves are seconds from the first phase;
        /// the phases' indices otherwise.
        var timesInSeconds = false
        /// The unit of the pixel values, empty when none is known.
        var unit = ""
        /// The image and the phase the viewer showed, when the series has
        /// them: where the curves were measured, or the ROI found missing.
        var place: ROIEnhancementChart.Place?

        var result: ROIEnhancement.Result {
            ROIEnhancement.Result(code: code.rawValue, reason: reason, curves: curves)
        }
    }

    /// The name of the feature, as its chart window and its alerts are titled.
    static var title: String {
        NSLocalizedString("ROI Enhancement", comment: "Title of the chart of ROI values over the phases of a 4D series, and of its alerts")
    }

    /// What the user is told of an image without curves: what is missing.
    static func message(for code: ROIEnhancement.ErrorCode) -> String {
        switch code {
        case .success:
            return ""
        case .tooFewPhases:
            return NSLocalizedString("The curves need a 4D series: the series shown has a single phase.", comment: "ROI Enhancement: why there is no chart")
        case .missingROI:
            return NSLocalizedString("The curves need a ROI with an area on the image shown.", comment: "ROI Enhancement: why there is no chart")
        case .emptySeries, .sizeMismatch:
            return NSLocalizedString("The image shown could not be measured in every phase of the series.", comment: "ROI Enhancement: why there is no chart")
        }
    }

    private static func refused(_ code: ROIEnhancement.ErrorCode) -> Measurement {
        Measurement(code: code, reason: message(for: code))
    }

    /// The outcome of a series the curves cannot be drawn for.
    static func refusal(_ code: ROIEnhancement.ErrorCode, _ reason: String) -> NSDictionary {
        ["code": NSNumber(value: Int32(code.rawValue)), "reason": reason, "curves": [Any]()]
    }

    /// Image `slice` of time point `movie` (of the series shown with one time
    /// point), nil past the series.
    static func pix(atMovie movie: Int, slice: Int, in viewer: ViewerController) -> DCMPix? {
        let list = viewer.maxMovieIndex() > 1 ? viewer.pixList(movie) : viewer.pixList()
        guard let list, slice >= 0, slice < list.count else { return nil }
        return list[slice] as? DCMPix
    }

    /// The curves of the ROIs with an area of the image shown, or why there
    /// are none, as the outcome ROIEnhancementEngine records.
    static func curves(of viewer: ViewerController) -> NSDictionary {
        let measured = measurement(of: viewer)
        guard measured.code == .success else { return refusal(measured.code, measured.reason) }
        // computeROI measures in single precision, and the outcome keeps it.
        return ROIEnhancementEngine.result(curves: measured.curves.map { curve in
            ROIEnhancementEngine.curve(name: curve.name,
                                       times: curve.samples.map { NSNumber(value: $0.timeSeconds) },
                                       mins: curve.samples.map { NSNumber(value: Float($0.min)) },
                                       means: curve.samples.map { NSNumber(value: Float($0.mean)) },
                                       maxs: curve.samples.map { NSNumber(value: Float($0.max)) },
                                       counts: curve.samples.map { NSNumber(value: Int32($0.count)) })
        })
    }

    /// The curves of the ROIs with an area of the image shown, with their
    /// colours, what their times are and the unit of their values; or why
    /// there are none.
    static func measurement(of viewer: ViewerController) -> Measurement {
        let movieCount = Int(viewer.maxMovieIndex())
        if movieCount < 2 {
            return refused(.tooFewPhases)
        }

        let slice = Int(viewer.imageView().curImage)
        guard let slices = ViewerROISlices(viewer, movie: Int(viewer.horos_curMovieIndex)), slice >= 0, slice < slices.count else {
            return refused(.emptySeries)
        }

        let place = ROIEnhancementChart.Place(slice: slice, phase: Int(viewer.horos_curMovieIndex))
        let usable = slices.rois(at: slice).filter { $0.roiArea() > 0 }
        if usable.isEmpty {
            var missing = refused(.missingROI)
            missing.place = place
            return missing
        }

        // The time of each phase: its acquisition time, else the date the
        // database filed its image under, as the plugin API gives it.
        let phases = (0..<movieCount).map { pix(atMovie: $0, slice: slice, in: viewer) }
        let acquisition = phases.map { $0.flatMap(roiEnhancementAcquisitionDate) }
        let filed = phases.map { $0?.imageObj()?.date }
        let phaseTimes = ROIEnhancement.phaseTimes(acquisition: acquisition, filed: filed)
        let frames = phases.compactMap { $0 }
        if frames.count != phases.count {
            return refused(.sizeMismatch)
        }

        let curves = usable.map { roi in
            ROIEnhancement.Curve(name: roi.name ?? "ROI", samples: zip(frames, phaseTimes).map { pix, time -> ROIEnhancement.Sample in
                let measured = statistics(of: roi, on: pix)
                return ROIEnhancement.Sample(timeSeconds: time, min: Double(measured.minimum), mean: Double(measured.mean),
                                             max: Double(measured.maximum), count: measured.count)
            })
        }
        return Measurement(curves: curves,
                           colours: usable.map { ($0.nsColor ?? NSColor.systemGreen).withAlphaComponent(1) },
                           timesInSeconds: ROIEnhancement.phaseTimesAreSeconds(acquisition: acquisition, filed: filed),
                           unit: PixelValueUnit.name(rescaleType: frames[0].rescaleType, suvConverted: frames[0].suvConverted,
                                                     suv: NSLocalizedString("SUV", comment: "SUV = Standard Uptake Value")),
                           place: place)
    }

    /// The minimum, mean and maximum of the pixels of `pix` inside `roi`, and
    /// how many they are: the values -[DCMPix computeROI:...] gives, taken
    /// from the same pixels in one pass. The ROI's median, which that method
    /// also sets, is left as the image shown gave it.
    private static func statistics(of roi: ROI, on pix: DCMPix) -> ROIPixelStatistics {
        var count = 0
        let values = pix.getROIValue(&count, roi, nil)
        defer { free(values) }
        return ROIPixelStatistics(samples: ROIPixelSamples(values: values.map { UnsafePointer($0) }, count: count),
                                  deviation: false, higherMoments: false)
    }
}
