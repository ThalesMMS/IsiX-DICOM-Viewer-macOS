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
