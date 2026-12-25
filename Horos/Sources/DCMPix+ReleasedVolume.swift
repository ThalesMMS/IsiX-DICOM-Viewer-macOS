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
import IsiXImaging
import ObjectiveC

private let releasedVolumeKey = IdentityToken()

extension DCMPix {
    /// Legacy callers can assign fImage without declaring the storage
    /// external. Establish ownership before a stack reversal changes it.
    /// Inspect only decoded slices so opening a series stays lazy.
    ///
    /// The size of a decoded slice is that of its place in the volume, and it
    /// is recorded as the most a file may write there. A slice made by post
    /// processing keeps the name of a source file, whose image can be larger:
    /// read again, it went past the place, and past the end of the volume.
    final func borrowPixelsIfContained(in volume: NSData?) {
        guard let volume else { return }
        horos_checking?.lock()
        defer { horos_checking?.unlock() }
        if horos_fImage != nil, horos_width > 0, horos_height > 0 {
            horos_savedWidthInDB = Int32(clamping: horos_width)
            horos_savedHeightInDB = Int32(clamping: horos_height)
        }
        guard horos_fExternalOwnedImage == nil,
              SharedPixelBuffer.borrowIfContained(horos_fImage, in: volume, shared: &horos_sharedPixels) else { return }
        horos_fExternalOwnedImage = horos_fImage
        horos_fVolImage = horos_fImage
    }

    /// Copying a slice shares its mutable samples. Create one owner only
    /// when a second image starts using a slice's own allocation.
    final func sharePixels(with copy: DCMPix) {
        horos_checking?.lock()
        defer { horos_checking?.unlock() }
        if horos_fExternalOwnedImage == nil, horos_sharedPixels == nil, let pixels = horos_fImage {
            horos_sharedPixels = SharedPixelBuffer(takingOwnershipOf: pixels)
        }
        copy.horos_sharedPixels = horos_sharedPixels
        copy.horos_fImage = horos_fImage
        copy.horos_fExternalOwnedImage = horos_fExternalOwnedImage
        copy.horos_fVolImage = horos_fExternalOwnedImage
    }

    /// Reverting decodes into the same external storage on the next load.
    /// Replacement and destruction release this slice's entire claim.
    final func releasePixels(keepingVolume: Bool = false) {
        if horos_fExternalOwnedImage == nil, horos_sharedPixels == nil { free(horos_fImage) }
        if !keepingVolume || horos_fExternalOwnedImage == nil { horos_sharedPixels = nil }
        horos_fImage = nil
    }

    /// The viewer lets `volume` go, and this image points into it: the image
    /// keeps the note that tells, when a view still draws it, whether the
    /// volume was freed since. An image with pixels of its own keeps none.
    func noteReleased(volume: NSData) {
        // An empty NSData has no bytes to point at.
        guard horos_fExternalOwnedImage != nil, volume.length > 0 else { return }
        objc_setAssociatedObject(self, releasedVolumeKey.key,
                                 ReleasedVolume(volume: volume, bytes: volume.bytes, length: volume.length),
                                 .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Whether the image's pixels are those of a volume its viewer released
    /// and that was freed. Reading them is reading memory given back; a view
    /// that outlives its series (a window still closing, the wait of a quit)
    /// shows the image as one that cannot be displayed.
    var readsReleasedVolume: Bool {
        guard let note = objc_getAssociatedObject(self, releasedVolumeKey.key) as? ReleasedVolume else { return false }
        return note.hasFreed(horos_fImage)
    }
}
