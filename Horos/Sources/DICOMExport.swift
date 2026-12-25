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

import AppKit
import Accelerate
import IsiXContracts
import IsiXDatabase
import IsiXDICOMFile
import IsiXPreferences

/// The export of an image as DICOM: the pixels it is given (raw or from an
/// NSImage), squared and turned as asked, written over the source file's
/// attributes or over a header of its own. The rules are
/// SecondaryCaptureExport (IsiXDICOMFile); the dataset is assembled in
/// DICOMExport+Dataset.swift and DCMTK writes it through the adapter
/// (IsiXDCMTKFile). The selectors are those of DICOMExport.h.
@objc @implementation extension DICOMExport {

    // MARK: - State

    /// The three strings are kept as the NSString the SDK declared; the class reads them as Swift strings.
    final var horos_dcmSourcePath: NSString?
    final var horos_sourcePath: String? {
        get { horos_dcmSourcePath as String? }
        set { horos_dcmSourcePath = newValue as NSString? }
    }
    /// The file of the last write, kept until the next one.
    final var horos_file: IsiXDCMTKFile?

    // Raw data: the caller's pixels, or a buffer of the export's own.
    final var horos_data: UnsafeMutablePointer<UInt8>?
    final var horos_localData: UnsafeMutablePointer<UInt8>?
    final var horos_width = 0
    final var horos_height = 0
    final var horos_samplesPerPixel = 0
    final var horos_bitsPerSample = 0
    /// The bits of a sample under the name an older copy of the header of the
    /// former Horos and OsiriX plugin SDK gave them, bpp, exported at its
    /// offset: a copy written with horos_bitsPerSample, which the export reads.
    final var bpp = 0
    final var horos_isSigned = false
    final var horos_modalityAsSource = false
    final var horos_triedToDecompress = false
    final var horos_offset: Int32 = 0

    // NSImage source.
    final var horos_image: NSImage?
    final var horos_imageRepresentation: NSBitmapImageRep?
    final var horos_imageBytes: UnsafeMutablePointer<UInt8>?
    final var horos_imageData: UnsafeMutableRawPointer? {
        get { UnsafeMutableRawPointer(horos_imageBytes) }
        set { horos_imageBytes = newValue?.assumingMemoryBound(to: UInt8.self) }
    }

    final var horos_instanceNumber: Int32 = 1
    final var horos_seriesNumber: Int32 = 5000
    final var horos_exportSeriesUID: NSString?
    final var horos_seriesUID: String? {
        get { horos_exportSeriesUID as String? }
        set { horos_exportSeriesUID = newValue as NSString? }
    }
    final var horos_exportSeriesDescription: NSString?
    final var horos_seriesDescription: String? {
        get { horos_exportSeriesDescription as String? }
        set { horos_exportSeriesDescription = newValue as NSString? }
    }

    final var horos_windowWidth = -1
    final var horos_windowLevel = -1
    final var horos_spacingX: Float = 0
    final var horos_spacingY: Float = 0
    final var horos_slope: Float = 1
    final var horos_sliceThickness: Float = 0
    /// orientation[6] and position[3], inside the object as the SDK declared them, and their values.
    final var horos_orientationArray = IsiXDICOMExportOrientation(), horos_positionArray = IsiXDCMViewTriple()
    final var horos_orientation: [Float] {
        get { withUnsafeBytes(of: horos_orientationArray.v) { Array($0.bindMemory(to: Float.self)) } }
        set { withUnsafeMutableBytes(of: &horos_orientationArray.v) { for i in 0..<6 { $0.storeBytes(of: newValue[i], toByteOffset: i * 4, as: Float.self) } } }
    }
    final var horos_position: [Float] {
        get { withUnsafeBytes(of: horos_positionArray.v) { Array($0.bindMemory(to: Float.self)) } }
        set { withUnsafeMutableBytes(of: &horos_positionArray.v) { for i in 0..<3 { $0.storeBytes(of: newValue[i], toByteOffset: i * 4, as: Float.self) } } }
    }
    /// Without state in this class, kept at 0, NO and nil: the interval between slices, whether the image's bytes
    /// are the object's to free, and the DCM object and the DCMTK file the former class wrote through.
    final var horos_sliceInterval: Float = 0, horos_freeImageData = false, horos_dcmDst: AnyObject?
    final unowned(unsafe) var horos_dcmtkFileFormat: AnyObject?
    final var horos_slicePosition: Float = 0
    final var horos_positionSet = false
    final var horos_slicePositionSet = false

