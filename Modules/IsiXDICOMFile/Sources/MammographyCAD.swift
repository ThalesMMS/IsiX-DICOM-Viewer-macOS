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

/// Presentation geometry in the referenced image's pixel-edge coordinates.
/// A center at (0.5, 0.5) is the middle of the first pixel.
public struct MammographyCAD: Sendable {
    public static let storage = "1.2.840.10008.5.1.4.1.1.88.50"

    /// One SR file can have many rendered pages in the image database.
    public struct ReportFiles: Sendable {
        public let instancesByPath: [String: String]
        private let invalidPage: Bool

        public init(pages: [(path: String?, instance: String?)]) {
            var instances = [String: Set<String>]()
            var missing = false
            for page in pages {
                guard let path = page.path, !path.isEmpty, let uid = page.instance, !uid.isEmpty else {
                    missing = true
                    continue
                }
                instances[path, default: []].insert(uid)
            }
            instancesByPath = instances.compactMapValues { $0.count == 1 ? $0.first : nil }
            invalidPage = missing || instancesByPath.count != instances.count
        }

        public func hasMissingReports(readCount: Int) -> Bool {
            invalidPage || readCount != instancesByPath.count
        }
    }

    public struct Mark: Sendable {
        public let report: String
        public let finding: [Int]
        public let sopClass: String
        public let instance: String
        /// One-based DICOM frame numbers. An absent list addresses the entire instance.
        public let frames: Set<Int>?
        public let points: [CGPoint]

        public func matches(sopClass: String, instance: String, frameIndex: Int, count: Int,
                            width: Int, height: Int) -> Bool {
            self.sopClass == sopClass && self.instance == instance && (0..<count).contains(frameIndex)
                && (frames?.contains(frameIndex + 1) ?? true)
                && width > 0 && height > 0 && points.allSatisfy { $0.x <= CGFloat(width) && $0.y <= CGFloat(height) }
        }
    }

    /// One database row for an instance. Only a single-frame image may omit its frame index.
    public struct Frame: Sendable {
        let index: Int?
        let count: Int
        let width: Int
        let height: Int

        public init(index: Int?, count: Int, width: Int, height: Int) {
            self.index = index
            self.count = count
            self.width = width
            self.height = height
        }
    }

    /// An image that an image was made from, as its Source Image Sequence cites it.
    /// A detector often sends each projection twice, For Processing, which the
    /// detection reads, and For Presentation, which the reader reads.
    public struct SourceImage: Sendable {
        public let instance: String
        let sopClass: String
        let frames: Set<Int>?
        /// False when the image says that its pixels are not where the source had them.
        let keepsLocations: Bool

        public static func all(of image: DICOMAttributeSource) -> [SourceImage] {
            (image.sequenceItems(withName: "SourceImageSequence") as? [DICOMAttributeSource] ?? []).compactMap { item in
                guard let uid = item.text("ReferencedSOPInstanceUID"), !uid.isEmpty,
                      let sopClass = item.text("ReferencedSOPClassUID"), !sopClass.isEmpty else { return nil }
                var frames: Set<Int>?
                if item.attributeArray(withName: "ReferencedFrameNumber")?.isEmpty == false {
                    frames = Set(item.integers("ReferencedFrameNumber") ?? [])
                }
                // Besides NO, REORIENTED_ONLY says that the image was turned or flipped.
                let preserved = item.text("SpatialLocationsPreserved") ?? ""
                return SourceImage(instance: uid, sopClass: sopClass, frames: frames,
                                   keepsLocations: preserved.isEmpty || preserved == "YES")
            }
        }
    }

    public struct Finding: Sendable {
        public let instance: String
        public let marks: [Mark]
        /// The size of the instance, when the image library of the report states it.
        let librarySize: [Int]?

        /// The same for `rows` of an image made from the instance, which has the
        /// marks where the instance has them only if both have one pixel grid.
        /// `original` is the instance in the database, nil when it is not there.
        public func targetIndices(derivedFrom source: SourceImage, original: Frame?, in rows: [Frame]) -> Result<[Int], Rejection> {
            guard source.instance == instance, let count = rows.first?.count,
                  original == nil || original?.count == count,
                  source.frames == nil || source.frames == Set(1...max(1, count)),
                  let size = original.map({ [$0.width, $0.height] }) ?? librarySize else { return .failure(.reference) }
            guard source.keepsLocations, rows.allSatisfy({ [$0.width, $0.height] == size }) else { return .failure(.geometry) }
            return targetIndices(sopClass: source.sopClass, in: rows)
        }

