/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, �version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. �See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. �If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: � OsiriX
 �Copyright (c) OsiriX Team
 �All rights reserved.
 �Distributed under GNU - LGPL
 �
 �See http://www.osirix-viewer.com/copyright.html for details.
 � � This software is distributed WITHOUT ANY WARRANTY; without even
 � � the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 � � PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import CoreGraphics
import Foundation

/// What the reading needs to know about the image besides its data set.
public struct ImageAttributeReadingContext: Sendable {
    /// The file, named in the log when a value is refused.
    public var file: String?
    /// The frame of a multiframe object this image is.
    public var frame = 0
    /// How many frames the database says the object has.
    public var numberOfFrames = 0
    /// Display shutters are read only when the user asked for them.
    public var useShutter = false
    /// Which date and time the SUV decay is counted to (see `SUVParameters`).
    public var suvAcquisitionTimeField = 0
    /// Ultrasound regions are read only by the viewer, which has the type that holds them.
    public var readsUltrasoundRegions = false
    /// The size the database recorded for the image, when there is a database
    /// to compare the file's with: a difference is logged and written back.
    public var databaseSize: (height: Int32, width: Int32)?
    /// The pixels go into a buffer the series owns, which is no larger than
    /// the database said, so a larger size in the file is cut to it.
    public var hasExternallyOwnedPixels = false

    /// The database's mark for a size that was never read.
    public static let unknownDatabaseSize = Int32.max

    public init() {}
}

/// Reads the attributes that describe an image and its geometry out of a
/// parsed data set, the way `-[DCMPix loadDICOMWithDCMTK]` and the loaders of
/// groups 0018, 0020 and 0028 beneath it did.
///
/// It starts from the attributes the image already holds, because most of what
/// it reads replaces a value only when the data set carries one. The nested
/// items of an enhanced object (functional groups, pixel measures, plane
/// position) are read with the same loaders as the object itself, so each
/// loader takes the item it reads.
public struct ImageAttributeReader {
    public var attributes: ImageAttributes
    public let context: ImageAttributeReadingContext
    /// The sizes to write back to the database, one entry per group 0028 read.
    public private(set) var databaseSizeUpdates: [[String: Int32]] = []
    /// What reading an overlay raised; the overlay is skipped, the rest is read.
    public internal(set) var overlayExceptions: [AttributeReadException] = []
    /// The object carries a radiopharmaceutical, so the decay-corrected dose
    /// has to be computed again from what was read.
    public internal(set) var needsTotalDoseCorrection = false
    /// The last Rescale Type the object stated says its values have no unit.
    var statesUnspecifiedRescaleType = false
    /// An item read so far names the unit of the values: a Rescale Type other
    /// than US, or the Dose Units of a dose grid.
    var namesUnit = false

    public init(attributes: ImageAttributes, context: ImageAttributeReadingContext) {
        self.attributes = attributes
        self.context = context
    }

    var file: String? { context.file }

    // MARK: - the whole image

    /// The SOP class, the image it refers to and its image type: read before
    /// anything else, because the SOP class decides how the object is loaded.
    public mutating func readIdentification(from dataset: DICOMAttributeSource) {
        attributes.acquisition.sopClassUID = AttributeValueCoercion.stringValue(dataset, "SOPClassUID", file: file)
        attributes.acquisition.referencedSOPInstanceUID = dataset.attributeValue(withName: "ReferencedSOPInstanceUID") as? String
        attributes.acquisition.imageType = (dataset.attributeArray(withName: "ImageType") as NSArray?)?.componentsJoined(by: "\\")
    }

