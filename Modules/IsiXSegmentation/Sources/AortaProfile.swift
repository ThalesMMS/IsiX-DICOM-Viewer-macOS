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

/// A geometric review of one segmented surface. No diagnostic cut-off and
/// no inference of lumen, outer wall or disease from a general aorta label.
public struct AortaProfile: Sendable {
    public typealias Point = SIMD3<Double>
    public enum Failure: Error { case invalid, incomplete, limit }
    public enum Boundary: Int, Sendable { case unspecified, lumen, outerWall }
    public enum Segment: Int, Sendable { case ascending, arch, descending }
    public struct Section: Sendable {
        public let centre, right, down: Point
        public let native: Point
        public let distanceMM: Double
        public let outline: [SIMD2<Double>]
        public let calipers: [SIMD2<Double>]
        public let longMM, orthogonalMM, areaMM2: Double
        public var equivalentMM: Double { 2 * sqrt(areaMM2 / .pi) }
        public let needsReview: Bool
        public var normal: Point { cross(right, down) }

        public func location(_ p: SIMD2<Double>) -> Point { centre + right * p.x + down * p.y }
    }

    public static func matches(_ label: MaskLabel) -> Bool {
        if let code = label.type {
            return (code.scheme == "SCT" && code.value == "15825003") ||
                   (code.scheme == "SRT" && code.value == "T-42000")
        }
        let name = label.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name == "aorta" || name == CTStructureTrace.Result.localizedName(for: 52)?.lowercased()
    }

    private let field: AortaField
    public private(set) var sections: [Section]
    public private(set) var boundary = Boundary.unspecified
    public private(set) var reference: Int?
    public private(set) var arch: ClosedRange<Int>?
    public private(set) var rejected = Set<Int>()
    public private(set) var peak: Int?
    /// Whether the sections run against the direction first suggested.
    public private(set) var isReversed = false

    public init(layer: MaskLayer, label: Int) throws {
        let field = try AortaField(layer, value: label)
        self.field = field
        var line = try Self.resample(field.path())
        // Follow the centre of local chords, then smooth the displacement.
        // This removes the staircase of the grid without fitting one global
        // direction through the arch.
        for _ in 0..<2 {
            let cuts = try Self.measure(line, field)
            let aligned = cuts.map { section -> Point in
                let points = section.outline
                guard !points.isEmpty else { return section.centre }
                let middle = points.reduce(.zero, +) / Double(points.count)
                let target = section.location(middle * 1.5)
                return field.sample(target) >= 0.5 ? target : section.centre
            }
            line = Self.smoothed(aligned, radius: 2, in: field)
        }
        // Use the geometry only to suggest landmarks. A partial straight
        // segment has no automatic assignment.
        if Self.startsAtTheFarEnd(line[0], line[line.count-1]) { line.reverse() }
        sections = try Self.measure(line, field)
        if let top = line.indices.max(by: { line[$0].z < line[$1].z }),
           top >= 4, top+4 < line.count {
            let rise = line[top].z - max(line[0].z, line[line.count-1].z)
            if rise > 0.15 * sections.last!.distanceMM {
                let start = (1...top).first { sections[$0].normal.z < 0.7 } ?? top
                let end = (top..<(line.count-1)).last { sections[$0].normal.z > -0.7 } ?? top
                if start < end { arch = start...end }
            }
        }
        guard sections.contains(where: { !$0.needsReview }) else { throw Failure.incomplete }
        updatePeak()
    }

    /// Whether the aortic root is at `last`. In patient LPS the ascending limb
    /// is normally anterior, which decides between two ends in the chest. A
    /// mask that goes on into the abdomen ends at the bifurcation, which the
    /// lumbar lordosis can bring in front of the root: with the ends that far
    /// apart in height, the root is the higher one.
    private static func startsAtTheFarEnd(_ first: Point, _ last: Point) -> Bool {
        abs(first.z - last.z) > 100 ? first.z < last.z : first.y > last.y
    }

