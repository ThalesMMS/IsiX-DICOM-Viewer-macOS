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

/// How far along each of its axes a picture shows a volume, so that the
/// labels drawn over the picture stop where its pixels do.
public enum MaskVolumeExtent: Sendable, Hashable {
    /// To the outer faces of the outer voxels: half a voxel past the centres
    /// of the first and the last column and row, and half the gap to the
    /// next slice past the first and the last slice. An image of the series
    /// shows its voxels so, and so does a reslice that reads up to half a
    /// voxel past the outer centres.
    case wholeVoxels
    /// Only between the centres of the outer voxels: the picture of a ray
    /// caster that bounds its rays by the first and the last centre along
    /// each axis, one voxel shorter along each than the whole voxels.
    case voxelCentres
}

/// A plane a picture shows, in the patient's millimetres: the centre of its
/// pixel (0, 0), the directions its rows and its columns run in, the
/// distance between the centres of two pixels along each, its size in
/// pixels, and how far the picture shows the volume. A reformatted plane -
/// an MPR, a series resliced in another orientation - is one, and so is an
/// image of the series itself.
public struct MaskSamplingPlane: Sendable, Hashable {
    public let origin: SIMD3<Double>
    /// Along a row: where the column index grows.
    public let rowDirection: SIMD3<Double>
    /// Down a column: where the row index grows.
    public let columnDirection: SIMD3<Double>
    /// Between the centres of two columns, and of two rows.
    public let columnSpacing: Double
    public let rowSpacing: Double
    public let width: Int
    public let height: Int
    /// Where the picture's own pixels show the volume, and so its labels.
    public let extent: MaskVolumeExtent

    /// Nil unless every value is finite, `orientation` holds two directions
    /// that are not null (six values or more, the first six read), both
    /// spacings are positive and the plane has pixels.
    public init?(origin: SIMD3<Double>, orientation: [Double], columnSpacing: Double, rowSpacing: Double, width: Int, height: Int,
                 extent: MaskVolumeExtent = .wholeVoxels) {
        guard orientation.count >= 6, orientation.prefix(6).allSatisfy(\.isFinite), Self.finite(origin),
              columnSpacing.isFinite, rowSpacing.isFinite, columnSpacing > 0, rowSpacing > 0, width > 0, height > 0,
              let row = Self.unit(SIMD3(orientation[0], orientation[1], orientation[2])),
              let column = Self.unit(SIMD3(orientation[3], orientation[4], orientation[5])) else { return nil }
        self.origin = origin
        rowDirection = row
        columnDirection = column
        self.columnSpacing = columnSpacing
        self.rowSpacing = rowSpacing
        self.width = width
        self.height = height
        self.extent = extent
    }

    /// The plane of a picture placed by the upper-left corner of its pixel
    /// (0, 0), not by its centre: half a pixel along the row and the column
    /// further on. A reformatted plane cast by rays through the centres of
    /// its pixels, from a camera that gives that corner, is one.
    public init?(corner: SIMD3<Double>, orientation: [Double], columnSpacing: Double, rowSpacing: Double, width: Int, height: Int,
                 extent: MaskVolumeExtent = .wholeVoxels) {
        guard let placed = MaskSamplingPlane(origin: corner, orientation: orientation, columnSpacing: columnSpacing,
                                             rowSpacing: rowSpacing, width: width, height: height) else { return nil }
        let centre = corner + placed.rowDirection * (0.5 * columnSpacing) + placed.columnDirection * (0.5 * rowSpacing)
        self.init(origin: centre, orientation: orientation, columnSpacing: columnSpacing, rowSpacing: rowSpacing,
                  width: width, height: height, extent: extent)
    }

    /// The plane's values, exactly: equal texts, equal planes.
    var text: String {
        [origin.x, origin.y, origin.z, rowDirection.x, rowDirection.y, rowDirection.z, columnDirection.x, columnDirection.y,
         columnDirection.z, columnSpacing, rowSpacing].map { "\($0)" }.joined(separator: ",") + ";\(width)x\(height)"
            + (extent == .voxelCentres ? ";centres" : "")
    }