    let metaDataDict: NSMutableDictionary?
    var rotateRawDataBy90degrees = false
    /// How the caller's pixels stand to the source's: mirrored and turned (a
    /// view flipped or turned), other values on its grid (a thick slab, a
    /// fusion), or a plane of their own. For the next write alone: each write
    /// goes back to the source's own pixels, so that an exporter shared by
    /// several views does not lend one view's flip to another's pixels.
    final var pixelTransform = SecondaryCaptureExport.PixelTransform.identity
    /// The pixels of the next write are SUV by body weight, as the image was
    /// converted to, and not in the units of the source. For that write alone.
    @nonobjc final var valuesAreSUV = false
    /// The unit of the pixels of the next write, the rescale type of the image
    /// shown; nil for that of the source file. For that write alone.
    @nonobjc final var valueUnit: String?
    /// The pixels of the next write are no longer the values the source and
    /// the SUV conversion gave: normalized, divided, computed by a plugin. The
    /// Units of the source are not theirs. For that write alone.
    @nonobjc final var valuesAreCalculated = false
    /// The ultrasound image the next write is a picture of, for one write:
    /// its regions are placed in the picture when they have several scales.
    @nonobjc final var shownUltrasound: SecondaryCaptureExport.UltrasoundPlane?
    /// The window as `setDefaultWindow(width:level:)` was given it.
    @nonobjc private final var window: (width: Float, level: Float)?
    @nonobjc final var anatomyFrame: Int?
    /// Whether 16-bit pixels keep their rows and columns when these are not
    /// spaced alike, which Pixel Spacing says: for values that are to be read
    /// back as they were given. Otherwise they are resampled to square pixels.
    @nonobjc final var keepsPixelMatrix = false
    /// Whether the position and the orientation set are written also over a
    /// source that has none (`SecondaryCaptureExport.Image.isPlaceGiven`).
    @nonobjc final var isPlaceGiven = false
    /// Whether the source gives the patient and the study alone, and the
    /// pixels are not made from its own.
    @nonobjc final var isUnrelatedToSource = false
    /// Where the choice of the DCMTK writer is read: the preferences of the process.
    private final let preferences: any PreferenceStore = PreferencesSource.process.preferences
    /// An explicit database image must supply the study, also when it has no
    /// path at all.
    private final var requiresSourceImage = false
    /// The study of the index the source is in, which is not always the one
    /// its file says; nil for a file of no open database.
    @nonobjc private final var filedStudy: FiledStudy?
    /// The UID made for the study of the images written without one, and what
    /// told that study: the images of one study share it.
    @nonobjc private final var madeStudy: (key: [String], uid: String)?
    /// The study of the database image the source was taken from, for a source
    /// that is not DICOM and says nothing of it; nil when it was named by its path.
    @nonobjc final var indexedStudy: FiledStudy?

    // MARK: - Life

