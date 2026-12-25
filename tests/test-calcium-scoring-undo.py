#!/usr/bin/env python3
"""The calcium scoring table has every lesion of its viewer, through an undo and a redo too.

An undo or a redo of a 2D viewer puts copies in place of every ROI, after
announcing the removal of each. The calcium scoring window keeps the ROIs it
sums, and took the removals alone: any undo in the viewer brought the score,
the mass and the volume of every vessel to 0 with the lesions still on the
images, and the lesions marked next were summed without them. It now reads its
lesions again when the undo queue says what it restored.

A lesion that came in another way with the window open (pasted, imported, or
saved on another time point of a 4D series) was drawn with its label but stayed
out of the table, and a click on it put a second mask over it. The window now
reads its lesions when one is added and before a click grows a mask. The copy an
undo made of a preview stayed on the image, since only the mask first grown was
discarded: a preview is now known by its name and its mark. And a click that
grew nothing left a mask without a pixel, which a later undo brought back.

The window opened on a study took the lesions of the four arteries alone, by
the names they have in the language the application runs in: those of a vessel
the user typed, or marked in another language, were drawn on the images and left
out of the table and the total. It now takes every mask it marked, and knows the
arteries by their names in every language (AnyLanguage).

The real window controller (CalciumScoringWindowController.swift and
+Segmentation.swift) and the real undo and redo of the viewer
(ViewerUndoQueue.swift, ViewerController+UndoQueue.swift, with the viewer's
ROI lists, deletions and searches by name) are compiled against doubles of the
viewer, its view, its images and its ROIs; the region growing answers the
lesion of the image the click falls on. A click is the viewer's own mouse
notification. It is checked that:

* undoing the last of the lesions leaves the totals of the others, redoing it
  brings its own back, and a lesion marked after an undo adds to the others;
* undoing and redoing a ROI that has nothing to do with calcium changes no row;
* a click on a lesion already marked replaces its mask after an undo too, and a
  locked one is still kept;
* a mask or another ROI with the name of a vessel that the window did not mark
  stays out of the score, before and after an undo;
* a vessel the user added to the table keeps its lesions, and has them again
  when the window is opened again;
* the lesions of an artery saved in another language, or as a catalog once
  wrote its name, count in its row, and a click on one replaces its mask; a
  preview saved in any language stays out;
* in a 4D series the lesions marked on another time point than the one shown
  stay, and those of a time point nothing was marked on stay out;
* the undo of another viewer changes nothing, and an undo back to no ROI at all
  leaves 0;
* a lesion pasted, imported on a time point that is not shown, or saved on the
  time point clicked on is in the table without an undo, and a click on it
  replaces its mask, as it does that of a lesion renamed by hand;
* a mask that is not a lesion, or a lesion of another viewer, stays out when added;
* the row of a lesion on a slice without thickness, and the total, show a dash
  in the window and in the report, not "nan" (the tables of the real nib);
* no preview is left on any time point by a click or by closing after an undo,
  except a locked one;
* a click under the threshold leaves no mask and no undo step, keeps what can be
  done again, and no later undo brings a mask back.

No app, no window and no DICOM file are needed.

    python3 tests/test-calcium-scoring-undo.py [<git revision>]
"""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
import objc_exception_guards  # noqa: E402
from isix_modules import module_flags  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
SKIPPED = 2
# Compiled whole; the members of the other sources are taken one by one.
WHOLE = ['CalciumScoringWindowController.swift', 'CalciumScoringWindowController+Segmentation.swift',
         'ViewerUndoQueue.swift', 'ViewerController+UndoQueue.swift', 'AnyLanguage.swift']
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def read(name):
    if len(sys.argv) > 1:
        return subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{sys.argv[1]}:Horos/Sources/{name}']).decode('utf-8')
    return (SOURCES / name).read_text(encoding='utf-8')


def members(name, signatures):
    """The declarations of `signatures` in the source `name`, each from its line through its closing brace."""
    source = read(name)
    code = indicator.swift_code(source)
    taken = []
    for signature in signatures:
        at = source.rindex('\n', 0, source.index(signature)) + 1
        depth, index = 0, code.index('{', at)
        while True:
            depth += {'{': 1, '}': -1}.get(code[index], 0)
            index += 1
            if depth == 0:
                break
        taken.append(source[at:index] + '\n')
    return '\n'.join(taken)


