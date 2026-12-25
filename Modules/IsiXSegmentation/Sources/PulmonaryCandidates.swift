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
import CryptoKit
import simd

/// Component identity belongs to one immutable mask revision. Decisions never
/// transfer silently when a segmentation is replaced or a label is changed.
public struct PulmonaryCandidate: Sendable, Identifiable {
    public struct ID: Hashable, Sendable {
        public let layer: UUID
        public let revision: Int
        public let seed: Int
        public let component: String
    }

    public let id: ID
    public let key: MaskVolumeKey
    public let source: MaskSourceSlice
    public let column: Int
    public let row: Int
    public let slice: Int
    public let centerMM: SIMD3<Double>
    /// Physical size of its bounding box on the three patient axes.
    public let extentMM: SIMD3<Double>
    public let volumeMM3: Double
    public let touchesBoundary: Bool
    public let component: MaskComponent

    /// SOP, frame and placement must all still agree. Never reuse an array
    /// index when the viewer has reordered its images.
    public func resolve(in series: MaskVolumeKey, frames: [MaskSourceSlice]) -> Int? {
        guard series == key else { return nil }
        let matches = frames.indices.filter { frames[$0] == source }
        return matches.count == 1 ? matches[0] : nil
    }
}

public enum PulmonaryCandidates {
    public enum Failure: Error { case incompatible, geometry, source }

    /// A named label is mandatory. Value 2 in a different task may be a
    /// normal organ. A class mask supplies no per-candidate probability.
    public static func accepts(_ layer: MaskLayer) -> Bool {
        layer.labels.contains { $0.value == 2 && isNodule($0) }
    }

    /// A renumbered label is not eligible for a class-2 review. It must
    /// still be excluded from the generic one-observation-per-organ path.
    public static func containsNoduleLabel(_ layer: MaskLayer) -> Bool {
        layer.labels.contains(where: isNodule)
    }

    /// A SEG declaration takes precedence. Recognise only the local detector's
    /// structured title as a fallback claim, never arbitrary study text.
    public static func declaredAlgorithm(_ layer: MaskLayer) -> MaskSegmentAlgorithm? {
        if let algorithm = layer.segmentAlgorithms[2] { return algorithm }
        let title = layer.isSavedHere ? layer.savedTitle ?? layer.name : layer.name
        let fields = title.components(separatedBy: " · ")
        guard fields.count == 5, fields[0] == "Lung nodules", fields[1] == "MLX 913",
              ["crop 297", "crop 298"].contains(fields[2]), fields[4] == "research" else { return nil }
        let parts = fields[3].split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ (1...6).contains($0.utf8.count) &&
            $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        return MaskSegmentAlgorithm(name: fields[1] + " · " + fields[2], version: fields[3])
    }

    private static func isNodule(_ label: MaskLabel) -> Bool {
        let name = label.name.lowercased().replacingOccurrences(of: " ", with: "_")
        return ["lung_nodule", "lung_nodules", "pulmonary_nodule", "pulmonary_nodules"].contains(name)
    }

    public static func extract(layer: MaskLayer, frames: [MaskSourceSlice]) throws -> [PulmonaryCandidate] {
        let context = try Context(layer: layer, frames: frames)
        return try context.extract()
    }

    struct Context: Sendable {
        let layer: MaskLayer
        let ordered: [MaskSourceSlice]
        let grid: MaskVolumeGrid
        let voxel: Double

        init(layer: MaskLayer, frames: [MaskSourceSlice]) throws {
            guard accepts(layer) else { throw Failure.incompatible }
            guard let grid = layer.grid, let affine = grid.affine, let place = layer.placement,
                  grid.slices > 1, frames.count == grid.slices,
                  abs((grid.rowDirection * grid.columnDirection).sum()) < 0.001 else { throw Failure.geometry }
            let step = abs((affine.sliceStep * grid.normal).sum())
            let voxel = grid.columnSpacing * grid.rowSpacing * step
            guard voxel > 0, voxel.isFinite else { throw Failure.geometry }
            let matcher = MaskSliceMatcher(slices: frames)
            var ordered = [MaskSourceSlice]()
            var used = Set<String>()
            for i in grid.origins.indices {
                let estimate = affine.origin + affine.sliceStep * Double(i)
                let diff = grid.origins[i] - estimate
                guard (diff * diff).sum().squareRoot() <= 0.05 else { throw Failure.geometry }
                let target = MaskFramePlace(references: [], origin: grid.origins[i], orientation: place.orientation)
                guard let j = matcher.slice(of: target), let uid = frames[j].sopInstanceUID, !uid.isEmpty,
                      (frames[j].frameNumber ?? 1) >= 1,
                      used.insert(uid + "/" + String(frames[j].frameNumber ?? 1)).inserted else { throw Failure.source }
                ordered.append(frames[j])
            }
            self.layer = layer
            self.ordered = ordered
            self.grid = grid
            self.voxel = voxel
        }

        func extract() throws -> [PulmonaryCandidate] {
            try MaskComponents.connected(in: layer.volume, label: 2).map(measure)
        }

        func measure(_ component: MaskComponent) throws -> PulmonaryCandidate {
            guard let affine = grid.affine else { throw Failure.geometry }
            let w = grid.columns, plane = w * grid.rows
            try Task.checkCancellation()
            var center = SIMD3<Double>.zero
            var low = SIMD3<Double>(repeating: .infinity)
            var high = SIMD3<Double>(repeating: -.infinity)
            var touches = false
            for i in component.indices {
                let x = i % w, y = i % plane / w, z = i / plane
                let point = grid.origins[z] + affine.columnStep * Double(x) + affine.rowStep * Double(y)
                center += point
                low = simd_min(low, point)
                high = simd_max(high, point)
                if x == 0 || x == w-1 || y == 0 || y == grid.rows-1 || z == 0 || z == grid.slices-1 {
                    touches = true
                }
            }
            let index = component.representativeIndex
            let digest = component.indices.withUnsafeBytes {
                SHA256.hash(data: Data($0)).map { String(format: "%02x", $0) }.joined()
            }
            let id = PulmonaryCandidate.ID(layer: layer.id, revision: layer.voxelRevision,
                                           seed: component.indices[0], component: digest)
            let extent = high - low + simd_abs(affine.columnStep) + simd_abs(affine.rowStep) + simd_abs(affine.sliceStep)
            return PulmonaryCandidate(id: id,
                                      key: layer.key, source: ordered[index / plane],
                                      column: index % w, row: index % plane / w, slice: index / plane,
                                      centerMM: center / Double(component.indices.count),
                                      extentMM: extent,
                                      volumeMM3: voxel * Double(component.indices.count),
                                      touchesBoundary: touches, component: component)
        }
    }
}
