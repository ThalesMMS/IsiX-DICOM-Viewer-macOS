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

/// A regularly spaced axial CT stack. Signed steps describe the direction
/// of increasing pixel and slice indices in right/anterior/superior space.
public struct CTStructureTrace: Sendable {
    /// Nonzero pixels mark the interior. Texture padding carries no vote.
    struct Prompt: Sendable, Equatable {
        let x, y, width, height: Int
        let mask: [UInt8]
    }

    public struct Plane: Sendable {
        public let index: Int
        public let mask: [UInt8]
        public let count: Int
        public let bounds: CGRect
    }

    public struct Result: Sendable {
        public let window: CGRect
        public let planes: [Plane]
        public let label: UInt8
        public let scope: CTOrganModel.Scope
    }

    public static var supported: Bool { CTOrganNetwork.supported }
    private static let side = CTOrganNetwork.side
    private let dimensions: SIMD3<Int>
    private let spacingRAS: SIMD3<Double>
    private var scope: CTOrganModel.Scope = .organs
    private var step: SIMD3<Double> { scope.resolution / spacingRAS }
    private let strokeBounds: CGRect
    private let seed: Int
    private let center: SIMD3<Double>
    private let painted: [SIMD2<Int>]

    public init?(stroke: StructureBrushStroke, seed: Int, dimensions: SIMD3<Int>, spacingRAS: SIMD3<Double>) {
        guard let prompt = stroke.prompt() else { return nil }
        self.init(prompt: prompt, seed: seed, dimensions: dimensions, spacingRAS: spacingRAS)
    }

    init?(prompt: Prompt, seed: Int, dimensions: SIMD3<Int>, spacingRAS: SIMD3<Double>) {
        for i in 0..<3 {
            guard (2...16_384).contains(dimensions[i]), (0.1...8).contains(abs(spacingRAS[i])),
                  Double(dimensions[i]) * abs(spacingRAS[i]) >= 64 else { return nil }
        }
        guard (0..<dimensions.z).contains(seed) else { return nil }
        let x = prompt.x, y = prompt.y, width = prompt.width, height = prompt.height
        let mask = prompt.mask
        guard (1...16_384).contains(width), (1...16_384).contains(height), mask.count == width * height,
              (-width..<dimensions.x).contains(x), (-height..<dimensions.y).contains(y) else { return nil }
        var pixels = [SIMD2<Int>]()
        var left = dimensions.x, top = dimensions.y, right = 0, bottom = 0
        for i in mask.indices where mask[i] != 0 {
            let column = x + i % width, row = y + i / width
            guard (0..<dimensions.x).contains(column), (0..<dimensions.y).contains(row) else { continue }
            guard pixels.count < 1_048_576 else { return nil }
            pixels.append(SIMD2(column, row))
            left = min(left, column)
            right = max(right, column)
            top = min(top, row)
            bottom = max(bottom, row)
        }
        guard !pixels.isEmpty else { return nil }
        painted = pixels
        strokeBounds = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        self.seed = seed
        self.dimensions = dimensions
        self.spacingRAS = spacingRAS
        center = SIMD3(strokeBounds.midX - 0.5, strokeBounds.midY - 0.5, Double(seed))
    }

    private func trace(model: CTOrganModel,
                       read: @Sendable (Int, CGRect) async throws -> [Float]) async throws -> Result {
        var grid = self
        grid.scope = model.scope
        return try await grid.trace(read: read) { try await CTOrganNetwork.shared.labels($0, model: model) }
    }

    /// Preserve fine detail for small organs. Fetch the larger field only
    /// when needed, without retrying a cancelled operation or bad stack.
    public func automatic(load: @Sendable (CTOrganModel.Scope) async throws -> CTOrganModel,
                          read: @Sendable (Int, CGRect) async throws -> [Float]) async throws -> Result {
        let extent = max(strokeBounds.width * abs(spacingRAS.x), strokeBounds.height * abs(spacingRAS.y))
        if extent < Double(Self.side) * CTOrganModel.Scope.organs.resolution {
            let model = try await load(.organs)
            do {
                return try await trace(model: model, read: read)
            } catch CTOrganModel.Failure.ambiguous, CTOrganModel.Failure.truncated {
                try Task.checkCancellation()
            }
        }
        try Task.checkCancellation()
        return try await trace(model: load(.extended), read: read)
    }

