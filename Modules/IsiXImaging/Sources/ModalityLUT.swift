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

/// The table an object carries as its modality transformation in place of a
/// rescale slope and intercept (Modality LUT Sequence, PS 3.3 C.11.1): what
/// turns its stored values into the ones its window, its VOI LUT and the
/// measurements are in. Some computed radiographs and digitized films have it.
public struct ModalityLUT: Equatable, Sendable {
    /// The first stored value the table maps; the ones below it take its first entry.
    public let firstMapped: Int
    /// The outputs, which are unsigned whatever the stored values are.
    public let entries: [UInt32]
    /// The unit of the outputs, or an empty text when they have none.
    public let unit: String

    public init(firstMapped: Int, entries: [UInt32], unit: String) {
        self.firstMapped = firstMapped
        self.entries = entries
        self.unit = unit
    }

    /// The X-ray angiography and radiofluoroscopy classes, biplane and
    /// enhanced included, start with this.
    private static let xRayClasses = "1.2.840.10008.5.1.4.1.1.12."

    /// The item of the table `dataset` is to be shown through, or nil.
    ///
    /// An object has a table or a rescale, never both; one that states both is
    /// read by its rescale, unless that says nothing (`slope` 1, `offset` 0).
    ///
    /// In an angiogram or a fluoroscopy whose Pixel Intensity Relationship is
    /// LOG or DISP the table is there to take the values back to the intensity
    /// of the beam (PS 3.3 C.8.7.1.1.2), and not to show them: the values are
    /// already in the space they are looked at and subtracted in, and a
    /// presentation state for them has no table either (PS 3.4 N.2.1.2).
    public static func item(of dataset: DICOMAttributeSource, sopClassUID: String?, slope: Float, offset: Float) -> DICOMAttributeSource? {
        guard slope == 1, offset == 0, case .items(let items) = dataset.sequence(named: "ModalityLUTSequence"),
              let item = items.first else { return nil }
        if sopClassUID?.trimmingCharacters(in: .whitespaces).hasPrefix(xRayClasses) == true {
            let relationship = AttributeValueCoercion.stringValue(dataset, "PixelIntensityRelationship", file: nil)
            if ["LOG", "DISP"].contains(relationship?.trimmingCharacters(in: .whitespaces) ?? "") { return nil }
        }
        return item
    }

    /// The unit the item of a table names (Modality LUT Type): none when it
    /// says it is unspecified, or says nothing.
    public static func unit(of item: DICOMAttributeSource) -> String {
        PixelValueUnit.settled(stated: AttributeValueCoercion.stringValue(item, "ModalityLUTType", file: nil), of: .init())
    }

    /// Replaces `count` stored values, 16-bit words read signed or unsigned,
    /// with the output of the table for each. A table of no entry changes
    /// nothing, and the answer is false.
    public func apply(to samples: UnsafeMutablePointer<UInt16>, count: Int, signed: Bool) -> Bool {
        guard !entries.isEmpty else { return false }
        entries.withUnsafeBufferPointer {
            VOILUTMapping.apply(first: firstMapped, number: $0.count, table: $0.baseAddress!, to: samples, count: count, signed: signed)
        }
        return true
    }
}