        /// Resolve all selected frames before drawing any part of the finding.
        /// Rows can be unordered, incomplete or duplicated independently of the SR.
        public func targetIndices(sopClass: String, in rows: [Frame]) -> Result<[Int], Rejection> {
            guard let center = marks.first, center.sopClass == sopClass,
                  let count = rows.first?.count, count > 0 else { return .failure(.reference) }
            var seen = Set<Int>()
            var indices = [Int]()
            for (position, row) in rows.enumerated() {
                guard row.count == count, let index = row.index ?? (count == 1 ? 0 : nil),
                      (0..<count).contains(index) else { return .failure(.reference) }
                if let frames = center.frames, !frames.contains(index + 1) { continue }
                guard seen.insert(index).inserted else { return .failure(.reference) }
                indices.append(position)
            }
            guard indices.count == (center.frames?.count ?? count) else { return .failure(.reference) }
            for position in indices {
                let row = rows[position]
                guard marks.allSatisfy({
                    $0.matches(sopClass: sopClass, instance: instance, frameIndex: row.index ?? 0, count: count,
                               width: row.width, height: row.height)
                }) else { return .failure(.geometry) }
            }
            return .success(indices)
        }
    }

    public enum Rejection: Error, Hashable {
        case reference, geometry, intent
    }

    public private(set) var findings: [Finding] = []
    public var marks: [Mark] { findings.flatMap(\.marks) }
    public private(set) var rejected: Set<Rejection> = []

    private enum Intent: String {
        case required = "111150"
        case optional = "111151"
    }

    public init(_ root: DICOMAttributeSource, expectedInstance: String? = nil) {
        guard root.text("SOPClassUID") == Self.storage,
              let report = root.text("SOPInstanceUID"), !report.isEmpty,
              expectedInstance == nil || report == expectedInstance,
              root.code("ConceptNameCodeSequence") == "111036" else {
            rejected.insert(.reference)
            return
        }
        var images = [[Int]: DICOMAttributeSource]()
        for (i, section) in root.content.enumerated() where section.code("ConceptNameCodeSequence") == "111028" {
            for (j, image) in section.content.enumerated() where image.text("ValueType") == "IMAGE" {
                images[[1, i + 1, j + 1]] = image
            }
        }
        func visit(_ node: DICOMAttributeSource, _ path: [Int], parent: Intent) {
            guard path.count <= 64 else { rejected.insert(.reference); return }
            let name = node.code("ConceptNameCodeSequence")
            let children = node.content
            let intents = children.filter { $0.code("ConceptNameCodeSequence") == "111056" }
            var intent = parent
            // Individual impressions, composite features and single image findings
            // each need their own intent. A child cannot require more than its parent allows.
            if name == "111034" || name == "111015" || name == "111059" || !intents.isEmpty {
                guard intents.count == 1, intents[0].text("RelationshipType") == "HAS CONCEPT MOD",
                      intents[0].text("ValueType") == "CODE",
                      let value = intents[0].code("ConceptCodeSequence"), let local = Intent(rawValue: value),
                      parent != .optional || local == .optional else {
                    rejected.insert(.intent)
                    return
                }
                intent = local
            }
            if name == "111059", node.text("ValueType") == "CODE" {
                readFinding(node, path: path, report: report, images: images)
            }
            for (index, child) in children.enumerated() {
                visit(child, path + [index + 1], parent: intent)
            }
        }
        visit(root, [1], parent: .required)
    }

