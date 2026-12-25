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

import AppKit
import IsiXDICOMFile
import IsiXImaging

/// The messages of a file-format plugin's decoder (PluginFileFormatDecoder),
/// sent as the Objective-C sent them, to whatever class the plugin names.
@objc protocol DCMPixFileFormatDecoding {
    @objc(checkLoadAtPath:) func checkLoad(atPath path: String) -> UnsafeMutablePointer<Float>?
    @objc(width) func width() -> NSNumber?
    @objc(height) func height() -> NSNumber?
    @objc(isRGB) func isRGB() -> Bool
}

/// The class messages of PluginManager and of a plugin's bundle the reading sends.
@objc protocol DCMPixFileFormatPlugins {
    @objc(fileFormatPlugins) func fileFormatPlugins() -> NSDictionary?
    @objc(startProtectForCrashWithFilter:) func startProtectForCrash(withFilter filter: Any?)
    @objc(endProtectForCrash) func endProtectForCrash()
    @objc(principalClass) func principalClass() -> AnyClass?
}

/// Reading the files that are not DICOM: TIFF, FluoView, LSM, Bio-Rad PIC,
/// NIfTI and Analyze, what NSImage opens, a zip's icon, a movie's frame and a
/// plugin's format. libtiff and nifti1_io do the reading (through
/// DCMPix+NonDICOMCAPI); what is made of what they read is IsiXImaging's.
extension DCMPix {
    /// The image of a file DCMTK did not read, by its extension (or a plugin's),
    /// then its annotations. Called by -CheckLoadIn.
    @objc(loadNonDICOMImage)
    public dynamic func loadNonDICOMImage() {
        guard let path = srcFile else { return }
        // Read again after it was made colour, a grey image is grey: the readers
        // say only when an image is colour, or a document page. Pixels that a
        // DICOM reading left before it failed are what that reading said.
        if horos_fImage == nil {
            horos_isRGB = false
            horos_isDocumentPage = false
        }
        var otherImage: NSImage?
        let fileExtension = (path as NSString).pathExtension.lowercased()
        var customTIFF = false

        if let manager = Self.pluginManager,
           let bundle = manager.fileFormatPlugins()?.object(forKey: (path as NSString).pathExtension) {
            let decoderClass = unsafeBitCast(bundle as AnyObject, to: DCMPixFileFormatPlugins.self).principalClass() as? NSObject.Type
            let decoder = decoderClass?.init()
            manager.startProtectForCrash(withFilter: decoder)
            if let decoder {
                let messages = unsafeBitCast(decoder, to: DCMPixFileFormatDecoding.self)
                horos_fImage = messages.checkLoad(atPath: path)
                horos_width = Int(messages.width()?.int32Value ?? 0)
                horos_height = Int(messages.height()?.int32Value ?? 0)
                horos_isRGB = messages.isRGB()
            } else {
                horos_fImage = nil
                horos_width = 0
                horos_height = 0
                horos_isRGB = false
            }
            manager.endProtectForCrash()
        } else if fileExtension == "zip" {
            loadZipIcon(path)
        } else if fileExtension == "lsm" {
            loadLSM()
        } else if fileExtension == "pic" {
            loadBioradPic()
        } else if DicomFile.isFVTiffFile(path) {
            loadFVTiff()
        } else if (fileExtension == "hdr" && FileManager.default.fileExists(atPath: Self.imagePath(path))) || fileExtension == "nii" {
            loadNIfTIOrAnalyze(path, fileExtension: fileExtension)
        } else if ImportFormats.imageExtensions.subtracting(ImportFormats.tiffExtensions).contains(fileExtension) {
            // The import's own list: a format added to it is one the viewer opens.
            otherImage = NSImage(contentsOfFile: path)
        } else if ImportFormats.tiffExtensions.contains(fileExtension) {
            // Use the same reader for a supported raster whether or not it
            // happens to have a second page. AppKit only supplies a fallback
            // for other single-image layouts, never for a missing page.
            if let tif = HorosTIFFOpen(path) {
                var bits: UInt16 = 0, samples: UInt16 = 1, photometric: UInt16 = 1
                HorosTIFFGetUInt16(tif, HorosTIFFTagBitsPerSample, &bits)
                HorosTIFFGetUInt16(tif, HorosTIFFTagSamplesPerPixel, &samples)
                HorosTIFFGetUInt16(tif, HorosTIFFTagPhotometric, &photometric)
                let grey = samples == 1 && (bits == 8 || bits == 16 || bits == 32)
                let rgb = photometric == 2 && (samples == 3 || samples == 4) && (bits == 8 || bits == 16)
                customTIFF = grey || rgb || horos_frameNo != 0 || HorosTIFFReadDirectory(tif) != 0
                HorosTIFFClose(tif)
            }
            if !customTIFF { otherImage = NSImage(contentsOfFile: path) }
        }

        if otherImage != nil || customTIFF {
            if customTIFF {
                loadTiff(horos_frameNo)
            } else if let otherImage {
                otherImage.backgroundColor = .white
                if fileExtension == "pdf",
                   let pdf = otherImage.bestRepresentation(for: NSRect(origin: .zero, size: otherImage.size), context: nil, hints: nil) as? NSPDFImageRep {
                    pdf.currentPage = horos_frameNo
                    // The image keeps the size of the first page, which would
                    // squeeze a page of another one.
                    otherImage.size = pdf.size
                }
                if fileExtension != "png" || !loadDeepGrey(otherImage) { getData(from: otherImage) }
            }
        } else if ["mov", "mpg", "mpeg", "avi"].contains(fileExtension) {
            loadMovieFrame(path)
        }

        loadCustomImageAnnotationsPapyLink(-1, dcmLink: nil)
    }

