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

/// The CT ventricle_parts label map. The SEG carries the side in the
/// structure name. The anatomical type alone is shared by both sides.
public struct VentricularProfile: Equatable, Sendable {
    public enum Side: CaseIterable, Sendable {
        case left, right, midline

        fileprivate var numbers: ClosedRange<Int> {
            switch self {
            case .left: 1...5
            case .right: 6...10
            case .midline: 11...12
            }
        }
    }

    private static let parts = [
        ("frontal_horn", "30399003"), ("occipital_horn", "52943005"),
        ("body", "34803007"), ("temporal_horn", "53118009"), ("trigone", "217")
    ]

    private static func matches(_ label: MaskLabel) -> Bool {
        guard let type = label.type, label.category?.scheme == "SCT",
              label.category?.value == "123037004" else { return false }
        switch label.value {
        case 1...10:
            let (part, code) = parts[(label.value - 1) % 5]
            let side = label.value <= 5 ? "left" : "right"
            return label.name == "ventricle_\(part)_\(side)" && type.value == code
                && type.scheme == (part == "trigone" ? "NEU" : "SCT")
        case 11:
            return label.name == "third_ventricle" && type.scheme == "SCT" && type.value == "49841001"
        case 12:
            return label.name == "fourth_ventricle" && type.scheme == "SCT" && type.value == "35918002"
        default:
            return false
        }
    }

    private let id: UUID
    private let revision: Int
    private let key: MaskVolumeKey
    fileprivate let numbers: Set<Int>

    /// Keep the profile independent of presentation changes, including filters.
    public init?(layer: MaskLayer, modality: @autoclosure () -> String?) {
        guard !layer.labels.isEmpty, layer.labels.count <= 12,
              layer.labels.allSatisfy(Self.matches), modality() == "CT" else { return nil }
        id = layer.id
        key = layer.key
        revision = layer.voxelRevision
        numbers = Set(layer.labels.map(\.value))
    }

    public func side(of number: Int) -> Side? {
        guard numbers.contains(number) else { return nil }
        return Side.allCases.first { $0.numbers.contains(number) }
    }

    public var sides: [Side] {
        Side.allCases.filter { !numbers.isDisjoint(with: $0.numbers) }
    }

    /// Observed voxels only. The absence of a label is not a measured zero.
    public struct Measurements: Sendable {
        public let millilitres: [Int: Double]
        public let touchesBoundary: Bool
        public let checkLaterality: Bool

        public var missing: [Int] { (1...12).filter { millilitres[$0] == nil } }

        public func millilitres(for side: Side) -> Double? {
            let parts = side.numbers.compactMap { millilitres[$0] }
            return parts.isEmpty ? nil : parts.reduce(0, +)
        }

        public var leftMinusRight: Double? {
            guard !touchesBoundary, !checkLaterality, missing.isEmpty,
                  let left = millilitres(for: .left), let right = millilitres(for: .right) else { return nil }
            return left - right
        }
    }
}

extension MaskLabelStatistics {
    /// Count each voxel once in the selected map only. A global brain layer
    /// may overlap it and does not participate in any of these totals.
    public static func ventricles(in layer: MaskLayer, profile: VentricularProfile) throws -> VentricularProfile.Measurements? {
        guard profile == VentricularProfile(layer: layer, modality: "CT"),
              let grid = layer.grid, let sizes = layer.physicalVoxelVolumes,
              sizes.allSatisfy({ $0 > 0 && $0.isFinite }) else { return nil }
        let volume = layer.volume
        let depths = grid.origins.map { ($0 * grid.normal).sum() }
        let minimum = depths.min(), maximum = depths.max()
        var totals = [Double](repeating: 0, count: 13)
        var moments = totals
        var boundary = false
        let dx = grid.rowDirection.x * grid.columnSpacing
        let dy = grid.columnDirection.x * grid.rowSpacing
        for z in 0..<volume.slices {
            try Task.checkCancellation()
            let outerSlice = depths[z] == minimum || depths[z] == maximum
            let size = sizes[z] / 1000
            let valid = volume.plane(z).withUnsafeBytes { bytes -> Bool in
                for i in 0..<(volume.columns * volume.rows) {
                    let n = volume.bytesPerLabel == 1 ? Int(bytes[i])
                        : Int(bytes.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self))
                    if n == 0 { continue }
                    guard n <= 12 else { return false }
                    let x = i % volume.columns, y = i / volume.columns
                    if outerSlice || x == 0 || y == 0 || x == volume.columns - 1 || y == volume.rows - 1 {
                        boundary = true
                    }
                    totals[n] += size
                    moments[n] += (grid.origins[z].x + Double(x) * dx + Double(y) * dy) * size
                }
                return true
            }
            guard valid else { return nil }
        }
        var present = [Int: Double]()
        for n in 1...12 where totals[n] > 0 {
            guard profile.numbers.contains(n), totals[n].isFinite, moments[n].isFinite else { return nil }
            present[n] = totals[n]
        }
        // Patient X increases to the left. A conflict prompts review, never
        // a relabelling based on the displayed column or the slice order.
        let conflict = (1...5).contains { n in
            guard let left = present[n], let right = present[n + 5] else { return false }
            return moments[n] / left <= moments[n + 5] / right
        }
        return .init(millilitres: present, touchesBoundary: boundary, checkLaterality: conflict)
    }
}