    public func native(_ patient: Point) -> Point { field.native(patient) }

    public func segment(at index: Int) -> Segment? {
        guard let arch, sections.indices.contains(index) else { return nil }
        if arch.contains(index) { return .arch }
        return index < arch.lowerBound ? .ascending : .descending
    }

    public mutating func setArch(_ range: ClosedRange<Int>?) {
        if let range, !sections.indices.contains(range.lowerBound) || !sections.indices.contains(range.upperBound) { return }
        arch = range
        reference = nil
    }

    /// Follow the same sections from the other end. The arch keeps its place,
    /// so the ascending and descending segments change names, and the
    /// distances count from the new origin. Each cut is seen from its other
    /// side with the contour it has: nothing is measured again.
    public mutating func reverse() {
        let last = sections.count - 1, length = sections[last].distanceMM
        func mirrored(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] { points.map { SIMD2($0.x, -$0.y) } }
        sections = sections.reversed().map {
            Section(centre: $0.centre, right: $0.right, down: -$0.down, native: $0.native,
                    distanceMM: length - $0.distanceMM, outline: mirrored($0.outline), calipers: mirrored($0.calipers),
                    longMM: $0.longMM, orthogonalMM: $0.orthogonalMM, areaMM2: $0.areaMM2, needsReview: $0.needsReview)
        }
        arch = arch.map { (last-$0.upperBound)...(last-$0.lowerBound) }
        rejected = Set(rejected.map { last - $0 })
        peak = peak.map { last - $0 }
        reference = nil
        isReversed.toggle()
    }

    public mutating func setBoundary(_ newValue: Boundary) {
        if newValue != boundary { reference = nil }
        boundary = newValue
    }

    public mutating func setReference(_ index: Int) {
        guard boundary != .unspecified, sections.indices.contains(index), !sections[index].needsReview,
              !rejected.contains(index), segment(at: index) != nil else { return }
        reference = index
    }

    public func differenceMM(at index: Int) -> Double? {
        guard let reference, sections.indices.contains(index), !sections[index].needsReview,
              !rejected.contains(index), segment(at: index) == segment(at: reference) else { return nil }
        return sections[index].equivalentMM - sections[reference].equivalentMM
    }

    public mutating func toggleRejection(_ index: Int) {
        guard sections.indices.contains(index) else { return }
        if !rejected.insert(index).inserted { rejected.remove(index) }
        if reference == index { reference = nil }
        updatePeak()
    }

    /// Return a new snapshot only after every displaced centre and plane is
    /// valid. Preserve the source voxels and the previous review on failure.
    public func correcting(_ index: Int, offset: SIMD2<Double>) throws -> Self {
        guard sections.indices.contains(index), offset.x.isFinite, offset.y.isFinite else { throw Failure.invalid }
        var line = sections.map(\.centre)
        let selected = sections[index]
        let delta = selected.location(offset) - selected.centre
        for i in line.indices {
            let d = (sections[i].distanceMM - selected.distanceMM) / 6
            if abs(d) < 3 {
                line[i] += delta * exp(-0.5*d*d)
                guard field.sample(line[i]) >= 0.5 else { throw Failure.invalid }
            }
        }
        var updated = self
        updated.sections = try Self.measure(line, field)
        guard !updated.sections[index].outline.isEmpty else { throw Failure.incomplete }
        updated.reference = nil
        updated.updatePeak()
        return updated
    }

    // Select a section that actually measures the winning median. Prefer
    // the middle of the profile, then patient coordinates for a stable tie
    // even when the source slices are reversed.
    private mutating func updatePeak() {
        peak = nil
        var best: (Double, Int, Double, Double, Double)?
        for i in 1..<(sections.count-1) {
            let near = (i-1)...(i+1)
            guard near.allSatisfy({ !sections[$0].needsReview && !rejected.contains($0) }) else { continue }
            let median = near.map { sections[$0].equivalentMM }.sorted()[1]
            for index in near where sections[index].equivalentMM == median {
                // Keep rounding noise in one axis from deciding a tie
                // between sections separated by millimetres on another.
                let p = sections[index].centre / MaskPlacement.positionTolerance
                let rank = (-median, abs(2 * index - (sections.count - 1)), p.x.rounded(), p.y.rounded(), p.z.rounded())
                if let best, best <= rank { continue }
                best = rank
                peak = index
            }
        }
    }

