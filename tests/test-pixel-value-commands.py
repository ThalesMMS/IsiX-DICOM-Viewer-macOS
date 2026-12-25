#!/usr/bin/env python3
"""2D Viewer > Invert Pixel Values and ROI > Normalize Series by ROI Mean… are wired.

The pixel rules are IsiXImaging's PixelInversion and ROIMeanNormalization,
tested on synthetic buffers by `swift test --package-path Modules --filter
PixelValue`. This checks the rest: where the items are in every menu, the
actions they send to the main menu's ViewerStudyCommands object, which
validates them, that the app hands the pixels to those rules and shows the
result outside the ViewerController hub, that it does not take the names of
the former Invert Data plugin, that the file is compiled into the app, and which
of these operations and of those between two series leave values without a unit.

ViewerPixelValues.swift and ViewerChangedPixels.swift are then run over
stand-ins of the viewer, the image and the ROI, with the rules of the modules:

- the mean a series is normalized by is that of the pixels divided. The ROI of
  a file with a Real World Value Mapping measures in the unit of the mapping;
  divided by that, its own pixels came out thousands of times off. The mean of
  the ROI is the multiplier afterwards, in the pixels and in its label. Without
  a mapping it is the mean of the label, and the dialog says no more than before;
- a ROI whose mean is zero or without pixels, and a colour series, are refused;
- the window of its file, which Default WL & WW gives, goes with each image: its
  pixels have the contrast they had, once for an image that shares its pixels
  with another and at every time point. Two inversions give the first one back,
  an image whose file states none has none, and the file read again gives its own.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import isix_modules

root = Path(__file__).resolve().parents[1]
resources = root / 'Horos/Resources'
source = (root / 'Horos/Sources/ViewerPixelValues.swift').read_text(encoding='utf-8')
# What follows a change of the pixels, shared with the arithmetic of two series.
changed = (root / 'Horos/Sources/ViewerChangedPixels.swift').read_text(encoding='utf-8')
commands = (root / 'Horos/Sources/ViewerStudyCommands.swift').read_text(encoding='utf-8')
COMMANDS_OBJECT = 'Vsc-cm-Obj'


def fail(message):
    print('FAIL:', message)
    raise SystemExit(1)


def items(menu):
    """The (id, (selector, target)) of each menu item, in the order of the file."""
    found = []
    for match in re.finditer(r'<menuItem\b[^>]*\bid="([^"]+)"[^>]*?(/?)>', menu):
        if match[2] == '/':
            found.append((match[1], None))
            continue
        end = menu.index('</menuItem>', match.end())
        nested = menu.find('<menuItem', match.end())
        body = menu[match.end():end if nested == -1 or nested > end else nested]
        action = re.search(r'<action selector="([^"]+)" target="([^"]+)"', body)
        found.append((match[1], (action[1], action[2]) if action else None))
    return found


def follows(order, before, after):
    ids = [identifier for identifier, _ in order]
    return before in ids and after in ids and ids.index(after) == ids.index(before) + 1


languages = sorted(path.parent.name for path in resources.glob('*.lproj/MainMenu.xib'))
if 'en.lproj' not in languages or len(languages) < 12:
    fail(f'expected the English menu and its translations, found {languages}')
for language in languages:
    order = items((resources / language / 'MainMenu.xib').read_text(encoding='utf-8'))
    actions = dict(order)
    if actions.get('Inv-pv-Itm') != ('invertPixelValues:', COMMANDS_OBJECT):
        fail(f'{language}: Invert Pixel Values does not send invertPixelValues: to the ViewerStudyCommands object')
    if actions.get('Nrm-rm-Itm') != ('normalizeSeriesByROIMean:', COMMANDS_OBJECT):
        fail(f'{language}: Normalize Series by ROI Mean… does not send normalizeSeriesByROIMean: to the ViewerStudyCommands object')
    if not follows(order, '13190', 'Inv-pv-Itm'):
        fail(f'{language}: Invert Pixel Values is not right after Flip Series')
    if not follows(order, '11232', 'Nrm-rm-Itm'):
        fail(f'{language}: Normalize Series by ROI Mean… is not right after Set Pixel Values to...')
print(f'PASS: both items in place in {len(languages)} menus')

english = (resources / 'en.lproj/MainMenu.xib').read_text(encoding='utf-8')
for title in ('title="Invert Pixel Values" id="Inv-pv-Itm"', 'title="Normalize Series by ROI Mean…" id="Nrm-rm-Itm"'):
    if title not in english:
        fail(f'the English menu lost {title}')

if f'id="{COMMANDS_OBJECT}"' not in english or 'customClass="IsiXViewerStudyCommands"' not in english:
    fail('the English menu has no ViewerStudyCommands object')
for needle, why in (
    ('@objc(invertPixelValues:)', 'have the Invert Pixel Values action'),
    ('@objc(normalizeSeriesByROIMean:)', 'have the Normalize Series by ROI Mean… action'),
    ('@objc(normalizeSeriesOfViewer:byROIMeanWithMultiplier:)', 'can normalize without its dialog'),
    ('ViewerPixelValues(viewer: viewer).invert()', 'hand Invert Pixel Values to ViewerPixelValues'),
    ('ViewerPixelValues(viewer: viewer).normalizeAskingForMultiplier()', 'hand the normalization to ViewerPixelValues'),
):
    if needle not in commands:
        fail(f'the menu commands no longer {why}: {needle!r} is missing')
validate = commands[commands.index('func validateMenuItem(_ item: NSMenuItem) -> Bool'):]
validate = validate[:validate.index('\n    }\n')]
if 'case #selector(invertPixelValues(_:)), #selector(normalizeSeriesByROIMean(_:)):\n            return StudyViewers.databaseViewer() != nil' not in validate:
    fail('the two items are not enabled for a 2D viewer of database images')
for name, text in (('ViewerPixelValues.swift', source), ('ViewerStudyCommands.swift', commands)):
    if re.search(r'^\s*(?:public |internal )?extension ViewerController\b', text, re.M):
        fail(f'{name} extends the ViewerController hub; the commands go to types of their own')

for needle, why in (
    ('func normalize(multiplier:', 'can normalize without its dialog'),
    ('PixelInversion.invertGrayscale(', 'inverts grayscale with the rule of IsiXImaging'),
    ('PixelInversion.invertARGB(', 'inverts colour with the rule of IsiXImaging'),
    ('PixelInversion.window(', 'moves the window level of the inverted image'),
    ('ROIMeanNormalization.factor(', 'divides by the ROI mean with the rule of IsiXImaging'),
    ('ROIMeanNormalization.scale(', 'scales the pixels with the rule of IsiXImaging'),
    ('ROIMeanNormalization.window(', 'scales the window level with the pixels'),
    ('viewer.selectedROI()', 'reads the selected ROI'),
    ('horos_movieCount', 'changes every time point'),
    ('checkEverythingLoaded()', 'waits for every image before changing them'),
    ('computePixMinPixMax()', 'computes the range of each image again'),
    ('kill8bitsImage()', 'redraws each image from its new pixels'),
    ('needsDisplayUpdate()', 'refreshes the viewer'),
    ('recomputeROIs(in: viewer)', 'measures the ROIs again'),
    ('ViewerChangedPixels.show(', 'shows the changed pixels as the arithmetic of two series does'),
    ('.OsirixUpdateVolumeData', 'tells the MPR and 3D views the volume changed'),
    ('Select a ROI first.', 'explains what is missing without a ROI'),
    ('Only grayscale series can be normalized.', 'explains why a colour series is not normalized'),
):
    if needle not in source + changed:
        fail(f'the commands no longer {why}: {needle!r} is missing')

# A normalized series, a product and a quotient have no unit any more; an inversion and a subtraction keep theirs.
arithmetic = (root / 'Horos/Sources/DCMPix+Subtraction.swift').read_text(encoding='utf-8')
MARK = 'calculatedUnit = ""'


def body(text, signature):
    start = text.index(signature)
    return text[start:text.index('\n    }\n', start)]


for name, text, signature, loses in (
    ('Invert Pixel Values', source, 'func invert()', False),
    ('Normalize Series by ROI Mean…', source, 'func normalize(by factor: Float)', True),
    ('the multiplication of two series', arithmetic, 'final func multiply(by sub: DCMPix?)', True),
    ('the subtraction of two series', arithmetic, 'final func subtract(_ sub: DCMPix?, absolute: Bool)', False),
    ('the division of two series', arithmetic, 'final func divide(by sub: DCMPix?)', True),
):
    if (MARK in body(text, signature)) != loses:
        fail(f'{name} {"keeps" if loses else "loses"} the unit of the values')

# The former plugin may still be installed and loaded: its title, filter
# class and selectors stay its own.
for former in ('"Invert Data"', 'InvertDataFilter', 'InvertData', 'NormalizeFilter', 'filterImage:'):
    if former in source or former in commands:
        fail(f'the native commands take a name of the former plugin: {former}')

pbx = (root / 'Horos.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
if pbx.count('ViewerPixelValues.swift in Sources') != 2 or 'path = ViewerPixelValues.swift;' not in pbx:
    fail('ViewerPixelValues.swift is not compiled into the app')
print('PASS: actions, refresh and build wiring')

mapped = body(source, 'private func askMultiplier(mean: Double) -> Double?')
if not re.search(r'if viewer\.horos_imageView\?\.curDCM\?\.quantitativePlane\?\.isMapped == true \{\s*alert\.informativeText \+= [^\n]*Real World Value Mapping', mapped):
    fail('the dialog does not say, for a file with a Real World Value Mapping and only for one, which mean it shows')

if shutil.which('xcrun') is None:
    print('skipped: running the commands needs xcrun (swiftc)', file=sys.stderr)
    raise SystemExit(2)

PROGRAM = r"""
import AppKit
import IsiXDICOMFile
import IsiXImaging
import IsiXROI

