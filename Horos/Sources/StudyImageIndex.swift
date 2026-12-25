//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// The images of a study by SOP instance UID, and by UID and frame.
///
/// The image a ROI SR belongs to was looked for by filtering every image of
/// the study with a predicate, once per SR: for a study with ROIs on most of
/// its slices, as many passes over the study as it has such slices. Measured
/// in the application (Debug, Apple Silicon) on a study of 1002 images with a
/// ROI on each of 461 slices: 645 ms of filtering alone, against 45 ms for
/// the whole list - reading the 461 SRs included - with one pass.
///
/// A lookup answers the first image, in the order the images were given, whose
/// `sopInstanceUID` is the one asked for and whose `frameID` is the frame. The
/// frames of a multiframe file share one UID and a study's images come in no
/// order, so frame 0 is looked for as such too; an image of a single frame may
/// have no `frameID`, and frame 0 then finds the first image with the UID. A
/// nil UID finds images that have none.
struct StudyImageIndex {
    private struct Key: Hashable {
        let uid: NSString?
        let frame: NSNumber?
    }

    private var first: [Key: AnyObject] = [:]

    /// Reads `sopInstanceUID` and `frameID` of each image once, by key-value
    /// coding, as the predicate did.
    init(images: NSArray?) {
        guard let images else { return }
        first.reserveCapacity(images.count)
        for case let image as AnyObject in images {
            let uid = image.value(forKey: "sopInstanceUID") as? NSString
            let whole = Key(uid: uid, frame: nil)
            if first[whole] == nil { first[whole] = image }
            if let frame = image.value(forKey: "frameID") as? NSNumber {
                let framed = Key(uid: uid, frame: frame)
                if first[framed] == nil { first[framed] = image }
            }
        }
    }

    /// The image with this UID and frame; for frame 0 with no image of its own,
    /// the first with the UID.
    func image(sopInstanceUID uid: String?, frame: Int32) -> AnyObject? {
        let uid = uid as NSString?
        if let image = first[Key(uid: uid, frame: NSNumber(value: frame))] { return image }
        return frame == 0 ? first[Key(uid: uid, frame: nil)] : nil
    }
}
