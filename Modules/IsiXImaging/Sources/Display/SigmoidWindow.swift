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

/// The curve a window stands for when the object says VOI LUT Function
/// (0028,1056) SIGMOID: 1 / (1 + exp(-4 (x - c) / w)), PS 3.3 C.11.2.1.3.1.
///
/// Where the straight window is black below c - w / 2 and white above
/// c + w / 2, the curve still tells values apart there (30 and 225 of 255), so
/// the table of it covers more than the window: `span` widths, at whose ends
/// the curve is within a shade of black and white.
public enum SigmoidWindow {
    /// How many window widths the table covers, around the centre.
    public static let span: Float = 4

    /// The curve, in the 4096 entries of a transfer function over a window
    /// `span` times as wide as the image's. Whoever draws through a table
    /// truncates 255 times the entry: half a shade is in it, for the nearest one.
    public static let table: Data = {
        let entries = (0..<4096).map { index -> Float in
            let widths = (Double(index) / 4096 - 0.5) * Double(span)
            return Float(1 / (1 + exp(-4 * widths)) + 0.5 / 255)
        }
        return entries.withUnsafeBufferPointer { Data(buffer: $0) }
    }()
}