    private static func resample(_ input: [Point]) throws -> [Point] {
        let distances = zip(input,input.dropFirst()).map { distance($0,$1) }
        let total = distances.reduce(0,+)
        guard total >= 10, total < 4096 else { throw Failure.incomplete }
        let n = max(6, Int(ceil(total/2)))
        var result = [Point]()
        var j = 0, base = 0.0
        for i in 0...n {
            let target = Double(i)*total/Double(n)
            while j < distances.count-1, base + distances[j] < target {
                base += distances[j]
                j += 1
            }
            let t = (target-base)/distances[j]
            result.append(input[j] + t*(input[j+1]-input[j]))
        }
        return result
    }

    private static func smoothed(_ line: [Point], radius: Int, in field: AortaField) -> [Point] {
        line.indices.map { i in
            let r = min(radius, i, line.count-1-i)
            let p = line[(i-r)...(i+r)].reduce(.zero,+) / Double(2*r+1)
            return field.sample(p) >= 0.5 ? p : line[i]
        }
    }

    private static func measure(_ line: [Point], _ field: AortaField) throws -> [Section] {
        var result = [Section]()
        var travelled = 0.0
        for i in line.indices {
            try Task.checkCancellation()
            if i > 0 { travelled += distance(line[i], line[i-1]) }
            let tangent = line[min(line.count-1,i+3)] - line[max(0,i-3)]
            guard length(tangent) > 0.1 else { throw Failure.incomplete }
            let normal = normalize(tangent)
            // Parallel transport keeps consecutive planes from flipping.
            let old = result.last?.right ?? (abs(normal.x) < 0.85 ? Point(1,0,0) : Point(0,1,0))
            let horizontal = old - normal*dot(normal,old)
            guard length(horizontal) > 0.01 else { throw Failure.incomplete }
            let right = normalize(horizontal), down = cross(normal,right)
            let centre = line[i]
            let outline = field.contour(centre: centre, right: right, down: down)
            let geometry = Self.diameters(outline)
            let bad = geometry.unreliable || i < 2 || i >= line.count-2 ||
                (result.last.map { dot($0.normal,normal) < 0.8 } ?? false)
            result.append(Section(centre: centre, right: right, down: down, native: field.native(centre),
                                  distanceMM: travelled, outline: outline, calipers: geometry.points,
                                  longMM: geometry.major, orthogonalMM: geometry.minor, areaMM2: geometry.area,
                                  needsReview: bad))
        }
        return result
    }

    private static func diameters(_ p: [SIMD2<Double>]) ->
        (points: [SIMD2<Double>], major: Double, minor: Double, area: Double, unreliable: Bool) {
        guard p.count >= 4 else { return ([],0,0,0,true) }
        var area = 0.0, longest = 0.0
        var a = p[0], b = p[1]
        for i in p.indices {
            let next = p[(i+1) % p.count]
            area += p[i].x * next.y - p[i].y * next.x
            for j in 0..<i {
                let delta = distance_squared(p[i], p[j])
                if delta > longest { longest = delta; a = p[i]; b = p[j] }
            }
        }
        let direction = normalize(a-b)
        let ortho = SIMD2(-direction.y, direction.x)
        let middle = (a+b)*0.5
        // Intersect the perpendicular through the midpoint of the long
        // caliper with the actual contour, not its bounding rectangle.
        var limits = [Double]()
        for i in p.indices {
            let left = p[i] - middle, right = p[(i+1)%p.count] - middle
            let x = dot(left,direction), y = dot(right,direction)
            if (x > 0) != (y > 0) { limits.append(dot(left + (right-left)*(x/(x-y)),ortho)) }
        }
        guard limits.count == 2, let lo = limits.min(), let hi = limits.max(), lo < 0, hi > 0 else {
            return ([],0,0,0,true)
        }
        let radii = p.map { length($0) }.sorted()
        let median = radii[radii.count/2]
        let uncertain = radii.last! > 1.45 * median || radii[0] < 0.55 * median ||
            length(middle) > 0.32 * median
        return ([a,b,middle+ortho*lo,middle+ortho*hi], sqrt(longest), hi-lo, abs(area)*0.5, uncertain)
    }
}

