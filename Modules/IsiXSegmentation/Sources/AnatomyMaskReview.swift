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

/// Research measurements on independent, co-registered label layers. Segment
/// numbers in a SEG are local to that object, so match meaning, not number.
public struct AnatomyMaskReview: Sendable {
    public enum Kind: String, Sendable, Codable { case liver, spine }
    public enum Limitation: Int, Sendable { case implant = 1, previousDeformity, endplates, numbering }
    public enum Coverage: Sendable { case unavailable, outside, partial, contained }
    /// Editing the segmented body and reviewing a suggestion are separate decisions.
    public enum CompressionDecision: String, Sendable, Codable { case retain, dismiss }
    public enum Failure: Error { case geometry, incompatible, label, edit, capacity }
    public struct Piece: Sendable {
        public let id: Int
        public let component: MaskComponent
        public let touchesBoundary: Bool
        public let volumeMM3: Double
        /// Diameter of an equal-volume sphere, never a caliper or RECIST axis.
        public var equivalentDiameterMM: Double { cbrt(6 * volumeMM3 / .pi) }
        /// Segment numbers I...VIII or levels T1...L5. Missing voxels use "?".
        public let distributionMM3: [String: Double]
        let distributionVoxels: [String: Int]
        /// Pure intersection with the second map. The second model may also
        /// err or omit tissue, so this is neither a diagnosis nor a rejection.
        public let mappedMM3: Double?
        public var coverage: Coverage {
            guard let mappedMM3 else { return .unavailable }
            if mappedMM3 == 0 { return .outside }
            return distributionMM3["?"] == nil ? .contained : .partial
        }
        public let vertebra: VertebralProfile?
        public fileprivate(set) var level: String?
        fileprivate var manualNumbering = false
        public fileprivate(set) var edited = false
        public fileprivate(set) var accepted = false
        public fileprivate(set) var limitation: Limitation?
        public fileprivate(set) var compression: VertebralCompression.Outcome?
        public fileprivate(set) var decision: CompressionDecision?
        fileprivate var originalLevel: String? {
            let named = distributionMM3.filter { $0.key != "?" }
            guard named.count == 1, let only = named.first, only.value > volumeMM3 / 2 else { return nil }
            return only.key
        }
    }

    public let source: MaskLayer
    public let sourceLabel: Int
    public let context: MaskLayer?
    public let kind: Kind
    public private(set) var pieces: [Piece] = []
    public var unionMM3: Double { pieces.reduce(0) { $0 + $1.volumeMM3 } }
    public var mappedUnionMM3: Double? {
        context == nil ? nil : pieces.reduce(0) { $0 + ($1.mappedMM3 ?? 0) }
    }
    public var plane: Int { source.volume.columns * source.volume.rows }
    public static let segments = ["I", "II", "III", "IV", "V", "VI", "VII", "VIII"]
    public static let levels = (1...12).map { "T\($0)" } + (1...5).map { "L\($0)" }
    private static let segmentCodes = ["71133005","277956007","277957003","277958008","277959000","277960005","277961009","277962002"]
    private let assignment: [Int: String]
    private var corrections = [String: String]()
    private let stepVolume: Double
    private var nextID = 1

    public static func kind(of label: MaskLabel) -> Kind? {
        let name = label.name.lowercased().replacingOccurrences(of: "_", with: " ")
        let code = label.type?.scheme == "SCT" ? label.type?.value : nil
        if ["liver lesions", "lesion of liver", "liver lesion"].contains(name),
           code == nil || code == "52988006" { return .liver }
        if code == "3572006" || (code == nil && ["vertebrae body", "vertebral body"].contains(name)) { return .spine }
        return nil
    }

    static func key(_ label: MaskLabel, _ kind: Kind) -> String? {
        let name = label.name.lowercased().replacingOccurrences(of: "_", with: " ")
        switch kind {
        case .liver:
            if label.type?.scheme == "SCT", let code = label.type?.value, let i = segmentCodes.firstIndex(of: code) {
                return segments[i]
            }
            if name == "caudate lobe of liver" { return "I" }
            for (i, roman) in segments.enumerated() where name == "liver segment \(i + 1)" ||
                name == "couinaud hepatic segment \(roman.lowercased())" { return roman }
        case .spine:
            if let level = SpineLevels.level(label), levels.contains(level) { return level }
        }
        return nil
    }