    /// Everything else, in the order the old load read it: the object's own
    /// groups, the shared and then the frame's functional groups, the overlays,
    /// the SUV parameters and the detector's geometry; then the normal and the
    /// slice location that follow from them.
    ///
    /// Throws where the Objective-C reading raised; what was read up to there
    /// is kept in `attributes`.
    public mutating func readImage(from dataset: DICOMAttributeSource) throws {
        attributes.geometry.pixelSpacingX = 0
        attributes.geometry.pixelSpacingY = 0
        attributes.geometry.pixelSpacingFromUltrasoundRegions = false
        attributes.geometry.scaleSource = .pixels
        attributes.geometry.estimatedRadiographicMagnificationFactor = 0
        attributes.rescale.intercept = 0
        attributes.rescale.slope = 1
        attributes.storedWindow.isSigmoid = false
        attributes.geometry.originX = 0
        attributes.geometry.originY = 0
        attributes.geometry.originZ = 0
        for j in 0..<6 { attributes.geometry.orientation[j] = 0 }

        attributes.acquisition.frameOffsetSeconds = Self.cineOffset(dataset, context: context)
        attributes.acquisition.radiographicField = RadiographicField.read(dataset)
        attributes.acquisition.patientOrientation = nil
        try readAcquisition(from: dataset)
        // The object's own Frame of Reference UID, or none; the nested items
        // read below replace it only where they state one.
        attributes.acquisition.frameOfReferenceUID = nil
        readPlane(from: dataset)
        try readPixelDescription(from: dataset)
        // The object's own unit, or none: the one the image held before this
        // reading is not this object's. The nested items read below replace
        // it only where they state one.
        if !namesUnit { attributes.rescale.rescaleType = "" }

        try readSharedFunctionalGroups(from: dataset)
        try readPerFrameFunctionalGroups(from: dataset)

        readOverlays(from: dataset)

        try readSUVParameters(from: dataset)
        try readDetectorGeometry(from: dataset)
        let hasPixel = !(dataset.attributeArray(withName: "PixelSpacing") ?? []).isEmpty
        let imager = dataset.attributeArray(withName: "ImagerPixelSpacing") ?? []
        let detector = imager.count < 2 ? nil : SIMD2(
            AttributeValueCoercion.number(in: imager, at: 1, name: "ImagerPixelSpacing", file: file),
            AttributeValueCoercion.number(in: imager, at: 0, name: "ImagerPixelSpacing", file: file))
        let pixel = SIMD2(attributes.geometry.pixelSpacingX, attributes.geometry.pixelSpacingY)
        let calibration = dataset.attributeValue(forKey: "0028,0A02") as? String
            ?? dataset.attributeValue(withName: "PixelSpacingCalibrationType") as? String
        if attributes.geometry.estimatedRadiographicMagnificationFactor != 0, hasPixel,
           RadiographSpacing.usesCalibrationForMeasurement(
               modality: dataset.attributeValue(withName: "Modality") as? String,
               isOriginDefined: attributes.geometry.isOriginDefined),
           !RadiographSpacing.isDetectorSpacing(pixel: pixel, detector: detector, calibration: calibration) {
            // Only a pending correction is passed to settlePixelSpacing.
            attributes.geometry.estimatedRadiographicMagnificationFactor = 0
        }
        attributes.geometry.scaleSource = .resolve(spacing: pixel, hasPixelSpacing: hasPixel,
            detector: detector, calibration: calibration,
            magnification: attributes.geometry.estimatedRadiographicMagnificationFactor,
            ultrasound: attributes.geometry.pixelSpacingFromUltrasoundRegions)
        readPhilipsFactor(from: dataset)
        settleRescaleType(of: dataset)

        // Only now is it known whether the image has direction cosines.
        let sides = RadiographicField.patientOrientation(dataset)
        attributes.acquisition.patientOrientation = sides.isEmpty || attributes.geometry.orientation.prefix(6).contains { $0 != 0 }
            ? nil : sides.joined(separator: "\\")

        attributes.geometry.computeNormal()
        attributes.geometry.computeSliceLocation(width: attributes.pixels.width, height: attributes.pixels.height)
    }

    // MARK: - group 0018: acquisition

    /// Relative to the first frame. A playback preference or trigger delay
    /// does not define a sampling interval. Reject the whole vector on error.
    static func cineOffset(_ item: DICOMAttributeSource, context: ImageAttributeReadingContext) -> Double? {
        let count = context.numberOfFrames, frame = context.frame
        guard count > 1, (0..<count).contains(frame),
              item.attributeValue(withName: "Modality") as? String == "US" else { return nil }
        func decimal(_ value: Any) -> Double? {
            if let n = value as? NSNumber { return n.doubleValue }
            if let s = value as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
            return nil
        }
        let interval = item.attributeValue(withName: "FrameTime")
        if let times = item.attributeArray(withName: "FrameTimeVector") {
            guard interval == nil, times.count == count, decimal(times[0]) == 0 else { return nil }
            var ms = 0.0
            for i in 1..<count {
                guard let increment = decimal(times[i]), increment.isFinite, increment > 0 else { return nil }
                if i <= frame { ms += increment }
            }
            return ms < 86_400_000 ? ms / 1000 : nil
        }
        guard let interval, let ms = decimal(interval), ms > 0, ms * Double(count-1) < 86_400_000 else { return nil }
        return ms * Double(frame) / 1000
    }

