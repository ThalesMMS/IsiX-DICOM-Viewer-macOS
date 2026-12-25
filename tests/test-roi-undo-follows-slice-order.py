#!/usr/bin/env python3
"""An undo puts each ROI back on its own image after the stack was reversed or sorted.

A state of the undo queue has the ROIs of a viewer by the position of their
slice. The viewer reverses a descending stack, and sorts one out of order, once
a reconstruction, the 4D player or a thick slab needs its slices ascending, which can be
after ROIs were drawn: the states went on with the former positions, and an
undo put a ROI on the slice that had taken the place of its own.

Compiled as they stand over doubles of the image, the ROI and the viewer, with
IsiXImaging, IsiXROI and IsiXPreferences: ViewerUndoQueue.swift,
ViewerStackArrangement.swift and -reverseSeries: of
ViewerController+SliceInterval.swift. For a stack reversed and one sorted, of
two time points, with states recorded before in both queues:

* every ROI that an undo, a redo and an undo again bring back is on the image it
  was drawn on, in both time points;
* one shown on every image still belongs to the image it was drawn on, also
  when it was propagated to the other time point as it is;
* what was undone before the slices moved can be done again after, and not when
  a ROI was edited in between.

    python3 tests/test-roi-undo-follows-slice-order.py [--without-the-queues]

`--without-the-queues` leaves the states as they were recorded, as before: the
run fails.
"""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import objc_exception_guards  # noqa: E402
from isix_modules import module_flags  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
SKIPPED = 2
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def read(name):
    return (SOURCES / f'{name}.swift').read_text(encoding='utf-8')


def member(name, signature):
    """The declaration of `signature` in a source of the app, from its line through its closing brace."""
    source = read(name)
    if signature not in source:
        sys.exit(f'FAIL: {name}.swift no longer has {signature!r}; this test needs a new look')
    code = indicator.swift_code(source)
    at = source.rindex('\n', 0, source.index(signature)) + 1
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


