//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Where each image of a series is in the one buffer that holds them all, as
/// the loader lays it out: one right after the other, each taking the area of
/// its own matrix, which images of one series may not share (localizers, screen
/// captures, a CT with its localizer).
public struct SliceStorage: Sendable, Equatable {
    /// The bytes before each image.
    public let offsets: [Int]
    /// The bytes each image takes.
    public let sizes: [Int]
    /// The bytes of the buffer: all the images and nothing else.
    public let length: Int

    /// The storage of images of `matrices`, of four bytes a pixel (a float or an ARGB value).
    public init(matrices: [(width: Int, height: Int)]) {
        sizes = matrices.map { max($0.width, 0) * max($0.height, 0) * 4 }
        var offsets: [Int] = [], length = 0
        for size in sizes {
            offsets.append(length)
            length += size
        }
        (self.offsets, self.length) = (offsets, length)
    }
}