    public mutating func readAcquisition(from item: DICOMAttributeSource) throws {
        typealias Values = AttributeValueCoercion
        func present(_ name: String) -> Bool { item.attributeValue(withName: name) != nil }
        func number(_ name: String) -> AnyObject? { Values.numberValue(item, name, file: file) }
        func text(_ name: String) -> String? { Values.stringValue(item, name, file: file) }

        if present("PatientsWeight") { attributes.suv.patientsWeight = Values.float(number("PatientsWeight")) }

        if present("SliceThickness") { attributes.geometry.sliceThickness = Values.double(number("SliceThickness")) }
        if present("SpacingBetweenSlices") { attributes.geometry.spacingBetweenSlices = Values.double(number("SpacingBetweenSlices")) }
        if present("RepetitionTime") { attributes.acquisition.repetitionTime = text("RepetitionTime") }
        if present("EchoTime") { attributes.acquisition.echoTime = text("EchoTime") }
        if present("FlipAngle") { attributes.acquisition.flipAngle = text("FlipAngle") }
        if present("ViewPosition") { attributes.acquisition.viewPosition = text("ViewPosition") }
        if present("PositionerPrimaryAngle") {
            attributes.acquisition.positionerPrimaryAngle = Values.numberObject(item, "PositionerPrimaryAngle", file: file)
        }
        if present("PositionerSecondaryAngle") {
            attributes.acquisition.positionerSecondaryAngle = Values.numberObject(item, "PositionerSecondaryAngle", file: file)
        }
        if present("EstimatedRadiographicMagnificationFactor") {
            attributes.geometry.estimatedRadiographicMagnificationFactor = Values.double(number("EstimatedRadiographicMagnificationFactor"))
        }
        if present("PatientPosition") { attributes.acquisition.patientPosition = text("PatientPosition") }

        // The frame rate: the recommended one, then the cine rate, then what
        // the times between frames give. The frame delay is the time before the
        // first frame, and says nothing of the rate.
        if present("RecommendedDisplayFrameRate") { attributes.acquisition.cineRate = Values.float(number("RecommendedDisplayFrameRate")) }
        if attributes.acquisition.cineRate == 0 && present("CineRate") { attributes.acquisition.cineRate = Values.float(number("CineRate")) }
        if attributes.acquisition.cineRate == 0 && present("FrameTime") && Values.float(number("FrameTime")) > 0 {
            attributes.acquisition.cineRate = Float(1000.0 / Double(Values.float(number("FrameTime"))))
        }
        if attributes.acquisition.cineRate == 0, let interval = meanFrameTime(of: item) {
            attributes.acquisition.cineRate = Float(1000.0 / interval)
        }

        if context.useShutter && present("ShutterShape") {
            try readShutter(from: item)
        }
    }

    /// The mean time between frames, in ms, by the Frame Time Vector: its first
    /// value belongs to the first frame, which follows none, and is 0. Nil
    /// without a positive time.
    private func meanFrameTime(of item: DICOMAttributeSource) -> Double? {
        let name = "FrameTimeVector"
        guard let times = item.attributeArray(withName: name), times.count > 1 else { return nil }
        let intervals = (1..<times.count).map { AttributeValueCoercion.number(in: times, at: $0, name: name, file: file) }
            .filter { $0 > 0 && $0.isFinite }
        return intervals.isEmpty ? nil : intervals.reduce(0, +) / Double(intervals.count)
    }

