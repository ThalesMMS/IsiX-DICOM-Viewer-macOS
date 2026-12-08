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
import IsiXDICOMFile

/// Whether a DICOM object can be handed to the incoming indexer and the
/// thumbnail stack without a divide-by-zero.
///
/// Detection, enhanced functional-group reading and the thumbnail gate are
/// separate answers. The manufacturer string is metadata: it is never a reason
/// to accept or refuse a file. The 2019 Bruker report crashed on a zero
/// divisor while building a series icon, not because the vendor wrote the
/// pixels.
@objc(HorosEnhancedImportAssessment)
public final class EnhancedImportAssessment: NSObject {
    @objc public let detectedDICOM: Bool
    @objc public let sopClassUID: String?
    @objc public let isEnhanced: Bool
    @objc public let frames: Int
    @objc public let rows: Int
    @objc public let columns: Int
    @objc public let bitsAllocated: Int
    @objc public let bitsStored: Int
    @objc public let samplesPerPixel: Int
    @objc public let pixelDataBytes: Int
    @objc public let expectedPixelBytes: Int
    @objc public let pixelSpacingX: Double
    @objc public let pixelSpacingY: Double
    @objc public let hasSharedFunctionalGroups: Bool
    @objc public let hasPerFrameFunctionalGroups: Bool
    @objc public let manufacturer: String?
    @objc public let transferSyntaxUID: String?
    @objc public let recordedError: String?
    @objc public let incompatibilityReasons: [String]
    @objc public let thumbnailCompatible: Bool
    @objc public let mayMergeIntoIncoming: Bool

    @objc public init(detectedDICOM: Bool,
                      sopClassUID: String?,
                      isEnhanced: Bool,
                      frames: Int,
                      rows: Int,
                      columns: Int,
                      bitsAllocated: Int,
                      bitsStored: Int,
                      samplesPerPixel: Int,
                      pixelDataBytes: Int,
                      expectedPixelBytes: Int,
                      pixelSpacingX: Double,
                      pixelSpacingY: Double,
                      hasSharedFunctionalGroups: Bool,
                      hasPerFrameFunctionalGroups: Bool,
                      manufacturer: String?,
                      transferSyntaxUID: String?,
                      recordedError: String?,
                      incompatibilityReasons: [String],
                      thumbnailCompatible: Bool,
                      mayMergeIntoIncoming: Bool) {
        self.detectedDICOM = detectedDICOM
        self.sopClassUID = sopClassUID
        self.isEnhanced = isEnhanced
        self.frames = frames
        self.rows = rows
        self.columns = columns
        self.bitsAllocated = bitsAllocated
        self.bitsStored = bitsStored
        self.samplesPerPixel = samplesPerPixel
        self.pixelDataBytes = pixelDataBytes
        self.expectedPixelBytes = expectedPixelBytes
        self.pixelSpacingX = pixelSpacingX
        self.pixelSpacingY = pixelSpacingY
        self.hasSharedFunctionalGroups = hasSharedFunctionalGroups
        self.hasPerFrameFunctionalGroups = hasPerFrameFunctionalGroups
        self.manufacturer = manufacturer
        self.transferSyntaxUID = transferSyntaxUID
        self.recordedError = recordedError
        self.incompatibilityReasons = incompatibilityReasons
        self.thumbnailCompatible = thumbnailCompatible
        self.mayMergeIntoIncoming = mayMergeIntoIncoming
        super.init()
    }
}

/// Isolated detection, enhanced read and thumbnail/incoming gate for a DICOM
/// file. The incoming scanner asks this before moving a file into the indexed
/// store; the thumbnail path must not be the first thing to notice a zero size.
@objc(HorosEnhancedImportTriage)
public final class EnhancedImportTriage: NSObject {

    private static let enhancedSOPClasses: Set<String> = [
        "1.2.840.10008.5.1.4.1.1.2.1",
        "1.2.840.10008.5.1.4.1.1.2.2",
        "1.2.840.10008.5.1.4.1.1.4.1",
        "1.2.840.10008.5.1.4.1.1.4.2",
        "1.2.840.10008.5.1.4.1.1.4.4",
        "1.2.840.10008.5.1.4.1.1.128",
        "1.2.840.10008.5.1.4.1.1.130",
        "1.2.840.10008.5.1.4.1.1.6.2",
        "1.2.840.10008.5.1.4.1.1.12.1.1",
        "1.2.840.10008.5.1.4.1.1.12.2.1"
    ]

    @objc(detectDICOMAtPath:)
    public static func detectDICOM(atPath path: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else {
            return false
        }
        return hasDICOMPreamble(data)
    }

