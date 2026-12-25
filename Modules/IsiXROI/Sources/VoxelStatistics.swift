//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The statistics of the values of a region of a volume, gathered a chunk at
/// a time: the voxels of the region on one image, then on the next, so that
/// a volume of hundreds of images is never held as one list of values.
///
/// Each chunk is summed in `Double` and its squared deviations are taken from
/// its own mean; chunks are joined by the pairwise update of the count, the
/// sum and the sum of squared deviations (Chan, Golub and LeVeque), which
/// gives what one pass over all the values gives, within rounding, in any
/// order of the chunks. As `ROIPixelStatistics` for one image: the extremes
/// compare as `Float`s and are zero without voxels, and the deviation is the
/// sample deviation (n - 1), zero for one voxel and NaN when a value that is
/// not finite made the sums invalid.
public struct VoxelStatistics: Sendable, Equatable {
    /// The voxels gathered.
    public private(set) var count = 0
    /// The sum of their values.
    public private(set) var sum = 0.0
    /// The sum of the squared deviations of their values from `mean`.
    public private(set) var squaredDeviations = 0.0
    /// The volume they fill, in mm³: each chunk's count times the volume of
    /// its voxels.
    public private(set) var volumeMm3 = 0.0
    private var lowest = Float.greatestFiniteMagnitude
    private var highest = -Float.greatestFiniteMagnitude

    public init() {}

    public var mean: Double { count > 0 ? sum / Double(count) : 0 }

    public var minimum: Double { lowest == .greatestFiniteMagnitude ? 0 : Double(lowest) }

    public var maximum: Double { highest == -.greatestFiniteMagnitude ? 0 : Double(highest) }

    /// The sample standard deviation.
    public var standardDeviation: Double {
        count > 1 ? (squaredDeviations / Double(count - 1)).squareRoot() : (squaredDeviations.isFinite ? 0 : .nan)
    }

    /// The volume in cm³, which is millilitres.
    public var volumeCm3: Double { volumeMm3 / 1000 }

    /// Adds a chunk of voxel values, each voxel `voxelVolumeMm3` in volume.
    public mutating func add(_ values: UnsafeBufferPointer<Float>, voxelVolumeMm3: Double = 0) {
        guard let base = values.baseAddress, !values.isEmpty else { return }
        // The loops index the raw pointer: a buffer's checked subscript is a
        // call per voxel in a Debug build.
        let n = values.count
        var total = 0.0
        var low = lowest, high = highest
        var i = 0
        while i < n {
            let value = base[i]
            total += Double(value)
            if value < low { low = value }
            if high < value { high = value }
            i += 1
        }
        let chunkMean = total / Double(n)
        var squares = 0.0
        i = 0
        while i < n {
            let delta = Double(base[i]) - chunkMean
            squares = squares.addingProduct(delta, delta)
            i += 1
        }
        join(count: n, sum: total, squaredDeviations: squares)
        lowest = low
        highest = high
        volumeMm3 += Double(n) * voxelVolumeMm3
    }

    /// Adds voxels of the region that have no value: they fill it, and are
    /// not measured.
    mutating func addVoxelsWithoutValue(_ count: Int, voxelVolumeMm3: Double) {
        volumeMm3 += Double(count) * voxelVolumeMm3
    }

    /// Adds what `other` gathered.
    public mutating func merge(_ other: VoxelStatistics) {
        guard other.count > 0 else { return }
        join(count: other.count, sum: other.sum, squaredDeviations: other.squaredDeviations)
        if other.lowest < lowest { lowest = other.lowest }
        if highest < other.highest { highest = other.highest }
        volumeMm3 += other.volumeMm3
    }

    private mutating func join(count n: Int, sum chunkSum: Double, squaredDeviations chunkSquares: Double) {
        guard count > 0 else {
            count = n
            sum = chunkSum
            squaredDeviations = chunkSquares
            return
        }
        let total = count + n
        let delta = chunkSum / Double(n) - mean
        squaredDeviations += chunkSquares + delta * delta * (Double(count) * Double(n) / Double(total))
        sum += chunkSum
        count = total
    }
}

/// The pixels of one image inside any of several regions, each once: the
/// union of the ROIs of an image, measured as one region of a volume.
///
/// The regions come as DCMPix samples them: a value per pixel and its
/// location, the column then the row, as two `Float`s. A pixel met again, in
/// another ROI of the image, counts once, with the value it first came with.
public struct ROIPixelUnion {
    public let width: Int
    public let height: Int
    private var marked: [Bool]
    private var indices: [Int] = []
    private var values: [Float] = []

    public init(width: Int, height: Int) {
        self.width = max(width, 0)
        self.height = max(height, 0)
        marked = Array(repeating: false, count: self.width * self.height)
    }

    /// The pixels gathered since the union was last emptied.
    public var count: Int { values.count }

    /// Adds `count` samples with their locations; a pixel off the image, or
    /// already in the union, is left out.
    public mutating func add(values samples: UnsafePointer<Float>, locations: UnsafePointer<Float>, count: Int) {
        var i = 0
        while i < count {
            let x = locations[2 * i], y = locations[2 * i + 1]
            i += 1
            guard x >= 0, y >= 0, x < Float(width), y < Float(height) else { continue }
            let index = Int(y) * width + Int(x)
            guard !marked[index] else { continue }
            marked[index] = true
            indices.append(index)
            values.append(samples[i - 1])
        }
    }

    /// Adds the pixels of the union to `statistics`, each voxel
    /// `voxelVolumeMm3`, and empties the union for the next image. With
    /// `nanIsMissing`, a NaN is a pixel without a value: only its volume is added.
    public mutating func drain(into statistics: inout VoxelStatistics, voxelVolumeMm3: Double, nanIsMissing: Bool = false) {
        let measured = nanIsMissing ? values.filter { !$0.isNaN } : values
        measured.withUnsafeBufferPointer { statistics.add($0, voxelVolumeMm3: voxelVolumeMm3) }
        statistics.addVoxelsWithoutValue(values.count - measured.count, voxelVolumeMm3: voxelVolumeMm3)
        for index in indices { marked[index] = false }
        indices.removeAll(keepingCapacity: true)
        values.removeAll(keepingCapacity: true)
    }
}