    private mutating func readShutter(from item: DICOMAttributeSource) throws {
        typealias Values = AttributeValueCoercion
        func number(_ name: String) -> AnyObject? { Values.numberValue(item, name, file: file) }

        for shutter in item.attributeArray(withName: "ShutterShape") ?? [] {
            if try ParsedValue.isEqual(shutter, toString: "RECTANGULAR") {
                attributes.shutter.enabled = true
                let columns = Self.shutterSide(from: number("ShutterLeftVerticalEdge"), to: number("ShutterRightVerticalEdge"))
                let rows = Self.shutterSide(from: number("ShutterUpperHorizontalEdge"), to: number("ShutterLowerHorizontalEdge"))
                attributes.shutter.rect = CGRect(x: columns.origin, y: rows.origin, width: columns.length, height: rows.length)
            } else if try ParsedValue.isEqual(shutter, toString: "CIRCULAR") {
                attributes.shutter.enabled = true
                // The DICOM centre is a one-based row and column. Both screen
                // and stored-pixel rendering use the same zero-based point.
                if let center = item.attributeArray(withName: "CenterofCircularShutter"), center.count == 2 {
                    let row = try ParsedValue.int(center[0])
                    let column = try ParsedValue.int(center[1])
                    attributes.shutter.circularCenter = CGPoint(x: CGFloat(column) - 1, y: CGFloat(row) - 1)
                }
                attributes.shutter.circularRadius = ParsedValue.cLong(Values.float(number("RadiusofCircularShutter")))
            } else if try ParsedValue.isEqual(shutter, toString: "POLYGONAL") {
                attributes.shutter.enabled = true
                let vertices = item.attributeArray(withName: "VerticesofthePolygonalShutter")
                attributes.shutter.polygon = []
                // DICOM vertices are one-based (row, column). The mask uses zero-based (x, y).
                var i = 0
                while i < (vertices?.count ?? 0) {
                    let row = try ParsedValue.int(vertices?[i])
                    let column = try ParsedValue.int(try ParsedValue.element(i + 1, of: vertices.map { $0 as NSArray }))
                    attributes.shutter.polygon?.append(CGPoint(x: CGFloat(column) - 1, y: CGFloat(row) - 1))
                    i += 2
                }
            } else {
                NSLog("Shutter not supported: %@", String(describing: shutter))
            }
        }
    }

    /// The columns, or the rows, a rectangular shutter leaves visible, as a
    /// zero-based origin and a length.
    ///
    /// DICOM PS3.3 C.7.6.11 (Display Shutter) states each edge as a column or
    /// a row of the image, whose first pixel is row 1, column 1, and does not
    /// say on which side of the edge its own pixels are. They are taken as
    /// visible, both edges included: a shutter from 1 to Columns and from 1 to
    /// Rows, the first and the last pixel there are, hides nothing. DCMTK
    /// keeps the four numbers and draws no rectangle from them.
    ///
    /// An edge that is not stated hides nothing on its side: the first is 1,
    /// and without the last the length is zero, which `readPixelDescription`
    /// replaces by the side of the image. No column or row is number 0: a pair
    /// of zeros is a pair of edges nobody filled in, not a hidden image.
    private static func shutterSide(from first: AnyObject?, to last: AnyObject?) -> (origin: CGFloat, length: CGFloat) {
        let start = first == nil ? 1 : CGFloat(AttributeValueCoercion.float(first))
        let end = CGFloat(AttributeValueCoercion.float(last))
        if start == 0 && end == 0 { return (0, 0) }
        return (start - 1, last == nil ? 0 : end - start + 1)
    }

    // MARK: - group 0020: position and orientation

    public mutating func readPlane(from item: DICOMAttributeSource) {
        typealias Values = AttributeValueCoercion

        if let ipp = item.attributeArray(withName: "ImagePositionPatient"), ipp.count >= 3 {
            attributes.geometry.originX = Values.number(in: ipp, at: 0, name: "ImagePositionPatient", file: file)
            attributes.geometry.originY = Values.number(in: ipp, at: 1, name: "ImagePositionPatient", file: file)
            attributes.geometry.originZ = Values.number(in: ipp, at: 2, name: "ImagePositionPatient", file: file)
            attributes.geometry.isOriginDefined = true
        } else if let ipv = item.attributeArray(withName: "ImagePositionVolume") {
            attributes.geometry.originX = Values.number(in: ipv, at: 0, name: "ImagePositionVolume", file: file)
            attributes.geometry.originY = Values.number(in: ipv, at: 1, name: "ImagePositionVolume", file: file)
            attributes.geometry.originZ = Values.number(in: ipv, at: 2, name: "ImagePositionVolume", file: file)
            attributes.geometry.isOriginDefined = true
        }

        if let iop = item.attributeArray(withName: "ImageOrientationPatient") {
            readCosines(iop, name: "ImageOrientationPatient")
        } else if let iov = item.attributeArray(withName: "ImageOrientationVolume") {
            readCosines(iov, name: "ImageOrientationVolume")
        }

        if item.attributeValue(withName: "ImageLaterality") != nil {
            attributes.acquisition.laterality = Values.stringValue(item, "ImageLaterality", file: file)
        }
        if attributes.acquisition.laterality == nil {
            attributes.acquisition.laterality = Values.stringValue(item, "Laterality", file: file)
        }

        // Drawn over the image, so it has to be text. The nested items of an
        // enhanced object (plane position and orientation) are read here too,
        // and they carry no Frame of Reference UID: taking their absence as a
        // nil wiped the object's own, and every frame lost its frame of
        // reference. Only a value that is there replaces it.
        if item.attributeValue(withName: "FrameofReferenceUID") != nil {
            attributes.acquisition.frameOfReferenceUID = Values.stringValue(item, "FrameofReferenceUID", file: file)
        }
    }

