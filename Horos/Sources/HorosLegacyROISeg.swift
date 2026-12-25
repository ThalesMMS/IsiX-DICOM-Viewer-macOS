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
import AppKit
import IsiXROI

/// Converts identified Horos/OsiriX ROI interchange documents into a derived
/// DICOM SEG that reuses the shared ROI/SEG model of DicomSEG.swift.
///
/// Typedstream `.roi` / `.rois_series` archives do not persist SOP or patient
/// geometry, so they are refused rather than matched by patient name. Lengths
/// and text stay measurements. The original name, type, colour and vertices or
/// brush rectangle stay in the segment's provenance so the conversion can be
/// reversed; a brush's mask is read back from the segment's own pixels.
@objc(HorosLegacyROISeg)
public final class HorosLegacyROISeg: NSObject {
    public enum Refusal: String, Equatable, Error {
        case missingIdentity
        case missingGeometry
        case emptyMask
        case unsupportedType
        /// ROIs of several time points: a segmentation is of one volume.
        case severalTimePoints
    }

    /// B adds SEG persistence to the existing ROI model; it does not invent another.
    @objc public static let usesSharedSEGModel = true

    /// Archives without SOP/FoR are not associated by looking at the patient's name.
    @objc public static let mayGuessIdentityFromPatientName = false

    private static let regionTypes: Set<ROIInterchangeType> = [
        .brush, .closedPolygon, .rectangle, .oval, .pencil
    ]

    /// Says in the provenance that the outline is the curve through the
    /// vertices; without it, as in what was written before, it is the
    /// vertices joined by lines.
    private static let smoothedToken = "s=1"

    public static func convertTypedstreamArchive(_ data: Data) -> Refusal {
        let kind = ROIArchiveFormat.classify(data)
        if kind == .jsonInterchange { return .unsupportedType }
        return .missingIdentity
    }