    // The mark chooses a component, never a clipping boundary. If the user
    // picked a pole, shift the field of view towards the unseen end once.
    func trace(read: @Sendable (Int, CGRect) async throws -> [Float],
               predict: @Sendable ([Float]) async throws -> [UInt8]) async throws -> Result {
        var anchor = center
        var previous: UInt8?
        for _ in 0..<2 {
            try Task.checkCancellation()
            let origin = patchOrigin(anchor)
            let volume = try await resample(origin, read: read)
            let labels = try await predict(volume)
            try Task.checkCancellation()
            let component = try select(labels, origin: origin)
            guard previous == nil || previous == component.label else { throw CTOrganModel.Failure.ambiguous }
            if !component.touchesEdge {
                return try restore(component, origin: origin)
            }
            previous = component.label
            let last = Self.side - 1
            for axis in 0..<3 {
                let low = component.low[axis], high = component.high[axis]
                guard low > 0 || high < last else { throw CTOrganModel.Failure.truncated }
                // Leave a margin at the known end, keeping the seed inside.
                let mid = low == 0 ? high - last / 2 + 10 : low + last / 2 - 10
                if low == 0 || high == last {
                    anchor[axis] = origin[axis] + Double(mid) * step[axis]
                }
            }
            if patchOrigin(anchor) == origin { break }
        }
        throw CTOrganModel.Failure.truncated
    }

    private func patchOrigin(_ anchor: SIMD3<Double>) -> SIMD3<Double> {
        var mid = anchor
        for i in 0..<3 {
            let radius = abs(step[i]) * Double(Self.side - 1) / 2
            let end = Double(dimensions[i] - 1)
            mid[i] = end < radius * 2 ? end / 2 : min(end - radius, max(radius, mid[i]))
        }
        return mid - step * (Double(Self.side - 1) / 2)
    }

    private struct Sample {
        let low: Int
        let high: Int
        let fraction: Float
        let inside: Bool

        init(_ point: Double, limit: Int) {
            inside = point >= -0.5 && point <= Double(limit) - 0.5
            let clamped = max(0, min(point, Double(limit - 1)))
            low = Int(clamped)
            high = min(low + 1, limit - 1)
            fraction = Float(clamped - Double(low))
        }

        func blend(_ a: Float, _ b: Float) -> Float { a + (b - a) * fraction }
    }

    private func resample(_ origin: SIMD3<Double>,
                          read: @Sendable (Int, CGRect) async throws -> [Float]) async throws -> [Float] {
        let n = Self.side
        func samples(_ axis: Int) -> [Sample] {
            (0..<n).map { Sample(origin[axis] + Double($0) * step[axis], limit: dimensions[axis]) }
        }
        let xs = samples(0), ys = samples(1), zs = samples(2)
        let x0 = min(xs[0].low, xs[n - 1].low), y0 = min(ys[0].low, ys[n - 1].low)
        let width = max(xs[0].high, xs[n - 1].high) - x0 + 1
        let height = max(ys[0].high, ys[n - 1].high) - y0 + 1
        let window = CGRect(x: x0, y: y0, width: width, height: height)
        var cache = [Int: [Float]]()
        var volume = [Float](repeating: 0, count: n * n * n)
        for (z, plane) in zs.enumerated() where plane.inside {
            try Task.checkCancellation()
            cache = cache.filter { $0.key == plane.low || $0.key == plane.high }
            for index in [plane.low, plane.high] where cache[index] == nil {
                let raw = try await read(index, window)
                guard raw.count == width * height else { throw CTOrganModel.Failure.invalidImage }
                var values = [Float](repeating: 0, count: n * n)
                for (y, row) in ys.enumerated() where row.inside {
                    let a = (row.low - y0) * width - x0, b = (row.high - y0) * width - x0
                    for (x, col) in xs.enumerated() where col.inside {
                        let top = col.blend(raw[a + col.low], raw[a + col.high])
                        let bottom = col.blend(raw[b + col.low], raw[b + col.high])
                        let hu = row.blend(top, bottom)
                        guard hu.isFinite else { throw CTOrganModel.Failure.invalidImage }
                        values[y * n + x] = hu
                    }
                }
                cache[index] = values
            }
            guard let a = cache[plane.low], let b = cache[plane.high] else { throw CTOrganModel.Failure.invalidImage }
            for i in a.indices {
                let hu = plane.blend(a[i], b[i])
                volume[z * n * n + i] = scope.normalized(hu)
            }
        }
        return volume
    }

    private struct Component {
        let label: UInt8
        let mask: [UInt8]
        let low: SIMD3<Int>
        let high: SIMD3<Int>
        var touchesEdge: Bool { low.min() == 0 || high.max() == side - 1 }
    }