    /// Every value is read, as before, but only nine are kept: the orientation
    /// has nine places, and the Objective-C loop wrote any further value past
    /// its end, over the fields that follow it.
    mutating func readCosines(_ values: [Any], name: String) {
        for j in 0..<values.count {
            let value = AttributeValueCoercion.number(in: values, at: j, name: name, file: file)
            if j < 9 { attributes.geometry.orientation[j] = value }
        }
    }

    // MARK: - group 0028: the pixels

    public mutating func readPixelDescription(from item: DICOMAttributeSource) throws {
        typealias Values = AttributeValueCoercion
        func present(_ name: String) -> Bool { item.attributeValue(withName: name) != nil }
        func number(_ name: String) -> AnyObject? { Values.numberValue(item, name, file: file) }

        if present("PixelRepresentation") { attributes.pixels.isSigned = Values.int(number("PixelRepresentation")) != 0 }
        if present("BitsAllocated") { attributes.pixels.bitsAllocated = Int16(truncatingIfNeeded: Values.int(number("BitsAllocated"))) }

        // This is also called for nested items - pixel measures, pixel value
        // transformation, the functional groups - which carry no BitsStored of
        // their own, and -intValue on a nil attribute is 0. Assigning that
        // wiped the value the enclosing object had established. Only take one
        // that is actually there.
        if present("BitsStored") {
            attributes.pixels.bitsStored = Int16(truncatingIfNeeded: Values.int(number("BitsStored")))
        } else if (attributes.pixels.bitsAllocated == 32 && item.attributeValue(forKey: "7FE0,0008") != nil)
               || (attributes.pixels.bitsAllocated == 64 && item.attributeValue(forKey: "7FE0,0009") != nil) {
            // OF/OD store a complete IEEE sample and omit Bits Stored.
            attributes.pixels.bitsStored = attributes.pixels.bitsAllocated
        }

        // DICOM requires 1 <= BitsStored <= BitsAllocated, and files exist that
        // omit it or put it outside that range. The sign extension computes
        // 2^(bitsAllocated - bitsStored); on a 16 bit image a missing BitsStored
        // made that 2^16, which does not fit in the short it was stored in,
        // became zero, and the next line divided the pixels by it. Falling back
        // to the allocated width is what "every bit of the field is
        // significant" means, and it makes that difference zero so the
        // extension is skipped entirely.
        let pixels = attributes.pixels
        if pixels.bitsAllocated > 0 && (pixels.bitsStored <= 0 || pixels.bitsStored > pixels.bitsAllocated) {
            NSLog("*** BitsStored %d is out of range for BitsAllocated %d in %@: reading %d bits",
                  Int32(pixels.bitsStored), Int32(pixels.bitsAllocated), file ?? "(null)", Int32(pixels.bitsAllocated))
            attributes.pixels.bitsStored = pixels.bitsAllocated
        }

        if attributes.pixels.bitsStored == 8 && attributes.pixels.bitsAllocated == 16,
           try ParsedValue.isEqual(item.attributeValue(withName: "PhotometricInterpretation"), toString: "RGB") {
            attributes.pixels.bitsAllocated = 8
        }

        if present("RescaleIntercept") { attributes.rescale.intercept = Values.float(number("RescaleIntercept")) }
        if present("RescaleSlope") {
            attributes.rescale.slope = Values.float(number("RescaleSlope"))
            if attributes.rescale.slope == 0 { attributes.rescale.slope = 1 }
        }

        if present("Rows") { attributes.pixels.height = Int(Values.int(number("Rows"))) }
        if present("Columns") { attributes.pixels.width = Int(Values.int(number("Columns"))) }

        if let stored = context.databaseSize {
            databaseSizeUpdates.append(compareWithDatabase(stored))
        }

        if attributes.shutter.rect.size.width == 0 { attributes.shutter.rect.size.width = CGFloat(attributes.pixels.width) }
        if attributes.shutter.rect.size.height == 0 { attributes.shutter.rect.size.height = CGFloat(attributes.pixels.height) }

        // Window level and width, as the object states them. Whether the frame
        // is colour, which has no window, is known once it is decoded: the
        // image drops them then.
        if present("WindowCenter") { attributes.storedWindow.level = Values.float(number("WindowCenter")) }
        if present("WindowWidth") { attributes.storedWindow.width = Values.float(number("WindowWidth")) }
        // The function is that of the window beside it: the window of a frame
        // that states none is a straight one, whatever the object's own says.
        if present("WindowCenter") || present("WindowWidth") {
            let function = Values.stringValue(item, "VOILUTFunction", file: file)?.trimmingCharacters(in: .whitespaces)
            attributes.storedWindow.isSigmoid = function == "SIGMOID"
        }
        if attributes.storedWindow.width < 0 { attributes.storedWindow.width = -attributes.storedWindow.width }

        try readRescaleType(from: item)
        readDoseScaling(from: item)

        if present("PlanarConfiguration") { attributes.pixels.planarConfiguration = Int(Values.int(number("PlanarConfiguration"))) }

        // Pixel spacing, or the imager's when the object states no other.
        if !attributes.geometry.pixelSpacingFromUltrasoundRegions {
            if let spacing = item.attributeArray(withName: "PixelSpacing"), !spacing.isEmpty {
                readSpacing(spacing)
            } else if let spacing = item.attributeArray(withName: "ImagerPixelSpacing"), !spacing.isEmpty {
                readSpacing(spacing)
            }
        }

        try readUltrasoundRegions(from: item)

        // Pixel aspect ratio.
        if !attributes.geometry.pixelSpacingFromUltrasoundRegions {
            let ratio = item.attributeArray(withName: "PixelAspectRatio")
            if let ratio, ratio.count >= 2 {
                let ratioX = try ParsedValue.double(ratio[0])
                let ratioY = try ParsedValue.double(ratio[1])
                if ratioY != 0 { attributes.geometry.pixelRatio = ratioX / ratioY }
            } else if attributes.geometry.pixelSpacingX != attributes.geometry.pixelSpacingY {
                if attributes.geometry.pixelSpacingY != 0 && attributes.geometry.pixelSpacingX != 0 {
                    attributes.geometry.pixelRatio = attributes.geometry.pixelSpacingY / attributes.geometry.pixelSpacingX
                }
            }
        }

        // -rangeOfString: sent to nil answers {0, 0}, and 0 is not NSNotFound,
        // so an object that states no Photometric Interpretation was read as
        // though it said PALETTE. This is also called for the nested items of an
        // enhanced object - pixel measures, the plane position, the frame's VOI
        // LUT - and none of those carries one, so the first nested item turned
        // isRGB on for good.
        let photometricInterpretation = Values.stringValue(item, "PhotometricInterpretation", file: file)
        if let photometricInterpretation, !photometricInterpretation.isEmpty,
           (photometricInterpretation as NSString).range(of: "PALETTE").location != NSNotFound {
            // The parser expands the palette to colour.
            attributes.pixels.isRGB = true
        }
    }