    private static var pluginManager: DCMPixFileFormatPlugins? {
        NSClassFromString("PluginManager").map { unsafeBitCast($0 as AnyObject, to: DCMPixFileFormatPlugins.self) }
    }

    /// The size of the file at `path` by stat(2), nil when it cannot be read: this runs
    /// for every frame, where FileManager's attributes cost a third of the reading.
    private static func fileSize(_ path: String) -> UInt64? {
        var status = stat()
        guard fstatat(AT_FDCWD, path, &status, 0) == 0 else { return nil }
        return UInt64(clamping: status.st_size)
    }

    /// The `.img` beside a `.hdr`.
    private static func imagePath(_ path: String) -> String {
        ((path as NSString).deletingPathExtension as NSString).appendingPathExtension("img") ?? path
    }

    /// The buffer an image is read into: the one the series' volume lends, or a new one of `bytes`.
    private func imageBuffer(_ bytes: Int) -> UnsafeMutableRawPointer? {
        if let external = horos_fExternalOwnedImage { return UnsafeMutableRawPointer(external) }
        return malloc(Swift.max(bytes, 0))
    }

    /// The size read compared with the one the image's row in the database has:
    /// a different one is logged (`message`) and recorded in `sizes`; within the
    /// volume's buffer an image larger than the row is cut to it - only when they
    /// differ (`clampAlways` false), or whenever it is larger.
    private func reconcile(_ value: Int, saved: Int32, key: String, sizes: NSMutableDictionary, clampAlways: Bool,
                           message: (Int32, Int) -> String) -> Int {
        var value = value
        let external = horos_fExternalOwnedImage != nil
        if saved != 0 && Int(saved) != value {
            if saved != Int32(OsirixDicomImageSizeUnknown) { NSLog("%@", message(saved, value)) }
            sizes[key] = NSNumber(value: Int32(truncatingIfNeeded: value))
            if !clampAlways && value > Int(saved) && external { value = Int(saved) }
        }
        // In the volume's buffer the place is of the size saved, whatever it
        // is: an image with no size there had none reserved.
        if (clampAlways || saved == 0) && value > Int(saved) && external { value = Int(saved) }
        return value
    }

    /// Writes the sizes `reconcile` recorded to the image's row in the database.
    private func storeSizes(_ sizes: NSMutableDictionary) {
        DCMPix.storeSize(sizes, inDatabaseForImageID: horos_imageObjectID)
    }

    private static func sizeMessage(_ key: String) -> (Int32, Int) -> String {
        { saved, value in
            String(format: "******* [[imageObj valueForKey:@'%@'] intValue] != %@ - %d versus %d", key, key, saved, Int32(truncatingIfNeeded: value))
        }
    }

    // MARK: - NSImage, zip, movie, plugin

