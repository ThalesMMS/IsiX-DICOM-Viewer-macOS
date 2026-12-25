#!/usr/bin/env python3
"""Images and PDFs become DICOM objects of an existing study.

Database window > File > Import > Import Images and PDFs into Selected Study…,
the same item of the list's contextual menu and a drop of such files on a
study row convert JPEG, PNG, TIFF and HEIC files into Secondary Capture images and
PDF files into Encapsulated PDF documents of a new series of that study
(StudyFileImporter). The attributes are IsiXDICOMFile's StudyFileImport; the
objects are written by StudyFileDICOMWriter through the DCMTK file adapter.

StudyFileDICOMWriter.swift is compiled as it is written, with the IsiXDICOMFile
module and the DCMTK adapters of the Debug build (horos_reader.py), into a
driver that converts synthetic files this test writes itself:

- an RGB PNG, an RGB TIFF and a grey PNG, whose pixels must come back
  identical; an RGBA PNG, composited over black; a JPEG made of the RGB PNG by
  sips, within the error of its compression;
- a colour and a grey JPEG of four unequal blocks in each of the eight Exif
  orientations, which must come out as the Finder shows them: the pixels of
  the JPEG without an orientation, turned and mirrored as the Exif standard
  defines each one;
- images and TIFFs of several pages together: one instance per page, in the
  order of the pages, numbered through the files; the smaller copy a TIFF
  keeps of a page is not one, wherever it is; a TIFF with a page compressed in
  a way ImageIO does not read gives its other pages and says one is missing;
- an HEIC and an HEIF photo with a Display P3 profile and the orientation of a
  phone held upright, which must come out turned, with its colours in sRGB;
- an Encapsulated PDF written by HorosDICOMWriter with the values the
  reports' conversion gives an object without a source file (an empty
  patient name, series 0, a report description), over which the study's
  attributes are set, as StudyFileImporter does after that conversion;
- a file that is not an image, which must be refused.

pydicom then reads every object: the SOP class, UTF-8 text, the patient and
study of the study (a non-ASCII name with its components), one series per
kind with instances numbered from 1, the conversion type, the pixel module and
the pixels against the source, and the PDF bytes.

Usage: python test-study-file-import.py PRODUCTS_DIR PYTHON
       PYTHON has pydicom and numpy
"""
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from dcmtk_build import BUILD, ROOT
import horos_reader

if len(sys.argv) != 3:
    print('skipped: needs the DCMTK of the Debug build and a Python with pydicom/numpy: PRODUCTS_DIR PYTHON',
          file=sys.stderr)
    raise SystemExit(2)
products, python = Path(sys.argv[1]).resolve(), sys.argv[2]
if horos_reader.missing(products):
    print('skipped: %s: PRODUCTS_DIR PYTHON' % horos_reader.missing(products), file=sys.stderr)
    raise SystemExit(2)

WIDTH, HEIGHT = 7, 5


def rgb_pixels():
    """An asymmetric pattern: a white square in the top left corner tells a flip."""
    rows = []
    for y in range(HEIGHT):
        row = []
        for x in range(WIDTH):
            if x < 2 and y < 2:
                row.append((255, 255, 255))
            else:
                row.append(((x * 37 + y * 11) % 256, (x * 5 + y * 53) % 256, (200 - x * 13 - y * 7) % 256))
        rows.append(row)
    return rows


def png(path, rows, colour_type):
    """A PNG without colour chunks (no profile), 8 bits a sample, filter 0."""
    channels = {0: 1, 2: 3, 6: 4}[colour_type]
    raw = b''.join(b'\0' + bytes(v for pixel in row for v in (pixel if channels > 1 else (pixel,))) for row in rows)
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)
    header = struct.pack('>IIBBBBB', len(rows[0]), len(rows), 8, colour_type, 0, 0, 0)
    path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header) + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))


