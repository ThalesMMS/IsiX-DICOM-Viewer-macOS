//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics

/// The frame of a picture of a curved path: the path runs along its width and
/// the vessel is in the middle of its height. A view that shows the path
/// upright turns the picture a quarter, so its own height is the width of the
/// picture; the pixels asked for and the millimeters covered must agree on it.
public struct CurvedReformatFrame: Equatable, Sendable {
    /// Along the path and across it, in points of the view.
    public let width: CGFloat
    public let height: CGFloat

    public init(view: CGSize, upright: Bool) {
        (width, height) = upright ? (view.height, view.width) : (view.width, view.height)
    }

    /// The millimeters the picture covers across a path of `pathLength`, which
    /// fills its width: the width of the sections across the path.
    public func heightCovered(pathLength: CGFloat) -> CGFloat {
        return pathLength / width * height
    }
}