PROGRAM = r'''
import AppKit
import IsiXImaging
import IsiXPreferences

extension Notification.Name {
    static let OsirixRemoveROI = Notification.Name("removeROI")
    static let OsirixROIChange = Notification.Name("roiChange")
}
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
@MainActor enum ViewerROIEdits { static func post(_ name: Notification.Name, _ roi: Any?) {} }
@MainActor func postViewerNotification(_ name: Notification.Name, _ object: Any?, _ info: [AnyHashable: Any]? = nil) {}
@MainActor enum ViewerIntersliceMeasure { static func expire(_ roi: ROI) {} }
func viewerSetArrayPix(_ pix: DCMPix, _ array: NSArray, _ i: Int) {}
func viewerRaiseNilInsertion() { fatalError("a ROI gave no copy") }
func viewerArrayAdd(_ object: Any?, to array: NSMutableArray) { array.add(object!) }

public final class DCMPix: NSObject {
    let name: String, originX = 0.0, originY = 0.0, originZ: Double
    let pixelSpacingX = 1.0, pixelSpacingY = 1.0, pwidth = 1, pheight = 1, isOriginDefined = true, lacksSharedFile = false
    var fImage: UnsafeMutablePointer<Float>?, sliceInterval = 0.0, id = 0
    init(_ name: String, z: Double, pixels: UnsafeMutablePointer<Float>) { (self.name, originZ, fImage) = (name, z, pixels) }
    func relocatePixels(to place: UnsafeMutablePointer<Float>) { fImage = place }
    func orientationDouble(_ v: UnsafeMutablePointer<Double>) { for (i, x) in [1.0, 0, 0, 0, 1, 0, 0, 0, 1].enumerated() { v[i] = x } }
}

public class ROI: NSObject {
    var name: String, isAliased = false, originalIndexForAlias: Int32 = 0, isUnlistedCopy = false
    var persistentID: UUID?, pix: DCMPix?, pixelSpacingX = 1.0, pixelSpacingY = 1.0
    init(_ name: String) { self.name = name }
    func undoCopy() -> ROI? {
        let copy = ROI(name)
        (copy.isAliased, copy.originalIndexForAlias) = (isAliased, originalIndexForAlias)
        return copy
    }
    /// As the application's: it says nothing of the slice an alias belongs to.
    var editSignature: Int { name.hashValue }
    static func releasingAnnounced(_ body: () -> Void) { body() }
}
public final class HorosVolumeLengthROI: ROI { var volumeIdentifier: String? }

@MainActor final class DCMView {
    var curImage: Int16 = 0
    func setIndex(_ index: some BinaryInteger) { curImage = Int16(index) }
    func roiSet(_ roi: ROI?) {}
    func cancelLengthPlacement() {}
    func stopROIEditing() {}
}
@MainActor struct ViewerThickSlab {
    let viewer: ViewerController, preferences: any PreferenceStore
    func imagesMoved() {}
}
struct Session {
    let preferences: any PreferenceStore = {
        let preferences = MemoryPreferences([:])
        preferences.set(20, for: ReconstructionPreferences.undoQueueSize)
        return preferences
    }()
}

@MainActor public final class ViewerController: NSObject {
    let horos_maxMovieIndex: Int16 = 2, horos_movieCount = 2, sessionGraph = Session()
    var horos_curMovieIndex: Int16 = 0, horos_subCtrlMaskID = -2
    var horos_undoQueue: NSMutableArray? = NSMutableArray(), horos_redoQueue: NSMutableArray? = NSMutableArray()
    let horos_imageView: DCMView? = DCMView(), horos_activatedFusion: NSButton? = nil
    let images: [NSMutableArray], lists: [NSMutableArray]
    /// Two time points of a slice at each of `places` along the normal.
    init(_ places: [Double]) {
        images = (0..<2).map { movie in
            let volume = UnsafeMutablePointer<Float>.allocate(capacity: places.count)
            return NSMutableArray(array: places.enumerated().map { DCMPix("\(movie)@\($0.element)", z: $0.element, pixels: volume + $0.offset) })
        }
        lists = (0..<2).map { _ in NSMutableArray(array: places.map { _ in NSMutableArray() }) }
    }
    func horos_pixList(at x: Int) -> NSMutableArray? { images[x] }
    func horos_pixArray(_ x: Int) -> [DCMPix] { images[x] as! [DCMPix] }
    func horos_roiList(at x: Int) -> NSMutableArray? { lists[x] }
    func horos_fileList(at x: Int) -> NSMutableArray? { nil }
    func horos_copyRoiList(at x: Int) -> NSMutableArray? { nil }
    func volumeLengthROIs(forMovieIndex index: Int) -> [HorosVolumeLengthROI]! { [] }
    func register(_ roi: HorosVolumeLengthROI!, movieIndex: Int, anchor: AnyObject?) {}
    func attach(_ roi: HorosVolumeLengthROI!, movieIndex: Int) {}
    func adjustSlider() {}
    func setFusionMode(_ mode: Int) {}
    func flipData(_ ptr: UnsafeMutablePointer<CChar>!, _ no: Int, _ x: Int, _ y: Int) {}
    func prepareObject(forUndo kind: String?) -> Any? { ViewerUndoQueue.state(of: self, kind: kind) }
    func executeUndo(_ queue: NSMutableArray) { if ViewerUndoQueue.restore(queue.lastObject, in: self) { queue.removeLastObject() } }

    func draw(_ name: String, on image: String, everywhere: Bool = false) {
        let movie = image.hasPrefix("0") ? 0 : 1, home = horos_pixArray(movie).firstIndex { $0.name == image }!
        let roi = ROI(name)
        (roi.isAliased, roi.originalIndexForAlias, roi.pix) = (everywhere, Int32(home), horos_pixArray(movie)[home])
        for (i, list) in lists[movie].enumerated() where everywhere || i == home { (list as! NSMutableArray).add(roi) }
    }
    /// The image each ROI is on, and measures; for one on every image, the one it belongs to.
    var homes: [String: String] {
        var homes: [String: String] = [:]
        for movie in 0..<2 {
            for (pix, list) in zip(horos_pixArray(movie), lists[movie]) {
                for roi in list as! [ROI] {
                    homes[roi.name] = roi.isAliased ? horos_pixArray(movie)[Int(roi.originalIndexForAlias)].name
                        : roi.pix === pix ? pix.name : "\(pix.name), measuring \(roi.pix?.name ?? "nothing")"
                }
            }
        }
        return homes
    }
REVERSAL
    /// As -computeIntervalFlipNow: does to a stack that descends.
    func reverse() { REVERSED }
}
ROISLICES

@MainActor func run() {
    var failures = 0
    func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { failures += 1; print("FAIL: " + message()) } }

    let descending = [7.0, 6, 5, 4, 3, 2, 1, 0], interleaved = [0.0, 2, 4, 6, 1, 3, 5, 7]
    for (label, places) in [("reversed", descending), ("sorted", interleaved)] {
        func move(_ viewer: ViewerController) {
            if label == "reversed" { viewer.reverse() } else { ViewerStackArrangement(viewer: viewer).arrange(flipNow: true) }
            for movie in 0..<2 {
                check(viewer.horos_pixArray(movie).map(\.originZ) == places.sorted(), "\(label): the slices of time point \(movie) did not move")
            }
        }
        let viewer = ViewerController(places)
        func record() { viewer.horos_undoQueue!.add(viewer.prepareObject(forUndo: "roi")!) }
        let drawn = [("A", "0@6.0", false), ("every", "0@4.0", true), ("B", "1@5.0", false), ("every 1", "1@2.0", true), ("C", "0@1.0", false)]
        for (name, image, everywhere) in drawn {
            record()
            viewer.draw(name, on: image, everywhere: everywhere)
        }
        let homes = Dictionary(uniqueKeysWithValues: drawn.map { ($0.0, $0.1) })
        func expected(_ count: Int) -> [String: String] { homes.filter { home in drawn.prefix(count).contains { $0.0 == home.key } } }
        check(viewer.homes == homes, "\(label): before, \(viewer.homes)")
        ViewerUndoQueue.step(.undo, in: viewer)
        check(viewer.homes == expected(4), "\(label): undone before the slices moved, \(viewer.homes)")

        move(viewer)
        check(viewer.homes == expected(4), "\(label): the slices moved, and the ROIs are \(viewer.homes)")
        ViewerUndoQueue.step(.redo, in: viewer)
        check(viewer.homes == homes, "\(label): done again, \(viewer.homes)")
        for count in (0..<5).reversed() {
            ViewerUndoQueue.step(.undo, in: viewer)
            check(viewer.homes == expected(count), "\(label): back to \(count) ROIs, \(viewer.homes)")
        }
        for count in 1...5 {
            ViewerUndoQueue.step(.redo, in: viewer)
            check(viewer.homes == expected(count), "\(label): \(count) ROIs done again, \(viewer.homes)")
        }

        // One shown on every image and propagated to the other time point is one ROI, which moves once.
        let shared = ViewerController(places)
        shared.draw("every", on: "0@4.0", everywhere: true)
        (shared.lists[1][2] as! NSMutableArray).add((shared.lists[0][0] as! [ROI])[0])
        shared.horos_undoQueue!.add(shared.prepareObject(forUndo: "roi")!)
        shared.draw("A", on: "0@6.0")
        func checkShared(_ when: String) {
            let roi = (shared.lists[0][0] as! [ROI]).first { $0.name == "every" }!, home = shared.horos_pixArray(0)[Int(roi.originalIndexForAlias)].name
            check(home == "0@4.0", "\(label), \(when): the ROI of two time points belongs to \(home)")
        }
        move(shared)
        checkShared("moved")
        ViewerUndoQueue.step(.undo, in: shared)
        checkShared("undone")
        ViewerUndoQueue.step(.redo, in: shared)
        checkShared("done again")

        // A ROI drawn after an undo ends what could be done again, before the slices move or after.
        let edited = ViewerController(places)
        edited.horos_undoQueue!.add(edited.prepareObject(forUndo: "roi")!)
        edited.draw("A", on: "0@6.0")
        ViewerUndoQueue.step(.undo, in: edited)
        edited.draw("D", on: "0@3.0")
        move(edited)
        check(ViewerUndoQueue.lastRecorded(.redo, in: edited) == nil, "\(label): a redo would take away the ROI drawn since")
    }
    print(failures == 0 ? "PASS: undo and redo keep each ROI on its image once the stack is reversed or sorted" : "\(failures) failure(s)")
    exit(failures == 0 ? 0 : 1)
}
MainActor.assumeIsolated { run() }
'''


