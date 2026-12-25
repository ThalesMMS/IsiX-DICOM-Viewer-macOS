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

/// Candidate paths from a user-selected seed through one binary lumen. No
/// anatomical names are inferred. Coordinates are centres on the source grid.
public struct VesselMaskBranch: Sendable, Equatable {
    public let nodes: [SIMD3<Double>]
    public let lengthMM: Double
}

public enum VesselMaskError: Error, Equatable {
    case invalidGrid, missingSeed, disconnected, noBranch, tooLarge
}

/// Native-endian labels, x fastest. All work except the read of the labels
/// scales with the number of selected voxels, capped before building a graph.
public enum VesselMaskBranches {
    public static func trace(labels: Data, bytesPerLabel: Int, value: Int, dimensions: SIMD3<Int>,
                             spacing: SIMD3<Double>, start: SIMD3<Double>,
                             progress: (Double) -> Void = { _ in }) throws -> [VesselMaskBranch] {
        try Task.checkCancellation()
        guard bytesPerLabel == 1 || bytesPerLabel == 2,
              value > 0, value <= (bytesPerLabel == 1 ? 255 : 65535),
              dimensions.min() > 0, dimensions.max() <= 65_535,
              dimensions.x * dimensions.y * dimensions.z * bytesPerLabel == labels.count,
              (0..<3).allSatisfy({ (0.001...100).contains(spacing[$0]) }) else {
            throw VesselMaskError.invalidGrid
        }
        guard (0..<3).allSatisfy({ start[$0].isFinite && start[$0] > -0.5 && start[$0] < Double(dimensions[$0]) - 0.5 }) else {
            throw VesselMaskError.missingSeed
        }
        let seed = SIMD3<Int>(start.rounded(.toNearestOrAwayFromZero))
        let grid = try LumenGrid(labels, bytesPerLabel, value, dimensions, spacing)
        guard let root = grid.lookup[grid.key(seed)] else { throw VesselMaskError.missingSeed }
        progress(0.2)
        let radii = try grid.clearance()
        progress(0.4)
        let parent = try grid.tree(root: root, radii: radii)
        progress(0.7)
        let branches = try grid.endpoints(root: root, parent: parent, radii: radii)
        progress(1)
        return branches
    }
}

private struct LumenGrid {
    /// A one-voxel halo in the keys keeps neighbours from wrapping rows.
    let pitch: Int, plane: Int
    var keys = [Int]()
    var lookup = [Int: Int]()
    let spacing: SIMD3<Double>
    struct Edge {
        let offset: Int
        let length: Double
        /// A diagonal can only cut a corner if the entire cell is inside.
        let required: [Int]
    }
    var edges = [Edge]()

    func key(_ p: SIMD3<Int>) -> Int { p.x + p.y * pitch + p.z * plane }
    func point(_ index: Int) -> SIMD3<Double> {
        let k = keys[index]
        return SIMD3(Double(k % pitch), Double((k % plane) / pitch), Double(k / plane))
    }

    init(_ labels: Data, _ size: Int, _ value: Int, _ shape: SIMD3<Int>, _ spacing: SIMD3<Double>) throws {
        self.spacing = spacing
        pitch = shape.x + 2
        plane = pitch * (shape.y + 2)
        try labels.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let slice = shape.x * shape.y
            for i in 0..<(labels.count / size) {
                if i & 0xffff == 0 { try Task.checkCancellation() }
                let label = size == 1 ? Int(bytes[i]) : Int(bytes.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
                guard label == value else { continue }
                guard keys.count < 500_000 else { throw VesselMaskError.tooLarge }
                let k = key(SIMD3(i % shape.x, (i % slice) / shape.x, i / slice))
                lookup[k] = keys.count
                keys.append(k)
            }
        }
        for z in -1...1 {
            for y in -1...1 {
                for x in -1...1 where x != 0 || y != 0 || z != 0 {
                    let offset = key(SIMD3(x, y, z))
                    let axes = [x, y * pitch, z * plane].filter { $0 != 0 }
                    let required = axes.count == 1 ? [] : axes.count == 2 ? axes : axes + axes.map { offset - $0 }
                    let mm = SIMD3(Double(x), Double(y), Double(z)) * spacing
                    edges.append(Edge(offset: offset, length: (mm * mm).sum().squareRoot(), required: required))
                }
            }
        }
    }

