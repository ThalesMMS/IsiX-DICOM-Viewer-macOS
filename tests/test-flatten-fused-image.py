#!/usr/bin/env python3
"""Flatten Fused Image: a new viewer with the image and the series fused over it in one.

The action (FusedImageFlattening.swift) and the merge (DCMPix+Geometry.swift) are
compiled from the sources with the real IsiXImaging, and the real renderer of
the views (PlanarHostRenderer), and run over doubles of the view and of the image:

* images of one scale are merged by their values, the fused one over the other
  but for its own background, each at the shade its own window gave it: those of
  the image shown stay, with its window;
* a PET over a CT becomes the colour picture the view shows, every pixel of it
  made of both, one for each pixel of the CT and as wide as the two series;
* the viewer closes once the new one is open, and stays without it;
* an image past the end of the fused series, whose layer is not drawn, is
  flattened alone, in the size of those that have one: the fused
  view stays on its last slice, of another place;
* the DICOM overlays of both images, as the side marker of each radiograph, are
  over the same pixels in the new one, also where the fused one is moved, turned,
  flipped or scaled, and are shown or not as the preference says; those of a
  fused series that is not drawn are left out;
* a colour image, or a colour series fused over it, is not rendered turned and
  scaled: the command is off in the menu, and the action, sent all the same,
  ends in an alert with the viewer open and on the image it showed.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import isix_modules
import process_graph_stand_in

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'


def text(name):
    return (SOURCES / name).read_text(encoding='utf-8')


def method(source, signature):
    """A method of a type, from its signature to the brace that closes it."""
    start = source.index(signature)
    return source[start:source.index('\n    }\n', start) + 7]


menu = text('DCMView+ROIEditing.swift')
menu = menu[menu.index('NSSelectorFromString("mergeFusedImages:")'):]
assert 'valid = FusedImageFlattening(view: self).isPossible\n' in menu[:menu.index('} else if')], 'the menu offers to flatten images that cannot be merged'

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

FLATTEN = r'''
import AppKit
import Accelerate
import IsiXImaging

/// An image of one value but for its first pixels, rendered as it is.
final class DCMPix: NSObject {
    var modalityString: String?, rescaleType: String?, suvConverted = false
    var fixedWindow = false, shutterEnabled = true, place: [Float] = []
    func setFixed8bitsWLWW(_ fixed: Bool) { fixedWindow = fixed }
    var pwidth: Int, pheight: Int
    /// Other pixels have none of the overlays of the former ones, unless they are the same moved.
    var fImage: UnsafeMutablePointer<Float>! { didSet { overlayLayer = nil } }
    var overlayLayer: OverlayLayer?
    func relocatePixels(to address: UnsafeMutablePointer<Float>) {
        let overlays = overlayLayer
        fImage = address
        overlayLayer = overlays
    }
    // What the rendering reads.
    var horos_width: Int { pwidth }
    var horos_height: Int { pheight }
    var horos_pixelSpacingX = 1.0, pixelSpacingX = 1.0, pixelSpacingY = 1.0, horos_pixelRatio = 1.0, originIsFirstPixelCentre = true
    var maxValueOfSeries: Float = 0, fullwl: Float = 0, fullww: Float = 0, displayInverted = false
    var shutterRect = NSRect.zero, horos_shutterRect = NSRect.zero, horos_shutterCircular = NSPoint.zero, horos_shutterCircular_radius = 0
    var shutterPolygonal: UnsafeMutablePointer<NSPoint>?, horos_shutterPolygonalSize = 0
    func computefImage() -> UnsafeMutablePointer<Float>? { fImage }
    func imageWithOverlays() -> UnsafeMutablePointer<Float>? { nil }
    func orientationCorrected(_ v: inout [Float], rotation: Float, xFlipped: Bool, yFlipped: Bool) {}
    func setOrientation(_ v: inout [Float]) {}
    var wl: Float = 40, ww: Float = 400, minValueOfSeries: Float = -1000, isRGB = false, owns = true
    let name: String
    init(_ name: String, side: Int, _ value: Float, first: [Float] = []) {
        self.name = name
        (pwidth, pheight) = (side, side)
        fImage = .allocate(capacity: side * side)
        fImage.initialize(repeating: value, count: side * side)
        for (i, sample) in first.enumerated() { fImage[i] = sample }
    }
    override func copy() -> Any {
        let copy = DCMPix(name, side: 1, 0)
        (copy.pwidth, copy.pheight, copy.wl, copy.ww, copy.minValueOfSeries) = (pwidth, pheight, wl, ww, minValueOfSeries)
        copy.fImage = fImage
        copy.overlayLayer = overlayLayer
        return copy
    }
    func freefImage(whenDone: Bool) { owns = whenDone }
    func imageObj() -> Any? { name }
    func convertX(_ x: Float, pixY: Float, toDICOMCoords d: inout [Float], pixelCenter: Bool) { d = [x, pixY, 0] }
    func setOrigin(_ o: inout [Float]) { place = o }
    var samples: [Float] { Array(UnsafeBufferPointer(start: fImage, count: pwidth * pheight)) }
}
extension DCMPix {
MERGE
}
/// The preference that shows the DICOM overlays.
enum DCMPixSettings { nonisolated(unsafe) static var displayDICOMOverlays = true }
/// An overlay that sets a block of the pixels of an image.
func block(_ x: Int, _ y: Int, _ side: Int, of image: Int) -> OverlayLayer {
    [UInt8](repeating: 1, count: side * side).withUnsafeBufferPointer {
        OverlayLayer([OverlayBitmap(pixels: $0.baseAddress!, rows: Int32(side), columns: Int32(side), originX: Int32(x), originY: Int32(y))],
                     width: image, height: image)!
    }
}
func pixels(_ layer: OverlayLayer?) -> Set<Int> { Set(layer.map { layer in layer.labels.indices.filter { layer.labels[$0] != 0 } } ?? []) }
/// What the action does, in its order.
nonisolated(unsafe) var events: [String] = []
@MainActor enum HorosAlertPanel {
    static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) { events.append("alert") }
}
final class Window: NSWindowController {
    override func close() { events.append("close") }
}
@MainActor final class ViewerController {
    static var made: (pixes: [DCMPix], files: [String], data: NSData)?, refuses = false
    private(set) static var postprocessed = false
    func setPostprocessed(_ value: Bool) { Self.postprocessed = value }
    static func newWindow(_ p: NSMutableArray, _ f: NSMutableArray, _ d: NSData?) -> ViewerController? {
        if refuses { return nil }
        events.append("open")
        postprocessed = false
        made = (p as! [DCMPix], f as! [String], d!)
        return ViewerController()
    }
    func propagateSettings() {}
}
@MainActor class DCMView: NSObject {
    static let horos_static_deg2rad = Double.pi / 180
    var horos_dcmPixList: NSArray, curDCM: DCMPix?, horos_blending: DCMView?
    var blending: DCMView? { horos_blending }
    var horos_syncOnLocationImpossible = false, isKeyView = true, volumicSeries = true
    var scaleValue: Float = 1, rotation: Float = 0, xFlipped = false, yFlipped = false, origin = NSPoint.zero
    /// The images over which the fused series is drawn.
    var covered = 0..<0, shown = 0
    init(_ pixes: [DCMPix]) { horos_dcmPixList = pixes as NSArray; curDCM = pixes[0] }
    func is2DViewer() -> Bool { true }
    func setIndex(_ i: Int) { shown = i; curDCM = horos_dcmPixList[i] as? DCMPix }
    func sendSyncMessage(_ inc: Int) { horos_syncOnLocationImpossible = !covered.contains(shown) }
    let window = Window(window: nil)
    func windowController() -> Any? { window }
    var dcmPixList: NSArray! { horos_dcmPixList }
    var curImage: Int { shown }

    /// Where the view shows the pixels of its image, and the colours it gives them.
    var pixelsToView = CGAffineTransform.identity, clut = Data(), hidesImage = false
    let renderer = PlanarHostRenderer(), planarSession: VolumeSession? = nil
    func convert(fromGL2NSView point: NSPoint) -> NSPoint { point.applying(pixelsToView) }
    func horosPixel(at point: NSPoint, drawnIn host: DCMView) -> NSPoint { point.applying(pixelsToView.inverted()) }
    func horosPlanarRenderer() -> PlanarHostRenderer { renderer }
    var layer: NSMutableDictionary {
        ["width": curDCM!.pwidth, "height": curDCM!.pheight, "pixels": curDCM!.samples.withUnsafeBytes { Data($0) }, "clut": clut,
         "frameIdentity": "\(curDCM!.name)/\(shown)", "level": 128, "widthWindow": 256, "viewSize": [100, 100],
         "screenToPixel": [0, 0, 100, 0, 0, 100], "nearest": true]
    }
    func horosPlanarSnapshot() -> NSDictionary {
        if hidesImage { return ["error": "hidden"] }
        let snapshot = layer
        snapshot["masks"] = "not of the picture"
        if let fused = fusedViewShown { snapshot["fusion"] = fused.layer }
        return snapshot
    }
}
extension DCMView {
SHOWN
}

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition { FileHandle.standardError.write(Data("FAIL: \(message) (line \(line))\n".utf8)); exit(1) }
}
@MainActor func run() {
// Four images of 4 x 4 pixels, under a fused one of 8 x 8, in another window, that shows its first two pixels
// and the one at (3, 3), which lies on the images. Only the second and the third have the layer.
let ct = DCMView((0..<4).map { DCMPix("CT \($0)", side: 4, Float($0) * 10) })
var uptake = [Float](repeating: -524, count: 28)
(uptake[0], uptake[1], uptake[27]) = (5000, 6000, 7000)
let slice = DCMPix("PET", side: 8, -524, first: uptake), pet = DCMView([slice])
(slice.wl, slice.ww) = (100, 200)
// What the fused series rendered has around it: 1024 below its own minimum, well above that of the images.
slice.minValueOfSeries = 500
ct.horos_blending = pet
ct.covered = 1..<3
/// The image alone, on the black it has around it with a layer.
func alone(_ image: Int) -> [Float] {
    (0..<64).map { i in (2..<6).contains(i % 8) && (2..<6).contains(i / 8) ? Float(image) * 10 : -2024 }
}
/// The pixels of the fused one are brought from its window, 100/200, to that of the images, 40/400.
func fused(_ image: Int) -> [Float] {
    var samples = alone(image)
    (samples[0], samples[1], samples[27]) = (9840, 11840, 13840)
    return samples
}
check(FusedImageFlattening(view: ct).isPossible, "two grey images cannot be merged")
FusedImageFlattening(view: ct).run()
check(events == ["open", "close"] && !ViewerController.postprocessed, "flattened, the viewer did \(events)")
guard let series = ViewerController.made else { check(false, "no series was made"); exit(1) }
check(series.files == ["CT 0", "CT 1", "CT 2", "CT 3"] && series.data.length == 4 * 64 * 4, "the series has \(series.files), \(series.data.length) bytes")
check(series.pixes.allSatisfy { $0.pwidth == 8 && $0.pheight == 8 && $0.wl == 40 && $0.ww == 400 }, "the images are not of one size and window")
for (i, pix) in series.pixes.enumerated() {
    check(pix.samples == (ct.covered.contains(i) ? fused(i) : alone(i)), "image \(i) of the series is \(pix.samples)")
}
check(slice.samples.prefix(28) == uptake[...], "the fused series itself changed")

// The image shown alone, of series that are not volumes.
ct.volumicSeries = false
for i in [3, 1, 0] {
    ct.setIndex(i)
    ct.sendSyncMessage(1)
    FusedImageFlattening(view: ct).run()
    check(ViewerController.made?.pixes.map(\.samples) == [ct.covered.contains(i) ? fused(i) : alone(i)], "image \(i), flattened alone")
}

// A colour image is not rendered: an alert, the viewer open and on the image it showed, the whole series or one image.
func refused(_ what: String) {
    for volumes in [true, false] {
        (ct.volumicSeries, ViewerController.made, events) = (volumes, nil, [])
        ct.setIndex(2)
        FusedImageFlattening(view: ct).run()
        check(events == ["alert"] && ViewerController.made == nil, "\(what), the viewer did \(events)")
        check(ct.shown == 2 && !FusedImageFlattening(view: ct).isPossible, "\(what), the viewer is on image \(ct.shown), or offers the command")
    }
}
slice.isRGB = true
refused("with a colour series fused")
slice.isRGB = false
for case let pix as DCMPix in ct.horos_dcmPixList { pix.isRGB = true }
refused("with a colour image")
for case let pix as DCMPix in ct.horos_dcmPixList { pix.isRGB = false }
ViewerController.refuses = true
for volumes in [true, false] {
    (ct.volumicSeries, events) = (volumes, [])
    ct.setIndex(1)
    FusedImageFlattening(view: ct).run()
    check(events == ["alert"] && ct.shown == 1, "with no new viewer, the viewer did \(events)")
}
ViewerController.refuses = false
(ct.horos_blending, events) = (nil, [])
FusedImageFlattening(view: ct).run()
check(events == ["alert"] && !FusedImageFlattening(view: ct).isPossible, "without a fused series, the viewer did \(events)")

// Two radiographs, each with its side marker in a DICOM overlay, and with bright pixels under it. The second one, moved,
// turned, flipped or shown smaller, does not reach the marker of the first. The new image has both markers over these pixels.
func radiograph(_ name: String, x: Int, y: Int) -> DCMPix {
    let pix = DCMPix(name, side: 60, 0)
    for row in y..<y + 8 { for column in x..<x + 8 { pix.fImage[row * 60 + column] = 5000 } }
    pix.overlayLayer = block(x, y, 8, of: 60)
    return pix
}
for (rotation, flipped, scale) in [(0, false, 1), (90, false, 1), (180, true, 1), (25, false, 1), (25, true, 0.5)] as [(Float, Bool, Float)] {
    let upper = DCMView([radiograph("Upper", x: 4, y: 3)]), lower = DCMView([radiograph("Lower", x: 40, y: 12)])
    (upper.horos_blending, upper.covered) = (lower, 0..<1)
    // Its centre 30 pixels right of that of the first one, and 50 below, however it is turned.
    (lower.rotation, lower.xFlipped, lower.scaleValue) = (rotation, flipped, scale)
    lower.origin = ViewTransform.pan(imageCentre: NSPoint(x: 30, y: -50), angle: rotation * ImagePlaneCoordinates.degreesToRadians,
                                     xFlipped: flipped, yFlipped: false)
    FusedImageFlattening(view: upper).run()
    let made = ViewerController.made!.pixes[0], what = "turned \(rotation), flipped \(flipped), at \(scale)"
    let bright = made.samples.indices.filter { made.samples[$0] > 3500 }, dark = Set(made.samples.indices.filter { made.samples[$0] < 1000 })
    DCMPixSettings.displayDICOMOverlays = true
    let shown = pixels(made.shownOverlay)
    // Drawn smaller, a pixel of the picture is of the marker when any pixel of the marker has its centre there.
    check(bright.count > (scale == 1 ? 110 : 70) && shown.isSuperset(of: bright) && shown.intersection(dark).count <= (scale == 1 ? 0 : 4),
          "\(what): the markers of the new image are not both over their pixels: \(shown.count) set, \(bright.count) bright, \(shown.intersection(dark).count) beside")
    DCMPixSettings.displayDICOMOverlays = false
    check(made.shownOverlay == nil, "\(what): the new image shows the overlays that are off")
    DCMPixSettings.displayDICOMOverlays = true
    // The second series hidden, on an image of another place: the marker of the first alone.
    upper.covered = 0..<0
    FusedImageFlattening(view: upper).run()
    check(pixels(ViewerController.made!.pixes[0].shownOverlay).count == 64, "\(what): the marker of a radiograph that is not drawn is there")
}

if PlanarHostRenderer.device == nil {
    FileHandle.standardError.write(Data("needs a Metal device\n".utf8))
    exit(2)
}
// PET over CT. Two CT images of 8 x 8 pixels drawn grey; over the first, a PET of 4 x 4 pixels, each three of the CT's
// wide, from two pixels above and left of it, drawn red and half transparent. The views show them enlarged twice.
func table(_ colour: (UInt8) -> [UInt8]) -> Data { Data((0..<256).flatMap { colour(UInt8($0)) }) }
let slices = (0..<2).map { image in DCMPix("CT \(image)", side: 8, 0, first: (0..<64).map { Float($0 * 2 + image * 100) }) }
let activity = DCMPix("PET", side: 4, 0, first: (0..<16).map { Float($0 * 15 + 10) })
for pix in slices { (pix.modalityString, pix.rescaleType) = ("CT", "HU") }
(activity.modalityString, activity.suvConverted) = ("PT", true)
let base = DCMView(slices), over = DCMView([activity])
(base.clut, over.clut) = (table { [$0, $0, $0, 255] }, table { [$0, 0, 0, 128] })
base.pixelsToView = CGAffineTransform(a: 2, b: 0, c: 0, d: 2, tx: 30, ty: 40)
over.pixelsToView = CGAffineTransform(a: 6, b: 0, c: 0, d: 6, tx: 26, ty: 36)
(base.horos_blending, base.covered) = (over, 0..<1)
for pix in slices { pix.overlayLayer = block(4, 1, 1, of: 8) }
activity.overlayLayer = block(1, 2, 1, of: 4)
/// Where the picture has the overlay of the CT and, over the first image, that of the PET, three of its pixels wide.
func marked(_ image: Int) -> Set<Int> {
    let own = 3 * 12 + 6
    return base.covered.contains(image) ? Set([own] + (6..<9).flatMap { y in (3..<6).map { y * 12 + $0 } }) : [own]
}
/// The red, green and blue of a pixel of the picture of an image, 12 x 12 from (-2, -2).
func expected(_ x: Int, _ y: Int, image: Int) -> [Int] {
    let inside = (2..<10).contains(x) && (2..<10).contains(y)
    let grey = inside ? ((y - 2) * 8 + x - 2) * 2 + image * 100 : 0
    guard base.covered.contains(image) else { return [grey, grey, grey] }
    let red = (y / 3 * 4 + x / 3) * 15 + 10
    return [(grey + red) / 2, grey / 2, grey / 2]
}
func checkPicture(_ pix: DCMPix, image: Int) {
    check(pix.isRGB && pix.fixedWindow && !pix.shutterEnabled && pix.pwidth == 12 && pix.pheight == 12 && pix.place == [-2, -2, 0],
          "the picture is \(pix.pwidth) x \(pix.pheight) at \(pix.place), in colour: \(pix.isRGB)")
    check(pixels(pix.shownOverlay) == marked(image), "the overlays of the picture \(image) are at \(pixels(pix.shownOverlay).sorted())")
    let bytes = UnsafeRawPointer(pix.fImage!).assumingMemoryBound(to: UInt8.self)
    for y in 0..<12 { for x in 0..<12 {
        let colour = (1...3).map { Int(bytes[(y * 12 + x) * 4 + $0]) }, wanted = expected(x, y, image: image)
        check(zip(colour, wanted).allSatisfy { abs($0 - $1) <= 2 }, "image \(image), pixel (\(x), \(y)) is \(colour), not \(wanted)")
    } }
}
events = []
FusedImageFlattening(view: base).run()
check(events == ["open", "close"] && ViewerController.postprocessed, "the PET-CT flattened, the viewer did \(events)")
check(ViewerController.made!.pixes.count == 2 && ViewerController.made!.data.length == 2 * 144 * 4, "the size of the PET-CT series")
for (image, pix) in ViewerController.made!.pixes.enumerated() { checkPicture(pix, image: image) }
base.volumicSeries = false
for image in [1, 0] {
    base.setIndex(image)
    base.sendSyncMessage(1)
    FusedImageFlattening(view: base).run()
    check(ViewerController.made!.pixes.count == 1, "one image of the PET-CT")
    checkPicture(ViewerController.made!.pixes[0], image: image)
}
(base.hidesImage, events) = (true, [])
FusedImageFlattening(view: base).run()
check(events == ["alert"], "with no picture of the PET-CT, the viewer did \(events)")
}
MainActor.assumeIsolated { run() }
'''


def program():
    image = text('DCMPix+Geometry.swift')
    return FLATTEN.replace('SHOWN', method(text('ViewerFusedPair.swift'), '    @objc final var fusedViewShown: DCMView?')).replace(
        'MERGE', method(text('DCMPix+DisplaySource.swift'), '    final var shownOverlay: OverlayLayer?') + ''.join(method(image, signature) for signature in (
            '    public dynamic func usefulRect(withRotation r: Float',
            '    public dynamic func render(withRotation r: Float, scale: Float, xFlipped xF: Bool, yFlipped yF: Bool) -> DCMPix!',
            '    private var greatestValue: Float {', '    private func rendered(rotation r: Float', '    private func rendering(',
            '    public dynamic func merge(with o: DCMPix!', '    private func merged(with o: DCMPix', '    final func empty()',
            '    final func picture(ofBGRA bgra: Data',
            '    public dynamic func drawImage(_ src: UnsafeMutablePointer<vImage_Buffer>!, inImage dst: UnsafeMutablePointer<vImage_Buffer>!,\n'
            '                                  offset oo: NSPoint, background b: Float, transparency t: Bool)')))


with tempfile.TemporaryDirectory() as work:
    folder = Path(work)
    (folder / 'main.swift').write_text(program(), encoding='utf-8')
    # The renderer of the views and what it is made of.
    renderer = ('PlanarHostRenderer', 'PlanarMetalRenderer', 'PlanarMetal4Renderer', 'VolumeAllocation', 'VolumeSession',
                'MetalPerformanceTrace', 'MPRMetalReslicer', 'MetalComputePipelineCache', 'Metal4ComputeSubmitter')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'),
                            str(SOURCES / 'FusedImageFlattening.swift'),
                            *(str(SOURCES / f'{name}.swift') for name in renderer),
                            *process_graph_stand_in.swift_flags(folder / 'modules'),
                            *isix_modules.module_flags('IsiXImaging', folder / 'modules'), '-o', str(folder / 'probe')],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the flattening does not build:\n' + built.stderr[-4000:])
    ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
    if ran.returncode == 2:
        print('skipped: ' + ran.stderr, file=sys.stderr)
        sys.exit(2)
    if ran.returncode:
        sys.exit(ran.stderr or 'FAIL: the flattening stopped with %d' % ran.returncode)
print('PASS: images of one scale are merged by their values and a PET over a CT as the view shows them, the fused series only where it '
      'is drawn; colour images end in an alert')
