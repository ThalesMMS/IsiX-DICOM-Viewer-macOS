//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Whether the review of a mask layer can go on in its viewer. The review works
/// on a private copy, so what only takes its source out of sight must not cost
/// the corrections; a source that is no longer the one reviewed ends it.
public enum AnatomyReviewStanding: Sendable, Equatable {
    public enum End: Sendable, Equatable { case viewerClosed, sourceChanged }

    case current
    /// The viewer shows another phase. The review waits for its own.
    case suspended
    case ended(End)

    /// - Parameters:
    ///   - source: the layer under review, as it was when the review began.
    ///   - context: its map of segments or levels, as it was then.
    ///   - shownPhase: the phase the viewer shows; nil once the viewer closed.
    ///   - liveSource: the layer as the viewer has it now.
    ///   - liveContext: the map as the viewer has it now.
    ///   - isLaid: whether the images shown are those the layer lies on.
    public init(source: MaskLayer, context: MaskLayer?, shownPhase: Int?,
                liveSource: MaskLayer?, liveContext: MaskLayer?, isLaid: Bool) {
        guard let shownPhase else { self = .ended(.viewerClosed); return }
        guard Self.same(source, liveSource), context.map({ Self.same($0, liveContext) }) ?? true else {
            self = .ended(.sourceChanged)
            return
        }
        if shownPhase != source.key.phase { self = .suspended } else { self = isLaid ? .current : .ended(.sourceChanged) }
    }

    /// Colours, visibility and opacity may change during a review; the voxels,
    /// the place and the meaning of the labels may not.
    private static func same(_ reviewed: MaskLayer, _ live: MaskLayer?) -> Bool {
        guard let live else { return false }
        return live.key == reviewed.key && live.voxelRevision == reviewed.voxelRevision && live.placement == reviewed.placement &&
            live.labels.elementsEqual(reviewed.labels) {
                $0.value == $1.value && $0.name == $1.name && $0.type == $1.type && $0.category == $1.category
            }
    }
}