    public static func compatible(_ other: MaskLayer, with source: MaskLayer, kind: Kind) -> Bool {
        other.id != source.id && source.key == other.key && other.placement == source.placement &&
        source.placement != nil && other.volume.columns == source.volume.columns &&
        other.volume.rows == source.volume.rows && other.volume.slices == source.volume.slices &&
        other.labels.contains { key($0, kind) != nil }
    }

    static func voxelVolume(of source: MaskLayer) throws -> Double {
        guard let grid = source.grid, grid.slices > 1, let affine = grid.affine,
              abs(simd_dot(grid.rowDirection, grid.columnDirection)) < 0.0001 else { throw Failure.geometry }
        let mm3 = abs(simd_dot(simd_cross(affine.columnStep, affine.rowStep), affine.sliceStep))
        guard mm3.isFinite, mm3 > 0, (mm3 * 4_000_000 * 6).isFinite,
              grid.origins.enumerated().allSatisfy({
            simd_length($0.element - (affine.origin + affine.sliceStep * Double($0.offset))) <= 0.01
        }) else { throw Failure.geometry }
        return mm3
    }

    public init(source: MaskLayer, label: MaskLabel, context: MaskLayer?) throws {
        guard let kind = Self.kind(of: label), source.labels.contains(label) else { throw Failure.label }
        let mm3 = try Self.voxelVolume(of: source)
        if let context, !Self.compatible(context, with: source, kind: kind) { throw Failure.incompatible }
        self.source = source
        sourceLabel = label.value
        self.kind = kind
        self.context = context
        stepVolume = mm3
        assignment = Dictionary(uniqueKeysWithValues: (context?.labels ?? []).compactMap { item in
            Self.key(item, kind).map { (item.value, $0) }
        })
        let components = try MaskComponents.connected(in: source.volume, label: label.value, maximumComponents: 1024)
        for c in components {
            try Task.checkCancellation()
            let item = measure(c, id: nextID)
            pieces.append(item)
            nextID += 1
        }
        if kind == .spine {
            let counts = Dictionary(grouping: pieces.compactMap(\.level), by: { $0 })
            for i in pieces.indices where (counts[pieces[i].level ?? ""]?.count ?? 0) > 1 {
                pieces[i].level = nil
            }
        }
    }

    private func corrected(_ level: String) -> String? {
        let result = corrections[level] ?? level
        return Self.levels.contains(result) ? result : nil
    }

    /// Apply the level panel as a set, so swapping labels cannot transiently
    /// assign the same name to two bodies. Local decisions have precedence.
    public mutating func applyLevels(_ levels: SpineLevels) throws {
        guard kind == .spine, let context, levels.isReview(of: context) else { throw Failure.incompatible }
        let changes = levels.thoracolumbarCorrections
        guard corrections != changes else { return }
        corrections = changes
        let proposed = pieces.map { $0.manualNumbering ? $0.level : $0.originalLevel.flatMap(corrected) }
        let counts = Dictionary(grouping: proposed.compactMap { $0 }, by: { $0 })
        for i in pieces.indices where !pieces[i].manualNumbering {
            let level = proposed[i].flatMap { counts[$0]?.count == 1 ? $0 : nil }
            guard pieces[i].level != level else { continue }
            pieces[i].level = level
            pieces[i].compression = nil
            pieces[i].decision = nil
            pieces[i].edited = true
            pieces[i].accepted = false
        }
    }

    /// Use a copy so cancellation cannot publish a partial assessment. A
    /// changed neighbour can invalidate a previously retained suggestion.
    public mutating func assessCompression(hu: (Int) -> Float?) throws {
        guard kind == .spine else { throw Failure.incompatible }
        var assessed = pieces
        for i in pieces.indices {
            try Task.checkCancellation()
            let result = VertebralCompression.assess(pieces[i], among: pieces, hu: hu)
            if result != .candidate { assessed[i].decision = nil }
            assessed[i].compression = result
        }
        try Task.checkCancellation()
        pieces = assessed
    }