    override init() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NSTimeZone.default
        let birthDate = calendar.date(from: DateComponents(year: 1900, month: 1, day: 1, hour: 1, minute: 1, second: 1))
        metaDataDict = NSMutableDictionary(dictionary: ["patientsName": "unknown", "patientID": "unknown ID",
                                                        "patientsBirthdate": birthDate as Any, "patientsSex": "M",
                                                        "studyDate": Date()])
        super.init()
        horos_seriesUID = IsiXDCMTKFile.generateUID(root: .series)
        horos_seriesDescription = "IsiX SC"
    }

    deinit {
        NSLog("DICOMExport released")
        free(horos_localData)
        free(horos_imageData)
    }

    // MARK: - Series

    func seriesDescription() -> String! { horos_seriesDescription }

    @objc(setSeriesDescription:)
    func setSeriesDescription(_ desc: String!) { horos_seriesDescription = desc }

    @objc(setSeriesNumber:)
    func setSeriesNumber(_ no: Int) {
        if Int(horos_seriesNumber) != no {
            horos_seriesNumber = Int32(truncatingIfNeeded: no)
            horos_seriesUID = IsiXDCMTKFile.generateUID(root: .series)
        }
    }

    @objc(beginSeriesWithNumber:)
    func beginSeries(withNumber no: Int) {
        horos_seriesNumber = Int32(truncatingIfNeeded: no)
        horos_instanceNumber = 1
        horos_seriesUID = IsiXDCMTKFile.generateUID(root: .series)
    }

    // MARK: - Source and parameters

    @objc(setSourceFile:)
    func setSourceFile(_ isource: String!) {
        horos_sourcePath = isource
        indexedStudy = nil
        anatomyFrame = nil
        requiresSourceImage = false
    }

    @objc(setSourceDicomImage:)
    func setSourceDicomImage(_ image: DicomImage!) {
        // Resolve the managed object on the caller's queue. A later write
        // needs only its path and the frame within a multiframe instance.
        setSourceFile(image?.completePath())
        anatomyFrame = image?.frameID?.intValue
        requiresSourceImage = image != nil
    }

    @objc(setSigned:)
    func setSigned(_ s: Bool) { horos_isSigned = s }

    @objc(setOffset:)
    func setOffset(_ o: Int32) { horos_offset = o }

    @objc(setSlope:)
    func setSlope(_ s: Float) { horos_slope = s }

    @objc(setDefaultWWWL::)
    func setDefaultWWWL(_ iww: Int, _ iwl: Int) {
        horos_windowLevel = iwl
        horos_windowWidth = iww
        window = nil
    }

    /// The window of the image with its fractions, which whole numbers do not
    /// have: that of a map of a narrow range was written as 0 or 1.
    final func setDefaultWindow(width: Float, level: Float) {
        setDefaultWWWL(Int(exactly: width.rounded(.towardZero)) ?? 0, Int(exactly: level.rounded(.towardZero)) ?? 0)
        window = (width, level)
    }

    @objc(setPixelSpacing::)
    func setPixelSpacing(_ x: Float, _ y: Float) {
        horos_spacingX = x
        horos_spacingY = y
    }

    @objc(setSliceThickness:)
    func setSliceThickness(_ t: Double) { horos_sliceThickness = Float(t) }

    @objc(setOrientation:)
    func setOrientation(_ o: UnsafeMutablePointer<Float>!) {
        for i in 0..<6 { horos_orientation[i] = o[i] }
    }

    @objc(setPosition:)
    func setPosition(_ p: UnsafeMutablePointer<Float>!) {
        for i in 0..<3 { horos_position[i] = p[i] }
        horos_positionSet = true
    }

    @objc(setSlicePosition:)
    func setSlicePosition(_ p: Float) {
        horos_slicePosition = p
        horos_slicePositionSet = true
    }

    @objc(setModalityAsSource:)
    func setModalityAsSource(_ v: Bool) { horos_modalityAsSource = v }

    /// The next writes place their image nowhere until told again: no
    /// orientation, position, slice location, thickness or pixel spacing.
    /// Each of these is kept from one write to the next once set, for the
    /// images of a series that share it; a caller whose image has none of
    /// its own (a picture of several viewers side by side) clears them, or
    /// its image carried those of the image an earlier write had.
    final func clearGeometry() {
        horos_orientation = [0, 0, 0, 0, 0, 0]
        horos_positionSet = false
        horos_slicePositionSet = false
        horos_sliceThickness = 0
        horos_spacingX = 0
        horos_spacingY = 0
    }

    /// The next write is of pixels on a plane of their own
    /// (`PixelTransform.reformatted`): a rendering of the volume, a plane cut
    /// through it or a curved one, written over the file of one of the slices
    /// it was made from. Said by the exports of the 3D windows, whose picture
    /// is never that slice, even when it has its matrix and its orientation.
    final func writeNextAsPlaneOfItsOwn() { pixelTransform = .reformatted }

    /// The next write is of other values than the source image's on its own
    /// rows and columns (`PixelTransform.derived()`): an image computed from
    /// several images of a series, or one a plugin computed, written over the
    /// file of an image it shares its matrix and orientation with. Said by
    /// the callers that write such values: the shutter, the collimator and
    /// the overlay planes of that one image are not theirs, while the sides
    /// of the patient its rows and columns name still are.
    final func writeNextAsDerivedValues() { pixelTransform = SecondaryCaptureExport.PixelTransform.identity.derived() }

    // MARK: - Pixels

    @objc(setPixelData:samplesPerPixel:bitsPerSample:width:height:)
    func setPixelData(_ idata: UnsafeMutablePointer<UInt8>!, samplesPerPixel ispp: Int32, bitsPerSample ibps: Int32,
                      width iwidth: Int, height iheight: Int) -> Int {
        free(horos_localData)
        horos_localData = nil
        horos_samplesPerPixel = Int(ispp)
        horos_bitsPerSample = Int(ibps)
        bpp = Int(ibps)
        horos_width = iwidth
        horos_height = iheight
        horos_data = idata
        horos_isSigned = false
        horos_offset = -1024
        if horos_samplesPerPixel == 4 && horos_bitsPerSample == 8, let idata {
            // RGBA becomes RGB, each colour multiplied by its alpha.
            if let local = malloc(horos_width * horos_height * 3)?.assumingMemoryBound(to: UInt8.self) {
                horos_localData = local
                horos_samplesPerPixel = 3
                SecondaryCaptureExport.premultipliedRGB(rgba: idata, rgb: local, width: horos_width, height: horos_height)
                horos_data = local
            }
        }
        return 0
    }

    @objc(setPixelData:samplePerPixel:bitsPerPixel:width:height:)
    func setPixelData(_ deprecated: UnsafeMutablePointer<UInt8>!, samplePerPixel: Int, bitsPerPixel: Int,
                      width: Int, height: Int) -> Int {
        setPixelData(deprecated, samplesPerPixel: Int32(truncatingIfNeeded: samplePerPixel),
                     bitsPerSample: Int32(truncatingIfNeeded: bitsPerPixel), width: width, height: height)
    }

    @objc(setPixelNSImage:)
    func setPixelNSImage(_ iimage: NSImage!) -> Int {
        // The same NSImage may come again: it is kept before the previous one goes.
        horos_image = iimage
        horos_imageRepresentation = nil
        free(horos_imageData)
        horos_imageData = nil
        free(horos_localData)
        horos_localData = nil
        horos_data = nil

        guard let tiff = horos_image?.tiffRepresentation, var representation = NSBitmapImageRep(data: tiff) else {
            return -1
        }
        horos_imageRepresentation = representation
        if representation.colorSpace.colorSpaceModel != .gray {
            // Color pixels are normalized before their AppKit profile is
            // dropped. This also tells four CMYK colorants from RGBA before
            // the alpha goes.
            guard let rgb = representation.converting(to: .sRGB, renderingIntent: .default),
                  rgb.colorSpace.colorSpaceModel == .rgb else {
                horos_imageRepresentation = nil
                return -1
            }
            representation = rgb
            horos_imageRepresentation = rgb
        }
        if representation.isPlanar { return -1 }

        let w = representation.pixelsWide, h = representation.pixelsHigh
        let samples = representation.samplesPerPixel, bits = representation.bitsPerSample
        if w <= 0 || h <= 0 || (samples != 1 && samples != 3 && samples != 4) || (bits != 8 && bits != 16) { return -1 }
        let bytesPerPixel = samples * (bits / 8)
        guard w <= Int.max / bytesPerPixel else { return -1 }
        let rowBytes = w * bytesPerPixel
        guard h <= Int.max / rowBytes, representation.bytesPerRow >= rowBytes, representation.bitmapData != nil else {
            return -1
        }
        guard let buffer = malloc(rowBytes * h) else { return -1 }
        horos_imageData = buffer
        // AppKit may store RGB with a fourth padding byte even when
        // samplesPerPixel is 3; getPixel also respects the representation's
        // sample layout and byte order.
        var pixel = [Int](repeating: 0, count: 5)
        let bytes = buffer.assumingMemoryBound(to: UInt8.self), words = buffer.assumingMemoryBound(to: UInt16.self)
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<5 { pixel[c] = 0 }
                representation.getPixel(&pixel, atX: x, y: y)
                for c in 0..<samples {
                    let sample = (y * w + x) * samples + c
                    if bits == 8 { bytes[sample] = UInt8(truncatingIfNeeded: pixel[c]) } else {
                        words[sample] = UInt16(truncatingIfNeeded: pixel[c])
                    }
                }
            }
        }
        return setPixelData(bytes, samplesPerPixel: Int32(samples), bitsPerSample: Int32(bits), width: w, height: h)
    }

    // MARK: - Writing

    @objc(writeDCMFile:)
    func writeDCMFile(_ dstPath: String!) -> String! {
        writeDCMFile(dstPath, withExportDCM: nil)
    }

    @objc(writeDCMFile:withExportDCM:)
    func writeDCMFile(_ dstPath: String!, withExportDCM dcmExport: DCMExportPlugin!) -> String! {
        defer { pixelTransform = .identity }
        defer { valuesAreSUV = false }
        defer { valueUnit = nil }
        defer { valuesAreCalculated = false }
        defer { shownUltrasound = nil }
        if let refusal = SecondaryCaptureExport.refusal(samplesPerPixel: horos_samplesPerPixel,
                                                        bitsPerSample: horos_bitsPerSample) {
            NSLog("%@", refusal)
            return nil
        }
        guard horos_width != 0, horos_height != 0, horos_data != nil else { return nil }
        // What the former @try handled: a failure of the write, or an
        // Objective-C exception raised while writing, is logged and nothing is
        // returned.
        do {
            return try HorosObjCException.throwing(SecondaryCaptureFailure.raised) {
                try self.writeSecondaryCapture(dstPath)
            }
        } catch {
            NSLog("*********** WriteDCMFile failed : %@", SecondaryCaptureFailure.exception(of: error))
            return nil
        }
    }

    /// The write itself, once the pixels are known to be writable. The
    /// pixels are squared and turned once a write: when the source's pixel
    /// data cannot be written uncompressed here, the same pixels, numbered
    /// the same, are written again over a decompressed copy of the source.
    final func writeSecondaryCapture(_ requestedPath: String?) throws -> String? {
        guard preferences[ApplicationPreferences.useDCMTKForDicomExport] else { return nil }
        if !keepsPixelMatrix && horos_spacingX != 0 && horos_spacingY != 0 && horos_spacingX != horos_spacingY && horos_bitsPerSample == 16 {
            squarePixels()
        }
        if rotateRawDataBy90degrees { turnQuarter() }

        guard SecondaryCaptureExport.bitLayout(bitsPerSample: horos_bitsPerSample) != nil else {
            NSLog("Unsupported bps: %ld", horos_bitsPerSample)
            return nil
        }
        let instanceNumber = horos_instanceNumber
        guard let file = try assembledFile(instanceNumber: instanceNumber) else { return nil }
        horos_instanceNumber = instanceNumber + 1
        if case .written(let path) = write(file, to: requestedPath) { return path }

        // The source's pixel data cannot become explicit little endian through
        // the codecs of the process: once, over a copy of the source that the
        // database's decompression rewrote.
        guard !horos_triedToDecompress, let source = horos_sourcePath else { return nil }
        NSLog("------ dcmtkFileFormat->canWriteXfer( EXS_LittleEndianExplicit) failed: try to decompress the file")
        let manager = FileManager.default
        let tmpFile = (manager.tmpDirPath() as NSString).appendingPathComponent((source as NSString).lastPathComponent)
        try? manager.removeItem(atPath: tmpFile)
        try? manager.copyItem(atPath: source, toPath: tmpFile)
        _ = DatabaseIngest.process.fileConverting(of: nil).convertNow([tmpFile], mode: .decompress, into: nil)
        guard manager.fileExists(atPath: tmpFile) else { return nil }
        // The copy stands for the source during this write only: the next
        // write of the exporter reads its own source, and may decompress it.
        horos_triedToDecompress = true
        horos_sourcePath = tmpFile
        defer {
            try? manager.removeItem(atPath: tmpFile)
            horos_sourcePath = source
            horos_triedToDecompress = false
        }
        guard let decompressed = try assembledFile(instanceNumber: instanceNumber),
              case .written(let path) = write(decompressed, to: requestedPath) else { return nil }
        return path
    }

    /// The dataset of a write numbered `instanceNumber`: the source file read
    /// whole, or the header of an image without a DICOM source, with the
    /// image written over it. Nil when the source named cannot be read, or no
    /// header could be made.
    final func assembledFile(instanceNumber: Int32) throws -> IsiXDCMTKFile? {
        horos_file = nil
        let file = IsiXDCMTKFile()
        horos_file = file

        var succeed = false, readSource = false
        let source = horos_sourcePath ?? ""
        if source.isEmpty {
            guard !requiresSourceImage else { return nil }
            let given = metaDataDict ?? NSMutableDictionary()
            // As far as the day: a caller can give each image its own time.
            let day = (given["studyDate"] as? Date).map { DICOMDateTimeText.date($0) } ?? ""
            let key = ["patientsName", "patientID", "patientsBirthdate", "studyDescription"].map { "\(given[$0] ?? "")" } + [day]
            succeed = try SecondaryCaptureDataset.writeHeader(into: file.dataset, values: withStudyUID(given, ofStudy: key))
        } else if requiresSourceImage || DicomFile.isDICOMFile(source) {
            readSource = (try? file.read(fileAtPath: source)) != nil
            succeed = readSource
        } else if FileManager.default.fileExists(atPath: source), let dicomFile = DicomFile(source) {
            // Some of the readers name the patient after a file that is not there.
            filedStudy = indexedStudy ?? IndexedFileStudy.study(ofFileAt: source, studyInstanceUID: dicomFile.element(forKey: "studyID") as? String,
                                                                sopInstanceUID: nil, last: filedStudy)
            let values = SecondaryCaptureDataset.headerValues(of: dicomFile, in: filedStudy)
            // Outside the databases, two files of one name in two folders are of two studies.
            let key = filedStudy.map { [$0.objectID.uriRepresentation().absoluteString] }
                ?? [(source as NSString).deletingLastPathComponent, "\(dicomFile.element(forKey: "studyID") ?? "")", "\(values["patientID"] ?? "")"]
            succeed = try SecondaryCaptureDataset.writeHeader(into: file.dataset, values: withStudyUID(values, ofStudy: key))
        }
        // A source that was named and cannot be read says whose the image is no
        // more: under the header of an export without one, it was filed as that
        // of an unknown patient.
        guard succeed else { return nil }
        if !readSource {
            _ = try? file.metaInfo.putString(SecondaryCaptureExport.secondaryCaptureStorage, forTag: 0x0002_0002)
        }

        if readSource {
            // The decompressed copy is in no study: the source's was found before.
            if !horos_triedToDecompress {
                func text(_ tag: UInt32) -> String? { file.dataset.string(forTag: tag).map { String(cString: $0) } }
                filedStudy = IndexedFileStudy.study(ofFileAt: source, studyInstanceUID: text(0x0020_000d),
                                                    sopInstanceUID: text(0x0008_0018), last: filedStudy)
            }
            if let filedStudy { SecondaryCaptureDataset.putStudy(filedStudy, into: file, settings: DicomFile.currentImportSettings()) }
        }

        SecondaryCaptureDataset.writeImage(into: file, image: currentImage(), pixels: horos_data!,
                                           seriesUID: horos_seriesUID, seriesDescription: horos_seriesDescription,
                                           seriesNumber: horos_seriesNumber, instanceNumber: instanceNumber,
                                           modalityAsSource: horos_modalityAsSource, overDICOMSource: readSource, anatomyFrame: anatomyFrame)
        return file
    }

    /// The values of a header with a Study Instance UID: theirs, or the one made
    /// for the study `key` tells, the same for all its images.
    private final func withStudyUID(_ values: NSDictionary, ofStudy key: [String]) -> NSDictionary {
        guard values["studyUID"] == nil else { return values }
        let uid = madeStudy?.key == key ? madeStudy?.uid : nil
        let study = (key: key, uid: uid ?? IsiXDCMTKFile.generateUID(root: .study))
        madeStudy = study
        let complete = NSMutableDictionary(dictionary: values)
        complete["studyUID"] = study.uid
        return complete
    }

    /// `file` written in explicit little endian at `path`, or as a new file
    /// of the database the browser shows without one: the path, nil when the
    /// save failed and nothing is there.
    final func write(_ file: IsiXDCMTKFile, to path: String?) -> SecondaryCaptureWrite {
        let explicitLittleEndian = "1.2.840.10008.1.2.1"
        _ = file.changeRepresentation(toTransferSyntax: explicitLittleEndian)
        guard file.canWriteTransferSyntax(explicitLittleEndian) else { return .notInExplicitLittleEndian }
        // Into the current database when no path is given.
        let destination = path ?? DatabaseIngest.process.browserDatabase?.uniquePathForNewDataFile(withExtension: "dcm")
        if (try? file.write(toPath: destination ?? "", transferSyntax: explicitLittleEndian, removingPadding: true)) == nil {
            NSLog("******* dcmtkFileFormat->saveFile failed")
            return .written(nil)
        }
        return .written(destination)
    }

    /// The image as SecondaryCaptureExport describes it. Raw data turned by
    /// the export is turned once more from the source's place.
    final func currentImage() -> SecondaryCaptureExport.Image {
        SecondaryCaptureExport.Image(width: horos_width, height: horos_height, samplesPerPixel: horos_samplesPerPixel,
                                     bitsPerSample: horos_bitsPerSample, isSigned: horos_isSigned, offset: horos_offset,
                                     slope: horos_slope, windowWidth: window?.width ?? Float(horos_windowWidth),
                                     windowLevel: window?.level ?? Float(horos_windowLevel),
                                     spacingX: horos_spacingX, spacingY: horos_spacingY,
                                     sliceThickness: horos_sliceThickness, orientation: horos_orientation,
                                     position: horos_positionSet ? horos_position : nil,
                                     slicePosition: horos_slicePositionSet ? horos_slicePosition : nil,
                                     transform: rotateRawDataBy90degrees ? pixelTransform.turnedClockwise() : pixelTransform,
                                     valuesAreSUV: valuesAreSUV, valueUnit: valueUnit, valuesAreCalculated: valuesAreCalculated,
                                     shownUltrasound: shownUltrasound, isPlaceGiven: isPlaceGiven,
                                     isUnrelatedToSource: isUnrelatedToSource)
    }

    /// 16-bit pixels resampled to square pixels, the height in the X
    /// spacing. The squared pixels are the export's own, as the RGB made of
    /// RGBA pixels is: the image and its spacing are square from then on, so
    /// a later write of the same exporter (the next image of a series) reads
    /// these pixels, which live until new ones are set or the exporter goes.
    /// When a buffer cannot be had, the pixels stay as they were.
    final func squarePixels() {
        let width = horos_width, height = horos_height, bps = horos_bitsPerSample
        let newHeight = SecondaryCaptureExport.squarePixelHeight(height: height, spacingX: horos_spacingX,
                                                                 spacingY: horos_spacingY)
        let square = malloc(newHeight * width * bps / 8)
        let floatSource = malloc(height * width * MemoryLayout<Float>.size)
        let floatTarget = malloc(newHeight * width * MemoryLayout<Float>.size)
        guard let square, let floatSource, let floatTarget else {
            free(square)
            free(floatSource)
            free(floatTarget)
            return
        }
        var source = vImage_Buffer(data: horos_data, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                   rowBytes: width * bps / 8)
        var target = vImage_Buffer(data: floatSource, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                   rowBytes: width * MemoryLayout<Float>.size)
        if horos_isSigned {
            vImageConvert_16SToF(&source, &target, 0, 1, vImage_Flags(0))
        } else {
            vImageConvert_16UToF(&source, &target, 0, 1, vImage_Flags(0))
        }
        source = target
        target = vImage_Buffer(data: floatTarget, height: vImagePixelCount(newHeight), width: vImagePixelCount(width),
                               rowBytes: width * MemoryLayout<Float>.size)
        vImageScale_PlanarF(&source, &target, nil, vImage_Flags(kvImageHighQualityResampling))
        source = target
        target = vImage_Buffer(data: square, height: vImagePixelCount(newHeight), width: vImagePixelCount(width),
                               rowBytes: width * bps / 8)
        if horos_isSigned {
            vImageConvert_FTo16S(&source, &target, 0, 1, vImage_Flags(0))
        } else {
            vImageConvert_FTo16U(&source, &target, 0, 1, vImage_Flags(0))
        }
        horos_spacingY = horos_spacingX
        horos_height = newHeight
        free(floatSource)
        free(floatTarget)
        // The pixels squared may have been the export's own: they go once read.
        free(horos_localData)
        horos_localData = square.assumingMemoryBound(to: UInt8.self)
        horos_data = horos_localData
    }

    /// The image turned a quarter turn: its spacing, size, plane and pixels.
    final func turnQuarter() {
        swap(&horos_spacingX, &horos_spacingY)
        swap(&horos_width, &horos_height)
        let plane = SecondaryCaptureExport.turnedPlane(.init(orientation: horos_orientation, position: horos_position),
                                                       width: horos_width, spacingX: horos_spacingX,
                                                       spacingY: horos_spacingY)
        horos_orientation = plane.orientation
        horos_position = plane.position
        if let data = horos_data, !SecondaryCaptureExport.turnPixels(UnsafeMutableRawPointer(data), width: horos_width,
                                                                       height: horos_height,
                                                                       bitsPerSample: horos_bitsPerSample,
                                                                       samplesPerPixel: horos_samplesPerPixel) {
            NSLog("**** unknown bps during rotate90 DICOMExport")
        }
    }
}

/// What became of a DICOMExport write: written (at the path, nil when the
/// save failed), or not writable in explicit little endian as it is, its
/// source's pixel data in a syntax the codecs of the process cannot decode.
enum SecondaryCaptureWrite {
    case written(String?)
    case notInExplicitLittleEndian
}
