#!/usr/bin/env python3
"""The bone removal of the volume rendering window works on the window's volume.

A click grew brush ROIs in the 2D viewer the window was opened from and set
their pixels there: after a change of plane in that viewer the region was cut
out of another series, at the same indices; the brushes stayed in the times
the viewer did not show and came back with its undo.

The click (VRView), the removal (VRBoneRemoval), the growing it shares with the
2D viewer's tool (ViewerBoneRemoval) and the window's undo (VRController) are
compiled as they stand over doubles of the image, the windows and ITK's
connected threshold, a flood fill here. No build of the app is needed. Checked:

- with the 2D viewer on another plane, the voxels removed are the window's, and
  no voxel, ROI or time shown of the viewer changes;
- the voxels are those the brushes gave: grown, dilated by 10 pixels and eroded
  by 6 with the brush filter itself (ITKBrushROIFilter), to the edge of the image;
- times of the same content lose the same voxels, after one click and after two;
- the window's undo brings the volume back;
- the other windows on the volume are told once of each time that lost voxels,
  when all are written and their range is read again, and the oval of this one
  loses its numbers;
- a click that finds no bone, or a dense voxel out of the range, says so and
  keeps the undo of the cut before: no copy is made and no change noted.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import isix_modules  # noqa: E402

root = Path(__file__).resolve().parents[1]
src = root / 'Horos/Sources'


def method(file, signature):
    text = (src / file).read_text(encoding='utf-8')
    start = text.index(signature)
    return text[start:text.index('\n    }', start) + 6] + '\n'


undo = ''.join(method('VRController+Editing.swift', sig) for sig in (
    'func prepareUndo()', 'func copyUndoVolumes(', 'func undo(_ sender:', 'func horosAnnounceVolumes(',
    'func horosAnnounceVolume(', 'func horosChangingOwnVolume(', 'func horosForgetUndo()'))
editing = (src / 'VRController+Editing.swift').read_text(encoding='utf-8')
at = editing.index('struct VRUndoScale {')
scale = editing[at:editing.index('\n}\n', at) + 3]
click = method('VRView+Mouse.swift', 'func removeBones(at theEvent') + method('VRView+Measure.swift', 'func invalidateOvalStatistics()')
growing = (method('ViewerBoneRemoval.swift', 'static func geometry(of image')
           + method('ViewerBoneRemoval.swift', 'nonisolated static func grow('))

driver = r'''
import Accelerate
import AppKit
import IsiXImaging
import IsiXPreferences
import IsiXSegmentation

extension Notification.Name { static let OsirixUpdateVolumeData = Notification.Name("updated") }
@MainActor func postViewerNotification(_ name: Notification.Name, _ object: Any?, _ userInfo: [AnyHashable: Any]? = nil) {
    NotificationCenter.default.post(name: name, object: object, userInfo: userInfo)
}
class BrowserController {
CONVERSION
}
SCALE

// ITK's connected threshold: the voxels joined to the seed by their faces.
final class IsiXITKVolume {
    let voxels: UnsafeMutablePointer<Float>, width: Int, height: Int, depth: Int
    init(voxels: UnsafeMutablePointer<Float>, width: Int, height: Int, depth: Int, origin: [Double], spacing: [Double], owner: Any?) throws {
        precondition(origin.count == 3 && spacing.allSatisfy { $0 > 0 })
        (self.voxels, self.width, self.height, self.depth) = (voxels, width, height, depth)
    }
}
struct IsiXITKRegionGrowingParameters {
    enum Filter { case none, connectedThreshold }
    var filter = Filter.none, lower: Float = 0, upper: Float = 0
}
final class IsiXITKMask {
    let bytes: UnsafeMutablePointer<UInt8>, width: Int, height: Int, depth: Int
    init(_ v: IsiXITKVolume) {
        (width, height, depth) = (v.width, v.height, v.depth)
        bytes = .allocate(capacity: width * height * depth)
        bytes.initialize(repeating: 0, count: width * height * depth)
    }
    deinit { bytes.deallocate() }
}
enum IsiXITKRegionGrowing {
    static func grow(_ v: IsiXITKVolume, seedX: Int, y: Int, z: Int, parameters: IsiXITKRegionGrowingParameters) throws -> IsiXITKMask {
        precondition(parameters.filter == .connectedThreshold)
        let mask = IsiXITKMask(v), plane = v.width * v.height
        var open = [(seedX, y, z)]
        while let (x, y, z) = open.popLast() {
            guard (0..<v.width).contains(x), (0..<v.height).contains(y), (0..<v.depth).contains(z) else { continue }
            let i = z * plane + y * v.width + x
            guard mask.bytes[i] == 0, v.voxels[i] >= parameters.lower, v.voxels[i] <= parameters.upper else { continue }
            mask.bytes[i] = 255
            open += [(x - 1, y, z), (x + 1, y, z), (x, y - 1, z), (x, y + 1, z), (x, y, z - 1), (x, y, z + 1)]
        }
        return mask
    }
}

public final class DCMPix: NSObject {
    let pwidth: Int, pheight: Int, isRGB = false
    var fImage: UnsafeMutablePointer<Float>!
    let originX = 0.0, originY = 0.0, originZ = 0.0, pixelSpacingX = 0.5, pixelSpacingY = 0.5, sliceInterval = -1.0
    var suvConverted = false, calculatedUnit: String?
    var minValueOfSeries: Float = -7, maxValueOfSeries: Float = 7, low: Float = 0, high: Float = 0, edits = 0
    init(_ width: Int, _ height: Int, _ pixels: UnsafeMutablePointer<Float>) { (pwidth, pheight, fImage) = (width, height, pixels) }
    func pixelsWereEdited() { edits += 1 }
    func kill8bitsImage() {}
    func computePixMinPixMax() {
        let pixels = UnsafeBufferPointer(start: fImage, count: pwidth * pheight)
        (low, high) = (pixels.min()!, pixels.max()!)
    }
}
/// The mask of a brush ROI and its place on the image.
public final class ROI: NSObject {
    var textureWidth: Int32, textureHeight: Int32, x: Int, y: Int
    var textureBuffer: UnsafeMutablePointer<UInt8>?
    init(_ width: Int, _ height: Int, _ bytes: UnsafePointer<UInt8>) {
        (textureWidth, textureHeight, x, y) = (Int32(width), Int32(height), 0, 0)
        textureBuffer = .allocate(capacity: width * height)
        textureBuffer!.update(from: bytes, count: width * height)
    }
    private func place(_ left: Int, _ top: Int, _ width: Int, _ height: Int) {
        let placed = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height), w = Int(textureWidth), h = Int(textureHeight)
        for row in 0..<height {
            for column in 0..<width {
                let (a, b) = (column + left, row + top)
                placed[row * width + column] = a >= 0 && a < w && b >= 0 && b < h ? textureBuffer![b * w + a] : 0
            }
        }
        textureBuffer!.deallocate()
        textureBuffer = placed
        (textureWidth, textureHeight, x, y) = (Int32(width), Int32(height), x + left, y + top)
    }
    func addMargin(toBuffer margin: Int32) {
        place(-Int(margin), -Int(margin), Int(textureWidth) + 2 * Int(margin), Int(textureHeight) + 2 * Int(margin))
    }
    func reduceTextureIfPossible() -> Bool {
        let w = Int(textureWidth), set = (0..<w * Int(textureHeight)).filter { textureBuffer![$0] != 0 }
        guard !set.isEmpty else { return true }
        let xs = set.map { $0 % w }, ys = set.map { $0 / w }
        place(xs.min()!, ys.min()!, xs.max()! - xs.min()! + 1, ys.max()! - ys.min()! + 1)
        return false
    }
    func textureBufferHasChanged() {}
    func recompute() {}
}

struct Preferences {
    var center = CTBoneRemoval.center, interval = CTBoneRemoval.interval
    subscript(_ key: PreferenceKey<Float>) -> Float { key.name == VolumeRenderingPreferences.vrGrowingRegionValue.name ? center : interval }
}
@MainActor struct Graph { var preferences = Preferences() }
enum VRInteractionGeometry { static func backingPoint(_ point: NSPoint, in view: AnyObject) -> NSPoint { point } }
@MainActor final class WaitRendering {
    static var shown = 0
    init?(_ text: String) {}
    func showWindow(_ sender: Any?) { Self.shown += 1 }
    func close() { Self.shown -= 1 }
}
@MainActor enum HorosAlertPanel {
    static var messages: [String] = []
    static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        precondition(WaitRendering.shown == 0)
        messages.append(message)
        return 1
    }
}
final class Overlay { var text: Float? = 3; func removeOvalText() { text = nil } }
struct Filter {
    var cutAfterFilter = false
    mutating func noteCut() { cutAfterFilter = true }
    mutating func restoreCutNote(_ value: Bool) { cutAfterFilter = value }
}
/// The 2D viewer: what it shows, and how often it was drawn again.
@MainActor final class ViewerController {
    var volumes: [NSData] = [], rois = ["the user's"], redraws = 0
    func needsDisplayUpdate() { redraws += 1 }
}
@MainActor enum ViewerBoneRemoval {
GROWING
}

@MainActor final class VRController {
    static let horosReadFromFilesKey = "read"
    var horosChangedWithoutFilterCopyBeforeUndoCopy = false, horosChangedWithoutFilterCopy = false
    var horosCutAfterFilterBeforeUndoCopy = false, horosApplyingFilter = false, horosChangesVolume = false
    var appliedConvolutionFilters: NSMutableArray? = NSMutableArray(), horosFiltersBeforeUndoCopy: [Any] = []
    var horosFilterRestore: Filter?
    var scissorLoadUndo: (phase: Int, pixels: NSData)?
    var scissorUndoSlices: Range<Int>?
    var undoScale: VRUndoScale?
    var vrView: VRView?
    var pixLists: [NSMutableArray?] = [], volumeData: [NSData?] = [], undodata: [UnsafeMutablePointer<Float>?] = []
    var maxMovieIndex: Int16 { Int16(pixLists.count) }
    let viewer = ViewerController()
    func viewer2D() -> ViewerController? { viewer }
    func horosVolumeMetalRelease() {}
    init(times: [[Float]]) {
        for values in times {
            let bytes = NSMutableData(bytes: values, length: values.count * 4), base = bytes.mutableBytes.assumingMemoryBound(to: Float.self)
            volumeData.append(bytes)
            pixLists.append(NSMutableArray(array: (0..<depth).map { DCMPix(width, height, base + $0 * width * height) }))
            undodata.append(nil)
        }
    }
UNDO
    func values(_ time: Int = 0) -> [Float] { floats(volumeData[time]!) }
    func images(_ time: Int = 0) -> [DCMPix] { pixLists[time] as? [DCMPix] ?? [] }
}
func floats(_ data: NSData) -> [Float] {
    Array(UnsafeBufferPointer(start: data.bytes.assumingMemoryBound(to: Float.self), count: data.length / 4))
}

@MainActor final class VRView: NSObject {
    var processGraph = Graph()
    var horos_controller: VRController?
    var horos_mouseLocStart = NSPoint.zero, horos_data8IsCurrent = true, needsDisplay = false
    var horos_Oval2DPix: Float? = 3, horos_Oval2DRadius = 4.0
    let horos_vtkIfAny: Overlay? = Overlay()
    /// The voxel the ray of the click finds.
    var seed: (Int, Int, Int)?
    func offset() -> Float { 1024 }
    func valueFactor() -> Float { 4 }
    func get3DPixelUnder2DPositionX(_ x: Float, y: Float, pixel: UnsafeMutablePointer<Int>, position: UnsafeMutablePointer<Float>,
                                    value: UnsafeMutablePointer<Float>, maxOpacity: Float, minValue: Float) -> Bool {
        guard let seed else { return false }
        (pixel[0], pixel[1], pixel[2]) = seed
        return true
    }
    func click(_ x: Int, _ y: Int, _ z: Int) {
        seed = (x, y, z)
        click()
    }
    func click() {
        removeBones(at: NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    }
CLICK
}
@MainActor final class Listener: NSObject {
    var told: [AnyObject] = [], senders: [AnyObject] = [], onTold: (() -> Void)?
    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(updated(_:)), name: .OsirixUpdateVolumeData, object: nil)
    }
    @objc func updated(_ note: Notification) {
        told.append(note.object! as AnyObject)
        if let sender = note.userInfo?["sender"] { senders.append(sender as AnyObject) }
        onTold?()
    }
}

let width = 61, height = 47, depth = 9
/// Soft tissue with a gap-toothed bone that reaches the left edge, a second one apart and a metal voxel over the range.
let ct: [Float] = (0..<width * height * depth).map { i in
    let x = i % width, y = i / width % height, z = i / (width * height)
    if (1...6).contains(z), (y == 20 && x < 26) || (x == 25 && (12...30).contains(y)) || (x % 7 == 3 && y == 21 && x < 26) { return 700 + Float(x) }
    if z == 4, (50...54).contains(x), (38...46).contains(y) { return 400 }
    if x == 58, y == 3, z == 7 { return 2500 }
    return Float((x * 3 + y * 5 + z) % 90)
}
/// The volume as the brush ROIs left it: grown, filtered as brushes and painted, slice by slice.
func brushed(_ values: [Float], _ x: Int, _ y: Int, _ z: Int, _ lower: Float, _ upper: Float) throws -> [Float] {
    var result = values, source = values
    let mask = try source.withUnsafeMutableBufferPointer { buffer in
        let volume = try IsiXITKVolume(voxels: buffer.baseAddress!, width: width, height: height, depth: depth,
                                       origin: [0, 0, 0], spacing: [1, 1, 1], owner: nil)
        return try IsiXITKRegionGrowing.grow(volume, seedX: x, y: y, z: z, parameters: .init(filter: .connectedThreshold, lower: lower, upper: upper))
    }
    let filter = ITKBrushROIFilter()
    for slice in 0..<depth {
        let plane = mask.bytes + slice * width * height
        guard memchr(plane, 255, width * height) != nil else { continue }
        let roi = ROI(width, height, plane)
        filter.dilate(roi, withStructuringElementRadius: 10)
        filter.erode(roi, withStructuringElementRadius: 6)
        for row in 0..<Int(roi.textureHeight) {
            for column in 0..<Int(roi.textureWidth) where roi.textureBuffer![row * Int(roi.textureWidth) + column] != 0 {
                let (a, b) = (column + roi.x, row + roi.y)
                if (0..<width).contains(a) && (0..<height).contains(b) { result[slice * width * height + b * width + a] = -1000 }
            }
        }
    }
    return result
}
@MainActor func window(_ times: [[Float]]) -> (VRView, VRController) {
    let controller = VRController(times: times), view = VRView()
    controller.vrView = view
    view.horos_controller = controller
    return (view, controller)
}
var failures = 0
@MainActor func check(_ ok: Bool, _ message: String) { if !ok { failures += 1; print("FAIL: " + message) } }
let lower = CTBoneRemoval.threshold.lowerBound, upper = CTBoneRemoval.threshold.upperBound

// The 2D viewer went on to the coronal plane of the same study.
do {
    let (view, controller) = window([ct])
    var coronal: [Float] = []
    for y in 0..<height { for z in 0..<depth { for x in 0..<width { coronal.append(ct[z * width * height + y * width + x]) } } }
    controller.viewer.volumes = [NSData(bytes: coronal, length: coronal.count * 4)]
    view.click(25, 20, 3)
    let expected = try brushed(ct, 25, 20, 3, lower, upper)
    check(controller.values() == expected, "the voxels removed are not those of the brushes")
    check(expected != ct && expected[3 * width * height + 20 * width] == -1000 && expected[4 * width * height + 40 * width + 52] == 400,
          "the bone of the test is not cut out alone")
    check(floats(controller.viewer.volumes[0]) == coronal && controller.viewer.rois == ["the user's"], "the series of the 2D viewer changed")
    check(controller.images().map(\.edits) == [0, 1, 1, 1, 1, 1, 1, 0, 0], "the images written were not told")
    check(view.needsDisplay && !view.horos_data8IsCurrent && WaitRendering.shown == 0 && HorosAlertPanel.messages.isEmpty, "the window was not drawn again")
    controller.undo(nil)
    check(controller.values() == ct, "the undo of the window did not bring the bone back")
    // The range the user chose.
    view.processGraph.preferences = Preferences(center: 710, interval: 24)
    view.click(12, 20, 3)
    check(controller.values() == (try brushed(ct, 12, 20, 3, 698, 722)), "the range chosen in the window is not the one grown")
}
// Three times of the same content, one click and two.
do {
    let (view, controller) = window([ct, ct, ct])
    view.click(25, 20, 3)
    let once = try brushed(ct, 25, 20, 3, lower, upper)
    check((0..<3).allSatisfy { controller.values($0) == once }, "the times lost other voxels after one click")
    view.click(52, 40, 4)
    let twice = try brushed(once, 52, 40, 4, lower, upper)
    check(twice != once && (0..<3).allSatisfy { controller.values($0) == twice }, "the times lost other voxels after two clicks")
    controller.undo(nil)
    check((0..<3).allSatisfy { controller.values($0) == once }, "the undo of the second click missed a time")
}
// What the other windows, and the oval of this one, are told; the middle time has no bone.
do {
    let soft = ct.map { min($0, 90) }
    let (view, controller) = window([ct, soft, ct])
    let listener = Listener()
    listener.onTold = {
        check(controller.values(0) == controller.values(2) && controller.values(0) != ct, "a window was told before every time was written")
        check([0, 2].allSatisfy { time in controller.images(time).allSatisfy { $0.minValueOfSeries == 0 && $0.maxValueOfSeries == 0 } }
              && controller.images()[3].low == -1000, "the range was not read again")
    }
    view.click(25, 20, 3)
    check(listener.told.count == 2 && listener.told[0] === controller.pixLists[0] && listener.told[1] === controller.pixLists[2],
          "not one notification for each time changed, with its slices")
    check(listener.senders.count == 2 && listener.senders.allSatisfy { $0 === view }, "the notification does not say who sent it")
    check(controller.values(1) == soft && controller.images(1)[0].minValueOfSeries == -7, "the time without bone changed")
    check(view.horos_Oval2DPix == nil && view.horos_vtkIfAny?.text == nil, "the oval kept the numbers from before")
    listener.onTold = nil
    listener.told = []
    view.seed = nil
    view.click()
    check(listener.told.isEmpty, "a click without bone told the windows of a change")
}
// A cut, then clicks that remove nothing.
do {
    let (view, controller) = window([ct, ct])
    controller.prepareUndo()
    for time in 0..<2 { for image in controller.images(time) { image.fImage.update(repeating: -1000, count: 200) } }
    let cut = controller.values(), copies = controller.undodata
    (controller.horosChangedWithoutFilterCopy, HorosAlertPanel.messages) = (false, [])
    view.seed = nil
    view.click()
    view.click(58, 3, 7) // metal, over the range
    check(HorosAlertPanel.messages.count == 2 && HorosAlertPanel.messages.allSatisfy { $0.hasPrefix("Failed to detect") }, "a click without bone says nothing")
    // Images that are no volume.
    controller.images(1)[2].fImage += 1
    view.click(25, 20, 3)
    controller.images(1)[2].fImage -= 1
    check(HorosAlertPanel.messages.last == "Check the series geometry and selection." && WaitRendering.shown == 0, "a failure says nothing")
    check(controller.values() == cut && controller.values(1) == cut, "a click that removes nothing changed the volume")
    check(controller.undodata == copies && !controller.horosChangedWithoutFilterCopy, "a click that removes nothing noted a change")
    controller.undo(nil)
    check(controller.values() == ct && controller.values(1) == ct, "the cut before could not be undone any more")
    view.click(25, 20, 3)
    check(controller.horosChangedWithoutFilterCopy && controller.values() != ct, "a removal noted no change")
    controller.undo(nil)
    check(controller.values() == ct && controller.values(1) == ct, "the removal could not be undone")
}
if failures > 0 { exit(1) }
print("PASS: the bone removal of the volume rendering window works on the window's volume")
'''
driver = (driver.replace('CONVERSION', method('BrowserController+Layout.swift', 'class func multiThreadedImageConvert('))
          .replace('SCALE\n', scale, 1).replace('GROWING', growing).replace('UNDO\n', undo, 1).replace('CLICK\n', click, 1))

with tempfile.TemporaryDirectory() as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(driver, encoding='utf-8')
    flags = [flag for name in ('IsiXSegmentation', 'IsiXPreferences', 'IsiXImaging')
             for flag in isix_modules.module_flags(name, folder / 'modules')]
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', *flags, str(folder / 'main.swift'),
                    *[str(src / f'{name}.swift') for name in ('VRBoneRemoval', 'ITKBrushROIFilter', 'VRScissorBounds')],
                    '-o', str(folder / 'probe')], check=True, timeout=500)
    sys.exit(subprocess.run([str(folder / 'probe')], timeout=120).returncode)
