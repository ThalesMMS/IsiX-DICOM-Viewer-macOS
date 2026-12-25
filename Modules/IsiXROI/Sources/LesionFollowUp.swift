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

/// Spatial hypotheses never confirm a match. The caller must supply both
/// sets in one registered space and keep their native measurement values.
public enum LesionFollowUp {
    /// Open on the originating study and its immediate predecessor. The
    /// earliest study can only be compared against its successor.
    public static func initialInterval(dates: [Date], originatingIndex: Int?) -> Int? {
        guard dates.count >= 2, let originatingIndex, dates.indices.contains(originatingIndex),
              zip(dates, dates.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        return max(0, originatingIndex - 1)
    }

    /// A series open in a viewer that can be compared; `measured` says that it
    /// has a ROI or a mask of its own, `originating` that it is the one the
    /// comparison was asked from.
    public struct OpenSeries: Sendable {
        public let exam: FollowUpExam
        public let measured: Bool
        public let originating: Bool
        public init(exam: FollowUpExam, measured: Bool, originating: Bool) {
            self.exam = exam
            self.measured = measured
            self.originating = originating
        }
    }

    /// Each exam is one visit, whatever the number of its series on the screen.
    /// The originating series stands for its exam, in the others the one the
    /// reader has `chosen`, or else the only one with measurements. An exam with
    /// several indices has no such series, and the reader chooses among them:
    /// taking one unasked would hide where the measurements come from.
    public static func visits(of open: [OpenSeries], chosen: Set<FollowUpExam> = []) -> [[Int]] {
        var studies = [String]()
        for series in open where !studies.contains(series.exam.study) { studies.append(series.exam.study) }
        return studies.map { study in
            let group = open.indices.filter { open[$0].exam.study == study }
            if let own = group.first(where:{ open[$0].originating }) { return [own] }
            // One series in two windows is still one.
            var series = [Int]()
            for i in group.filter({ open[$0].measured })+group where !series.contains(where:{ open[$0].exam == open[i].exam }) {
                series.append(i)
            }
            if let picked = series.first(where:{ chosen.contains(open[$0].exam) }) { return [picked] }
            let measured = series.filter { open[$0].measured }
            return measured.isEmpty ? series : measured
        }
    }

    public enum Unit: String, Codable, Sendable { case mm, area = "mm²", mL }
    public struct Observation: Sendable, Equatable {
        public let key: String
        public let unit: Unit
        public let method: String
        public let value: Double
        public let center: SIMD3<Double>
        public let extent: SIMD3<Double>
        public let organ: String?
        public let side: String?
        public let trackingUID: String?
        public let contrast: String?
        /// A reader-selected subset cannot establish that an unselected
        /// counterpart was absent, even when the original scan was complete.
        public let allowsAbsenceInference: Bool
        public let covered: Bool

        public init(key: String, unit: Unit, method: String, value: Double,
                    center: SIMD3<Double>, extent: SIMD3<Double>,
                    organ: String? = nil, side: String? = nil, trackingUID: String? = nil, covered: Bool = true,
                    contrast: String? = nil, allowsAbsenceInference: Bool = true) {
            self.key = key
            self.unit = unit
            self.method = method
            self.value = value
            self.center = center
            self.extent = extent
            self.organ = organ
            self.side = side
            self.trackingUID = trackingUID?.isEmpty == false ? trackingUID : nil
            self.contrast = contrast
            self.allowsAbsenceInference = allowsAbsenceInference
            self.covered = covered
        }

        public var valid: Bool {
            !key.isEmpty && !method.isEmpty && value >= 0 && value.isFinite &&
            (0...2).allSatisfy { abs(center[$0]) < 1e6 && extent[$0] > 0 && extent[$0] <= 1000 }
        }

        public func compatible(with other: Self) -> Bool {
            valid && other.valid && covered && other.covered && method == other.method && unit == other.unit &&
            contrast == other.contrast &&
            (organ == nil || other.organ == nil || organ == other.organ) &&
            (side == nil || other.side == nil || side == other.side)
        }

        /// Projecting a clipped observation into a larger scan cannot
        /// restore the part of the target missing in the native image.
        public func projected(center: SIMD3<Double>, extent: SIMD3<Double>, fits: Bool) -> Self {
            Self(key:key, unit:unit, method:method, value:value, center:center, extent:extent,
                 organ:organ, side:side, trackingUID:trackingUID, covered:covered && fits, contrast:contrast,
                 allowsAbsenceInference:allowsAbsenceInference)
        }
    }

    /// Independent controls in the destination patient frame, after a
    /// previously accepted rigid transform. These are not lesion candidates.
    public struct Control: Sendable {
        public let code: String
        public let mapped: SIMD3<Double>
        public let observed: SIMD3<Double>
        public init(code: String, mapped: SIMD3<Double>, observed: SIMD3<Double>) {
            self.code = code
            self.mapped = mapped
            self.observed = observed
        }
    }

    public enum Adjustment: Sendable, Equatable {
        case rigid
        case rejected
        case regional(offset: SIMD3<Double>, support: Int, worstMM: Double)
    }

    /// The slices of a volume at one distance from each other, straight along
    /// their normal. A mask is measured and the reach of a scan is known by this
    /// one rule, so that neither accepts a series the other refuses.
    public struct Stack: Sendable {
        public enum Refusal: Error, Sendable, CaseIterable { case unplaced, uneven, tilted }

        public let normal: SIMD3<Double>
        /// Millimetres from a slice to the next, negative against the normal. It
        /// is the mean: the first two positions carry the rounding of the file,
        /// which their difference would multiply by the number of the slice.
        public let step: Double

        public init(origins: [SIMD3<Double>], row: SIMD3<Double>, column: SIMD3<Double>) throws(Refusal) {
            guard origins.count > 1, let first = origins.first, let last = origins.last,
                  origins.allSatisfy({ simd_length($0).isFinite }),
                  abs(simd_length(row) - 1) < 0.0001, abs(simd_length(column) - 1) < 0.0001,
                  abs(simd_dot(row,column)) < 0.0001 else { throw .unplaced }
            let direction = simd_normalize(simd_cross(row,column))
            let mean = (last - first) / Double(origins.count - 1)
            let distance = simd_dot(mean,direction)
            // Positions of two decimals can lie exactly 0.01 mm from the line
            // between two others. What binary adds to that is not a gap.
            let tolerance = min(0.01,abs(distance) * 0.02) + 1e-6
            func follows(_ step: SIMD3<Double>, within limit: Double) -> Bool {
                origins.enumerated().allSatisfy { simd_distance($1,first + step * Double($0)) < limit }
            }
            guard abs(distance) > 0.01 else { throw .uneven }
            let straight = direction * distance
            guard follows(straight,within:tolerance) else {
                let drift = simd_distance(mean,straight) * Double(origins.count - 1)
                throw drift > 2 * tolerance && follows(mean,within:2 * tolerance) ? .tilted : .uneven
            }
            normal = direction
            step = distance
        }
    }

    /// A regular acquisition in its own image axes. Pixel positions refer to
    /// centres. Along the normal require support between acquired planes.
    public struct Field: Sendable {
        private let origin: SIMD3<Double>
        private let axes: simd_double3x3
        private let size: SIMD3<Double>

        public init?(origins: [SIMD3<Double>], row: SIMD3<Double>, column: SIMD3<Double>,
                     pixels: SIMD2<Int>, spacing: SIMD2<Double>, minimumThickness: Double = .infinity) {
            guard let first = origins.first, pixels.x > 0, pixels.y > 0, spacing.x > 0, spacing.y > 0,
                  let stack = try? Stack(origins:origins,row:row,column:column),
                  abs(stack.step) <= minimumThickness + 0.01 else { return nil }
            let normal = stack.normal
            let x = simd_normalize(row)
            let y = simd_cross(normal,x)
            let depth = stack.step * Double(origins.count - 1)
            let width = Double(pixels.x) * spacing.x
            let height = Double(pixels.y) * spacing.y
            guard width.isFinite, height.isFinite else { return nil }
            origin = first - (x * spacing.x + y * spacing.y) / 2
            axes = simd_double3x3(columns:(x,y,depth < 0 ? -normal : normal)).transpose
            size = [width,height,abs(depth)]
        }

        fileprivate func contains(center: SIMD3<Double>, edges: [SIMD3<Double>]) -> Bool {
            let local = axes * (center - origin)
            // Project the three rotated edges directly. Taking the enclosing
            // patient-space box first would expand it a second time.
            let radius = edges.reduce(SIMD3<Double>.zero) { $0 + simd_abs(axes * $1) } / 2
            return (0..<3).allSatisfy { local[$0] >= radius[$0] && local[$0] + radius[$0] <= size[$0] }
        }
    }

    public static func project(_ item: Observation, transform: simd_double4x4, into field: Field?,
                               controls: [Control]) -> (rigid: Observation, adjustment: Adjustment, refined: Observation) {
        let point = transform * SIMD4(item.center,1)
        let center = SIMD3(point.x,point.y,point.z)
        let edges = (0..<3).map { axis in
            let direction = transform[axis]
            return SIMD3(direction.x,direction.y,direction.z) * item.extent[axis]
        }
        let extent = edges.reduce(SIMD3<Double>.zero) { $0 + simd_abs($1) }
        let rigid = item.projected(center:center,extent:extent,fits:field?.contains(center:center,edges:edges) == true)
        let adjustment = refinement(for:rigid,controls:controls)
        let refined: Observation
        switch adjustment {
        case .rigid: refined = rigid
        case .rejected: refined = rigid.projected(center:center,extent:extent,fits:false)
        case .regional(let offset,_,_):
            let shifted = center + offset
            refined = rigid.projected(center:shifted,extent:extent,fits:field?.contains(center:shifted,edges:edges) == true)
        }
        return (rigid,adjustment,refined)
    }

    /// Estimate a local translation only. Each control must be predicted
    /// by its neighbors, excluding itself. A clipping or registration
    /// failure cannot be rescued by a better looking local match.
    public static func refinement(for target: Observation, controls: [Control]) -> Adjustment {
        guard target.valid, target.covered else { return .rejected }
        guard controls.count >= 2 else { return .rigid }
        guard controls.count <= 128, Set(controls.map(\.code)).count == controls.count,
              controls.allSatisfy({ !$0.code.isEmpty && simd_distance($0.mapped, $0.observed).isFinite })
        else { return .rejected }
        let local = controls.filter { control in
            let gap = simd_abs(control.mapped-target.center) - target.extent/2
            return simd_distance(target.center,control.mapped) <= 120 && max(gap.x,gap.y,gap.z) > 5
        }
        guard local.count >= 2 else { return .rigid }
        guard local.allSatisfy({ simd_distance($0.mapped,$0.observed) < 5 }),
              Set(local.map(\.mapped)).count == local.count,
              Set(local.map(\.observed)).count == local.count else { return .rejected }
        let residual = local.map { $0.observed - $0.mapped }
        let sum = residual.reduce(.zero,+)
        let weights = local.map { 1/max(20,simd_distance($0.mapped,target.center)) }
        // Average differences about one control so identical translations
        // remain exact at the acceptance limit even with unequal weights.
        let pivot = residual[0]
        var weightedDelta = SIMD3<Double>.zero
        var baseline = 0.0, crossValidated = 0.0, worst = 0.0
        var supported = false
        for i in local.indices {
            let prediction = (sum - residual[i])/Double(local.count-1)
            let error = simd_distance(prediction,residual[i])
            baseline += simd_length_squared(residual[i])
            crossValidated += error*error
            worst = max(worst,error)
            weightedDelta += weights[i] * (residual[i] - pivot)
            // Agreement on one side of the lesion is poor evidence for
            // extrapolation. Require two separated directions of support
            // at least a right angle apart, independent of the scan axes.
            let fromTarget = local[i].mapped - target.center
            if !supported {
                supported = local.prefix(i).contains {
                    simd_distance($0.mapped, local[i].mapped) >= 20 &&
                    simd_dot($0.mapped - target.center, fromTarget) <= 0
                }
            }
        }
        guard worst <= 3 else { return .rejected }
        guard supported, crossValidated < 0.8 * baseline else { return .rigid }
        let shift = pivot + weightedDelta / weights.reduce(0,+)
        guard simd_length(shift) <= 3 else { return .rejected }
        guard simd_length(shift) >= 0.25 else { return .rigid }
        return .regional(offset:shift,support:local.count,worstMM:worst)
    }

    public struct Difference: Sendable {
        public let change: Double
        public let percent: Double?

        public init?(from a: Observation, to b: Observation, earlier: Date, later: Date) {
            guard earlier < later, a.compatible(with: b) else { return nil }
            change = b.value - a.value
            let ratio = a.value > 0 ? change/a.value*100 : Double.nan
            percent = ratio.isFinite ? ratio : nil
        }
    }

    public enum Status: Sendable {
        case proposed, ambiguous, possibleNew, notFound, notAssessable
    }

    public struct Proposal: Sendable {
        public let before: Int?
        public let after: Int?
        public let status: Status
        public let distanceMM: Double?
        public let alternatives: [Int]
    }

    private static func cost(_ a: Observation, _ b: Observation, sharedUIDs: Set<String>) -> Double {
        guard a.compatible(with: b), a.covered, b.covered, a.value > 0, b.value > 0 else { return 100 }
        // A nearby unlabelled candidate cannot resolve disagreement with
        // an identified counterpart. Keep the conflict visible for review.
        if a.trackingUID != b.trackingUID {
            if let uid = a.trackingUID, b.trackingUID != nil || sharedUIDs.contains(uid) { return 100 }
            if let uid = b.trackingUID, sharedUIDs.contains(uid) { return 100 }
        }
        let tracked = a.trackingUID != nil && a.trackingUID == b.trackingUID
        let distance = simd_distance(a.center,b.center)
        let gate = max(8,min(30,simd_length(a.extent+b.extent)/3))
        guard distance < gate else { return 100 }
        let overlap = simd_max(SIMD3(repeating:0.0), simd_min(a.center+a.extent/2, b.center+b.extent/2)
                                - simd_max(a.center-a.extent/2, b.center-b.extent/2))
        func volume(_ d: SIMD3<Double>) -> Double { d.x*d.y*d.z }
        let intersection = volume(overlap)
        let iou = intersection/(volume(a.extent)+volume(b.extent)-intersection)
        let shape = simd_distance(simd_normalize(a.extent),simd_normalize(b.extent))
        let change = min(1, abs(log(b.value/a.value))/log(4))
        return (0.56*distance/gate + 0.20*(1-iou) + 0.10*shape + 0.14*change) * (tracked ? 0.3 : 1)
    }

    private static func unmatchedStatus(_ target: Observation, opposite: [Observation],
                                        complete: Bool, matchedBeforeAdjustment: Bool, absence: Status) -> Status {
        guard target.valid, target.value > 0, target.covered, target.allowsAbsenceInference,
              opposite.isEmpty || opposite.contains(where: {
                  $0.valid && $0.covered && $0.value > 0 && $0.contrast == target.contrast &&
                  $0.method == target.method && $0.unit == target.unit
              }) else {
            return .notAssessable
        }
        // Motion can take a plausible rigid pair just outside the distance
        // gate. Losing that edge does not establish a new or missing lesion.
        if matchedBeforeAdjustment || opposite.contains(where: { simd_distance(target.center,$0.center) < 30 }) {
            return .ambiguous
        }
        guard complete else { return .notAssessable }
        // A review of selected components cannot exclude another lesion
        // in that territory, even when the other visit has a full list.
        guard opposite.allSatisfy(\.allowsAbsenceInference) else { return .notAssessable }
        // An inconsistent UID and spatial match needs review. Do not turn
        // the failed spatial match into two contradictory absence claims.
        if let uid = target.trackingUID, !uid.isEmpty, opposite.contains(where: { $0.trackingUID == uid }) {
            return .ambiguous
        }
        return absence
    }

    /// `masksRefused` says that a mask of one of the two visits could not be
    /// measured. What it holds is unknown, so that the reader's word on the
    /// searches cannot make an unmatched lesion a new or a missing one.
    public static func propose(previous: [Observation], current: [Observation],
                               registered: Bool, compatiblePhase: Bool,
                               bothSearchesComplete: Bool, masksRefused: Bool = false,
                               rigidPrevious: [Observation]? = nil) -> [Proposal] {
        let complete = bothSearchesComplete && !masksRefused
        let n = previous.count, m = current.count
        func single(_ i: Int?, _ j: Int?, _ state: Status) -> Proposal {
            Proposal(before: i, after: j, status: state, distanceMM: nil, alternatives: [])
        }
        guard registered, compatiblePhase, max(n,m) <= 256,
              rigidPrevious == nil || rigidPrevious?.map(\.key) == previous.map(\.key),
              Set(previous.map(\.key)).count == n, Set(current.map(\.key)).count == m else {
            return previous.indices.map { single($0,nil,.notAssessable) } +
                current.indices.map { single(nil,$0,.notAssessable) }
        }
        let unmatched = 0.65
        let beforeIDs = Dictionary(grouping:previous.compactMap(\.trackingUID), by: { $0 })
        let afterIDs = Dictionary(grouping:current.compactMap(\.trackingUID), by: { $0 })
        let shared = Set(beforeIDs.keys).intersection(afterIDs.keys)
        func matrix(_ observations: [Observation]) -> [[Double]] {
            observations.map { a in current.map { b in cost(a,b,sharedUIDs:shared) } }
        }
        let costs = matrix(previous)
        let assigned = assignment(costs, realColumns: m, unmatched: unmatched)
        // Anatomical controls predict motion of nearby tissue, not the
        // identity of a competing lesion. Compare complete assignments
        // so a changed target or a displaced partner requires review.
        let baseline: [Int?]
        if let rigidPrevious, rigidPrevious != previous {
            baseline = assignment(matrix(rigidPrevious),realColumns:m,unmatched:unmatched)
        } else { baseline = assigned }
        var used = Set<Int>()
        var rows = [Proposal]()
        for i in previous.indices {
            let a = previous[i]
            let options = current.indices.filter { costs[i][$0] < unmatched }.sorted { costs[i][$0] < costs[i][$1] }
            guard let j = assigned[i] else {
                rows.append(single(i,nil,unmatchedStatus(a,opposite:current,complete:complete,
                                                        matchedBeforeAdjustment:baseline[i] != nil,absence:.notFound)))
                continue
            }
            used.insert(j)
            var alternatives = options.filter { $0 != j && costs[i][$0] < costs[i][j]+0.12 }
            if let old = baseline[i], old != j, !alternatives.contains(old) { alternatives.append(old) }
            let competing = previous.indices.contains { $0 != i && costs[$0][j] < costs[i][j]+0.12 && costs[$0][j] < unmatched }
            let displaced = baseline[i] != j && baseline.contains(j)
            let repeated = a.trackingUID.map { (beforeIDs[$0]?.count ?? 0) > 1 } == true ||
                current[j].trackingUID.map { (afterIDs[$0]?.count ?? 0) > 1 } == true
            let ambiguous = competing || displaced || repeated || !alternatives.isEmpty
            rows.append(Proposal(before: i, after: j, status: ambiguous ? .ambiguous : .proposed,
                                 distanceMM: simd_distance(a.center,current[j].center), alternatives: alternatives))
        }
        for j in current.indices where !used.contains(j) {
            let b = current[j]
            rows.append(single(nil,j,unmatchedStatus(b,opposite:previous,complete:complete,
                                                    matchedBeforeAdjustment:baseline.contains(j),absence:.possibleNew)))
        }
        return rows
    }

    // Rectangular Hungarian assignment, one private null option per row.
    private static func assignment(_ costs: [[Double]], realColumns m: Int, unmatched: Double) -> [Int?] {
        let n = costs.count, columns = m+n
        guard n > 0 else { return [] }
        var u = Array(repeating: 0.0, count: n+1), v = Array(repeating: 0.0, count: columns+1)
        var matched = Array(repeating: 0, count: columns+1), previous = matched
        for i in 1...n {
            matched[0] = i
            var j = 0
            var best = Array(repeating: Double.infinity, count: columns+1)
            var used = Array(repeating: false, count: columns+1)
            repeat {
                used[j] = true
                let row = matched[j]
                var delta = Double.infinity, next = 0
                for k in 1...columns where !used[k] {
                    let c = k <= m ? costs[row-1][k-1] : (k-m == row ? unmatched : 100)
                    let diff = c-u[row]-v[k]
                    if diff < best[k] { best[k] = diff; previous[k] = j }
                    if best[k] < delta { delta = best[k]; next = k }
                }
                for k in 0...columns {
                    if used[k] { u[matched[k]] += delta; v[k] -= delta }
                    else { best[k] -= delta }
                }
                j = next
            } while matched[j] != 0
            repeat {
                matched[j] = matched[previous[j]]
                j = previous[j]
            } while j != 0
        }
        var result = [Int?](repeating: nil, count: n)
        for k in 0..<m where matched[k+1] != 0 {
            let i = matched[k+1]-1
            if costs[i][k] < unmatched { result[i] = k }
        }
        return result
    }

    /// The viewer supplies separate fingerprints of the physical source and
    /// the current measurement. Legacy keys are only for exact migration.
    public struct Revision: Codable, Sendable, Equatable {
        public let key: String
        public let source: String
        public let legacy: String?
        public init(key: String, source: String, legacy: String? = nil) {
            self.key = key
            self.source = source
            self.legacy = legacy
        }
    }

    public struct ReportSelection: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable {
            case longAxis, shortAxis, distance, area, volume, nonMeasurable, notAssessed

            public var unit: Unit? {
                switch self {
                case .longAxis, .shortAxis, .distance: .mm
                case .area: .area
                case .volume: .mL
                case .nonMeasurable, .notAssessed: nil
                }
            }
        }
        public enum Category: String, Codable, CaseIterable, Sendable { case unspecified, target, nonTarget }
        public let kind: Kind
        public let category: Category
        public fileprivate(set) var revision: String
        public let context: String
        public let date: Date

        public init?(kind: Kind, category: Category, measurement: Observation, context: String, date: Date = Date()) {
            guard measurement.valid, !context.isEmpty, kind.unit == nil || kind.unit == measurement.unit else { return nil }
            self.kind = kind
            self.category = category
            revision = measurement.key
            self.context = context
            self.date = date
        }

        public func value(in entries: [Observation]) -> Double? {
            let matches = entries.filter { $0.key == revision }
            guard matches.count == 1, let item = matches.first, item.valid, item.covered,
                  item.unit == kind.unit else { return nil }
            return item.value
        }
    }

