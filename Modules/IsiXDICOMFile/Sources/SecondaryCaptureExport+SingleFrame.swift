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

/// One image written over a file that held many frames.
extension SecondaryCaptureExport {

    static let mrImageStorage = "1.2.840.10008.5.1.4.1.1.4"

    /// The single-frame class of each enhanced class whose images the viewer
    /// shows as CT, MR or PET, and of the same class converted from
    /// single-frame originals.
    static let singleFrameStorages: [String: String] = [
        "1.2.840.10008.5.1.4.1.1.2.1": "1.2.840.10008.5.1.4.1.1.2", // Enhanced CT
        "1.2.840.10008.5.1.4.1.1.2.2": "1.2.840.10008.5.1.4.1.1.2", // Legacy Converted Enhanced CT
        "1.2.840.10008.5.1.4.1.1.4.1": mrImageStorage, // Enhanced MR
        "1.2.840.10008.5.1.4.1.1.4.4": mrImageStorage, // Legacy Converted Enhanced MR
        "1.2.840.10008.5.1.4.1.1.130": "1.2.840.10008.5.1.4.1.1.128", // Enhanced PET
        "1.2.840.10008.5.1.4.1.1.128.1": "1.2.840.10008.5.1.4.1.1.128", // Legacy Converted Enhanced PET
    ]

    /// The class of an image that keeps the modality of `source`, when it
    /// cannot be the source's own. An enhanced object says where its frames
    /// lie, how large their pixels are and what their values mean in its
    /// functional groups, which an export does not have: it writes one image,
    /// with all of these in the dataset itself. Left with the enhanced class,
    /// a reader that looks for them where that class puts them found none:
    /// every slice at the origin, 1 mm pixels and no rescale. The single-frame
    /// class of the modality has them where the export writes them.
    public static func singleFrameStorage(of source: Source) -> String? {
        storage(of: source).flatMap { singleFrameStorages[$0] }
    }

    private static func storage(of source: Source) -> String? {
        source.sopClassUID?.trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
    }

    /// Whether the source is a Parametric Map, a multiframe object whose
    /// modality has no single-frame class of it: an image over it is a
    /// secondary capture, whatever its samples.
    static func isParametricMap(_ source: Source) -> Bool { storage(of: source) == "1.2.840.10008.5.1.4.1.1.30" }

    /// An attribute of the dataset of a single-frame class that an enhanced
    /// one states in its functional groups instead.
    public struct FrameAttribute: Equatable, Sendable {
        /// The attribute in the dataset.
        public let tag: UInt32
        /// The sequence of the functional groups, and the attribute in it.
        public let sequence: UInt32
        public let frameTag: UInt32
    }

    /// What goes from the functional groups of `source` to the dataset, before
    /// they are removed: of an MR image, the times and the angle of its
    /// acquisition. Position, orientation, spacing, thickness and rescale are
    /// the image's own, which the export writes from it.
    public static func frameAttributes(of source: Source) -> [FrameAttribute] {
        guard singleFrameStorage(of: source) == mrImageStorage else { return [] }
        return [
            FrameAttribute(tag: 0x0018_0080, sequence: 0x0018_9112, frameTag: 0x0018_0080), // Repetition Time
            FrameAttribute(tag: 0x0018_1314, sequence: 0x0018_9112, frameTag: 0x0018_1314), // Flip Angle
            FrameAttribute(tag: 0x0018_0081, sequence: 0x0018_9114, frameTag: 0x0018_9082), // Effective Echo Time
        ]
    }

    /// The edits that make an image that keeps the modality of its source an
    /// instance of its single-frame class.
    static func singleFrameEdits(over source: Source) -> [Edit] {
        guard let storage = singleFrameStorage(of: source) else { return [] }
        return [.putMeta(0x0002_0002, storage), .put(0x0008_0016, storage)]
            + frameAttributes(of: source).compactMap { attribute in
                source.frameValues[attribute.tag].map { .put(attribute.tag, $0) }
            }
    }

    /// How a nuclear medicine source tells its frames apart, by detector,
    /// energy window, phase, rotation and slice, and where its detectors stand.
    /// None of it holds on one image. The place of the detector is that of the
    /// first frame of a reconstruction, and a reader takes it over the
    /// position and the orientation of the image: with it, every slice and
    /// every plane reformatted from the volume came back at the same point, as
    /// an axial image. It is read before it goes, since the source places its
    /// images by it (`placement(has:)`).
    public static let nuclearFrames: [UInt32] = [
        0x0054_0022, // Detector Information Sequence
        0x0054_0010, // Energy Window Vector
        0x0054_0020, // Detector Vector
        0x0054_0030, // Phase Vector
        0x0054_0050, // Rotation Vector
        0x0054_0060, // R-R Interval Vector
        0x0054_0070, // Time Slot Vector
        0x0054_0080, // Slice Vector
        0x0054_0090, // Angular View Vector
        0x0054_0100, // Time Slice Vector
    ]
}
