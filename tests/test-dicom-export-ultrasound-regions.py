#!/usr/bin/env python3
"""The calibration of a picture exported over an ultrasound image.

An ultrasound image is calibrated by regions, each with its scale and units:
in a duplex the Doppler strip is in seconds and cm/s, under tissue in
centimetres. A capture of it was written with one Pixel Spacing, which gave
millimetres to a line drawn in the strip.

The rules are IsiXDICOMFile's, with their own tests. Checked here:

- in the sources, with no build: the capture of a view and the export of the
  2D viewer tell the exporter which ultrasound image they show, but for
  several viewers or tiles in one picture, and the exporter forgets it after
  each write;
- in files, with DICOMExport.swift and DICOMExport+Dataset.swift compiled as
  they are written (tests/dicom_export_harness.py; exit 2 without the DCMTK of
  the Debug build): over a duplex of 64 x 48 made by dump2dcm, a picture at 1.5
  times carries both regions in its own rows and columns and no Pixel Spacing,
  the same picture without its place carries neither, and the image in place
  keeps the regions of its source, with the scale the user calibrated it to, as
  a picture and in 16 bits; over tissue alone the picture has its Pixel Spacing,
  as it had.
"""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dicom_export_harness  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []


def code(name):
    """A source without its comments and with its spaces made one."""
    text = (root / 'Horos/Sources' / name).read_text(encoding='utf-8')
    return ' '.join(' '.join(line.split('//')[0] for line in text.split('\n')).split())


for name, needed in [
        ('ViewSecondaryCapture.swift', 'exportDCM?.shownUltrasound = assembled ? nil : Self.shownUltrasound(in: view)'),
        ('ViewerImageExporter.swift', 'if !inOnePlane { exportDCM?.pixelTransform = .reformatted } else if let imageView {'),
        ('ViewerImageExporter.swift', 'exportDCM?.shownUltrasound = ViewSecondaryCapture.shownUltrasound(in: imageView) }'),
        ('DICOMExport.swift', 'defer { shownUltrasound = nil }'),
        # What the file places in its rows and columns goes once the series is mirrored or turned in its pixels:
        # the image says so to the export, its copies too, until it is read again.
        ('ViewSecondaryCapture.swift', 'transform.showsImage(movedBy: view.curDCM?.seriesMoves ?? []) return transform'),
        ('ViewSecondaryCapture.swift', 'series.showsImage(movedBy: pix.seriesMoves)'),
        # The regions were moved with the pixels: the export gets them as the file has them.
        ('ViewSecondaryCapture.swift', '.values.turnedBack(from: pix.seriesMoves, width: pix.pwidth, height: pix.pheight)'),
        ('ViewSecondaryCapture.swift', 'spacingX: series.isIdentity ? pix.pixelSpacingX : 0, spacingY: series.isIdentity ? pix.pixelSpacingY : 0,'),
        ('ViewerController+SeriesTransforms.swift', 'dcm.seriesMoves.append(operation)'),
        ('DCMPix.swift', 'copy.seriesMoves = seriesMoves'),
        ('DCMPix+Loading.swift', 'self.seriesMoves = []'),
        ('DICOMExport.swift', 'shownUltrasound: shownUltrasound,')]:
    if needed not in code(name):
        failures.append('%s lacks "%s"' % (name, needed))
if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    raise SystemExit(1)

REGION = r'''(fffe,e000) na
(0018,6012) US %d
(0018,6014) US %d
(0018,6016) UL 0
(0018,6018) UL 0
(0018,601a) UL %d
(0018,601c) UL 63
(0018,601e) UL %d
(0018,6020) SL 0
(0018,6022) SL %d
(0018,6024) US %d
(0018,6026) US %d
(0018,6028) FD 0
(0018,602a) FD 0
(0018,602c) FD %s
(0018,602e) FD %s
(fffe,e00d) na
'''
TISSUE = REGION % (1, 1, 0, 23, 0, 3, 3, '0.02', '0.02')
STRIP = REGION % (3, 3, 24, 47, 12, 4, 7, '0.005', '-0.5')
SOURCE = r'''
(0002,0002) UI =UltrasoundImageStorage
(0002,0003) UI [1.2.826.0.1.3680043.8.498.6100.1]
(0002,0010) UI =LittleEndianExplicit
(0008,0016) UI =UltrasoundImageStorage
(0008,0018) UI [1.2.826.0.1.3680043.8.498.6100.1]
(0008,0060) CS [US]
(0010,0010) PN [SYNTHETIC^REGIONS]
(0010,0020) LO [REGIONS]
(0018,6011) SQ
%s(fffe,e0dd) na
(0020,000d) UI [1.2.826.0.1.3680043.8.498.6100.2]
(0020,000e) UI [1.2.826.0.1.3680043.8.498.6100.3]
(0028,0002) US 1
(0028,0004) CS [MONOCHROME2]
(0028,0010) US 48
(0028,0011) US 64
(0028,0100) US 8
(0028,0101) US 8
(0028,0102) US 7
(0028,0103) US 0
(7fe0,0010) OB ''' + '\\'.join(['10'] * (64 * 48)) + '\n'