    /// The images of the document are the planes of the segmentation, in
    /// their order: a document lists only the images that have ROIs, so an
    /// image's index in its series is not its place here.
    ///
    /// `multiframeSOPInstanceUIDs` are the images known to be of files of
    /// several frames, which a reference to them names by number.
    /// `sopClassUIDs` are the classes of the images by SOP Instance UID, which
    /// a document of ROIs does not state: a source whose class is not among
    /// them has none.
    public static func convert(_ series: ROIInterchangeSeries, multiframeSOPInstanceUIDs: Set<String> = [],
                               sopClassUIDs: [String: String] = [:]) -> Result<DicomSEGDocument, Refusal> {
        guard !series.images.isEmpty else { return .failure(Refusal.missingGeometry) }
        guard Set(series.images.map(\.temporalIndex)).count == 1 else { return .failure(Refusal.severalTimePoints) }
        for image in series.images {
            let sop = image.sopInstanceUID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if sop.isEmpty { return .failure(Refusal.missingIdentity) }
            if image.rows <= 0 || image.columns <= 0 { return .failure(Refusal.missingGeometry) }
        }
        let rows = series.images[0].rows
        let columns = series.images[0].columns
        if series.images.contains(where: { $0.rows != rows || $0.columns != columns }) {
            return .failure(Refusal.missingGeometry)
        }

        // The image each plane is of, by the frame where its file has several.
        let planeSOPs = series.images.map { $0.sopInstanceUID ?? "" }
        let multiframe = multiframeSOPInstanceUIDs.union(series.images.filter { $0.frame > 0 }.compactMap(\.sopInstanceUID))
        let planeReferences = multiframe.isDisjoint(with: planeSOPs) ? [] : series.images.map { image -> [DicomSEGSourceReference] in
            let sop = image.sopInstanceUID ?? ""
            return [DicomSEGSourceReference(sopInstanceUID: sop, sopClassUID: sopClassUIDs[sop] ?? "",
                                            frameNumbers: multiframe.contains(sop) ? [image.frame + 1] : [])]
        }

        var segments: [DicomSEGSegment] = []
        var sawRegion = false
        var sawUnsupported = false
        var number: UInt16 = 1
        for (position, image) in series.images.enumerated() {
            for roi in image.rois {
                guard let type = roi.interchangeType, regionTypes.contains(type) else {
                    sawUnsupported = true
                    continue
                }
                sawRegion = true
                guard let plane = mask(for: roi, rows: rows, columns: columns),
                      plane.contains(where: { $0 > 0 }) else {
                    return .failure(Refusal.emptyMask)
                }
                var frames = Array(repeating: Data(repeating: 0, count: rows * columns), count: series.images.count)
                frames[position] = plane
                segments.append(DicomSEGSegment(
                    number: number,
                    label: roi.name,
                    trackingUID: trackingUID(series: series, image: image, roi: roi),
                    color: (roi.red, roi.green, roi.blue),
                    visible: true,
                    kind: .binary,
                    algorithm: "MANUAL",
                    provenance: provenance(for: roi, rows: rows, columns: columns),
                    referencedSOPInstanceUIDs: planeSOPs,
                    frames: frames,
                    maximumFractionalValue: 255,
                    frameReferences: planeReferences
                ))
                number += 1
            }
        }
        if segments.isEmpty {
            return .failure(sawUnsupported && !sawRegion ? Refusal.unsupportedType : Refusal.emptyMask)
        }

        let sops = series.images.compactMap { $0.sopInstanceUID }.filter { !$0.isEmpty }
        var uniqueSOPs: [String] = []
        for sop in sops where uniqueSOPs.contains(sop) == false { uniqueSOPs.append(sop) }
        let geometry = DicomSEGGeometry(
            rows: rows, columns: columns, frames: series.images.count,
            spacingRow: series.images[0].pixelSpacingY,
            spacingCol: series.images[0].pixelSpacingX,
            sliceThickness: series.images[0].sliceThickness,
            origin: origin(series.images[0]),
            orientation: orientation(series.images[0]),
            frameOfReferenceUID: series.frameOfReferenceUID ?? "",
            frameOrigins: series.images.map { origin($0) }
        )
        let document = DicomSEGDocument(
            identity: DicomSEGIdentity(
                sopInstanceUID: DicomSEGCodec.makeUID(),
                seriesInstanceUID: DicomSEGCodec.makeUID(),
                studyInstanceUID: series.studyInstanceUID ?? "",
                frameOfReferenceUID: series.frameOfReferenceUID ?? "",
                sourceSOPInstanceUIDs: uniqueSOPs,
                // The ROIs were drawn on the images of one series: theirs.
                sourceSeries: [DicomSEGSourceSeries(seriesInstanceUID: series.seriesInstanceUID ?? "",
                                                    instances: uniqueSOPs.map {
                                                        DicomSEGSourceInstance(sopInstanceUID: $0, sopClassUID: sopClassUIDs[$0] ?? "")
                                                    })]
            ),
            geometry: geometry,
            kind: .binary,
            segments: segments,
            diagnoses: [],
            sourceBytes: nil
        )
        return .success(document)
    }

    public static func originalROI(from segment: DicomSEGSegment) -> ROIInterchangeROI? {
        guard segment.provenance.hasPrefix("derived-from-legacy-roi") else { return nil }
        let roi = ROIInterchangeROI()
        roi.name = segment.label
        roi.red = segment.color.r
        roi.green = segment.color.g
        roi.blue = segment.color.b
        var typeCode = ROIInterchangeType.closedPolygon.rawValue
        var imageColumns = 0
        for token in segment.provenance.split(separator: ";") {
            if token.hasPrefix("t="), let value = Int(token.dropFirst(2)) {
                typeCode = value
            } else if token.hasPrefix("b=") {
                let body = String(token.dropFirst(2))
                let parts = body.split(separator: "@")
                guard parts.count == 2 else { continue }
                let size = parts[0].split(separator: "x")
                let origin = parts[1].split(separator: ",")
                guard size.count == 2, origin.count == 2,
                      let width = Int(size[0]), let height = Int(size[1]),
                      let x = Int(origin[0]), let y = Int(origin[1]) else { continue }
                roi.brushWidth = width
                roi.brushHeight = height
                roi.brushOriginX = x
                roi.brushOriginY = y
            } else if token.hasPrefix("c="), let value = Int(token.dropFirst(2)) {
                imageColumns = value
            } else if token.hasPrefix("m=") {
                let bits = token.dropFirst(2)
                roi.brushMask = Data(bits.map { $0 == "0" ? 0 : 1 })
            } else if token == smoothedToken {
                roi.isSpline = true
            } else if token.hasPrefix("p=") {
                let numbers = String(token.dropFirst(2)).split(separator: ",").compactMap { Double($0) }
                guard numbers.count >= 2, numbers.count % 2 == 0 else { continue }
                var points: [NSValue] = []
                var index = 0
                while index + 1 < numbers.count {
                    points.append(NSValue(point: NSPoint(x: numbers[index], y: numbers[index + 1])))
                    index += 2
                }
                roi.points = points
            }
        }
        roi.typeCode = typeCode
        if roi.interchangeType == .brush, roi.brushMask == nil {
            roi.brushMask = brushMask(of: roi, in: segment, columns: imageColumns)
        }
        return roi
    }

