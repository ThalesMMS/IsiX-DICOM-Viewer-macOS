//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The geometry of one stretched curved reformat: a picture whose column `i`
/// shows the line through one point of a path along the projection normal,
/// rows apart by the sample spacing, so that the path runs across the picture
/// as its centerline.
///
/// A node of the path dragged over the picture is placed from this geometry
/// alone, kept from the picture the drag began on: the column gives the point
/// of the path that column shows, and the rows between the centerline and the
/// cursor give how far along the normal the node goes. Taking the column from
/// the picture and the point from the path the drag has already changed adds
/// each step's offset to the previous one: the node runs along the path to its
/// neighbour.
///
/// The cores are copied: a later change of the path does not reach them.
public struct StretchedReformatGeometry {
    /// The path the picture shows, in millimetres.
    private let path: BezierCore
    private let pathLength: Double
    /// The centerline in the picture's pixels: x the column, y the row, and z
    /// the relative position on the path of the point that column shows.
    private let centerline: BezierCore
    /// Unit vector of the direction in which the rows grow.
    public let projectionNormal: Vector3
    /// The point of the volume at mid-height of the picture.
    public let midHeightPoint: Vector3
    /// Millimetres between two columns, and between two rows.
    public let sampleSpacing: Double

    /// Nil when the picture places no point: a path or a centerline of fewer
    /// than two points, a zero normal, or a spacing that is not a positive
    /// finite number.
    public init?(path: BezierCore, centerline: BezierCore, projectionNormal: Vector3, midHeightPoint: Vector3,
                 sampleSpacing: Double) {
        let normal = projectionNormal.normalized
        guard path.count >= 2, centerline.count >= 2, !normal.isZero, Self.isFinite(normal),
              sampleSpacing.isFinite, sampleSpacing > 0 else {
            return nil
        }
        self.path = path.copy()
        self.pathLength = path.length
        self.centerline = centerline.copy()
        self.projectionNormal = normal
        self.midHeightPoint = midHeightPoint
        self.sampleSpacing = sampleSpacing
    }

    /// Where the centerline crosses the column: the relative position on the
    /// path of the point that column shows, and the row of the centerline
    /// there. Nil beyond the ends of the centerline, where the picture shows
    /// no point of the path.
    public func centerlineCrossing(atColumn column: Double) -> (relativePosition: Double, row: Double)? {
        guard column.isFinite,
              let crossing = centerline.intersections(with: Plane3(point: Vector3(column, 0, 0), normal: Vector3(1, 0, 0)),
                                                      count: 1).first else {
            return nil
        }
        return (crossing.vector.z, crossing.vector.y)
    }

    /// The point of the volume the picture shows at the pixel. Nil when its
    /// column misses the centerline: a dragged node then stays where it is,
    /// rather than going to the origin of the volume.
    public func point(atColumn column: Double, row: Double) -> Vector3? {
        guard row.isFinite, let crossing = centerlineCrossing(atColumn: column) else {
            return nil
        }
        let point = pathPoint(atRelativePosition: crossing.relativePosition)
            + projectionNormal * ((row - crossing.row) * sampleSpacing)
        return Self.isFinite(point) ? point : nil
    }

    /// The point of the path at a relative position, sampled as the path's
    /// vector at a relative position is; the end of the path when the sampling
    /// finds none.
    func pathPoint(atRelativePosition relativePosition: Double) -> Vector3 {
        let samples = path.samples(spacing: 0, startingDistance: relativePosition * pathLength, initialNormal: .zero, count: 1,
                                   vectors: true, tangents: false, normals: false)
        return samples.count > 0 ? samples.vectors[0] : path.vectorAtEnd
    }

    private static func isFinite(_ vector: Vector3) -> Bool {
        vector.x.isFinite && vector.y.isFinite && vector.z.isFinite
    }
}