extension AortaField {
    func contour(centre: Point, right: Point, down: Point) -> [SIMD2<Double>] {
        guard sample(centre) >= 0.5 else { return [] }
        let step = max(0.05, min(0.5, spacing.min()*0.5))
        var points = [SIMD2<Double>]()
        for i in 0..<96 {
            let angle = Double(i)*Double.pi/48
            let axis = right*cos(angle) + down*sin(angle)
            var low = 0.0, high = step
            while high <= 100, sample(centre+axis*high) >= 0.5 {
                low = high
                high += step
            }
            guard high <= 100 else { return [] }
            for _ in 0..<6 {
                let mid = (low+high)*0.5
                if sample(centre+axis*mid) >= 0.5 { low = mid } else { high = mid }
            }
            let q = native(centre + high*axis)
            guard q.min() >= 0, (dimensions-q).min() >= 1 else { return [] }
            points.append(SIMD2(cos(angle),sin(angle)) * (0.5*(low+high)))
        }
        return points
    }
}

extension AortaProfile {
    /// Reformat just the planes touched by one review image. The caller
    /// supplies per-slice CT samples already converted to display intensities.
    /// The result is for review only. All measurements use the original mask.
    public func image(at index: Int, side: Int, widthMM: Double, level: Double, window: Double,
                      read: (Int) -> UnsafeBufferPointer<Float>?) -> Data? {
        guard sections.indices.contains(index), (2...1024).contains(side), widthMM.isFinite,
              widthMM > 0, widthMM < 1000, window.isFinite, window > 0, level.isFinite else { return nil }
        let section = sections[index]
        let scale = widthMM / Double(side)
        let dx = field.inverse * (section.right * scale), dy = field.inverse * (section.down * scale)
        let start = section.native - (dx + dy) * (0.5 * Double(side-1))
        let dimensions = field.dimensions
        let columns = Int(dimensions.x)
        let count = columns * Int(dimensions.y)
        var planes = [Int: UnsafeBufferPointer<Float>]()
        var result = Data(count: side*side)
        for y in 0..<side {
            var p = start + Double(y) * dy
            for x in 0..<side {
                defer { p += dx }
                guard p.min() >= 0, (dimensions-p).min() > 1 else { continue }
                let i = Int(p.y)*columns + Int(p.x)
                let z = Int(p.z)
                for slice in z...z+1 where planes[slice] == nil {
                    guard let samples = read(slice), samples.count == count else { return nil }
                    planes[slice] = samples
                }
                let tx = Double(p.x-Double(Int(p.x))), ty = p.y-Double(Int(p.y)), tz = p.z-Double(z)
                func sample(_ pixels: UnsafeBufferPointer<Float>) -> Double {
                    let a = Double(pixels[i])*(1-tx) + Double(pixels[i+1])*tx
                    let b = Double(pixels[i+columns])*(1-tx) + Double(pixels[i+columns+1])*tx
                    return a*(1-ty) + b*ty
                }
                let hu = sample(planes[z]!)*(1-tz) + sample(planes[z+1]!)*tz
                guard hu.isFinite else { continue }
                let value = max(0,min(1,(hu-level)/window + 0.5))
                result[y*side+x] = UInt8((255*value).rounded())
            }
        }
        return result
    }
}
