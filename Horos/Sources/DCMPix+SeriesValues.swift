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
import ObjectiveC

extension DCMPix {
    private static let seriesValuesKey = IdentityToken()

    /// What was found of the values of a series, and of which.
    private final class SeriesValues {
        let count: Int, pixels: UnsafeMutablePointer<Float>?, stated: ClosedRange<Float>
        let range: ClosedRange<Float>, areWhole: Bool

        init(count: Int, pixels: UnsafeMutablePointer<Float>?, stated: ClosedRange<Float>, range: ClosedRange<Float>, areWhole: Bool) {
            (self.count, self.pixels, self.stated, self.range, self.areWhole) = (count, pixels, stated, range, areWhole)
        }
    }

    /// The least and the greatest value of the series, or of this image when
    /// it is in none. `maxValueOfSeries` counts an image of one value, as the
    /// empty ones at the ends of a map are, as 20 wide, which is nothing to
    /// whole values and thousands of times the range of a map in mm2/s: those
    /// of a series with fractions are measured.
    @nonobjc final var seriesValueRange: ClosedRange<Float> { seriesValues.range }

    /// Whether every value of the series is a whole number, as those of a
    /// scanner's stored values with a whole rescale are. Colour has no values,
    /// and is whole.
    @nonobjc final var seriesValuesAreWhole: Bool { seriesValues.areWhole }

    /// It takes a look at every pixel: the answer is kept on the first image
    /// of the series while that has the same pixels and the series states the
    /// same extremes, which who changes its pixels has computed again.
    @nonobjc private final var seriesValues: SeriesValues {
        let stated = horos_pixArray == nil ? CaptureRaster.span(fullwl - fullww / 2, fullwl + fullww / 2)
            : CaptureRaster.span(minValueOfSeries, maxValueOfSeries)
        let images = horos_pixArray?.compactMap { $0 as? DCMPix } ?? [self]
        guard !isRGB, let first = images.first else {
            return SeriesValues(count: 0, pixels: nil, stated: stated, range: stated, areWhole: true)
        }
        if let known = objc_getAssociatedObject(first, Self.seriesValuesKey.key) as? SeriesValues,
           known.count == images.count, known.pixels == first.fImage, known.stated == stated {
            return known
        }
        let grey = images.filter { !$0.isRGB && $0.fImage != nil }
        let areWhole = grey.allSatisfy { CaptureRaster.areWhole($0.fImage, count: $0.pwidth * $0.pheight) }
        var range = stated
        if !areWhole {
            let extremes = grey.compactMap { CaptureRaster.extremes($0.fImage, count: $0.pwidth * $0.pheight) }
            if let least = extremes.map(\.lowerBound).min(), let greatest = extremes.map(\.upperBound).max() { range = least...greatest }
        }
        let found = SeriesValues(count: images.count, pixels: first.fImage, stated: stated, range: range, areWhole: areWhole)
        objc_setAssociatedObject(first, Self.seriesValuesKey.key, found, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return found
    }
}
