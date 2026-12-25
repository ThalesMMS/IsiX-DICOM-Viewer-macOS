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
        case .ambiguousValues: return QuantitativeAgreement.Problem.ambiguous.message
        case .differentUnits: return QuantitativeAgreement.Problem.differentScales.message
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
    static func measurement(of viewer: ViewerController, at selected: ROIEnhancementChart.Place? = nil,
                            timeline: DCETimeline? = nil) -> Measurement {
        let movieCount = Int(viewer.maxMovieIndex())
        if movieCount < 2 {
            return refused(.tooFewPhases)
        }

        let slice = selected?.slice ?? Int(viewer.imageView().curImage)
        let phase = selected?.phase ?? Int(viewer.horos_curMovieIndex)
        guard phase >= 0, phase < movieCount,
              let slices = ViewerROISlices(viewer, movie: phase), slice >= 0, slice < slices.count else {
            return refused(.emptySeries)
        }

        let place = ROIEnhancementChart.Place(slice: slice, phase: phase)
        let usable = slices.rois(at: slice).filter { $0.roiArea() > 0 }
        if usable.isEmpty {
            var missing = refused(.missingROI)
            missing.place = place
            return missing
        }

        let phases = (0..<movieCount).map { pix(atMovie: $0, slice: slice, in: viewer) }
        let frames = phases.compactMap { $0 }
        if frames.count != phases.count {
            return refused(.sizeMismatch)
        }

        let clock = timeline ?? DCEContext.clock(in: viewer)
        let phaseTimes = clock.seconds ?? phases.indices.map(Double.init)
        guard phaseTimes.count == movieCount else { return refused(.sizeMismatch) }
        var agreement = QuantitativeAgreement()
        let curves = usable.map { roi in
            ROIEnhancement.Curve(name: roi.name ?? "ROI", samples: zip(frames, phaseTimes).map { sample(of: roi, on: $0, at: $1, in: &agreement) })
        }
        // One axis has one unit: values of two would make a curve of nothing.
        if let problem = agreement.problem {
            var refusal = refused(problem == .ambiguous ? .ambiguousValues : .differentUnits)
            refusal.place = place
            return refusal
        }
        return Measurement(curves: curves,
                           colours: usable.map { ($0.nsColor ?? NSColor.systemGreen).withAlphaComponent(1) },
                           timesInSeconds: clock.seconds != nil,
                           unit: agreement.scale.flatMap { $0.isMapped ? $0.unit : nil }
                               ?? PixelValueUnit.name(rescaleType: frames[0].rescaleType, suvConverted: frames[0].suvConverted,
                                                      calculated: frames[0].calculatedUnit, suv: NSLocalizedString("SUV", comment: "SUV = Standard Uptake Value")),
                           place: place)
    }

    /// The minimum, mean and maximum of `roi` on `pix`, and of how many pixels,
    /// as -[DCMPix computeROI:...] measures them: in the values the file maps
    /// them to, where it does. The median that method sets on the ROI is left.
    private static func sample(of roi: ROI, on pix: DCMPix, at time: Double, in agreement: inout QuantitativeAgreement) -> ROIEnhancement.Sample {
        switch pix.measured(roi) {
        case .mapped(let s):
            agreement.add(s)
            return ROIEnhancement.Sample(timeSeconds: time, min: s.minimum, mean: s.mean, max: s.maximum, count: s.count)
        case .pixels(let s):
            guard s.count > 0 else { return ROIEnhancement.Sample(timeSeconds: time, min: .nan, mean: .nan, max: .nan, count: 0) }
            agreement.addPixels()
            return ROIEnhancement.Sample(timeSeconds: time, min: Double(s.minimum), mean: Double(s.mean), max: Double(s.maximum), count: s.count)
        }
    }
}
