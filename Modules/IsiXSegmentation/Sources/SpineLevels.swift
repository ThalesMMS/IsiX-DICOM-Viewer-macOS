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
import IsiXROI
import simd

/// A separate review of the levels named by a mask. Neither a missing level
/// nor a correction renumbers the structures on either side.
public struct SpineLevels: Sendable {
    public enum Failure: Error { case geometry, empty, excessive }
    public struct Landmark: Sendable {
        public let label: Int
        public let original: String
        public let center: SIMD3<Double>
        public let location: SIMD3<Int>
        public fileprivate(set) var proposed: String?
        public fileprivate(set) var hidden = false
    }
    public struct Marker: Sendable {
        public let text: String
        public let point: SIMD2<Double>
        public let interval: Bool
    }

    public static let names = (1...7).map { "C\($0)" } + AnatomyMaskReview.levels + ["S1"]
    private static let codes = [
        "14806007", "39976000", "113205007", "5329002", "36978003", "36054005", "87391001",
        "64864005", "53733008", "1626008", "73071006", "56401006", "45296009", "62487009",
        "11068009", "82687006", "7610001", "12989004", "23215003",
        "66794005", "14293000", "36470004", "11994002", "49668003", "65985001"
    ]

    public static func level(_ label: MaskLabel) -> String? {
        if label.type?.scheme == "SCT", let code = label.type?.value, let i = codes.firstIndex(of: code) {
            return names[i]
        }
        let name = label.name.lowercased().replacingOccurrences(of: "_", with: " ")
        return names.first {
            let tag = $0.lowercased()
            return ["vertebrae \(tag)", "vertebra \(tag)", "\(tag) vertebra"].contains(name)
        }
    }

    public private(set) var landmarks: [Landmark]
    private let source: MaskLayer
    private let grid: MaskVolumeGrid

