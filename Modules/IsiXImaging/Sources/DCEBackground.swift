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

extension DCEMapPlane {
    /// The minimum baseline that leaves the air around the patient out of the
    /// maps of a slice. Over a baseline of a few units the noise of magnitude
    /// images enhances by thousands of percent and sets the automatic scale.
    ///
    /// Otsu's method parts the voxels by the logarithm of their mean baseline,
    /// so that air, muscle and fat stand apart whatever their proportions. The
    /// lower group is air only when it changes from one phase to the next about
    /// as much as its own signal, 0.59 of it for the Rayleigh noise of a single
    /// channel, and the rest does not. Few voxels may lie between the two. Two
    /// tissues, a background the scanner has zeroed, or air that runs into dark
    /// tissue give zero, which excludes nothing.
    public static func backgroundCutoff(frames: [[Float]], baselineCount: Int) throws -> Double {
        guard let size = frames.first?.count, (1..<max(2, frames.count)).contains(baselineCount), frames.count > 1,
              frames.allSatisfy({ $0.count == size }) else { throw Failure.incompatibleInput }
        // Two phases of the baseline have no enhancement between them. With a
        // single one, the last two phases of the series have the least.
        let pair = baselineCount > 1 ? (frames[0], frames[1]) : (frames[frames.count - 2], frames[frames.count - 1])
        var means = [Double](repeating: 0, count: size)
        var top = 0.0, zeroed = 0
        for i in 0..<size {
            if i % 4096 == 0 { try Task.checkCancellation() }
            var sum = 0.0
            for t in 0..<baselineCount { sum += Double(frames[t][i]) }
            if sum == 0 { zeroed += 1 }
            guard sum.isFinite, sum > 0, pair.0[i].isFinite, pair.1[i].isFinite else { continue }
            means[i] = sum / Double(baselineCount)
            top = max(top, means[i])
        }
        guard top > 0 else { return 0 }

        var groups = BaselineGroups(top: top)
        for i in 0..<size where means[i] > 0 {
            groups.add(means[i], Double(pair.0[i]), Double(pair.1[i]))
        }
        return groups.backgroundCutoff(zeroed: zeroed)
    }
}

/// The voxels of a slice by the logarithm of their baseline, over the four
/// decades below the brightest one, with how much each bin changes.
private struct BaselineGroups {
    private static let bins = 256
    private static let depth = log(10_000.0)
    /// The least change between two phases, as a part of the signal, of a group
    /// taken for noise.
    private static let noise = 0.45

    private let top: Double
    private var count = [Double](repeating: 0, count: bins)
    private var signal = [Double](repeating: 0, count: bins)
    private var change = [Double](repeating: 0, count: bins)

    init(top: Double) { self.top = top }

    mutating func add(_ mean: Double, _ first: Double, _ second: Double) {
        let position = (1 + log(mean / top) / Self.depth) * Double(Self.bins)
        let bin = min(Self.bins - 1, max(0, Int(position)))
        count[bin] += 1
        signal[bin] += (abs(first) + abs(second)) / 2
        change[bin] += abs(first - second)
    }

    /// The baseline at the lower edge of a bin.
    private func level(_ bin: Double) -> Double {
        top * exp((bin / Double(Self.bins) - 1) * Self.depth)
    }

    /// The change between two phases as a part of the signal.
    private func unsteadiness(_ range: Range<Int>) -> Double {
        let total = signal[range].reduce(0, +)
        return total > 0 ? change[range].reduce(0, +) / total : 0
    }

    /// Otsu's cut of the bins below `end`, in the middle of the empty bins
    /// that part the two groups. Nil when a single bin holds every voxel.
    private func cut(below end: Int) -> Int? {
        let total = count[..<end].reduce(0, +)
        let moment = (0..<end).reduce(0) { $0 + Double($1) * count[$1] }
        var weight = 0.0, partial = 0.0, best = 0.0
        var first = 0, last = 0
        for bin in 1..<max(1, end) {
            weight += count[bin - 1]
            partial += Double(bin - 1) * count[bin - 1]
            guard weight > 0, weight < total else { continue }
            let distance = partial / weight - (moment - partial) / (total - weight)
            let variance = weight * (total - weight) * distance * distance
            if variance > best {
                best = variance
                first = bin
                last = bin
            } else if variance == best, bin == last + 1 {
                last = bin
            }
        }
        return best > 0 ? (first + last + 1) / 2 : nil
    }

    /// The voxels of a range of bins.
    private func voxels(_ range: Range<Int>) -> Double { count[range].reduce(0, +) }

    /// Four times the median of the bins below `end`. Noise hardly passes it.
    private func ceiling(below end: Int) -> Double {
        let half = voxels(0..<end) / 2
        var sum = 0.0
        let median = (0..<end).first { sum += count[$0]; return sum >= half } ?? 0
        return 4 * level(Double(median) + 0.5)
    }

    /// The bin where the voxels are fewest between the air and the tissue. Nil
    /// when the one runs into the other, as lung does with a dark heart: any
    /// threshold there would take tissue away. Otsu's cut lies halfway between
    /// the means of the groups, still inside the noise when little of the slice
    /// is tissue, so the search climbs while what is below remains noise.
    private func valley(from cut: Int) -> Int? {
        // Over thirteen bins, since rounded signals leave empty ones near zero.
        let density = (0..<Self.bins).map { voxels(max(0, $0 - 6)..<min(Self.bins, $0 + 7)) }
        var end = cut
        while true {
            let position = (1 + log(ceiling(below: end) / top) / Self.depth) * Double(Self.bins)
            let limit = min(Self.bins, max(end + 1, Int(position.rounded(.up))))
            guard limit > end, unsteadiness(0..<limit) >= Self.noise, let fewest = density[end..<limit].min(),
                  let first = density[end..<limit].firstIndex(of: fewest),
                  let last = density[end..<limit].lastIndex(of: fewest) else { return nil }
            let bin = (first + last) / 2
            if let air = density[..<bin].max(), let tissue = density[bin...].max(), fewest <= min(air, tissue) / 4 {
                return bin
            }
            end = limit
        }
    }

    /// `zeroed` counts the voxels without any baseline, which no map takes.
    func backgroundCutoff(zeroed: Int) -> Double {
        let total = voxels(0..<Self.bins)
        var end = Self.bins
        // A slice of air, muscle and fat can be parted first between the two
        // tissues. Look for the air in what is left below.
        while let cut = cut(below: end) {
            // The tail of a noisy tissue is not a group of its own.
            guard voxels(0..<cut) >= total / 100 else { return 0 }
            if unsteadiness(0..<cut) >= Self.noise {
                // Where most of the background is zeroed, what is left as faint
                // as noise can be tissue.
                guard let edge = valley(from: cut), voxels(0..<edge) > Double(zeroed),
                      unsteadiness(edge..<Self.bins) <= unsteadiness(0..<edge) / 2 else { return 0 }
                // Dark tissue above the ceiling of the noise stays in, even
                // when it is nearer to the air than to the fat.
                return Self.rounded(min(level(Double(edge)), ceiling(below: edge)))
            }
            end = cut
        }
        return 0
    }

    /// Two significant digits, for a field that the user reads and edits.
    private static func rounded(_ value: Double) -> Double {
        let unit = pow(10, floor(log10(value)) - 1)
        let steps = (value / unit).rounded()
        // Dividing by a power of ten keeps 0.15 from reading 0.15000000000000002.
        return unit < 1 ? steps / (1 / unit).rounded() : steps * unit
    }
}
