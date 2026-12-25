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
import Foundation

/// What the crop of the 3D view leaves of an outline the scissors draw through
/// the volume, in voxels of the images in their order.
///
/// The scissors cut the volume plane by plane, each with the polygon where the
/// outline meets it. The faces of a crop box turned by the user, or of the box
/// of a series acquired obliquely, cross those planes: each polygon ends where
/// the crop does, so that nothing it hides is cut.
///
/// A plane is given by its orientation and number, as DCMPix fills it: 0 for
/// the columns of the images (its points are row, image), 1 for their rows
/// (column, image), 2 for the images (column, row).
public struct ScissorCrop: Sendable {
    /// a·x + b·y + c·z + d, the distance in voxels to a face from the side it keeps.
    private let faces: [[Double]]
    private let size: [Int]

    /// How far beyond a face the cut goes. The voxel nearest to the face is
    /// drawn with those inside, half a voxel away at most.
    private static let reach = 0.5

    /// - Parameters:
    ///   - planes: the crop as VolumeCropPlanes gives it, four floats a plane.
    ///   - size: the columns, the rows and the number of the images.
    ///   - flipped: whether the renderer holds the images in the opposite order.
    public init(planes: [Float], size: [Int], flipped: Bool) {
        self.size = size
        faces = stride(from: 0, to: planes.count / 4 * 4, by: 4).compactMap { i in
            var face = planes[i..<i + 4].map { Double($0) }
            let length = (face[0] * face[0] + face[1] * face[1] + face[2] * face[2]).squareRoot()
            guard length > 0 else { return nil }
            face = face.map { $0 / length }
            if flipped {
                face[3] += face[2] * Double(size[2] - 1)
                face[2] = -face[2]
            }
            return face
        }
    }

    // MARK: - The box around what is kept

    /// The least box, along the axes of the voxels, of what the crop leaves of
    /// the volume: xmin, xmax, ymin, ymax, zmin, zmax. Nil when it leaves nothing.
    public var bounds: [Double]? {
        var sides = faces
        for axis in 0..<3 {
            var low = [0.0, 0, 0, 0], high = [0.0, 0, 0, Double(size[axis] - 1)]
            low[axis] = 1
            high[axis] = -1
            sides += [low, high]
        }
        var box: [Double]?
        // The corners: where three sides meet, within all the others.
        for i in sides.indices {
            for j in sides.indices[(i + 1)...] {
                for k in sides.indices[(j + 1)...] {
                    guard let corner = Self.meeting(sides[i], sides[j], sides[k]),
                          sides.allSatisfy({ $0[0] * corner[0] + $0[1] * corner[1] + $0[2] * corner[2] + $0[3] >= -1e-3 }) else { continue }
                    var grown = box ?? corner.flatMap { [$0, $0] }
                    for axis in 0..<3 {
                        grown[2 * axis] = min(grown[2 * axis], corner[axis])
                        grown[2 * axis + 1] = max(grown[2 * axis + 1], corner[axis])
                    }
                    box = grown
                }
            }
        }
        return box
    }

