//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The moves the 3D position panel asks for a series: how many pixels along x
/// and y, and slice intervals along z, its origin goes.
///
/// The panel has two pads, each a picture of a plane that its mode chooses
/// (the plane of the mode, then the axial one, or the coronal one in the axial
/// mode), with a button at each side. A button and a drag towards it move the
/// series along the same axis: both are read from the two axes of the plane.
public enum PositionPanelMove {
    /// The axes (0 x, 1 y, 2 z) across and up the plane that pad `pad` (0 the
    /// first, 1 the second) shows in `mode` (0 axial, 1 coronal, 2 sagittal).
    private static func axes(mode: Int, pad: Int) -> (across: Int, up: Int)? {
        switch (mode, pad) {
        case (0, 0), (1, 1), (2, 1): return (0, 1) // axial
        case (0, 1), (1, 0): return (0, 2)         // coronal
        case (2, 0): return (1, 2)                 // sagittal
        default: return nil
        }
    }

    /// The move of the button with this tag: half a step towards its side of
    /// the pad. Tags 0 to 3 are the right, left, top and bottom of the first
    /// pad; 4 to 7 the top, bottom, right and left of the second.
    public static func button(_ tag: Int, mode: Int) -> [Float] {
        switch tag {
        case 0: return drag(right: 1, up: 0, mode: mode, pad: 0)
        case 1: return drag(right: -1, up: 0, mode: mode, pad: 0)
        case 2: return drag(right: 0, up: 1, mode: mode, pad: 0)
        case 3: return drag(right: 0, up: -1, mode: mode, pad: 0)
        case 4: return drag(right: 0, up: 1, mode: mode, pad: 1)
        case 5: return drag(right: 0, up: -1, mode: mode, pad: 1)
        case 6: return drag(right: 1, up: 0, mode: mode, pad: 1)
        case 7: return drag(right: -1, up: 0, mode: mode, pad: 1)
        default: return [0, 0, 0]
        }
    }

    /// The move of a drag of this many points in pad `pad`: half a step a point.
    public static func drag(right: Float, up: Float, mode: Int, pad: Int) -> [Float] {
        var move: [Float] = [0, 0, 0]
        guard let axes = axes(mode: mode, pad: pad) else { return move }
        move[axes.across] = -right / 2
        move[axes.up] = up / 2
        return move
    }
}
