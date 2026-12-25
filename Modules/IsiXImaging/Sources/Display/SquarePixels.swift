//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Accelerate
import Foundation

/// The picture of an image whose rows and columns are not equally far apart,
/// made with square pixels. A viewer draws such an image in its proportions;
/// a file, a movie or a web page shows one pixel of the picture as wide as it
/// is high.
public enum SquarePixels {
    /// The longest side a JPEG can have.
    static let longestSide = 65_535

    /// The size with square pixels of a picture of `width` × `height` pixels,
    /// each `pixelRatio` times as high as it is wide. One side grows and none
    /// shrinks, so that no detail is lost. The size stays as it is without a
    /// ratio (zero, negative, not a number), and for one whose picture could
    /// not be written.
    public static func size(width: Int, height: Int, pixelRatio: Double) -> (width: Int, height: Int) {
        guard width > 0, height > 0, pixelRatio.isFinite, pixelRatio > 0 else { return (width, height) }
        let grown = pixelRatio > 1 ? Double(height) * pixelRatio : Double(width) / pixelRatio
        guard grown < Double(longestSide) + 0.5 else { return (width, height) }
        let side = Int(grown.rounded())
        return pixelRatio > 1 ? (width, max(side, height)) : (max(side, width), height)
    }

    /// Resamples an 8-bit picture, grey (one sample a pixel) or RGB (three),
    /// whose rows are `rowBytes` apart, into `destination`, whose rows are
    /// packed. False, with nothing to show there, when it cannot.
    public static func resample(_ source: UnsafeRawPointer, width: Int, height: Int, rowBytes: Int, samplesPerPixel: Int,
                                into destination: UnsafeMutableRawPointer, size: (width: Int, height: Int)) -> Bool {
        guard width > 0, height > 0, size.width > 0, size.height > 0 else { return false }
        func buffer(_ data: UnsafeMutableRawPointer?, _ width: Int, _ height: Int, _ rowBytes: Int) -> vImage_Buffer {
            vImage_Buffer(data: data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        }
        let flags = vImage_Flags(kvImageHighQualityResampling | kvImageEdgeExtend)
        var from = buffer(UnsafeMutableRawPointer(mutating: source), width, height, rowBytes)
        var to = buffer(destination, size.width, size.height, size.width * samplesPerPixel)
        switch samplesPerPixel {
        case 1:
            return vImageScale_Planar8(&from, &to, nil, flags) == kvImageNoError
        case 3:
            // vImage scales four samples a pixel, not three.
            guard let wide = malloc(width * height * 4) else { return false }
            defer { free(wide) }
            guard let scaled = malloc(size.width * size.height * 4) else { return false }
            defer { free(scaled) }
            var fourFrom = buffer(wide, width, height, width * 4), fourTo = buffer(scaled, size.width, size.height, size.width * 4)
            return vImageConvert_RGB888toARGB8888(&from, nil, 255, &fourFrom, false, vImage_Flags(kvImageNoFlags)) == kvImageNoError
                && vImageScale_ARGB8888(&fourFrom, &fourTo, nil, flags) == kvImageNoError
                && vImageConvert_ARGB8888toRGB888(&fourTo, &to, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        default:
            return false
        }
    }
}