    static func finite(_ point: SIMD3<Double>) -> Bool { point.x.isFinite && point.y.isFinite && point.z.isFinite }

    static func unit(_ vector: SIMD3<Double>) -> SIMD3<Double>? {
        let length = (vector * vector).sum().squareRoot()
        return length > 1e-6 && length.isFinite ? vector / length : nil
    }
}

/// Where the voxels of a label volume lie in the patient's millimetres: the
/// grid of the series a layer was laid on. Its slices share one orientation
/// and one pixel spacing; each has its own position, so the slices need not
/// be evenly spaced, nor stacked along the normal of their plane (a tilted
/// gantry moves them sideways too), nor in the order of their depth.
///
/// `sample(_:on:)` gives the label of the voxel nearest to the centre of each
/// pixel of a plane, never interpolated, and 0 where the plane's picture
/// shows no volume (`MaskVolumeExtent`): for whole voxels, a pixel past half
/// a pixel beyond the first or the last column or row, or past half the
/// distance to the next slice beyond the first or the last slice (half the
/// slice thickness for a volume of one slice); for the voxel centres, a pixel
/// past the centre of the first or the last column, row or slice.
public struct MaskVolumeGrid: Sendable {
    public let columns: Int
    public let rows: Int
    public let rowDirection: SIMD3<Double>
    public let columnDirection: SIMD3<Double>
    /// The unit normal of the slices' plane, the row direction across the column direction.
    public let normal: SIMD3<Double>
    public let columnSpacing: Double
    public let rowSpacing: Double
    /// The centre of the first pixel of each slice, in the volume's order.
    public let origins: [SIMD3<Double>]

    /// A slice, in the order of its depth along the normal: where it lies
    /// and where the depths it is the nearest slice for end.
    private struct Slice {
        let depth: Double
        /// The depth from which the next slice is the nearer one.
        let nextFrom: Double
        /// What the slice's own origin adds to the column and the row index a
        /// point has from the first slice's origin.
        let columnShift: Double
        let rowShift: Double
        /// The index of the slice's first voxel in the volume.
        let firstVoxel: Int
    }

    private let slicesByDepth: [Slice]
    /// The depths, from the first slice's origin, the whole voxels cover:
    /// from `nearest`, included, to `farthest`, excluded.
    private let nearest: Double
    private let farthest: Double
    /// What rounding may move a point that lies on the centre of an outer
    /// voxel past it: in millimetres in depth, in pixels along a row or a
    /// column. Far below anything a picture shows.
    private static let centreTolerance = 1e-6
    /// A patient point less the first slice's origin, times these, is its
    /// column and its row index: the row and the column directions made dual
    /// to each other (they are themselves when perpendicular), over the spacing.
    private let toColumn: SIMD3<Double>
    private let toRow: SIMD3<Double>

    public var slices: Int { origins.count }