    public struct Derivation: Codable, Equatable, Sendable {
        public fileprivate(set) var origin: Revision
        public fileprivate(set) var destination: Revision
        public let matrix: [Double]
        public let offsetMM: [Double]
        public let algorithm: String
        public init?(origin: Revision, destination: Revision, matrix: [Double], offsetMM: [Double], algorithm: String) {
            guard origin.source != destination.source, matrix.count == 16, offsetMM.count == 3,
                  (matrix+offsetMM).allSatisfy(\.isFinite), !algorithm.isEmpty else { return nil }
            self.origin = origin
            self.destination = destination
            self.matrix = matrix
            self.offsetMM = offsetMM
            self.algorithm = algorithm
        }
    }

    /// The track a pair is confirmed with: the one the same measurements have in
    /// the intervals before and after, and in the record that is confirmed again.
    public enum Identity: Equatable, Sendable {
        case new
        case known(UUID)
        /// The tracks of one lesion that was confirmed apart in each interval.
        case unified(UUID, replacing: Set<UUID>)
        case conflict

        public var track: UUID? {
            switch self {
            case .known(let track), .unified(let track,_): track
            case .new, .conflict: nil
            }
        }
    }

    /// `known` in order of preference. A track bound to the Tracking UID of an
    /// `imported` report is the identity another system gave the lesion: it
    /// prevails, and two of them never become one. Next comes a track that an
    /// `exported` report already carries.
    public static func identity(known: [UUID], imported: Set<UUID>, exported: Set<UUID> = []) -> Identity {
        let fixed = Set(known).intersection(imported)
        guard fixed.count <= 1 else { return .conflict }
        guard let track = fixed.first ?? known.first(where:exported.contains) ?? known.first else { return .new }
        let others = Set(known).subtracting([track])
        return others.isEmpty ? .known(track) : .unified(track,replacing:others)
    }