    /// Storage classes that carry no picture of their own and are stored as
    /// such: encapsulated PDF/CDA, presentation states, radiotherapy, waveforms.
    static let nonPixelStorageClasses: [String] = [
        "1.2.840.10008.5.1.4.1.1.104.",   // encapsulated PDF, CDA
        "1.2.840.10008.5.1.4.1.1.11.",    // presentation states
        "1.2.840.10008.5.1.4.1.1.481.",   // radiotherapy
        "1.2.840.10008.5.1.4.1.1.9.",     // waveforms
    ]

    /// Classes without a picture whose UIDs are no prefix: raw data and the spatial registration
    /// family, which a CT processed on a vendor post-processing workstation carries beside its
    /// slices. Matched exactly, so a segmentation (…66.4, …66.7), which has pixels, is judged
    /// by its frames (segmentationStorage).
    static let nonPixelStorageExact: Set<String> = [
        "1.2.840.10008.5.1.4.1.1.66",     // raw data
        "1.2.840.10008.5.1.4.1.1.66.1",   // spatial registration
        "1.2.840.10008.5.1.4.1.1.66.2",   // spatial fiducials
        "1.2.840.10008.5.1.4.1.1.66.3",   // deformable spatial registration
    ]

    /// Segmentation Storage and Label Map Segmentation Storage. Their frames
    /// are labels laid over the series they reference, not pictures: a
    /// BINARY one has one bit per pixel, which no image of the pixel stack
    /// has, and is kept for what it is. A frame without a size is still refused.
    static let segmentationStorage: Set<String> = [
        "1.2.840.10008.5.1.4.1.1.66.4",   // segmentation
        "1.2.840.10008.5.1.4.1.1.66.7",   // label map segmentation
    ]

    /// A Part 10 file in Deflated Explicit VR Little Endian. Neither this gate
    /// nor GDCM's scanner reads its dataset, and it used to be called "not
    /// DICOM" - moved aside, or deleted with DELETEFILELISTENER. The
    /// incoming scan hands it to the decompression helper instead, which
    /// inflates it to Explicit VR Little Endian and puts it back in INCOMING.
    @objc(isDeflatedDICOMAtPath:)
    public static func isDeflatedDICOM(atPath path: String) -> Bool {
        DICOMTriageFile(path: path).isDeflated
    }

    @objc(assessPath:)
    public static func assessPath(_ path: String) -> EnhancedImportAssessment {
        assess(DICOMTriageFile(path: path))
    }

