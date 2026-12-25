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

/// The images a 2D viewer sends to a DICOM node: those of the slices it
/// shows, or, once a change of plane made these slices, the images they were
/// made of. The new slices are all given for the first of these.
public enum ViewerSendSelection {
    /// Every image of every time point, each once, in the order shown.
    /// `shown` has the image each slice is given for, time point by time point.
    public static func all<Image: Hashable>(shown: [[Image]], originals: [[Image]]?) -> [Image] {
        var seen = Set<Image>()
        return (originals ?? shown).joined().filter { seen.insert($0).inserted }
    }

    /// The image of the slice on screen; nil when that slice was made by a
    /// change of plane and is no image of the series.
    public static func current<Image>(shown: [Image], index: Int, originals: [[Image]]?) -> Image? {
        originals == nil && shown.indices.contains(index) ? shown[index] : nil
    }
}
