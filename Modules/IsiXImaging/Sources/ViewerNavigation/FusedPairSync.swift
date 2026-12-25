//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// How the two series of a fusion keep together. The layer drawn over an image
/// is the slice the fused series shows, so the pair goes by the position of its
/// planes whatever the Sync menu says and whichever window is in front, and the
/// layer is drawn only while the slice shown is where the image is. The Sync
/// menu is for the windows that are not fused.
public enum FusedPairSync {

    /// The view of the pair that hears the other: the one drawn over it, or
    /// the one it is drawn over.
    public enum Receiver: Sendable {
        case overlay, base
    }

    /// Whether the two follow each other: their positions are of one patient
    /// space (`sameWorld`: one study and frame of reference), the user
    /// registered them or locked both where he aligned them, or he agreed to
    /// fuse them by position as they are. Otherwise the fused series would
    /// stay on some other place of the patient, and is not drawn.
    public static func follows(sameWorld: Bool, registered: Bool, lockedByHand: Bool, acceptedByPosition: Bool) -> Bool {
        sameWorld || registered || lockedByHand || acceptedByPosition
    }

    /// The mode a view follows another in: the menu's, or by location for a
    /// pair whose planes can be compared (`placedByPosition`: two volumes in
    /// parallel planes that are not locked by hand).
    public static func mode(_ selected: Int16, placedByPosition: Bool) -> Int16 {
        placedByPosition ? SliceSynchronizer.Mode.location : selected
    }

    /// Whether the receiver moves to the slice found. A view follows the
    /// window in front, or one that plays; the series fused over another
    /// follows it always. The series under it follows a fused one behind
    /// only when that one was scrolled (`senderMoved`): told of no more than
    /// where the other stands, it keeps the slice its own window works on.
    public static func movesReceiver(_ receiver: Receiver?, senderInFront: Bool, receiverInFront: Bool,
                                     senderPlays: Bool, senderMoved: Bool) -> Bool {
        if senderPlays || (senderInFront && !receiverInFront) { return true }
        switch receiver {
        case .overlay: return true
        case .base: return senderMoved
        case nil: return false
        }
    }

    /// Whether a series that heard a message takes the one fused over it to its
    /// own place: when the message moved it. One series can be drawn over two,
    /// and shows one slice: the one scrolled places it (`senderPlacesOverlay`),
    /// and the other, told of that, does not call it back.
    public static func takesOverlayAlong(baseMoved: Bool, senderPlacesOverlay: Bool) -> Bool {
        baseMoved && !senderPlacesOverlay
    }

    /// Whether a fused series goes back to a series it is drawn over after the
    /// message of a window it is not fused with. Drawn over several (`bases`)
    /// and not moved, it is still with the one that placed it last.
    public static func returnsToBase(moved: Bool, bases: Int) -> Bool {
        moved || bases == 1
    }

    /// The distance from the plane at `place` to a series that shows the images
    /// from `near` to `far`, one image or a thick slab: none within the slab.
    /// Near an end of its series the image shown is not in the middle of the
    /// slab, which is where a series that follows it goes.
    public static func distance(from place: Float, toSlabFrom near: Float, to far: Float) -> Float {
        max(min(near, far) - place, place - max(near, far), 0)
    }

    /// Whether the layer is drawn: the planes the two show are `distance`
    /// apart, no more than two intervals of the fused series.
    public static func drawsLayer(distance: Float, sliceInterval: Float) -> Bool {
        !SliceSynchronizer.locationIsImpossible(distance: distance, sliceInterval: sliceInterval)
    }
}
