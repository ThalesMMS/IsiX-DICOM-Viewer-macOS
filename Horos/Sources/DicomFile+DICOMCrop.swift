/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation

/// A rectangle of an image written as a new, derived instance. DCMTK reads and
/// writes the file through the adapter; the geometry is CroppedImageGeometry's.
@objc(DICOMCrop) @implementation extension DicomFile {

    @objc(writeCropOfFile:toPath:column:row:width:height:seriesUID:seriesNumber:error:)
    class func writeCrop(ofFile source: String!, toPath destination: String!, column: Int32, row: Int32,
                         width: Int32, height: Int32, seriesUID: String!, seriesNumber: Int32) throws {
        let file = HorosObjCException.locked(DCMPixParsedFileCache.lock) { try? IsiXDCMTKFile.file(atPath: source) }
        guard let file else {
            throw cropFailure("\(((source ?? "") as NSString).lastPathComponent) could not be read")
        }
        let dataset = file.dataset

        // Encapsulated pixel data is a codec's business, not a memcpy's. Say so
        // rather than writing a file whose pixels are a compressed stream cut in half.
        if file.originalTransferSyntaxIsEncapsulated {
            throw cropFailure("that image is compressed; decompress it before cropping")
        }

        var rows: UInt16 = 0, columns: UInt16 = 0, allocated: UInt16 = 0, samples: UInt16 = 1
        guard dataset.getUInt16(&rows, forTag: DicomFileTag.rows, index: 0),
              dataset.getUInt16(&columns, forTag: DicomFileTag.columns, index: 0),
              dataset.getUInt16(&allocated, forTag: DicomFileTag.bitsAllocated, index: 0) else {
            throw cropFailure("that image does not say how big it is")
        }
        dataset.getUInt16(&samples, forTag: DicomFileTag.samplesPerPixel, index: 0)
        if samples < 1 { samples = 1 }
        if allocated != 8 && allocated != 16 {
            throw cropFailure("\(allocated) bits per sample is not handled here")
        }
        // Two or four pixels share their color samples in native 4:2:2 and
        // 4:2:0 data, which has fewer bytes than samples per pixel says.
        let photometric = dataset.firstString(forTag: DicomFileTag.photometricInterpretation).map { String(decoding: $0, as: UTF8.self) } ?? ""
        if photometric.contains("_422") || photometric.contains("_420") {
            throw cropFailure(String(format: NSLocalizedString("The colors of this image are shared between neighboring pixels (%@), and a crop cannot be cut out of it.",
                                                               comment: "Export Cropped Series: why an image is refused; the photometric interpretation"),
                                     photometric.trimmingCharacters(in: .whitespaces)))
        }
        var planar: UInt16 = 0
        dataset.getUInt16(&planar, forTag: CropTag.planarConfiguration, index: 0)

        let inside = CroppedImageGeometry.rectangleInside(columns: Int(columns), rows: Int(rows), column: Int(column),
                                                          row: Int(row), width: Int(width), height: Int(height))
        let left = Int(inside[0].int32Value), top = Int(inside[1].int32Value)
        let cropWidth = Int(inside[2].int32Value), cropHeight = Int(inside[3].int32Value)
        if cropWidth <= 0 || cropHeight <= 0 {
            throw cropFailure("that rectangle is outside the image")
        }

        guard let pixels = dataset.bytes(forTag: DicomFileTag.pixelData) else {
            throw cropFailure("that file has no pixel data")
        }
        let rectangle = CropRectangle(column: left, row: top, width: cropWidth, height: cropHeight)
        guard let cropped = pixels.withUnsafeBytes({
            CroppedImageGeometry.samples($0, columns: Int(columns), rows: Int(rows), bytesPerSample: Int(allocated / 8),
                                         samples: Int(samples), planar: samples > 1 && planar == 1, rectangle: rectangle)
        }) else { throw cropFailure("the pixel data is shorter than one frame") }

        // The new first pixel is somewhere else, and everything measured against this
        // image depends on saying so.
        if let position = numbers(DicomFileTag.imagePositionPatient, in: dataset),
           let moved = croppedPosition(position, orientation: numbers(DicomFileTag.imageOrientationPatient, in: dataset),
                                       spacing: numbers(DicomFileTag.pixelSpacing, in: dataset), to: rectangle) {
            put(moved, DicomFileTag.imagePositionPatient, in: dataset)
        }
        try movePositionsOfFrames(in: dataset, to: rectangle)
        cropUltrasoundRegions(in: dataset, to: rectangle)
        moveShutter(in: dataset, to: rectangle)
        // The overlays have the size of the whole image, and what they draw
        // outside the rectangle would still be in the file.
        for group in stride(from: UInt16(0x6000), through: 0x601E, by: 2) { dataset.removeAllElements(ofGroup: group) }

        _ = try? dataset.putUInt16(UInt16(truncatingIfNeeded: cropHeight), forTag: DicomFileTag.rows)
        _ = try? dataset.putUInt16(UInt16(truncatingIfNeeded: cropWidth), forTag: DicomFileTag.columns)
        _ = try? dataset.putBytes(cropped, forTag: DicomFileTag.pixelData)

        // A derived instance, with the original named as its source, and its own
        // identity: the same identifiers would make it the original as far as any
        // other reader is concerned.
        let sourceClass = dataset.firstString(forTag: DicomFileTag.sopClassUID) ?? Data()
        let sourceInstance = dataset.firstString(forTag: DicomFileTag.sopInstanceUID) ?? Data()
        let newInstance = IsiXDCMTKFile.generateUID(root: .instance)
        put(newInstance, DicomFileTag.sopInstanceUID, in: dataset)
        if let seriesUID, !seriesUID.isEmpty { put(seriesUID, DicomFileTag.seriesInstanceUID, in: dataset) }
        put(String(format: "%d", seriesNumber), DicomFileTag.seriesNumber, in: dataset)
        put("DERIVED\\SECONDARY", DicomFileTag.imageType, in: dataset)
        put(String(format: "Cropped to %d x %d at (%d, %d) of %u x %u", Int32(cropWidth), Int32(cropHeight),
                   Int32(left), Int32(top), UInt32(columns), UInt32(rows)), DicomFileTag.derivationDescription, in: dataset)
        put(String(format: "Cropped %d x %d", Int32(cropWidth), Int32(cropHeight)), DicomFileTag.seriesDescription,
            in: dataset)

        if let reference = try? dataset.findOrCreateItem(at: -2, ofSequence: DicomFileTag.sourceImageSequence) {
            put(sourceClass, DicomFileTag.referencedSOPClassUID, in: reference)
            put(sourceInstance, DicomFileTag.referencedSOPInstanceUID, in: reference)
        }
        put(newInstance, DicomFileTag.mediaStorageSOPInstanceUID, in: file.metaInfo)

        do {
            try HorosObjCException.lockedThrowing(DCMPixParsedFileCache.lock) {
                try file.write(toPath: destination ?? "", transferSyntax: "1.2.840.10008.1.2.1", removingPadding: false)
            }
        } catch {
            let text = ((error as NSError).userInfo[IsiXDCMTKConditionTextKey] as? String) ?? error.localizedDescription
            throw cropFailure("the cropped file could not be written (\(text))")
        }
    }

