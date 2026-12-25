#!/usr/bin/env python3
"""The values of a 16-bit DICOM export come back from the file it writes.

The samples of an export have one scale, which the file states. The capture of
a view chooses it (CaptureSampleScale.swift, compiled here as it is, for the
2D viewer, the orthogonal MPR and the planes of the endoscopy) and so does the capture of the volume
rendering, which also exports the planes of the 3D MPR (its block of
VRView+Capture.swift). Synthetic pictures go through both, and through the
rules of the exported header (SecondaryCaptureExport), into DICOM files that
pydicom rereads: every value within half a step of the slope written.

- PET whose slices have each a scale: planes and thick slabs with the uptake
  of a neighbour whose scale is larger; a picture the scale of its own slice
  holds keeps that scale.
- PET in SUV with a value below 0, and with all of them below 0, in steps
  finer than 0.001; what a rendering fills beside the image is not a value.
- A PET normalized by a ROI or divided by another, still with the Rescale Slope
  of its file in Bq/ml: in steps finer than 0.001, the same for every slice, and
  in the planes of an MPR.
- Two frames of different scales side by side in one file.
- Whole values (CT, MR) keep their samples and their offset, in a plane
  interpolated between them too.
- Maps with fractions that are not PET (ADC in mm2/s, values in eighths, a
  difference with negative values), and whole values beyond 16 bits, have one
  scale for the series, chosen by its extremes. The series is asked which it
  is by DCMPix+SeriesValues.swift, and the planes of an MPR are not. An empty
  slice, which counts as 20 wide, does not widen the scale of a map, and what
  a filter takes beyond the extremes of the series is not cut.
- The window of such a map is written with its fractions.

A capture also says whether its values are SUV, all of them when several
images share a file, and every exporter hands that to the writer. The unit of
the values goes with them (setUnit(of:) of ViewSecondaryCapture.swift): an
image that was normalized, divided or computed by a plugin is written in the
unit of its calculation, or in none, and never in the HU, the Bq/ml or the SUV
of its source; any other as its Rescale Type says.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import isix_modules
import private_tmpdir  # noqa: F401

try:
    import numpy
    import pydicom
except ImportError:
    print('skipped: install pydicom>=3 and numpy to read the synthetic DICOM files', file=sys.stderr)
    sys.exit(2)

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--products', type=Path, help='link the module objects in this app build')
options = parser.parse_args()
src = Path(__file__).resolve().parents[1] / 'Horos/Sources'
vr = (src / 'VRView+Capture.swift').read_text()
vr = vr[vr.index('let controller = horos_controller\n', vr.index('private func rawPixels(')):]
vr = vr[:vr.index('free(sfData)')]
capture = (src / 'DCMView+Capture.swift').read_text()
assert capture.count('CaptureSampleScale.scale(of: ') == 2, 'a 16-bit capture of the view does not choose its scale'
for file in ('ViewerImageExporter', 'OrthogonalMPRViewer', 'OrthogonalMPRPETCTViewer'):
    text = (src / (file + '.swift')).read_text()
    assert 'sampleScale: sampleScale' in text and '.setSlope(sampleScale.slope)' in text, file
    assert 'setDefaultWindow(width: cww, level: cwl)' in text, file + ' writes a window without its fractions'
    assert 'exportDCM?.valuesAreSUV = sampleScale.valuesAreSUV' in text, file + ' does not say that its values are SUV'
text = (src / 'EndoscopyMPRView.swift').read_text()
text = text[text.index('private dynamic func exportDICOMFile('):text.index('func bitmapImageRepForCachingDisplay(')]
assert 'CaptureSampleScale(source: self.controller()?.firtsDCMPixInOriginalDCMPixList())' in text and 'sampleScale: sampleScale' in text, \
    'a plane of the endoscopy is captured without the scale of its series'
for told in ('exportDCM.setSlope(sampleScale.slope)', 'exportDCM.valuesAreSUV = sampleScale.valuesAreSUV',
             'exportDCM.setDefaultWindow(width: cww, level: cwl)'):
    assert 0 < text.find(told) < text.index('exportDCM.writeDCMFile('), 'a plane of the endoscopy is written without ' + told
text = (src / 'VRView+Export.swift').read_text()
assert 'sampleSlope: &sampleSlope' in text and '.setSlope(sampleSlope)' in text, 'VRView+Export'
assert 'setDefaultWindow(width: horos_ww, level: horos_wl)' in text, 'VRView+Export writes a window without its fractions'
assert 'exportDCM.valuesAreSUV = source?.valuesAreSUV ?? false' in text, 'VRView+Export does not say that its values are SUV'
text = (src / 'CPRController.swift').read_text()
assert text.count('dicomExport?.valuesAreSUV = firstPix?.valuesAreSUV ?? false') == text.count('.setSlope(Float(imageRep?.slope ?? 1))') == 2, \
    'the curved MPR does not say that its values are SUV'
assert text.count('dicomExport?.setDefaultWindow(width: windowWidth, level: windowLevel)') == 2, 'the curved MPR writes a window without its fractions'
text = (src / 'IsiXDatabaseAdapter.swift').read_text()
assert 'exporter.setDefaultWindow(width: Float(level.width), level: Float(level.center))' in text, \
    'the series a plugin derives is written with a window without its fractions'
units = (src / 'ViewSecondaryCapture.swift').read_text()
units = units[units.index('extension DICOMExport {'):]
suv = (src / 'DCMPix+SUV.swift').read_text()
suv = next(line for line in suv.splitlines() if 'var valuesAreSUV' in line)

swift = r'''
import Foundation
import IsiXImaging
import IsiXDICOMFile

final class DicomImage: NSObject {
    var modality: String?
    init(_ modality: String) { self.modality = modality }
}
final class DCMPix: NSObject {
    var slope: Float = 1, modalityString: String! = nil
    var minValueOfSeries: Float = 0, maxValueOfSeries: Float = 0, fullwl: Float = 0, fullww: Float = 0
    var displayInverted = false, suvConverted = false, isRGB = false
    var rescaleType: String! = "", calculatedUnit: String?
<SUV>
    var horos_pixArray: NSArray?, fImage: UnsafeMutablePointer<Float>!, pwidth = 0, pheight = 1
    func appliedFactorPET2SUV() -> Float { 1 }
    /// An image of the pixels of a series.
    func holds(_ values: [Float]) -> DCMPix {
        fImage = .allocate(capacity: values.count)
        fImage.initialize(from: values, count: values.count)
        (pwidth, horos_pixArray) = (values.count, [self])
        (minValueOfSeries, maxValueOfSeries) = (values.min()!, values.max()!)
        return self
    }
}
final class DICOMExport {
    var valueUnit: String?, valuesAreCalculated = false
}
<UNITS>
final class DCMView {
    var horos_curImage: Int16 = 0
    var horos_dcmFilesList: NSArray?
    var curDCM: DCMPix?
}
final class VRView {
    let horos_firstObject: DCMPix?
    init(_ pix: DCMPix) { horos_firstObject = pix }
    var horos_controller: VRView? { self }
    func curPixList() -> NSArray? { [horos_firstObject!] }
    func viewer2D() -> VRView? { self }
    func modality() -> String? { horos_firstObject?.modalityString }
    func minimumValue() -> Float { horos_firstObject!.minValueOfSeries }
    func maximumValue() -> Float { horos_firstObject!.maxValueOfSeries }
    func encode(_ sfData: UnsafeMutablePointer<Float>, _ width: UnsafeMutablePointer<Int>, _ height: UnsafeMutablePointer<Int>,
                _ sampleSlope: UnsafeMutablePointer<Float>?, _ offset: UnsafeMutablePointer<Int32>?,
                _ isSigned: UnsafeMutablePointer<ObjCBool>?, _ spp: UnsafeMutablePointer<Int>,
                _ bpp: UnsafeMutablePointer<Int>) -> UnsafeMutablePointer<UInt8>? {
        var buf: UnsafeMutablePointer<UInt8>?
        <VR>
        return buf
    }
}

/// A picture of an image of `series`, whose own slice has the scale `slope`.
struct Picture {
    var modality = "PT", slope: Float = 1
    var pixels: [Float]
    var series: ClosedRange<Float>
    /// Not the image itself, but a rendering of it.
    var rendered = false
    var suvConverted = false
    /// The values of the series it is cut from, when they are not its own.
    var source: [Float]?
    /// The unit a calculation gave its values.
    var calculated: String?
}

@MainActor func captured(_ picture: Picture, _ told: CaptureSampleScale?) -> (UnsafeMutablePointer<UInt8>, CaptureRaster.SampleScale) {
    let pix = DCMPix().holds(picture.source ?? picture.pixels), view = DCMView()
    (pix.slope, pix.minValueOfSeries, pix.maxValueOfSeries) = (picture.slope, picture.series.lowerBound, picture.series.upperBound)
    (pix.fullwl, pix.fullww) = ((picture.series.lowerBound + picture.series.upperBound) / 2, picture.series.upperBound - picture.series.lowerBound)
    pix.suvConverted = picture.suvConverted
    pix.calculatedUnit = picture.calculated
    view.horos_dcmFilesList = [DicomImage(picture.modality)]
    view.curDCM = picture.rendered ? { let shown = DCMPix().holds(picture.source ?? picture.pixels); (shown.minValueOfSeries, shown.maxValueOfSeries, shown.fullwl, shown.fullww) = (pix.minValueOfSeries, pix.maxValueOfSeries, pix.fullwl, pix.fullww); return shown }() : pix
    var pixels = picture.pixels
    let buffer = malloc(pixels.count * 2)!
    let scale = CaptureSampleScale.scale(of: pix, &pixels, count: pixels.count, minimumOfSeries: pix.minValueOfSeries, in: view, told: told)
    CaptureRaster.convertFloatSamples(&pixels, width: pixels.count, height: 1, scale: scale, into: buffer)
    return (buffer.assumingMemoryBound(to: UInt8.self), scale)
}

@MainActor func say(_ name: String, _ modality: String, _ values: [Float], _ data: UnsafeMutablePointer<UInt8>, slope: Float,
                    offset: Int32, isSigned: Bool) throws {
    let image = SecondaryCaptureExport.Image(width: values.count, height: 1, samplesPerPixel: 1, bitsPerSample: 16,
        isSigned: isSigned, offset: offset, slope: slope, windowWidth: 0.0021, windowLevel: -40, spacingX: 1, spacingY: 1,
        sliceThickness: 1, orientation: [1, 0, 0, 0, 1, 0], position: nil, slicePosition: nil)
    var tags: [String: String] = [:]
    for edit in SecondaryCaptureExport.imageEdits(image, instanceNumber: 1, modalityAsSource: true, sourceModality: modality) {
        if case .put(let tag, let value) = edit { tags[String(format: "%08x", tag)] = value }
    }
    let row: [String: Any] = ["name": name, "modality": modality, "pixels": values.map { Double($0) }, "slope": Double(slope),
                              "tags": tags, "bytes": Array(UnsafeBufferPointer(start: data, count: values.count * 2))]
    print(String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
}

/// Both captures of `picture`, whose values come back as `values` when they are not its own.
@MainActor func export(_ name: String, _ picture: Picture, values: [Float]? = nil, view: Bool = true, volume: Bool = true) throws {
    if view {
        let told = CaptureSampleScale()
        let (data, scale) = captured(picture, told)
        precondition(told.scale == scale)
        try say(name + ", view", picture.modality, values ?? picture.pixels, data, slope: told.slope, offset: scale.encoding.offset, isSigned: scale.encoding.isSigned)
        free(data)
    }
    if volume {
        let pix = DCMPix().holds(picture.source ?? picture.pixels)
        (pix.modalityString, pix.slope, pix.calculatedUnit) = (picture.modality, picture.slope, picture.calculated)
        (pix.minValueOfSeries, pix.maxValueOfSeries) = (picture.series.lowerBound, picture.series.upperBound)
        var slope: Float = 1, offset: Int32 = 0, signed: ObjCBool = false, width = picture.pixels.count, height = 1, spp = 1, bpp = 16
        var pixels = picture.pixels
        let data = VRView(pix).encode(&pixels, &width, &height, &slope, &offset, &signed, &spp, &bpp)!
        try say(name + ", volume", picture.modality, values ?? picture.pixels, data, slope: slope, offset: offset, isSigned: signed.boolValue)
        free(data)
    }
}

try MainActor.assumeIsolated {
    // The scale of the slice holds the picture, and does not.
    try export("own scale", Picture(slope: 0.12, pixels: [0, 0.12, 600, 7200], series: 0...7200))
    try export("own large scale", Picture(slope: 2.4, pixels: [0, 2.4, 2400, 120_000], series: 0...120_000))
    try export("plane of several slices", Picture(slope: 0.12, pixels: [0, 12, 2400, 120_000], series: 0...120_000))
    try export("slab of a hot neighbour", Picture(slope: 0.6, pixels: [5000, 60_000, 131_068], series: 0...131_068))
    // SUV with one value below 0, and after the pixels were inverted.
    try export("SUV below 0", Picture(slope: 9e-5, pixels: [-0.01, 0, 1, 2.5, 8], series: -0.01...8))
    try export("inverted SUV", Picture(slope: 9e-5, pixels: [-8, -2.5, -1, 0], series: -8...0))
    // Beside the image a rendering has 1024 less than the least value: it shows black, as the least.
    try export("SUV beside the image", Picture(slope: 9e-5, pixels: [-1024.01, -0.01, 1, 8], series: -0.01...8, rendered: true),
               values: [-0.01, -0.01, 1, 8], volume: false)
    // A PET of slope 2 made a ratio, by a ROI or by another series: two slices of it.
    let ratio: [Float] = [0, 0.3, 0.9, 1, 1.42, 2.4, 3]
    try export("PET ratio", Picture(slope: 2, pixels: ratio, series: 0...3, calculated: ""))
    try export("PET ratio slice", Picture(slope: 3.5, pixels: [0.9, 1], series: 0...3, source: ratio, calculated: ""))
    // Whole values, as they were.
    try export("CT", Picture(modality: "CT", pixels: [-1024, -1000, 0, 3071], series: -1024...3071))

    try export("CT plane between slices", Picture(modality: "CT", pixels: [-1024, -1000.5, 0.25, 3071], series: -1024...3071,
                                                  source: [-1024, 0, 3071]), values: [-1024, -1000, 0, 3071])
    try export("MR", Picture(modality: "MR", pixels: [0, 7, 4095], series: 0...4095))
    // Maps with fractions, and a slice of one with none of its larger values.
    let map: [Float] = [0.0003, 0.0011, 0.0025, 0.003], eighths = (0...800).map { Float($0) * 0.125 }
    try export("ADC", Picture(modality: "MR", pixels: map, series: 0.0003...0.003))
    try export("ADC slice", Picture(modality: "MR", pixels: [0.0003, 0.0004], series: 0.0003...0.003, source: map))
    try export("ADC with an empty slice", Picture(modality: "MR", pixels: map, series: 0...20, source: map + [0]))
    try export("filtered map", Picture(modality: "MR", pixels: [-0.0002, 0.0011, 0.0036], series: 0.0003...0.003, source: map), volume: false)
    try export("eighths", Picture(modality: "MR", pixels: eighths, series: 0...100))
    try export("difference", Picture(modality: "MR", pixels: [-0.75, -0.001, 0, 0.4], series: -0.75...0.4))
    try export("iodine", Picture(modality: "CT", pixels: [-1.5, 0, 2.4, 11.2], series: -1.5...11.2))
    try export("beyond 16 bits", Picture(modality: "MR", pixels: [-1024, 0, 70_000, 300_000], series: -1024...300_000))
    try export("map beside the image", Picture(modality: "MR", pixels: [-1023.9997, 0.0003, 0.003], series: 0.0003...0.003, rendered: true,
                                               source: map), values: [0.0003, 0.0003, 0.003], volume: false)
    // The planes of an MPR have fractions between the whole values of their series.
    let reslice = DCMView(), plane = DCMPix().holds([0, 0.5, 100])
    reslice.curDCM = plane
    var cut: [Float] = [0, 0.5, 100]
    for (series, whole) in [([0, 100] as [Float], true), ([0, 0.5, 100], false)] {
        let source = CaptureSampleScale(source: DCMPix().holds(series))
        let scale = CaptureSampleScale.scale(of: plane, &cut, count: 3, minimumOfSeries: 0, in: reslice, told: source)
        precondition((scale.slope == 1 && !scale.encoding.isSigned) == whole)
    }
    // The planes of an MPR open while its PET was made a ratio, and before.
    for (calculated, slope) in [("" as String?, Float(3) / 32767), (nil, 2)] {
        let series = DCMPix().holds(ratio), plane = DCMPix().holds([0, 0.95, 3])
        (series.calculatedUnit, plane.slope, reslice.curDCM, reslice.horos_dcmFilesList) = (calculated, 2, plane, [DicomImage("PT")])
        var cut: [Float] = [0, 0.95, 3]
        let scale = CaptureSampleScale.scale(of: plane, &cut, count: 3, minimumOfSeries: 0, in: reslice, told: CaptureSampleScale(source: series))
        precondition(scale.slope == slope, "a plane of \(calculated == nil ? "a PET" : "a PET ratio") has steps of \(scale.slope)")
    }
    // The answer is kept until the extremes of the series change.
    let changing = DCMPix().holds([0, 1, 2])
    precondition(changing.seriesValuesAreWhole)
    changing.fImage[1] = 0.5
    changing.maxValueOfSeries = 2.5
    precondition(!changing.seriesValuesAreWhole)

    // Two frames in one file.
    let frames = [Picture(slope: 0.6, pixels: [0, 5000, 39_000], series: 0...131_068), Picture(slope: 4, pixels: [4, 60_000, 131_068], series: 0...131_068)]
    let told = CaptureSampleScale()
    var captures = 0
    let capture = { @MainActor (index: Int, own: CaptureSampleScale) -> UnsafeMutablePointer<UInt8>? in captures += 1; return captured(frames[index], own).0 }
    told.share(among: 2, capture)
    told.share(among: 2, capture)
    precondition(captures == 2, "the frames are measured once")
    let both = malloc(12)!.assumingMemoryBound(to: UInt8.self)
    for (index, frame) in frames.enumerated() {
        let (data, _) = captured(frame, told)
        memcpy(both + index * 6, data, 6)
        free(data)
    }
    let scale = told.scale!
    try say("two frames", "PT", frames.flatMap(\.pixels), both, slope: told.slope, offset: scale.encoding.offset, isSigned: scale.encoding.isSigned)

    // SUV beside Bq/ml is not SUV, whichever comes last.
    for (converted, expected) in [([true, true], true), ([true, false], false), ([false, true], false), ([false], false)] {
        let told = CaptureSampleScale()
        for each in converted { free(captured(Picture(slope: 9e-5, pixels: [1], series: 0...8, suvConverted: each), told).0) }
        precondition(told.valuesAreSUV == expected, "\(converted)")
    }

    // The unit written of the values of images of one file: Rescale Type, and the Units of a PET.
    @MainActor func unit(_ modality: String, _ source: String, _ images: [(type: String, suv: Bool, calculated: String?)]) -> [String] {
        let told = CaptureSampleScale(), exporter = DICOMExport()
        let shown = images.map { image in
            let pix = DCMPix().holds([1]), view = DCMView()
            (pix.rescaleType, pix.suvConverted, pix.calculatedUnit) = (image.type, image.suv, image.calculated)
            view.horos_dcmFilesList = [DicomImage(modality)]
            view.curDCM = pix
            _ = CaptureSampleScale.scale(of: pix, pix.fImage, count: 1, minimumOfSeries: 0, in: view, told: told)
            return pix
        }
        exporter.setUnit(of: shown)
        let image = SecondaryCaptureExport.Image(width: 1, height: 1, samplesPerPixel: 1, bitsPerSample: 16, isSigned: false, offset: 0,
            slope: 1, windowWidth: -1, windowLevel: 0, spacingX: 1, spacingY: 1, sliceThickness: 1, orientation: [1, 0, 0, 0, 1, 0], position: nil,
            slicePosition: nil, valuesAreSUV: told.valuesAreSUV, valueUnit: exporter.valueUnit, valuesAreCalculated: exporter.valuesAreCalculated)
        var written = ["", source]
        for edit in SecondaryCaptureExport.imageEdits(image, instanceNumber: 1, modalityAsSource: true, sourceModality: modality) {
            if case .put(0x0028_1054, let type) = edit { written[0] = type }
            if case .put(0x0054_1001, let units) = edit { written[1] = units }
        }
        return written
    }
    for (name, written, expected) in [
        ("a CT", unit("CT", "", [("HU", false, nil)]), ["HU", ""]),
        ("a normalized CT", unit("CT", "", [("HU", false, "")]), ["US", ""]),
        ("a map of a plugin from a CT", unit("CT", "", [("HU", false, "1/min")]), ["1/min", ""]),
        ("a CT beside its ratio", unit("CT", "", [("HU", false, nil), ("HU", false, "")]), ["US", ""]),
        ("a PET", unit("PT", "BQML", [("", false, nil)]), ["US", "BQML"]),
        ("a PET in SUV", unit("PT", "BQML", [("", true, nil)]), ["US", "GML"]),
        ("a PET normalized in SUV", unit("PT", "BQML", [("", true, "")]), ["US", "NONE"]),
        ("a normalized PET whose file is in SUV", unit("PT", "GML", [("", false, "")]), ["US", "NONE"]),
    ] {
        precondition(written == expected, "\(name) is exported in \(written), not \(expected)")
    }

    // A caller that takes no scale, as every plugin, gets the samples it always had.
    let untold = captured(Picture(slope: 0.6, pixels: [60_000], series: -5...60_000), nil).1
    precondition(untold.slope == 0.6 && untold.encoding == .init(minimumOfSeries: -5))
}
var bytes: [UInt8] = [0, 52, 0, 3, 255, 1, 42, 4]
bytes.withUnsafeMutableBufferPointer { data in
    CaptureRaster.rgbFromARGB(data.baseAddress!, pixelCount: 2, into: data.baseAddress!)
}
precondition(Array(bytes.prefix(6)) == [52, 0, 3, 1, 42, 4])
'''
with tempfile.TemporaryDirectory(prefix='export-values-') as work:
    folder = Path(work)
    if options.products:
        names = ['IsiXDICOMFile', *isix_modules.dependencies('IsiXDICOMFile')]
        flags = ['-I', options.products, *(options.products / (name + '.o') for name in names)]
    else:
        flags = isix_modules.module_flags('IsiXDICOMFile', folder / 'modules')
    (folder / 'main.swift').write_text(swift.replace('<VR>', vr).replace('<SUV>', suv).replace('<UNITS>', units))
    subprocess.run(['xcrun', 'swiftc', *flags, folder / 'main.swift', src / 'CaptureSampleScale.swift',
                    src / 'DCMPix+SeriesValues.swift', src / 'IdentityToken.swift', '-o', folder / 'capture'], check=True)
    rows = {}
    for index, line in enumerate(subprocess.check_output([folder / 'capture'], text=True).splitlines()):
        row = json.loads(line)
        dataset = pydicom.Dataset()
        dataset.file_meta = pydicom.FileMetaDataset()
        dataset.file_meta.TransferSyntaxUID = pydicom.uid.ExplicitVRLittleEndian
        dataset.SOPClassUID = pydicom.uid.SecondaryCaptureImageStorage
        dataset.SOPInstanceUID = pydicom.uid.generate_uid()
        dataset.Modality = row['modality']
        for tag, value in row['tags'].items():
            vr_of_tag = pydicom.datadict.dictionary_VR(int(tag, 16))
            dataset.add_new(int(tag, 16), vr_of_tag, int(value) if vr_of_tag == 'US' else value)
        dataset.PixelData = bytes(row['bytes'])
        destination = folder / f'{index}.dcm'
        dataset.save_as(destination, enforce_file_format=True)
        read = pydicom.dcmread(destination)
        stored = numpy.frombuffer(read.PixelData, '<i2' if read.PixelRepresentation else '<u2').astype(float)
        slope = float(read.RescaleSlope)
        values = stored * slope + float(read.RescaleIntercept)
        # Half a step, and the rounding of the single precision values themselves.
        error = numpy.abs(values - row['pixels'])
        assert (error <= slope / 2 + 1e-6 * numpy.abs(row['pixels'])).all(), (row['name'], slope, row['pixels'], values.tolist())
        rows[row['name']] = (slope, read, stored.tolist())
    for name, slope in (('own scale', 0.12), ('own large scale', 2.4)):
        for path in ('view', 'volume'):
            assert numpy.float32(rows[f'{name}, {path}'][0]) == numpy.float32(slope), (name, path)
            assert rows[f'{name}, {path}'][1].PixelRepresentation == 0
    for name, (slope, read, stored) in rows.items():
        if 'SUV' in name:
            assert slope < 0.001 and read.RescaleIntercept == 0, (name, slope)
        if name.startswith('PET ratio'):
            assert slope == rows['PET ratio, view'][0] and slope < 0.001, (name, slope)
        if name.startswith('CT'):
            assert (slope, float(read.RescaleIntercept), read.PixelRepresentation, stored) == (1, -1024, 0, [0, 24, 1024, 4095]), name
        if name.startswith('MR'):
            assert (slope, float(read.RescaleIntercept), read.PixelRepresentation, stored) == (1, 0, 0, [0, 7, 4095]), name
        if name.startswith('ADC'):
            assert slope == rows['ADC, view'][0] and slope < 1e-7, 'the slices of a series have not one scale'
        assert (float(read.WindowWidth), float(read.WindowCenter), read[0x0028, 0x1056].value) == (0.0021, -40, 'LINEAR_EXACT'), name
    assert len(rows) == 2 * 18 + 4, sorted(rows)
print(f'PASS: the values of {len(rows)} synthetic 16-bit exports come back within half a step')
