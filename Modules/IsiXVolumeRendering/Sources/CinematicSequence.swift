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

/// The premultiplied 15-bit RGBA image, including the opacity the compositor
/// needs for fusion. Sums up to 64 samples are exactly representable in Float.
public final class CinematicSequence {
    public static let still = 64
    public static let movie = 16
    private var sum = [Float]()
    private var scratch = [Float]()
    public private(set) var count = 0

    public init() {}

    public func reset() { count = 0 }

    public func append(_ picture: Data) -> Data? {
        guard !picture.isEmpty, picture.count.isMultiple(of: 8), count < Self.still else { return nil }
        let words = picture.count / 2
        let n = vDSP_Length(words)
        if sum.count != words {
            reset()
            sum = .init(repeating: 0, count: words)
            scratch = .init(repeating: 0, count: words)
        }
        picture.withUnsafeBytes {
            vDSP_vfltu16($0.bindMemory(to: UInt16.self).baseAddress!, 1, &scratch, 1, n)
        }
        if count == 0 { swap(&sum, &scratch) }
        else { sum.withUnsafeMutableBufferPointer { vDSP_vadd($0.baseAddress!, 1, scratch, 1, $0.baseAddress!, 1, n) } }
        count += 1
        var scale = 1 / Float(count)
        vDSP_vsmul(sum, 1, &scale, &scratch, 1, n)
        var output = Data(count: picture.count)
        output.withUnsafeMutableBytes {
            vDSP_vfixru16(scratch, 1, $0.bindMemory(to: UInt16.self).baseAddress!, 1, n)
        }
        return output
    }
}