    /// Only the revision fingerprints are eligible for calculation. Stable
    /// references are for finding the same occurrence during manual review.
    public struct History: Codable, Sendable {
        public struct Link: Codable, Sendable, Equatable {
            public let track: UUID
            public let previous: [String]
            public let current: [String]
            public let registration: String
            public let confirmed: Date
            public fileprivate(set) var sources: [String:String]?
            public fileprivate(set) var priorReport: ReportSelection?
            public fileprivate(set) var report: ReportSelection?
            public fileprivate(set) var derivation: Derivation?
            public fileprivate(set) var pending: Bool?

            public func refers(to revision: Revision, earlier: Bool) -> Bool {
                (earlier ? previous : current).contains { key in
                    if let source = sources?[key] { return source == revision.source }
                    return key == revision.key
                }
            }

            public var comparableMeasurements: Bool {
                guard priorReport != nil || report != nil else { return true }
                guard let priorReport, let report else { return false }
                return priorReport.kind == report.kind && report.kind.unit != nil &&
                    previous == [priorReport.revision] && current == [report.revision]
            }
        }
        public private(set) var links = [Link]()
        private var undo = [[Link]]()
        public init() {}

        @discardableResult public mutating func confirm(previous: [String], current: [String],
                                                        registration: String, track: UUID? = nil,
                                                        revisions: [Revision] = []) -> Bool {
            guard !previous.isEmpty, !current.isEmpty, !registration.isEmpty,
                  previous.count == 1 || current.count == 1,
                  Set(previous).count == previous.count, Set(current).count == current.count,
                  (previous+current).allSatisfy({ !$0.isEmpty }) else { return false }
            let keys = previous+current
            let selected = revisions.filter { keys.contains($0.key) }
            guard revisions.isEmpty || (selected.count == keys.count &&
                Set(selected.map(\.key)) == Set(keys) && Set(selected.map(\.source)).count == keys.count &&
                selected.allSatisfy({ !$0.source.isEmpty })) else { return false }
            let sources = Dictionary(uniqueKeysWithValues: selected.map { ($0.key,$0.source) })
            let conflicts = links.filter { link in
                !Set(link.previous).isDisjoint(with:previous) || !Set(link.current).isDisjoint(with:current) ||
                selected.contains { link.refers(to:$0,earlier:previous.contains($0.key)) }
            }
            let old = conflicts.first { $0.sources?.values.sorted() == sources.values.sorted() } ?? conflicts.first
            guard old?.derivation == nil || old?.track == track || track == nil else { return false }
            save()
            links.removeAll { conflicts.contains($0) }
            let samePair = old?.sources?.values.sorted() == sources.values.sorted()
            let unchanged = samePair && old?.previous == previous && old?.current == current
            links.append(Link(track:track ?? old?.track ?? UUID(),previous:previous,current:current,
                              registration:registration,confirmed:Date(),sources:sources.isEmpty ? nil : sources,
                              priorReport:unchanged ? old?.priorReport : nil,report:unchanged ? old?.report : nil,
                              derivation:samePair ? old?.derivation : nil))
            return true
        }

