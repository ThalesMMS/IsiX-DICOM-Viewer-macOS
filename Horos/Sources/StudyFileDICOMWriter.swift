//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation
import ImageIO
import IsiXDICOMFile

/// Why a file was not converted.
enum StudyFileConversionError: Error, Equatable {
    /// ImageIO could not read an image of the file.
    case unreadableImage
    /// The image cannot be a DICOM image (StudyFileImport.imageRefusal).
    case refusedImage(String)
    /// The PDF could not be encapsulated.
    case unreadablePDF
    /// DCMTK could not write the object; the condition it gave.
    case notWritten(String)
}

/// The DICOM objects of StudyFileImport, written by DCMTK through the file
/// adapter (IsiXDCMTKFile): a Secondary Capture made of an image file, and
/// the attributes of a converted object set over a file already written, the
/// Encapsulated PDF the report conversion writes. Text is UTF-8, as the
/// objects declare.
enum StudyFileDICOMWriter {

    static let explicitLittleEndian = "1.2.840.10008.1.2.1"

    /// The pixels of an image, 8 bits a sample, row by row from the top left.
    struct Pixels: Equatable {
        let width: Int
        let height: Int
        /// 1 for grey, 3 for RGB.
        let samplesPerPixel: Int
        let bytes: Data
    }

