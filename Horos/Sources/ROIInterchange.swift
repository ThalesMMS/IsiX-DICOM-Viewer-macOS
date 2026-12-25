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

//
//  ROIInterchange.swift
//  Horos
//
//  Open, documented JSON interchange format for regions of interest.
//  This file owns the schema,
//  validation and matching rules; the Objective-C category
//  ViewerController+ROIInterchange converts between these records and ROI/DCMPix.
//

import Foundation
import IsiXROI

// MARK: - Errors

@objc public enum ROIInterchangeErrorCode: Int, Sendable {
    case invalidJSON = 1
    case unsupportedFormat
    case unsupportedVersion
    case missingSeries
    case noROIs
    case invalidImage
    case invalidROI
    case unsupportedROIType
    case imageNotFound
    case geometryMismatch
    case seriesMismatch
}

public struct ROIInterchangeError: LocalizedError, CustomNSError {
    public let code: ROIInterchangeErrorCode
    public let reason: String

    public static var errorDomain: String { "org.horosproject.roi-interchange" }
    public var errorCode: Int { code.rawValue }
    public var errorDescription: String? { reason }
    public var errorUserInfo: [String: Any] { [NSLocalizedDescriptionKey: reason] }
}

// MARK: - ROI types

/// Stable names for the ROI tool codes (ToolMode in DCMView.h). The numeric code is
/// also written so that readers do not need this table.
@objc public enum ROIInterchangeType: Int, Sendable {
    case length = 5
    case rectangle = 6
    case oval = 9
    case openPolygon = 10
    case closedPolygon = 11
    case angle = 12
    case text = 13
    case arrow = 14
    case pencil = 15
    case point3D = 16
    case point2D = 19
    case brush = 20
    case axis = 26
    case dynamicAngle = 27
    case tagt = 29

    public var name: String {
        switch self {
        case .length: return "length"
        case .rectangle: return "rectangle"
        case .oval: return "oval"
        case .openPolygon: return "openPolygon"
        case .closedPolygon: return "closedPolygon"
        case .angle: return "angle"
        case .text: return "text"
        case .arrow: return "arrow"
        case .pencil: return "pencil"
        case .point3D: return "point3D"
        case .point2D: return "point2D"
        case .brush: return "brush"
        case .axis: return "axis"
        case .dynamicAngle: return "dynamicAngle"
        case .tagt: return "tagt"
        }
    }

    public static func from(name: String) -> ROIInterchangeType? {
        let all: [ROIInterchangeType] = [.length, .rectangle, .oval, .openPolygon, .closedPolygon, .angle, .text, .arrow,
                                         .pencil, .point3D, .point2D, .brush, .axis, .dynamicAngle, .tagt]
        return all.first { $0.name == name }
    }

    /// Types whose geometry is defined by a rectangle rather than by a point list.
    public var usesRect: Bool { self == .rectangle || self == .oval || self == .point2D }
}

// MARK: - Objective-C visible records

@objcMembers public final class ROIInterchangeROI: NSObject {
    public var name: String = ""
    public var typeCode: Int = ROIInterchangeType.closedPolygon.rawValue
    public var comments: String?
    /// Vertices in image pixel coordinates (x to the right, y down, origin at the top-left corner of pixel 0,0).
    public var points: [NSValue] = []
    /// The same vertices in the DICOM patient coordinate system, millimetres, when the image geometry is known:
    /// the centre of pixel 0,0, the point (0.5, 0.5), is the image's position.
    public var patientPoints: [[Double]] = []
    public var volumeLength: [String: Any]?
    /// An open polygon placed on several images: the path through the volume
    /// it is, as a ROI keeps it. `patientPoints` are then its vertices, and
    /// `points` where they project on the image the record is listed under, a
    /// preview: a vertex off that image's plane is not at its preview point.
    public var volumePath: [String: Any]?
    public var hasRect: Bool = false
    public var rect: NSRect = NSZeroRect
    public var thickness: Double = 1
    public var opacity: Double = 1
    /// Colour components in 0...1.
    public var red: Double = 1
    public var green: Double = 0
    public var blue: Double = 0
    public var isSpline: Bool = false
    public var groupID: Double = 0
    /// Brush ROIs: mask dimensions, position of the mask's top-left pixel in image coordinates and the mask bytes (1 byte per pixel, non-zero = inside).
    public var brushWidth: Int = 0
    public var brushHeight: Int = 0
    public var brushOriginX: Int = 0
    public var brushOriginY: Int = 0
    public var brushMask: Data?

