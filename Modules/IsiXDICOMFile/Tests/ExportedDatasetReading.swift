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

/// A dataset of text values by tag, as an export leaves it, answered to the
/// reader of the viewer (ImageAttributeReader) by the names it asks for. A
/// sequence is one of the `items` given, as long as the dataset has its tag;
/// the ultrasound regions may be those the export writes, by tag, as `regions`.
final class ExportedDataset: NSObject, DICOMAttributeSource {
    private static let tags: [String: UInt32] = [
        "SOPClassUID": 0x0008_0016, "Modality": 0x0008_0060, "SliceThickness": 0x0018_0050,
        "RepetitionTime": 0x0018_0080, "EchoTime": 0x0018_0081, "FlipAngle": 0x0018_1314,
        "SequenceofUltrasoundRegions": 0x0018_6011,
        "ImagePositionPatient": 0x0020_0032, "ImageOrientationPatient": 0x0020_0037,
        "PhotometricInterpretation": 0x0028_0004, "Rows": 0x0028_0010, "Columns": 0x0028_0011, "PixelSpacing": 0x0028_0030,
        "BitsAllocated": 0x0028_0100, "BitsStored": 0x0028_0101, "PixelRepresentation": 0x0028_0103,
        "RescaleIntercept": 0x0028_1052, "RescaleSlope": 0x0028_1053, "RescaleType": 0x0028_1054,
        "DetectorInformationSequence": 0x0054_0022, "DoseUnits": 0x3004_0002, "DoseGridScaling": 0x3004_000E,
    ]
    private static let text: Set<String> = ["SOPClassUID", "Modality", "PhotometricInterpretation", "RescaleType", "DoseUnits"]

    private let values: [UInt32: String]
    private let items: [UInt32: [[String: [any Sendable]]]]

    init(_ values: [UInt32: String], items: [UInt32: [String: [any Sendable]]] = [:]) {
        self.values = values
        self.items = items.mapValues { [$0] }
    }

    private static let regionNames: [UInt32: String] = [
        0x0018_6012: "RegionSpatialFormat", 0x0018_6014: "RegionDataType", 0x0018_6016: "RegionFlags",
        0x0018_6018: "RegionLocationMinX0", 0x0018_601A: "RegionLocationMinY0",
        0x0018_601C: "RegionLocationMaxX1", 0x0018_601E: "RegionLocationMaxY1",
        0x0018_6020: "ReferencePixelX0", 0x0018_6022: "ReferencePixelY0",
        0x0018_6024: "PhysicalUnitsXDirection", 0x0018_6026: "PhysicalUnitsYDirection",
        0x0018_6028: "ReferencePixelPhysicalValueX", 0x0018_602A: "ReferencePixelPhysicalValueY",
        0x0018_602C: "PhysicalDeltaX", 0x0018_602E: "PhysicalDeltaY", 0x0018_6034: "DopplerCorrectionAngle",
    ]

    init(_ values: [UInt32: String], regions: [[(tag: UInt32, value: String)]]) {
        self.values = regions.isEmpty ? values : values.merging([0x0018_6011: "regions"]) { $1 }
        items = regions.isEmpty ? [:] : [0x0018_6011: regions.map { region in
            Dictionary(uniqueKeysWithValues: region.map { (Self.regionNames[$0.tag]!, [Double($0.value)!]) })
        }]
    }

    /// An item of a sequence: its values by name.
    private final class Item: NSObject, DICOMAttributeSource {
        let values: [String: [any Sendable]]
        init(_ values: [String: [any Sendable]]) { self.values = values }
        func attributeValue(withName name: String) -> Any? { values[name]?.first }
        func attributeArray(withName name: String) -> [Any]? { values[name] }
        func attributeValue(forKey key: String) -> Any? { nil }
        func attributeArray(forKey key: String) -> [Any]? { nil }
        func sequenceItems(withName name: String) -> Any? { nil }
    }

    func attributeArray(withName name: String) -> [Any]? {
        guard let tag = Self.tags[name], items[tag] == nil, let value = values[tag] else { return nil }
        let parts = value.components(separatedBy: "\\")
        return Self.text.contains(name) ? parts : parts.map { NSNumber(value: Double($0) ?? .nan) }
    }
    func attributeValue(withName name: String) -> Any? { attributeArray(withName: name)?.first }
    func attributeValue(forKey key: String) -> Any? { nil }
    func attributeArray(forKey key: String) -> [Any]? { nil }
    func sequenceItems(withName name: String) -> Any? {
        guard let tag = Self.tags[name], values[tag] != nil, let items = items[tag] else { return nil }
        return items.map { Item($0) } as NSArray
    }

    /// What the viewer reads of the image.
    func read() throws -> ImageAttributes {
        var context = ImageAttributeReadingContext()
        context.readsUltrasoundRegions = true
        var reader = ImageAttributeReader(attributes: ImageAttributes(), context: context)
        reader.readIdentification(from: self)
        try reader.readImage(from: self)
        return reader.attributes
    }
}
