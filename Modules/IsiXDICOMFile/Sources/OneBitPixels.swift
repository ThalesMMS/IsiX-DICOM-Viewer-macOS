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

/// Native pixels of one bit, as scanned documents have them: eight to a byte
/// from the least significant bit on, the frames one after another with no
/// padding but at the very end (PS3.5 8.1.1), so that a frame can begin in the
/// middle of a byte.
public enum OneBitPixels {
    /// Whether an image of one bit per pixel is drawn: only a grey and native one.
    /// The incoming check refuses the others, and the viewer says why it is empty.
    public static func areDrawn(samplesPerPixel: Int, photometricInterpretation: String?, encapsulated: Bool) -> Bool {
        let photometric = photometricInterpretation?.trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")).uppercased()
        return samplesPerPixel == 1 && !encapsulated && (photometric == "MONOCHROME1" || photometric == "MONOCHROME2")
    }

    /// The bytes that `pixels` pixels take.
    public static func byteCount(_ pixels: Int) -> Int { pixels / 8 + (pixels % 8 == 0 ? 0 : 1) }

    /// The frame `index` of `stored`, of `pixels` pixels each, moved to begin at
    /// a byte; nil when `stored` does not have all of it.
    public static func frame(at index: Int, pixels: Int, in stored: UnsafeRawBufferPointer) -> Data? {
        guard index >= 0, pixels > 0, pixels <= stored.count * 8 / (index + 1) else { return nil }
        let start = index * pixels, shift = start % 8, length = byteCount(pixels)
        var frame = Data(count: length)
        for i in 0..<length {
            let at = start / 8 + i
            var byte = stored[at] >> shift
            if shift > 0, at + 1 < stored.count { byte |= stored[at + 1] << (8 - shift) }
            frame[i] = byte
        }
        // The pixels of the next frame, in the last byte of this one.
        if pixels % 8 != 0 { frame[length - 1] &= UInt8(1 << (pixels % 8)) - 1 }
        return frame
    }
}
