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

/// The points of the 8-bit CLUT editor, kept in the order of their positions
/// with the colour of each in a list beside it.
public enum ColourTablePoints {

    /// The index the point at `index` has once it is moved to `position`, among
    /// the `positions` of all of them, itself included: the place to insert the
    /// point and its colour at after they are taken from `index`. On the
    /// position of another point, the one moved stays on the side it came from.
    public static func index(moving index: Int, to position: Int, among positions: [Int]) -> Int {
        guard positions.indices.contains(index), position != positions[index] else { return index }
        var others = positions
        let from = others.remove(at: index)
        return others.firstIndex { position > from ? $0 >= position : $0 > position } ?? others.count
    }
}