    public var interchangeType: ROIInterchangeType? { ROIInterchangeType(rawValue: typeCode) }
}

@objcMembers public final class ROIInterchangeImage: NSObject {
    /// Zero-based position of the image in the series as displayed by Horos.
    public var index: Int = 0
    /// The number the viewer the series was read from writes on the image: in
    /// a flipped series, not `index` plus 1. 0 for a series of no viewer; it
    /// is not written to a document.
    public var shownNumber: Int = 0
    /// Zero-based temporal position (4D series); 0 otherwise.
    public var temporalIndex: Int = 0
    public var sopInstanceUID: String?
    /// Zero-based frame number inside a multi-frame file.
    public var frame: Int = 0
    /// DICOM Instance Number, -1 when unknown.
    public var instanceNumber: Int = -1
    public var rows: Int = 0
    public var columns: Int = 0
    /// Millimetres; 0 on both axes for an image without calibration.
    public var pixelSpacingX: Double = 0
    public var pixelSpacingY: Double = 0
    public var sliceThickness: Double = 0
    public var sliceLocation: Double = 0
    /// Image Position (Patient), millimetres. Empty when unknown.
    public var imagePosition: [Double] = []
    /// Image Orientation (Patient), six direction cosines. Empty when unknown.
    public var imageOrientation: [Double] = []
    public var rois: [ROIInterchangeROI] = []
}

@objcMembers public final class ROIInterchangeSeries: NSObject {
    public var studyInstanceUID: String?
    public var seriesInstanceUID: String?
    public var frameOfReferenceUID: String?
    public var modality: String?
    public var seriesDescription: String?
    public var images: [ROIInterchangeImage] = []
    /// Why `decode` left an ROI out, or why the series of a viewer could not
    /// give one to an export; the rest of the document is kept.
    public var skippedROIs: [String] = []
}

// MARK: - The written document

// The document as it is written is IsiXROI's ROIInterchangeDocument; this
// file maps the records above to it and back, and validates what it reads.
private typealias Document = ROIInterchangeDocument
private typealias SeriesRecord = ROIInterchangeDocument.Series
private typealias ImageRecord = ROIInterchangeDocument.Image
private typealias BrushRecord = ROIInterchangeDocument.Brush
private typealias ROIRecord = ROIInterchangeDocument.Region
private typealias VolumeLengthRecord = ROIInterchangeDocument.VolumeLength
private typealias VolumePathRecord = ROIInterchangeDocument.VolumePath

private extension ROIInterchangeDocument.VolumeLength {
    /// The Length as a ROI's payload, or the import error that refuses it.
    func validatedDictionary() throws -> [String: Any] {
        do {
            return try validatedPayload()
        } catch let defect as Defect {
            throw ROIInterchangeError(code: .invalidROI, reason: defect.reason)
        }
    }
}

// MARK: - Public API

@objc public final class ROIInterchange: NSObject {
    @objc public static let formatIdentifier = ROIInterchangeDocument.formatIdentifier
    @objc public static let formatVersion = ROIInterchangeDocument.formatVersion
    @objc public static let fileExtension = ROIInterchangeDocument.fileExtension
    @objc public static let pixelCoordinateSystem = ROIInterchangeDocument.pixelCoordinateSystem
    @objc public static let patientCoordinateSystem = ROIInterchangeDocument.patientCoordinateSystem