    /// The numbers of `tag`, or nil when it is absent or empty.
    private static func numbers(_ tag: UInt32, in item: IsiXDCMTKItem) -> [NSNumber]? {
        guard let text = dicomFileString(item.stringArray(forTag: tag), .utf8), text.length > 0 else { return nil }
        return text.components(separatedBy: "\\").map { NSNumber(value: ($0 as NSString).doubleValue) }
    }

    /// The position of the rectangle's first pixel, as the file states it.
    private static func croppedPosition(_ position: [NSNumber], orientation: [NSNumber]?, spacing: [NSNumber]?,
                                        to rectangle: CropRectangle) -> String? {
        guard let orientation, let spacing,
              let moved = CroppedImageGeometry.position(position: position, orientation: orientation, spacing: spacing,
                                                        column: rectangle.column, row: rectangle.row), moved.count == 3 else { return nil }
        return String(format: "%.6f\\%.6f\\%.6f", moved[0].doubleValue, moved[1].doubleValue, moved[2].doubleValue)
    }

    /// Moves the position each frame has in the functional groups of an
    /// enhanced object, by the orientation and the spacing of that frame, and
    /// that of each detector of a nuclear medicine object. Fails when a frame
    /// has a position that cannot be moved: it would place the crop where the
    /// whole image was.
    private static func movePositionsOfFrames(in dataset: IsiXDCMTKItem, to rectangle: CropRectangle) throws {
        let shared = dataset.item(at: 0, ofSequence: DicomFileTag.sharedFunctionalGroupsSequence)
        let frames = items(of: DicomFileTag.perFrameFunctionalGroupsSequence, in: dataset)
        let unplaced = NSLocalizedString("The position of a frame of this file cannot be worked out for the crop: its orientation or its pixel spacing is missing.",
                                         comment: "Export Cropped Series: why a multiframe file is refused")

        for (positions, position, orientations, orientation) in [
            (DicomFileTag.planePositionSequence, DicomFileTag.imagePositionPatient,
             DicomFileTag.planeOrientationSequence, DicomFileTag.imageOrientationPatient),
            (DicomFileTag.planePositionVolumeSequence, DicomFileTag.imagePositionVolume,
             DicomFileTag.planeOrientationVolumeSequence, DicomFileTag.imageOrientationVolume)] {

            /// The position of `item` for `frame`, whose own groups come before the shared ones.
            func movedPosition(of item: IsiXDCMTKItem, for frame: IsiXDCMTKItem?) throws -> String? {
                guard let place = numbers(position, in: item) else { return nil }
                func value(_ tag: UInt32, _ sequence: UInt32) -> [NSNumber]? {
                    for group in [frame, shared] {
                        if let item = group?.item(at: 0, ofSequence: sequence), let found = numbers(tag, in: item) { return found }
                    }
                    return numbers(tag, in: dataset)
                }
                guard let text = croppedPosition(place, orientation: value(orientation, orientations),
                                                 spacing: value(DicomFileTag.pixelSpacing, CropTag.pixelMeasuresSequence), to: rectangle) else {
                    throw cropFailure(unplaced)
                }
                return text
            }

            var inheriting: [IsiXDCMTKItem?] = []
            for frame in frames {
                if let own = frame.item(at: 0, ofSequence: positions), let text = try movedPosition(of: own, for: frame) {
                    put(text, position, in: own)
                } else {
                    inheriting.append(frame)
                }
            }
            if let common = shared?.item(at: 0, ofSequence: positions) {
                // One position for every frame, which stays one only if it moves alike for all of them.
                let places = Set(try (inheriting.isEmpty ? [nil] : inheriting).map { try movedPosition(of: common, for: $0) })
                guard places.count == 1, let place = places.first else { throw cropFailure(unplaced) }
                if let place { put(place, position, in: common) }
            }
        }

        for detector in items(of: CropTag.detectorInformationSequence, in: dataset) {
            if let position = numbers(DicomFileTag.imagePositionPatient, in: detector),
               let text = croppedPosition(position, orientation: numbers(DicomFileTag.imageOrientationPatient, in: detector),
                                          spacing: numbers(DicomFileTag.pixelSpacing, in: dataset), to: rectangle) {
                put(text, DicomFileTag.imagePositionPatient, in: detector)
            }
        }
    }

