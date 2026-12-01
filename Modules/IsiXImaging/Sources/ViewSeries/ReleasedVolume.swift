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

/// The volume a series' slices were read into, as a viewer notes it on each
/// slice when it lets the volume go.
///
/// A slice of a series points into the series' volume and does not keep it:
/// the viewer does. A view or a window may still hold the slice when the
/// viewer closes, and its pixels are then memory that was given back. The
/// note does not keep the volume either. It tells, later, whether the volume
/// still exists (another owner may hold it: a window opened from the viewer,
/// a load still decoding) and where it was, so that a slice since given
/// pixels elsewhere is not taken for one of it.
public final class ReleasedVolume {
    private weak var volume: AnyObject?
    private let start: UInt
    private let length: Int

    /// `volume` owns `length` bytes at `bytes`.
    public init(volume: AnyObject, bytes: UnsafeRawPointer, length: Int) {
        self.volume = volume
        self.start = UInt(bitPattern: bytes)
        self.length = max(length, 0)
    }

    /// Whether `pixels` is memory of the volume and the volume is gone.
    public func hasFreed(_ pixels: UnsafeRawPointer?) -> Bool {
        guard volume == nil, let pixels else { return false }
        let address = UInt(bitPattern: pixels)
        return address >= start && address - start < UInt(length)
    }
}
