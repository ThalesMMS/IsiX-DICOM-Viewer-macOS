#!/usr/bin/env python3
"""Subtraction, multiplication and division between two series of 2D viewers.

The panel a series dropped on a viewer opens used to grey out Subtraction and
Multiplication whenever the two images differed in width or height, which is
the rule rather than the exception between two MR sequences of one study. Both
now stay available within a study: the dropped series is first resampled onto
the viewer's grid, as the panel's Resample does, and the arithmetic pairs each
image with the resampled image of the same index. Between studies the
resampling has no common frame, so the two stay grey there.

Series of one matrix were combined with the image the other window showed,
which is the right one only while that window follows this one: with the
synchronization off, between two studies or two frames of reference, every
image was combined with one and the same image, with nothing said. The pairs
are now settled before any pixel changes (ViewerSeriesArithmetic.swift, over
IsiXImaging's SeriesImagePairing): by position within one frame of reference,
between registered series and between series locked by hand; in order, once the
user agrees, when they cannot be related. This runs that file, and the cases of
-blendWithViewer:blendingType: that call it, over doubles of the viewers.

On a 4D viewer only the time on the screen was combined, and the others kept
their values: a curve of the series mixed differences with values. Every time
is combined, with the only time of the other series or with the one of the same
number, and other numbers of times are refused before a pixel changes.

Series of one matrix can still lie on other grids: another pixel size, another
origin in the plane, or a rotation in it. Their images were combined pixel by
pixel all the same, one point of the patient with another. Within a study, and
one frame of reference, such a series is now resampled like one of another
matrix; where it cannot be, between studies above all, the user is asked.

Division, the ratio map beside them (blending type 13, the Division button of
every copy of ViewerPanels.xib), goes the same way as multiplication, with the
pixel rule in IsiXImaging's ImageArithmetic.quotient, and the same grey between
studies.

Outside the field of the other series the resampling has only a background,
the lowest value of that series. A series of another matrix was resampled
before any image was paired, so the images it does not reach were combined
with that background, a thousand units on a CT, and nothing was asked. They are
found first now, as in a series of one matrix, and the same question says how
many they are; and the pixels of an image outside the field keep their values
(IsiXImaging's SeriesField). The resampling can also turn the order of a stack,
which is settled before an image is given a place.

It also leaves out a scout, a first or last image of another matrix, and puts
copies of the others in the viewer. The images were read before: without the
first one each was combined with its neighbour's, and the ones changed were no
longer those shown. The scout is left out before any image is given a place.

The three left the range of the images and of the series as it was read before:
a 16-bit export of a difference took its encoding from the former minimum and
wrote every negative value as 0, and the open MPR and 3D windows, which were
told nothing, kept the former voxels. The range is measured again
(ViewerChangedPixels.swift), and OsirixUpdateVolumeData is posted once for each
time that changed, after it and after the window, and not when nothing changed.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
viewer = (((root / 'Horos/Sources/ViewerController.m').read_bytes()) if (root / 'Horos/Sources/ViewerController.m').exists() else b'').decode('utf-8').replace('\r\n', '\n')
# The fusion's work is ViewerFusion's; ViewerController+Blending.swift keeps the selectors.
blending = (root / 'Horos/Sources/ViewerFusion.swift').read_text(encoding='utf-8')

if '- (void) completeDragOperation:(ViewerController*) vc' in viewer:
    start = viewer.index('- (void) completeDragOperation:(ViewerController*) vc')
    panel = viewer[start:viewer.index('// Prepare fusion plug-ins menu', start)]
    size = panel.index('pheight] != [[imageView curDCM] pheight])')
    gated = panel[size:panel.index('[blendingTypeRGB setEnabled: NO];', size)]
    assert re.search(r'if\( sameStudy == NO\)\s*\{\s*\[blendingTypeMultiply setEnabled: NO\];\s*\[blendingTypeSubtract setEnabled: NO\];',
                     gated), 'other matrices grey out subtraction even within a study'
    assert 'BOOL sameStudy = [[self studyInstanceUID] isEqualToString: [vc studyInstanceUID]];' in panel
    assert 'if( sameStudy == NO)\n        [blendingResample setEnabled: NO];' in panel, 'Resample lost its study rule'
else:
    # The panel is prepared by ViewerFusion, for the drop the viewer receives.
    drop = blending
    start = drop.index('func completeDragOperation(_ vc: ViewerController!)')
    panel = drop[start:drop.index('// Prepare the menu of the fusion plug-ins.', start)]
    size = panel.index('(viewer.horos_imageView?.curDCM?.pheight ?? 0) {')
    gated = panel[size:panel.index('viewer.blendingTypeRGB?.isEnabled = false', size)]
    assert re.search(r'if sameStudy == false \{\s*viewer\.blendingTypeMultiply\?\.isEnabled = false\s*viewer\.blendingTypeSubtract\?\.isEnabled = false',
                     gated), 'other matrices grey out subtraction even within a study'
    assert 'let sameStudy = viewerSameString(viewer.studyInstanceUID(), vc?.studyInstanceUID())' in panel
    assert re.search(r'if sameStudy == false \{\s*viewer\.blendingResample\?\.isEnabled = false', panel), 'Resample lost its study rule'

# The selectors of the view, which plug-ins send one image at a time.
view = (root / 'Horos/Sources/DCMView+WindowLevel.swift').read_text(encoding='utf-8')
for operation in ('imageArithmeticMultiplication(bV?.curDCM)', 'imageArithmeticSubtraction(bV?.curDCM, absolute: abs)'):
    assert re.search(re.escape(operation) + r'\n\s*self\.curDCM\?\.measureChangedPixels\(\)', view), f'{operation} leaves the range of the image as it was'

assert 'static let divisionBlendingType: Int32 = 13' in blending
assert re.search(r'viewer\.blendingTypeSubtract\?\.isEnabled = false\s*\(viewer\.horos_blendingTypeWindow\?\.contentView\?'
                 r'\.viewWithTag\(Int\(ViewerFusion\.divisionBlendingType\)\) as\? NSControl\)\?\.isEnabled = false', gated), \
    'division stays available between studies of other matrices'

pix = (root / 'Horos/Sources/DCMPix+Subtraction.swift').read_text(encoding='utf-8')
divide = pix[pix.index('    final func divide(by sub: DCMPix?)'):pix.index('    final func product(of')]
assert 'sub.pwidth == horos_width, sub.pheight == horos_height' in divide, 'an image of another size is divided'
assert 'ImageArithmetic.quotient(image, other, width: horos_width, height: horos_height' in divide

# Every copy of the panel has the button, which ends the sheet with type 13.
import xml.etree.ElementTree as ET
copies = sorted((root / 'Horos/Resources').glob('*.lproj/ViewerPanels.xib'))
assert copies, 'no ViewerPanels.xib'
for xib in copies:
    window = next(w for w in ET.parse(xib).getroot().iter('window') if w.find('.//button[@id="834"]') is not None)
    buttons = [b for b in window.iter('button') if b.get('tag') == '13']
    assert len(buttons) == 1, f'{xib.parent.name}: no Division button beside Multiplication'
    division = buttons[0]
    assert division.find('buttonCell').get('tag') == '13', xib.parent.name
    action = division.find('connections/action')
    assert action.get('selector') == 'endBlendingType:' and action.get('target') == '-2', xib.parent.name
    frames = {b.get('id'): b.find('rect') for b in window.iter('button')}
    row = [frames[i] for i in ('832', '833', '834', division.get('id'))]
    assert len({r.get('y') for r in row}) == 1, f'{xib.parent.name}: Division is not on the row of Multiplication'
    assert [float(r.get('x')) for r in row] == sorted(float(r.get('x')) for r in row), xib.parent.name

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

start = blending.index('    /// Subtracts, multiplies or divides the series by `bc`')
combine = blending[start:blending.index('    func blend(withViewer', start)]
start = blending.index('        case 2:\n            // Image subtraction')
cases = blending[start:blending.index('        case 4,', start)]
modifiers = re.search(r'\n( *let modifiers = [^\n]*\n)', blending[blending.index('    func blend(withViewer'):]).group(1)


def compiled(path):
    """The file without the imports of the modules it is compiled into one with."""
    return re.sub(r'^import IsiX\w+\n', '', (root / path).read_text(encoding='utf-8'), flags=re.M)


PROBE = r'''
import AppKit

var failures: Int32 = 0
func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition { failures += 1; FileHandle.standardError.write(Data("FAIL: \(message) (line \(line))\n".utf8)) }
}

struct PreferenceKey<Value> { let name: String }
enum ViewerPreferences {
    static let parallelPlaneTolerance = PreferenceKey<Float>(name: "PARALLELPLANETOLERANCE")
    static let useFrameofReferenceUID = PreferenceKey<Bool>(name: "UseFrameofReferenceUID")
}
protocol PreferenceStore { subscript(key: PreferenceKey<Float>) -> Float { get }; subscript(key: PreferenceKey<Bool>) -> Bool { get } }
struct Preferences: PreferenceStore { subscript(key: PreferenceKey<Float>) -> Float { 0.01 }; subscript(key: PreferenceKey<Bool>) -> Bool { true } }

/// The questions: what they said, and whether a pixel had changed by then.
@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1, alternateResponse = 0
    static var answer = 1, asked: [String] = []
    static var watch: () -> Void = {}
    @discardableResult static func runCritical(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        asked.append(message ?? ""); watch(); return answer
    }
}
enum SliceSynchronizer {
    static let manualPlaneTolerance: Float = 0.78
    static func angle(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { PlaneGeometry.angle([a.x, a.y, a.z], [b.x, b.y, b.z]) }
}
enum ViewerReferenceLines {
    static func sameThreeDWorld(destinationFrame: String?, sourceFrame: String?, destinationStudy: String?, sourceStudy: String?, useFrameOfReference: Bool) -> Bool {
        destinationStudy == sourceStudy && (!useFrameOfReference || destinationFrame == sourceFrame)
    }
}
@MainActor enum ViewerAnatomicalSync {
    static var aligned: [Int?]?
    static func levels(of viewer: ViewerController, in other: ViewerController) -> [Int?]? { aligned }
}
extension Notification.Name { static let OsirixUpdateVolumeData = Notification.Name("OsirixUpdateVolumeDataNotification") }
/// The notices that the volume changed: the time each is of, and what is read when it comes.
@MainActor enum Notices {
    static var viewer: ViewerController?, times: [Int] = [], minima: [Float] = [], shownBefore = true
}
@MainActor func postViewerNotification(_ name: Notification.Name, _ object: Any?, _ userInfo: [AnyHashable: Any]? = nil) {
    guard let viewer = Notices.viewer, let time = viewer.lists.firstIndex(where: { $0 === object as AnyObject? }) else { check(false, "a notice of no list of the viewer"); return }
    Notices.times.append(time)
    Notices.minima.append(viewer.phases[time][0].minValueOfSeries)
    if ViewerROISetPixels.measured != 1 || viewer.redrawn != 1 { Notices.shownBefore = false }
}
@MainActor enum ViewerROISetPixels { static var measured = 0; static func recomputeROIs(in viewer: ViewerController) { measured += 1 } }
final class Event { var modifierFlags: NSEvent.ModifierFlags = [] }
@MainActor final class NSApplication { static let shared = NSApplication(); var currentEvent: Event? = Event() }

/// An axial image of `size` x 1 pixels of one value: pixels of `spacing` mm from `left`, turned by `turn` in the plane.
final class DCMPix {
    let z: Float, pwidth: Int, pheight = 1
    var frameofReferenceUID: String! = "9", imageType: String! = "", sliceThickness = 5.0
    var sliceLocation: Double { Double(z) }
    /// A sagittal plane at x = -z, its rows along the z of the patient.
    var isSagittal = false
    /// The database row, which a copy keeps.
    var file = NSObject()
    var sliceInterval: Double { series!.images.count > 1 ? Double(abs(series!.images[1].z - series!.images[0].z)) : 0 }
    let fImage: UnsafeMutablePointer<Float>!
    /// As in the application: a product and a quotient have none, a difference keeps its own.
    var calculatedUnit: String?
    // The range as DCMPix keeps it: measured once, and found once for the series.
    weak var series: Series?
    var seriesList: NSArray? { series?.images as NSArray? }
    private var full: (level: Float, width: Float)?, minimum: Float?, maximum: Float?
    func computePixMinPixMax() { full = ImageWindow.full(fImage, count: pwidth, isRGB: false) }
    var range: (level: Float, width: Float) { if full == nil { computePixMinPixMax() }; return full! }
    var minValueOfSeries: Float {
        get {
            if minimum == nil {
                let found = series!.images.map { $0.range.level - $0.range.width / 2 }.min()!
                for pix in series!.images { pix.minimum = found }
            }
            return minimum!
        }
        set { minimum = newValue == 0 ? nil : newValue }
    }
    var maxValueOfSeries: Float {
        get {
            if maximum == nil {
                let found = series!.images.map { $0.range.level + $0.range.width / 2 }.max()!
                for pix in series!.images { pix.maximum = found }
            }
            return maximum!
        }
        set { maximum = newValue == 0 ? nil : newValue }
    }
    var changes = 0, has8bits = true, spacing: Float = 1, left: Float = 0, turn: Float = 0
    init(_ value: Float, at z: Float, size: Int = 2) {
        self.z = z; pwidth = size
        fImage = .allocate(capacity: size); fImage.initialize(repeating: value, count: size)
    }
    /// Another image of the pixels of `image`.
    init(sharing image: DCMPix, at z: Float) { self.z = z; pwidth = image.pwidth; fImage = image.fImage }
    var value: Float { fImage[pwidth - 1] }
    func orientation(_ out: UnsafeMutablePointer<Float>) {
        for i in 0..<9 { out[i] = i % 4 == 0 ? 1 : 0 }
        if isSagittal { out[0] = 0; out[2] = 1; out[6] = -1; out[8] = 0 }
    }
    func convertX(_ x: Float, pixY y: Float, toDICOMCoords d: UnsafeMutablePointer<Float>) {
        if isSagittal { d[0] = -z; d[1] = spacing * y; d[2] = left + spacing * x; return }
        d[0] = left + spacing * (x * cos(turn) - y * sin(turn)); d[1] = spacing * (x * sin(turn) + y * cos(turn)); d[2] = z
    }
    func kill8bitsImage() { has8bits = false }
    var edited = false
    func pixelsWereEdited() { edited = true }
    private func change(_ other: DCMPix, _ f: (Float, Float) -> Float) {
        guard other.pwidth == pwidth else { return }
        changes += 1
        for i in 0..<pwidth { fImage[i] = f(fImage[i], other.fImage[i]) }
    }
    func imageArithmeticSubtraction(_ other: DCMPix!, absolute: Bool) { change(other) { absolute ? abs($0 - $1) : $0 - $1 } }
    func imageArithmeticMultiplication(_ other: DCMPix!) { change(other, *); calculatedUnit = "" }
    func divide(by other: DCMPix?) { change(other!, /); calculatedUnit = "" }
}
/// The images of one time.
final class Series { let images: [DCMPix]; init(_ images: [DCMPix]) { self.images = images } }
final class DCMView {
    weak var viewer: ViewerController?
    @MainActor func imageObj() -> NSObject? { viewer.map { $0.phases[Int($0.horos_curMovieIndex)][curImage].file } }
    var curDCM: DCMPix?, curImage = 0, syncSeriesIndex = -1, syncRelativeDiff: Float = 0, fullRange = false
    func setWLWW(_ wl: Float, _ ww: Float) { fullRange = wl == 0 && ww == 0 }
    func setIndex(_ index: Int) { curImage = index }
    func sendSyncMessage(_ inc: Int) {}
}
@MainActor final class ViewerController {
    var phases: [[DCMPix]]
    private(set) var lists: [NSObject] = [], series: [Series] = []
    func horos_pixList(at index: Int) -> NSObject? { lists[index] }
    var horos_curMovieIndex: Int16 = 0
    let horos_imageView: DCMView? = DCMView()
    var study = "1", registered: ViewerController?, resampled: ViewerController?, resamplings = 0, redrawn = 0
    /// The phase and the image on the screen.
    init(_ phases: [[DCMPix]], phase: Int = 0, image: Int = 0) {
        self.phases = phases
        horos_curMovieIndex = Int16(phase)
        horos_imageView?.viewer = self
        take(phases, showing: image)
    }
    private func take(_ phases: [[DCMPix]], showing image: Int) {
        self.phases = phases
        lists = phases.map { _ in NSObject() }; series = phases.map(Series.init)
        for one in series { for pix in one.images { pix.series = one } }
        horos_imageView?.curImage = image; horos_imageView?.curDCM = phases[Int(horos_curMovieIndex)][image]
    }
    /// As the application's volume check: without the first or last image when it alone has another matrix, copies of the others, the first one shown.
    func dropEndSlice() -> Bool {
        func odd(_ images: [DCMPix]) -> Int? {
            let places = images.indices.filter { images[$0].pwidth != images[images.count / 2].pwidth }
            return places.count == 1 && images.count > 5 && [0, images.count - 1].contains(places[0]) ? places[0] : nil
        }
        guard let place = odd(phases[0]), phases.allSatisfy({ odd($0) == place }) else { return false }
        take(phases.map { images in
            images.indices.filter { $0 != place }.map { index in
                let copy = DCMPix(images[index].value, at: images[index].z, size: images[index].pwidth)
                copy.file = images[index].file
                return copy
            }
        }, showing: 0)
        return true
    }
    func setImage(_ file: NSObject?) {
        guard let place = phases[Int(horos_curMovieIndex)].firstIndex(where: { $0.file === file }) else { return }
        horos_imageView?.curImage = place; horos_imageView?.curDCM = phases[Int(horos_curMovieIndex)][place]
    }
    convenience init(_ values: [Float], at positions: [Float], size: Int = 2, image: Int = 0) {
        self.init([zip(values, positions).map { DCMPix($0, at: $1, size: size) }], image: image)
    }
    var horos_movieCount: Int { phases.count }
    func maxMovieIndex() -> Int { phases.count }
    func horos_pixArray(_ index: Int) -> [DCMPix] { phases[index] }
    func imageView() -> DCMView? { horos_imageView }
    func registeredViewer() -> ViewerController? { registered }
    func studyInstanceUID() -> String! { study }
    /// The window of the resampled series opens on its first image, and this viewer follows it.
    func resampleSeries(_ other: ViewerController?, rescale: Bool) -> ViewerController? {
        resamplings += 1
        _ = (dropEndSlice(), other?.dropEndSlice())
        if resampled != nil { horos_imageView?.curImage = 0 }
        return resampled
    }
    func adjustSlider() {}
    func checkEverythingLoaded() {}
    /// Turns a descending stack, as the application's does.
    @discardableResult func computeInterval() -> Float {
        phases = phases.map { $0.first!.z > $0.last!.z ? $0.reversed() : $0 }
        return 0
    }
    func updateImage(_ sender: Any?) { redrawn += 1 }
    func setWindowTitle(_ sender: Any?) {}
    /// Of the images from the lowest to the highest, whatever their order.
    var values: [[Float]] { phases.map { $0.sorted { $0.z < $1.z }.map(\.value) } }
}
@MainActor struct SeriesVolumeCheck {
    let viewer: ViewerController
    func dropEndSlice() -> Bool { viewer.dropEndSlice() }
}
@MainActor final class ViewerFusion {
    static let divisionBlendingType: Int32 = 13
    let viewer: ViewerController, preferences: any PreferenceStore = Preferences()
    init(_ viewer: ViewerController) { self.viewer = viewer }
COMBINE
    func blend(withViewer bc: ViewerController!, blendingType: Int32) {
MODIFIERS
        switch blendingType {
CASES
        default: break
        }
    }
}

let subtraction: Int32 = 2, multiplication: Int32 = 3, division: Int32 = 13
/// Combines, and answers the values of the viewer; `asks` is how many questions come, before any pixel changes.
@MainActor func combined(_ a: ViewerController, _ b: ViewerController, _ type: Int32 = subtraction, answer: Int = 1, asks: Int = 0,
                         keys: NSEvent.ModifierFlags = [], line: Int = #line) -> [[Float]] {
    let before = a.values, operand = b.values, phase = a.horos_curMovieIndex, image = a.horos_imageView?.curImage
    HorosAlertPanel.asked = []; HorosAlertPanel.answer = answer
    HorosAlertPanel.watch = { check(a.values == before, "a pixel changed before the answer", line: line) }
    NSApplication.shared.currentEvent?.modifierFlags = keys
    ViewerROISetPixels.measured = 0; a.redrawn = 0; a.horos_imageView?.fullRange = false
    Notices.viewer = a; Notices.times = []; Notices.minima = []; Notices.shownBefore = true
    // Read before, as the annotations of a PET, an export or a 3D window do.
    for time in a.phases { _ = (time[0].minValueOfSeries, time[0].maxValueOfSeries) }
    ViewerFusion(a).blend(withViewer: b, blendingType: type)
    check(HorosAlertPanel.asked.count == asks, "\(HorosAlertPanel.asked.count) questions, not \(asks): \(HorosAlertPanel.asked)", line: line)
    check(b.values == operand, "the other series changed", line: line)
    check(a.horos_curMovieIndex == phase && a.horos_imageView?.curImage == image, "the viewer shows another image than before", line: line)
    let changed = a.phases.joined().filter { $0.changes > 0 }
    check(changed.allSatisfy { $0.changes == 1 && !$0.has8bits }, "an image changed more than once, or keeps its former picture", line: line)
    check((a.redrawn == 1 && ViewerROISetPixels.measured == 1) == !changed.isEmpty, "the views and the ROIs do not follow the pixels", line: line)
    // An image of one value v has the full range v to v + 20 (ImageWindow.full).
    let ranges = a.phases.map { time in (time.map(\.value).min()!, time.map(\.value).max()! + 20) }
    func same(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 0.01 }
    if a.phases.joined().allSatisfy({ pix in (0..<pix.pwidth).allSatisfy { pix.fImage[$0] == pix.value } }) {
        for (time, range) in zip(a.phases, ranges) {
            check(time.allSatisfy { same($0.minValueOfSeries, range.0) && same($0.maxValueOfSeries, range.1) },
                  "the range of the series is \(time[0].minValueOfSeries) to \(time[0].maxValueOfSeries), not \(range)", line: line)
        }
        check(zip(Notices.minima, Notices.times).allSatisfy { same($0, ranges[$1].0) }, "the windows are told before the range is that of the result", line: line)
    }
    check(Notices.times == a.phases.indices.filter { a.phases[$0].contains { $0.changes > 0 } }, "the windows are told of the times \(Notices.times)", line: line)
    check(Notices.shownBefore, "the windows are told before the viewer shows the result", line: line)
    a.phases.joined().forEach { $0.changes = 0; $0.has8bits = true }
    check(a.horos_imageView?.fullRange == (type == division && !changed.isEmpty), "the window is wrong for the result", line: line)
    return a.values
}

let positions: [Float] = [0, 5, 10, 15, 20]
@MainActor func base() -> ViewerController { ViewerController([10, 20, 30, 40, 50], at: positions, image: 1) }

@MainActor func run() {
    // One study, nothing synchronized: the other window stays on its third image. Its images go the other way.
    let other = ViewerController([5, 4, 3, 2, 1], at: positions.reversed(), image: 2)
    let expected: [[Float]] = [[9, 18, 27, 36, 45]]
    check(base().values[0].map { $0 - other.horos_imageView!.curDCM!.value } != expected[0], "the case does not tell the image on the screen from the one at the position")
    check(combined(base(), other) == expected, "the images are not combined by position")
    check(combined(base(), other, multiplication) == [[10, 40, 90, 160, 250]], "the multiplication is not by position")
    check(combined(base(), other, division) == [[10, 10, 10, 10, 10]], "the division is not by position")
    check(combined(ViewerController([1, 1], at: [0, 5]), ViewerController([4, 9], at: [0, 5]), keys: .option) == [[3, 8]], "Option does not give the absolute difference")
    check(combined(ViewerController([1, 1], at: [0, 5]), ViewerController([4, 9], at: [0, 5])) == [[-3, -8]], "the difference has no sign")

    // Images that share their pixels change once, and all lose the unit of a ratio; a difference keeps it.
    for (type, value, unit) in [(subtraction, 18, nil), (multiplication, 40, ""), (division, 10, "")] as [(Int32, Float, String?)] {
        let pixels = DCMPix(20, at: 0), sharing = ViewerController([[pixels, DCMPix(sharing: pixels, at: 5)]])
        check(combined(sharing, ViewerController([2, 2], at: [0, 5]), type) == [[value, value]], "images that share their pixels changed twice")
        check(sharing.phases[0].allSatisfy { $0.calculatedUnit == unit }, "images that share their pixels are in the units \(sharing.phases[0].map(\.calculatedUnit))")
    }

    // A 16-bit export of a difference takes its encoding from the range of the result: its negative values stay.
    let first = ViewerController([10, 20], at: [0, 5]), second = ViewerController([13, 520], at: [0, 5])
    check(CaptureRaster.SixteenBitEncoding(minimumOfSeries: first.phases[0][0].minValueOfSeries).offset == 0, "the case does not read the range before")
    check(combined(first, second) == [[-3, -500]], "the difference has no sign")
    check(CaptureRaster.SixteenBitEncoding(minimumOfSeries: first.phases[0][0].minValueOfSeries).offset == -1024, "the export of a difference drops its negative values")
    // One image alone, as -[DCMView subtract:] changes it: its range and its series'.
    let alone = first.phases[0][1]
    alone.fImage[0] = -2000; alone.fImage[1] = -2000
    alone.measureChangedPixels()
    check(first.phases[0][0].minValueOfSeries == -2000 && CaptureRaster.SixteenBitEncoding(minimumOfSeries: alone.minValueOfSeries).isSigned, "the range of the series is that of before")

    // Images with nothing at their position: how many is said first; Cancel leaves the series, going on leaves them.
    let shorter = ViewerController([1, 2, 3], at: [5, 10, 15])
    check(combined(base(), shorter, answer: 0, asks: 1) == base().values, "Cancel changed the series")
    check(HorosAlertPanel.asked.first?.contains("2 of the 5 images") == true, "the images without a pair are not counted: \(HorosAlertPanel.asked)")
    check(combined(base(), shorter, asks: 1) == [[10, 19, 28, 37, 50]], "an image without a pair changed, or one with a pair did not")
    check(combined(base(), ViewerController([1, 2], at: [100, 105]), asks: 1) == base().values, "series with no position in common were combined")

    // Two studies that cannot be related, and one study in two frames of reference: in order, once agreed; refused with other numbers of images.
    for (study, frame) in [("2", "9"), ("1", "8")] {
        func apart(_ viewer: ViewerController) -> ViewerController {
            viewer.study = study; viewer.phases.joined().forEach { $0.frameofReferenceUID = frame }; return viewer
        }
        let follow = apart(ViewerController([5, 4, 3, 2, 1], at: positions.map { $0 + 300 }, image: 2))
        check(combined(base(), follow, answer: 0, asks: 1) == base().values, "Cancel changed the series")
        check(combined(base(), follow, asks: 1) == [[5, 16, 27, 38, 49]], "the images are not combined in order")
        check(combined(base(), apart(ViewerController([1, 2], at: [0, 5])), asks: 1) == base().values, "series of other numbers of images were combined in order")
        // Registered, by either of the two: by position, with no question.
        let registered = apart(ViewerController([5, 4, 3, 2, 1], at: positions.reversed()))
        let first = base(); first.registered = registered
        check(combined(first, registered) == expected, "registered series are not combined by position")
        let second = base(); registered.registered = second
        check(combined(second, registered) == expected, "registered series are not combined by position")
        // Locked by hand, 300 mm apart.
        let locked = base(), partner = apart(ViewerController([5, 4, 3, 2, 1], at: positions.map { $0 + 300 }.reversed()))
        locked.horos_imageView?.syncSeriesIndex = 0; partner.horos_imageView?.syncSeriesIndex = 0; partner.horos_imageView?.syncRelativeDiff = 300
        check(combined(locked, partner) == expected, "series locked by hand are not combined at the offset of the lock")
        // Aligned by anatomy.
        ViewerAnatomicalSync.aligned = [4, 3, 2, 1, nil]
        check(combined(base(), follow, asks: 1) == [[9, 18, 27, 36, 50]], "series aligned by anatomy are not combined by their levels")
        ViewerAnatomicalSync.aligned = nil
    }

    // Control: in order, whatever their positions, as many as both have. Another matrix: resampled, in order.
    check(combined(base(), other, keys: .control) == [[5, 16, 27, 38, 49]], "Control does not combine the images in order")
    check(combined(base(), shorter, keys: .control) == [[9, 18, 27, 40, 50]], "Control does not combine as many as both have")
    let resized = base(), large = ViewerController([1, 1, 1, 1, 1], at: positions, size: 4)
    check(combined(resized, large) == base().values, "a resampling that could not be done changed the series")
    resized.resampled = ViewerController([1, 2, 3, 4, 5], at: positions)
    check(combined(resized, large) == [[9, 18, 27, 36, 45]], "a series of another matrix is not resampled onto this one")
    check(combined(resized, large, keys: .control) == [[8, 16, 24, 32, 40]], "Control does not resample a series of another matrix")

    // The images it does not reach keep their values, and are counted before the resampling, with Control as well.
    for keys in [[], .control] as [NSEvent.ModifierFlags] {
        let part = base(), short = ViewerController([1, 2, 3], at: [5, 10, 15], size: 4)
        part.resampled = ViewerController([-1000, 2, 3, 4, -1000], at: positions)
        check(combined(part, short, answer: 0, asks: 1, keys: keys) == base().values && part.resamplings == 0, "Cancel resampled a series of another matrix")
        check(HorosAlertPanel.asked.first?.contains("2 of the 5 images") == true, "the images it does not reach are not counted: \(HorosAlertPanel.asked)")
        check(combined(part, short, asks: 1, keys: keys) == [[10, 18, 27, 36, 50]], "an image it does not reach took the background")
        check(combined(part, ViewerController([1, 2], at: [100, 105], size: 4), asks: 1, keys: keys) == [[10, 18, 27, 36, 50]] && part.resamplings == 1,
              "a series of another matrix that reaches no image was resampled")
    }
    // Inside an image, the pixels it does not reach keep theirs: of another matrix, and of the same one on another grid.
    for size in [2, 4] {
        let wide = ViewerController([10, 20], at: [0, 5], size: 4), narrow = ViewerController([1, 1], at: [0, 5], size: size)
        for pix in narrow.phases[0] { pix.spacing = size == 2 ? 1 : 0.6; pix.left = 1 }
        let onto = ViewerController([1, 2], at: [0, 5], size: 4)
        for pix in onto.phases[0] { pix.fImage[0] = -1000; pix.fImage[3] = -1000 }
        wide.resampled = onto
        _ = combined(wide, narrow)
        let rows = wide.phases[0].map { pix in (0..<4).map { pix.fImage[$0] } }
        check(rows == [[10, 9, 9, 10], [20, 18, 18, 20]], "pixels outside the other series (\(size) columns) took the background: \(rows)")
    }
    // Planes that cross those of the viewer reach every image, whatever their positions.
    let crossed = base(), sagittal = ViewerController([1, 1, 1], at: [-2, -1, 0], size: 22)
    for pix in sagittal.phases[0] { pix.isSagittal = true; pix.left = -1 }
    crossed.resampled = ViewerController([1, 2, 3, 4, 5], at: positions)
    check(combined(crossed, sagittal) == expected, "a series in another plane is not resampled")
    // A descending stack, which the resampling turns: each image still takes the one at its position.
    let descending = ViewerController([30, 20, 10], at: [10, 5, 0], image: 1)
    descending.resampled = ViewerController([1, 2, 3], at: [0, 5, 10])
    check(combined(descending, ViewerController([1, 1, 1], at: [0, 5, 10], size: 4)) == [[9, 18, 27]], "a stack the resampling turns is combined in its former order")

    // A scout of another matrix before the first image or after the last, on the screen or not: each image takes
    // the one at its position, and the images shown afterwards are those that changed.
    for scoutPlace in [0, 5] {
        let level: Float = scoutPlace == 0 ? -50 : 70
        for shown in 0..<6 {
            for keys in [[], .control] as [NSEvent.ModifierFlags] {
                func scouted() -> ViewerController {
                    var images = zip([10, 20, 30, 40, 50] as [Float], positions).map { DCMPix($0, at: $1) }
                    images.insert(DCMPix(7, at: level, size: 3), at: scoutPlace)
                    return ViewerController([images], image: shown)
                }
                /// The viewer combined with `other`, with no question, on the image it showed.
                func subtracted(_ other: ViewerController, onto resampled: ViewerController?) -> ViewerController {
                    let own = scouted(), file = own.horos_imageView?.imageObj()
                    own.resampled = resampled
                    HorosAlertPanel.asked = []; HorosAlertPanel.watch = {}; Notices.viewer = own
                    NSApplication.shared.currentEvent?.modifierFlags = keys
                    ViewerFusion(own).blend(withViewer: other, blendingType: subtraction)
                    check(HorosAlertPanel.asked.isEmpty, "a scout at \(scoutPlace) is asked about: \(HorosAlertPanel.asked)")
                    check(shown == scoutPlace ? own.horos_imageView?.curImage == 0 : own.horos_imageView?.imageObj() === file, "another image is shown without the scout at \(scoutPlace)")
                    return own
                }
                let large = ViewerController([1, 1, 1, 1, 1], at: positions, size: 4)
                let onto = subtracted(large, onto: ViewerController([1, 2, 3, 4, 5], at: positions))
                check(onto.values == expected && onto.resamplings == 1, "with a scout at \(scoutPlace), image \(shown) shown, the images shown are \(onto.values)")
                // The scout alone has another matrix: found from the screen, or from the image it is paired with.
                guard keys.isEmpty else { continue }
                let alike = shown == scoutPlace ? ViewerController([1, 2, 3, 4, 5], at: positions) : ViewerController([1, 2, 3, 4, 5, 9], at: positions + [level])
                let plain = subtracted(alike, onto: nil)
                check(plain.values == expected && plain.resamplings == 0, "a scout at \(scoutPlace), image \(shown) shown, had series of one grid resampled: \(plain.values)")
            }
        }
    }

    // One matrix on another grid: another pixel size, another origin in the plane, turned in the plane.
    let grids: [(String, (DCMPix) -> Void)] = [("pixel size", { $0.spacing = 1.5 }), ("origin", { $0.left = 0.3 }), ("rotation", { $0.turn = 0.2 })]
    for (what, change) in grids {
        func regridded(_ viewer: ViewerController) -> ViewerController { viewer.phases.joined().forEach(change); return viewer }
        // One study: resampled, with no question, whatever the order of its images; as it is, only with Control.
        let onto = base()
        onto.resampled = ViewerController([1, 2, 3, 4, 5], at: positions)
        check(combined(onto, regridded(ViewerController([50, 40, 30, 20, 10], at: positions.reversed()))) == expected && onto.resamplings == 1,
              "another \(what) within a study is not resampled")
        let kept = base()
        check(combined(kept, regridded(ViewerController([5, 4, 3, 2, 1], at: positions.reversed()))) == base().values && kept.resamplings == 1,
              "a resampling that could not be done (\(what)) changed the series")
        check(combined(base(), regridded(ViewerController([1, 2, 3, 4, 5], at: positions)), keys: .control) == expected, "Control does not combine the images as they are")
        // The images with nothing at their position keep their values, whatever the resampling puts there; Cancel comes before it.
        let part = base()
        part.resampled = ViewerController([-1000, 2, 3, 4, -1000], at: positions)
        check(combined(part, regridded(ViewerController([1, 2, 3], at: [5, 10, 15])), answer: 0, asks: 1) == base().values && part.resamplings == 0, "Cancel resampled the series")
        check(combined(part, regridded(ViewerController([1, 2, 3], at: [5, 10, 15])), asks: 1) == [[10, 18, 27, 36, 50]], "an image with nothing at its position took the resampled one")
        // A series of one image has nothing beside its plane: resampled onto it alone, asked elsewhere.
        let only = ViewerController([10], at: [0])
        only.resampled = ViewerController([1], at: [0])
        check(combined(only, regridded(ViewerController([2], at: [2])), answer: 0, asks: 1) == [[10]], "Cancel changed the only image")
        check(combined(only, regridded(ViewerController([2], at: [2])), asks: 1) == [[8]] && only.resamplings == 0, "an only image was resampled beside its plane")
        check(combined(ViewerController([10], at: [0]), ViewerController([2], at: [2])) == [[8]], "an only image on the same grid is asked about")
        only.phases[0][0].fImage[1] = 10; only.phases[0][0].changes = 0
        check(combined(only, regridded(ViewerController([2], at: [0]))) == [[9]] && only.resamplings == 1, "an only image is not resampled onto its plane")
        // Between studies: locked by hand, and unrelated, one question; Cancel changes nothing.
        for locks in [true, false] {
            let own = base(), other = regridded(ViewerController([1, 2, 3, 4, 5], at: positions.map { $0 + 300 }))
            other.study = "2"
            if locks {
                own.horos_imageView?.syncSeriesIndex = 0; other.horos_imageView?.syncSeriesIndex = 0; other.horos_imageView?.syncRelativeDiff = 300
            }
            check(combined(own, other, answer: 0, asks: 1) == base().values, "Cancel changed the series")
            check(HorosAlertPanel.asked.first?.contains("not at the same points of the patient") == true, "another \(what) between studies is not said: \(HorosAlertPanel.asked)")
            check(combined(own, other, asks: 1) == expected && own.resamplings == 0, "the images are not combined as they are, once agreed")
        }
    }

    // 4D: three times of two images, the second time on the screen.
    func times(_ values: [Float], shown: Int = 1, size: Int = 2) -> ViewerController {
        ViewerController(values.map { [DCMPix($0, at: 0, size: size), DCMPix($0 + 1, at: 5, size: size)] }, phase: shown, image: 1)
    }
    let baseline = ViewerController([100, 101], at: [0, 5])
    check(combined(times([200, 300, 400]), baseline) == [[100, 100], [200, 200], [300, 300]], "the subtraction does not take every time")
    check(combined(times([1, 2, 3]), ViewerController([2, 4], at: [0, 5]), multiplication) == [[2, 8], [4, 12], [6, 16]], "the multiplication does not take every time")
    check(combined(times([200, 300, 400]), ViewerController([100, 1], at: [0, 5]), division) == [[2, 201], [3, 301], [4, 401]], "the division does not take every time")
    check(combined(times([200, 300, 400]), times([10, 20, 30], shown: 0)) == [[190, 190], [280, 280], [370, 370]], "each time is not combined with the one of its number")
    check(combined(times([200, 300, 400]), times([10, 20, 30], shown: 0), keys: .control) == [[190, 190], [280, 280], [370, 370]], "Control does not take every time")
    check(combined(times([200, 300, 400]), times([10, 20]), asks: 1) == times([200, 300, 400]).values, "series of 3 and 2 times were combined")
    // Images left out are counted over every time.
    check(combined(times([200, 300, 400]), ViewerController([100], at: [0]), asks: 1) == [[100, 201], [200, 301], [300, 401]], "an image without a pair changed")
    check(HorosAlertPanel.asked.first?.contains("3 of the 6 images") == true, "the images without a pair: \(HorosAlertPanel.asked)")
    // A viewer of one time takes the one on the screen of the other.
    check(combined(ViewerController([200, 201], at: [0, 5]), times([10, 20, 30], shown: 2)) == [[170, 170]], "a viewer of one time does not take the time on the screen")
    // Another matrix: one time is resampled for all; several are refused.
    let dynamic = times([200, 300, 400])
    dynamic.resampled = baseline
    check(combined(dynamic, times([1, 2, 3], size: 4), asks: 1) == times([200, 300, 400]).values, "one resampled time was combined with the times of a 4D series")
    check(combined(dynamic, ViewerController([1, 1], at: [0, 5], size: 4)) == [[100, 100], [200, 200], [300, 300]], "the resampled series is not combined with every time")
    // The same on another grid.
    let shifted = times([200, 300, 400]), several = times([1, 2, 3]), single = ViewerController([1, 1], at: [0, 5])
    shifted.resampled = baseline
    (several.phases + single.phases).joined().forEach { $0.left = 0.3 }
    check(combined(shifted, several, asks: 1) == times([200, 300, 400]).values && shifted.resamplings == 0, "4D series on two grids were combined")
    check(combined(shifted, single) == [[100, 100], [200, 200], [300, 300]], "the series resampled onto the grid is not combined with every time")
}
MainActor.assumeIsolated { run() }
exit(failures == 0 ? 0 : 1)
'''.replace('COMBINE', combine).replace('MODIFIERS', modifiers).replace('CASES', cases)

with tempfile.TemporaryDirectory() as work:
    sources = {'main.swift': PROBE}
    for path in ('Horos/Sources/ViewerSeriesArithmetic.swift', 'Horos/Sources/ViewerChangedPixels.swift',
                 'Modules/IsiXImaging/Sources/BufferOperations/ImageWindow.swift', 'Modules/IsiXImaging/Sources/ViewCapture/CaptureRaster.swift',
                 'Modules/IsiXImaging/Sources/ViewCapture/ViewCaptureRequest.swift', 'Modules/IsiXImaging/Sources/ViewerFusion/SeriesImagePairing.swift',
                 'Modules/IsiXImaging/Sources/ViewerFusion/SeriesField.swift',
                 'Modules/IsiXImaging/Sources/ViewGeometry/PlaneGeometry.swift'):
        sources[Path(path).name] = compiled(path)
    for name, text in sources.items():
        (Path(work) / name).write_text(text, encoding='utf-8')
    guard = root / 'Horos/Sources/FourDSeriesGuard.swift'
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', *(str(Path(work) / name) for name in sources), str(guard),
                            '-o', str(Path(work) / 'probe')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not build:\n' + built.stderr[-5000:])
    ran = subprocess.run([str(Path(work) / 'probe')], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        sys.exit(ran.stderr or 'FAIL: the probe stopped with %d' % ran.returncode)
print('PASS: subtraction, multiplication and division pair the images by position, ask before pairing them in order or on two grids, and resample other matrices and grids within a study, but for what the other series does not reach; '
      f'the Division button ends the sheet with type 13 in {len(copies)} copies of ViewerPanels.xib')