    public func nextCandidate(after row: Int) -> Int? {
        let candidates = pieces.indices.filter {
            pieces[$0].compression == .candidate && pieces[$0].decision != .dismiss
        }
        return candidates.first(where: { $0 > row }) ?? candidates.first
    }

    /// Only an explicit, still valid decision can reach the draft. Approving
    /// a body mask for segmentation export does not approve a suggestion.
    public var retainedCandidates: [(level: String, heights: SIMD3<Double>, slice: Int)] {
        pieces.compactMap { item in
            guard item.decision == .retain, item.compression == .candidate,
                  let level = item.level, let v = item.vertebra, item.limitation == nil else { return nil }
            return (level, v.heights, item.component.representativeIndex / plane)
        }
    }

    /// The lines of the report draft, one for each retained suggestion:
    /// the level, `finding`, the heights and the image. `number` gives, for a
    /// slice of the mask, the number the viewer writes on its image and the
    /// Instance Number of the image, as texts; the second only when it has one.
    public func draftLines(finding: String, sliceTitle: String, instanceTitle: String,
                           number: (Int) -> (shown: String, instance: String?)) -> [String] {
        retainedCandidates.map { item in
            let heights = [item.heights.x, item.heights.y, item.heights.z].map {
                $0.formatted(.number.precision(.fractionLength(1)))
            }.joined(separator: " / ")
            let image = number(item.slice)
            return item.level + " · " + finding + " · A/M/P " + heights + " mm · " + sliceTitle + " " + image.shown
                + (image.instance.map { " · " + instanceTitle + " " + $0 } ?? "")
        }
    }