    /// Multi-source chamfer distance to the nearest exterior voxel. The
    /// same physical metric is used to suppress short spurs after each path.
    func clearance() throws -> [Double] {
        let queue = VesselSearchQueue()
        var radius = [Double](repeating: .infinity, count: keys.count)
        for (i, k) in keys.enumerated() {
            if i & 1023 == 0 { try Task.checkCancellation() }
            for edge in edges where edge.length < radius[i] && lookup[k + edge.offset] == nil {
                radius[i] = edge.length
            }
            if radius[i].isFinite { queue.push(.init(estimate: radius[i], g: 0, index: i)) }
        }
        try propagate(queue, distance: &radius)
        return radius
    }

    private func propagate(_ queue: VesselSearchQueue, distance: inout [Double]) throws {
        while !queue.isEmpty {
            try Task.checkCancellation()
            let next = queue.pop(), i = next.index
            guard distance[i] == next.estimate else { continue }
            for edge in edges {
                let improved = next.estimate + edge.length
                if let j = lookup[keys[i] + edge.offset], improved < distance[j] {
                    distance[j] = improved
                    queue.push(.init(estimate: improved, g: 0, index: j))
                }
            }
        }
    }

    /// Dijkstra on the selected voxels. Cost per millimetre is higher near
    /// the boundary. Neither a gap nor two touching corners form a bridge.
    func tree(root: Int, radii: [Double]) throws -> [Int] {
        let queue = VesselSearchQueue()
        var parent = [Int](repeating: -1, count: keys.count)
        var cost = [Double](repeating: .infinity, count: keys.count)
        let penalty = radii.map { 1 + 4 / ($0 * $0) }
        cost[root] = 0
        parent[root] = root
        queue.push(.init(estimate: 0, g: 0, index: root))
        while !queue.isEmpty {
            try Task.checkCancellation()
            let next = queue.pop(), i = next.index
            guard cost[i] == next.estimate else { continue }
            let k = keys[i]
            for edge in edges {
                guard let j = lookup[k + edge.offset] else { continue }
                let improved = next.estimate + edge.length * (penalty[i] + penalty[j]) / 2
                guard improved < cost[j], edge.required.allSatisfy({ lookup[k + $0] != nil }) else { continue }
                cost[j] = improved
                parent[j] = i
                queue.push(.init(estimate: improved, g: 0, index: j))
            }
        }
        guard !parent.contains(-1) else { throw VesselMaskError.disconnected }
        return parent
    }

    /// Start at the furthest medial point. Each accepted path removes its
    /// surrounding lumen from contention. A residual extension must project
    /// at least 3 mm beyond that envelope to warrant a separate choice.
    func endpoints(root: Int, parent: [Int], radii: [Double]) throws -> [VesselMaskBranch] {
        let queue = VesselSearchQueue()
        var uncovered = [Double](repeating: .infinity, count: keys.count)
        uncovered[root] = 0
        queue.push(.init(estimate: 0, g: 0, index: root))
        var result = [VesselMaskBranch]()
        while true {
            try propagate(queue, distance: &uncovered)
            var best = -1, score = 0.0
            for i in keys.indices where uncovered[i] >= 3 {
                let candidate = uncovered[i] + 2 * radii[i]
                if candidate > score { best = i; score = candidate }
            }
            guard best >= 0 else { break }
            guard result.count < 32 else { throw VesselMaskError.tooLarge }
            var nodes = [SIMD3<Double>](), length = 0.0
            var i = best
            while true {
                guard nodes.count < 2048 else { throw VesselMaskError.tooLarge }
                let node = point(i)
                if let previous = nodes.last {
                    let step = spacing * (node - previous)
                    length += (step * step).sum().squareRoot()
                }
                nodes.append(node)
                let cover = -2 * radii[i]
                if cover < uncovered[i] {
                    uncovered[i] = cover
                    queue.push(.init(estimate: cover, g: 0, index: i))
                }
                if i == root { break }
                i = parent[i]
            }
            result.append(VesselMaskBranch(nodes: nodes.reversed(), lengthMM: length))
        }
        guard !result.isEmpty else { throw VesselMaskError.noBranch }
        return result
    }
}
