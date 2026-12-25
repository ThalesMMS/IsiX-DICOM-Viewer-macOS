//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Proposals for review on one oriented coronary CT path. All distances are
/// from the beginning of that path, in mm. A proposal carries no percentage:
/// the selected interval must be measured again with its own two references.
public struct CoronarySurvey: Sendable {
    public struct Candidate: Sendable {
        public let proximal: ClosedRange<Double>
        public let distal: ClosedRange<Double>
        public let minimumPosition: Double
        public let diameter: Double
    }

    public enum Warning: Int, Sendable, CaseIterable {
        case insufficientReference, unresolvedStent, possibleBranch, contourFailure, weakContrast, calcium
    }

    public private(set) var candidates: [Candidate] = []
    /// First affected position per limitation.
    public private(set) var warnings: [Warning: Double] = [:]

    private typealias Section = Stenosis.Section
    private static let referenceWidth = 1.0
    private static let reach = 9.0
    private static let persistence = 1.0
    private static let reduction = 0.20

    private static func limitations(_ sections: [Section], _ settings: Stenosis.Settings) -> [Set<Warning>] {
        sections.indices.map { i in
            let section = sections[i]
            var blocked = Set<Warning>()
            if section.strutRingMissed { blocked.insert(.unresolvedStent) }
            if section.calciumBeside || section.lumenTaken == .byCalcium { blocked.insert(.calcium) }
            if !(section.centerValue >= settings.minimumLumenValue) { blocked.insert(.weakContrast) }
            guard section.isValid, section.minDiameter > 0, section.area.isFinite, !section.contour.isEmpty else {
                blocked.insert(.contourFailure)
                return blocked
            }
            // A side opening can enlarge area without enlarging the narrow
            // axis, or widen both abruptly between two ordinary sections.
            let width = section.equivalentDiameter
            if section.minDiameter < 0.65 * width {
                blocked.insert(.possibleBranch)
            } else if let left = sections[..<i].reversed().prefix(while: { section.position - $0.position <= 6 })
                        .filter({ section.position - $0.position >= 2 && $0.isValid }).map(\.equivalentDiameter).max(),
                      let right = sections[(i + 1)...].prefix(while: { $0.position - section.position <= 6 })
                        .filter({ $0.position - section.position >= 2 && $0.isValid }).map(\.equivalentDiameter).max(),
                      width > 1.4 * max(left, right) {
                blocked.insert(.possibleBranch)
            }
            return blocked
        }
    }

    private static func stable(_ band: ArraySlice<Section>) -> Bool {
        guard let first = band.first, let last = band.last, band.count >= 3,
              last.position - first.position >= referenceWidth else { return false }
        let diameters = band.map(\.minDiameter)
        return diameters.max()! <= 1.12 * diameters.min()!
    }

    /// Check the final contours again, including after a reference or a
    /// stroke was edited. Manual measurements outside a proposal are unchanged.
    public static func limitations(of sections: [Stenosis.Section], settings: Stenosis.Settings,
                                   proximal: ClosedRange<Double>, distal: ClosedRange<Double>) -> Set<Warning> {
        var warnings = limitations(sections, settings).reduce(into: Set<Warning>()) { $0.formUnion($1) }
        let between = proximal.upperBound..<max(proximal.upperBound, distal.lowerBound)
        if !stable(sections.filter { proximal.contains($0.position) }[...]) ||
           !stable(sections.filter { distal.contains($0.position) }[...]) ||
           !sections.contains(where: { between.contains($0.position) && $0.position > proximal.upperBound }) {
            warnings.insert(.insufficientReference)
        }
        return warnings
    }

    public init(sections: [Stenosis.Section], settings: Stenosis.Settings) {
        guard settings.vessel == .coronary else { return }
        let blocked = Self.limitations(sections, settings)
        var first = 0
        for i in 0...sections.count where i == sections.count || !blocked[i].isEmpty {
            if first < i { search(sections[first..<i]) }
            if i < sections.count {
                for warning in blocked[i] where warnings[warning] == nil { warnings[warning] = sections[i].position }
            }
            first = i + 1
        }
        if sections.isEmpty || (candidates.isEmpty && !warnings.isEmpty) {
            warnings[.insufficientReference] = warnings[.insufficientReference] ?? sections.first?.position ?? 0
        }
    }

    private mutating func search(_ run: ArraySlice<Section>) {
        guard let first = run.first, let last = run.last else { return }
        guard last.position - first.position >= 2 * Self.referenceWidth + Self.persistence else {
            if warnings[.insufficientReference] == nil { warnings[.insufficientReference] = first.position }
            return
        }
        // At every point, look for stable shoulders on both sides. Prefer
        // the closest of bands within 5% of the widest local one, so that a
        // gradual taper does not pull the references away from the dip.
        func shoulder(_ i: Int, _ direction: Int) -> ClosedRange<Int>? {
            var near = i + direction
            var best: ClosedRange<Int>?
            var widest = 0.0
            while run.indices.contains(near) {
                var far = near
                while run.indices.contains(far), abs(run[far].position - run[near].position) < Self.referenceWidth {
                    far += direction
                }
                guard run.indices.contains(far), abs(run[far].position - run[i].position) <= Self.reach else { break }
                let indices = min(near, far)...max(near, far)
                let band = run[indices]
                if Self.stable(band) {
                    let diameter = band.map(\.minDiameter).reduce(0, +) / Double(band.count)
                    if diameter > widest * 1.05 { widest = diameter; best = indices }
                    // A second dip separates this shoulder from the next.
                    if diameter < widest * (1 - Self.reduction) { break }
                }
                near += direction
            }
            return best
        }
        func diameter(_ indices: ClosedRange<Int>) -> Double {
            run[indices].map(\.minDiameter).reduce(0, +) / Double(indices.count)
        }
        func bounds(_ indices: ClosedRange<Int>) -> ClosedRange<Double> {
            run[indices.lowerBound].position...run[indices.upperBound].position
        }
        func qualifies(_ i: Int, _ left: ClosedRange<Int>, _ right: ClosedRange<Int>) -> Bool {
            let a = diameter(left), b = diameter(right)
            let width = run[i].minDiameter
            let x = run[(left.lowerBound + left.upperBound) / 2].position
            let y = run[(right.lowerBound + right.upperBound) / 2].position
            let expected = a + (b - a) * (run[i].position - x) / (y - x)
            return width < min(a, b) * 0.90 && width <= expected * (1 - Self.reduction)
        }

        var dip: [Int] = []
        for i in run.startIndex...run.endIndex {
            if i < run.endIndex {
                let left = shoulder(i, -1), right = shoulder(i, 1)
                if let left, let right, qualifies(i, left, right) {
                    dip.append(i)
                    continue
                }
                if (left == nil || right == nil), let available = left ?? right,
                   run[i].minDiameter <= diameter(available) * (1 - Self.reduction),
                   warnings[.insufficientReference] == nil {
                    warnings[.insufficientReference] = run[i].position
                }
            }
            defer { dip.removeAll(keepingCapacity: true) }
            guard let start = dip.first, let end = dip.last, run[end].position - run[start].position >= Self.persistence,
                  let minimum = dip.min(by: { run[$0].minDiameter < run[$1].minDiameter }),
                  let proximal = shoulder(start, -1), let distal = shoulder(end, 1),
                  qualifies(minimum, proximal, distal) else { continue }
            candidates.append(Candidate(proximal: bounds(proximal), distal: bounds(distal),
                                        minimumPosition: run[minimum].position, diameter: run[minimum].minDiameter))
        }
    }
}