final class Dataset: NSObject, DICOMAttributeSource {
    var values: [String: Any], sequences: [String: [Dataset]]
    init(_ values: [String: Any] = [:], _ sequences: [String: [Dataset]] = [:]) { self.values = values; self.sequences = sequences }
    func attributeValue(withName name: String) -> Any? { values[name] ?? sequences[name]?.first }
    func attributeArray(withName name: String) -> [Any]? { values[name].map { [$0] } ?? sequences[name] }
    func attributeValue(forKey key: String) -> Any? { values[key] }
    func attributeArray(forKey key: String) -> [Any]? { values[key].map { [$0] } }
    func sequenceItems(withName name: String) -> Any? { sequences[name].map { $0 as NSArray } }
}
extension Notification.Name { static let OsirixUpdateVolumeData = Notification.Name("updateVolumeData") }
func postViewerNotification(_ name: Notification.Name, _ object: Any?) {}
enum HorosAlertPanel {
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) {}
}
enum ToolMode { case tText, tArrow, tAngle, tDynAngle, tROI }
/// The pixels it holds, by their places.
final class ROI {
    let type = ToolMode.tROI, places: [Int]
    var label: Float = 0
    init(_ places: [Int]) { self.places = places }
}
final class DCMPix {
    let pwidth: Int, pheight = 1
    var fImage: UnsafeMutablePointer<Float>!
    var isRGB = false, calculatedUnit: String?, valuesWereReplaced = false, quantitativePlane: QuantitativeFrame?
    var savedWL: Float = 0, savedWW: Float = 0, minValueOfSeries: Float = 0, maxValueOfSeries: Float = 0
    var seriesList: NSArray?
    init(_ values: [Float]) {
        pwidth = values.count
        fImage = .allocate(capacity: values.count)
        fImage.initialize(from: values, count: values.count)
    }
    /// An image of the pixels of another.
    init(sharing other: DCMPix) { (pwidth, fImage) = (other.pwidth, other.fImage) }
    var values: [Float] { (0..<pwidth).map { fImage[$0] } }
    func pixelsWereEdited() { quantitativePlane = nil }
    func computePixMinPixMax() {}
    func kill8bitsImage() {}
    func getROIValue(_ count: UnsafeMutablePointer<Int>?, _ roi: ROI?, _ locations: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?) -> UnsafeMutablePointer<Float>! {
        guard let roi, !roi.places.isEmpty else { count?.pointee = 0; return nil }
        let found = malloc(roi.places.count * 4)!.assumingMemoryBound(to: Float.self)
        for (index, place) in roi.places.enumerated() { found[index] = fImage[place] }
        count?.pointee = roi.places.count
        return found
    }
    /// What the label of the ROI shows: the values the file maps its samples to, where it does.
    func computeROI(_ roi: ROI?, _ mean: UnsafeMutablePointer<Float>?, _ total: UnsafeMutablePointer<Float>?, _ dev: UnsafeMutablePointer<Float>?,
                    _ min: UnsafeMutablePointer<Float>?, _ max: UnsafeMutablePointer<Float>?) {
        guard let roi else { return }
        if let quantitativePlane {
            mean?.pointee = Float(quantitativePlane.statistics(count: roi.places.count, higherMoments: false) { (roi.places[$0], 0) }.mean)
        } else {
            mean?.pointee = roi.places.isEmpty ? 0 : roi.places.map { fImage[$0] }.reduce(0, +) / Float(roi.places.count)
        }
    }
}
@MainActor final class View { var curDCM: DCMPix? }
@MainActor final class ViewerController {
    let times: [[DCMPix]], horos_imageView: View? = View(), horos_roiLock: NSRecursiveLock? = NSRecursiveLock()
    var roi: ROI?, level: Float, width: Float
    init(_ times: [[DCMPix]], level: Float, width: Float) {
        (self.times, self.level, self.width) = (times, level, width)
        horos_imageView?.curDCM = times[0][0]
        Self.open.append(self)
    }
    /// ViewerPixelValues does not retain its viewer: all stay to the end.
    private static var open: [ViewerController] = []
    var horos_movieCount: Int { times.count }
    func horos_pixArray(_ time: Int) -> [DCMPix] { times[time] }
    func horos_pixList(at time: Int) -> NSMutableArray? { nil }
    func curWL() -> Float { level }
    func curWW() -> Float { width }
    func setWL(_ level: Float, ww width: Float) { (self.level, self.width) = (level, width) }
    func selectedROI() -> ROI? { roi }
    func checkEverythingLoaded() {}
    func setWindowTitle(_ sender: Any?) {}
    func needsDisplayUpdate() {}
}
@MainActor enum ViewerROISetPixels {
    static func recomputeROIs(in viewer: ViewerController) {
        if let roi = viewer.roi { viewer.horos_imageView?.curDCM?.computeROI(roi, &roi.label, nil, nil, nil, nil) }
    }
}

