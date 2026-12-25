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

/// Independent label maps from one segmentation can overlap. Account for
/// each region at most once per voxel and retain the intersection separately.
public struct MaskRegions: Sendable {
    public enum Failure: Error { case incompatible, empty }
    public enum Study: Sendable, Equatable {
        case liver, lung, muscles(MuscleProfile)

        public var muscleProfile: MuscleProfile? {
            if case .muscles(let profile) = self { return profile }
            return nil
        }

        public var parts: [String] {
            switch self {
            case .liver: return AnatomyMaskReview.segments
            case .lung: return ["LUL", "LLL", "RUL", "RML", "RLL", "L", "R", "L+R"]
            case .muscles(let profile): return profile.names + ["R", "L"]
            }
        }

        /// Slot zero is the whole-organ mask. Positive slots denote parts.
        public func slot(_ label: MaskLabel) -> Int? {
            switch self {
            case .muscles(let profile): return profile.slot(label)
            case .liver:
                if label.type?.scheme == "SCT" && label.type?.value == "10200004" ||
                    label.type == nil && label.name.lowercased() == "liver" { return 0 }
                guard let name = AnatomyMaskReview.key(label, .liver), let i = parts.firstIndex(of: name) else { return nil }
                return i + 1
            case .lung:
                // The upper and lower lobe concepts require explicit
                // laterality. Never derive it from an integer label.
                let name = label.name.lowercased().replacingOccurrences(of: "_", with: " ")
                switch name {
                case "left upper lung lobe", "left upper lobe of lung", "lung upper lobe left", "left upper lobe": return 1
                case "left lower lung lobe", "left lower lobe of lung", "lung lower lobe left", "left lower lobe": return 2
                case "right upper lung lobe", "right upper lobe of lung", "lung upper lobe right", "right upper lobe": return 3
                case "right middle lung lobe", "right middle lobe of lung", "lung middle lobe right",
                     "middle lobe of right lung", "right middle lobe": return 4
                case "right lower lung lobe", "right lower lobe of lung", "lung lower lobe right", "right lower lobe": return 5
                case "left lung", "lung left", "leftlung": return 6
                case "right lung", "lung right", "rightlung": return 7
                case "lung", "lungs", "whole lung", "wholelung": return 8
                default: return nil
                }
            }
        }

        public func supports(_ source: MaskLayer) -> Bool {
            source.labels.contains { (slot($0) ?? 0) > 0 }
        }
    }

    public struct Source: Sendable {
        public let layer: UUID
        public let label: MaskLabel
        public let slot: Int
    }

    public struct Measure: Sendable {
        public private(set) var volumeML = 0.0
        public private(set) var voxels = 0
        private var valid = 0
        private var below = 0
        /// Fraction of calibrated pixels, using the thoracic engine's
        /// strict boundary. Never mix voxel counts with physical volumes.
        public var lowAttenuationPercent: Double? {
            guard voxels > 0, valid == voxels else { return nil }
            return 100 * Double(below) / Double(voxels)
        }
        mutating func addHU(_ hu: Float) {
            guard hu.isFinite else { return }
            valid += 1
            if hu < -950 { below += 1 }
        }
        mutating func add(_ count: Int, _ voxel: Double) {
            volumeML += Double(count) * voxel / 1000
            voxels += count
        }
    }

    public let study: Study
    public let sources: [Source]
    public let measures: [Int: Measure]
    public let union: Measure
    public let overlap: Measure
    public let unassigned: Measure?
    public let outside: Measure?
    /// A measurement on a clipped volume describes only the captured voxels.
    public let touchesBoundary: Bool

