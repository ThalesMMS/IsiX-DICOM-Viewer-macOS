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
import IsiXSegmentation

/// The bone removal of the volume rendering window, on the slices the window
/// holds. The 2D viewer it was opened from can show another plane or series
/// since, and is not asked for anything: neither its volume nor its ROIs.
@MainActor enum VRBoneRemoval {
    /// One time of the volume and what a click removes from its slices.
    private struct Phase {
        let index: Int
        let images: [DCMPix]
        let slices: [CTBoneRemoval.Slice]
    }

    /// Sets to air, in every time of the window's volume, what is connected to
    /// the voxel `seed` by values of `range`, with its margins. False when no
    /// time has anything there: the volume, and the undo copy of the last cut,
    /// stay as they are. Every time is grown before the first voxel is
    /// written, so that a failure leaves none of them changed.
    static func remove(from controller: VRController, seed: SIMD3<Int>, range: ClosedRange<Float>, sender: VRView) throws -> Bool {
        let phases = try (0..<Int(controller.maxMovieIndex)).map { index in
            try autoreleasepool { try grow(index, of: controller, seed: seed, range: range) }
        }
        let changed = phases.filter { !$0.slices.isEmpty }
        guard !changed.isEmpty else { return false }

        controller.prepareUndo()
        for phase in changed {
            for slice in phase.slices {
                let image = phase.images[slice.index]
                slice.write(to: UnsafeMutableBufferPointer(start: image.fImage, count: image.pwidth * image.pheight), removing: true)
                image.pixelsWereEdited()
                image.computePixMinPixMax()
                image.kill8bitsImage()
            }
            for image in phase.images {
                image.minValueOfSeries = 0
                image.maxValueOfSeries = 0
            }
        }
        // The windows on the volume read it when told: every time is written by then.
        for phase in changed {
            postViewerNotification(.OsirixUpdateVolumeData, controller.pixLists[phase.index], ["sender": sender])
        }
        return true
    }

    /// What the click removes from the time `index`; nothing is written.
    private static func grow(_ index: Int, of controller: VRController, seed: SIMD3<Int>, range: ClosedRange<Float>) throws -> Phase {
        guard let images = controller.pixLists[index] as? [DCMPix], images.indices.contains(seed.z), let first = images[0].fImage else {
            throw CTBoneRemoval.Failure.invalidPlane
        }
        // The slices of a volume follow each other in one buffer, which the filter reads where it is.
        let width = images[0].pwidth, height = images[0].pheight, size = width * height
        guard (0..<width).contains(seed.x), (0..<height).contains(seed.y), images.enumerated().allSatisfy({ index, image in
            !image.isRGB && image.pwidth == width && image.pheight == height && image.fImage == first + index * size
        }) else { throw CTBoneRemoval.Failure.invalidPlane }
        let voxels = UnsafeBufferPointer(start: first, count: size * images.count)
        return Phase(index: index, images: images,
                     slices: try ViewerBoneRemoval.grow(voxels, geometry: ViewerBoneRemoval.geometry(of: images[0], count: images.count),
                                                        seed: seed, threshold: range))
    }
}