    /// The picture of `otherImage` as the colour image: drawn into four bytes a pixel.
    ///
    /// Without a context, AppKit rasterizes an image at the scale of the main
    /// screen, so the same PDF page came out 96 × 72 on a Retina display and
    /// 48 × 36 on a display of scale 1. The scale is fixed instead, at 2 pixels
    /// a point, the Retina density the app has always given, whatever the
    /// screen. An image that has pixels of its own (a PNG, a JPEG) keeps them:
    /// AppKit hands its bitmap over as it is, at any scale.
    ///
    /// A PDF page is drawn on white paper. The page itself is only its ink:
    /// where nothing was drawn AppKit gives no pixel at all, and those came
    /// out black, under text that is black too. Such a page - an encapsulated
    /// PDF, a PDF file, a structured report's rendering - is a document page,
    /// which a view in Dark Mode shows inverted; a picture, as a scan wrapped
    /// in a Secondary Capture, is not. The pixels are the page's either way.
    @objc(getDataFromNSImage:)
    public dynamic func getData(from otherImage: NSImage?) {
        autoreleasepool {
            // AppKit renders the image, which may come from a plugin.
            _ = HorosObjCException.logged("-[DCMPix getDataFromNSImage:]", stack: true) {
                guard let otherImage, let image = otherImage.displayedPixels() else { return }
                var width = Int(Int32(truncatingIfNeeded: image.width))
                var height = Int(Int32(truncatingIfNeeded: image.height))
                let sizes = NSMutableDictionary()
                height = reconcile(height, saved: horos_savedHeightInDB, key: "height", sizes: sizes, clampAlways: true) { saved, value in
                    String(format: "******* [[imageObj valueForKey:@'height'] intValue] != height. New: %d / DB: %d", Int32(truncatingIfNeeded: value), saved)
                }
                width = reconcile(width, saved: horos_savedWidthInDB, key: "width", sizes: sizes, clampAlways: true) { saved, value in
                    String(format: "******* [[imageObj valueForKey:@'width'] intValue] != width. New: %d / DB: %d", Int32(truncatingIfNeeded: value), saved)
                }
                // A place smaller than the image, as in a row that has the size
                // of another page, takes it whole and in its proportions.
                if width < image.width || height < image.height {
                    let scale = Swift.min(Double(width) / Double(image.width), Double(height) / Double(image.height))
                    width = Swift.min(width, Swift.max(Int((Double(image.width) * scale).rounded()), 1))
                    height = Swift.min(height, Swift.max(Int((Double(image.height) * scale).rounded()), 1))
                }
                horos_width = width
                horos_height = height
                storeSizes(sizes)
                let external = horos_fExternalOwnedImage != nil
                guard let argb = imageBuffer(width * 4 * height) else { return }
                let paper: CGColor? = otherImage.representations.contains { $0 is NSPDFImageRep } ? .white : nil
                guard ARGBImages.draw(image, width: width, height: height, into: argb, paper: paper) else {
                    if !external { free(argb) }
                    return
                }
                horos_fImage = argb.assumingMemoryBound(to: Float.self)
                horos_isRGB = true
                horos_isDocumentPage = paper != nil
            }
        }
    }

    /// The values of a grey picture of more than 8 bits a pixel, as a TIFF of
    /// them is read: a radiograph of 0 to 4095 drawn as the colour image kept 17
    /// tones. False when `otherImage` is not one, and nothing was read.
    private func loadDeepGrey(_ otherImage: NSImage) -> Bool {
        autoreleasepool {
            guard let image = otherImage.displayedPixels(), GreyImages.isDeep(image) else { return false }
            let sizes = NSMutableDictionary()
            var height = reconcile(image.height, saved: horos_savedHeightInDB, key: "height", sizes: sizes,
                                   clampAlways: true, message: Self.sizeMessage("height"))
            var width = reconcile(image.width, saved: horos_savedWidthInDB, key: "width", sizes: sizes,
                                  clampAlways: true, message: Self.sizeMessage("width"))
            // As getDataFromNSImage: a smaller place takes the image whole, in its proportions.
            if width < image.width || height < image.height {
                let scale = Swift.min(Double(width) / Double(image.width), Double(height) / Double(image.height))
                width = Swift.min(width, Swift.max(Int((Double(image.width) * scale).rounded()), 1))
                height = Swift.min(height, Swift.max(Int((Double(image.height) * scale).rounded()), 1))
            }
            guard let values = imageBuffer(width * height * 4 + 100)?.assumingMemoryBound(to: Float.self) else { return false }
            guard GreyImages.draw(image, width: width, height: height, into: values) else {
                if values != horos_fExternalOwnedImage { free(values) }
                return false
            }
            horos_width = width
            horos_height = height
            storeSizes(sizes)
            horos_fImage = values
            horos_isRGB = false
            horos_isDocumentPage = false
            return true
        }
    }