    /// The calibrated regions of an ultrasound image, in pixels of the crop.
    /// Those outside the rectangle go, or a measure would take their scale.
    private static func cropUltrasoundRegions(in dataset: IsiXDCMTKItem, to rectangle: CropRectangle) {
        let sequence = CropTag.ultrasoundRegions
        var left = 0
        for (index, item) in items(of: sequence, in: dataset).enumerated().reversed() {
            func value(_ tag: UInt32) -> Int? { numbers(tag, in: item)?.first?.intValue }
            guard let minX = value(CropTag.regionMinX), let minY = value(CropTag.regionMinY),
                  let maxX = value(CropTag.regionMaxX), let maxY = value(CropTag.regionMaxY),
                  let region = CroppedUltrasoundRegion(minX: minX, minY: minY, maxX: maxX, maxY: maxY,
                                                       referenceX: value(CropTag.regionReferenceX),
                                                       referenceY: value(CropTag.regionReferenceY)).cropped(to: rectangle) else {
                dataset.removeItem(at: index, ofSequence: sequence)
                continue
            }
            left += 1
            for (tag, value) in [(CropTag.regionMinX, region.minX), (CropTag.regionMinY, region.minY),
                                 (CropTag.regionMaxX, region.maxX), (CropTag.regionMaxY, region.maxY),
                                 (CropTag.regionReferenceX, region.referenceX), (CropTag.regionReferenceY, region.referenceY)] {
                if let value { put(String(value), tag, in: item) }
            }
        }
        if left == 0 { dataset.removeElement(forTag: sequence) }
    }