    /// Pixel Spacing is row spacing (y) then column spacing (x); a single
    /// value is both.
    mutating func readSpacing(_ spacing: [Any]) {
        if spacing.count >= 2 {
            attributes.geometry.pixelSpacingY = AttributeValueCoercion.number(in: spacing, at: 0, name: "PixelSpacing", file: file)
            attributes.geometry.pixelSpacingX = AttributeValueCoercion.number(in: spacing, at: 1, name: "PixelSpacing", file: file)
        } else if spacing.count >= 1 {
            attributes.geometry.pixelSpacingY = AttributeValueCoercion.number(in: spacing, at: 0, name: "PixelSpacing", file: file)
            attributes.geometry.pixelSpacingX = AttributeValueCoercion.number(in: spacing, at: 0, name: "PixelSpacing", file: file)
        }
    }

    /// A Rescale Type other than US names the unit of the rescaled values.
    /// US, unspecified, names none: it is remembered until another item
    /// states a unit, and `settleRescaleType` then leaves the image without one.
    ///
    /// This is also called for the nested items of an enhanced object - pixel
    /// measures, the plane position, the frame's VOI LUT - and most of them
    /// carry no Rescale Type. Taking its absence as an empty one erased the
    /// unit the shared Pixel Value Transformation item had stated, and every
    /// frame lost it. Only a value that is there, and not empty, replaces it.
    mutating func readRescaleType(from item: DICOMAttributeSource) throws {
        let value = item.attributeValue(withName: "RescaleType")
        if try ParsedValue.isEqual(value, toString: PixelValueUnit.unspecified) {
            statesUnspecifiedRescaleType = true
            return
        }
        let type = PixelValueUnit.named(value as? String ?? "")
        guard !type.isEmpty else { return }
        attributes.rescale.rescaleType = type
        statesUnspecifiedRescaleType = false
        namesUnit = true
    }