def oriented_jpeg(path, jpeg, orientation):
    """The JPEG file `jpeg` with an Exif block that says `orientation` and nothing else, in place of its own."""
    kept, at = b'', 2
    while jpeg[at + 1] != 0xda:
        end = at + 2 + struct.unpack('>H', jpeg[at + 2:at + 4])[0]
        if jpeg[at + 1] != 0xe1:
            kept += jpeg[at:end]
        at = end
    exif = b'Exif\0\0' + struct.pack('>2sHIHHHIHHI', b'MM', 42, 8, 1, 0x0112, 3, 1, orientation, 0, 0)
    path.write_bytes(jpeg[:2] + b'\xff\xe1' + struct.pack('>H', len(exif) + 2) + exif + kept + jpeg[at:])


def tiff(path, *pages):
    """A baseline RGB TIFF, little endian, each page of one strip: its rows,
    its NewSubfileType and its compression, 1 for none."""
    file = b'II*\0' + struct.pack('<I', 8)
    for index, (rows, subfile, compression) in enumerate(pages):
        width, height = len(rows[0]), len(rows)
        data = bytes(v for row in rows for pixel in row for v in pixel)
        entries = [(254, 4, 1, subfile), (256, 3, 1, width), (257, 3, 1, height), (258, 3, 3, None), (259, 3, 1, compression),
                   (262, 3, 1, 2), (273, 4, 1, None), (277, 3, 1, 3), (278, 3, 1, height), (279, 4, 1, len(data)), (284, 3, 1, 1)]
        bits_offset = len(file) + 2 + len(entries) * 12 + 4
        data_offset = bits_offset + 6
        ifd = struct.pack('<H', len(entries))
        for tag, kind, count, value in entries:
            if tag == 258:
                value = bits_offset
            elif tag == 273:
                value = data_offset
            ifd += struct.pack('<HHI', tag, kind, count) + (struct.pack('<HH', value, 0) if kind == 3 and count == 1
                                                             else struct.pack('<I', value))
        data += b'\0' * (len(data) % 2)
        ifd += struct.pack('<I', data_offset + len(data) if index + 1 < len(pages) else 0)
        file += ifd + struct.pack('<HHH', 8, 8, 8) + data
    path.write_bytes(file)


# Two rows of two blocks, 16 and 32 pixels wide and 16 high: whole blocks of the JPEG compression.
BLOCKS = [[(250, 250, 250), (200, 60, 40)], [(40, 160, 70), (30, 40, 120)]]

PDF = b'%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\ntrailer << /Root 1 0 R >>\n%%EOF\n'