    public init(_ study: Study, layers: [MaskLayer], calibratedHU: [Data]? = nil) throws {
        guard let base = layers.first, let weights = base.physicalVoxelVolumes, layers.allSatisfy({
            $0.key == base.key && $0.placement == base.placement && $0.volume.columns == base.volume.columns &&
                $0.volume.rows == base.volume.rows && $0.volume.slices == base.volume.slices
        }) else { throw Failure.incompatible }
        self.study = study
        let regions = layers.flatMap { layer in
            layer.labels.compactMap { label in
                study.slot(label).map { Source(layer: layer.id, label: label, slot: $0) }
            }
        }
        guard !regions.isEmpty else { throw Failure.empty }
        sources = regions
        var totals = [Int: Measure]()
        let lookups = layers.map { layer in
            var lookup = [UInt32](repeating: 0, count: layer.volume.storage.maximumLabel + 1)
            for source in regions where source.layer == layer.id && lookup.indices.contains(source.label.value) {
                lookup[source.label.value] = 1 << source.slot
                totals[source.slot] = Measure()
            }
            return lookup
        }
        var union = Measure(), overlap = Measure(), missing = Measure(), outside = Measure()
        let area = base.volume.columns * base.volume.rows
        if let calibratedHU {
            guard calibratedHU.count == weights.count,
                  calibratedHU.allSatisfy({ $0.count == area * MemoryLayout<Float>.stride }) else { throw Failure.incompatible }
        }
        if study == .lung {
            if regions.contains(where: { (1...2).contains($0.slot) }) { totals[6] = Measure() }
            if regions.contains(where: { (3...5).contains($0.slot) }) { totals[7] = Measure() }
        }
        let profile = study.muscleProfile
        let slots = study.parts.count
        if let profile {
            for side in [profile.right, profile.left] {
                if regions.contains(where: { profile.side(of: $0.slot) == side }) { totals[side] = Measure() }
            }
        }
        var touchesBoundary = false
        for z in weights.indices {
            try Task.checkCancellation()
            var bits = [UInt32](repeating: 0, count: area)
            for (layer, lookup) in zip(layers, lookups) {
                let wide = layer.volume.bytesPerLabel == 2
                layer.volume.plane(z).withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    for i in 0..<area {
                        let value = wide ? Int(raw.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self)) : Int(raw[i])
                        bits[i] |= lookup[value]
                    }
                }
            }
            var counts = [Int](repeating: 0, count: slots + 1)
            var covered = 0, shared = 0, extra = 0, unassigned = 0
            let hu = calibratedHU?[z]
            try (hu ?? Data()).withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for (offset, original) in bits.enumerated() where original != 0 {
                    if offset & 65535 == 0 { try Task.checkCancellation() }
                    var value = original
                    let parts = value & ~1
                    if parts == 0 { unassigned += 1 }
                    else {
                        covered += 1
                        if value & 1 == 0 { extra += 1 }
                        if study == .lung {
                            // Slots 1–2 contribute to left (6), 3–5 to right (7).
                            if value & 0b110 != 0 { value |= 1 << 6 }
                            if value & 0b111000 != 0 { value |= 1 << 7 }
                            if (parts & 0b111110).nonzeroBitCount > 1 || value & 0b11000000 == 0b11000000 { shared += 1 }
                        } else if parts.nonzeroBitCount > 1 { shared += 1 }
                    }
                    if let profile {
                        value = profile.includingSides(value)
                        if !touchesBoundary {
                            let columns = base.volume.columns
                            touchesBoundary = z == 0 || z == weights.count - 1 || offset < columns ||
                                offset >= area - columns || offset % columns == 0 || offset % columns == columns - 1
                        }
                    }
                    let intensity = raw.isEmpty ? nil : raw.loadUnaligned(fromByteOffset: offset * MemoryLayout<Float>.stride, as: Float.self)
                    if let intensity { union.addHU(intensity) }
                    while value > 0 {
                        counts[value.trailingZeroBitCount] += 1
                        if let intensity { totals[value.trailingZeroBitCount]?.addHU(intensity) }
                        value &= value - 1
                    }
                }
            }
            for i in counts.indices { totals[i]?.add(counts[i], weights[z]) }
            union.add(covered, weights[z])
            overlap.add(shared, weights[z])
            missing.add(unassigned, weights[z])
            outside.add(extra, weights[z])
        }
        self.measures = totals
        self.union = union
        self.touchesBoundary = touchesBoundary
        self.overlap = overlap
        self.unassigned = totals[0] == nil ? nil : missing
        self.outside = totals[0] == nil ? nil : outside
    }
}