        /// Both selections are explicit. The original observations remain
        /// untouched, including when another ruler is selected for reporting.
        @discardableResult public mutating func select(_ previous: ReportSelection, _ current: ReportSelection,
                                                        for link: Link, revisions: [Revision]) -> Bool {
            guard let index = links.firstIndex(of:link), link.pending != true,
                  link.previous.count == 1, link.current.count == 1,
                  let left = revisions.first(where:{ $0.key == previous.revision }),
                  let right = revisions.first(where:{ $0.key == current.revision }),
                  left.key != right.key, left.source != right.source, !left.source.isEmpty, !right.source.isEmpty,
                  link.derivation == nil || (link.refers(to:left,earlier:true) && link.refers(to:right,earlier:false)),
                  !links.contains(where:{ $0 != link && ($0.refers(to:left,earlier:true) || $0.refers(to:right,earlier:false)) })
            else { return false }
            save()
            links[index] = Link(track:link.track,previous:[left.key],current:[right.key],
                                registration:link.registration,confirmed:Date(),sources:[left.key:left.source,right.key:right.source],
                                priorReport:previous,report:current,derivation:link.derivation)
            return true
        }

        @discardableResult public mutating func propose(_ derivation: Derivation, track: UUID,
                                                       originIsEarlier: Bool, registration: String) -> Bool {
            let source = derivation.origin, destination = derivation.destination
            let left = originIsEarlier ? source : destination, right = originIsEarlier ? destination : source
            guard left.key != right.key, !left.source.isEmpty, !right.source.isEmpty,
                  !links.contains(where:{ $0.refers(to:destination,earlier:!originIsEarlier) }) else { return false }
            links.append(Link(track:track,previous:[left.key],current:[right.key],
                              registration:registration,confirmed:Date(),sources:[left.key:left.source,right.key:right.source],
                              derivation:derivation,pending:true))
            return true
        }