# What the real sources ask of the parts of the application not brought here.
DOUBLES = r'''
import AppKit
import IsiXPreferences
import IsiXROI

public enum ToolMode: Int16 { case tWL = 0, tMesure = 5, tPlain = 20 }

public struct RGBColor { var red: UInt16, green: UInt16, blue: UInt16 }

func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}

struct PreferencesSource {
    let preferences = MemoryPreferences([:])
    static let process = PreferencesSource()
}

extension Notification.Name {
    static let OsirixMouseDown = Notification.Name("mouseDown")
    static let HorosDrawObjectsCanvas = Notification.Name("drawObjects")
    static let OsirixAddROI = Notification.Name("addROI")
    static let OsirixRemoveROI = Notification.Name("removeROI")
    static let OsirixROIChange = Notification.Name("roiChange")
    static let OsirixCloseViewer = Notification.Name("closeViewer")
}

/// What the report binds in the nib.
extension CalciumScoringWindowController {
    @objc var institution: String? { nil }
    @objc var patientsName: String? { nil }
    @objc var patientID: String? { nil }
    @objc var patientsDOB: Date? { nil }
    @objc var patientsAge: String? { nil }
    @objc var patientsSex: String? { nil }
    @objc var studyDate: Date? { nil }
}

extension NSWindowController {
    func loadWindowReadingCatalog() -> Bool { true }
}

struct Pixel: Hashable { var x: Int, y: Int }

/// An image, with the lesions a click finds on it.
public final class DCMPix: NSObject {
    var lesions: [Set<Pixel>] = []
    var pixelSpacingX = 0.5, pixelSpacingY = 0.5
    var thickness: Double? = 3

    func getROIValue(_ count: UnsafeMutablePointer<Int>?, _ roi: ROI?,
                     _ locations: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?) -> UnsafeMutablePointer<Float>! {
        let pixels = Array(roi?.pixels ?? [])
        let values = UnsafeMutablePointer<Float>.allocate(capacity: pixels.count + 1)
        let places = UnsafeMutablePointer<Float>.allocate(capacity: pixels.count * 2 + 1)
        for (i, pixel) in pixels.enumerated() {
            values[i] = 400
            places[i * 2] = Float(pixel.x)
            places[i * 2 + 1] = Float(pixel.y)
        }
        count?.pointee = pixels.count
        locations?.pointee = places
        return values
    }
}

/// A ROI, whose score, mass and volume follow from its pixels.
public class ROI: NSObject {
    var type: ToolMode
    @objc dynamic var name: String?
    var pixels: Set<Pixel>
    var displayCalciumScoring = false
    var calciumThreshold: Int32 = 0
    var locked = false
    var isAliased = false
    var isUnlistedCopy = false
    var persistentID: UUID?
    var pix: DCMPix?
    var pixelSpacingX = 0.5, pixelSpacingY = 0.5
    var rgbcolor = RGBColor(red: 0, green: 0, blue: 0)

    init(_ type: ToolMode, _ name: String?, _ pixels: Set<Pixel>) {
        self.type = type
        self.name = name
        self.pixels = pixels
    }

    var textureUpLeftCornerX: Int32 { Int32(pixels.map(\.x).min() ?? 0) }
    var textureUpLeftCornerY: Int32 { Int32(pixels.map(\.y).min() ?? 0) }
    var textureWidth: Int32 { Int32(pixels.map(\.x).max() ?? 0) - textureUpLeftCornerX + 1 }
    var textureHeight: Int32 { Int32(pixels.map(\.y).max() ?? 0) - textureUpLeftCornerY + 1 }

    var calciumSliceThickness: Double? { pix?.thickness }
    // Without its image a ROI measures nothing.
    func calciumScore() -> Float { pix == nil ? 0 : Float(pixels.count) }
    func calciumMass() -> Float { pix == nil ? 0 : Float(pixels.count) * 10 }
    func calciumVolume() -> Float { pix == nil ? 0 : Float(pixels.count) * 100 }

    func undoCopy() -> ROI? {
        let copy = ROI(type, name, pixels)
        copy.displayCalciumScoring = displayCalciumScoring
        copy.calciumThreshold = calciumThreshold
        copy.locked = locked
        copy.isAliased = isAliased
        copy.rgbcolor = rgbcolor
        return copy
    }

    var editSignature: Int {
        var hasher = Hasher()
        hasher.combine(name)
        hasher.combine(pixels)
        return hasher.finalize()
    }

    static func releasingAnnounced(_ body: () -> Void) { body() }
}

public final class HorosVolumeLengthROI: ROI {
    var volumeIdentifier: String?
}

/// The view of a viewer, on image `curImage` of the time point shown.
@MainActor public final class DCMView: NSObject {
    unowned let viewer: ViewerController
    var curImage: Int16 = 0
    var needsDisplay = false
    init(_ viewer: ViewerController) { self.viewer = viewer }
    var curRoiList: NSMutableArray? { viewer.horos_roiList(at: Int(viewer.horos_curMovieIndex))?.object(at: Int(curImage)) as? NSMutableArray }
    var curDCM: DCMPix? { viewer.pixList()?.object(at: Int(curImage)) as? DCMPix }
    func setIndex(_ index: Int16) { curImage = index }
    func roiSet(_ roi: ROI?) {}
    func cancelLengthPlacement() {}
    func stopROIEditing() {}
    func stopROIEditingForce(_ force: Bool) {}
}

struct Session {
    let preferences: any PreferenceStore = {
        let preferences = MemoryPreferences([:])
        preferences.set(20, for: ReconstructionPreferences.undoQueueSize)
        return preferences
    }()
}

/// What the viewer's class overrides.
@MainActor public class OSIWindowController: NSObject {
    @objc dynamic public func undo(_ sender: Any!) {}
    @objc dynamic public func redo(_ sender: Any!) {}
    @objc dynamic public func add(toUndoQueue string: String!) {}
}

/// A viewer of `timePoints` time points of three images each.
@MainActor public final class ViewerController: OSIWindowController {
    var horos_maxMovieIndex: Int16
    var horos_curMovieIndex: Int16 = 0
    var horos_undoQueue: NSMutableArray? = NSMutableArray()
    var horos_redoQueue: NSMutableArray? = NSMutableArray()
    var horos_imageView: DCMView?
    let sessionGraph = Session()
    private let images: [NSMutableArray], lists: [NSMutableArray]

    init(timePoints: Int = 1) {
        horos_maxMovieIndex = Int16(timePoints)
        images = (0..<timePoints).map { _ in NSMutableArray(array: (0..<3).map { _ in DCMPix() }) }
        lists = (0..<timePoints).map { _ in NSMutableArray(array: (0..<3).map { _ in NSMutableArray() }) }
        super.init()
        horos_imageView = DCMView(self)
    }

    func horos_pixList(at index: Int) -> NSMutableArray? { images.indices.contains(index) ? images[index] : nil }
    func horos_roiList(at index: Int) -> NSMutableArray? { lists.indices.contains(index) ? lists[index] : nil }
    func imageView() -> DCMView! { horos_imageView }
    func pixList() -> NSMutableArray! { horos_pixList(at: Int(horos_curMovieIndex)) }
    func volumePtr() -> UnsafeMutablePointer<Float>? { nil }
    func curMovieIndex() -> Int16 { horos_curMovieIndex }
    func volumeLengthROIs(forMovieIndex index: Int) -> [HorosVolumeLengthROI]! { [] }
    func register(_ roi: HorosVolumeLengthROI!, movieIndex: Int, anchor: AnyObject?) {}
    func attach(_ roi: HorosVolumeLengthROI!, movieIndex: Int) {}
@@VIEWER@@
}

/// The region growing: the lesion of the image shown that has the seed, or a
/// mask without a pixel when none has.
@MainActor final class ITKSegmentation3D {
    init?(_ pix: NSMutableArray?, _ volume: UnsafeMutablePointer<Float>?, _ slice: Int) {}
    func regionGrowing3D(_ viewer: ViewerController!, _ destination: ViewerController?, _ slice: Int, _ seed: NSPoint,
                         _ algorithm: Int32, _ parameters: [Any]?, _ setIn: Bool, _ inValue: Float, _ setOut: Bool,
                         _ outValue: Float, _ type: ToolMode, _ resolution: Int, _ name: String?, _ merge: Bool) {
        guard let pix = viewer.imageView().curDCM else { return }
        let lesion = pix.lesions.first(where: { $0.contains(Pixel(x: Int(seed.x), y: Int(seed.y))) })
        let roi = ROI(.tPlain, name, lesion ?? [])
        roi.pix = pix
        viewer.imageView().curRoiList?.add(roi)
        NotificationCenter.default.post(name: .OsirixAddROI, object: self, userInfo: ["ROI": roi, "sliceNumber": NSNumber(value: slice)])
    }
}

@MainActor enum SegmentationSeedPoint {
    static func intValue(_ value: Any?) -> Int32 { (value as? NSNumber)?.int32Value ?? 0 }
    static func texts(viewer: ViewerController, x: Int32, y: Int32) -> (pixel: String, world: String, value: String) { ("", "", "") }
    static func drawCross(at point: NSPoint, userInfo: [AnyHashable: Any]?, backingScaleFactor: CGFloat) {}
}

@MainActor enum ViewerIntersliceMeasure { static func expire(_ roi: ROI) {} }

@MainActor enum ViewerROIEdits {
@@EDITS@@
}

@MainActor enum ViewerROIQueries {
@@QUERIES@@
}

@@FILESCOPE@@
'''

