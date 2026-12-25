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

/// Plans the gaps between components of one name and distinguishes the
/// absence of gaps from an unsuccessful attempt to fill one.
public enum ROIMissingGeneration: Sendable, Equatable {
    /// ROIs were generated.
    case generated
    /// One image alone holds a ROI of the name: there is no second ROI to
    /// morph towards. ROIs of the same object under another name are the
    /// usual reason.
    case singleImage
    /// Every image between the first and the last with a ROI of the name
    /// holds one already.
    case nothingMissing
    /// Nothing could be generated: no ROI of the name outlines an area, or
    /// the contours could not be morphed.
    case notGenerated

    /// Pair contours in the image coordinates used for morphing. A component
    /// can be missing even on a plane occupied by a different component.
    /// A split or merge has no unique correspondence, so stop the old
    /// tracks there without inventing an intermediate contour.
    public static func gaps<Contour>(in images: [[Contour]], points: (Contour) -> [CGPoint])
        -> [(first: Contour, last: Contour, from: Int, to: Int)] {
        // With a complete set on every plane there is nothing to insert,
        // even if a retained contour moved. Avoid tracing all the masks.
        guard let first = images.firstIndex(where: { !$0.isEmpty }),
              let last = images.lastIndex(where: { !$0.isEmpty }), last > first + 1,
              images[first...last].contains(where: { $0.count != images[first].count }) else { return [] }

        var pending: [(roi: Contour, image: Int, path: CGPath)] = []
        var gaps: [(Contour, Contour, Int, Int)] = []
        for (image, contours) in images.enumerated() where !contours.isEmpty {
            let current = contours.compactMap { roi -> (roi: Contour, image: Int, path: CGPath)? in
                let outline = points(roi)
                guard outline.count >= 3, outline.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
                let path = CGMutablePath()
                path.addLines(between: outline)
                path.closeSubpath()
                return (roi, image, path)
            }

            var successors = Array(repeating: [Int](), count: pending.count)
            var predecessors = Array(repeating: 0, count: current.count)
            for (i, source) in pending.enumerated() {
                for (j, target) in current.enumerated() {
                    guard source.path.boundingBoxOfPath.intersects(target.path.boundingBoxOfPath),
                          !source.path.intersection(target.path, using: .evenOdd).isEmpty else { continue }
                    successors[i].append(j)
                    predecessors[j] += 1
                }
            }

            var next = current
            for (i, source) in pending.enumerated() {
                if successors[i].isEmpty {
                    next.append(source)
                } else if successors[i].count == 1, let j = successors[i].first,
                          predecessors[j] == 1, source.image + 1 < image {
                    gaps.append((source.roi, current[j].roi, source.image, image))
                }
            }
            pending = next
        }
        return gaps
    }

    /// The gaps between `images` when a contour, a brush, can hold several
    /// separate `regions` (the contour itself when it is one, the largest
    /// first): with each gap, the pairs to morph, which make one ROI together.
    ///
    /// The regions of the contours on the two sides of images that hold none
    /// are paired by the rule of separate contours. An image that holds a
    /// contour is left as it is drawn: a region it does not have is absent
    /// there, not missing. Where a region splits or merges, the largest of
    /// each contour are still paired, as those of a contour of one region.
    public static func gaps<Contour>(in images: [[Contour]], regions: (Contour) -> [Contour], points: (Contour) -> [CGPoint])
        -> [(from: Int, to: Int, pairs: [(first: Contour, last: Contour)])] {
        typealias Pair = (first: Contour, last: Contour)
        // The two contours as a whole stand for the largest region of each.
        var gaps = Self.gaps(in: images.map { Array($0.enumerated()) }, points: { points($0.element) }).map { gap in
            (from: gap.from, to: gap.to, first: gap.first.offset, last: gap.last.offset,
             whole: Optional<Pair>((gap.first.element, gap.last.element)), parts: [Pair]())
        }
        let occupied = images.indices.filter { !images[$0].isEmpty }
        for (from, to) in zip(occupied, occupied.dropFirst()) where to > from + 1 {
            func parts(_ image: Int) -> [(contour: Int, region: Contour, isLargest: Bool, isWhole: Bool)] {
                images[image].enumerated().flatMap { contour, element in
                    let found = regions(element)
                    return found.enumerated().map { (contour, $0.element, $0.offset == 0, found.count == 1) }
                }
            }
            let before = parts(from), after = parts(to)
            guard (before + after).contains(where: { !$0.isWhole }) else { continue }
            let pairs = Self.gaps(in: [before, [], after], points: { points($0.region) })
            for pair in pairs where !(pair.first.isWhole && pair.last.isWhole) {
                let (first, last) = (pair.first.contour, pair.last.contour), part: Pair = (pair.first.region, pair.last.region)
                if let known = gaps.firstIndex(where: { $0.from == from && $0.to == to && $0.first == first && $0.last == last }) {
                    gaps[known].parts.append(part)
                } else {
                    gaps.append((from: from, to: to, first: first, last: last, whole: nil, parts: [part]))
                }
            }
            for i in gaps.indices where gaps[i].from == from && gaps[i].to == to && !gaps[i].parts.isEmpty {
                if pairs.contains(where: { ($0.first.isLargest && $0.first.contour == gaps[i].first) || ($0.last.isLargest && $0.last.contour == gaps[i].last) }) {
                    gaps[i].whole = nil
                }
            }
        }
        return gaps.map { ($0.from, $0.to, $0.parts + [$0.whole].compactMap { $0 }) }
    }

    /// The outcome for a name whose ROIs that outline an area, the generated
    /// ones left out, lie on `sourceImages` (in any order, an image once per
    /// ROI), after a generation that left `generatedCount` ROIs.
    public static func outcome(sourceImages: [Int], generatedCount: Int) -> Self {
        if generatedCount > 0 { return .generated }
        let images = Set(sourceImages).sorted()
        switch images.count {
        case 0: return .notGenerated
        case 1: return .singleImage
        default: return zip(images, images.dropFirst()).contains { $0 + 1 < $1 } ? .notGenerated : .nothingMissing
        }
    }
}