    /// The assessment of a file another triage may also be reading.
    static func assess(_ file: DICOMTriageFile) -> EnhancedImportAssessment {
        guard let data = file.data, hasDICOMPreamble(data), let parsed = file.parsed else {
            if file.isDeflated {
                // DICOM, but not readable here until it is inflated.
                let text = "is deflated, and is indexed once the decompression helper has inflated it"
                return EnhancedImportAssessment(
                    detectedDICOM: true, sopClassUID: nil, isEnhanced: false,
                    frames: 0, rows: 0, columns: 0, bitsAllocated: 0, bitsStored: 0,
                    samplesPerPixel: 0, pixelDataBytes: 0, expectedPixelBytes: 0,
                    pixelSpacingX: 0, pixelSpacingY: 0,
                    hasSharedFunctionalGroups: false, hasPerFrameFunctionalGroups: false,
                    manufacturer: nil, transferSyntaxUID: DICOMTriageMetadata.deflatedTransferSyntax,
                    recordedError: text, incompatibilityReasons: [text],
                    thumbnailCompatible: false, mayMergeIntoIncoming: false)
            }
            return EnhancedImportAssessment(
                detectedDICOM: false, sopClassUID: nil, isEnhanced: false,
                frames: 0, rows: 0, columns: 0, bitsAllocated: 0, bitsStored: 0,
                samplesPerPixel: 0, pixelDataBytes: 0, expectedPixelBytes: 0,
                pixelSpacingX: 0, pixelSpacingY: 0,
                hasSharedFunctionalGroups: false, hasPerFrameFunctionalGroups: false,
                manufacturer: nil, transferSyntaxUID: nil,
                recordedError: "was not recognised as DICOM",
                incompatibilityReasons: ["was not recognised as DICOM"],
                thumbnailCompatible: false, mayMergeIntoIncoming: false)
        }

        let sop = parsed.string(group: 0x0008, element: 0x0016)
        let frames = max(parsed.int(group: 0x0028, element: 0x0008) ?? 1, 1)
        let rows = parsed.int(group: 0x0028, element: 0x0010) ?? 0
        let columns = parsed.int(group: 0x0028, element: 0x0011) ?? 0
        let bitsAllocated = parsed.int(group: 0x0028, element: 0x0100) ?? 0
        let bitsStored = parsed.int(group: 0x0028, element: 0x0101) ?? bitsAllocated
        let samples = max(parsed.int(group: 0x0028, element: 0x0002) ?? 1, 1)
        let spacing = parsed.pixelSpacing
        let pixelBytes = parsed.pixelDataBytes
        // Native YBR_FULL_422 stores two samples per pixel of the three it declares.
        let storedSamples = DICOMImportRules.storedSamplesPerPixel(
            samples, photometricInterpretation: parsed.string(group: 0x0028, element: 0x0004))
        var expected = 1
        var sizeOverflow = false
        for factor in [rows, columns, frames, bitsAllocated / 8, storedSamples] {
            let product = expected.multipliedReportingOverflow(by: factor)
            if product.overflow { sizeOverflow = true; expected = 0; break }
            expected = product.partialValue
        }
        let shared = parsed.contains(group: 0x5200, element: 0x9229)
        let perFrame = parsed.contains(group: 0x5200, element: 0x9230)
        let enhanced = shared || enhancedSOPClasses.contains(sop ?? "")
        let manufacturer = parsed.string(group: 0x0008, element: 0x0070)

        var reasons: [String] = []
        var error: String?

        let structuredReport = sop?.hasPrefix("1.2.840.10008.5.1.4.1.1.88.") == true
        // Objects the application keeps without a pixel thumbnail: SR, encapsulated
        // PDF, presentation states, radiotherapy, waveforms, raw data and spatial
        // registrations. The DICOM reader accepts them; refusing them here for having
        // no image size kept a valid encapsulated PDF out of the database, and
        // sent a retrieved study's raw data to NOT READABLE on every retrieve.
        let nonPixelStorage = structuredReport || Self.nonPixelStorageClasses.contains { sop?.hasPrefix($0) == true }
            || Self.nonPixelStorageExact.contains(sop ?? "")
        if nonPixelStorage && !parsed.hasPixelData {
            // Persisted and queried without pretending to have a thumbnail.
        } else if rows < 1 || columns < 1 {
            let text = "image size is \(rows) by \(columns), which the thumbnail stack cannot load"
            reasons.append(text)
            error = text
        } else if WrappedImageFragments.carriesImageFile(data, parsed, width: columns, height: rows) {
            // An image file wrapped under a private transfer syntax is drawn by
            // ImageIO whatever its BitsAllocated says: a PACS's 1-bit G4 TIFF
            // scans were refused here.
        } else if bitsAllocated == 1 && Self.segmentationStorage.contains(sop ?? "") {
            // Labels of a BINARY segmentation, eight to a byte.
        } else if bitsAllocated != 8 && bitsAllocated != 16 && bitsAllocated != 32 {
            let text = "BitsAllocated is \(bitsAllocated), which the pixel stack cannot load"
            reasons.append(text)
            error = text
        } else if sizeOverflow {
            let text = "image dimensions exceed the supported pixel byte count"
            reasons.append(text)
            error = text
        } else if !parsed.hasPixelData {
            error = "carries no Pixel Data element"
        } else if !parsed.encapsulated && expected > 0 && pixelBytes < expected {
            error = "Pixel Data is \(pixelBytes) bytes where \(expected) are needed"
        }

        let thumbnailOK = reasons.isEmpty
        return EnhancedImportAssessment(
            detectedDICOM: true, sopClassUID: sop, isEnhanced: enhanced,
            frames: frames, rows: rows, columns: columns,
            bitsAllocated: bitsAllocated, bitsStored: bitsStored,
            samplesPerPixel: samples, pixelDataBytes: pixelBytes,
            expectedPixelBytes: expected,
            pixelSpacingX: spacing.x, pixelSpacingY: spacing.y,
            hasSharedFunctionalGroups: shared, hasPerFrameFunctionalGroups: perFrame,
            manufacturer: manufacturer,
            transferSyntaxUID: parsed.string(group: 0x0002, element: 0x0010),
            recordedError: error, incompatibilityReasons: reasons,
            thumbnailCompatible: thumbnailOK, mayMergeIntoIncoming: thumbnailOK)
    }

    private static func hasDICOMPreamble(_ data: Data) -> Bool {
        guard data.count >= 132 else { return false }
        return data[128..<132].elementsEqual("DICM".utf8)
    }

}