DRIVER = r'''
import AppKit
import IsiXROI

nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failures += 1 } }

let left = "Left Coronary Artery", right = "Right Coronary Artery", total = "Total"

/// A lesion of `width` by `height` pixels, with a corner at (`x`, `y`).
func block(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> Set<Pixel> {
    Set((0..<width).flatMap { i in (0..<height).map { Pixel(x: x + i, y: y + $0) } })
}

/// A viewer with its calcium scoring window, driven as the user drives them.
@MainActor final class Bench {
    let viewer: ViewerController
    var window: CalciumScoringWindowController

    /// Every image has the same four lesions, of 6, 8, 15 and 40 pixels.
    init(timePoints: Int = 1, before: (ViewerController) -> Void = { _ in }) {
        viewer = ViewerController(timePoints: timePoints)
        for movie in 0..<timePoints {
            for case let pix as DCMPix in viewer.horos_pixList(at: movie)! {
                pix.lesions = [block(10, 10, 2, 3), block(30, 10, 2, 4), block(50, 10, 3, 5), block(70, 10, 5, 8)]
            }
        }
        before(viewer)
        window = CalciumScoringWindowController(viewer: viewer)
    }

    func show(image: Int, timePoint: Int = 0) {
        viewer.horos_curMovieIndex = Int16(timePoint)
        viewer.imageView().curImage = Int16(image)
    }

    /// A click on lesion `lesion` of the image shown, for `vessel`.
    func click(_ lesion: Int, _ vessel: String = left) {
        window.roiName = vessel
        NotificationCenter.default.post(name: .OsirixMouseDown, object: viewer, userInfo: ["X": 10 + lesion * 20, "Y": 10])
    }

    /// A length drawn on the image shown, as one undo step.
    func drawLength() {
        viewer.add(toUndoQueue: "roi")
        Bench.add(ROI(.tMesure, "Length", block(0, 0, 1, 1)), to: viewer, image: Int(viewer.imageView().curImage))
    }

    static func add(_ roi: ROI, to viewer: ViewerController, timePoint: Int = 0, image: Int) {
        (viewer.horos_roiList(at: timePoint)!.object(at: image) as! NSMutableArray).add(roi)
    }

    /// A ROI pasted or imported on an image, as one undo step, announced as the application does.
    func bring(_ roi: ROI, timePoint: Int = 0, image: Int) {
        viewer.add(toUndoQueue: "roi")
        roi.pix = viewer.horos_pixList(at: timePoint)!.object(at: image) as? DCMPix
        Bench.add(roi, to: viewer, timePoint: timePoint, image: image)
        NotificationCenter.default.post(name: .OsirixAddROI, object: viewer, userInfo: ["ROI": roi, "sliceNumber": NSNumber(value: image)])
    }

    /// A preview of lesion `lesion` of the image shown, as a plugin asks for it.
    func preview(_ lesion: Int) {
        window.startingPoint = NSPoint(x: 10 + lesion * 20, y: 10)
        window.preview(nil)
    }

    func close() {
        // The window controller autoreleases the reference the viewer gave it.
        _ = Unmanaged.passRetained(window)
        window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
    }

    func reopen() {
        close()
        window = CalciumScoringWindowController(viewer: viewer)
        window.updateTotals()
    }

    /// The previews on every image and time point.
    var previews: Int {
        (0..<Int(viewer.horos_maxMovieIndex)).flatMap { viewer.horos_roiList(at: $0) as! [[ROI]] }.joined()
            .filter { $0.name == "Segmentation Preview" }.count
    }

    /// The table: the score of each row that has one. The mass and the volume must agree with it.
    var scores: [String: Float] {
        var scores: [String: Float] = [:]
        for case let row as NSDictionary in window.vessels {
            let score = row["score"] as! Float
            check(row["mass"] as! Float == score * 10 && row["volume"] as! Float == score * 100, "the columns of a row disagree: \(row)")
            if score != 0 { scores[row["vesselName"] as! String] = score }
        }
        check(window.totalCalciumScore == scores[total] ?? 0 && window.totalCalciumMass == window.totalCalciumScore * 10
              && window.totalCalciumVolume == window.totalCalciumScore * 100, "the totals are not those of the Total row")
        return scores
    }

    var masks: Int {
        (viewer.imageView().curRoiList as! [ROI]).filter { $0.type == .tPlain }.count
    }

    func expect(_ expected: [String: Float], _ when: String) {
        let found = scores
        check(found == expected, "\(when): \(found), expected \(expected)")
    }
}

/// A mask of `vessel` as an earlier window left it in the study, or painted by hand when not `scored`.
func mask(_ vessel: String, _ pixels: Set<Pixel>, scored: Bool = true, type: ToolMode = .tPlain) -> ROI {
    let roi = ROI(type, vessel, pixels)
    roi.displayCalciumScoring = scored
    return roi
}

@MainActor func run() {
    do {
        let bench = Bench()
        bench.click(0)
        bench.show(image: 1)
        bench.click(1, right)
        bench.show(image: 2)
        bench.click(2)
        let three: [String: Float] = [left: 21, right: 8, total: 29]
        bench.expect(three, "three lesions marked")
        bench.click(3)
        let four: [String: Float] = [left: 61, right: 8, total: 69]
        bench.expect(four, "a fourth lesion marked")
        bench.viewer.undo(nil)
        bench.expect(three, "the fourth lesion undone")
        bench.viewer.redo(nil)
        bench.expect(four, "the fourth lesion done again")
        bench.viewer.undo(nil)
        bench.viewer.undo(nil)
        bench.expect([left: 6, right: 8, total: 14], "two lesions undone")
        bench.click(3, right)
        bench.expect([left: 6, right: 48, total: 54], "a lesion marked after an undo")

        bench.drawLength()
        bench.viewer.undo(nil)
        bench.expect([left: 6, right: 48, total: 54], "a length undone")
        bench.viewer.redo(nil)
        bench.expect([left: 6, right: 48, total: 54], "a length done again")

        check(bench.masks == 1, "\(bench.masks) masks on the image, expected 1")
        bench.click(3, right)
        check(bench.masks == 1, "a click on a marked lesion left \(bench.masks) masks after an undo, expected 1")
        bench.expect([left: 6, right: 48, total: 54], "a marked lesion clicked again after an undo")
        bench.click(3, left)
        check(bench.masks == 1, "a click for another vessel left \(bench.masks) masks after an undo, expected 1")
        bench.expect([left: 46, right: 8, total: 54], "a marked lesion given to another vessel after an undo")

        (bench.viewer.imageView().curRoiList as! [ROI]).first { $0.type == .tPlain }!.locked = true
        bench.drawLength()
        bench.viewer.undo(nil)
        bench.click(3, right)
        check(bench.masks == 1, "a click on a locked lesion left \(bench.masks) masks after an undo, expected 1")
        bench.expect([left: 46, right: 8, total: 54], "a locked lesion clicked after an undo")
    }
    do {
        // Saved in the study: a lesion, a mask painted by hand and a flagged length with the vessel's name.
        let bench = Bench { viewer in
            Bench.add(mask(left, block(10, 10, 2, 3)), to: viewer, image: 0)
            Bench.add(mask(left, block(30, 10, 2, 4), scored: false), to: viewer, image: 1)
            Bench.add(mask(left, block(50, 10, 1, 1), type: .tMesure), to: viewer, image: 1)
        }
        bench.window.updateTotals()
        bench.expect([left: 6, total: 6], "the window opened on saved ROIs")
        bench.drawLength()
        bench.viewer.undo(nil)
        bench.expect([left: 6, total: 6], "an undo with ROIs that are not lesions")

        bench.click(3, "Graft")
        bench.expect([left: 6, "Graft": 40, total: 46], "a vessel added to the table")
        bench.window.roiName = right
        bench.drawLength()
        bench.viewer.undo(nil)
        bench.expect([left: 6, "Graft": 40, total: 46], "an undo with a vessel added to the table")
    }
    do {
        // Three time points, each with a saved lesion on its first image; the window opens on the first.
        let bench = Bench(timePoints: 3) { viewer in
            Bench.add(mask(left, block(10, 10, 2, 3)), to: viewer, timePoint: 0, image: 0)
            Bench.add(mask(left, block(10, 10, 2, 3)), to: viewer, timePoint: 2, image: 0)
        }
        bench.show(image: 1, timePoint: 1)
        bench.click(2, right)
        bench.expect([left: 6, right: 15, total: 21], "a lesion marked on another time point")
        for timePoint in 0..<3 {
            bench.show(image: 2, timePoint: timePoint)
            bench.viewer.add(toUndoQueue: "roi")
            Bench.add(ROI(.tMesure, "Length", block(0, 0, 1, 1)), to: bench.viewer, timePoint: timePoint, image: 2)
            bench.viewer.undo(nil)
            bench.expect([left: 6, right: 15, total: 21], "an undo with time point \(timePoint) shown")
        }
        bench.viewer.undo(nil)
        bench.expect([left: 6, total: 6], "the lesion of the other time point undone")
        bench.viewer.redo(nil)
        bench.expect([left: 6, right: 15, total: 21], "the lesion of the other time point done again")
    }
    do {
        let bench = Bench(), other = Bench()
        bench.click(0)
        other.click(1)
        other.click(2)
        other.viewer.undo(nil)
        bench.expect([left: 6, total: 6], "an undo in another viewer")
        other.expect([left: 8, total: 8], "the undo of the other viewer in its own window")
        bench.viewer.undo(nil)
        bench.expect([:], "the only lesion undone")
        bench.viewer.redo(nil)
        bench.expect([left: 6, total: 6], "the only lesion done again")
    }
    do {
        let bench = Bench(), other = Bench()
        bench.click(0)
        bench.bring(mask(right, block(30, 10, 2, 4)), image: 1)
        bench.expect([left: 6, right: 8, total: 14], "a lesion pasted")
        bench.show(image: 1)
        bench.click(1, right)
        check(bench.masks == 1, "a click on a pasted lesion left \(bench.masks) masks, expected 1")
        bench.expect([left: 6, right: 8, total: 14], "a pasted lesion clicked")
        bench.click(1, left)
        check(bench.masks == 1, "a click for another vessel on a pasted lesion left \(bench.masks) masks, expected 1")
        bench.expect([left: 14, total: 14], "a pasted lesion given to another vessel")
        bench.viewer.undo(nil)
        bench.expect([left: 6, right: 8, total: 14], "the click on the pasted lesion undone")

        bench.bring(mask(left, block(50, 10, 3, 5), scored: false), image: 2)
        bench.bring(mask("Segmentation Preview", block(50, 10, 3, 5)), image: 2)
        bench.bring(mask(left, block(50, 10, 1, 1), type: .tMesure), image: 2)
        bench.expect([left: 6, right: 8, total: 14], "ROIs that are not lesions pasted")
        other.expect([:], "a lesion pasted in another viewer")

        (bench.viewer.imageView().curRoiList as! [ROI]).first!.name = "Renamed"
        bench.click(1, right)
        check(bench.masks == 1, "a click on a renamed lesion left \(bench.masks) masks, expected 1")
        bench.expect([left: 6, right: 8, total: 14], "a renamed lesion clicked")
        (bench.viewer.imageView().curRoiList as! [ROI]).first!.name = "Renamed"
        bench.window.updateTotals()
        bench.expect([left: 6, "Renamed": 8, total: 14], "a lesion renamed")
        bench.bring(mask("Bone", block(50, 10, 3, 5)), image: 2)
        bench.expect([left: 6, "Renamed": 8, "Bone": 15, total: 29], "a lesion of a vessel with no row pasted")
    }
    do {
        let bench = Bench()
        bench.click(0)
        bench.show(image: 1)
        bench.click(1, right)
        bench.click(3, "Graft*")
        let marked: [String: Float] = [left: 6, right: 8, "Graft*": 40, total: 54]
        bench.expect(marked, "a lesion of a vessel typed by the user")
        bench.reopen()
        bench.expect(marked, "the window opened again")
        check((bench.window.vesselNames as! [String]).last == "Graft*", "the vessel typed is not offered again")
        bench.click(3, "Graft*")
        check(bench.masks == 2, "a click on a lesion found on opening left \(bench.masks) masks, expected 2")
        bench.expect(marked, "a lesion found on opening clicked")
    }
    do {
        // Marked while the application ran in Portuguese; it runs in English now.
        let bench = Bench { viewer in
            Bench.add(mask("Artéria Coronária Esquerda", block(10, 10, 2, 3)), to: viewer, image: 0)
            Bench.add(mask("Artéria Coronária Direita", block(30, 10, 2, 4)), to: viewer, image: 0)
            Bench.add(mask("Artéria Coronária Direita", block(50, 10, 3, 5), scored: false), to: viewer, image: 0)
            Bench.add(mask("Visualização da segmentação", block(70, 10, 5, 8)), to: viewer, image: 0)
            let preview = mask("Segmentation Preview", block(70, 10, 5, 8))
            preview.locked = true
            Bench.add(preview, to: viewer, image: 1)
            // As the Italian and the Spanish catalogs once wrote them.
            Bench.add(mask("Arteria Circumflex sinistra", block(50, 10, 3, 5)), to: viewer, image: 1)
            Bench.add(mask("Segmentation Vista previa", block(30, 10, 2, 4)), to: viewer, image: 1)
        }
        bench.window.updateTotals()
        let saved: [String: Float] = [left: 6, right: 8, "Left Circumflex Artery": 15, total: 29]
        bench.expect(saved, "the window opened on lesions saved in another language")
        check(bench.window.vessels.count == 5, "the table has \(bench.window.vessels.count) rows, expected the four arteries and the total")
        check((bench.viewer.imageView().curRoiList as! [ROI])[0].name == "Artéria Coronária Esquerda", "the name saved with a lesion changed")
        let masks = bench.masks
        bench.click(0)
        check(bench.masks == masks, "a click on a lesion saved in another language left \(bench.masks) masks, expected \(masks)")
        bench.expect(saved, "a lesion saved in another language clicked")
    }
    do {
        // Imported on a time point that is not shown; saved on the last one before the window opened.
        let bench = Bench(timePoints: 3) { viewer in
            Bench.add(mask(left, block(10, 10, 2, 3)), to: viewer, timePoint: 2, image: 0)
            Bench.add(mask(left, block(50, 10, 3, 5)), to: viewer, timePoint: 2, image: 1)
        }
        bench.bring(mask(right, block(30, 10, 2, 4)), timePoint: 1, image: 0)
        bench.expect([right: 8, total: 8], "a lesion imported on another time point")
        bench.show(image: 0, timePoint: 2)
        bench.click(0, right)
        check(bench.masks == 1, "a click on a lesion saved on another time point left \(bench.masks) masks, expected 1")
        bench.expect([left: 15, right: 14, total: 29], "a lesion saved on another time point clicked")
        bench.viewer.undo(nil)
        bench.expect([left: 21, right: 8, total: 29], "the click on a saved lesion undone")
    }
    do {
        let bench = Bench(timePoints: 2)
        bench.preview(0)
        check(bench.previews == 1, "\(bench.previews) previews grown, expected 1")
        bench.expect([:], "a preview")
        bench.drawLength()
        bench.viewer.undo(nil)
        bench.click(1)
        check(bench.previews == 0, "a click after an undo left \(bench.previews) previews")
        bench.expect([left: 8, total: 8], "a lesion marked after the preview")

        bench.preview(0)
        bench.drawLength()
        bench.viewer.undo(nil)
        bench.show(image: 0, timePoint: 1)
        bench.preview(2)
        check(bench.previews == 1, "a preview on another time point after an undo left \(bench.previews) previews, expected 1")
        bench.drawLength()
        bench.viewer.undo(nil)
        bench.viewer.redo(nil)
        bench.close()
        check(bench.previews == 0, "closing after an undo left \(bench.previews) previews")
    }
    do {
        let bench = Bench()
        bench.preview(0)
        (bench.viewer.imageView().curRoiList as! [ROI])[0].locked = true
        bench.click(1)
        check(bench.previews == 1, "a click took a locked preview")
    }
    do {
        // No lesion is at the ninth place: a point under the threshold.
        let bench = Bench()
        bench.click(9)
        check(bench.masks == 0, "a click under the threshold left \(bench.masks) masks")
        check(bench.viewer.horos_undoQueue!.count == 0, "a click under the threshold left an undo step")
        bench.click(0)
        bench.click(9)
        bench.click(1)
        bench.viewer.undo(nil)
        check(bench.masks == 1, "\(bench.masks) masks after an undo, expected 1")
        bench.expect([left: 6, total: 6], "an undo after a click under the threshold")
        bench.click(9)
        bench.viewer.redo(nil)
        check(bench.masks == 2, "\(bench.masks) masks after a redo, expected 2")
        bench.expect([left: 14, total: 14], "a redo after a click under the threshold")
        bench.viewer.undo(nil)
        bench.viewer.undo(nil)
        check(bench.masks == 0, "\(bench.masks) masks after every undo, expected none")
        bench.preview(9)
        check(bench.masks == 0, "a preview under the threshold left \(bench.masks) masks")
    }
    do {
        // The second image has no slice thickness.
        let bench = Bench { ($0.horos_pixList(at: 0)!.object(at: 1) as! DCMPix).thickness = nil }
        let nib = NSNib(nibData: try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])), bundle: nil)
        guard nib.instantiate(withOwner: bench.window, topLevelObjects: nil), let panel = bench.window.window, let report = bench.window._printView else {
            return check(false, "the nib does not load")
        }
        bench.window.windowDidLoad()
        bench.click(0)
        bench.show(image: 1)
        bench.click(1, right)
        /// The score, volume and mass cells of a table, as the user reads them.
        func shown(in view: NSView?) -> [[String]] {
            guard let table = tables(in: view).first else { return [] }
            return (0..<table.numberOfRows).map { row in (1...3).map { table.preparedCell(atColumn: $0, row: row)?.stringValue ?? "no cell" } }
        }
        func tables(in view: NSView?) -> [NSTableView] {
            (view as? NSTableView).map { [$0] } ?? view?.subviews.flatMap { tables(in: $0) } ?? []
        }
        let dash = ["—", "—", "—"], none = ["0", "0", "0"]
        for (name, view) in [("window", panel.contentView), ("report", report)] {
            check(shown(in: view) == [["6", "600", "60"], none, none, dash, dash], "the \(name) shows \(shown(in: view))")
        }
        check(bench.window.totalCalciumScore == 0 && bench.window.totalCalciumVolume == 0 && bench.window.totalCalciumMass == 0,
              "a total that is not known is given to a plug-in as a number")
        bench.close()
    }
    print(failures == 0 ? "ok" : "\(failures) failures")
    exit(failures == 0 ? 0 : 1)
}

MainActor.assumeIsolated { run() }
'''