    /// The mask of a brush, cut by its rectangle out of the frame the segment
    /// is in; nil when no frame of `columns` columns holds the rectangle.
    private static func brushMask(of roi: ROIInterchangeROI, in segment: DicomSEGSegment, columns: Int) -> Data? {
        guard columns > 0, roi.brushWidth > 0, roi.brushHeight > 0,
              let plane = segment.frames.first(where: { $0.contains { $0 > 0 } }) else { return nil }
        let rows = plane.count / columns
        guard roi.brushOriginX >= 0, roi.brushOriginY >= 0,
              roi.brushWidth <= columns, roi.brushOriginX <= columns - roi.brushWidth,
              roi.brushHeight <= rows, roi.brushOriginY <= rows - roi.brushHeight else { return nil }
        var mask = Data(repeating: 0, count: roi.brushWidth * roi.brushHeight)
        for row in 0..<roi.brushHeight {
            for column in 0..<roi.brushWidth
                where plane[(roi.brushOriginY + row) * columns + roi.brushOriginX + column] > 0 {
                mask[row * roi.brushWidth + column] = 1
            }
        }
        return mask
    }

    private static func mask(for roi: ROIInterchangeROI, rows: Int, columns: Int) -> Data? {
        guard let type = roi.interchangeType else { return nil }
        switch type {
        case .brush:
            return stampBrush(roi, rows: rows, columns: columns)
        case .closedPolygon, .pencil:
            // What the viewer draws and measures of a smoothed ROI is the curve.
            let vertices = roi.points.map { $0.pointValue }
            return fillPolygon(roi.isSpline ? ROISpline.closedOutline(through: vertices) : vertices, rows: rows, columns: columns)
        case .rectangle, .oval:
            guard roi.hasRect else {
                return fillPolygon(roi.points.map { $0.pointValue }, rows: rows, columns: columns)
            }
            return fillRect(roi.rect, oval: type == .oval, rows: rows, columns: columns)
        default:
            return nil
        }
    }

    private static func stampBrush(_ roi: ROIInterchangeROI, rows: Int, columns: Int) -> Data? {
        guard let mask = roi.brushMask, roi.brushWidth > 0, roi.brushHeight > 0,
              mask.count == roi.brushWidth * roi.brushHeight else { return nil }
        var plane = Data(repeating: 0, count: rows * columns)
        for row in 0..<roi.brushHeight {
            for column in 0..<roi.brushWidth {
                if mask[row * roi.brushWidth + column] == 0 { continue }
                let x = roi.brushOriginX + column
                let y = roi.brushOriginY + row
                if x >= 0, y >= 0, x < columns, y < rows {
                    plane[y * columns + x] = 1
                }
            }
        }
        return plane
    }

    /// The pixels whose centre is inside the polygon: those with an odd
    /// number of its sides to their right. Only the rows it reaches are read,
    /// each against the crossings of the sides with it, as a smoothed outline
    /// has more than a thousand sides.
    private static func fillPolygon(_ points: [NSPoint], rows: Int, columns: Int) -> Data? {
        guard points.count >= 3 else { return nil }
        var plane = Data(repeating: 0, count: rows * columns)
        func row(at y: CGFloat?) -> Int { Int(min(Double(rows), max(0, Double(y ?? 0)))) }
        let first = row(at: points.map(\.y).min()), last = min(row(at: points.map(\.y).max()), rows - 1)
        var crossings: [Double] = []
        for row in stride(from: first, through: last, by: 1) {
            let y = Double(row) + 0.5
            crossings.removeAll(keepingCapacity: true)
            var previous = points[points.count - 1]
            for current in points {
                if (current.y > y) != (previous.y > y) {
                    crossings.append((previous.x - current.x) * (y - current.y) / (previous.y - current.y) + current.x)
                }
                previous = current
            }
            if crossings.isEmpty { continue }
            for column in 0..<columns {
                let x = Double(column) + 0.5
                if crossings.reduce(false, { $0 != (x < $1) }) { plane[row * columns + column] = 1 }
            }
        }
        return plane
    }