    private mutating func readFinding(_ node: DICOMAttributeSource, path: [Int], report: String,
                                      images: [[Int]: DICOMAttributeSource]) {
        let shapes = node.content.filter { $0.text("ValueType") == "SCOORD" }
        if shapes.isEmpty, node.permitsMissingGeometry { return }
        let centers = shapes.filter { $0.code("ConceptNameCodeSequence") == "111010" }
        let outlines = shapes.filter { $0.code("ConceptNameCodeSequence") == "111041" }
        guard centers.count == 1, let center = centers.first, outlines.count <= 1 else {
            rejected.insert(.geometry)
            return
        }
        guard let target = center.selectedImage, let image = images[target],
              shapes.allSatisfy({ $0.selectedImage == target }),
              let sop = image.singleItem("ReferencedSOPSequence"),
              let sopClass = sop.text("ReferencedSOPClassUID"), !sopClass.isEmpty,
              let uid = sop.text("ReferencedSOPInstanceUID"), !uid.isEmpty else {
            rejected.insert(.reference)
            return
        }
        var frames: Set<Int>?
        if sop.attributeArray(withName: "ReferencedFrameNumber") != nil {
            guard let numbers = sop.integers("ReferencedFrameNumber"), numbers.allSatisfy({ $0 > 0 }) else {
                rejected.insert(.reference)
                return
            }
            frames = Set(numbers)
        }
        var pending = [Mark]()
        for shape in centers + outlines {
            guard let points = shape.pixels else {
                rejected.insert(.geometry)
                return
            }
            pending.append(Mark(report: report, finding: path, sopClass: sopClass, instance: uid, frames: frames, points: points))
        }
        if shapes.count != pending.count { rejected.insert(.geometry) }
        findings.append(Finding(instance: uid, marks: pending, librarySize: image.librarySize))
    }
}

private extension DICOMAttributeSource {
    // TID 4006 exempts breast composition, breast geometry and image quality.
    var permitsMissingGeometry: Bool {
        guard let item = singleItem("ConceptCodeSequence") else { return false }
        switch (item.text("CodingSchemeDesignator"), item.text("CodeValue")) {
        case ("SCT", "129715009"), ("DCM", "111100"), ("DCM", "111101"): return true
        default: return false
        }
    }

    /// Columns and rows, as an image library entry gives them.
    var librarySize: [Int]? {
        let size = ["110911", "110910"].compactMap { name -> Int? in
            let entries = content.filter { $0.code("ConceptNameCodeSequence") == name }
            guard entries.count == 1, let value = entries[0].singleItem("MeasuredValueSequence")?.attributeArray(withName: "NumericValue")?.first,
                  let number = Double(String(describing: value).trimmingCharacters(in: .whitespaces)) else { return nil }
            return Int(exactly: number)
        }
        return size.count == 2 ? size : nil
    }

    var selectedImage: [Int]? {
        let links = content.filter { $0.text("RelationshipType") == "SELECTED FROM" }
        return links.count == 1 ? links[0].integers("ReferencedContentItemIdentifier") : nil
    }

    var pixels: [CGPoint]? {
        guard let type = text("GraphicType"), let role = code("ConceptNameCodeSequence"),
              (text("PixelOriginInterpretation") ?? "FRAME") == "FRAME",
              let data = attributeArray(withName: "GraphicData") as? [NSNumber],
              data.count.isMultiple(of: 2), data.allSatisfy({ $0.doubleValue.isFinite && $0.doubleValue >= 0 }),
              (role == "111010" && type == "POINT" && data.count == 2)
                || (role == "111041" && type == "POLYLINE" && data.count >= 4) else { return nil }
        return stride(from: 0, to: data.count, by: 2).map {
            CGPoint(x: data[$0].doubleValue, y: data[$0 + 1].doubleValue)
        }
    }

    var content: [DICOMAttributeSource] {
        sequenceItems(withName: "ContentSequence") as? [DICOMAttributeSource] ?? []
    }

    func singleItem(_ name: String) -> DICOMAttributeSource? {
        guard let items = sequenceItems(withName: name) as? [DICOMAttributeSource], items.count == 1 else { return nil }
        return items.first
    }

    func code(_ name: String) -> String? {
        guard let item = singleItem(name), item.text("CodingSchemeDesignator") == "DCM" else { return nil }
        return item.text("CodeValue")
    }

    func text(_ name: String) -> String? {
        (attributeValue(withName: name) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func integers(_ name: String) -> [Int]? {
        guard let values = attributeArray(withName: name), !values.isEmpty else { return nil }
        let result = values.compactMap { Int(String(describing: $0).trimmingCharacters(in: .whitespaces)) }
        return result.count == values.count ? result : nil
    }
}