    public init(layer: MaskLayer) throws {
        guard let grid = layer.grid, let weights = layer.physicalVoxelVolumes else { throw Failure.geometry }
        source = layer
        self.grid = grid
        let mapping = Dictionary(uniqueKeysWithValues: layer.labels.compactMap { label in
            Self.level(label).map { (label.value, $0) }
        })
        guard !mapping.isEmpty else { throw Failure.empty }
        let width = grid.columns, area = width * grid.rows
        let wide = layer.volume.bytesPerLabel == 2
        var levels = [Landmark]()
        try layer.volume.storage.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func label(_ i: Int) -> Int {
                wide ? Int(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)) : Int(raw[i])
            }
            // Keep a compact visited bitmap. Two disconnected structures
            // with one name still need two independently revisable entries.
            var visited = [UInt64](repeating: 0, count: (grid.slices * area + 63) / 64)
            var selected = [Bool](repeating: false, count: layer.volume.storage.maximumLabel + 1)
            for value in mapping.keys where selected.indices.contains(value) { selected[value] = true }
            for seed in 0..<(grid.slices * area) {
                if seed & 65535 == 0 { try Task.checkCancellation() }
                let value = label(seed)
                guard selected[value], visited[seed >> 6] & (1 << (seed & 63)) == 0,
                      let name = mapping[value] else { continue }
                guard levels.count < 4096 else { throw Failure.excessive }
                var queue = [Int]()
                func add(_ index: Int) {
                    let bit = UInt64(1) << (index & 63)
                    guard visited[index >> 6] & bit == 0, label(index) == value else { return }
                    visited[index >> 6] |= bit
                    queue.append(index)
                }
                var sum = SIMD3<Double>.zero, total = 0.0, n = 0
                add(seed)
                while n < queue.count {
                    if n & 4095 == 0 { try Task.checkCancellation() }
                    let i = queue[n], z = i / area, y = i % area / width, x = i % width
                    let point = grid.origins[z] + grid.rowDirection * (Double(x) * grid.columnSpacing)
                        + grid.columnDirection * (Double(y) * grid.rowSpacing)
                    sum += point * weights[z]
                    total += weights[z]
                    if x > 0 { add(i - 1) }
                    if x + 1 < width { add(i + 1) }
                    if y > 0 { add(i - width) }
                    if y + 1 < grid.rows { add(i + width) }
                    if z > 0 { add(i - area) }
                    if z + 1 < grid.slices { add(i + area) }
                    n += 1
                }
                let best = MaskComponent(indices: queue, columns: width, plane: area).representativeIndex
                levels.append(Landmark(label: value, original: name, center: sum / total,
                                       location: SIMD3(best % width, best % area / width, best / area), proposed: name))
            }
        }
        guard !levels.isEmpty else { throw Failure.empty }
        landmarks = levels.sorted { $0.center.z > $1.center.z }
    }

    public mutating func revise(_ index: Int, as name: String?, hidden: Bool) {
        guard landmarks.indices.contains(index), name.map(Self.names.contains) ?? true else { return }
        landmarks[index].proposed = name
        landmarks[index].hidden = hidden
    }

    /// The name of a visible landmark, nil while another visible one has it.
    /// A hidden one, such as a stray fragment of the mask, competes for none.
    public func displayed(_ index: Int) -> String? {
        let level = landmarks[index]
        guard !level.hidden, let name = level.proposed,
              !landmarks.indices.contains(where: { $0 != index && !landmarks[$0].hidden && landmarks[$0].proposed == name })
        else { return nil }
        return name
    }

    /// A whole label can stand for a level only when all of its voxels belong
    /// to that level. Keep the reviewed component's identity in the snapshot
    /// even when a different component could be assigned the same name.
    public struct LandmarkSelection: Sendable, Equatable {
        public private(set) var names = [Int: String]()
        private var representatives = [Int: Int]()

        public init(layer: MaskLayer, review: SpineLevels?) {
            var groups = [Int: [Int]]()
            if let review {
                guard review.isReview(of: layer) else { return }
                groups = Dictionary(grouping: review.landmarks.indices, by: { review.landmarks[$0].label })
            }
            for label in layer.labels {
                if let review, let rows = groups[label.value] {
                    let visible = rows.filter { review.displayed($0) != nil }
                    // The measurement accepts one name per numeric value.
                    guard visible.count == 1, let index = visible.first else { continue }
                    names[label.value] = review.displayed(index)
                    if rows.count > 1 {
                        let p = review.landmarks[index].location
                        representatives[label.value] = (p.z * layer.volume.rows + p.y) * layer.volume.columns + p.x
                    }
                } else if let name = SpineLevels.level(label) {
                    names[label.value] = name
                } else if SpineLevels.names.contains(label.name.uppercased()) {
                    names[label.value] = label.name.uppercased()
                }
            }
            if !names.values.contains("S1"),
               let sacrum = layer.labels.first(where: { groups[$0.value] == nil && $0.name.lowercased() == "sacrum" }) {
                names[sacrum.value] = "S1"
            }
        }

        /// Run off the main thread. Unambiguous volumes share their storage
        /// with the viewer. A review never edits the original segmentation.
        public func mask(for layer: MaskLayer) throws -> MSKSpineLandmarks.Mask? {
            guard let grid = layer.grid else { return nil }
            let volume = layer.volume, stride = volume.bytesPerLabel
            var bytes = volume.storage.data
            for (label, keep) in representatives {
                let pieces = try MaskComponents.connected(in: volume, label: label)
                guard pieces.contains(where: { $0.representativeIndex == keep }) else { return nil }
                try bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                    for piece in pieces where piece.representativeIndex != keep {
                        try Task.checkCancellation()
                        for index in piece.indices {
                            raw[index * stride] = 0
                            if stride == 2 { raw[index * stride + 1] = 0 }
                        }
                    }
                }
            }
            return MSKSpineLandmarks.Mask(width: grid.columns, height: grid.rows, slices: grid.slices,
                                          bytes: bytes, bytesPerLabel: stride, levels: names,
                                          spacing: SIMD2(grid.columnSpacing, grid.rowSpacing),
                                          row: grid.rowDirection, column: grid.columnDirection)
        }
    }

    /// Project the reader's decisions onto a separate body mask. A shared
    /// source name with multiple pieces cannot safely renumber another map.
    public var thoracolumbarCorrections: [String: String] {
        var result = [String: String]()
        for (original, rows) in Dictionary(grouping: landmarks.indices, by: { landmarks[$0].original }) {
            guard AnatomyMaskReview.levels.contains(original) else { continue }
            let level = rows.count == 1 ? displayed(rows[0]) : nil
            let proposed = level.flatMap { AnatomyMaskReview.levels.contains($0) ? $0 : nil } ?? "?"
            if original != proposed { result[original] = proposed }
        }
        return result
    }

    public func interval(after index: Int) -> String? { disc(after: index)?.name }

    /// The interval below a landmark and the next visible one, which bounds
    /// it. A visible landmark in doubt between two vertebrae leaves none.
    private func disc(after index: Int) -> (name: String, lower: Int)? {
        guard landmarks.indices.contains(index),
              let lower = landmarks.indices.dropFirst(index + 1).first(where: { !landmarks[$0].hidden }),
              let a = displayed(index), let b = displayed(lower),
              let n = Self.names.firstIndex(of: a), Self.names.firstIndex(of: b) == n + 1,
              landmarks[index].center.z > landmarks[lower].center.z else { return nil }
        return ("\(a)–\(b)", lower)
    }

    public func matches(_ target: MaskVolumeKey) -> Bool {
        let key = source.key
        guard key.phase == target.phase else { return false }
        return key.sameSeries(as: target) || (!key.studyInstanceUID.isEmpty && key.studyInstanceUID == target.studyInstanceUID &&
            !key.frameOfReferenceUID.isEmpty && key.frameOfReferenceUID == target.frameOfReferenceUID)
    }

    func isReview(of layer: MaskLayer) -> Bool {
        source.id == layer.id && source.key == layer.key && source.voxelRevision == layer.voxelRevision &&
            source.placement == layer.placement && source.labels.map(Self.level) == layer.labels.map(Self.level)
    }

    /// Locate visible vertebrae on the sampled plane, even if it misses their
    /// centres. A disc interval is a separate landmark between consecutive
    /// known levels, never a segmented disc or a new vertebral label.
    public func markers(on plane: MaskSamplingPlane, target: MaskVolumeKey) -> [Marker] {
        guard matches(target), let sampled = grid.sample(source.volume, on: plane) else { return [] }
        let normal = simd_cross(plane.rowDirection, plane.columnDirection)
        func project(_ p: SIMD3<Double>) -> SIMD2<Double> {
            let d = p - plane.origin
            return SIMD2(simd_dot(d, plane.rowDirection) / plane.columnSpacing,
                         simd_dot(d, plane.columnDirection) / plane.rowSpacing)
        }
        let byLabel = Dictionary(grouping: landmarks.indices, by: { landmarks[$0].label })
        var points = [Int: SIMD3<Double>]()
        sampled.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<(plane.width * plane.height) {
                let label = source.volume.bytesPerLabel == 1 ? Int(raw[i]) :
                    Int(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
                guard let ids = byLabel[label] else { continue }
                let x = Double(i % plane.width), y = Double(i / plane.width)
                let id: Int
                if ids.count == 1 { id = ids[0] }
                else {
                    let p = plane.origin + plane.rowDirection * (x * plane.columnSpacing)
                        + plane.columnDirection * (y * plane.rowSpacing)
                    id = ids.min { simd_distance_squared(landmarks[$0].center, p) <
                        simd_distance_squared(landmarks[$1].center, p) }!
                }
                points[id, default: .zero] += SIMD3(x, y, 1)
            }
        }
        var markers = [Marker]()
        for i in landmarks.indices where !landmarks[i].hidden {
            if let sum = points[i] {
                markers.append(Marker(text: displayed(i) ?? "?", point: SIMD2(sum.x, sum.y) / sum.z, interval: false))
            }
            guard let disc = disc(after: i) else { continue }
            let a = landmarks[i].center, b = landmarks[disc.lower].center
            let da = simd_dot(a - plane.origin, normal), db = simd_dot(b - plane.origin, normal)
            let p: SIMD2<Double>
            if points[i] != nil && points[disc.lower] != nil {
                p = project((a + b) * 0.5)
            } else if points[i] == nil && points[disc.lower] == nil && da * db < 0 {
                p = project(a + (b - a) * (da / (da - db)))
            } else { continue }
            if p.x >= 0, p.y >= 0, p.x < Double(plane.width), p.y < Double(plane.height) {
                markers.append(Marker(text: disc.name, point: p, interval: true))
            }
        }
        return markers
    }
}
