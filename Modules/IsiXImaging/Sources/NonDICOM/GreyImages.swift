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
import CoreGraphics

/// Grey pictures of more than 8 bits a pixel, as the values of their file.
///
/// ARGBImages draws at 8 bits a component: of a radiograph that keeps 0 to 4095
/// in a 16-bit PNG it leaves 17 tones.
public enum GreyImages {
    /// Whether `image` has one channel of more than 8 bits, and no transparency.
    public static func isDeep(_ image: CGImage) -> Bool {
        guard image.colorSpace?.model == .monochrome, image.bitsPerComponent > 8 else { return false }
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return true
        default: return false
        }
    }

    /// Draws `image` into `values` (`width` x `height`), 0 to 65535, in the
    /// colour space of the image itself: another one would change the values.
    /// False when no context could be made; `values` is then left as it was.
    public static func draw(_ image: CGImage, width: Int, height: Int, into values: UnsafeMutablePointer<Float>) -> Bool {
        let info = CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard width > 0, height > 0, let space = image.colorSpace,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: 0,
                                      space: space, bitmapInfo: info), let samples = context.data else { return false }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        for y in 0..<height {
            let row = (samples + y * context.bytesPerRow).assumingMemoryBound(to: UInt16.self)
            vDSP_vfltu16(row, 1, values + y * width, 1, vDSP_Length(width))
        }
        return true
    }
}