    /// Nil when the values do not make a volume: a direction null, not
    /// finite or along the other, a spacing not positive, no slice, or two
    /// slices at the same depth. `sliceThickness` bounds a volume of one
    /// slice; without it, the smaller pixel spacing does.
    public init?(columns: Int, rows: Int, orientation: [Double], origins: [SIMD3<Double>], columnSpacing: Double,
                 rowSpacing: Double, sliceThickness: Double? = nil) {
        guard columns > 0, rows > 0, !origins.isEmpty, origins.allSatisfy(MaskSamplingPlane.finite), orientation.count >= 6,
              orientation.prefix(6).allSatisfy(\.isFinite), columnSpacing.isFinite, rowSpacing.isFinite,
              columnSpacing > 0, rowSpacing > 0,
              let row = MaskSamplingPlane.unit(SIMD3(orientation[0], orientation[1], orientation[2])),
              let column = MaskSamplingPlane.unit(SIMD3(orientation[3], orientation[4], orientation[5])) else { return nil }
        let cross = SIMD3(row.y * column.z - row.z * column.y, row.z * column.x - row.x * column.z, row.x * column.y - row.y * column.x)
        // Directions within about 6 degrees of each other make no plane.
        guard let normal = MaskSamplingPlane.unit(cross), (cross * cross).sum() > 0.01 else { return nil }
        let cosine = (row * column).sum(), shear = 1 - cosine * cosine
        let toColumn = (row - column * cosine) / (shear * columnSpacing)
        let toRow = (column - row * cosine) / (shear * rowSpacing)

        let first = origins[0]
        let plane = columns * rows
        var sorted = origins.enumerated().map { index, origin -> Slice in
            let offset = origin - first
            return Slice(depth: (offset * normal).sum(), nextFrom: .infinity, columnShift: (offset * toColumn).sum(),
                         rowShift: (offset * toRow).sum(), firstVoxel: index * plane)
        }
        sorted.sort { $0.depth < $1.depth }
        for index in sorted.indices.dropLast() {
            let here = sorted[index], next = sorted[index + 1]
            // Two images at one place are not slices of one volume.
            guard next.depth - here.depth > 1e-6 else { return nil }
            sorted[index] = Slice(depth: here.depth, nextFrom: (here.depth + next.depth) / 2, columnShift: here.columnShift,
                                  rowShift: here.rowShift, firstVoxel: here.firstVoxel)
        }
        if sorted.count == 1 {
            let thickness = sliceThickness.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? min(columnSpacing, rowSpacing)
            nearest = sorted[0].depth - thickness / 2
            farthest = sorted[0].depth + thickness / 2
        } else {
            nearest = sorted[0].depth - (sorted[1].depth - sorted[0].depth) / 2
            let last = sorted.count - 1
            farthest = sorted[last].depth + (sorted[last].depth - sorted[last - 1].depth) / 2
        }
        self.columns = columns
        self.rows = rows
        rowDirection = row
        columnDirection = column
        self.normal = normal
        self.columnSpacing = columnSpacing
        self.rowSpacing = rowSpacing
        self.origins = origins
        slicesByDepth = sorted
        self.toColumn = toColumn
        self.toRow = toRow
    }

    /// The grid of a placement that knows its pixel spacing, for a volume of
    /// `columns` by `rows` by one slice a placed origin.
    public init?(columns: Int, rows: Int, placement: MaskPlacement) {
        guard let columnSpacing = placement.columnSpacing, let rowSpacing = placement.rowSpacing else { return nil }
        self.init(columns: columns, rows: rows, orientation: placement.orientation, origins: placement.origins,
                  columnSpacing: columnSpacing, rowSpacing: rowSpacing, sliceThickness: placement.sliceThickness)
    }

    /// The labels of `volume`, which lies on this grid, at the centre of each
    /// pixel of `plane`: `plane.width` by `plane.height` labels, row after
    /// row, of the volume's kind, 0 where the plane's picture shows no volume
    /// (`plane.extent`). Nil when the volume is not of this grid's size.
    public func sample(_ volume: MaskLabelVolume, on plane: MaskSamplingPlane) -> Data? {
        guard volume.columns == columns, volume.rows == rows, volume.slices == slices else { return nil }
        let bytesPerLabel = volume.bytesPerLabel
        var labels = Data(count: plane.width * plane.height * bytesPerLabel)
        // Depth, column and row are linear over the plane: their value at
        // pixel (0, 0) and what one pixel right and one pixel down add.
        let start = plane.origin - origins[0]
        let right = plane.rowDirection * plane.columnSpacing, down = plane.columnDirection * plane.rowSpacing
        func line(_ axis: SIMD3<Double>) -> Line { Line(start: (start * axis).sum(), right: (right * axis).sum(), down: (down * axis).sum()) }
        let lines = (depth: line(normal), column: line(toColumn), row: line(toRow))
        let bounds = self.bounds(plane.extent)
        volume.storage.data.withUnsafeBytes { source in
            labels.withUnsafeMutableBytes { target in
                if bytesPerLabel == 1 {
                    walk(UInt8.self, lines: lines, bounds: bounds, width: plane.width, height: plane.height, source: source,
                         target: target)
                } else {
                    walk(UInt16.self, lines: lines, bounds: bounds, width: plane.width, height: plane.height, source: source,
                         target: target)
                }
            }
        }
        return labels
    }