PROBE = r'''
import CoreGraphics
import Foundation
import ImageIO
import IsiXDICOMFile

/// Writes at `url` an HEIC photo as a phone does: `blocks`, two rows of two
/// colours of the Display P3 space, 64 and 128 pixels wide and 64 high, with
/// the Exif orientation 6.
private func writePhoto(_ blocks: [[[UInt8]]], to url: URL) -> Bool {
    var pixels = Data()
    for row in 0..<128 {
        for column in 0..<192 { pixels.append(contentsOf: blocks[row / 64][column < 64 ? 0 : 1] + [255]) }
    }
    guard let space = CGColorSpace(name: CGColorSpace.displayP3), let provider = CGDataProvider(data: pixels as CFData),
          let image = CGImage(width: 192, height: 128, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 192 * 4, space: space,
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                              decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let file = CGImageDestinationCreateWithURL(url as CFURL, "public.heic" as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(file, image, [kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
    return CGImageDestinationFinalize(file)
}

@_cdecl("StudyImportProbeMain")
public func studyImportProbeMain(_ folderText: UnsafePointer<CChar>) -> Int32 {
    let folder = URL(fileURLWithPath: String(cString: folderText))
    // Loads the DCMTK dictionary beside the executable, as the application does at launch.
    _ = IsiXDCMTKDictionary.valueRepresentation(forTag: 0x0010_0010)
    let study = StudyFileImport.StudyValues([
        .patientName: "Müller^José", .patientID: "PID-738", .patientBirthDate: "19700131", .patientSex: "O",
        .studyInstanceUID: "1.2.826.0.1.3680043.2.1125.77.1", .studyID: "42", .studyDate: "20260926",
        .studyTime: "123456", .accessionNumber: "ACC-1", .studyDescription: "Tórax",
        .referringPhysicianName: "House^Gregory", .institutionName: "Hôpital 1", .performingPhysicianName: "Cuddy^Lisa"])
    let numbers = StudyFileImport.newSeriesNumbers(existing: [1, 2, 5002], count: 2)
    let imageSeries = StudyFileImport.Series(uid: IsiXDCMTKFile.generateUID(root: .series), number: numbers[0],
                                             description: StudyFileImport.seriesDescription(of: .image))
    let pdfSeries = StudyFileImport.Series(uid: IsiXDCMTKFile.generateUID(root: .series), number: numbers[1],
                                           description: StudyFileImport.seriesDescription(of: .pdf))
    let created = Date()
    let selection = StudyFileImport.selection(of: ["rgb.png", "rgb.tif", "grey.png", "rgba.png", "rgb.jpg",
                                                   "letter.pdf", "notes.txt"].map { folder.appendingPathComponent($0).path })
    guard selection.refused.map({ ($0 as NSString).lastPathComponent }) == ["notes.txt"], selection.pdfs.count == 1 else {
        print("FAIL: selection \(selection)")
        return 1
    }
    var instance = 1
    for source in selection.images {
        let name = ((source as NSString).lastPathComponent as NSString).deletingPathExtension
        let suffix = (source as NSString).pathExtension
        do {
            let pixels = try StudyFileDICOMWriter.pixels(ofImageAt: URL(fileURLWithPath: source))
            let attributes = StudyFileImport.attributes(of: .image, study: study, series: imageSeries, instanceNumber: instance,
                                                        documentTitle: name, created: created)
            try StudyFileDICOMWriter.writeSecondaryCapture(pixels, attributes: attributes,
                                                           to: folder.appendingPathComponent("\(name)-\(suffix).dcm").path)
            print("written \(name)-\(suffix).dcm as instance \(instance)")
            instance += 1
        } catch {
            print("FAIL: \(source): \(error)")
            return 1
        }
    }
    for name in ["colour", "grey"].flatMap({ kind in (0...8).map { "\(kind)-orientation-\($0)" } }) {
        do {
            let pixels = try StudyFileDICOMWriter.pixels(ofImageAt: folder.appendingPathComponent("\(name).jpg"))
            let attributes = StudyFileImport.attributes(of: .image, study: study, series: imageSeries, instanceNumber: instance,
                                                        documentTitle: name, created: created)
            try StudyFileDICOMWriter.writeSecondaryCapture(pixels, attributes: attributes, to: folder.appendingPathComponent("\(name).dcm").path)
            instance += 1
        } catch {
            print("FAIL: \(name): \(error)")
            return 1
        }
    }
    for name in ["photo.heic", "photo.heif"] {
        let url = folder.appendingPathComponent(name)
        guard StudyFileImport.kind(ofPath: url.path) == .image, writePhoto(%(blocks)s, to: url) else {
            print("FAIL: \(name) is not taken, or this Mac writes no HEIC")
            return 1
        }
        let image = StudyFileDICOMWriter.writeSecondaryCaptures(ofImageAt: url, attributes: {
            StudyFileImport.attributes(of: .image, study: study, series: imageSeries, instanceNumber: $0 + 1, documentTitle: name, created: created)
        }, to: { url.appendingPathExtension("dcm").path })
        guard image.written.count == 1, image.failure == nil else {
            print("FAIL: \(name) gave \(image)")
            return 1
        }
    }
    // The files of one import, numbered as StudyFileImporter numbers them.
    var number = 1
    for (name, count, pages) in [("page1.png", 1, 1), ("page2.tif", 3, 3), ("page3.tif", 2, 3), ("page4.png", 1, 1), ("notes.txt", 0, 1)] {
        let first = number
        let image = StudyFileDICOMWriter.writeSecondaryCaptures(ofImageAt: folder.appendingPathComponent(name), attributes: {
            StudyFileImport.attributes(of: .image, study: study, series: imageSeries, instanceNumber: first + $0,
                                       documentTitle: name, created: created)
        }, to: {
            folder.appendingPathComponent("import-\(UUID().uuidString).dcm").path
        })
        number += image.written.count
        guard image.written.count == count, image.pages == pages, (image.failure == nil) == (count == pages) else {
            print("FAIL: \(name) gave \(image)")
            return 1
        }
    }
    do {
        _ = try StudyFileDICOMWriter.pixels(ofImageAt: folder.appendingPathComponent("notes.txt"))
        print("FAIL: a text file was read as an image")
        return 1
    } catch StudyFileConversionError.unreadableImage {
        print("refused: notes.txt is not an image")
    } catch {
        print("FAIL: notes.txt: \(error)")
        return 1
    }

    // What the reports' conversion writes without a source file.
    let pdfPath = folder.appendingPathComponent("letter.dcm").path
    let report = HorosDICOMWriter()
    var ok = report.setValues([StudyFileImport.encapsulatedPDFStorage], forName: "SOPClassUID")
    for (name, value) in [("PatientsName", ""), ("PatientID", "0"), ("SeriesNumber", "0"), ("StudyID", "1"),
                          ("InstanceNumber", "1"), ("SeriesDescription", "Report PDF"), ("Modality", "OT"),
                          ("ConversionType", "WSD"), ("BurnedInAnnotation", "YES"),
                          ("MIMETypeOfEncapsulatedDocument", "application/pdf"),
                          ("StudyInstanceUID", HorosDICOMWriter.newStudyInstanceUID()),
                          ("SeriesInstanceUID", HorosDICOMWriter.newSeriesInstanceUID()),
                          ("SOPInstanceUID", HorosDICOMWriter.newSOPInstanceUID())] {
        ok = report.setValues([value], forName: name) && ok
    }
    ok = report.setEmptySequenceForName("ConceptNameCodeSequence") && ok
    let pdf = FileManager.default.contents(atPath: selection.pdfs[0]) ?? Data()
    ok = report.setData(pdf, forName: "EncapsulatedDocument", vr: "OB") && ok
    ok = report.write(toFile: pdfPath, transferSyntax: "1.2.840.10008.1.2.1") && ok
    guard ok else {
        print("FAIL: the Encapsulated PDF was not written")
        return 1
    }
    do {
        let attributes = StudyFileImport.attributes(of: .pdf, study: study, series: pdfSeries, instanceNumber: 1,
                                                    documentTitle: StudyFileImport.documentTitle(ofPath: selection.pdfs[0]),
                                                    created: created)
        try StudyFileDICOMWriter.setAttributes(attributes, ofFileAt: pdfPath)
    } catch {
        print("FAIL: letter.dcm: \(error)")
        return 1
    }
    print("written letter.dcm")
    return 0
}
'''

