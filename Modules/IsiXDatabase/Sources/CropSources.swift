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

/// The files a crop of the series shown in a 2D viewer is cut from.
public enum CropSources {
    /// Each file once, in the order the images name them: the images of a
    /// multiframe file are its frames, and its crop has them all. An image
    /// without a file stays one of its own, to be counted as a failure.
    public static func files(_ paths: [String?]) -> [String?] {
        var seen = Set<String>()
        return paths.filter { path in path.map { seen.insert($0).inserted } ?? true }
    }

    /// Why the images shown cannot be cropped in their files: the rectangle is
    /// drawn on pixels the files do not have in that place.
    public enum Refusal: Equatable, Sendable {
        /// The slices were made from those of the files: another plane, a
        /// flip or a rotation of the data, a resampling.
        case postprocessed
        /// The slices were moved in their plane by the gantry tilt correction.
        case gantryTiltCorrected

        public var reason: String {
            switch self {
            case .postprocessed:
                return NSLocalizedString("This dataset has been post processed (reslicing, flip, rotation, resampling, ...): the images shown are not those of its files, which a crop is cut from. Open the original series again to export a crop of it.",
                                         comment: "Export Cropped Series: why the series shown is refused")
            case .gantryTiltCorrected:
                return NSLocalizedString("The gantry tilt of these images was corrected: they are not placed as in their files, which a crop is cut from. Open the original series again to export a crop of it.",
                                         comment: "Export Cropped Series: why the series shown is refused")
            }
        }
    }

    /// Nil when each image shown is that of its file, in whatever order.
    /// `images` has the image of the database each slice shown is given for,
    /// with its frames: slices that are more than the frames of their image
    /// were made of it, even in a viewer not marked as post-processed.
    public static func refusal(images: [(id: ObjectIdentifier, frames: Int)], postprocessed: Bool, gantryTiltCorrected: Bool) -> Refusal? {
        if postprocessed { return .postprocessed }
        if gantryTiltCorrected { return .gantryTiltCorrected }
        var slices: [ObjectIdentifier: Int] = [:]
        for image in images {
            slices[image.id, default: 0] += 1
            if slices[image.id, default: 0] > max(image.frames, 1) { return .postprocessed }
        }
        return nil
    }
}