        /// An image undo must also remove the destination from link undo
        /// snapshots. Redo proposes it again, never as an accepted review.
        public mutating func discardDerived(destination: String) {
            func retained(_ entries: [Link]) -> [Link] {
                entries.filter { $0.derivation?.destination.source != destination }
            }
            let affected = links.filter { $0.derivation?.destination.source == destination }
            links = retained(links)
            for removed in affected where removed.pending != true {
                if let prior = undo.last(where: { snapshot in
                    snapshot.contains { $0.derivation == removed.derivation && $0.pending == true }
                }) {
                    for link in retained(prior) where link.track == removed.track &&
                        !links.contains(where:{ $0.track == removed.track }) {
                        links.append(link)
                    }
                }
            }
            undo = undo.map(retained)
        }

        /// Never join on a display name, slice position or measurement. A v1
        /// digest must match a unique archived source on the proper visit.
        @discardableResult public mutating func migrate(previous: [Revision], current: [Revision]) -> Bool {
            func upgrade(_ link: Link) -> Link {
                guard link.sources == nil else { return link }
                var sources = [String:String]()
                func keys(_ old: [String], in entries: [Revision]) -> [String] {
                    old.compactMap { key in
                        let matches = entries.filter { $0.legacy == key }
                        guard matches.count == 1, let match = matches.first, !match.source.isEmpty,
                              !sources.values.contains(match.source) else { return nil }
                        sources[match.key] = match.source
                        return match.key
                    }
                }
                let left = keys(link.previous,in:previous), right = keys(link.current,in:current)
                guard !left.isEmpty, !right.isEmpty, left.count == link.previous.count,
                      right.count == link.current.count, sources.count == left.count+right.count else { return link }
                return Link(track:link.track,previous:left,current:right,registration:link.registration,
                            confirmed:link.confirmed,sources:sources)
            }
            let updated = links.map(upgrade)
            guard updated != links else { return false }
            links = updated
            undo = undo.map { $0.map(upgrade) }
            return true
        }

