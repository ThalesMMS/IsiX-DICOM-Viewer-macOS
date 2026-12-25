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

/// An export over a dose grid (RT Dose, PS 3.3 C.8.8.3), whose samples are the
/// dose divided by Dose Grid Scaling. The viewer has the dose itself in
/// memory. Left with the scaling of the source, the dose written was scaled a
/// second time by every reader: 60 Gy came back as 0.06.
extension SecondaryCaptureExport {

    public static let doseGridScaling: UInt32 = 0x3004_000E

    /// Where the frames of the source lie. The image is one of them, and its
    /// own position is in Image Position (Patient).
    static let gridFrameOffsetVector: UInt32 = 0x3004_000C

    /// Whether the image is written as a dose grid of one frame: 16-bit
    /// samples over a dose grid whose class it keeps. A picture of the screen
    /// is not dose, and is a secondary capture.
    public static func keepsDoseGrid(_ image: Image, modalityAsSource: Bool, source: Source) -> Bool {
        source.isDoseGrid && image.bitsPerSample == 16
            && !writesSecondaryCapture(modalityAsSource: modalityAsSource, samplesPerPixel: image.samplesPerPixel)
    }

    /// The image and its samples as a dose grid can hold them, or nil when
    /// they are so already. Its values are the samples times one scaling, with
    /// no intercept to add: samples shifted by an offset are written without
    /// it, by the same scaling when they fit in 16 bits. They are unsigned
    /// unless there is a negative value, which only a difference of doses has.
    public static func doseGrid(_ image: Image, samples: UnsafeRawBufferPointer) -> (image: Image, samples: [UInt16])? {
        guard !image.isSigned, image.offset != 0, image.slope > 0, image.slope.isFinite else { return nil }
        let slope = Double(image.slope), offset = Double(image.offset)
        let doses = stride(from: 0, to: samples.count - 1, by: 2).map {
            Double(samples.loadUnaligned(fromByteOffset: $0, as: UInt16.self)) * slope + offset
        }
        guard let low = doses.min(), let high = doses.max() else { return nil }
        var grid = image
        grid.offset = 0
        grid.isSigned = low < 0
        grid.slope = max(image.slope, Float(low < 0 ? max(high / 32767, -low / 32768) : high / 65535))
        let scaling = Double(grid.slope)
        return (grid, doses.map { dose in
            let sample = (dose / scaling).rounded()
            return low < 0 ? UInt16(bitPattern: Int16(min(max(sample, -32768), 32767))) : UInt16(min(sample, 65535))
        })
    }

    /// What an export over a dose grid says of the dose: the scaling of its
    /// samples when it is one, and nothing when it is not.
    static func doseEdits(_ image: Image, keepsDoseGrid: Bool, source: Source) -> [Edit] {
        guard source.isDoseGrid else { return [] }
        return [.remove(gridFrameOffsetVector), keepsDoseGrid ? .put(doseGridScaling, slopeText(image.slope)) : .remove(doseGridScaling)]
    }
}