    /// The point three planes share, nil when two of them are parallel or the three share a line.
    private static func meeting(_ a: [Double], _ b: [Double], _ c: [Double]) -> [Double]? {
        func cross(_ u: [Double], _ v: [Double]) -> [Double] {
            [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]]
        }
        let bc = cross(b, c), ca = cross(c, a), ab = cross(a, b)
        let volume = a[0] * bc[0] + a[1] * bc[1] + a[2] * bc[2]
        guard abs(volume) > 1e-9 else { return nil }
        return (0..<3).map { -(a[3] * bc[$0] + b[3] * ca[$0] + c[3] * ab[$0]) / volume }
    }

    // MARK: - The outline on a plane

    /// The parts of `polygon`, on plane `index` of `orientation`, that the crop
    /// leaves, with their vertices on voxels: the polygon itself when the crop
    /// does not reach it, none when it hides it all, and several when a face
    /// crosses a polygon that is not convex.
    public func parts(of polygon: [CGPoint], orientation: Int, index: Int) -> [[CGPoint]] {
        let axes = [(1, 2, 0), (0, 2, 1), (0, 1, 2)][orientation]
        let lines = faces.map { Line(u: $0[axes.0], v: $0[axes.1], w: $0[axes.2] * Double(index) + $0[3] + Self.reach) }
        var parts = polygon.isEmpty ? [] : [polygon]
        for line in lines { parts = parts.flatMap { line.kept(of: $0) } }
        return parts == [polygon] ? parts : parts.map { $0.map { Self.voxel(at: $0, within: lines) } }
    }

    /// Of the four voxels around `point`, the nearest that the cut may reach, or
    /// the one deepest in the crop when it may reach none of them.
    private static func voxel(at point: CGPoint, within lines: [Line]) -> CGPoint {
        let around = [point.x.rounded(.down), point.x.rounded(.up)].flatMap { x in
            [point.y.rounded(.down), point.y.rounded(.up)].map { CGPoint(x: x, y: $0) }
        }
        func depth(_ p: CGPoint) -> Double { lines.map { $0.distance(p) }.min() ?? 0 }
        func away(_ p: CGPoint) -> Double { Double(hypot(p.x - point.x, p.y - point.y)) }
        return around.filter { depth($0) >= 0 }.min { away($0) < away($1) } ?? around.max { depth($0) < depth($1) } ?? point
    }

    /// Where a face of the crop crosses a plane: u·x + v·y + w, positive on the side kept.
    private struct Line {
        var u: Double, v: Double, w: Double

        func distance(_ p: CGPoint) -> Double { u * Double(p.x) + v * Double(p.y) + w }

        /// The parts of `polygon` on the side kept. Its sides that cross the line
        /// do so in pairs: along the line, the polygon lies between the first and
        /// the second crossing, the third and the fourth, and each part is closed there.
        func kept(of polygon: [CGPoint]) -> [[CGPoint]] {
            let distances = polygon.map(distance)
            guard let hidden = distances.firstIndex(where: { $0 < 0 }) else { return [polygon] }

            // The runs of vertices kept, each from the crossing it comes in by to the one it leaves by.
            var runs: [[CGPoint]] = []
            for step in 1...polygon.count {
                let from = (hidden + step - 1) % polygon.count, to = (hidden + step) % polygon.count
                if (distances[from] < 0) != (distances[to] < 0) {
                    let t: CGFloat = distances[from] / (distances[from] - distances[to]), a = polygon[from], b = polygon[to]
                    let crossing = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                    if distances[from] < 0 { runs.append([crossing]) } else { runs[runs.count - 1].append(crossing) }
                }
                if distances[to] >= 0 { runs[runs.count - 1].append(polygon[to]) }
            }

            // Ends 2n and 2n + 1 are the first and the last point of run n.
            func point(_ end: Int) -> CGPoint { end % 2 == 0 ? runs[end / 2][0] : runs[end / 2][runs[end / 2].count - 1] }
            let places = (0..<2 * runs.count).map { end -> Double in
                let p = point(end)
                return u * Double(p.y) - v * Double(p.x)
            }
            let along = places.indices.sorted { places[$0] < places[$1] }
            var partner = [Int](repeating: 0, count: along.count)
            for pair in stride(from: 0, to: along.count, by: 2) {
                partner[along[pair]] = along[pair + 1]
                partner[along[pair + 1]] = along[pair]
            }

            var parts: [[CGPoint]] = [], taken = [Bool](repeating: false, count: runs.count)
            for run in runs.indices where !taken[run] {
                var part: [CGPoint] = [], end = 2 * run
                while !taken[end / 2] {
                    taken[end / 2] = true
                    part += end % 2 == 0 ? runs[end / 2] : runs[end / 2].reversed()
                    let next = partner[end ^ 1]
                    part += steps(from: point(end ^ 1), to: point(next))
                    end = next
                }
                parts.append(part)
            }
            return parts
        }

        /// The first voxel kept on each row the line crosses between two of its
        /// points: a side drawn from one end to the other would miss some, or pass them.
        private func steps(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
            let low = Int(min(a.y, b.y).rounded(.down)) + 1, high = Int(max(a.y, b.y).rounded(.up)) - 1
            guard low <= high, abs(u) > 1e-9 else { return [] }
            let rows = (low...high).map { y in
                let x = -(v * Double(y) + w) / u
                return CGPoint(x: (u > 0 ? x.rounded(.up) : x.rounded(.down)), y: Double(y))
            }
            return a.y < b.y ? rows : rows.reversed()
        }
    }
}
