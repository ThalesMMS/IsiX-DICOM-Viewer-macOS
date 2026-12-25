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

extension MaskLayer {
    /// Voxel support between adjacent midplanes, in the original array order.
    /// The first and last slices extend by half their nearest gap.
    public var physicalVoxelVolumes: [Double]? {
        guard let grid, abs(simd_dot(grid.rowDirection, grid.columnDirection)) < 1e-4 else { return nil }
        let area = grid.rowSpacing * grid.columnSpacing
        if grid.slices == 1 {
            guard let thickness = placement?.sliceThickness, thickness > 0, thickness.isFinite else { return nil }
            return [area * thickness]
        }
        let depths = grid.origins.map { simd_dot($0, grid.normal) }
        let order = depths.indices.sorted { depths[$0] < depths[$1] }
        var volumes = [Double](repeating: 0, count: grid.slices)
        for i in order.indices {
            let before = max(0, i - 1), after = min(order.count - 1, i + 1)
            let width = (depths[order[after]] - depths[order[before]]) / Double(after - before)
            guard width > 0, width.isFinite else { return nil }
            volumes[order[i]] = area * width
        }
        return volumes
    }
}

/// The values of a series under one label of a mask layer, over every slice
/// of the layer's volume: the region a label marks, measured as a whole.
public enum MaskLabelStatistics {
    /// The statistics of the image values where `volume` holds `label`.
    ///
    /// `values(slice)` gives the values of the image of each slice, its
    /// columns by its rows, row after row, as the labels of that slice lie;
    /// `voxelVolumesMm3` holds the volume of a voxel of each slice. Runs a
    /// slice at a time, reporting the fraction of the slices done to `report`;
    /// throws `CancellationError` once `isCancelled` answers true.
    public static func measure(label: Int, in volume: MaskLabelVolume, voxelVolumesMm3: [Double],
                               values: (Int) -> UnsafePointer<Float>, isCancelled: () -> Bool = { false },
                               report: (Double) -> Void = { _ in }) throws -> VoxelStatistics {
        precondition(voxelVolumesMm3.count == volume.slices, "one voxel volume per slice")
        var statistics = VoxelStatistics()
        // A label beyond what the storage holds marks no voxel.
        guard label > 0, label <= volume.storage.maximumLabel else { return statistics }
        let plane = volume.columns * volume.rows
        let inside = UnsafeMutablePointer<Float>.allocate(capacity: plane)
        defer { inside.deallocate() }
        for slice in 0..<volume.slices {
            if isCancelled() { throw CancellationError() }
            let image = values(slice)
            let found: Int = volume.plane(slice).withUnsafeBytes { raw in
                var count = 0
                var i = 0
                if volume.bytesPerLabel == 1 {
                    let labels = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    let wanted = UInt8(label)
                    while i < plane {
                        if labels[i] == wanted {
                            inside[count] = image[i]
                            count += 1
                        }
                        i += 1
                    }
                } else {
                    let wanted = UInt16(label)
                    while i < plane {
                        if raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self) == wanted {
                            inside[count] = image[i]
                            count += 1
                        }
                        i += 1
                    }
                }
                return count
            }
            statistics.add(UnsafeBufferPointer(start: inside, count: found), voxelVolumeMm3: voxelVolumesMm3[slice])
            report(Double(slice + 1) / Double(volume.slices))
        }
        return statistics
    }
}