    private struct Line {
        let start: Double, right: Double, down: Double
    }

    /// Where a picture of `extent` shows the volume: the depths from the
    /// first slice's origin, and the column and the row index half a voxel
    /// on (so that rounding down gives the nearest voxel), each from its
    /// lower bound, included, to its upper bound, excluded.
    private struct Bounds {
        let depth: ClosedOpen, column: ClosedOpen, row: ClosedOpen
    }

    private struct ClosedOpen {
        let from: Double, to: Double
    }

    private func bounds(_ extent: MaskVolumeExtent) -> Bounds {
        switch extent {
        case .wholeVoxels:
            return Bounds(depth: ClosedOpen(from: nearest, to: farthest), column: ClosedOpen(from: 0, to: Double(columns)),
                          row: ClosedOpen(from: 0, to: Double(rows)))
        case .voxelCentres:
            let tolerance = Self.centreTolerance
            let first = slicesByDepth[0].depth, last = slicesByDepth[slicesByDepth.count - 1].depth
            return Bounds(depth: ClosedOpen(from: first - tolerance, to: last + tolerance),
                          column: ClosedOpen(from: 0.5 - tolerance, to: Double(columns) - 0.5 + tolerance),
                          row: ClosedOpen(from: 0.5 - tolerance, to: Double(rows) - 0.5 + tolerance))
        }
    }

    /// The nearest slice of each pixel is found by walking from that of the
    /// pixel before: along a line of the plane the depth changes evenly, so
    /// the walk is a step or none, whatever the spacing of the slices.
    private func walk<Label: FixedWidthInteger>(_: Label.Type, lines: (depth: Line, column: Line, row: Line), bounds: Bounds,
                                                width: Int, height: Int, source: UnsafeRawBufferPointer,
                                                target: UnsafeMutableRawBufferPointer) {
        let size = MemoryLayout<Label>.size
        let stride = self.columns
        let from = bounds.depth.from, to = bounds.depth.to
        let columnFrom = bounds.column.from, columnTo = bounds.column.to, rowFrom = bounds.row.from, rowTo = bounds.row.to
        slicesByDepth.withUnsafeBufferPointer { slices in
            let last = slices.count - 1
            var current = 0
            for y in 0..<height {
                let down = Double(y)
                let depth = lines.depth.start + down * lines.depth.down
                // Half a voxel on, so that rounding down gives the nearest.
                let column = lines.column.start + down * lines.column.down + 0.5
                let row = lines.row.start + down * lines.row.down + 0.5
                let lineStart = y * width
                for x in 0..<width {
                    let across = Double(x)
                    let d = depth + across * lines.depth.right
                    // Also false for a depth that is not a number.
                    guard d >= from, d < to else { continue }
                    while current < last, d >= slices[current].nextFrom { current += 1 }
                    while current > 0, d < slices[current - 1].nextFrom { current -= 1 }
                    let slice = slices[current]
                    let u = column + across * lines.column.right - slice.columnShift
                    let v = row + across * lines.row.right - slice.rowShift
                    // Both lower bounds are at least 0, so truncating rounds down.
                    guard u >= columnFrom, u < columnTo, v >= rowFrom, v < rowTo else { continue }
                    let voxel = slice.firstVoxel + Int(v) * stride + Int(u)
                    let label = source.loadUnaligned(fromByteOffset: voxel * size, as: Label.self)
                    if label != 0 { target.storeBytes(of: label, toByteOffset: (lineStart + x) * size, as: Label.self) }
                }
            }
        }
    }
}

