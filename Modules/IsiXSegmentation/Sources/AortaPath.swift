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
import simd

/// A cropped binary field in the native grid. All distances used for sampling,
/// path smoothing and calipers are in patient coordinates (millimetres).
struct AortaField: Sendable {
    typealias Point = SIMD3<Double>
    let origin: Point
    let basis, inverse: simd_double3x3
    let spacing: Point
    let lower: SIMD3<Int>
    let width, height, plane: Int
    let mask: [UInt8]
    let occupied: [Int]
    let dimensions: Point

    init(_ layer: MaskLayer, value: Int) throws {
        let volume = layer.volume
        let w = volume.columns, h = volume.rows, d = volume.slices
        guard let grid = layer.grid, let affine = grid.affine, d >= 3,
              !layer.key.frameOfReferenceUID.isEmpty, !layer.key.seriesInstanceUID.isEmpty,
              !layer.key.studyInstanceUID.isEmpty,
              layer.labels.contains(where: { $0.value == value && AortaProfile.matches($0) })
        else { throw AortaProfile.Failure.invalid }
        origin = affine.origin
        basis = .init(columns: (affine.columnStep, affine.rowStep, affine.sliceStep))
        let step = length(affine.sliceStep)
        guard step.isFinite, abs(dot(grid.normal, affine.sliceStep)) > 0.999 * step,
              abs(dot(grid.rowDirection, grid.columnDirection)) < 0.001,
              (0..<d).allSatisfy({ distance(grid.origins[$0], affine.origin + Double($0) * affine.sliceStep) <= min(0.05, step * 0.02) })
        else { throw AortaProfile.Failure.invalid }
        spacing = Point(grid.columnSpacing, grid.rowSpacing, step)
        guard spacing.min() >= 0.05, spacing.max() <= 10, basis.determinant.isFinite,
              abs(basis.determinant) > 1e-6 else { throw AortaProfile.Failure.invalid }
        inverse = basis.inverse
        dimensions = Point(Double(w), Double(h), Double(d))
        // Keep the working set proportional to the selected label, even in a
        // full-body, multi-label scan. Pad by a voxel for neighbour lookups.
        var minX = w, minY = h, minZ = d, maxX = 0, maxY = 0, maxZ = 0
        var indices = [Int]()
        let wide = volume.bytesPerLabel == 2
        try volume.storage.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for z in 0..<d {
                try Task.checkCancellation()
                for i in (z*w*h)..<((z+1)*w*h) {
                    let v = wide ? Int(raw.loadUnaligned(fromByteOffset: 2*i, as: UInt16.self)) : Int(raw[i])
                    if v != value { continue }
                    guard indices.count < 5_000_000 else { throw AortaProfile.Failure.limit }
                    let x = i % w, y = (i / w) % h
                    minX = min(minX,x); minY = min(minY,y); minZ = min(minZ,z)
                    maxX = max(maxX,x); maxY = max(maxY,y); maxZ = max(maxZ,z)
                    indices.append(i)
                }
            }
        }
        guard indices.count >= 32 else { throw AortaProfile.Failure.incomplete }
        lower = SIMD3(minX-1,minY-1,minZ-1)
        width = maxX - minX + 3
        height = maxY - minY + 3
        plane = width * height
        let count = plane * (maxZ - minZ + 3)
        guard count <= 20_000_000 else { throw AortaProfile.Failure.limit }
        var binary = [UInt8](repeating: 0, count: count)
        for i in indices.indices {
            let p = indices[i]
            let local = p % w - lower.x + (p / w % h - lower.y)*width + (p / (w*h) - lower.z)*plane
            indices[i] = local
            binary[local] = 1
        }
        occupied = indices
        mask = binary
    }

    func patient(_ i: Int) -> Point {
        origin + basis * Point(Double(i % width + lower.x), Double(i / width % height + lower.y), Double(i / plane + lower.z))
    }

    func native(_ point: Point) -> Point { inverse * (point - origin) }

    /// Trilinear interpolation at the label boundary avoids quantizing the
    /// section to whole source pixels. Never interpolate between label IDs.
    func sample(_ p: Point) -> Double {
        let q = native(p) - Point(lower)
        guard q.min() >= 0, q.x < Double(width-1), q.y < Double(height-1),
              q.z < Double(mask.count/plane-1) else { return 0 }
        let x = Int(q.x), y = Int(q.y), z = Int(q.z)
        let i = z*plane + y*width + x
        let a = q.x-Double(x), b = q.y-Double(y), c = q.z-Double(z)
        func line(_ k: Int) -> Double { (1-a)*Double(mask[k]) + a*Double(mask[k+1]) }
        func face(_ k: Int) -> Double { (1-b)*line(k) + b*line(k+width) }
        return (1-c)*face(i) + c*face(i+plane)
    }

    /// Two chamfer sweeps estimate clearance to the nearest background.
    /// Clearance steers the path only. Sections are measured on the mask.
    func path() throws -> [Point] {
        var offsets = [(Int,Float)]()
        for z in -1...0 {
            for y in -1...1 {
                for x in -1...1 {
                    let k = z*plane + y*width + x
                    if k < 0 { offsets.append((k, Float(length(basis * Point(Double(x),Double(y),Double(z)))))) }
                }
            }
        }
        var radius = [Float](repeating: 0, count: mask.count)
        for i in occupied { radius[i] = .infinity }
        for direction in [1,-1] {
            for j in occupied.indices {
                if j % 8192 == 0 { try Task.checkCancellation() }
                let i = occupied[direction == 1 ? j : occupied.count-1-j]
                var r = radius[i]
                for (delta, weight) in offsets { r = min(r, radius[i + direction*delta] + weight) }
                radius[i] = r
            }
        }
        guard let seed = occupied.max(by: { radius[$0] < radius[$1] }), radius[seed] > 0 else {
            throw AortaProfile.Failure.incomplete
        }
        // A face-connected graph prevents a diagonal corner or an isolated
        // label from bridging a break. Endpoints should have actual clearance,
        // rather than lying on one of the long, narrow side branches.
        // Limit the influence of a single wide bulge on the narrower ends
        // of the trunk. Use the clearance of its inner fifth as a ceiling.
        var histogram = [Int](repeating: 0, count: 256)
        for i in occupied { histogram[Int(radius[i] / radius[seed] * 255)] += 1 }
        var remainder = occupied.count/5
        var quantile = 255
        while quantile > 0, remainder > histogram[quantile] {
            remainder -= histogram[quantile]
            quantile -= 1
        }
        let reference = max(Float(spacing.min()), radius[seed] * min(0.8, Float(quantile)/255))
        let moves = [(1,Float(spacing.x)), (width,Float(spacing.y)), (plane,Float(spacing.z))]
        var costs = [Float](repeating: .infinity, count: mask.count)
        var back = [Int32](repeating: -1, count: mask.count)
        func search(from start: Int, target: Int?) throws -> Int {
            for i in occupied { costs[i] = .infinity }
            var queue = AortaQueue()
            queue.insert(start, 0)
            costs[start] = 0
            var end = start, visited = 0
            var best: Float = 0
            while let (i, cost) = queue.take() {
                if cost != costs[i] { continue }
                if i == target { return i }
                if visited % 4096 == 0 { try Task.checkCancellation() }
                visited += 1
                // A long, narrow branch can be farther away than the other
                // end of the vessel. Favour ends with sustained calibre.
                let fraction = min(1, radius[i] / reference)
                let score = cost * fraction * fraction
                if score > best { best = score; end = i }
                for (offset, step) in moves {
                    for next in [i-offset, i+offset] where mask[next] != 0 {
                        let clearance = (radius[i] + radius[next]) * 0.5
                        let weight = target == nil ? step : step / (clearance * clearance)
                        let proposed = cost + weight
                        if proposed < costs[next] {
                            costs[next] = proposed
                            back[next] = Int32(i)
                            queue.insert(next, proposed)
                        }
                    }
                }
            }
            guard visited == occupied.count else { throw AortaProfile.Failure.incomplete }
            return end
        }
        let begin = try search(from: seed, target: nil)
        let end = try search(from: begin, target: nil)
        guard begin != end else { throw AortaProfile.Failure.incomplete }
        var p = try search(from: begin, target: end)
        var path = [patient(p)]
        while p != begin {
            p = Int(back[p])
            guard p >= 0 else { throw AortaProfile.Failure.incomplete }
            path.append(patient(p))
        }
        return path
    }
}

private struct AortaQueue {
    private var items = [(Int,Float)]()

    mutating func insert(_ i: Int, _ cost: Float) {
        var position = items.count
        items.append((i,cost))
        while position > 0 {
            let parent = (position-1)/2
            guard items[parent].1 > cost else { break }
            items[position] = items[parent]
            position = parent
        }
        items[position] = (i,cost)
    }

    mutating func take() -> (Int,Float)? {
        guard let first = items.first else { return nil }
        let last = items.removeLast()
        if items.isEmpty { return first }
        var position = 0
        while position*2+1 < items.count {
            var child = position*2+1
            if child+1 < items.count, items[child+1].1 < items[child].1 { child += 1 }
            if items[child].1 >= last.1 { break }
            items[position] = items[child]
            position = child
        }
        items[position] = last
        return first
    }
}