        /// A source written to a file is known by another key from then on, and
        /// a ROI by the one that carries no patient ID. Their links follow with
        /// nothing that was reviewed changed, and so do the ones an undo would
        /// bring back. A link of a measurement edited since is found by its
        /// source alone, and still awaits its review. Of two links that come to
        /// be of the same sources, once under each of their names, the last one
        /// confirmed stays, as when a pair is confirmed again. False when none
        /// refers to `keys`, from the old key or source to the new one.
        @discardableResult public mutating func move(_ keys: [String:String]) -> Bool {
            func moved(_ key: String) -> String { keys[key] ?? key }
            func moved(_ report: ReportSelection?) -> ReportSelection? {
                guard var report else { return nil }
                report.revision = moved(report.revision)
                return report
            }
            func moved(_ revision: Revision) -> Revision {
                Revision(key:moved(revision.key),source:moved(revision.source),legacy:revision.legacy)
            }
            func moved(_ derivation: Derivation?) -> Derivation? {
                guard var derivation else { return nil }
                derivation.origin = moved(derivation.origin)
                derivation.destination = moved(derivation.destination)
                return derivation
            }
            func follow(_ link: Link) -> Link {
                let sources = link.sources.map { old in
                    Dictionary(old.map { (moved($0.key),moved($0.value)) },uniquingKeysWith:{ first,_ in first })
                }
                return Link(track:link.track,previous:link.previous.map { moved($0) },current:link.current.map { moved($0) },
                            registration:link.registration,confirmed:link.confirmed,sources:sources,
                            priorReport:moved(link.priorReport),report:moved(link.report),
                            derivation:moved(link.derivation),pending:link.pending)
            }
            func followed(_ links: [Link]) -> [Link] {
                let moved = links.map(follow)
                return moved.indices.filter { i in
                    !moved[(i+1)...].contains { $0.previous == moved[i].previous && $0.current == moved[i].current }
                }.map { moved[$0] }
            }
            let updated = followed(links), snapshots = undo.map(followed)
            guard updated != links || snapshots != undo else { return false }
            links = updated
            undo = snapshots
            return true
        }

