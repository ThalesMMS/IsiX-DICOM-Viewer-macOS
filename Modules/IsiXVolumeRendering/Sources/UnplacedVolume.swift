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

/// The crop and the camera a 3D view had when they were set before its volume
/// had a ray caster. VTK gives such a volume no bounds: the crop box became the
/// cube of one unit each way about the origin of the patient's coordinates, and
/// the camera stayed on that origin instead of going to the volume's centre.
///
/// Views were opened, and saved, like that. Both are recognized by their exact
/// values, which no hand on the box or the camera leaves: a crop is never judged
/// by being small.
public enum UnplacedVolume {

    /// Whether six planes, three numbers each for the point and the normal, are
    /// the faces of the unit cube about the origin: each plane's point is the
    /// centre of a face, its normal along that face's axis, and no face is missing.
    public static func isCrop(origins: [Double], normals: [Double]) -> Bool {
        guard origins.count == 18, normals.count == 18 else { return false }
        var faces = Set<Int>()
        for plane in 0..<6 {
            let origin = origins[(3 * plane)..<(3 * plane + 3)].map { abs($0) < tolerance ? 0 : $0 }
            guard let axis = origin.firstIndex(where: { $0 != 0 }), abs(abs(origin[axis]) - 1) < tolerance,
                  origin.filter({ $0 != 0 }).count == 1,
                  abs(abs(normals[3 * plane + axis]) - 1) < tolerance else { return false }
            faces.insert(2 * axis + (origin[axis] > 0 ? 1 : 0))
        }
        return faces.count == 6
    }

    /// Whether a saved camera was never taken to the volume. Every framing looks
    /// at the centre of all that is drawn, and turning or zooming keeps the point
    /// looked at: a camera that looks at exactly the origin was not framed, unless
    /// one of `centers`, the volume's own and that of the volume with what is fused
    /// over it, is there. For one centred there, the distance and the parallel
    /// scale are those the camera was made with.
    public static func isCamera(position: [Double], focalPoint: [Double], parallelScale: Double,
                                centers: [[Double]]) -> Bool {
        guard position.count == 3, centers.allSatisfy({ $0.count == 3 }), focalPoint == [0, 0, 0] else { return false }
        if centers.allSatisfy({ length($0) > 1 }) { return true }
        return parallelScale == 1 && length(position) <= 1 + tolerance
    }

    private static let tolerance = 1e-6

    private static func length(_ v: [Double]) -> Double {
        (v[0] * v[0] + v[1] * v[1] + v[2] * v[2]).squareRoot()
    }
}