var failures = 0
func check(_ ok: Bool, _ message: String) { if !ok { failures += 1; print("FAIL: " + message) } }
func close(_ a: Float, _ b: Float) -> Bool { abs(a - b) <= 1e-5 * max(1, abs(b)) }

/// An image of a file whose mapping multiplies the stored samples by `slope` and adds `intercept`.
func mappedImage(_ samples: [UInt16], slope: Double, intercept: Double = 0) -> DCMPix {
    let pix = DCMPix(samples.map(Float.init))
    let mapping = Dataset(["RealWorldValueFirstValueMapped": 0, "RealWorldValueLastValueMapped": 65535,
                           "RealWorldValueSlope": slope, "RealWorldValueIntercept": intercept],
                          ["MeasurementUnitsCodeSequence": [Dataset(["CodingSchemeDesignator": "UCUM", "CodeValue": "g/ml", "CodeMeaning": "SUV"])]])
    let data = Dataset(["SamplesPerPixel": 1, "PhotometricInterpretation": "MONOCHROME2"], ["RealWorldValueMappingSequence": [mapping]])
    pix.quantitativePlane = QuantitativeFrame.integer(samples.withUnsafeBytes { NSData(bytes: $0.baseAddress!, length: $0.count) },
        layout: FrameLayout(width: samples.count, height: 1, bitsAllocated: 16, bitsStored: 16, isSigned: false, slope: 1, offset: 0), dataset: data, frame: 0)
    return pix
}