    /// The unit of the image's values, settled once every group is read: the
    /// one the object states, none for an object that says they are
    /// unspecified, and for an object that states no Rescale Type the unit
    /// its kind implies (see `PixelValueUnit.settled`). The rescale type is
    /// never left nil, so nothing that writes it finds a missing text.
    mutating func settleRescaleType(of dataset: DICOMAttributeSource) {
        let multiEnergy = (dataset.attributeValue(forKey: "0018,9361") as? String)?.trimmingCharacters(in: .whitespaces).uppercased()
        let description = PixelValueUnit.Description(
            sopClassUID: attributes.acquisition.sopClassUID,
            imageType: attributes.acquisition.imageType,
            statesRescale: dataset.attributeValue(withName: "RescaleIntercept") != nil && dataset.attributeValue(withName: "RescaleSlope") != nil,
            isMultiEnergy: multiEnergy == "YES")
        let stated = statesUnspecifiedRescaleType ? PixelValueUnit.unspecified : attributes.rescale.rescaleType
        attributes.rescale.rescaleType = PixelValueUnit.settled(stated: stated, of: description)
    }

    /// A dose grid (RT Dose, PS 3.3 C.8.8.3) stores integers: the dose of a
    /// point is its stored value times Dose Grid Scaling, in the unit Dose
    /// Units names, GY or RELATIVE. The scaling is the grid's rescale slope,
    /// with no intercept; a relative dose has no unit to show.
    mutating func readDoseScaling(from item: DICOMAttributeSource) {
        guard item.attributeValue(withName: "DoseGridScaling") != nil else { return }
        let scaling = AttributeValueCoercion.float(AttributeValueCoercion.numberValue(item, "DoseGridScaling", file: file))
        guard scaling.isFinite, scaling > 0 else { return }
        attributes.rescale.slope = scaling
        attributes.rescale.intercept = 0
        let units = (item.attributeValue(withName: "DoseUnits") as? String)?.trimmingCharacters(in: .whitespaces).uppercased()
        attributes.rescale.rescaleType = units == "GY" ? "Gy" : ""
        statesUnspecifiedRescaleType = false
        namesUnit = true
    }

    /// A difference between the file's size and the database's is logged, and
    /// the file's size is written back; pixels going into the series' buffer
    /// keep to the size the buffer was made for.
    mutating func compareWithDatabase(_ stored: (height: Int32, width: Int32)) -> [String: Int32] {
        var size: [String: Int32] = [:]
        let unknown = ImageAttributeReadingContext.unknownDatabaseSize
        if stored.height != 0 && Int(stored.height) != attributes.pixels.height {
            if stored.height != unknown {
                NSLog("******* [[imageObj valueForKey:@'height'] intValue] != height - %d versus %d", stored.height, Int32(truncatingIfNeeded: attributes.pixels.height))
            }
            size["height"] = Int32(truncatingIfNeeded: attributes.pixels.height)
            if attributes.pixels.height > Int(stored.height) && context.hasExternallyOwnedPixels {
                attributes.pixels.height = Int(stored.height)
            }
        }
        if stored.width != 0 && Int(stored.width) != attributes.pixels.width {
            if stored.width != unknown {
                NSLog("******* [[imageObj valueForKey:@'width'] intValue] != width - %d versus %d", stored.width, Int32(truncatingIfNeeded: attributes.pixels.width))
            }
            size["width"] = Int32(truncatingIfNeeded: attributes.pixels.width)
            if attributes.pixels.width > Int(stored.width) && context.hasExternallyOwnedPixels {
                attributes.pixels.width = Int(stored.width)
            }
        }
        return size
    }

