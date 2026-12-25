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

/// The lifetime of a malloc-backed image shared by its slice and copies.
/// Borrowed pointers into a viewer's volume stay under the viewer's ownership.
public final class SharedPixelBuffer {
    private var pixels: UnsafeMutablePointer<Float>?
    private var volume: NSData?

    public init(takingOwnershipOf pixels: UnsafeMutablePointer<Float>) {
        self.pixels = pixels
    }

    /// A caller taking over the last slice's storage will free it. While
    /// other slices use these bytes, keep their shared allocation alive.
    public static func relinquishIfUnique(_ owner: inout SharedPixelBuffer?) {
        guard isKnownUniquelyReferenced(&owner) else { return }
        owner?.pixels = nil
        owner = nil
    }

    /// A caller can redirect an image to a slice of a volume, then give
    /// both to the viewer. Only the volume may release that allocation.
    /// Any copies made between those two steps also borrow its storage.
    public static func borrowIfContained(_ pixels: UnsafeMutablePointer<Float>?,
                                         in volume: NSData, shared owner: inout SharedPixelBuffer?) -> Bool {
        guard let pixels, volume.length > 0 else { return false }
        let address = UInt(bitPattern: pixels), start = UInt(bitPattern: volume.bytes)
        guard address >= start, address - start < UInt(volume.length) else { return false }
        if owner?.pixels == pixels {
            owner?.volume = volume
            owner?.pixels = nil
            owner = nil
        }
        return true
    }

    deinit { free(pixels) }
}