def main():
    editing, rois = 'ViewerController+ROI+Editing.swift', 'ViewerController+ROI.swift'
    doubles = (DOUBLES
               .replace('@@VIEWER@@', members(editing, ['func rois(withName name: String!) ', 'func rois(withName name: String!, in4D: Bool)',
                                                        'func rois(withName name: String!, forMovieIndex m: Int32)'])
                        + members(rois, ['func delete(_ roi: ROI!)']))
               .replace('@@EDITS@@', members(rois, ['static func post(_ name: NSNotification.Name', 'static func remove(from viewer: ViewerController']))
               .replace('@@QUERIES@@', members(editing, ['static func rois(in viewer: ViewerController, movie: Int, matching']))
               .replace('@@FILESCOPE@@', members(editing, ['fileprivate func sameText(', 'fileprivate func roiArray(',
                                                           'fileprivate func viewerPix(', 'fileprivate func viewerPixCount('])
                        + members('ViewerController+ROIState.swift', ['@MainActor struct ViewerROISlices'])
                        + members('ViewerController+RetrieveAndView.swift', ['func postViewerNotification('])))
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return SKIPPED

    with tempfile.TemporaryDirectory(prefix='horos-calcium-undo-') as directory:
        work = Path(directory)
        files = {'guards.swift': 'import Foundation\n' + objc_exception_guards.STAND_IN, 'doubles.swift': doubles,
                 'main.swift': DRIVER, **{name: read(name) for name in WHOLE}}
        for name, text in files.items():
            (work / name).write_text(text, encoding='utf-8')
        flags = module_flags('IsiXROI', work / 'modules') + module_flags('IsiXPreferences', work / 'modules')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', '-module-name', 'CalciumUndo',
                                '-module-cache-path', str(work / 'cache'), *flags, *(str(work / name) for name in files),
                                '-o', str(work / 'check')], capture_output=True, text=True, timeout=300)
        if built.returncode:
            print('FAIL: the calcium scoring window does not compile with its doubles\n' + built.stderr[-4000:])
            return 1
        # The languages of the check, which finds them beside itself as the application does in its resources.
        for language in ('en', 'pt-BR'):
            (work / f'{language}.lproj').mkdir()
            shutil.copy(ROOT / f'Horos/Resources/{language}.lproj/Localizable.strings', work / f'{language}.lproj')
        nib = work / 'CalciumScoring.nib'
        subprocess.run(['xcrun', 'ibtool', '--compile', str(nib), str(ROOT / 'Horos/Resources/en.lproj/CalciumScoring.xib')],
                       check=True, capture_output=True, timeout=120)
        run = subprocess.run([str(work / 'check'), str(nib), '-AppleLanguages', '(en)'], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout.strip() or run.stderr.strip()[-1500:]) + f'\nFAIL: exit {run.returncode}')
            return 1
    print('calcium scoring: the table keeps the lesions of its vessels, those the user added, those saved in another '
          'language and those of other time points among them, through an undo and a redo, takes the lesions pasted, imported or saved on another time point, and a click '
          'replaces a marked lesion, leaves no preview, and no mask under the threshold')
    return 0


if __name__ == '__main__':
    sys.exit(main())