    // MARK: - ultrasound regions

    mutating func readUltrasoundRegions(from item: DICOMAttributeSource) throws {
        let lookup = item.sequence(named: "SequenceofUltrasoundRegions")
        if case .absent = lookup { return }
        attributes.ultrasoundRegions = []
        guard context.readsUltrasoundRegions else { return }

        guard case .items(let regions) = lookup else {
            if case .notASequence(let attribute) = lookup {
                throw AttributeReadException.unrecognizedSelector("sequence", sentTo: attribute)
            }
            return
        }
        for sequenceItem in regions {
            func int(_ name: String) throws -> Int32 { try ParsedValue.int(sequenceItem.attributeValue(withName: name)) }
            func double(_ name: String) throws -> Double { try ParsedValue.double(sequenceItem.attributeValue(withName: name)) }

            var region = UltrasoundRegion()
            region.regionSpatialFormat = try int("RegionSpatialFormat")
            region.regionDataType = try int("RegionDataType")
            region.regionFlags = try int("RegionFlags")
            region.regionLocationMinX0 = try int("RegionLocationMinX0")
            region.regionLocationMinY0 = try int("RegionLocationMinY0")
            region.regionLocationMaxX1 = try int("RegionLocationMaxX1")
            region.regionLocationMaxY1 = try int("RegionLocationMaxY1")
            region.referencePixelX0 = try int("ReferencePixelX0")
            region.isReferencePixelX0Present = sequenceItem.attributeValue(withName: "ReferencePixelX0") != nil
            region.referencePixelY0 = try int("ReferencePixelY0")
            region.isReferencePixelY0Present = sequenceItem.attributeValue(withName: "ReferencePixelY0") != nil
            region.physicalUnitsXDirection = try int("PhysicalUnitsXDirection")
            region.physicalUnitsYDirection = try int("PhysicalUnitsYDirection")
            region.refPixelPhysicalValueX = try double("ReferencePixelPhysicalValueX")
            region.refPixelPhysicalValueY = try double("ReferencePixelPhysicalValueY")
            region.physicalDeltaX = try double("PhysicalDeltaX")
            region.physicalDeltaY = try double("PhysicalDeltaY")
            region.dopplerCorrectionAngle = try double("DopplerCorrectionAngle")

            // Only centimetres, and only for a 2D region, give the pixel spacing.
            if region.physicalUnitsXDirection == 3 && region.physicalUnitsYDirection == 3 && region.regionSpatialFormat == 1 {
                if region.physicalDeltaX != 0 && region.physicalDeltaY != 0 {
                    attributes.geometry.pixelSpacingX = abs(region.physicalDeltaX) * 10.0
                    attributes.geometry.pixelSpacingY = abs(region.physicalDeltaY) * 10.0
                    attributes.geometry.pixelSpacingFromUltrasoundRegions = true
                }
            }
            attributes.ultrasoundRegions?.append(region)
        }
    }

    // MARK: - ophthalmic frame location

    public mutating func readOphthalmicLocation(from item: DICOMAttributeSource) throws {
        if let referenced = item.attributeValue(withName: "ReferencedSOPInstanceUID") {
            attributes.acquisition.referencedSOPInstanceUID = referenced as? String
        }
        // Every value of the attribute: reading its first value alone and
        // asking that number for a count raised, and the frame did not load.
        if let coordinates = item.attributeArray(withName: "ReferenceCoordinates"), coordinates.count >= 4 {
            for k in 0..<4 {
                attributes.acquisition.referenceCoordinates[k] = try ParsedValue.float(coordinates[k])
            }
        }
    }
}