/// Where a regular grid puts its voxels in the patient's millimetres: voxel
/// (column, row, slice) has its centre at
/// `origin + column * columnStep + row * rowStep + slice * sliceStep`.
public struct MaskVolumeAffine: Sendable, Equatable {
    public let origin: SIMD3<Double>
    public let columnStep: SIMD3<Double>
    public let rowStep: SIMD3<Double>
    public let sliceStep: SIMD3<Double>
}

extension MaskVolumeGrid {
    /// The grid as one affine, for a picture that takes a volume so: a ray
    /// caster samples the labels where its rays go, not plane by plane. The
    /// step between two slices is the mean one, from the first slice to the
    /// last, so a tilted gantry keeps its shear. Nil when the slices are not
    /// evenly stacked in the volume's order: one lies half a step or more
    /// from its regular place, where the affine would name another slice.
    public var affine: MaskVolumeAffine? {
        let first = origins[0]
        var step = normal * (farthest - nearest)
        if origins.count > 1 {
            step = (origins[origins.count - 1] - first) / Double(origins.count - 1)
            let half = (step * step).sum().squareRoot() / 2
            for (index, origin) in origins.enumerated() {
                let off = origin - (first + step * Double(index))
                guard (off * off).sum().squareRoot() < half else { return nil }
            }
        }
        return MaskVolumeAffine(origin: first, columnStep: rowDirection * columnSpacing, rowStep: columnDirection * rowSpacing,
                                sliceStep: step)
    }
}

/// The planes of layers sampled lately, so that a picture drawn again on the
/// same plane, and over the same voxels, does not sample them again: a
/// reformatted view samples once each time its plane moves, and once each
/// time the voxels of a layer change. A change of the labels' colours,
/// visibility or opacity changes the palette, not the planes. The planes
/// used least lately go first, past `capacity`.
public struct MaskSampledPlanes: Sendable {
    private struct Key: Hashable {
        let layer: UUID
        let voxelRevision: Int
        let plane: MaskSamplingPlane
    }

    private struct Entry {
        let key: Key
        let labels: Data
        let planeKey: String
    }

    /// Three planes of a reformatting window, each under the most layers a viewer holds.
    public static let defaultCapacity = 3 * MaskLayerStore.maximumLayers

    public let capacity: Int
    /// Most lately used last.
    private var entries: [Entry] = []
    /// How many planes were sampled, rather than found: for the tests and the probes.
    public private(set) var samplings = 0

    public init(capacity: Int = MaskSampledPlanes.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { entries.count }

    public mutating func removeAll() { entries.removeAll() }

    /// The labels of `layer` on `plane` with its palette, sampled now or
    /// earlier; nil when the layer does not know where it lies, or its
    /// volume is not of its grid.
    public mutating func plane(of layer: MaskLayer, on plane: MaskSamplingPlane) -> MaskPlane? {
        guard let grid = layer.grid else { return nil }
        let key = Key(layer: layer.id, voxelRevision: layer.voxelRevision, plane: plane)
        let entry: Entry
        if let index = entries.firstIndex(where: { $0.key == key }) {
            entry = entries.remove(at: index)
        } else {
            guard let labels = grid.sample(layer.volume, on: plane) else { return nil }
            samplings += 1
            entry = Entry(key: key, labels: labels, planeKey: "\(layer.id.uuidString)/\(layer.voxelRevision)/@\(plane.text)")
            if entries.count >= capacity { entries.removeFirst(entries.count - capacity + 1) }
        }
        entries.append(entry)
        return MaskPlane(labels: entry.labels, bytesPerLabel: layer.volume.bytesPerLabel, columns: plane.width, rows: plane.height,
                         palette: layer.palette, planeKey: entry.planeKey, paletteKey: layer.paletteKey)
    }
}
