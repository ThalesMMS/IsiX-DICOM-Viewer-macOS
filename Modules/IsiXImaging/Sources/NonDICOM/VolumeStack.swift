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

/// The volumes of a NIfTI or Analyze file, one after the other, as the frames
/// of one series: the slices of the first volume, then those of the second.
/// The 4D player finds the volumes by the slice locations, which start again
/// with each of them.
public struct VolumeStack: Equatable, Sendable {
    /// The slices of a volume and the volumes, at least one of each. Both come
    /// from 16-bit fields, so that their product fits the 32 bits in which the
    /// database keeps a number of frames.
    public let slices: Int
    public let volumes: Int
    /// The values kept for each voxel along the dimensions past the fourth (a
    /// vector, a tensor): the frames show the first one.
    public let components: Int

    /// `dim` is that of the header: how many dimensions are in use, then the
    /// size of each. One out of use, or whose size is not positive, counts as 1.
    public init(dimensions dim: [Int16]) {
        func size(_ axis: Int) -> Int {
            axis < dim.count && axis <= Int(dim[0]) && dim[axis] > 0 ? Int(dim[axis]) : 1
        }
        slices = size(3)
        volumes = size(4)
        components = size(5) * size(6) * size(7)
    }

    public var frames: Int { slices * volumes }

    /// The slice of its volume that `frame` shows.
    public func slice(ofFrame frame: Int) -> Int { frame % slices }

    /// The slice location of every frame, the same in each volume. `location`
    /// places a slice in the patient, when the file does; where the locations
    /// it gives do not advance, as in a plane no axis of which dominates, and
    /// without them, the slices are `interval` apart, or one when that is no
    /// distance: slices in one place would be taken for as many volumes.
    public func sliceLocations(interval: Double, _ location: (Int) -> Double? = { _ in nil }) -> [Float] {
        var locations = (0..<slices).compactMap { location($0).map { Float($0) } }
        let advances = locations.count == slices && locations.allSatisfy(\.isFinite)
            && zip(locations, locations.dropFirst()).allSatisfy { $0 != $1 }
        if !advances {
            let step = interval.isFinite && Float(interval) != 0 ? interval : 1
            locations = (0..<slices).map { Float(Double($0) * step) }
        }
        return (0..<volumes).flatMap { _ in locations }
    }
}