DRIVER = r'''
import Foundation
import IsiXDICOMFile
import IsiXImaging

func fail(_ reason: String) -> Never { print("FAIL: " + reason); exit(1) }

/// The values of `tags` in the item, whatever their VR.
func values(_ item: IsiXDCMTKItem, _ tags: [UInt32]) -> String {
    tags.map { item.stringArray(forTag: $0).flatMap { String(data: $0, encoding: .isoLatin1) }.map { Double($0).map { "\(($0 * 1e5).rounded() / 1e5 + 0)" } ?? $0 } ?? "-" }.joined(separator: ",")
}
func region(y: ClosedRange<Int32>, format: Int32, type: Int32, units: (Int32, Int32), delta: (Double, Double), reference: Int32) -> UltrasoundRegion {
    var region = UltrasoundRegion()
    (region.regionSpatialFormat, region.regionDataType, region.regionLocationMaxX1) = (format, type, 63)
    (region.regionLocationMinY0, region.regionLocationMaxY1) = (y.lowerBound, y.upperBound)
    (region.physicalUnitsXDirection, region.physicalUnitsYDirection) = units
    (region.physicalDeltaX, region.physicalDeltaY) = delta
    (region.isReferencePixelX0Present, region.isReferencePixelY0Present, region.referencePixelY0) = (true, true, reference)
    return region
}
let arguments = CommandLine.arguments
UserDefaults.standard.set(true, forKey: "useDCMTKForDicomExport")
var regions = [region(y: 0...23, format: 1, type: 1, units: (3, 3), delta: (0.02, 0.02), reference: 0)]
if arguments[1] == "duplex" { regions.append(region(y: 24...47, format: 3, type: 3, units: (4, 7), delta: (0.005, -0.5), reference: 12)) }
let plane = SecondaryCaptureExport.UltrasoundPlane(origin: [0, 0, 0], row: [1, 0, 0], column: [0, 1, 0], spacingX: 0.2, spacingY: 0.2,
                                                   regions: regions)
// One exporter, as the viewer keeps one: what an image was told does not reach the next.
let exporter = DICOMExport()
for (name, zoom) in [("placed", 1.5), ("unknown", 1.5), ("in place", 1), ("calibrated", 1), ("calibrated in 16 bits", 1)] {
    // The user said that the image is twice as large, which scales the tissue and not the strip.
    let scale = name.hasPrefix("calibrated") ? 2.0 : 1, samples = name.hasSuffix("16 bits") ? 1 : 3
    let width = Int(64 * zoom), height = Int(48 * zoom)
    let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height * 3)
    bytes.initialize(repeating: 20, count: width * height * 3)
    defer { bytes.deallocate() }
    exporter.setSourceFile(arguments[2])
    _ = exporter.setPixelData(bytes, samplesPerPixel: Int32(samples), bitsPerSample: samples == 1 ? 16 : 8, width: width, height: height)
    exporter.setPixelSpacing(Float(0.2 * scale / zoom), Float(0.2 * scale / zoom))
    // The centre of the first pixel of the picture, from that of the image.
    let first = Float(0.2 * scale * (0.5 / zoom - 0.5))
    var origin: [Float] = [first, first, 0], orientation: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    exporter.setPosition(&origin)
    exporter.setOrientation(&orientation)
    if zoom != 1 { exporter.writeNextAsDerivedValues() }
    if name == "placed" { exporter.shownUltrasound = plane }
    if scale != 1 {
        var calibrated = plane
        (calibrated.spacingX, calibrated.spacingY) = (0.2 * scale, 0.2 * scale)
        (calibrated.regions[0].physicalDeltaX, calibrated.regions[0].physicalDeltaY) = (0.02 * scale, 0.02 * scale)
        exporter.shownUltrasound = calibrated
    }
    let path = arguments[3] + "/" + arguments[1] + "-" + name + ".dcm"
    guard exporter.writeDCMFile(path) != nil else { fail("\(name) was not written") }
    let file = IsiXDCMTKFile()
    guard (try? file.read(fileAtPath: path)) != nil else { fail("\(path) cannot be read back") }
    var items: [String] = []
    while let item = file.dataset.item(at: items.count, ofSequence: 0x0018_6011) {
        items.append(values(item, [0x0018_6012, 0x0018_6018, 0x0018_601a, 0x0018_601c, 0x0018_601e, 0x0018_6022, 0x0018_6024, 0x0018_6026,
                                   0x0018_602a, 0x0018_602c, 0x0018_602e]))
    }
    let spacing = file.dataset.stringArray(forTag: 0x0028_0030).flatMap { String(data: $0, encoding: .isoLatin1) } ?? "-"
    print("\(name): spacing=\(spacing) regions=\(items.joined(separator: " "))")
}
'''

