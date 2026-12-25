/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, �version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. �See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. �If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: � OsiriX
 �Copyright (c) OsiriX Team
 �All rights reserved.
 �Distributed under GNU - LGPL
 �
 �See http://www.osirix-viewer.com/copyright.html for details.
 � � This software is distributed WITHOUT ANY WARRANTY; without even
 � � the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 � � PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Accelerate
import Foundation

/// The window an image is shown with: what a request for a level and a width
/// becomes, and the full window that shows every value it holds.
public enum ImageWindow {
    /// The window a request asks for, or nil when it asks for the full
    /// window: a width of zero (with any level), and anything that is not a
    /// number, mean automatic selection.
    ///
    /// On an image whose full width is over 256 the window is in whole values:
    /// a width under one becomes two, and a window that does not start at
    /// zero is truncated to integers. No width is under a thousandth of the
    /// rescale slope.
    public static func requested(level: Float, width: Float, fullWidth: Float, slope: Float) -> (level: Float, width: Float)? {
        if width == 0 || width.isNaN || width.isInfinite || level.isNaN || level.isInfinite { return nil }
        var level = level, width = width
        if fullWidth > 256 {
            if width < 1 { width = 2 }
            if level - width / 2 == 0 {
                level = width / 2
            } else {
                width = Float(cInt(width))
                level = Float(cInt(level))
            }
        }
        if Double(width) < 0.001 * Double(slope) { width = Float(0.001 * Double(slope)) }
        return (level, width)
    }

    /// The window that shows every value of an image: from its smallest to
    /// its largest, twenty wide when the image is flat; 0...255 for colour.
    public static func full(_ pixels: UnsafePointer<Float>, count: Int, isRGB: Bool) -> (level: Float, width: Float) {
        full(isRGB ? (0, 255) : extremes(pixels, count: count))
    }

    private static let flatWidth: Float = 20

    private static func full(_ extremes: (low: Float, high: Float)) -> (level: Float, width: Float) {
        let low = extremes.low, high = low == extremes.high ? low + flatWidth : extremes.high
        return (low + (high - low) / 2, high - low)
    }

    /// The smallest and the largest value of an image of `count` pixels, of those
    /// that are finite when some are not; zero and zero when none is.
    public static func extremes(_ pixels: UnsafePointer<Float>, count: Int) -> (low: Float, high: Float) {
        var low: Float = 0, high: Float = 0
        vDSP_minv(pixels, 1, &low, vDSP_Length(count))
        vDSP_maxv(pixels, 1, &high, vDSP_Length(count))
        // One NaN, as outside the mask of a statistical map, makes both of them NaN.
        if low.isFinite && high.isFinite { return (low, high) }
        (low, high) = (.infinity, -.infinity)
        for i in 0..<max(count, 0) where pixels[i].isFinite {
            low = min(low, pixels[i])
            high = max(high, pixels[i])
        }
        return low <= high ? (low, high) : (0, 0)
    }

    /// The window of a series shown with the one `full` makes up for a flat
    /// image, which says nothing of the others: the full window of the first
    /// image with more than one value. `extremes` are those of its images; nil
    /// when the window is another, or no image has a range.
    public static func inPlaceOfFlat(level: Float, width: Float,
                                     extremes: some Sequence<(low: Float, high: Float)>) -> (level: Float, width: Float)? {
        // Reading the images is for this window only. Its width is not exact far from zero.
        guard abs(width - flatWidth) <= 1 else { return nil }
        var isOfFlat = false, range: (level: Float, width: Float)?
        for image in extremes where image.low.isFinite && image.high.isFinite {
            let window = full(image)
            if image.low == image.high {
                isOfFlat = isOfFlat || window == (level, width)
            } else if range == nil {
                range = window
            }
            if isOfFlat, range != nil { return range }
        }
        return nil
    }

    /// A float converted to a C `int` the way arm64 converts it: truncated,
    /// saturated at the ends of the range, and zero for NaN.
    static func cInt(_ value: Float) -> Int32 {
        if value.isNaN { return 0 }
        if value >= Float(Int32.max) { return Int32.max }
        if value <= Float(Int32.min) { return Int32.min }
        return Int32(value)
    }
}