@MainActor func normalizes() {
    // 16000 Bq/ml, mapped to an SUV of 3.2.
    let pix = mappedImage([15_000, 17_000, 32_000, 0], slope: 0.0002), viewer = ViewerController([[pix]], level: 10_000, width: 20_000)
    viewer.roi = ROI([0, 1])
    let command = ViewerPixelValues(viewer: viewer)
    pix.computeROI(viewer.roi, &viewer.roi!.label, nil, nil, nil, nil)
    check(close(viewer.roi!.label, 3.2), "premise: the label of the ROI is \(viewer.roi!.label), not in the unit of the mapping")
    check((try? command.selectedROIMean().get()) == 16_000, "a mapped image is normalized by \(command.selectedROIMean())")
    check(command.normalize(multiplier: 1), "a mapped image is not normalized")
    let mean = (pix.values[0] + pix.values[1]) / 2
    check(close(mean, 1) && close(pix.values[2], 2), "the ROI of a normalized mapped image has a mean of \(mean)")
    check(close(viewer.roi!.label, 1) && pix.quantitativePlane == nil, "the label of the ROI and the cursor say \(viewer.roi!.label) after the normalization")

    let plain = DCMPix([300, 700, 1000]), other = ViewerController([[plain]], level: 500, width: 1000)
    other.roi = ROI([0, 1])
    check((try? ViewerPixelValues(viewer: other).selectedROIMean().get()) == 500, "an image without a mapping has another mean than its label")
    // Nothing to divide by: a mean of zero, of pixels that are mapped to other values too, no pixel, no ROI, a colour image.
    let empty = mappedImage([0, 0, 5], slope: 2, intercept: 7)
    for (pix, roi, name) in [(DCMPix([-1, 1]), ROI([0, 1]), "a mean of zero"), (empty, ROI([0, 1]), "a mean of zero mapped to 7"),
                             (mappedImage([4], slope: 2), ROI([]), "a ROI without pixels"), (DCMPix([4]), nil, "no ROI")] as [(DCMPix, ROI?, String)] {
        let before = pix.values, refused = ViewerController([[pix]], level: 0, width: 1)
        refused.roi = roi
        check(!ViewerPixelValues(viewer: refused).normalize(multiplier: 1) && pix.values == before, "\(name) is accepted")
    }
    plain.isRGB = true
    check(!ViewerPixelValues(viewer: other).normalize(multiplier: 1), "a colour series is normalized")
}

