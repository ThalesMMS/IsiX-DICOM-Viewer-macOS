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

/// Which image of another series lies where each image of a series does, for
/// the two to be combined pixel by pixel. Unlike the synchronization of two
/// windows (SliceSynchronizer), which always has a nearest image to show, an
/// image with nothing at its position has no pair.
public enum SeriesImagePairing {
    /// An image: the normal of its plane, its centre, both in the patient, its
    /// thickness (0 when unknown) and its image type.
    public struct Image: Sendable, Equatable {
        public var normal: SIMD3<Float>
        public var center: SIMD3<Float>
        public var thickness: Float
        public var type: String

        public init(normal: SIMD3<Float>, center: SIMD3<Float>, thickness: Float = 0, type: String = "") {
            self.normal = normal
            self.center = center
            self.thickness = thickness
            self.type = type
        }
    }

    /// The area of an image in the patient: its first corner, the ends of its
    /// first row and of its first column, and its matrix.
    public struct Grid: Sendable, Equatable {
        public var origin: SIMD3<Float>
        public var rowEnd: SIMD3<Float>
        public var columnEnd: SIMD3<Float>
        public var columns: Int
        public var rows: Int

        public init(origin: SIMD3<Float>, rowEnd: SIMD3<Float>, columnEnd: SIMD3<Float>, columns: Int, rows: Int) {
            self.origin = origin
            self.rowEnd = rowEnd
            self.columnEnd = columnEnd
            self.columns = columns
            self.rows = rows
        }
    }

    /// Pixels this close, as a part of the pixel size, are at the same point:
    /// more than the rounding of the positions and directions in the files.
    static let samePixel: Float = 0.1

    /// Whether each pixel of `image` is at the point of the same pixel of
    /// `other`, an image of the same matrix, seen across the plane of `image`:
    /// how far apart the two planes are does not count. The pixel sizes, the
    /// positions in the plane and the directions of the axes are then the
    /// same. An image that does not say where its pixels are differs from none.
    public static func haveOneGrid(_ image: Grid, _ other: Grid) -> Bool {
        guard let (normal, pixel) = plane(image), plane(other) != nil else { return true }
        return [(image.origin, other.origin), (image.rowEnd, other.rowEnd), (image.columnEnd, other.columnEnd)].allSatisfy { own, others in
            let apart = others - own, across = apart - normal * dot(apart, normal)
            return dot(across, across).squareRoot() <= pixel * samePixel
        }
    }

    /// The resampling takes an only image as a slab of 0.1 mm: what is this
    /// far from its plane, in millimetres, is outside it.
    static let onlyImageReach: Float = 0.05

    /// Whether the whole of `image` lies in the plane of `other`, the only
    /// image of its series, which has values nowhere else to resample.
    public static func lies(_ image: Grid, inPlaneOf other: Grid) -> Bool {
        guard let (normal, _) = plane(other) else { return false }
        return [image.origin, image.rowEnd, image.columnEnd, image.rowEnd + image.columnEnd - image.origin].allSatisfy {
            abs(dot($0 - other.origin, normal)) < onlyImageReach
        }
    }

    /// The normal of the image and its smaller pixel size; nil without a plane.
    private static func plane(_ grid: Grid) -> (normal: SIMD3<Float>, pixel: Float)? {
        let row = grid.rowEnd - grid.origin, column = grid.columnEnd - grid.origin
        let width = dot(row, row).squareRoot(), height = dot(column, column).squareRoot()
        guard grid.columns > 0, grid.rows > 0, width > 0, height > 0 else { return nil }
        let a = row / width, b = column / height
        let normal = SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        let length = dot(normal, normal).squareRoot()
        guard length > 0.5 else { return nil }
        return (normal / length, min(width / Float(grid.columns), height / Float(grid.rows)))
    }

    /// Images this close, in millimetres, are at the same position.
    static let samePosition: Float = 0.01

    /// For each of `images`, the index in `others` of the parallel image
    /// (under `tolerance` radians) nearest its centre, or nil when that one is
    /// farther than half the interval between the parallel images of `others`
    /// (half its thickness when they are all at one position).
    ///
    /// A series can repeat a position: phases or image types stacked one after
    /// the other. An only image at a position goes with every image there. Of
    /// several, those of the same image type are taken when there are any, and
    /// the first goes with the first, the second with the second and so on,
    /// the images past them having no pair; an image alone at its position
    /// goes with the one of the phase of `shown`, the image of `others` on
    /// the screen.
    public static func pairs(of images: [Image], in others: [Image], shown: Int, tolerance: Float) -> [Int?] {
        var normal: SIMD3<Float>?, parallel: [Int] = [], reach: Float = 0
        return images.indices.map { index in
            let image = images[index]
            if normal != image.normal {
                normal = image.normal
                parallel = others.indices.filter { areParallel(image.normal, others[$0].normal, tolerance) }
                reach = interval(of: parallel.map { others[$0] }) / 2 + samePosition
            }
            func distance(_ other: Int) -> Float { abs(dot(image.center - others[other].center, others[other].normal)) }
            guard let nearest = parallel.min(by: { distance($0) < distance($1) }), distance(nearest) <= reach else { return nil }
            var found = parallel.filter { isAt(others[$0], others[nearest]) }
            guard found.count > 1 else { return nearest }
            var own = images.indices.filter { images[$0].normal == image.normal && isAt(images[$0], image) }
            let sameType = found.filter { others[$0].type == image.type }
            if !image.type.isEmpty && !sameType.isEmpty {
                found = sameType
                own = own.filter { images[$0].type == image.type }
            }
            if own.count > 1 {
                let place = own.firstIndex(of: index) ?? 0
                return place < found.count ? found[place] : nil
            }
            guard others.indices.contains(shown) else { return found[0] }
            let phase = parallel.filter { isAt(others[$0], others[shown]) && others[$0].type == others[shown].type }.firstIndex(of: shown) ?? 0
            return phase < found.count ? found[phase] : found[0]
        }
    }

    /// The usual distance between neighbouring positions of parallel images:
    /// the median, so that a missing image does not stretch it.
    private static func interval(of images: [Image]) -> Float {
        guard let first = images.first else { return 0 }
        let positions = images.map { dot($0.center - first.center, first.normal) }.sorted()
        let gaps = zip(positions.dropFirst(), positions).map { $0 - $1 }.filter { $0 > samePosition }.sorted()
        return gaps.isEmpty ? first.thickness : gaps[(gaps.count - 1) / 2]
    }

    private static func isAt(_ a: Image, _ b: Image) -> Bool {
        abs(dot(a.center - b.center, b.normal)) <= samePosition
    }

    private static func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        (a * b).sum()
    }

    /// The angle of two directions a rounding makes more than equal is not a
    /// number: they are parallel.
    private static func areParallel(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float) -> Bool {
        !(PlaneGeometry.angle([a.x, a.y, a.z], [b.x, b.y, b.z]) >= tolerance)
    }
}