    private static func fillRect(_ rect: NSRect, oval: Bool, rows: Int, columns: Int) -> Data {
        var plane = Data(repeating: 0, count: rows * columns)
        // An oval's rect is its centre and radii, not its bounding box.
        let box = ROIBoundingBox.corners(of: rect, oval: oval)
        let cx = (box.lower.x + box.upper.x) / 2, cy = (box.lower.y + box.upper.y) / 2
        let rx = max((box.upper.x - box.lower.x) / 2, 0.5), ry = max((box.upper.y - box.lower.y) / 2, 0.5)
        for row in 0..<rows {
            for column in 0..<columns {
                let x = Double(column) + 0.5, y = Double(row) + 0.5
                let inside: Bool
                if oval {
                    let dx = (x - cx) / rx, dy = (y - cy) / ry
                    inside = dx * dx + dy * dy <= 1
                } else {
                    inside = x >= rect.minX && x < rect.maxX && y >= rect.minY && y < rect.maxY
                }
                if inside { plane[row * columns + column] = 1 }
            }
        }
        return plane
    }

    private static func origin(_ image: ROIInterchangeImage) -> [Double] {
        image.imagePosition.count >= 3 ? Array(image.imagePosition.prefix(3)) : [0, 0, 0]
    }

    private static func orientation(_ image: ROIInterchangeImage) -> [Double] {
        image.imageOrientation.count >= 6 ? Array(image.imageOrientation.prefix(6)) : [1, 0, 0, 0, 1, 0]
    }

    private static func trackingUID(series: ROIInterchangeSeries, image: ROIInterchangeImage, roi: ROIInterchangeROI) -> String {
        let mask = roi.brushMask?.map { $0 == 0 ? "0" : "1" }.joined() ?? ""
        let points = roi.points.map { "\($0.pointValue.x),\($0.pointValue.y)" }.joined(separator: ",")
        let key = [
            series.studyInstanceUID ?? "",
            series.seriesInstanceUID ?? "",
            image.sopInstanceUID ?? "",
            "\(image.frame)",
            roi.name,
            "\(roi.typeCode)",
            mask,
            points
        ].joined(separator: "|")
        var hash: UInt64 = 1_469_598_103_934_665_603_7
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return "2.25.\(hash)"
    }

    private static func provenance(for roi: ROIInterchangeROI, rows: Int, columns: Int) -> String {
        var parts = ["derived-from-legacy-roi"]
        if let type = roi.interchangeType {
            parts.append(type.name)
            parts.append("t=\(roi.typeCode)")
        } else {
            parts.append("t=\(roi.typeCode)")
        }
        if roi.interchangeType == .brush, let mask = roi.brushMask {
            parts.append("b=\(roi.brushWidth)x\(roi.brushHeight)@\(roi.brushOriginX),\(roi.brushOriginY)")
            let isInside = roi.brushOriginX >= 0 && roi.brushOriginY >= 0
                && roi.brushOriginX + roi.brushWidth <= columns && roi.brushOriginY + roi.brushHeight <= rows
            if isInside {
                // The segment's pixels hold the mask: how wide the image is
                // tells where in them.
                parts.append("c=\(columns)")
            } else {
                // What was painted off the image is in no pixel.
                parts.append("m=" + mask.map { $0 == 0 ? "0" : "1" }.joined())
            }
        } else if !roi.points.isEmpty {
            let numbers = roi.points.map { point -> String in
                let x = point.pointValue.x, y = point.pointValue.y
                return "\(format(x)),\(format(y))"
            }.joined(separator: ",")
            if roi.isSpline { parts.append(smoothedToken) }
            parts.append("p=" + numbers)
        }
        return parts.joined(separator: ";")
    }

    private static func format(_ value: Double) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(value)
    }
}