    private func measure(_ c: MaskComponent, id: Int) -> Piece {
        let v = source.volume, w = v.columns, n = plane
        let boundary = c.indices.contains { i in
            let x = i % w, y = i % n / w, z = i / n
            return x == 0 || y == 0 || z == 0 || x == w - 1 || y == v.rows - 1 || z == v.slices - 1
        }
        var hist = [String: Int]()
        if let layer = context {
            let wide = layer.volume.bytesPerLabel == 2
            layer.volume.storage.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for index in c.indices {
                    let value = wide ? Int(bytes.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self)) : Int(bytes[index])
                    hist[assignment[value] ?? "?", default: 0] += 1
                }
            }
        } else { hist["?"] = c.indices.count }
        // Require a single named level and unambiguous majority overlap.
        var level: String?
        if kind == .spine {
            let known = hist.filter { $0.key != "?" }
            if known.count == 1, let best = known.first, best.value * 2 > c.indices.count {
                level = corrected(best.key)
            }
        }
        let profile = kind == .spine && !boundary ? VertebralProfile(component: c, grid: source.grid!) : nil
        let mapped = c.indices.count - (hist["?"] ?? 0)
        return Piece(id: id, component: c, touchesBoundary: boundary,
                     volumeMM3: Double(c.indices.count) * stepVolume,
                     distributionMM3: hist.mapValues { Double($0) * stepVolume },
                     distributionVoxels: hist,
                     mappedMM3: context == nil ? nil : Double(mapped) * stepVolume,
                     vertebra: profile, level: level)
    }

    public enum Edit: Sendable {
        case remove, accept(Bool), level(String), merge(Int)
        case limitation(Limitation?)
        case reviewCompression(CompressionDecision?)
        case splitAtColumn(Int)
        case paint(indices: Set<Int>, adding: Bool)
    }

    /// All edits operate on a private partition. A changed contour loses its
    /// decision and recomputes every dependent measurement, without modifying
    /// the original layer. A copy of this value is the undo snapshot.
    public mutating func revise(_ id: Int, _ edit: Edit) throws {
        guard let index = pieces.firstIndex(where: { $0.id == id }) else { throw Failure.edit }
        let w = source.volume.columns, n = plane
        var offsets = pieces[index].component.indices
        switch edit {
        case .remove: pieces.remove(at: index); return
        case .accept(let accept):
            guard !accept || pieces[index].limitation == nil else { throw Failure.edit }
            pieces[index].accepted = accept
            return
        case .reviewCompression(let decision):
            guard kind == .spine, pieces[index].compression == .candidate,
                  pieces[index].limitation == nil else { throw Failure.edit }
            pieces[index].decision = decision
            return
        case .limitation(let value):
            guard kind == .spine else { throw Failure.edit }
            pieces[index].limitation = value
            pieces[index].accepted = false
            pieces[index].compression = nil
            pieces[index].decision = nil
            return
        case .level(let value):
            guard kind == .spine, value == "?" || Self.levels.contains(value),
                  !pieces.contains(where: { $0.id != id && $0.level == value }) else { throw Failure.edit }
            pieces[index].level = value == "?" ? nil : value
            pieces[index].manualNumbering = true
            pieces[index].accepted = false
            pieces[index].compression = nil
            pieces[index].decision = nil
            pieces[index].edited = true
            return
        case .merge(let other):
            guard kind == .liver, id != other, let j = pieces.firstIndex(where: { $0.id == other }) else { throw Failure.edit }
            offsets += pieces.remove(at: j).component.indices
        case .splitAtColumn(let x):
            guard kind == .liver, pieces.count < 1024 else { throw Failure.edit }
            let split = offsets.filter { $0 % w >= x }
            guard !split.isEmpty, split.count < offsets.count else { throw Failure.edit }
            offsets.removeAll { $0 % w >= x }
            var added = measure(MaskComponent(indices: split, columns: w, plane: n), id: nextID)
            added.edited = true
            pieces.append(added)
            nextID += 1
        case .paint(let brush, let adding):
            guard !brush.isEmpty, brush.allSatisfy({ (0..<(plane * source.volume.slices)).contains($0) }) else { throw Failure.edit }
            if adding {
                guard !pieces.contains(where: { $0.id != id && !brush.isDisjoint(with: $0.component.indices) }),
                      pieces.reduce(0, { $0 + $1.component.indices.count }) + brush.count <= 4_000_000 else { throw Failure.edit }
                offsets = Set(offsets).union(brush).sorted()
            } else { offsets.removeAll(where: brush.contains) }
            guard !offsets.isEmpty else { throw Failure.edit }
        }
        let i = pieces.firstIndex { $0.id == id }!
        var replacement = measure(MaskComponent(indices: offsets, columns: w, plane: n), id: id)
        if pieces[i].manualNumbering {
            // An explicit decision to leave a body unnumbered also survives
            // contour changes, even when the other map still suggests a level.
            replacement.manualNumbering = true
            replacement.level = pieces[i].level
        } else if let level = replacement.level, pieces.contains(where: { $0.id != id && $0.level == level }) {
            replacement.level = nil
        }
        replacement.limitation = pieces[i].limitation
        replacement.edited = true
        pieces[i] = replacement
    }

    public func output(contrast: AnatomyContrast, frames: [MaskSourceSlice]? = nil) throws
        -> (volume: MaskLabelVolume, record: AnatomyReviewRecord) {
        let volume = try reviewedVolume()
        try Task.checkCancellation()
        return (volume, AnatomyReviewRecord(review: self, contrast: contrast, volume: volume, frames: frames))
    }

    /// Accepted pieces only. One new label per piece, compactly numbered even
    /// when previous edits removed entries from an originally much larger set.
    public func reviewedVolume() throws -> MaskLabelVolume {
        let items = pieces.filter(\.accepted)
        guard !items.isEmpty else { throw Failure.edit }
        let source = self.source.volume
        let count = plane * source.slices, wide = items.count > 255
        guard count <= 536_870_912 / (wide ? 2 : 1) else { throw Failure.capacity }
        var data = Data(count: count * (wide ? 2 : 1))
        try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for (i, item) in items.enumerated() {
                try Task.checkCancellation()
                for ix in item.component.indices {
                    if wide { bytes.storeBytes(of: UInt16(i + 1), toByteOffset: ix * 2, as: UInt16.self) }
                    else { bytes[ix] = UInt8(i + 1) }
                }
            }
        }
        return try MaskLabelVolume(columns: source.columns, rows: source.rows, slices: source.slices,
                                   storage: wide ? .uint16(data) : .uint8(data))
    }
}
