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

/// How the planes of two series lie to each other, for one to be drawn over
/// the other in a 2D viewer. The fused layer takes the pan, the scale and the
/// rotation of the image under it, and nothing turns it: series turned
/// against each other agree at the centre alone, whether they are turned out
/// of the plane or within it.
public enum FusionPlanes: Sendable, Equatable {
    /// The same normal and the same rows: a layer lies where it should.
    case aligned
    /// The same normal, the rows turned.
    case turnedInPlane
    /// Different normals.
    case notParallel

    /// The relation of two orientations (nine direction cosines: row, column,
    /// normal), whose directions are the same under `tolerance` radians. An
    /// orientation without a row says nothing of the turn. The angle of two
    /// directions a rounding makes more than equal is not a number: the same.
    public static func relation(_ a: [Float], _ b: [Float], tolerance: Float) -> FusionPlanes {
        if differ(a[6..<9], b[6..<9], tolerance) { return .notParallel }
        let known = a[0..<3].contains { $0 != 0 } && b[0..<3].contains { $0 != 0 }
        return known && differ(a[0..<3], b[0..<3], tolerance) ? .turnedInPlane : .aligned
    }

    private static func differ(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>, _ tolerance: Float) -> Bool {
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in PlaneGeometry.angle(a.baseAddress!, b.baseAddress!) > tolerance }
        }
    }
}
