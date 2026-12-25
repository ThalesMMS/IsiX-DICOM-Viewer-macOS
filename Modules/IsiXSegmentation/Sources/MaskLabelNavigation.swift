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

/// Maximum cross-section of every label, indexed once per revision.
/// The index owns no voxel storage. Only the winning slice is read again.
public struct MaskLabelNavigation: Sendable {
    public struct Target: Sendable, Equatable {
        public let column: Int
        public let row: Int
        public let slice: Int
        public let areaMM2: Double?
    }

    private struct Section: Sendable {
        var count = 0
        var slice = 0
    }

    private let id: UUID
    private let revision: Int
    private let key: MaskVolumeKey
    private let sections: [Section]

    public func matches(_ layer: MaskLayer) -> Bool {
        layer.id == id && layer.voxelRevision == revision && layer.key == key
    }

    public init(layer: MaskLayer) throws {
        id = layer.id
        revision = layer.voxelRevision
        key = layer.key
        let volume = layer.volume
        var maxima = Array(repeating: Section(), count: volume.storage.maximumLabel + 1)
        var counts = Array(repeating: 0, count: maxima.count)
        var touched = [Int]()
        // All slices of the layer share the same in-plane calibration.
        // Compare counts exactly, breaking ties by the first native slice.
        for slice in 0..<volume.slices {
            try Task.checkCancellation()
            volume.plane(slice).withUnsafeBytes { bytes in
                if volume.bytesPerLabel == 1 {
                    for raw in bytes where raw != 0 {
                        let value = Int(raw)
                        if counts[value] == 0 { touched.append(value) }
                        counts[value] += 1
                    }
                } else {
                    var offset = 0
                    while offset < bytes.count {
                        let value = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                        if value != 0 {
                            if counts[value] == 0 { touched.append(value) }
                            counts[value] += 1
                        }
                        offset += 2
                    }
                }
            }
            for value in touched {
                if counts[value] > maxima[value].count {
                    maxima[value] = Section(count: counts[value], slice: slice)
                }
                counts[value] = 0
            }
            touched.removeAll(keepingCapacity: true)
        }
        sections = maxima
    }

    /// A centroid can lie in a hole or between two components. Return the
    /// closest member pixel, breaking ties in row-major order.
    public func target(label: Int, layer: MaskLayer, slice: Int? = nil) throws -> Target? {
        try Task.checkCancellation()
        guard matches(layer), sections.indices.contains(label), sections[label].count > 0,
              layer.labels.contains(where: { $0.value == label }) else { return nil }
        let section = sections[label], volume = layer.volume
        let selected = slice ?? section.slice
        guard (0..<volume.slices).contains(selected) else { return nil }
        let dx = layer.placement?.columnSpacing, dy = layer.placement?.rowSpacing
        let sx = dx != nil && dy != nil ? dx! : 1
        let sy = dx != nil && dy != nil ? dy! : 1
        return try volume.plane(selected).withUnsafeBytes { bytes -> Target? in
            let wide = volume.bytesPerLabel == 2
            func contains(_ i: Int) -> Bool {
                wide ? Int(bytes.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)) == label : Int(bytes[i]) == label
            }
            let size = volume.columns * volume.rows
            var cx = 0.0, cy = 0.0, count = 0.0
            for i in 0..<size where contains(i) {
                count += 1
                cx += Double(i % volume.columns)
                cy += Double(i / volume.columns)
            }
            guard count > 0 else { return nil }
            let area = dx.flatMap { x in dy.map { count * x * $0 } }
            cx /= count
            cy /= count
            try Task.checkCancellation()
            var best: Target?
            var bestDistance = Double.infinity
            for i in 0..<size where contains(i) {
                let x = i % volume.columns, y = i / volume.columns
                let u = (Double(x) - cx) * sx, v = (Double(y) - cy) * sy
                let distance = u * u + v * v
                if distance < bestDistance {
                    bestDistance = distance
                    best = Target(column: x, row: y, slice: selected, areaMM2: area)
                }
            }
            return best
        }
    }
}

extension MaskLayer {
    /// The centre of a native label voxel. Invalid geometry limits navigation
    /// to the original 2D frame.
    public func patientPosition(column: Int, row: Int, slice: Int) -> SIMD3<Double>? {
        guard let grid, grid.origins.indices.contains(slice),
              (0..<grid.columns).contains(column), (0..<grid.rows).contains(row) else { return nil }
        let x = grid.rowDirection * (Double(column) * grid.columnSpacing)
        let y = grid.columnDirection * (Double(row) * grid.rowSpacing)
        return grid.origins[slice] + x + y
    }
}