    /// Serialises a series and its ROIs. Images without ROIs are omitted.
    @objc public static func encode(_ series: ROIInterchangeSeries, generator: String?) throws -> Data {
        let images = series.images.filter { !$0.rois.isEmpty }
        guard !images.isEmpty else {
            throw ROIInterchangeError(code: .noROIs, reason: "There is no ROI to export in this series.")
        }

        var records: [ImageRecord] = []
        for image in images {
            var rois: [ROIRecord] = []
            for roi in image.rois {
                guard let type = roi.interchangeType else {
                    throw ROIInterchangeError(code: .unsupportedROIType,
                                              reason: "ROI \"\(roi.name)\" on image \(image.index + 1) has an unsupported type (code \(roi.typeCode)).")
                }
                var record = ROIRecord(name: roi.name,
                                       type: type.name,
                                       typeCode: type.rawValue,
                                       comments: roi.comments?.isEmpty == false ? roi.comments : nil,
                                       points: roi.points.map { [Double($0.pointValue.x), Double($0.pointValue.y)] },
                                       pointsPatient: roi.patientPoints.isEmpty ? nil : roi.patientPoints,
                                       volumeLength: nil,
                                       rect: roi.hasRect ? [Double(roi.rect.origin.x), Double(roi.rect.origin.y), Double(roi.rect.size.width), Double(roi.rect.size.height)] : nil,
                                       thickness: roi.thickness,
                                       opacity: roi.opacity,
                                       color: [roi.red, roi.green, roi.blue],
                                       isSpline: roi.isSpline ? true : nil,
                                       groupID: roi.groupID != 0 ? roi.groupID : nil,
                                       brush: nil)
                if let volume = roi.volumeLength {
                    guard type == .length else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "Only Length can carry patient-space endpoints.")
                    }
                    // NSArchiver restores historical BOOL NSNumbers as 0/1:
                    // the payload is read with them as booleans.
                    let physical: VolumeLengthRecord
                    do {
                        physical = try VolumeLengthRecord.from(payload: volume)
                    } catch let error as DecodingError {
                        throw ROIInterchangeError(code: .invalidROI, reason: "Invalid physical Length: \(describe(error))")
                    }
                    _ = try physical.validatedDictionary()
                    record.volumeLength = physical
                }
                if let path = roi.volumePath {
                    guard type == .openPolygon, roi.volumeLength == nil else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "Only an open polygon can carry a path through the volume.")
                    }
                    guard let physical = VolumePathRecord.from(payload: path) else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roi.name)\" on image \(image.index + 1): \(VolumePathRecord.invalidReason)")
                    }
                    record.volumePath = physical
                }
                if type == .brush {
                    guard let mask = roi.brushMask, roi.brushWidth > 0, roi.brushHeight > 0,
                          mask.count == roi.brushWidth * roi.brushHeight else {
                        throw ROIInterchangeError(code: .invalidROI,
                                                  reason: "Brush ROI \"\(roi.name)\" on image \(image.index + 1) has no valid mask.")
                    }
                    record.brush = BrushRecord(width: roi.brushWidth, height: roi.brushHeight,
                                               originX: roi.brushOriginX, originY: roi.brushOriginY,
                                               maskBase64: mask.base64EncodedString())
                }
                rois.append(record)
            }
            records.append(ImageRecord(index: image.index,
                                       temporalIndex: image.temporalIndex != 0 ? image.temporalIndex : nil,
                                       sopInstanceUID: image.sopInstanceUID,
                                       frame: image.frame != 0 ? image.frame : nil,
                                       instanceNumber: image.instanceNumber >= 0 ? image.instanceNumber : nil,
                                       rows: image.rows,
                                       columns: image.columns,
                                       pixelSpacing: [image.pixelSpacingX, image.pixelSpacingY],
                                       sliceThickness: image.sliceThickness != 0 ? image.sliceThickness : nil,
                                       sliceLocation: image.sliceLocation,
                                       imagePositionPatient: image.imagePosition.count == 3 ? image.imagePosition : nil,
                                       imageOrientationPatient: image.imageOrientation.count == 6 ? image.imageOrientation : nil,
                                       rois: rois))
        }

        let document = Document(format: formatIdentifier,
                                version: Document.version(for: records),
                                generator: generator,
                                created: Document.timestamp(),
                                positionRevision: ROIPatientPositionRevision.current,
                                series: SeriesRecord(studyInstanceUID: series.studyInstanceUID,
                                                     seriesInstanceUID: series.seriesInstanceUID,
                                                     frameOfReferenceUID: series.frameOfReferenceUID,
                                                     modality: series.modality,
                                                     seriesDescription: series.seriesDescription),
                                images: records)
        return try document.encoded()
    }

    /// Parses and validates a document. Structural problems are reported with a reason; matching
    /// against a loaded series is a separate step (`resolve`).
    @objc public static func decode(_ data: Data) throws -> ROIInterchangeSeries {
        let document: Document
        do {
            document = try Document.decoded(from: data)
        } catch let error as DecodingError {
            throw ROIInterchangeError(code: .invalidJSON, reason: "The file is not a valid ROI interchange document: \(describe(error))")
        } catch {
            throw ROIInterchangeError(code: .invalidJSON, reason: "The file is not a valid ROI interchange document: \(error.localizedDescription)")
        }

        guard document.format == formatIdentifier else {
            throw ROIInterchangeError(code: .unsupportedFormat, reason: "Unsupported format identifier \"\(document.format)\" (expected \"\(formatIdentifier)\").")
        }
        guard document.version >= 1 && document.version <= formatVersion else {
            throw ROIInterchangeError(code: .unsupportedVersion, reason: "Unsupported format version \(document.version); this IsiX DICOM Viewer reads versions 1 to \(formatVersion).")
        }

        let series = ROIInterchangeSeries()
        series.studyInstanceUID = document.series.studyInstanceUID
        series.seriesInstanceUID = document.series.seriesInstanceUID
        series.frameOfReferenceUID = document.series.frameOfReferenceUID
        series.modality = document.series.modality
        series.seriesDescription = document.series.seriesDescription

        var totalROIs = 0
        for record in document.images {
            let image = ROIInterchangeImage()
            image.index = record.index
            image.temporalIndex = record.temporalIndex ?? 0
            image.sopInstanceUID = record.sopInstanceUID
            image.frame = record.frame ?? 0
            image.instanceNumber = record.instanceNumber ?? -1
            image.rows = record.rows
            image.columns = record.columns
            guard record.rows > 0, record.columns > 0 else {
                throw ROIInterchangeError(code: .invalidImage, reason: "Image \(record.index + 1) has invalid dimensions \(record.columns)x\(record.rows).")
            }
            // An image without calibration (a secondary capture, a photograph) has no pixel spacing, written as [0, 0].
            guard record.pixelSpacing.count == 2,
                  record.pixelSpacing == [0, 0] || record.pixelSpacing.allSatisfy({ $0 > 0 && $0.isFinite }) else {
                throw ROIInterchangeError(code: .invalidImage, reason: "Image \(record.index + 1) has an invalid pixel spacing \(record.pixelSpacing).")
            }
            image.pixelSpacingX = record.pixelSpacing[0]
            image.pixelSpacingY = record.pixelSpacing[1]
            image.sliceThickness = record.sliceThickness ?? 0
            image.sliceLocation = record.sliceLocation ?? 0
            if let position = record.imagePositionPatient {
                guard position.count == 3, position.allSatisfy({ $0.isFinite }) else {
                    throw ROIInterchangeError(code: .invalidImage, reason: "Image \(record.index + 1) has an invalid Image Position (Patient).")
                }
                image.imagePosition = position
            }
            if let orientation = record.imageOrientationPatient {
                guard orientation.count == 6, orientation.allSatisfy({ $0.isFinite }) else {
                    throw ROIInterchangeError(code: .invalidImage, reason: "Image \(record.index + 1) has an invalid Image Orientation (Patient).")
                }
                image.imageOrientation = orientation
            }

            for roiRecord in record.rois {
                let roi = ROIInterchangeROI()
                roi.name = roiRecord.name
                let type: ROIInterchangeType
                if let code = roiRecord.typeCode, let byCode = ROIInterchangeType(rawValue: code) {
                    type = byCode
                } else if let name = roiRecord.type, let byName = ROIInterchangeType.from(name: name) {
                    type = byName
                } else {
                    throw ROIInterchangeError(code: .unsupportedROIType,
                                              reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1) has an unsupported type \"\(roiRecord.type ?? String(describing: roiRecord.typeCode))\".")
                }
                roi.typeCode = type.rawValue
                roi.comments = roiRecord.comments
                if let physical = roiRecord.volumeLength {
                    guard document.version >= 2 else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1) is a Length in patient coordinates, which needs format version 2.")
                    }
                    guard type == .length else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1): only a Length can carry endpoints in patient coordinates.")
                    }
                    guard physical.series == series.seriesInstanceUID,
                          physical.frameOfReference == series.frameOfReferenceUID,
                          physical.temporalIndex == image.temporalIndex else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "Length identity does not match its series or temporal phase.")
                    }
                    roi.volumeLength = try physical.validatedDictionary()
                }
                if let path = roiRecord.volumePath {
                    guard document.version >= 3 else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1) is a path through the volume, which needs format version 3.")
                    }
                    guard type == .openPolygon, roiRecord.volumeLength == nil else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1): only an open polygon can carry a path through the volume.")
                    }
                    guard path.series == series.seriesInstanceUID,
                          path.frameOfReference == series.frameOfReferenceUID,
                          path.temporalIndex == image.temporalIndex else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "Path identity does not match its series or temporal phase.")
                    }
                    guard path.isValid else {
                        throw ROIInterchangeError(code: .invalidROI, reason: VolumePathRecord.invalidReason)
                    }
                    roi.volumePath = path.payload
                }

                for (i, point) in roiRecord.points.enumerated() {
                    guard point.count == 2, point.allSatisfy({ $0.isFinite }) else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1): point \(i + 1) is not a finite [x, y] pair.")
                    }
                    guard point.allSatisfy({ abs($0) <= Document.maximumPixelCoordinate }) else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1): point \(i + 1) is too far from the image.")
                    }
                    roi.points.append(NSValue(point: NSMakePoint(point[0], point[1])))
                }
                if type == .text && roi.points.isEmpty {
                    // A text ROI is one anchor point. A producer may give it as the origin
                    // of a rect; earlier Horos builds wrote neither, so the anchor is lost and
                    // only that label is left out.
                    if let rect = roiRecord.rect, rect.count == 4, rect.allSatisfy({ $0.isFinite }) {
                        roi.points = [NSValue(point: NSMakePoint(rect[0], rect[1]))]
                    } else {
                        series.skippedROIs.append("Text ROI \"\(roiRecord.name)\" on image \(record.index + 1) has no position and was skipped.")
                        continue
                    }
                }
                if let patient = roiRecord.pointsPatient {
                    guard patient.count == roiRecord.points.count, patient.allSatisfy({ $0.count == 3 && $0.allSatisfy { $0.isFinite } }) else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1): pointsPatient must hold one finite [x, y, z] triplet per point.")
                    }
                    roi.patientPoints = patient
                }
                if let rect = roiRecord.rect, type != .text {
                    guard rect.count == 4, rect.allSatisfy({ $0.isFinite }) else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1): rect must be [x, y, width, height].")
                    }
                    roi.hasRect = true
                    roi.rect = NSMakeRect(rect[0], rect[1], rect[2], rect[3])
                }
                if type.usesRect && !roi.hasRect {
                    if type == .point2D, roi.points.count == 1 {
                        roi.hasRect = true
                        roi.rect = NSMakeRect(roi.points[0].pointValue.x, roi.points[0].pointValue.y, 0, 0)
                    } else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1) is a \(type.name) and needs a rect.")
                    }
                }
                if !type.usesRect && type != .brush && roi.points.isEmpty {
                    throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1) has no points.")
                }
                roi.thickness = roiRecord.thickness ?? 1
                roi.opacity = min(max(roiRecord.opacity ?? 1, 0), 1)
                if let color = roiRecord.color {
                    guard color.count == 3, color.allSatisfy({ $0 >= 0 && $0 <= 1 }) else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "ROI \"\(roiRecord.name)\" on image \(record.index + 1): color must be three components in 0...1.")
                    }
                    roi.red = color[0]; roi.green = color[1]; roi.blue = color[2]
                }
                roi.isSpline = roiRecord.isSpline ?? false
                roi.groupID = roiRecord.groupID ?? 0

                if type == .brush {
                    guard let brush = roiRecord.brush else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "Brush ROI \"\(roiRecord.name)\" on image \(record.index + 1) has no mask.")
                    }
                    // The sides are checked first: their product may not fit an Int.
                    let sides = 1...Int(ROIArchiveCoder.maximumTextureSide)
                    guard sides.contains(brush.width), sides.contains(brush.height),
                          let mask = Data(base64Encoded: brush.maskBase64),
                          mask.count == brush.width * brush.height else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "Brush ROI \"\(roiRecord.name)\" on image \(record.index + 1): mask size does not match \(brush.width)x\(brush.height).")
                    }
                    // Within these limits, a corner plus a side fits the 32 bits of the ROI's texture.
                    let corners = -Int(ROIArchiveCoder.maximumTextureCorner)...Int(ROIArchiveCoder.maximumTextureCorner)
                    guard corners.contains(brush.originX), corners.contains(brush.originY) else {
                        throw ROIInterchangeError(code: .invalidROI, reason: "Brush ROI \"\(roiRecord.name)\" on image \(record.index + 1): its origin is too far from the image.")
                    }
                    roi.brushWidth = brush.width
                    roi.brushHeight = brush.height
                    roi.brushOriginX = brush.originX
                    roi.brushOriginY = brush.originY
                    roi.brushMask = mask
                }
                image.rois.append(roi)
                totalROIs += 1
            }
            series.images.append(image)
        }

        guard totalROIs > 0 else {
            throw ROIInterchangeError(code: .noROIs, reason: series.skippedROIs.first ?? "The document does not contain any ROI.")
        }
        return series
    }

    /// Maps every document image onto an image of the loaded series.
    ///
    /// Rules, in order: same SOP Instance UID and frame; otherwise, when both share a Frame of Reference,
    /// the same Image Position (Patient) within `positionTolerance` millimetres and the same temporal index.
    /// Every matched image must have the same dimensions and pixel spacing (within `spacingTolerance`, relative).
    /// Returns the index into `target.images` for each document image, in document order.
    @objc public static func resolve(_ document: ROIInterchangeSeries,
                                     against target: ROIInterchangeSeries,
                                     positionTolerance: Double,
                                     spacingTolerance: Double) throws -> [NSNumber] {
        if let expected = document.seriesInstanceUID, let actual = target.seriesInstanceUID,
           !expected.isEmpty, !actual.isEmpty, expected != actual {
            let sameFrame = document.frameOfReferenceUID.flatMap { d in target.frameOfReferenceUID.map { d == $0 && !d.isEmpty } } ?? false
            if !sameFrame {
                throw ROIInterchangeError(code: .seriesMismatch,
                                          reason: "The document was exported from series \(expected), but the open series is \(actual) and they do not share a Frame of Reference.")
            }
        }

        var byUID: [String: Int] = [:]
        for (i, image) in target.images.enumerated() {
            if let uid = image.sopInstanceUID, !uid.isEmpty {
                byUID["\(uid)#\(image.frame)"] = i
            }
        }

        var result: [NSNumber] = []
        for image in document.images {
            var found: Int?
            if let uid = image.sopInstanceUID, !uid.isEmpty, let i = byUID["\(uid)#\(image.frame)"] {
                found = i
            } else if image.imagePosition.count == 3,
                      let docFrame = document.frameOfReferenceUID, let targetFrame = target.frameOfReferenceUID,
                      !docFrame.isEmpty, docFrame == targetFrame {
                var best: (Int, Double)?
                for (i, candidate) in target.images.enumerated() where candidate.imagePosition.count == 3 && candidate.temporalIndex == image.temporalIndex {
                    let d = zip(candidate.imagePosition, image.imagePosition).map { $0 - $1 }.map { $0 * $0 }.reduce(0, +).squareRoot()
                    if d <= positionTolerance && (best == nil || d < best!.1) { best = (i, d) }
                }
                found = best?.0
            }

            guard let index = found else {
                let identity = image.sopInstanceUID.map { "SOP Instance UID \($0)" } ?? "position \(image.imagePosition)"
                throw ROIInterchangeError(code: .imageNotFound,
                                          reason: "Image \(image.index + 1) of the document (\(identity)) is not part of the open series.")
            }

            let candidate = target.images[index]
            guard candidate.rows == image.rows, candidate.columns == image.columns else {
                throw ROIInterchangeError(code: .geometryMismatch,
                                          reason: "Image \(image.index + 1): the document expects \(image.columns)x\(image.rows) pixels but the open image is \(candidate.columns)x\(candidate.rows).")
            }
            let sx = relativeDifference(candidate.pixelSpacingX, image.pixelSpacingX)
            let sy = relativeDifference(candidate.pixelSpacingY, image.pixelSpacingY)
            guard sx <= spacingTolerance, sy <= spacingTolerance else {
                throw ROIInterchangeError(code: .geometryMismatch,
                                          reason: String(format: "Image %d: the document expects a pixel spacing of %.4f x %.4f mm but the open image has %.4f x %.4f mm.",
                                                         image.index + 1, image.pixelSpacingX, image.pixelSpacingY, candidate.pixelSpacingX, candidate.pixelSpacingY))
            }
            result.append(NSNumber(value: index))
        }
        return result
    }

    private static func relativeDifference(_ a: Double, _ b: Double) -> Double {
        let scale = max(abs(a), abs(b))
        return scale == 0 ? 0 : abs(a - b) / scale
    }

    private static func describe(_ error: DecodingError) -> String {
        Document.describe(error)
    }
}