    /// The picture of the file at `url`, its first image unless an HEIF file
    /// says which one it is, as ImageIO decodes it. A grey
    /// image stays grey in its own grey space, an sRGB or untagged colour
    /// image keeps its values, and a colour image with another profile (Display
    /// P3, Adobe RGB, CMYK...) is converted to sRGB, the space a DICOM RGB image
    /// without a profile is shown in. Deeper samples become 8 bits. Transparent
    /// pixels are composited over black, as the application's other exports do.
    /// The image is turned as its orientation says, as the Finder shows it:
    /// ImageIO gives the pixels as they are stored.
    static func pixels(ofImageAt url: URL) throws -> Pixels {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw StudyFileConversionError.unreadableImage
        }
        return try pixels(of: source)
    }

    private static func pixels(of source: CGImageSource) throws -> Pixels {
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard CGImageSourceGetCount(source) > index,
              let image = CGImageSourceCreateImageAtIndex(source, index, nil) else {
            throw StudyFileConversionError.unreadableImage
        }
        let width = image.width, height = image.height
        if let refusal = StudyFileImport.imageRefusal(width: width, height: height) {
            throw StudyFileConversionError.refusedImage(refusal)
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let orientation = properties?[kCGImagePropertyOrientation] as? Int
        let hasProfile = properties?[kCGImagePropertyProfileName] != nil
        let imageSpace = image.colorSpace
        let model = imageSpace?.model ?? .unknown

        if model == .monochrome, let grey = imageSpace {
            // The image's own grey space: drawing does not convert its values.
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: grey, bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw StudyFileConversionError.unreadableImage
            }
            draw(image, in: context)
            return try pixels(of: context, orientation: orientation, bytesPerPixel: 1, samplesPerPixel: 1)
        }

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let keepsValues = model == .rgb && (!hasProfile || imageSpace?.name == CGColorSpace.sRGB)
        let space = keepsValues ? (imageSpace ?? sRGB) : sRGB
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw StudyFileConversionError.unreadableImage
        }
        draw(image, in: context)
        return try pixels(of: context, orientation: orientation, bytesPerPixel: 4, samplesPerPixel: 3)
    }

    /// The first `samplesPerPixel` bytes of each pixel of `context`, turned
    /// as `orientation` says.
    private static func pixels(of context: CGContext, orientation: Int?, bytesPerPixel: Int, samplesPerPixel: Int) throws -> Pixels {
        guard let data = context.data else { throw StudyFileConversionError.unreadableImage }
        let shown = StudyFileImport.ShownPixels(orientation: orientation, width: context.width, height: context.height,
                                                bytesPerPixel: bytesPerPixel, bytesPerRow: context.bytesPerRow)
        let stored = data.assumingMemoryBound(to: UInt8.self)
        var bytes = Data(count: shown.width * shown.height * samplesPerPixel)
        bytes.withUnsafeMutableBytes { buffer in
            let out = buffer.bindMemory(to: UInt8.self)
            var o = 0
            for row in 0..<shown.height {
                var pixel = shown.first + row * shown.nextRow
                for _ in 0..<shown.width {
                    for sample in 0..<samplesPerPixel { out[o + sample] = stored[pixel + sample] }
                    o += samplesPerPixel
                    pixel += shown.nextColumn
                }
            }
        }
        return Pixels(width: shown.width, height: shown.height, samplesPerPixel: samplesPerPixel, bytes: bytes)
    }

    /// The pixels of a page of a TIFF file, as those of a file of that page alone.
    private static func pixels(ofPage page: Int, of tiff: TIFFPages) throws -> Pixels {
        guard let file = tiff.file(ofPage: page), let source = CGImageSourceCreateWithData(file as CFData, nil) else {
            throw StudyFileConversionError.unreadableImage
        }
        return try pixels(of: source)
    }

    /// Build only the patient, study, document and pixel modules. In
    /// particular an illustration has no spatial relation to the scanner.
    struct Draft {
        let series: StudyFileImport.Series
        let instance: String
        let sources: [String: String]
        let pixels: Pixels?
        let bytes: Data

        var sopClass: String {
            pixels == nil ? StudyFileImport.encapsulatedPDFStorage : StudyFileImport.secondaryCaptureStorage
        }
        var sourceTag: UInt32 { pixels == nil ? 0x0042_0013 : 0x0008_2112 }
        var dataTag: UInt32 { pixels == nil ? 0x0042_0011 : 0x7fe0_0010 }

        init(data: Data, isPDF: Bool, series: StudyFileImport.Series, operation: UUID,
             sources: [String: String]) throws {
            self.series = series
            self.sources = sources
            self.instance = StudyFileImport.documentInstanceUID(for: operation)
            if isPDF {
                guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider),
                      !pdf.isEncrypted, pdf.numberOfPages > 0, pdf.page(at: 1) != nil else {
                    throw StudyFileConversionError.unreadablePDF
                }
                pixels = nil
                bytes = data
            } else {
                guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetType(image) as String? == "public.png", CGImageSourceGetCount(image) == 1,
                      let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int,
                      let height = properties[kCGImagePropertyPixelHeight] as? Int,
                      StudyFileImport.imageRefusal(width: width, height: height) == nil,
                      width * height <= 64 * 1024 * 1024,
                      (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1 else {
                    throw StudyFileConversionError.unreadableImage
                }
                let decoded = try StudyFileDICOMWriter.pixels(of: image)
                self.pixels = decoded
                self.bytes = decoded.bytes
            }
        }

        func write(for study: StudyFileImport.StudyValues, to path: String) throws {
            let file = IsiXDCMTKFile()
            let dataset = file.dataset
            let attributes = StudyFileImport.attributes(of: pixels == nil ? .pdf : .image, study: study, series: series,
                                                       instanceNumber: 1, documentTitle: series.description, created: Date())
            try put(attributes, in: dataset)
            try dataset.putString(instance, forTag: 0x0008_0018)
            // A draft may contain identifying text in the document itself.
            try dataset.putString("YES", forTag: 0x0028_0301)
            if let pixels {
                try put(StudyFileImport.imagePixelAttributes(width: pixels.width, height: pixels.height,
                                                            samplesPerPixel: pixels.samplesPerPixel), in: dataset)
            } else {
                try dataset.insertEmptyElement(forTag: 0x0008_002a)
                try dataset.insertEmptySequence(forTag: 0x0040_a043)
                try dataset.putString("application/pdf", forTag: 0x0042_0012)
                try dataset.putString(String(bytes.count), forTag: 0x0042_0015)
            }
            for sop in sources.keys.sorted() {
                let source = try dataset.findOrCreateItem(at: -2, ofSequence: sourceTag)
                try source.putString(sources[sop]!, forTag: 0x0008_1150)
                try source.putString(sop, forTag: 0x0008_1155)
            }
            try dataset.putBytes(bytes, forTag: dataTag)
            try file.metaInfo.putString(sopClass, forTag: 0x0002_0002)
            try file.metaInfo.putString(instance, forTag: 0x0002_0003)
            try StudyFileDICOMWriter.write(file, to: path)
        }

        /// A previous import with this operation must agree with this
        /// payload, references, study and description before it can be reused.
        func matches(_ path: String, study: StudyFileImport.StudyValues, seriesUID: String) -> Bool {
            guard let file = try? IsiXDCMTKFile.file(atPath: path) else { return false }
            let dataset = file.dataset
            func value(_ tag: UInt32, in item: IsiXDCMTKItem) -> String? {
                item.firstString(forTag: tag).flatMap { String(data: $0, encoding: .utf8) }
            }
            for field in StudyFileImport.StudyField.allCases where !field.describesAcquisition {
                guard (value(field.tag, in: dataset) ?? "") == study[field] else { return false }
            }
            guard value(0x0020_000e, in: dataset) == seriesUID,
                  value(0x0008_0016, in: dataset) == sopClass, value(0x0008_0018, in: dataset) == instance,
                  value(0x0008_103e, in: dataset) == series.description,
                  let stored = dataset.bytes(forTag: dataTag), stored.count == bytes.count + bytes.count % 2,
                  stored.prefix(bytes.count) == bytes else { return false }
            if let pixels {
                var width: UInt16 = 0, height: UInt16 = 0
                guard dataset.getUInt16(&width, forTag: 0x0028_0011, index: 0), width == pixels.width,
                      dataset.getUInt16(&height, forTag: 0x0028_0010, index: 0), height == pixels.height else { return false }
            }
            for (index, sop) in sources.keys.sorted().enumerated() {
                guard let source = dataset.item(at: index, ofSequence: sourceTag),
                      value(0x0008_1150, in: source) == sources[sop],
                      value(0x0008_1155, in: source) == sop else { return false }
            }
            return dataset.item(at: sources.count, ofSequence: sourceTag) == nil
        }
    }

    /// `image` over the whole of `context`, pixel for pixel, over black.
    private static func draw(_ image: CGImage, in context: CGContext) {
        context.interpolationQuality = .none
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    /// What became of an image file: the objects written, one per page, the
    /// pages it has, and why the last page that is missing was not converted.
    struct ConvertedImage {
        var written: [String] = []
        let pages: Int
        var failure: String?
    }

    /// Writes a Secondary Capture of the image file at `url`, or of each page
    /// of a TIFF in their order, at the path `destination` gives for it and
    /// with the `attributes` of the one that comes after as many of the file.
    /// A page that cannot be converted leaves the others and takes no number.
    /// The other images a JPEG or an HEIC may hold are no pages: they are a
    /// preview or a map that goes with its picture.
    static func writeSecondaryCaptures(ofImageAt url: URL, attributes: (_ written: Int) -> [StudyFileImport.Attribute],
                                       to destination: () -> String?) -> ConvertedImage {
        let tiff = (try? Data(contentsOf: url, options: .mappedIfSafe)).flatMap { TIFFPages($0) }
        var result = ConvertedImage(pages: tiff?.count ?? 1)
        for page in 0..<result.pages {
            guard let path = destination() else {
                result.failure = "the database has no data folder"
                break
            }
            do {
                // A long document would keep the pixels of all its pages.
                try autoreleasepool {
                    let pixels = try tiff.map { try pixels(ofPage: page, of: $0) } ?? pixels(ofImageAt: url)
                    try writeSecondaryCapture(pixels, attributes: attributes(result.written.count), to: path)
                }
                result.written.append(path)
            } catch {
                try? FileManager.default.removeItem(atPath: path)
                result.failure = result.pages > 1 ? "page \(page + 1): \(error)" : "\(error)"
            }
        }
        return result
    }

    /// Writes at `path` a Secondary Capture of `pixels` with `attributes`
    /// (StudyFileImport.attributes) and a new SOP Instance UID, in Explicit
    /// VR Little Endian.
    static func writeSecondaryCapture(_ pixels: Pixels, attributes: [StudyFileImport.Attribute], to path: String) throws {
        let file = IsiXDCMTKFile()
        let pixelModule = StudyFileImport.imagePixelAttributes(width: pixels.width, height: pixels.height,
                                                               samplesPerPixel: pixels.samplesPerPixel)
        let instance = IsiXDCMTKFile.generateUID(root: .instance)
        do {
            try put(attributes + pixelModule + [StudyFileImport.Attribute(0x0008_0018, instance)], in: file.dataset)
            try file.dataset.putBytes(pixels.bytes, forTag: 0x7fe0_0010)
            try file.metaInfo.putString(StudyFileImport.secondaryCaptureStorage, forTag: 0x0002_0002)
            try file.metaInfo.putString(instance, forTag: 0x0002_0003)
        } catch {
            throw StudyFileConversionError.notWritten(conditionText(of: error))
        }
        try write(file, to: path)
    }

    /// Sets `attributes` over the DICOM file at `path` and writes it again in
    /// its place.
    static func setAttributes(_ attributes: [StudyFileImport.Attribute], ofFileAt path: String) throws {
        do {
            let file = try IsiXDCMTKFile.file(atPath: path)
            file.loadAllDataIntoMemory()
            try put(attributes, in: file.dataset)
            try write(file, to: path)
        } catch let error as StudyFileConversionError {
            throw error
        } catch {
            throw StudyFileConversionError.notWritten(conditionText(of: error))
        }
    }

    private static func put(_ attributes: [StudyFileImport.Attribute], in dataset: IsiXDCMTKItem) throws {
        for attribute in attributes {
            try dataset.putString(attribute.value, forTag: attribute.tag)
        }
    }

    /// Writes `file` beside `path` and moves it over `path`, so that a failed
    /// write leaves no partial object where the database would index it.
    private static func write(_ file: IsiXDCMTKFile, to path: String) throws {
        let temporary = IsiXDCMTKFile.temporaryPath(beside: path)
        do {
            try file.write(toPath: temporary, transferSyntax: explicitLittleEndian, removingPadding: true)
        } catch {
            try? FileManager.default.removeItem(atPath: temporary)
            throw StudyFileConversionError.notWritten(conditionText(of: error))
        }
        if rename(temporary, path) != 0 {
            let reason = String(cString: strerror(errno))
            try? FileManager.default.removeItem(atPath: temporary)
            throw StudyFileConversionError.notWritten(reason)
        }
    }

    /// The text of the condition an adapter error carries.
    private static func conditionText(of error: Error) -> String {
        ((error as NSError).userInfo[IsiXDCMTKConditionTextKey] as? String) ?? error.localizedDescription
    }
}