    /// The display shutter hides what is outside a shape given in pixels of
    /// the image: the edges of a rectangle, the centre of a circle and the
    /// vertices of a polygon, these two as row and column.
    private static func moveShutter(in dataset: IsiXDCMTKItem, to rectangle: CropRectangle) {
        for (tag, offsets) in [(0x0018_1602, [rectangle.column]), (0x0018_1604, [rectangle.column]),
                               (0x0018_1606, [rectangle.row]), (0x0018_1608, [rectangle.row]),
                               (0x0018_1610, [rectangle.row, rectangle.column]),
                               (0x0018_1620, [rectangle.row, rectangle.column])] as [(UInt32, [Int])] {
            guard let values = numbers(tag, in: dataset) else { continue }
            put(values.enumerated().map { String($1.intValue - offsets[$0 % offsets.count]) }.joined(separator: "\\"), tag, in: dataset)
        }
    }

    private static func items(of sequence: UInt32, in item: IsiXDCMTKItem) -> [IsiXDCMTKItem] {
        var items: [IsiXDCMTKItem] = []
        while let next = item.item(at: items.count, ofSequence: sequence) { items.append(next) }
        return items
    }

    private static func cropFailure(_ reason: String) -> NSError {
        NSError(domain: "HorosCrop", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
    }

    /// Sets `tag` of `item` to a text, as putAndInsertString does with its C string.
    private static func put(_ text: String, _ tag: UInt32, in item: IsiXDCMTKItem) {
        text.withCString { _ = try? item.putString($0, forTag: tag) }
    }

    /// The same with the bytes of a value read from the file, up to its first NUL.
    private static func put(_ bytes: Data, _ tag: UInt32, in item: IsiXDCMTKItem) {
        var terminated = bytes
        terminated.append(0)
        terminated.withUnsafeBytes { raw in
            _ = try? item.putString(raw.bindMemory(to: CChar.self).baseAddress!, forTag: tag)
        }
    }
}

/// The attributes only the crop reads.
private enum CropTag {
    static let planarConfiguration: UInt32 = 0x0028_0006
    static let pixelMeasuresSequence: UInt32 = 0x0028_9110
    static let detectorInformationSequence: UInt32 = 0x0054_0022
    static let ultrasoundRegions: UInt32 = 0x0018_6011
    static let regionMinX: UInt32 = 0x0018_6018
    static let regionMinY: UInt32 = 0x0018_601A
    static let regionMaxX: UInt32 = 0x0018_601C
    static let regionMaxY: UInt32 = 0x0018_601E
    static let regionReferenceX: UInt32 = 0x0018_6020
    static let regionReferenceY: UInt32 = 0x0018_6022
}
