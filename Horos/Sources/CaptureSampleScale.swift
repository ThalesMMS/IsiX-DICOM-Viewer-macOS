//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import IsiXImaging

/// The scale of the 16-bit samples of a capture, asked for by a caller that
/// writes it beside them (the DICOM exports of the 2D viewer and of the
/// orthogonal MPR). A capture given one chooses the scale that holds its
/// values and leaves it here. A caller that takes none, as every plugin,
/// receives the samples of a fixed scale it knows.
@MainActor final class CaptureSampleScale {
    /// The scale of the samples captured, nil while none are of 16 bits.
    private(set) var scale: CaptureRaster.SampleScale?
    /// The scale the pictures of a capture side by side share.
    private var shared: CaptureRaster.SampleScale?
    /// An image of the series the pictures are cut from, when the view shows
    /// planes interpolated between its slices: those have fractions where the
    /// series has none.
    private let source: DCMPix?

    init(source: DCMPix? = nil) { self.source = source }

    /// Whether every picture captured is of an image whose values are SUV.
    private(set) var valuesAreSUV = false

    /// The Rescale Slope of the samples.
    var slope: Float { scale?.slope ?? 1 }

    /// Captures `count` pictures that go side by side in one file, only to
    /// give them one scale: the file states one, and each would choose its
    /// own. The captures made with this object from then on have it. Pictures
    /// in colour have none, and the first tells. A tile without an image has
    /// no picture.
    func share(among count: Int, _ capture: @MainActor (Int, CaptureSampleScale) -> UnsafeMutablePointer<UInt8>?) {
        guard shared == nil else { return }
        var scales: [CaptureRaster.SampleScale] = []
        for index in 0..<count {
            let own = CaptureSampleScale(source: source)
            guard let picture = capture(index, own) else { continue }
            free(picture)
            guard let scale = own.scale else { return }
            scales.append(scale)
        }
        shared = CaptureRaster.SampleScale.common(scales)
    }

    /// Forgets the scale of pictures that are captured again in colour, whose
    /// samples have none.
    func forget() {
        scale = nil
        valuesAreSUV = false
    }

    /// The scale of the samples of `pixels`, those of `pix`: the image `view`
    /// shows, or a rendering of it. `told` keeps it for the caller that asked.
    /// The modality is that of the database image the view shows, by its index
    /// in the files of the view; without one, the image's own is taken.
    static func scale(of pix: DCMPix, _ pixels: UnsafeMutablePointer<Float>?, count: Int, minimumOfSeries: Float, in view: DCMView,
                      told: CaptureSampleScale?) -> CaptureRaster.SampleScale {
        let index = Int(view.horos_curImage)
        let files = view.horos_dcmFilesList
        let modality = files.flatMap { (0..<$0.count).contains(index) ? ($0.object(at: index) as? DicomImage)?.modality : nil }
            ?? pix.modalityString
        let preferred = ViewCaptureRequest.sampleSlope(modality: modality, suvFactor: pix.appliedFactorPET2SUV(), slope: pix.slope)
        guard let told, let pixels else {
            return CaptureRaster.SampleScale(encoding: .init(minimumOfSeries: minimumOfSeries), slope: preferred)
        }
        let scale: CaptureRaster.SampleScale
        let rule = ViewCaptureRequest.sampleScaleRule(modality: modality, calculated: (told.source ?? pix).calculatedUnit != nil)
        if let shared = told.shared {
            scale = shared
        } else if rule == .source {
            let rendered = view.curDCM.flatMap { $0 === pix ? nil : valuesHeld(byRenderingsOf: $0) }
            scale = .pet(pixels, count: count, minimumOfSeries: minimumOfSeries, within: rendered, preferred: preferred)
        } else if rule == .dose {
            scale = .dose(pixels, count: count, minimumOfSeries: minimumOfSeries)
        } else if let series = told.source ?? view.curDCM {
            let range = series.seriesValueRange
            // What a rendering fills with black is beyond one end of the values.
            let limits: ClosedRange<Float> = view.curDCM === pix ? -.infinity...(.infinity)
                : pix.displayInverted ? -.infinity...range.upperBound : range.lowerBound...(.infinity)
            scale = .values(pixels, count: count, series: range, seriesIsWhole: series.seriesValuesAreWhole, within: limits)
        } else {
            scale = .whole(pixels, count: count, minimumOfSeries: minimumOfSeries)
        }
        told.valuesAreSUV = pix.valuesAreSUV && (told.scale == nil || told.valuesAreSUV)
        told.scale = scale
        return scale
    }

    /// What the values of a rendering of `pix` lie in, but for what it shows
    /// as black outside the shutter and beside the image: values far below the
    /// least of the series, or, of an image shown inverted, far above the
    /// greatest. An image that is in no series knows the values of none.
    private static func valuesHeld(byRenderingsOf pix: DCMPix) -> ClosedRange<Float> {
        pix.displayInverted ? CaptureRaster.span(-.infinity, max(pix.maxValueOfSeries, pix.fullwl + pix.fullww / 2))
            : CaptureRaster.span(min(pix.minValueOfSeries, pix.fullwl - pix.fullww / 2), .infinity)
    }
}