MAIN = r'''
#import <Foundation/Foundation.h>
extern "C" int StudyImportProbeMain(const char *folder);
int main(int argc, char **argv) { @autoreleasepool { return StudyImportProbeMain(argv[1]); } }
'''

CHECK = r'''
import glob
import sys
import numpy as np
import pydicom

folder = sys.argv[1]
W, H = %(width)d, %(height)d

def source_rgb():
    rows = []
    for y in range(H):
        for x in range(W):
            if x < 2 and y < 2:
                rows.append((255, 255, 255))
            else:
                rows.append(((x * 37 + y * 11) %% 256, (x * 5 + y * 53) %% 256, (200 - x * 13 - y * 7) %% 256))
    return np.array(rows, dtype=np.uint8).reshape(H, W, 3)

rgb = source_rgb()
grey = rgb[:, :, 1].copy()
alpha = np.fromfunction(lambda y, x: (x * 36 + y * 20) %% 256, (H, W), dtype=int).astype(np.uint8)
failures = []

def expect(condition, message):
    if not condition:
        failures.append(message)

def study_and_series(ds, name, sop_class, modality, series_number):
    expect(ds.SOPClassUID == sop_class, '%%s: SOP class %%s' %% (name, ds.SOPClassUID))
    expect(ds.file_meta.MediaStorageSOPClassUID == sop_class, '%%s: meta SOP class' %% name)
    expect(ds.file_meta.MediaStorageSOPInstanceUID == ds.SOPInstanceUID, '%%s: meta SOP instance' %% name)
    expect(str(ds.file_meta.TransferSyntaxUID) == '1.2.840.10008.1.2.1', '%%s: transfer syntax' %% name)
    expect(ds.SpecificCharacterSet == 'ISO_IR 192', '%%s: character set %%r' %% (name, ds.SpecificCharacterSet))
    expect(str(ds.PatientName) == 'Müller^José', '%%s: patient name %%r' %% (name, str(ds.PatientName)))
    expect(ds.PatientName.family_name == 'Müller' and ds.PatientName.given_name == 'José', '%%s: name components' %% name)
    expect(ds.PatientID == 'PID-738' and ds.PatientBirthDate == '19700131' and ds.PatientSex == 'O', '%%s: patient' %% name)
    expect(ds.StudyInstanceUID == '1.2.826.0.1.3680043.2.1125.77.1', '%%s: study UID %%s' %% (name, ds.StudyInstanceUID))
    expect(ds.StudyID == '42' and ds.StudyDate == '20260926' and ds.StudyTime == '123456', '%%s: study' %% name)
    expect(ds.AccessionNumber == 'ACC-1' and ds.StudyDescription == 'Tórax', '%%s: accession, description' %% name)
    expect(str(ds.ReferringPhysicianName) == 'House^Gregory', '%%s: referring physician' %% name)
    expect(ds.InstitutionName == 'Hôpital 1' and str(ds.PerformingPhysicianName) == 'Cuddy^Lisa', '%%s: institution, performer' %% name)
    expect(ds.Modality == modality and ds.ConversionType == 'WSD', '%%s: modality %%s, conversion' %% (name, ds.Modality))
    expect(int(ds.SeriesNumber) == series_number, '%%s: series number %%s' %% (name, ds.SeriesNumber))
    expect(len(ds.ContentDate) == 8 and len(ds.ContentTime) >= 6, '%%s: content date and time' %% name)

images = {}
for name in ('grey-png', 'rgb-png', 'rgb-tif', 'rgb-jpg', 'rgba-png'):
    ds = pydicom.dcmread('%%s/%%s.dcm' %% (folder, name))
    images[name] = ds
    study_and_series(ds, name, '1.2.840.10008.5.1.4.1.1.7', 'OT', 3)
    expect(ds.SeriesDescription == 'Imported images', '%%s: series description' %% name)
    expect(list(ds.ImageType) == ['DERIVED', 'SECONDARY'], '%%s: image type' %% name)
    expect(ds.Rows == H and ds.Columns == W, '%%s: %%s x %%s' %% (name, ds.Columns, ds.Rows))
    expect(ds.BitsAllocated == 8 and ds.BitsStored == 8 and ds.HighBit == 7 and ds.PixelRepresentation == 0,
           '%%s: bits' %% name)
    expect(ds.DateOfSecondaryCapture == ds.ContentDate, '%%s: date of secondary capture' %% name)
expect(len({ds.SeriesInstanceUID for ds in images.values()}) == 1, 'the images are in one series')
expect(len({ds.SOPInstanceUID for ds in images.values()}) == 5, 'each image has its own instance UID')
# Finder order of the names: grey.png, rgb.jpg, rgb.png, rgb.tif, rgba.png.
order = {name: int(ds.InstanceNumber) for name, ds in images.items()}
expect(order == {'grey-png': 1, 'rgb-jpg': 2, 'rgb-png': 3, 'rgb-tif': 4, 'rgba-png': 5}, 'instance numbers %%s' %% order)

g = images['grey-png']
expect(g.SamplesPerPixel == 1 and g.PhotometricInterpretation == 'MONOCHROME2', 'grey: pixel module')
expect(np.array_equal(g.pixel_array, grey), 'grey: pixels %%s' %% g.pixel_array.tolist())
for name in ('rgb-png', 'rgb-tif'):
    ds = images[name]
    expect(ds.SamplesPerPixel == 3 and ds.PhotometricInterpretation == 'RGB' and ds.PlanarConfiguration == 0,
           '%%s: pixel module' %% name)
    expect(np.array_equal(ds.pixel_array, rgb), '%%s: pixels differ from the source by up to %%d'
           %% (name, np.abs(ds.pixel_array.astype(int) - rgb).max()))
over_black = np.round(rgb.astype(float) * alpha[:, :, None] / 255.0)
error = np.abs(images['rgba-png'].pixel_array.astype(float) - over_black).max()
expect(error <= 1, 'rgba: composited over black within 1, off by %%s' %% error)
jpeg_error = np.abs(images['rgb-jpg'].pixel_array.astype(int) - rgb)
expect(jpeg_error.mean() <= 16 and images['rgb-jpg'].pixel_array[0, 0].min() >= 200,
       'jpeg: mean error %%.2f, top left %%s' %% (jpeg_error.mean(), images['rgb-jpg'].pixel_array[0, 0]))

# Exif: the side of the image shown the first stored row and the first stored column are on.
turned = {
    0: lambda a: a,                    # no Exif block
    1: lambda a: a,                    # top, left
    2: lambda a: a[:, ::-1],           # top, right
    3: lambda a: a[::-1, ::-1],        # bottom, right
    4: lambda a: a[::-1],              # bottom, left
    5: lambda a: a.swapaxes(0, 1),     # left, top
    6: lambda a: np.rot90(a, -1),      # right, top
    7: lambda a: a[::-1, ::-1].swapaxes(0, 1),  # right, bottom
    8: lambda a: np.rot90(a),          # left, bottom
}
blocks = np.array(%(blocks)r)
for kind in ('colour', 'grey'):
    stored = pydicom.dcmread('%%s/%%s-orientation-0.dcm' %% (folder, kind)).pixel_array
    expect(stored.shape[:2] == (32, 48) and stored.ndim == (3 if kind == 'colour' else 2), '%%s blocks: %%s' %% (kind, stored.shape))
    source = np.repeat(np.repeat(blocks, [16, 16], axis=0), [16, 32], axis=1)
    error = np.abs(stored.astype(int) - (source if kind == 'colour' else source[:, :, 1])).max()
    expect(error <= 6, '%%s blocks: off the source by %%d' %% (kind, error))
    for orientation, turn in turned.items():
        ds = pydicom.dcmread('%%s/%%s-orientation-%%d.dcm' %% (folder, kind, orientation))
        expect((ds.Rows, ds.Columns) == turn(stored).shape[:2] and np.array_equal(ds.pixel_array, turn(stored)),
               '%%s JPEG of orientation %%d: %%d x %%d, not as it is shown' %% (kind, orientation, ds.Columns, ds.Rows))

def srgb_of_p3(colour):
    """The sRGB values of a Display P3 colour: the two spaces have the same curve and the same white."""
    v = np.array(colour) / 255.0
    linear = np.where(v <= 0.04045, v / 12.92, ((v + 0.055) / 1.055) ** 2.4)
    linear = np.clip(np.array([[1.2249, -0.2247, 0.0], [-0.0420, 1.0419, 0.0], [-0.0197, -0.0786, 1.0979]]) @ linear, 0, 1)
    return 255 * np.where(linear <= 0.0031308, linear * 12.92, 1.055 * linear ** (1 / 2.4) - 0.055)

for name in ('photo.heic', 'photo.heif'):
    ds = pydicom.dcmread('%%s/%%s.dcm' %% (folder, name))
    expect(ds.SOPClassUID == '1.2.840.10008.5.1.4.1.1.7' and ds.PhotometricInterpretation == 'RGB', '%%s: not a Secondary Capture' %% name)
    expect((ds.Rows, ds.Columns) == (192, 128), '%%s: %%d x %%d, not upright' %% (name, ds.Columns, ds.Rows))
    if (ds.Rows, ds.Columns) != (192, 128):
        continue
    # Upright, the first stored row is at the right and the first stored column at the top.
    for (stored_row, stored_column), rows, columns in (((0, 0), (0, 64), (64, 128)), ((0, 1), (64, 192), (64, 128)),
                                                       ((1, 0), (0, 64), (0, 64)), ((1, 1), (64, 192), (0, 64))):
        # Away from the edges, which the compression blends.
        block = ds.pixel_array[rows[0] + 8:rows[1] - 8, columns[0] + 8:columns[1] - 8].astype(float)
        expected = srgb_of_p3(blocks[stored_row][stored_column])
        error = np.abs(block - expected).max()
        expect(error <= 6, '%%s: block %%d, %%d off by %%.1f' %% (name, stored_row, stored_column, error))

# page1.png is shade 0; page2.tif has shades 1, 2 and 3; the second of the three pages of page3.tif is unread; page4.png.
imported = sorted((pydicom.dcmread(path) for path in glob.glob(folder + '/import-*.dcm')), key=lambda ds: int(ds.InstanceNumber))
expect([int(ds.InstanceNumber) for ds in imported] == [1, 2, 3, 4, 5, 6, 7],
       'pages: instances %%s' %% [int(ds.InstanceNumber) for ds in imported])
for instance, (ds, shade) in enumerate(zip(imported, [0, 1, 2, 3, 4, 6, 7]), 1):
    expect(ds.SeriesInstanceUID == images['rgb-png'].SeriesInstanceUID, 'page %%d: another series' %% instance)
    expect(np.array_equal(ds.pixel_array, (rgb + 30 * shade).astype(np.uint8)), 'page %%d: not the pixels of its page' %% instance)

p = pydicom.dcmread(folder + '/letter.dcm')
study_and_series(p, 'pdf', '1.2.840.10008.5.1.4.1.1.104.1', 'DOC', 4)
expect(p.SeriesInstanceUID != g.SeriesInstanceUID, 'pdf: a series of its own')
expect(p.SeriesDescription == 'Imported PDF' and p.DocumentTitle == 'letter', 'pdf: description and title')
expect(int(p.InstanceNumber) == 1 and p.MIMETypeOfEncapsulatedDocument == 'application/pdf', 'pdf: instance, MIME type')
pdf = open(folder + '/letter.pdf', 'rb').read()
expect(p.EncapsulatedDocument.rstrip(b'\0') == pdf.rstrip(b'\0'), 'pdf: bytes')
expect(p.BurnedInAnnotation == 'YES' and p.ConceptNameCodeSequence == [], 'pdf: the conversion\'s own attributes stay')

for failure in failures:
    print('FAIL: ' + failure)
if not failures:
    print('PASS: 5 Secondary Captures and 1 Encapsulated PDF carry the study, their series and the source pixels, '
          '2 JPEGs come out as shown in the 8 orientations, a photo in HEIC upright and in sRGB, and a TIFF '
          'gives an instance for each of its pages')
sys.exit(1 if failures else 0)
''' % {'width': WIDTH, 'height': HEIGHT, 'blocks': BLOCKS}