/// Where each pixel of an image is in the window of its file, from black to white.
func contrast(_ pix: DCMPix) -> [Float] { pix.values.map { ($0 - pix.savedWL) / pix.savedWW } }

@MainActor func movesDefaultWindows() {
    func image(_ values: [Float], _ level: Float, _ width: Float) -> DCMPix {
        let pix = DCMPix(values)
        (pix.savedWL, pix.savedWW) = (level, width)
        return pix
    }
    let first = image([0, 500, 1000], 500, 1000), second = image([100, 200, 300], 40, 400), without = image([5, 6, 7], 3, 0)
    let sharing = DCMPix(sharing: first), later = image([400, 600, 0], 300, 700)
    (sharing.savedWL, sharing.savedWW) = (500, 1000)
    let viewer = ViewerController([[first, second, sharing], [later, without]], level: 500, width: 1000), images = [first, second, sharing, later]
    viewer.roi = ROI([1])
    let command = ViewerPixelValues(viewer: viewer)
    var before = images.map(contrast)
    check(command.normalize(multiplier: 1), "the series is not normalized")
    check((first.savedWL, first.savedWW) == (1, 2) && viewer.level == 1 && viewer.width == 2, "the window of the file is \(first.savedWL)/\(first.savedWW) after a normalization by 500")
    func compare(_ operation: String, _ expected: [[Float]]) {
        for (index, (pix, expected)) in zip(images, expected).enumerated() where !zip(contrast(pix), expected).allSatisfy(close) {
            check(false, "Default WL & WW after \(operation): image \(index) has \(contrast(pix)), not \(expected)")
        }
        check((without.savedWL, without.savedWW) == (3, 0), "\(operation) gives a window to an image whose file states none")
    }
    compare("a normalization", before)

    before = images.map(contrast)
    let windows = images.map { [$0.savedWL, $0.savedWW] }
    command.invert()
    check((second.savedWL, second.savedWW) == (-windows[1][0], windows[1][1]), "the window of the file is not inverted")
    compare("an inversion", before.map { $0.map(-) })
    command.invert()
    check(images.map { [$0.savedWL, $0.savedWW] } == windows, "two inversions give other windows")
    compare("two inversions", before)

    let colour = image([0], 100, 200)
    colour.isRGB = true
    ViewerPixelValues(viewer: ViewerController([[colour]], level: 100, width: 200)).invert()
    check((colour.savedWL, colour.savedWW) == (155, 200), "the window of an inverted colour image is \(colour.savedWL)/\(colour.savedWW)")

    // Revert Series: the reader starts from what the image has, and takes the window its file states.
    var held = ImageAttributes()
    held.storedWindow.level = second.savedWL
    held.storedWindow.width = second.savedWW
    var reader = ImageAttributeReader(attributes: held, context: ImageAttributeReadingContext())
    try? reader.readImage(from: Dataset(["Rows": 1, "Columns": 3, "BitsAllocated": 16, "BitsStored": 16, "PhotometricInterpretation": "MONOCHROME2",
                                         "WindowCenter": "40", "WindowWidth": "400"]))
    check(reader.attributes.storedWindow.level == 40 && reader.attributes.storedWindow.width == 400, "the file read again gives another window")
}
MainActor.assumeIsolated {
    normalizes()
    movesDefaultWindows()
}
print(failures == 0 ? "PASS: the pixels, the windows and the ROI after the commands" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
"""
with tempfile.TemporaryDirectory(prefix='pixel-values-') as work:
    folder, target, flags = Path(work), ['-target', 'arm64-apple-macos15.0'], []
    for module in ('IsiXDICOMFile', 'IsiXImaging', 'IsiXROI'):
        flags += [flag for flag in isix_modules.module_flags(module, folder / 'modules', target) if flag not in flags]
    (folder / 'main.swift').write_text(PROGRAM, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', *target, str(folder / 'main.swift'),
                            str(root / 'Horos/Sources/ViewerPixelValues.swift'), str(root / 'Horos/Sources/ViewerChangedPixels.swift'),
                            *flags, '-o', str(folder / 'check')], capture_output=True, text=True)
    if built.returncode:
        fail('the commands do not compile over the stand-ins:\n' + built.stderr[-5000:])
    raise SystemExit(subprocess.run([str(folder / 'check')], timeout=60).returncode)
