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

extension SecondaryCaptureExport {

    /// Image Type (0008,0008) of an export that is not its source image in
    /// place, or nil for one that is, which keeps the source's. A picture of
    /// the screen, an image mirrored, turned or resampled, a thick slab, a
    /// fusion and a plane reformatted from the volume are all made from the
    /// pixels of other images, after the examination: DERIVED and SECONDARY.
    /// Left as the source's, they told a reader that sorts, filters or hangs
    /// by this attribute that they were acquired as the source was.
    ///
    /// The values after the second are the source's, as they were: the
    /// viewer itself reads the third to tell the images of a series apart.
    /// When two viewers follow each other, the one that follows prefers,
    /// among its slices at one position, those whose whole Image Type is the
    /// other's; the images of one export share theirs, so an export opened
    /// beside its source follows it as before.
    static func derivedImageType(_ image: Image, secondaryCapture: Bool, source: Source) -> String? {
        guard secondaryCapture || !isInPlace(of: source, image) else { return nil }
        var values = (source.imageType ?? "").components(separatedBy: "\\")
            .map { $0.trimmingCharacters(in: .whitespaces) }.dropFirst(2)
        while values.last?.isEmpty == true { values.removeLast() }
        return (["DERIVED", "SECONDARY"] + values).joined(separator: "\\")
    }

    /// What the source says of the slice it is and of how that slice was
    /// reconstructed, outside what every export writes anew: the distance to
    /// the next slice, the tilt of the gantry its plane was acquired with and
    /// the diameter of its reconstruction. On a plane of its own (a plane
    /// reformatted from the volume, an image turned by an angle that is not a
    /// whole number of quarter turns, several views side by side) none of
    /// them describes the image written, whose position and orientation say
    /// where it lies.
    public static let sourceSliceGeometry: [UInt32] = [
        0x0018_0088, // Spacing Between Slices
        0x0018_1120, // Gantry/Detector Tilt
        0x0018_1100, // Reconstruction Diameter
    ]
}
