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

/// The sizes of the pages of a document, among the elements read from a file.
/// A document has one frame a page, and its pages can have sizes of their own,
/// as an upright report with a chart on its side.
public enum DocumentPageSizes {
    /// Beside the size of the file, that of its first page, keeps the one of
    /// every page when they differ: `heightArray` and `widthArray`, one
    /// number a frame, as `sliceLocationArray` holds the locations.
    /// Nothing when they are the same.
    public static func elements(_ sizes: [(width: Int, height: Int)]) -> [String: Any] {
        guard let first = sizes.first, sizes.contains(where: { $0 != first }) else { return [:] }
        return ["widthArray": sizes.map { NSNumber(value: Int32(truncatingIfNeeded: $0.width)) },
                "heightArray": sizes.map { NSNumber(value: Int32(truncatingIfNeeded: $0.height)) }]
    }

    /// The `side` ("height" or "width") of the frame `frame`, from 0, of the
    /// file that `element` answers the elements of.
    public static func value(_ side: String, ofFrame frame: Int, _ element: (String) -> Any?) -> Any? {
        if let sizes = element(side + "Array") as? [NSNumber], sizes.indices.contains(frame) { return sizes[frame] }
        return element(side)
    }
}