    private func select(_ labels: [UInt8], origin: SIMD3<Double>) throws -> Component {
        let n = Self.side, area = n * n
        let slice = Int(((Double(seed) - origin.z) / step.z).rounded())
        guard labels.count == n * area, (0..<n).contains(slice) else { throw CTOrganModel.Failure.truncated }
        var weights = [Int](repeating: 0, count: area)
        // Project the original pixels onto the network grid. Sampling the
        // texture at voxel centres can miss an entire narrow stroke.
        for p in painted {
            let x = Int(((Double(p.x) - origin.x) / step.x).rounded())
            let y = Int(((Double(p.y) - origin.y) / step.y).rounded())
            if (0..<n).contains(x), (0..<n).contains(y) { weights[y * n + x] += 1 }
        }

        // Count each connected component separately, including islands
        // of the same class. Background counts against the match.
        var visited = [UInt8](repeating: 0, count: labels.count)
        var best = [Int]()
        for offset in weights.indices where weights[offset] > 0 {
            let point = slice * area + offset
            let label = labels[point]
            guard label != 0, visited[point] == 0 else { continue }
            var queue = [point], cursor = 0, overlap = 0
            visited[point] = 1
            func visit(_ i: Int) {
                if visited[i] == 0 && labels[i] == label {
                    visited[i] = 1
                    queue.append(i)
                }
            }
            while cursor < queue.count {
                if cursor % 4096 == 0 { try Task.checkCancellation() }
                let i = queue[cursor], x = i % n, y = (i / n) % n, z = i / area
                cursor += 1
                if z == slice { overlap += weights[i % area] }
                if x > 0 { visit(i - 1) }
                if x + 1 < n { visit(i + 1) }
                if y > 0 { visit(i - n) }
                if y + 1 < n { visit(i + n) }
                if z > 0 { visit(i - area) }
                if z + 1 < n { visit(i + area) }
            }
            if overlap * 4 >= 3 * painted.count {
                best = queue
                break
            }
        }
        guard let start = best.first else { throw CTOrganModel.Failure.ambiguous }
        var low = SIMD3<Int>(repeating: n), high = SIMD3<Int>(repeating: 0)
        var mask = [UInt8](repeating: 0, count: labels.count)
        for i in best {
            let p = SIMD3(i % n, (i / n) % n, i / area)
            low = low.replacing(with: p, where: p .< low)
            high = high.replacing(with: p, where: p .> high)
            mask[i] = 1
        }
        return Component(label: labels[start], mask: mask, low: low, high: high)
    }

    /// Trilinear interpolation of the selected binary mask, never of class
    /// numbers. All planes use one image-space window for brush placement.
    private func restore(_ component: Component, origin: SIMD3<Double>) throws -> Result {
        let n = Self.side
        func range(_ i: Int, margin: Int) -> Range<Int> {
            let a = origin[i] + Double(component.low[i] - 1) * step[i]
            let b = origin[i] + Double(component.high[i] + 1) * step[i]
            let start = min(dimensions[i], max(0, Int(floor(min(a, b))) - margin))
            let end = max(start, min(dimensions[i], Int(ceil(max(a, b))) + margin + 1))
            return start..<end
        }
        let xs = range(0, margin: 12), ys = range(1, margin: 12), zs = range(2, margin: 0)
        guard xs.count * ys.count * zs.count <= 128 * 1024 * 1024 else { throw CTOrganModel.Failure.unavailable }
        let window = CGRect(x: xs.lowerBound, y: ys.lowerBound, width: xs.count, height: ys.count)
        let columns = xs.map { Sample((Double($0) - origin.x) / step.x, limit: n) }
        let rows = ys.map { Sample((Double($0) - origin.y) / step.y, limit: n) }
        let mask = component.mask
        var planes = [Plane]()
        for z in zs {
            try Task.checkCancellation()
            let plane = Sample((Double(z) - origin.z) / step.z, limit: n)
            var buffer = [UInt8](repeating: 0, count: xs.count * ys.count)
            var count = 0, left = xs.count, top = ys.count, right = 0, bottom = 0
            for (y, row) in rows.enumerated() {
                for (x, col) in columns.enumerated() {
                    func line(_ z: Int, _ y: Int) -> Float {
                        let a = (z * n + y) * n
                        return col.blend(Float(mask[a + col.low]), Float(mask[a + col.high]))
                    }
                    let a = row.blend(line(plane.low, row.low), line(plane.low, row.high))
                    let b = row.blend(line(plane.high, row.low), line(plane.high, row.high))
                    guard plane.blend(a, b) >= 0.5 else { continue }
                    buffer[y * xs.count + x] = 255
                    left = min(left, x)
                    right = max(right, x)
                    top = min(top, y)
                    bottom = max(bottom, y)
                    count += 1
                }
            }
            if count > 0 {
                let bounds = CGRect(x: xs.lowerBound + left, y: ys.lowerBound + top,
                                    width: right - left + 1, height: bottom - top + 1)
                // A short acquisition can end inside the padded network cube.
                // A mask touching that limit cannot establish the organ's end.
                guard z > 0, z < dimensions.z - 1, bounds.minX > 0, bounds.minY > 0,
                      bounds.maxX < CGFloat(dimensions.x), bounds.maxY < CGFloat(dimensions.y)
                else { throw CTOrganModel.Failure.truncated }
                planes.append(.init(index: z, mask: buffer, count: count, bounds: bounds))
            }
        }
        guard let selected = planes.first(where: { $0.index == seed }) else { throw CTOrganModel.Failure.ambiguous }
        let hits = painted.count { p in
            xs.contains(p.x) && ys.contains(p.y) &&
                selected.mask[(p.y - ys.lowerBound) * xs.count + p.x - xs.lowerBound] != 0
        }
        guard hits * 4 >= 3 * painted.count else { throw CTOrganModel.Failure.ambiguous }
        return Result(window: window, planes: planes, label: component.label, scope: scope)
    }
}