        /// Whether one of `tracks` is on a link, or on one an undo would bring back.
        func holds(_ tracks: Set<UUID>) -> Bool {
            (undo+[links]).joined().contains { tracks.contains($0.track) }
        }

        /// Gives the links of `tracks` the one `track`, those an undo would bring
        /// back included, with nothing else of them changed. False, and nothing
        /// is changed, when two of these tracks are of different links here: they
        /// are then of different lesions.
        public mutating func unify(_ tracks: Set<UUID>, as track: UUID) -> Bool {
            guard Set(links.map(\.track)).intersection(tracks.union([track])).count <= 1 else { return false }
            func renamed(_ link: Link) -> Link {
                guard tracks.contains(link.track) else { return link }
                return Link(track:track,previous:link.previous,current:link.current,registration:link.registration,
                            confirmed:link.confirmed,sources:link.sources,priorReport:link.priorReport,report:link.report,
                            derivation:link.derivation,pending:link.pending)
            }
            links = links.map(renamed)
            undo = undo.map { $0.map(renamed) }
            return true
        }

        /// A corrected date can put the later visit first.
        public mutating func reverse() {
            func turned(_ link: Link) -> Link {
                Link(track:link.track,previous:link.current,current:link.previous,registration:link.registration,
                     confirmed:link.confirmed,sources:link.sources,priorReport:link.report,report:link.priorReport,
                     derivation:link.derivation,pending:link.pending)
            }
            links = links.map(turned)
            undo = undo.map { $0.map(turned) }
        }