# Format, corners, reference row, units, its value and the deltas. The zero of
# the strip, 12 rows down it, is row 36 of the image and row 54 of the picture.
TISSUE_IN_PLACE = '1.0,0.0,0.0,63.0,23.0,0.0,3.0,3.0,0.0,%s,%s'
STRIP_IN_PLACE = ' 3.0,0.0,24.0,63.0,47.0,12.0,4.0,7.0,0.0,0.005,-0.5'
EXPECTED = {
    'duplex': ['placed: spacing=- regions=1.0,0.0,0.0,95.0,35.0,0.0,3.0,3.0,0.0,0.01333,0.01333 '
               '3.0,0.0,36.0,95.0,71.0,18.0,4.0,7.0,0.0,0.00333,-0.33333',
               'unknown: spacing=- regions=',
               'in place: spacing=- regions=' + TISSUE_IN_PLACE % ('0.02', '0.02') + STRIP_IN_PLACE,
               'calibrated: spacing=- regions=' + TISSUE_IN_PLACE % ('0.04', '0.04') + STRIP_IN_PLACE,
               'calibrated in 16 bits: spacing=- regions=' + TISSUE_IN_PLACE % ('0.04', '0.04') + STRIP_IN_PLACE],
    'tissue': ['placed: spacing=0.133333\\0.133333 regions=', 'unknown: spacing=0.133333\\0.133333 regions=',
               'in place: spacing=0.200000\\0.200000 regions=' + TISSUE_IN_PLACE % ('0.02', '0.02'),
               'calibrated: spacing=0.400000\\0.400000 regions=' + TISSUE_IN_PLACE % ('0.04', '0.04'),
               'calibrated in 16 bits: spacing=0.400000\\0.400000 regions=' + TISSUE_IN_PLACE % ('0.04', '0.04')],
}

_, dictionary = dicom_export_harness.requirements('dump2dcm')
with tempfile.TemporaryDirectory(prefix='isix-export-regions-') as directory:
    work = Path(directory)
    check = dicom_export_harness.build(work, DRIVER)
    for name, regions in (('duplex', TISSUE + STRIP), ('tissue', TISSUE)):
        (work / 'source.dump').write_text(SOURCE % regions)
        made = subprocess.run([str(dicom_export_harness.TOOLS / 'dump2dcm'), '+l', '65536', str(work / 'source.dump'), str(work / 'source.dcm')],
                              env=dict(os.environ, DCMDICTPATH=str(dictionary)), capture_output=True, text=True, timeout=60)
        if made.returncode:
            print(made.stdout + made.stderr)
            print('FAIL: dump2dcm did not write the synthetic source')
            raise SystemExit(1)
        written = dicom_export_harness.driver(check, name, work / 'source.dcm', work).splitlines()
        for got, expected in zip([line for line in written if 'spacing=' in line], EXPECTED[name], strict=True):
            if got != expected:
                failures.append('over the %s, "%s", not "%s"' % (name, got, expected))

if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    raise SystemExit(1)
print('PASS: a picture of a duplex carries its regions in its own rows and columns, or no scale when its place is not known, '
      'one of tissue alone its Pixel Spacing, and an image in place the scale it was calibrated to')