def main():
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return SKIPPED
    interval = read('ViewerController+SliceInterval')
    reversed_ = next((line.strip() for line in interval.splitlines() if 'reverseSeries(sliceInterval: correction' in line), '')
    program = (PROGRAM.replace('\nREVERSAL\n', '\n' + member('ViewerController+SliceInterval', 'func reverseSeries(sliceInterval'))
               .replace('REVERSED', reversed_.replace('correction.reversedSliceInterval', '1'))
               .replace('\nROISLICES\n', '\n' + member('ViewerController+ROIState', '@MainActor struct ViewerROISlices {')))
    arrangement = read('ViewerStackArrangement')
    if '--without-the-queues' in sys.argv:
        call = '        ViewerUndoQueue.slicesMoved('
        line = next(line for line in arrangement.splitlines(True) if line.startswith(call))
        arrangement = arrangement.replace(line, '')
    files = {'guards.swift': 'import Foundation\n' + objc_exception_guards.STAND_IN, 'main.swift': program,
             'ViewerUndoQueue.swift': read('ViewerUndoQueue'), 'ViewerStackArrangement.swift': arrangement}
    with tempfile.TemporaryDirectory(prefix='horos-undo-order-') as directory:
        work = Path(directory)
        for name, text in files.items():
            (work / name).write_text(text, encoding='utf-8')
        flags = [flag for module in ('IsiXImaging', 'IsiXROI', 'IsiXPreferences') for flag in module_flags(module, work / 'modules')]
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', '-module-name', 'UndoOrder',
                                '-module-cache-path', str(work / 'cache'), *flags, *(str(work / name) for name in files),
                                '-o', str(work / 'check')], capture_output=True, text=True, timeout=300)
        if built.returncode:
            print('FAIL: the undo queue does not compile with its doubles\n' + built.stderr[-4000:])
            return 1
        return subprocess.run([str(work / 'check')], timeout=60).returncode


if __name__ == '__main__':
    sys.exit(main())
