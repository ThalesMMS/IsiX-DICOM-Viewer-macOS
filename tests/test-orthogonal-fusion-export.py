#!/usr/bin/env python3
"""Fused PET/CT orthogonal-MPR export has distinct pixels and geometry per slice.

The series path used to capture GL_FRONT after NSDisableScreenUpdates, so every
frame of a fusion export was the first image. Isolated CT/PET walk the buffer
in memory and therefore already change. A production change that went back to
that screen capture, mixed two slices into one digest, or copied the first
Image Position onto the rest would fail here.

The arithmetic is the fixture in tools/generate-fusion-window-fixture.py: a
registered 32×32 CT/PT pair whose value at (x, y, z) is x+2y+3z and
500+3x+y+5z. Windowing is the fixture WL/WW. Alignment is checked by sampling a
PET volume that is shifted four millimetres along X: the overlay at a CT pixel
is the PET sample whose patient coordinate matches, not the PET sample with
the same index.

The series exports of both orthogonal viewers walk the slices through
OrthogonalFusionSliceExport.sliceIndices, whose step is at least 1, and their
image count divides by that step: with an interval of 0 the former loop never
ended. With none of the window's views as the key view there is no
series and -setCurrentPosition: leaves the fields; closing the PET viewer
closes the PET-CT window; the first reslice of the fused row keeps the fusion
factor its views hold.

The key view is taken only when the first responder is one of the
orthogonal views (a window or a control raised); a series whose "From" is after
its "To" takes both ends, as the 2D viewer does (10...1 took 8 images); the
"%d images" count is the number of slices the loop walks (1...10 by 3 said 3
and exported 4); the x view walks the rows of the original slices and the y
view their columns, in the bounds of the sheet, the current position and the
PET-CT JPEG series; cancelling the three-modality PET-CT series stops the three;
the orthogonal MPR series keeps screen updates enabled, including on failure.

flippedData reverses the order of the slices, so -setCurrentPosition: of
the x and y views no longer mirrors the row or column of the cross; the PET-CT
JPEG series opens its first image (name.1.jpg) with OPENVIEWER, not the name of
the panel, which it never writes; the "From", "To" and interval fields keep the
minimum of their sliders too (0 and negative values passed, and "From" 0
walked slice -1).

The current position of the original view is the row of the x view that
the series export moves the cross to (the former flippedData branch gave
max - (curImage + 1), "From" 0 on the last image, which walked slice -1); the
"%d images" count reads the sliders the export reads, not the text fields, where
an empty field counted as 0 while the export kept 1.

Moving "From" or "To" shows the row, slice or column the export walks for
that 1-based value (value - 1, at the centre of the pixel as the export moves
the cross), not the next one; the orthogonal MPR moves the cross of the view it
reslices from, as the PET-CT does, so the current position reads it back; typing
in a field of the sheet recounts "%d images".

The frame is the one on screen: each image in the window, the opacity table and
the colours its view draws it with, and the PET over the CT with the alpha of
its own level. A mean at one opacity darkened the CT to half where the PET had
no uptake, in the colours of the preferences. The layers the window takes from
its view and the frame made of them are compared here with the planar
renderer, given the same snapshot: the six modes of the fusion at three
factors, two colour tables for each image, an opacity table and an inverted
window, within one level. The images of the CT and of the PET are written in
the format chosen in the sheet, which offers the stored values with a view of
their rows as the key one; the series took them whatever the sheet said.

The bounds of the sheet and the count come from one -exportSeriesLength,
and without a key view of the window the count is 0
(tests/test-orthogonal-export-sheet.py checks the rest of the sheet).
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules
import process_graph_stand_in
import sources

root = Path(__file__).resolve().parents[1]
failures = []

# OrthogonalMPRPETCTViewer is Swift.
source = sources.source_text('OrthogonalMPRPETCTViewer')
export_at = source.find('func exportDICOMFileInt(_ screenCapture: Bool, view curView: DCMView!)')
end_at = source.find('func endExportDICOMFileSettings(', export_at)
export_body = source[export_at:end_at] if export_at >= 0 else ''
if not export_body:
    failures.append('PET/CT orthogonal export of a named view is gone')
else:
    for wanted, why in (
        ('OrthogonalFusionSliceExport.slice(', 'fusion series still goes through the OpenGL front buffer'),
        ('HorosFusionLayersShown(in: curView)', 'nothing builds a fused frame from the two layers in memory'),
        ('curView?.blending != nil', 'the fusion path does not look at the PET overlay'),
        ('pixelRGB', 'the fused RGB is never given to the DICOM writer'),
        ('setPosition(', 'Image Position (Patient) is not taken from the fused slice'),
        ('setSlicePosition(', 'Slice Location is not taken from the fused slice'),
        ('setOrientation(', 'Image Orientation (Patient) is not taken from the fused slice'),
    ):
        if wanted not in export_body:
            failures.append('%s (%s missing)' % (why, wanted))
    start = export_body.find('curView?.blending != nil')
    helper = export_body.find('OrthogonalFusionSliceExport.slice(', start)
    raw = export_body.find('getRawPixelsWidth(', start)
    if helper < 0:
        failures.append('the blending branch never calls the fusion helper')
    elif 0 <= raw < helper:
        failures.append('the blending branch still captures pixels before the fusion helper runs')

series_at = source.find('func endExportDICOMFileSettings(')
if series_at < 0:
    failures.append('the PET/CT series export action is gone')
else:
    series = source[series_at:source.find('func exportDICOMFile(', series_at)]
    formats = re.findall(r'exportDICOMFileInt\((\w+)', series)
    if len(formats) != 12 or set(formats) != {'screenCapture'} \
            or 'let screenCapture = (dcmFormat?.selectedCell()?.tag ?? 1) != 0' not in series:
        failures.append('the images are not all written in the format of the sheet: %s' % formats)

# The defects the Swift translation kept.
if 'if let shown = HorosFusionLayersShown(in: curView) {' not in export_body:
    failures.append('the fused frame is built without a primary layer (a view with no pixels)')


def method(text, signature, end_marker='\n    }\n'):
    """The body of the method that `signature` starts, up to its closing brace."""
    start = text.find(signature)
    if start < 0:
        return ''
    return text[start:text.find(end_marker, start) + len(end_marker)]


# The stored values are offered as the sheet opens, and not with the fused row as the key one or all the views side by side.
offer = method(source, 'private func offerStoredFormat()')
if '!self.preferenceStore[ReconstructionPreferences.exportIncludesAllViews] && !(PETCTController?.containsView(self.keyView()) ?? false)' not in offer \
        or 'dcmFormat?.cell(withTag: 0)?.isEnabled = offered' not in offer or 'if !offered { dcmFormat?.selectCell(withTag: 1) }' not in offer:
    failures.append('the sheet offers the stored values where there are none, or not where there are')
for signature in ('public dynamic func exportDICOMFile(', 'public override dynamic func observeValue('):
    if 'self.offerStoredFormat()' not in method(source, signature):
        failures.append('the formats the sheet offers are not set by %s' % signature.split('func ')[1])

mpr_source = sources.source_text('OrthogonalMPRViewer')
controller_source = sources.source_text('OrthogonalMPRPETCTController')
for name, text in (('OrthogonalMPRViewer', mpr_source), ('OrthogonalMPRPETCTViewer', source)):
    start = text.find('func endExportDICOMFileSettings(')
    series = text[start:text.find('func exportDICOMFile(', start)] if start >= 0 else ''
    if 'OrthogonalFusionSliceExport.seriesIndices(from: Int(dcmFrom?.intValue ?? 0),' not in series:
        failures.append('%s: the series export does not walk the slices of the sheet through seriesIndices' % name)
    if 'i += interval' in series or 'cDiv(to - from, interval)' in series:
        failures.append('%s: the series export still steps or counts by the raw interval (0 never ends)' % name)
    if 'to = Int(dcmFrom?.intValue ?? 0) - 1' in series or 'if to < from {' in series:
        failures.append('%s: a series with "From" after "To" still leaves out both ends' % name)
    if 'if view != nil {' not in series:
        failures.append('%s: the series export walks a series with none of its views as the key view' % name)
    count = method(text, 'private func exportImageCount(', '\n}\n')
    if 'OrthogonalFusionSliceExport.seriesImageCount(' not in count:
        failures.append('%s: the image count is not the number of slices the series walks' % name)
    if 'cDiv(count' in text or 'exportStep(' in text:
        failures.append('%s: the image count still divides and rounds down' % name)
    counts = [line.strip() for line in text.splitlines() if 'dcmCountTextField?.stringValue' in line]
    # Without a key view of the window there is no series, and no count.
    counted = 'let count = self.exportSeriesLength() > 0 ? exportImageCount(dcmFrom, dcmTo, dcmInterval) : 0'
    shown = [line.strip() for line in text.splitlines() if 'exportImageCount(dcm' in line]
    recount = method(text, 'private func updateExportImageCount()')
    if len(counts) != 1 or shown != [counted] or counted not in recount \
            or 'dcmCountTextField?.stringValue' not in recount:
        failures.append('%s: the sheet does not count the images of the sliders the export reads: %s' % (name, shown))
    # The sheet opening, a slider or field action and typing in a
    # field all recount, after the field is bounded and handed to its slider.
    for signature in ('public dynamic func exportDICOMFile(', 'public dynamic func changeFromAndToBounds(',
                      'public dynamic func dcmExportTextFieldDidChange('):
        if 'self.updateExportImageCount()' not in method(text, signature):
            failures.append('%s %s: "%%d images" is not recounted' % (name, signature.split('func ')[1]))
    typed = method(text, 'public dynamic func dcmExportTextFieldDidChange(')
    if typed.find('self.updateExportImageCount()') < typed.rfind('boundExportField(') \
            or '        } else {\n            return\n        }\n' not in typed:
        failures.append('%s: typing recounts before the field reaches its slider, or for a field of another sheet' % name)

    # The preview shows the 0-based row the export walks first.
    bounds = method(text, 'public dynamic func changeFromAndToBounds(')
    views_at = bounds.find('dcmInterval {')
    views = bounds[views_at:]
    if 'let row = Float(OrthogonalFusionSliceExport.previewIndex(forField: Int(intValueOf(sender)))) + 0.5' not in bounds:
        failures.append('%s: the preview does not take the row the export walks for the value of the sheet' % name)
    if views_at < 0 or 'Int(intValueOf(sender))' in views or 'Float(intValueOf(sender))' in views or views.count(', row') + views.count('(row,') != 3:
        failures.append('%s: a view of the preview still takes the 1-based value as its row' % name)
    if 'private func exportImageCount(_ from: NSSlider?, _ to: NSSlider?, _ interval: NSSlider?)' not in count \
            or 'from: Int(from?.intValue ?? 0), to: Int(to?.intValue ?? 0), interval: Int(interval?.intValue ?? 0)' not in count:
        failures.append('%s: the image count does not read the values the export reads' % name)
    position = method(text, 'func setCurrentPosition(')
    fields = position.find('if tagOf(sender) == 0 {')
    if fields < 0 or '        } else {\n' not in position[:fields] or '            return\n' not in position[:fields]:
        failures.append('%s: -setCurrentPosition: fills the fields with none of its views as the key view' % name)

    # The key view is checked, not cast.
    key_view = method(text, 'public dynamic func keyView() -> DCMView!')
    key_ortho = method(text, 'private var keyOrthogonalView: OrthogonalMPRView?')
    if 'unsafeBitCast' in key_view + key_ortho:
        failures.append('%s: the key view is cast without checking its class' % name)
    if 'firstResponder as? DCMView' not in key_view or 'self.keyView() as? OrthogonalMPRView' not in key_ortho:
        failures.append('%s: the key view is not checked as a DCMView and an OrthogonalMPRView' % name)

    # The x view is a row of the original slices (crossPositionY,
    # pheight), the y view a column (crossPositionX, pwidth).
    # The bounds of the sheet are those of -exportSeriesLength, which the count
    # also reads.
    if 'let max = self.exportSeriesLength()' not in method(text, 'public dynamic func exportDICOMFile('):
        failures.append('%s: the sheet does not take its bounds from -exportSeriesLength' % name)
    for signature in ('private func exportSeriesLength(', 'public dynamic func setCurrentPosition('):
        body = method(text, signature)
        for axis, size, position in (('xReslicedView', 'pheight', 'crossPositionY'), ('yReslicedView', 'pwidth', 'crossPositionX')):
            at = body.find('%s()) {' % axis)
            branch = body[at:body.find('} else', at)] if at >= 0 else ''
            wrong = 'pwidth' if size == 'pheight' else 'pheight'
            if 'curDCM?.%s' % size not in branch or 'curDCM?.%s' % wrong in branch:
                failures.append('%s %s: the %s bound is not the %s of the original slices'
                                % (name, signature.split('func ')[1], axis, size))
            if ('crossPosition' in branch and position not in branch) or (position == 'crossPositionY' and 'crossPositionX' in branch) \
                    or (position == 'crossPositionX' and 'crossPositionY' in branch):
                failures.append('%s %s: the %s position is not %s' % (name, signature.split('func ')[1], axis, position))

    # flippedData reverses the slices, not a row or a column.
    position = method(text, 'public dynamic func setCurrentPosition(')
    original_at = position.find('originalView()) {')
    x_at = position.find('xReslicedView()) {')
    y_at = position.find('yReslicedView()) {')
    end_at = position.find('        } else {\n', y_at)
    if min(original_at, x_at, y_at, end_at) < 0:
        failures.append('%s: -setCurrentPosition: lost one of its views' % name)
    else:
        # The original view gives the row of the x view the export walks.
        original = position[original_at:x_at]
        if 'flippedData' in original or 'curImage' in original or 'max - curIndex' in original \
                or 'xReslicedView()?.crossPositionY() ?? 0) + 1))' not in original:
            failures.append('%s: -setCurrentPosition: of the original view is not the row of the x view the export walks' % name)
        if 'curIndex = Swift.min(Swift.max(curIndex, 1), max)' not in position[end_at:]:
            failures.append('%s: -setCurrentPosition: writes a position outside the bounds of the sliders' % name)
        series_at = text.find('func endExportDICOMFileSettings(')
        walked = text[text.find('originalView()) {', text.find('var deltaX = 0, deltaY = 0', series_at)):]
        walked = walked[:walked.find('} else if')]
        if 'deltaX = 0' not in walked or 'deltaY = 1' not in walked or 'view = keyController?.xReslicedView()' not in walked \
                or 'y = 0' not in walked:
            failures.append('%s: the series of the original view no longer walks the rows of the x view' % name)
        if 'flippedData ?? false' in position[x_at:end_at] or 'max - curIndex' in position[x_at:end_at]:
            failures.append('%s: -setCurrentPosition: mirrors the row or column of the cross of a flipped series' % name)

    # Every field of the sheet is bounded by both ends of its slider.
    changed = method(text, 'public dynamic func dcmExportTextFieldDidChange(')
    for field, slider in (('dcmIntervalTextField', 'dcmInterval'), ('dcmFromTextField', 'dcmFrom'), ('dcmToTextField', 'dcmTo')):
        if 'boundExportField(%s, %s)' % (field, slider) not in changed:
            failures.append('%s: the %s field is not bounded by its slider' % (name, field))
    bound = method(text, 'private func boundExportField(')
    if 'OrthogonalFusionSliceExport.exportFieldValue(' not in bound or 'minValue: slider?.minValue' not in bound \
            or 'maxValue: slider?.maxValue' not in bound or 'slider?.takeIntValueFrom(field)' not in bound:
        failures.append('%s: the fields of the sheet are not kept in the minimum and maximum of their sliders' % name)

# The orthogonal MPR moves the cross of the view it reslices from.
mpr_bounds = method(mpr_source, 'public dynamic func changeFromAndToBounds(')
if 'controller?.reslice(' in mpr_bounds or mpr_bounds.count('self.resliceFrom(controller?.') != 3:
    failures.append('OrthogonalMPRViewer: the preview reslices without moving the cross of its view')
moved = method(mpr_source, 'private func resliceFrom(')
if not (0 <= moved.find('view?.setCrossPositionX(x)') < moved.find('controller?.reslice(')) \
        or not (0 <= moved.find('view?.setCrossPositionY(y)') < moved.find('controller?.reslice(')) \
        or 'controller?.reslice(cLong(Double(x)), cLong(Double(y)), view)' not in moved:
    failures.append('OrthogonalMPRViewer: -resliceFrom does not move the cross of the view before reslicing from it')
for signature, call in (('xReslicedView()) {', 'self.resliceFrom(controller?.originalView(), controller?.originalView()?.crossPositionX() ?? 0, row)'),
                        ('yReslicedView()) {', 'self.resliceFrom(controller?.originalView(), row, controller?.originalView()?.crossPositionY() ?? 0)'),
                        ('originalView()) {', 'self.resliceFrom(controller?.xReslicedView(), controller?.xReslicedView()?.crossPositionX() ?? 0, row)')):
    at = mpr_bounds.find(signature, mpr_bounds.find('dcmInterval {'))
    if call not in mpr_bounds[at:mpr_bounds.find('}', at + len(signature))]:
        failures.append('OrthogonalMPRViewer: the preview of the %s key view does not move its cross to the row' % signature[:-4])
petct_bounds = method(source, 'public dynamic func changeFromAndToBounds(')
for call in ('self.resliceFromX(keyController?.xReslicedView()?.crossPositionX() ?? 0, row, keyController)',
             'self.resliceFromOriginal(keyController?.originalView()?.crossPositionX() ?? 0, row, keyController)',
             'self.resliceFromOriginal(row, keyController?.originalView()?.crossPositionY() ?? 0, keyController)'):
    if call not in petct_bounds:
        failures.append('OrthogonalMPRPETCTViewer: the preview does not move the cross to the row the export walks: %s' % call)

jpeg = method(mpr_source, 'private dynamic func exportJPEG(')
if not jpeg or 'let all' in jpeg or 'if all' in jpeg:
    failures.append('OrthogonalMPRViewer: -exportJPEG: keeps its dead "all" branch')

# The PET-CT window exports to JPEG the image shown or all of them. The images of the y view are the columns (pwidth)
# of the slices; the cross goes back to where it was; the file OPENVIEWER opens is the first one written.
petct_jpeg = method(source, 'private dynamic func exportJPEG(')
columns = petct_jpeg[petct_jpeg.find('} else {'):petct_jpeg.find('walksColumns = true')]
if 'count = walked?.curDCM?.pwidth' not in columns or 'pheight' in columns:
    failures.append('OrthogonalMPRPETCTViewer: the JPEG series of the y view walks the height of the slices')
if 'let oldX = view.crossPositionX(), oldY = view.crossPositionY()' not in petct_jpeg \
        or 'view.setCrossPosition(oldX, oldY)' not in petct_jpeg[petct_jpeg.find('restore: {'):]:
    failures.append('OrthogonalMPRPETCTViewer: the JPEG export does not put the cross back where it was')
if 'if let firstImage = export.run(), self.preferenceStore[ReconstructionPreferences.opensViewer]' not in petct_jpeg \
        or 'NSWorkspace.shared.open(firstImage)' not in petct_jpeg:
    failures.append('OrthogonalMPRPETCTViewer: the JPEG series opens another file than the first one written')

# The files: those that exist are looked for before the first is written, and replaced only when the user says so; the
# progress window can stop the export; the failures are told once, after the last image.
jpeg_files = (root / 'Horos/Sources/SeriesJPEGExport.swift').read_text()
asked = method((root / 'Horos/Sources/ExportFolderQuestion.swift').read_text(), 'static func ask(')
walked = method(jpeg_files, 'private func exportAllImages(')
if 'files.existing()' not in asked or 'case .alertSecondButtonReturn: return (files, true)' not in asked \
        or 'return (files, false)' not in asked or 'canChooseDirectories = true' not in asked:
    failures.append('ExportFolderQuestion: the images already in the folder are not asked about')
order = [walked.find(step) for step in ('ExportFolderQuestion.ask(', 'splash?.setCancel(true)', 'show(index)', 'files.write(data, number: index + 1, replacing: replacing)',
                                        'splash?.pollCancellation()', 'restore()', 'splash?.close()', 'if failures > 0 {')]
if -1 in order or order != sorted(order):
    failures.append('SeriesJPEGExport: the images are not asked about, walked, restored and told of in this order: %s' % order)
if walked.count('tell(') != 1:
    failures.append('SeriesJPEGExport: the failures are not told once')

# Cancelling the three-modality series stops all three.
petct_series = source[source.find('func endExportDICOMFileSettings('):source.find('func exportDICOMFile(', source.find('func endExportDICOMFileSettings('))]
three = petct_series[petct_series.find('petCTExportsThreeModalities] == false {'):]
if three.count('for index in indices {') != 2 or 'for (seriesNumber, seriesView) in [(nCT, viewCT), (nPETCT, viewPETCT), (nPET, viewPET)]' not in three:
    failures.append('OrthogonalMPRPETCTViewer: the three-modality series are not one loop')
elif 'aborted = true' not in three or '                                    if aborted {\n                                        break' not in three:
    failures.append('OrthogonalMPRPETCTViewer: cancelling the CT series does not stop the PET-CT and PET series')

# Screen updates remain enabled even when a slice raises.
# The modernized exporter removed both obsolete global suspension calls; assert
# their absence throughout the series rather than requiring the old pairing.
mpr_series = mpr_source[mpr_source.find('func endExportDICOMFileSettings('):mpr_source.find('func exportDICOMFile(', mpr_source.find('func endExportDICOMFileSettings('))]
for screen_update_call in ('NSDisableScreenUpdates(', 'NSEnableScreenUpdates('):
    if screen_update_call in mpr_series:
        failures.append('OrthogonalMPRViewer: the series reintroduces obsolete screen-update suspension (%s)' % screen_update_call)

close = method(source, 'private dynamic func CloseViewerNotification(')
if 'v === blendingViewerController' not in close or 'PETController?.viewer()' in close:
    failures.append('closing the PET viewer does not close the PET-CT window (compared with the CT viewer)')

reslice = method(controller_source, 'public override dynamic func reslice(')
if 'var blendingFactor: Float = originalView?.blendingFactor' not in reslice:
    failures.append('the first reslice of the fused row sets a fusion factor no view held')

# DICOMExport is Swift; what it writes is SecondaryCaptureExport, in the IsiXDICOMFile module.
writer = (root / 'Horos/Sources/DICOMExport.swift').read_text()
rules = (root / 'Modules/IsiXDICOMFile/Sources/SecondaryCaptureExport.swift').read_text()
pos_block = rules[rules.find('edits.append(.remove(0x0020_0032))'):rules.find('edits.append(.remove(0x0020_1041))')]
if 'position: horos_positionSet ? horos_position : nil' not in writer or 'if let p = image.position {' not in pos_block \
        or '!= 0' in pos_block:
    failures.append('Image Position (Patient) is omitted when the fused origin is at 0,0,0')

for failure in failures:
    print('FAIL: %s' % failure)

main = r'''import Foundation
import CryptoKit

func floats(_ values: [Float]) -> Data {
    values.withUnsafeBufferPointer { Data(buffer: $0) }
}
func numbers(_ values: [Double]) -> [NSNumber] { values.map { NSNumber(value: $0) } }
func grayLUT() -> Data {
    var bytes = [UInt8](repeating: 0, count: 768)
    for i in 0..<256 {
        bytes[i * 3] = UInt8(i)
        bytes[i * 3 + 1] = UInt8(i)
        bytes[i * 3 + 2] = UInt8(i)
    }
    return Data(bytes)
}
func layer(width: Int, height: Int, origin: [Double], orientation: [Double],
            spacing: [Double], location: Double, thickness: Double,
            windowCenter: Double, windowWidth: Double, samples: [Float]) -> OrthogonalFusionLayer {
    let layer = OrthogonalFusionLayer()
    layer.samples = floats(samples)
    layer.width = width
    layer.height = height
    layer.origin = numbers(origin)
    layer.orientation = numbers(orientation)
    layer.spacing = numbers(spacing)
    layer.sliceLocation = location
    layer.sliceThickness = thickness
    layer.windowCenter = windowCenter
    layer.windowWidth = windowWidth
    return layer
}
func ctValue(x: Int, y: Int, z: Int) -> Float { Float(x + 2 * y + 3 * z) }
func ptValue(x: Int, y: Int, z: Int) -> Float { Float(500 + 3 * x + y + 5 * z) }
func plane(width: Int, height: Int, z: Int, pet: Bool) -> [Float] {
    (0..<height).flatMap { y in (0..<width).map { x in pet ? ptValue(x: x, y: y, z: z) : ctValue(x: x, y: y, z: z) } }
}

let axial = [1.0, 0, 0, 0, 1, 0, 0, 0, 1]
let spacing = [1.0, 1.0]
let lut = grayLUT()

precondition(OrthogonalFusionSliceExport.windowedByte(value: 40, windowCenter: 100, windowWidth: 0) == 0)
precondition(OrthogonalFusionSliceExport.windowedByte(value: 0, windowCenter: 100, windowWidth: 200) == 0)
let mid = OrthogonalFusionSliceExport.windowedByte(value: 100, windowCenter: 100, windowWidth: 200)
precondition(mid == 128 || mid == 127)
precondition(OrthogonalFusionSliceExport.windowedByte(value: 200, windowCenter: 100, windowWidth: 200) == 255)
precondition(OrthogonalFusionSliceExport.windowedByte(value: -50, windowCenter: 100, windowWidth: 200) == 0)
precondition(OrthogonalFusionSliceExport.windowedByte(value: 400, windowCenter: 100, windowWidth: 200) == 255)

func ints(_ values: [NSNumber]) -> [Int] { values.map { $0.intValue } }
precondition(ints(OrthogonalFusionSliceExport.sliceIndices(from: 0, to: 4, interval: 1)) == [0, 1, 2, 3])
precondition(ints(OrthogonalFusionSliceExport.sliceIndices(from: 3, to: 0, interval: 1)) == [0, 1, 2])
precondition(ints(OrthogonalFusionSliceExport.sliceIndices(from: 0, to: 6, interval: 2)) == [0, 2, 4])
precondition(ints(OrthogonalFusionSliceExport.sliceIndices(from: 0, to: 3, interval: 0)) == [0, 1, 2])
precondition(ints(OrthogonalFusionSliceExport.sliceIndices(from: 0, to: 0, interval: 1)).isEmpty)
precondition(ints(OrthogonalFusionSliceExport.sliceIndices(from: 0, to: 3, interval: -2)) == [0, 1, 2])

// The 1-based "From" and "To" of the sheet, both ends included in either order.
precondition(ints(OrthogonalFusionSliceExport.seriesIndices(from: 1, to: 10, interval: 1)) == Array(0..<10))
precondition(ints(OrthogonalFusionSliceExport.seriesIndices(from: 10, to: 1, interval: 1)) == Array(0..<10),
             "10...1 takes \(OrthogonalFusionSliceExport.seriesIndices(from: 10, to: 1, interval: 1).count) images")
precondition(ints(OrthogonalFusionSliceExport.seriesIndices(from: 2, to: 1, interval: 1)) == [0, 1])
precondition(ints(OrthogonalFusionSliceExport.seriesIndices(from: 3, to: 3, interval: 1)) == [2])
precondition(ints(OrthogonalFusionSliceExport.seriesIndices(from: 1, to: 10, interval: 3)) == [0, 3, 6, 9])
precondition(ints(OrthogonalFusionSliceExport.seriesIndices(from: 10, to: 1, interval: 3)) == [0, 3, 6, 9])
precondition(ints(OrthogonalFusionSliceExport.seriesIndices(from: 1, to: 5, interval: 0)) == [0, 1, 2, 3, 4])
precondition(OrthogonalFusionSliceExport.seriesImageCount(from: 1, to: 10, interval: 3) == 4,
             "1...10 by 3 counts \(OrthogonalFusionSliceExport.seriesImageCount(from: 1, to: 10, interval: 3))")
for first in 1...12 {
    for last in 1...12 {
        for interval in -1...5 {
            let walked = OrthogonalFusionSliceExport.seriesIndices(from: first, to: last, interval: interval)
            precondition(OrthogonalFusionSliceExport.seriesImageCount(from: first, to: last, interval: interval) == walked.count,
                         "\(first)...\(last) by \(interval): the count is not the images exported")
            precondition(walked.first?.intValue == min(first, last) - 1, "\(first)...\(last) leaves out its first end")
            if interval <= 1 {
                precondition(walked.count == abs(first - last) + 1, "\(first)...\(last) leaves out an end")
            }
        }
    }
}

// A field of the sheet keeps both bounds of its slider (1...90 for "From").
precondition(OrthogonalFusionSliceExport.exportFieldValue(0, minValue: 1, maxValue: 90) == 1,
             "From 0 stays \(OrthogonalFusionSliceExport.exportFieldValue(0, minValue: 1, maxValue: 90))")
precondition(OrthogonalFusionSliceExport.exportFieldValue(-7, minValue: 1, maxValue: 90) == 1)
precondition(OrthogonalFusionSliceExport.exportFieldValue(Int32.min, minValue: 1, maxValue: 90) == 1)
precondition(OrthogonalFusionSliceExport.exportFieldValue(1, minValue: 1, maxValue: 90) == 1)
precondition(OrthogonalFusionSliceExport.exportFieldValue(42, minValue: 1, maxValue: 90) == 42)
precondition(OrthogonalFusionSliceExport.exportFieldValue(90, minValue: 1, maxValue: 90) == 90)
precondition(OrthogonalFusionSliceExport.exportFieldValue(91, minValue: 1, maxValue: 90) == 90)
precondition(OrthogonalFusionSliceExport.exportFieldValue(Int32.max, minValue: 1, maxValue: 50) == 50)
for value in Int32(-3)...Int32(95) {
    let kept = OrthogonalFusionSliceExport.exportFieldValue(value, minValue: 1, maxValue: 90)
    precondition(kept >= 1 && kept <= 90, "\(value) kept as \(kept)")
    precondition(OrthogonalFusionSliceExport.seriesIndices(from: Int(kept), to: 90, interval: 1).allSatisfy { $0.intValue >= 0 },
                 "From \(value) walks a slice before the first")
}

// The preview of a 1-based "From" or "To" is the first index the export walks.
precondition(OrthogonalFusionSliceExport.previewIndex(forField: 1) == 0,
             "From 1 previews \(OrthogonalFusionSliceExport.previewIndex(forField: 1))")
precondition(OrthogonalFusionSliceExport.previewIndex(forField: 0) == 0)
precondition(OrthogonalFusionSliceExport.previewIndex(forField: -5) == 0)
precondition(OrthogonalFusionSliceExport.previewIndex(forField: Int.min) == 0)
for value in 1...12 {
    precondition(OrthogonalFusionSliceExport.previewIndex(forField: value)
                 == OrthogonalFusionSliceExport.seriesIndices(from: value, to: 12, interval: 1).first?.intValue,
                 "From \(value) previews another row than the export walks first")
    precondition(OrthogonalFusionSliceExport.previewIndex(forField: value)
                 == OrthogonalFusionSliceExport.seriesIndices(from: 1, to: value, interval: 1).last?.intValue,
                 "To \(value) previews another row than the export walks last")
}

var digests: [String] = []
var origins: [[Double]] = []
var locations: [Double] = []
for (instance, z) in ints(OrthogonalFusionSliceExport.sliceIndices(from: 0, to: 4, interval: 1)).enumerated() {
    let primary = layer(width: 32, height: 32, origin: [10, 20, Double(z)], orientation: axial,
                         spacing: spacing, location: Double(z), thickness: 1,
                         windowCenter: 100, windowWidth: 200, samples: plane(width: 32, height: 32, z: z, pet: false))
    let secondary = layer(width: 32, height: 32, origin: [10, 20, Double(z)], orientation: axial,
                           spacing: spacing, location: Double(z), thickness: 1,
                           windowCenter: 600, windowWidth: 400, samples: plane(width: 32, height: 32, z: z, pet: true))
    guard let frame = OrthogonalFusionSliceExport.slice(fromPrimary: primary, secondary: secondary,
                                                          lut: lut, blendingFactor: 0, instanceNumber: instance + 1)
    else { preconditionFailure("slice \(z)") }
    precondition(frame.width == 32 && frame.height == 32)
    precondition(frame.pixelRGB.count == 32 * 32 * 3)
    precondition(frame.instanceNumber == instance + 1)
    precondition(abs(frame.sliceThickness - 1) < 1e-9)
    precondition(frame.orientation.map { $0.doubleValue } == axial)
    precondition(frame.spacing.map { $0.doubleValue } == spacing)
    digests.append(frame.digest)
    origins.append(frame.origin.map { $0.doubleValue })
    locations.append(frame.sliceLocation)
    let hashed = SHA256.hash(data: frame.pixelRGB).map { String(format: "%02x", $0) }.joined()
    precondition(frame.digest == hashed, "digest is not SHA-256 of the RGB")
}

precondition(Set(digests).count == 4, "fused frames share pixels: \(digests)")
precondition(Set(origins.map { $0[2] }).count == 4, "fused frames share Image Position Z")
precondition(locations == [0, 1, 2, 3], "Slice Location \(locations)")
precondition(origins.map { $0[0] } == [10, 10, 10, 10])
precondition(origins.map { $0[1] } == [20, 20, 20, 20])
precondition(origins.map { $0[2] } == [0, 1, 2, 3])

let again = OrthogonalFusionSliceExport.slice(
    fromPrimary: layer(width: 32, height: 32, origin: [10, 20, 1], orientation: axial,
                       spacing: spacing, location: 1, thickness: 1,
                       windowCenter: 100, windowWidth: 200, samples: plane(width: 32, height: 32, z: 1, pet: false)),
    secondary: layer(width: 32, height: 32, origin: [10, 20, 1], orientation: axial,
                     spacing: spacing, location: 1, thickness: 1,
                     windowCenter: 600, windowWidth: 400, samples: plane(width: 32, height: 32, z: 1, pet: true)),
    lut: lut, blendingFactor: 0, instanceNumber: 2)!
precondition(again.digest == digests[1])

let first = OrthogonalFusionSliceExport.slice(
    fromPrimary: layer(width: 32, height: 32, origin: [10, 20, 0], orientation: axial,
                       spacing: spacing, location: 0, thickness: 1,
                       windowCenter: 100, windowWidth: 200, samples: plane(width: 32, height: 32, z: 0, pet: false)),
    secondary: layer(width: 32, height: 32, origin: [10, 20, 0], orientation: axial,
                     spacing: spacing, location: 0, thickness: 1,
                     windowCenter: 600, windowWidth: 400, samples: plane(width: 32, height: 32, z: 0, pet: true)),
    lut: lut, blendingFactor: 0, instanceNumber: 1)!
let ct00 = OrthogonalFusionSliceExport.windowedByte(value: Double(ctValue(x: 0, y: 0, z: 0)),
                                                     windowCenter: 100, windowWidth: 200)
let pt00 = OrthogonalFusionSliceExport.windowedByte(value: Double(ptValue(x: 0, y: 0, z: 0)),
                                                     windowCenter: 600, windowWidth: 400)
/// The linear ramp of the fusion at 0: the PET hides as much of the CT as its level.
func blend(_ ct: UInt8, _ pet: UInt8) -> Int { Int(((Double(pet) * Double(pet) + Double(ct) * (255 - Double(pet))) / 255).rounded()) }
let mixed = blend(ct00, pt00)
let firstRGB = [UInt8](first.pixelRGB)
precondition(abs(Int(firstRGB[0]) - mixed) <= 1, "linear fusion R \(firstRGB[0]) against \(mixed)")
precondition(firstRGB[0] == firstRGB[1] && firstRGB[1] == firstRGB[2], "identity LUT keeps gray")

let shifted = OrthogonalFusionSliceExport.slice(
    fromPrimary: layer(width: 32, height: 32, origin: [10, 20, 0], orientation: axial,
                       spacing: spacing, location: 0, thickness: 1,
                       windowCenter: 100, windowWidth: 200, samples: plane(width: 32, height: 32, z: 0, pet: false)),
    secondary: layer(width: 32, height: 32, origin: [14, 20, 0], orientation: axial,
                     spacing: spacing, location: 0, thickness: 1,
                     windowCenter: 600, windowWidth: 400, samples: plane(width: 32, height: 32, z: 0, pet: true)),
    lut: lut, blendingFactor: 0, instanceNumber: 1)!
let shiftedRGB = [UInt8](shifted.pixelRGB)
precondition(shiftedRGB[0] == ct00, "the CT with no PET over it is \(shiftedRGB[0]), not \(ct00)")
let alignedMix = blend(OrthogonalFusionSliceExport.windowedByte(value: Double(ctValue(x: 4, y: 0, z: 0)), windowCenter: 100, windowWidth: 200), pt00)
precondition(abs(Int(shiftedRGB[4 * 3]) - alignedMix) <= 1,
             "shifted PET at column 4: \(shiftedRGB[4 * 3]) against \(alignedMix)")
precondition(shifted.digest != first.digest, "a spatial shift must change the fused pixels")

var smallPET = [Float](repeating: 0, count: 16 * 16)
for y in 0..<16 {
    for x in 0..<16 { smallPET[y * 16 + x] = ptValue(x: x * 2, y: y * 2, z: 0) }
}
let resampled = OrthogonalFusionSliceExport.slice(
    fromPrimary: layer(width: 32, height: 32, origin: [10, 20, 0], orientation: axial,
                       spacing: spacing, location: 0, thickness: 1,
                       windowCenter: 100, windowWidth: 200, samples: plane(width: 32, height: 32, z: 0, pet: false)),
    secondary: layer(width: 16, height: 16, origin: [10, 20, 0], orientation: axial,
                     spacing: [2, 2], location: 0, thickness: 1,
                     windowCenter: 600, windowWidth: 400, samples: smallPET),
    lut: lut, blendingFactor: 0, instanceNumber: 1)!
precondition(resampled.width == 32 && resampled.pixelRGB.count == 32 * 32 * 3)
precondition(resampled.digest != first.digest)

print("PASS: fused PET/CT frames have distinct SHA-256 pixels and Image Position per slice, with PET sampled in patient space")
'''

SHOWN = r'''
final class DCMPix {
    let pwidth: Int, pheight: Int
    var originX = -40.0, originY = 12.0, originZ = 90.0, pixelSpacingX = 0.9, pixelSpacingY = 0.9, sliceLocation = 90.0, sliceThickness = 3.0
    init(_ width: Int, _ height: Int) { pwidth = width; pheight = height }
    func orientation(_ o: UnsafeMutablePointer<Float>!) { for (i, value) in [Float(1), 0, 0, 0, 1, 0, 0, 0, 1].enumerated() { o[i] = value } }
}
/// A view by what it draws: the dictionary its snapshot is.
final class DCMView {
    var curDCM: DCMPix? = nil, blending: DCMView? = nil, drawn = NSDictionary()
    func horosPlanarSnapshot() -> NSDictionary { drawn }
}

@main @MainActor struct Shown {
    static let width = 64, height = 48
    static func floats(_ values: [Float]) -> Data { values.withUnsafeBufferPointer { Data(buffer: $0) } }

    /// What a view draws of its image, pixel over pixel of the picture.
    static func snapshot(_ samples: [Float], level: Double, window: Double, colours: [[UInt8]], alpha: [UInt8]?) -> NSMutableDictionary {
        let clut = PlanarPresentation.scalarTable(red: colours[0], green: colours[1], blue: colours[2], alpha: alpha, redFactor: 1, greenFactor: 1, blueFactor: 1)
        return ["width": width, "height": height, "pixels": floats(samples), "clut": Data(clut), "frameIdentity": "image", "level": level, "widthWindow": window,
                "isColor": false, "screenToPixel": [0.0, 0.0, Double(width), 0.0, 0.0, Double(height)], "viewSize": [width, height], "softwareScale": 1]
    }

    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { print("skipped: no Metal device"); exit(2) }
        let renderer = try PlanarMetalRenderer(device: device)
        let count = width * height
        // Every level of one over many of the other, inside its bin of the window.
        let ct = (0..<count).map { i in 300 - 700 + 1400 * (Float((i * 7 + i / 64 * 13) % 255) + 0.2) / 255 }
        let pet = (0..<count).map { i in i % 11 == 0 ? Float(0) : 8 * (Float((i * 5 + i / 64) % 255) + 0.8) / 255 }
        let grey = (0..<256).map { UInt8($0) }
        let hot = [grey.map { UInt8(min(255, Int($0) * 3)) }, grey.map { UInt8(max(0, Int($0) - 100)) }, grey.map { UInt8(Int($0) * 7 % 256) }]
        let cold = [grey.map { 255 - $0 }, grey.map { $0 / 2 }, grey]
        let curve = floats((0..<4096).map { sqrt(Float($0) / 4095) })

        let host = DCMView(), fused = DCMView()
        host.curDCM = DCMPix(width, height); fused.curDCM = DCMPix(width, height); host.blending = fused
        var frames: Set<[UInt8]> = [], largest = 0
        func compare(_ what: String, _ change: (NSMutableDictionary, NSMutableDictionary) -> Void = { _, _ in }, mode: Int = 0, factor: Float = 0,
                     under: [[UInt8]], over: [[UInt8]]) throws -> [UInt8] {
            let layer = snapshot(pet, level: 4, window: 8, colours: over, alpha: ViewTransform.alphaTable(mode: mode, alpha: factor))
            let drawn = snapshot(ct, level: 300, window: 1400, colours: under, alpha: nil)
            change(drawn, layer)
            drawn["fusion"] = layer
            host.drawn = drawn
            guard let shown = HorosFusionLayersShown(in: host), let frame = OrthogonalFusionSliceExport.slice(showing: shown.image, under: shown.fused) else {
                print("FAIL: \(what): no frame"); exit(1)
            }
            try renderer.update(try PlanarFrame(drawn))
            let picture = [UInt8](try renderer.renderBGRA(width: width, height: height)), written = [UInt8](frame.pixelRGB)
            for i in 0..<count {
                for channel in 0..<3 {
                    let difference = abs(Int(written[i * 3 + channel]) - Int(picture[i * 4 + 2 - channel]))
                    largest = max(largest, difference)
                    if difference > 1 {
                        print("FAIL: \(what): pixel \(i), channel \(channel): \(written[i * 3 + channel]) in the file, \(picture[i * 4 + 2 - channel]) on screen"); exit(1)
                    }
                }
            }
            frames.insert(written)
            return written
        }
        for mode in 0..<6 { for factor: Float in [-120, 0, 120] { _ = try compare("mode \(mode), factor \(factor)", mode: mode, factor: factor, under: [grey, grey, grey], over: hot) } }
        let plain = try compare("no uptake", under: [grey, grey, grey], over: hot)
        for i in stride(from: 0, to: count, by: 11) {
            let level = Int(OrthogonalFusionSliceExport.windowedByte(value: Double(ct[i]), windowCenter: 300, windowWidth: 1400))
            if plain[i * 3 ..< i * 3 + 3].contains(where: { Int($0) != level }) { print("FAIL: a pixel with no uptake is \(plain[i * 3]), not \(level)"); exit(1) }
        }
        let made = frames.count
        _ = try compare("colours of the PET", under: [grey, grey, grey], over: cold)
        _ = try compare("colours of the CT", under: cold, over: hot)
        _ = try compare("opacity table", { _, layer in
            layer["transferFunction"] = curve; layer["transferLevel"] = 4.0; layer["transferWidth"] = 8.0
        }, under: [grey, grey, grey], over: hot)
        _ = try compare("inverted", { drawn, layer in drawn["widthWindow"] = -1400.0; layer["widthWindow"] = -8.0 }, under: [grey, grey, grey], over: hot)
        if made != 18 || frames.count != made + 4 { print("FAIL: \(frames.count) frames, \(made) of them by mode and factor: a colour table, a mode or a factor changes nothing"); exit(1) }
        fused.drawn = NSDictionary()
        let colour = snapshot(pet, level: 4, window: 8, colours: hot, alpha: nil)
        colour["isColor"] = true
        (host.drawn as! NSMutableDictionary)["fusion"] = colour
        if HorosFusionLayersShown(in: host) != nil { print("FAIL: a colour image is taken as samples"); exit(1) }
        print("PASS: \(frames.count) fused frames within \(largest) level of the planar renderer, from the snapshot it draws")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-fusion-export-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(main)
    swift = root / 'Horos/Sources/OrthogonalFusionSliceExport.swift'
    if not swift.is_file():
        print('FAIL: the fusion export helper is missing')
        raise SystemExit(1)
    compile = subprocess.run(
        ['xcrun', 'swiftc', '-swift-version', '5',
         str(swift), str(p / 'main.swift'), *isix_modules.module_flags('IsiXImaging', p / 'isix'), '-framework', 'Foundation',
         '-framework', 'CryptoKit', '-o', str(p / 'test')],
        cwd=p, capture_output=True, text=True)
    if compile.returncode != 0:
        sys.stderr.write(compile.stdout + compile.stderr)
        print('FAIL: fusion export helper did not compile')
        raise SystemExit(1)
    run = subprocess.run([str(p / 'test')], capture_output=True, text=True)
    sys.stdout.write(run.stdout)
    sys.stderr.write(run.stderr)
    if run.returncode != 0:
        raise SystemExit(run.returncode)

    # The layers the window takes from its view and their frame, beside the planar renderer given the same snapshot.
    layers = source[source.find('@MainActor private func HorosFusionLayersShown('):]
    (p / 'Shown.swift').write_text('import AppKit\nimport IsiXImaging\nimport Metal\n' + layers[:layers.find('\n}\n') + 3] + SHOWN)
    renderer = ('VolumeAllocation', 'VolumeSession', 'MPRMetalReslicer', 'MetalPerformanceTrace', 'MetalComputePipelineCache',
                'Metal4ComputeSubmitter', 'PlanarMetalRenderer', 'PlanarMetal4Renderer')
    compile = subprocess.run(
        ['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-suppress-warnings', str(swift), str(p / 'Shown.swift'),
         *(str(root / f'Horos/Sources/{name}.swift') for name in renderer), *process_graph_stand_in.swift_flags(p / 'isix'),
         *isix_modules.module_flags('IsiXImaging', p / 'isix'), '-o', str(p / 'shown')], cwd=p, capture_output=True, text=True)
    if compile.returncode != 0:
        sys.stderr.write('\n'.join(line for line in compile.stderr.splitlines() if 'error:' in line)[:4000] + '\n')
        print('FAIL: the layers of the fused view do not compile beside the renderer')
        raise SystemExit(1)
    run = subprocess.run([str(p / 'shown')], capture_output=True, text=True, timeout=300)
    sys.stdout.write(run.stdout)
    sys.stderr.write(run.stderr[-3000:])
    if run.returncode != 0:
        raise SystemExit(run.returncode)

if failures:
    raise SystemExit(1)