with tempfile.TemporaryDirectory(prefix='isix-study-file-import-') as work:
    work = Path(work)
    out = work / 'out'
    out.mkdir()
    rows = rgb_pixels()
    png(out / 'rgb.png', rows, 2)
    tiff(out / 'rgb.tif', (rows, 0, 1))
    pages = [[[tuple((v + 30 * shade) % 256 for v in pixel) for pixel in row] for row in rows] for shade in range(8)]
    png(out / 'page1.png', pages[0], 2)
    tiff(out / 'page2.tif', (pages[1], 2, 1), ([row[:3] for row in rows[:2]], 1, 1), (pages[2], 2, 1), (pages[3], 2, 1))
    tiff(out / 'page3.tif', (pages[4], 2, 1), (pages[5], 2, 34999), (pages[6], 2, 1))
    png(out / 'page4.png', pages[7], 2)
    png(out / 'grey.png', [[pixel[1] for pixel in row] for row in rows], 0)
    png(out / 'rgba.png', [[pixel + ((x * 36 + y * 20) % 256,) for x, pixel in enumerate(row)] for y, row in enumerate(rows)], 6)
    subprocess.run(['sips', '-s', 'format', 'jpeg', '-s', 'formatOptions', '100', str(out / 'rgb.png'),
                    '--out', str(out / 'rgb.jpg')], check=True, capture_output=True)
    blocks = [[row[0]] * 16 + [row[1]] * 32 for row in BLOCKS for _ in range(16)]
    for kind, colour_type in (('colour', 2), ('grey', 0)):
        png(work / (kind + '.png'), blocks if colour_type else [[pixel[1] for pixel in row] for row in blocks], colour_type)
        subprocess.run(['sips', '-s', 'format', 'jpeg', '-s', 'formatOptions', '100', str(work / (kind + '.png')),
                        '--out', str(out / (kind + '-orientation-0.jpg'))], check=True, capture_output=True)
        for orientation in range(1, 9):
            oriented_jpeg(out / f'{kind}-orientation-{orientation}.jpg',
                          (out / (kind + '-orientation-0.jpg')).read_bytes(), orientation)
    (out / 'letter.pdf').write_bytes(PDF)
    (out / 'notes.txt').write_text('not an image\n')

    objects = horos_reader.host_objects(products, work)
    modules = work / 'modules'
    (work / 'probe.swift').write_text(PROBE.replace('%(blocks)s', str([[list(colour) for colour in row] for row in BLOCKS])))
    probe = work / 'probe.o'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-strict-concurrency=complete', '-parse-as-library',
                    '-module-name', 'StudyImportProbe', '-target', 'arm64-apple-macos15.0', '-wmo', '-c',
                    '-import-objc-header', str(work / 'horos-writer-bridge.h'),
                    '-Xcc', '-I' + str(horos_reader.ADAPTERS), '-Xcc', '-I' + str(ROOT / 'Horos/Sources'),
                    '-Xcc', '-I' + str(modules), '-I', str(modules),
                    str(ROOT / 'Horos/Sources/StudyFileDICOMWriter.swift'), str(work / 'probe.swift'),
                    '-o', str(probe)], check=True)
    (work / 'main.mm').write_text(MAIN)
    driver = work / 'bin/driver'
    driver.parent.mkdir()
    shipped = BUILD.parent.parent.parent / 'Products' / BUILD.name / 'DCMTK/dicom.dic'
    if shipped.is_file():
        shutil.copy(shipped, driver.parent / 'dicom.dic')
    subprocess.run(['xcrun', 'clang++', '-std=c++17', '-fno-objc-arc', '-w', '-mmacosx-version-min=15.0',
                    '-x', 'objective-c++', str(work / 'main.mm'), '-x', 'none', str(probe), *objects,
                    '-framework', 'Foundation', *horos_reader.link_flags(products), '-o', str(driver)], check=True)
    subprocess.run([str(driver), str(out)], check=True)
    result = subprocess.run([python, '-c', CHECK, str(out)])
    sys.exit(result.returncode)