    /// The Finder icon of a zip, at 128 points, as the colour image.
    private func loadZipIcon(_ path: String) {
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 128, height: 128)
        let representation = icon.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }
        let height = representation?.pixelsHigh ?? 0, width = representation?.pixelsWide ?? 0
        horos_height = height
        horos_width = width
        guard let argb = imageBuffer(height * width * 4)?.assumingMemoryBound(to: UInt8.self) else { return }
        if let representation, let source = representation.bitmapData {
            ARGBImages.argb(rgbx: source, bytesPerRow: representation.bytesPerRow, width: width, height: height, into: argb)
        }
        horos_fImage = UnsafeMutableRawPointer(argb).assumingMemoryBound(to: Float.self)
        horos_isRGB = true
    }

    /// Frame `frameNo` of a movie, decoded to ARGB.
    private func loadMovieFrame(_ path: String) {
        guard let picture = MovieFrames.shared.picture(at: horos_frameNo, ofMovieAt: path, key: cacheKey() ?? path) else { return }
        let w = picture.width, h = picture.height, bytesPerRow = picture.bytesPerRow
        NSLog("Display Frame : %zu %zu %zu", w, h, bytesPerRow)
        horos_height = h
        horos_width = w
        if let argb = imageBuffer(h * w * 4) {
            picture.bytes.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                for y in 0..<h {
                    (argb + y * w * 4).copyMemory(from: base + y * bytesPerRow, byteCount: w * 4)
                }
            }
            horos_fImage = argb.assumingMemoryBound(to: Float.self)
        }
        horos_isRGB = true
    }

    // MARK: - YBR

    /// YBR samples as RGB (YBRConversion): malloc'd, freed by the caller.
    @objc(ConvertYbrToRgb:::::)
    public dynamic func convertYbrToRgb(_ ybrImage: UnsafeMutablePointer<UInt8>!, _ w: Int32, _ h: Int32, _ theKind: Int,
                                        _ planarConfig: CChar) -> UnsafeMutablePointer<UInt8>! {
        YBRConversion.rgb(ybrImage, width: w, height: h, kind: theKind, planar: planarConfig)
    }

    // MARK: - TIFF

    /// Read every plane of the requested directory before publishing any
    /// pixels, including when a series volume lends the destination buffer.
    @objc(LoadTiff:)
    public dynamic func loadTiff(_ directory: Int) {
        guard directory >= 0, let path = srcFile, let tif = HorosTIFFOpen(path) else { return }
        defer { HorosTIFFClose(tif) }
        for _ in 0..<directory {
            guard HorosTIFFReadDirectory(tif) != 0 else { return }
        }

        func field(_ tag: UInt32, fallback: UInt16 = 1) -> UInt16 {
            var value = fallback
            HorosTIFFGetUInt16(tif, tag, &value)
            return value
        }
        var w: UInt32 = 0, h: UInt32 = 0
        HorosTIFFGetUInt32(tif, HorosTIFFTagImageWidth, &w)
        HorosTIFFGetUInt32(tif, HorosTIFFTagImageLength, &h)
        guard let page = TIFFSamples(columns: w, rows: h, orientation: field(HorosTIFFTagOrientation),
                                     bits: field(HorosTIFFTagBitsPerSample), sampleFormat: field(HorosTIFFTagSampleFormat),
                                     samples: field(HorosTIFFTagSamplesPerPixel), planar: field(HorosTIFFTagPlanarConfig),
                                     photometric: field(HorosTIFFTagPhotometric)),
              let raster = malloc(page.byteCount) else { return }
        defer { free(raster) }
        let planeBytes = page.byteCount / page.planes
        for plane in 0..<page.planes {
            guard HorosTIFFReadPlane(tif, UInt16(plane), raster + plane * planeBytes, planeBytes) else { return }
        }

        let sizes = NSMutableDictionary()
        let height = reconcile(page.height, saved: horos_savedHeightInDB, key: "height", sizes: sizes,
                               clampAlways: false, message: Self.sizeMessage("height"))
        let width = reconcile(page.width, saved: horos_savedWidthInDB, key: "width", sizes: sizes,
                              clampAlways: false, message: Self.sizeMessage("width"))
        guard width > 0, height > 0, let output = imageBuffer(width * height * 4 + 100) else { return }
        horos_isRGB = page.convert(raster, into: output, width: width, height: height)
        horos_width = width
        horos_height = height
        horos_fImage = output.assumingMemoryBound(to: Float.self)
        storeSizes(sizes)
    }

    /// An Olympus FluoView TIFF: the page of this frame and channel, placed by its MM header (micrometres).
    @objc(LoadFVTiff)
    public dynamic func loadFVTiff() {
        guard let path = srcFile else { return }
        var dimensions = [HorosFVDimension](repeating: HorosFVDimension(), count: 10)
        guard HorosFVTiffDimensions(path, &dimensions) else { return }
        // The frames as the import counted them (FluoViewSeries.counts): a Z
        // dimension of size 0 is one the acquisition did not use, with one frame.
        var frames: Int32 = 1
        for dimension in dimensions where dimension.name == CChar(UInt8(ascii: "Z")) {
            frames = Int32(bitPattern: max(dimension.size, 1))
        }
        let directory = Int32(truncatingIfNeeded: Int(frames) &* horos_serieNo &+ horos_frameNo)
        loadTiff(Int(directory))

        for dimension in dimensions {
            if dimension.name == CChar(UInt8(ascii: "X")) {
                horos_originX = dimension.origin / 1000
                horos_pixelSpacingX = dimension.resolution / 1000
                horos_isOriginDefined = true
            } else if dimension.name == CChar(UInt8(ascii: "Y")) {
                horos_originY = dimension.origin / 1000
                horos_pixelSpacingY = dimension.resolution / 1000
                horos_isOriginDefined = true
            } else if dimension.name == CChar(UInt8(ascii: "Z")) {
                // Origin + resolution * frame, the multiplication fused into the sum as the C was compiled.
                horos_originZ = dimension.origin.addingProduct(dimension.resolution, Double(horos_frameNo)) / 1000
                horos_sliceThickness = dimension.resolution / 1000
                horos_sliceInterval = horos_sliceThickness
                horos_isOriginDefined = true
            }
        }
        horos_sliceLocation = horos_originZ
        if horos_pixelSpacingY != 0 && horos_pixelSpacingX != 0 {
            horos_pixelRatio = horos_pixelSpacingY / horos_pixelSpacingX
        }
    }

    /// Whether the disk gave everything asked of `file`: an image made of what it
    /// did give, as when its volume goes away, would be black where it did not.
    private func wasRead(_ file: NonDICOMFileBytes) -> Bool {
        if file.readFailed { NSLog("---- %@ cannot be read from its disk", ((srcFile ?? "") as NSString).lastPathComponent) }
        return !file.readFailed
    }

    // MARK: - LSM

    /// The channel of this image in page `directory` of a compressed LSM, decoded by
    /// libtiff; nil when the page cannot be decoded or is of an arrangement not read.
    private func decodedLSMChannel(_ path: String, directory: Int, datatype: Int32) -> Data? {
        guard let tif = HorosTIFFOpen(path) else { return nil }
        defer { HorosTIFFClose(tif) }
        for _ in 0..<directory {
            guard HorosTIFFReadDirectory(tif) != 0 else { return nil }
        }
        var columns: UInt32 = 0, rows: UInt32 = 0
        var bits: UInt16 = 1, samples: UInt16 = 1, planar: UInt16 = 1
        HorosTIFFGetUInt32(tif, HorosTIFFTagImageWidth, &columns)
        HorosTIFFGetUInt32(tif, HorosTIFFTagImageLength, &rows)
        HorosTIFFGetUInt16(tif, HorosTIFFTagBitsPerSample, &bits)
        HorosTIFFGetUInt16(tif, HorosTIFFTagSamplesPerPixel, &samples)
        HorosTIFFGetUInt16(tif, HorosTIFFTagPlanarConfig, &planar)
        guard let page = LSMImage.CompressedPage(columns: columns, rows: rows, bits: bits, samples: samples, planar: planar,
                                                 channel: horos_serieNo, datatype: datatype),
              let plane = malloc(page.planeBytes) else { return nil }
        defer { free(plane) }
        guard HorosTIFFReadPlane(tif, page.plane, plane, page.planeBytes) else { return nil }
        return page.samples(plane, width: horos_width, height: horos_height)
    }

    /// A Zeiss LSM: the frame's directory and channel, its pixels as 8 or 16 bits
    /// or floats (a compressed one through libtiff), the voxel size from CZ_LSMINFO.
    @objc(LoadLSM)
    public dynamic func loadLSM() {
        guard let path = srcFile, let file = NonDICOMFileBytes(path: path) else { return }
        let layout = LSMImage.layout(file, frame: horos_frameNo, channel: horos_serieNo)
        guard wasRead(file) else { return }
        if let refusal = layout.refusal {
            NSLog("%@", refusal)
            return
        }
        let sizes = NSMutableDictionary()
        if let width = layout.width {
            horos_width = reconcile(Int(width), saved: horos_savedWidthInDB, key: "width", sizes: sizes, clampAlways: false,
                                    message: Self.sizeMessage("width"))
        }
        if let height = layout.height {
            horos_height = reconcile(Int(height), saved: horos_savedHeightInDB, key: "height", sizes: sizes, clampAlways: false,
                                     message: Self.sizeMessage("height"))
        }
        if layout.compressionTagged { NSLog("COMPRESSION: %d", layout.compression) }
        storeSizes(sizes)
        guard layout.lsmInfo != 0 else { return }

        let info = LSMImage.info(file, at: Int(layout.lsmInfo))
        var pixels = file, offset = layout.imageOffset
        if layout.isCompressed {
            // The strip as it is in the file would be shown as noise.
            guard let channel = decodedLSMChannel(path, directory: layout.directory, datatype: info.datatype) else {
                NSLog("---- LSM: the compressed frame %ld of %@ cannot be read", horos_frameNo, (path as NSString).lastPathComponent)
                return
            }
            pixels = NonDICOMFileBytes(channel)
            offset = 0
        }
        let pixelCount = Int(Int32(truncatingIfNeeded: horos_height * horos_width))
        let stored = LSMImage.pixels(pixels, datatype: info.datatype, at: offset, count: pixelCount)
        guard wasRead(file) else { return }
        let first = imageBuffer(horos_width * horos_height * 4 + 100)?.assumingMemoryBound(to: Float.self)
        horos_fImage = first
        switch stored {
        case .samples(var samples):
            if info.datatype != 2 && info.datatype != 5 && layout.compression == 1 {
                loadTiff(layout.directory)
                if horos_fImage != first, let first, first != horos_fExternalOwnedImage { free(first) }
                // A colour page: the channel's bytes (serieNo 0...2).
                if horos_isRGB && horos_serieNo < 3, let colour = horos_fImage {
                    horos_isRGB = false
                    let argb = UnsafeMutableRawPointer(colour).assumingMemoryBound(to: UInt8.self)
                    for i in 0..<samples.count { samples[i] = UInt16(argb[i * 4 + 1 + horos_serieNo]) }
                }
            }
            if let values = horos_fImage {
                let count = Swift.min(horos_width * horos_height, samples.count)
                NonDICOMSamples.floats(unsigned: samples, count: count, into: values)
            }
        case .floats(let floats):
            if let values = horos_fImage { values.update(from: floats, count: floats.count) }
        }

        horos_pixelSpacingX = info.voxelX * 1000
        horos_pixelSpacingY = info.voxelY * 1000
        horos_sliceThickness = info.voxelZ * 1000
        horos_sliceInterval = horos_sliceThickness
        horos_sliceLocation = Double(horos_frameNo) * horos_sliceInterval
        horos_savedWL = 127
        horos_wl = 127
        horos_savedWW = 255
        horos_ww = 255
    }

    // MARK: - Bio-Rad

    /// A Bio-Rad PIC: the frame (8 or 16 bits), the spacing its notes give, the slice corrected by Z_CORRECT_FACTOR.
    @objc(LoadBioradPic)
    public dynamic func loadBioradPic() {
        guard let path = srcFile, let file = NonDICOMFileBytes(path: path) else { return }
        let pic = BioradImage(header: file)
        guard wasRead(file) else { return }
        let sizes = NSMutableDictionary()
        horos_height = pic.height
        horos_width = reconcile(pic.width, saved: horos_savedWidthInDB, key: "width", sizes: sizes, clampAlways: false,
                                message: Self.sizeMessage("width"))
        horos_height = reconcile(pic.height, saved: horos_savedHeightInDB, key: "height", sizes: sizes, clampAlways: false,
                                 message: Self.sizeMessage("height"))
        storeSizes(sizes)
        let width = horos_width, height = horos_height
        let samples = pic.samples(file, frame: horos_frameNo, width: width, height: height)

        let notes = pic.notes(file, width: width, height: height)
        guard wasRead(file) else { return }
        if let x = notes.pixelSpacingX { horos_pixelSpacingX = x }
        if let y = notes.pixelSpacingY { horos_pixelSpacingY = y }
        if let z = notes.sliceThickness {
            horos_sliceThickness = Double(z)
            horos_sliceInterval = Double(z)
            horos_sliceLocation = Double(horos_frameNo) * horos_sliceInterval
        }
        for message in notes.messages { NSLog("%@", message) }
        if let line = notes.stopped {
            // The Objective-C raised NSRangeException here and -CheckLoad caught it, which
            // left the image without pixels and not marked as unreadable. The reading
            // stops at the same note; the image is then the one shown for a file not read.
            NSLog("---- Bio-Rad: %@ has a note too short to name its axis (%@); the image is not read",
                  (path as NSString).lastPathComponent, line)
            return
        }
        horos_sliceInterval /= notes.zCorrection
        horos_sliceThickness /= notes.zCorrection
        horos_sliceLocation = Double(horos_frameNo) * horos_sliceInterval

        if let values = imageBuffer(width * height * 4 + 100)?.assumingMemoryBound(to: Float.self) {
            horos_fImage = values
            NonDICOMSamples.floats(unsigned: samples, count: Swift.min(samples.count, width * height), into: values)
        } else {
            horos_fImage = nil
            N2LogStackTraceMessage("*** Not enough memory - malloc failed")
        }
        horos_savedWL = 127
        horos_wl = 127
        horos_savedWW = 256
        horos_ww = 256
    }

    // MARK: - NIfTI and Analyze

    /// A NIfTI-1 image (`.nii`, or a `.hdr` with the "ni1" magic) or an Analyze one (a `.hdr` without).
    private func loadNIfTIOrAnalyze(_ path: String, fileExtension: String) {
        var header = HorosNIfTIHeader()
        let headerRead = HorosNIfTIReadHeader(path, &header)
        let magic = withUnsafeBytes(of: header.magic) { ($0[0], $0[1], $0[2], $0[3]) }
        let isNIfTI = headerRead && NIfTIImage.isNIfTI(magic: magic)
        var image = isNIfTI ? HorosNIfTIImageRead(path) : nil
        // nifti_image_read does not refuse voxels that stop short: such a volume is not shown.
        if let read = image {
            var offset: UInt64 = 0, voxels: UInt64 = 0
            var bytesPerVoxel: Int32 = 0
            let dataFile = HorosNIfTIDataFile(read, &offset, &voxels, &bytesPerVoxel)
            let size = dataFile.flatMap(Self.fileSize)
            if !NIfTIImage.dataFileHoldsVoxels(fileSize: size, offset: offset, voxels: voxels, bytesPerVoxel: Int(bytesPerVoxel)) {
                HorosNIfTIImageFree(read)
                image = nil
            }
        }
        defer { if let image { HorosNIfTIImageFree(image) } }

        if isNIfTI && image == nil {
            NSLog("---- NIfTI: the image data of %@ cannot be read", (path as NSString).lastPathComponent)
        } else if isNIfTI, let image {
            loadNIfTI(image, header: header, path: path)
        } else if fileExtension == "hdr" {
            loadAnalyze(path)
        }
    }

    private func loadNIfTI(_ image: UnsafeMutableRawPointer, header: HorosNIfTIHeader, path: String) {
        let dims = header.dimensions
        // Every volume of the file lies where the first one does.
        let geometry = header.geometry(HorosNIfTIGetParameters(image),
                                       slice: VolumeStack(dimensions: dims).slice(ofFrame: horos_frameNo))
        horos_width = Int(dims[1])
        horos_height = Int(dims[2])
        horos_pixelSpacingX = geometry.spacing.x
        horos_pixelSpacingY = geometry.spacing.y
        horos_sliceInterval = geometry.interval
        horos_sliceThickness = geometry.spacing.z
        if let origin = geometry.origin, var orientation = geometry.orientation {
            horos_originX = origin.x
            horos_originY = origin.y
            horos_originZ = origin.z
            horos_isOriginDefined = true
            setOrientationDouble(&orientation)
            computeSliceLocation()
        }

        // This frame's slice, as nifti1_io reads it: in host order, any layout.
        var voxels: UnsafeMutableRawPointer?
        let count = horos_height * horos_width
        let read = HorosNIfTIReadSlice(image, Int32(truncatingIfNeeded: horos_frameNo), &voxels)
        var offset: UInt64 = 0, total: UInt64 = 0
        var bytesPerVoxel: Int32 = 0
        _ = HorosNIfTIDataFile(image, &offset, &total, &bytesPerVoxel)
        let datatype = header.datatype
        if read < 0 || voxels == nil || Int(read) < count * Int(bytesPerVoxel) {
            NSLog("---- NIfTI: frame %ld of %@ cannot be read", horos_frameNo, (path as NSString).lastPathComponent)
        } else if datatype == 128 {
            // Four bytes a pixel, alpha first, as the other readers keep colour.
            if let argb = imageBuffer(count * 4 + 100) {
                NIfTIImage.argb(voxels!.assumingMemoryBound(to: UInt8.self), count: count, into: argb.assumingMemoryBound(to: UInt8.self))
                horos_isRGB = true
                horos_fImage = argb.assumingMemoryBound(to: Float.self)
            } else {
                N2LogStackTraceMessage("*** Not enough memory - malloc failed")
            }
        } else if let values = imageBuffer(count * 4 + 100)?.assumingMemoryBound(to: Float.self) {
            let parameters = HorosNIfTIGetParameters(image)
            if NIfTIImage.scaledFloats(voxels!, datatype: datatype, count: count,
                                       slope: parameters.slope, intercept: parameters.intercept, into: values) {
                takeVolumePixels(values)
            } else {
                NSLog("---- NIfTI: %@ holds datatype %d, which is not shown", (path as NSString).lastPathComponent, Int32(datatype))
                if values != horos_fExternalOwnedImage { free(values) }
            }
        } else {
            N2LogStackTraceMessage("*** Not enough memory - malloc failed")
        }
        free(voxels)
    }

    /// The grey pixels of a volume's frame. One the file has no finite value for,
    /// as outside the mask of a statistical map, is shown and has nothing to measure.
    private func takeVolumePixels(_ values: UnsafeMutablePointer<Float>) {
        horos_fImage = values
        quantitativeFrame = QuantitativeFrame.fillingHoles(in: values, width: horos_width, height: horos_height)
    }

    private func loadAnalyze(_ path: String) {
        let imagePath = Self.imagePath(path)
        guard FileManager.default.fileExists(atPath: imagePath),
              let file = FileManager.default.contents(atPath: path), let header = AnalyzeHeader(file) else { return }
        horos_height = header.height
        horos_width = header.width
        horos_pixelSpacingX = Double(header.pixelSpacingX)
        horos_pixelSpacingY = Double(header.pixelSpacingY)
        horos_sliceThickness = Double(header.sliceThickness)
        horos_sliceInterval = Double(header.sliceThickness)
        let frame = AnalyzeImage.frame(horos_frameNo, ofFileAt: imagePath, header: header,
                                       name: (path as NSString).lastPathComponent)
        for message in frame.messages { NSLog("%@", message) }
        guard let pixels = frame.pixels else { return }
        if let values = imageBuffer(header.width * header.height * 4 + 100)?.assumingMemoryBound(to: Float.self) {
            values.update(from: pixels, count: pixels.count)
            takeVolumePixels(values)
        } else {
            N2LogStackTraceMessage("*** Not enough memory - malloc failed")
        }
    }
}

extension HorosNIfTIHeader {
    /// `dim`: how many dimensions are in use, then the size of each.
    var dimensions: [Int16] { withUnsafeBytes(of: dim) { Array($0.bindMemory(to: Int16.self)) } }

    /// Where slice `slice` of a volume lies, by the transforms of `parameters`
    /// that the header says are there.
    func geometry(_ parameters: HorosNIfTIParameters, slice: Int) -> NIfTIImage.Geometry {
        NIfTIImage.geometry(
            pixdim: SIMD3(pixdim.1, pixdim.2, pixdim.3), units: parameters.spatialUnits, frame: slice,
            qform: qformCode > 0 ? withUnsafeBytes(of: parameters.qform) { Array($0.bindMemory(to: Float.self)) } : nil,
            sform: sformCode > 0 ? withUnsafeBytes(of: parameters.sform) { Array($0.bindMemory(to: Float.self)) } : nil)
    }
}