        public enum State: Sendable { case reviewed, pending, unavailable, legacy }

        public static func state(of link: Link, previous: [Revision], current: [Revision],
                                 registration: String) -> State {
            guard let sources = link.sources else { return .legacy }
            var changed = link.pending == true || link.registration != registration
            for (keys, entries) in [(link.previous,previous),(link.current,current)] {
                for key in keys {
                    guard let source = sources[key] else { return .legacy }
                    let matches = entries.filter { $0.source == source }
                    guard matches.count == 1, let match = matches.first else { return .unavailable }
                    if match.key != key { changed = true }
                }
            }
            return changed ? .pending : .reviewed
        }

        public mutating func unlink(_ link: Link) {
            guard links.contains(link) else { return }
            save()
            links.removeAll { $0 == link }
        }

        public mutating func unlink(previous: String, current: String) {
            guard links.contains(where: { $0.previous.contains(previous) && $0.current.contains(current) }) else { return }
            save()
            links.removeAll { $0.previous.contains(previous) && $0.current.contains(current) }
        }

        private mutating func save() {
            undo.append(links)
            if undo.count > 20 { undo.removeFirst() }
        }

        public mutating func undoLast() {
            if let saved = undo.popLast() { links = saved }
        }

        public func active(previous: Set<String>, current: Set<String>, registration: String, compatiblePhase: Bool) -> [Link] {
            guard compatiblePhase else { return [] }
            return links.filter { $0.pending != true && $0.comparableMeasurements && $0.registration == registration && Set($0.previous).isSubset(of:previous) &&
                Set($0.current).isSubset(of:current) }
        }
    }
}
