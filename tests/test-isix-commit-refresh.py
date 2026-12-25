#!/usr/bin/env python3
"""The pixels a plugin commits reach the ROI labels, the viewer and the windows that read the volume.

A plugin writes a series image by image. IsiXViewerAdapter.commit redrew the
viewer at each one - the window set again on every image of every time, the
picture loaded twice - and told nobody else: a ROI kept the values it had
measured, and an MPR or a volume rendering the former volume.

commit, ViewerWrittenImages and ViewerVolumeData.volumeChanged are compiled as
they stand over a viewer of 4 times of 30 images that counts what it is asked.
Checked:

* a loop of commits over two times posts OsirixUpdateVolumeData once for each,
  with its list of images, in the next turn of the run loop, and the viewer
  loads its picture once, whatever the number of images written;
* no image that was not written has its window set or its ROIs forgotten;
* the ROI of an image written measures the new pixels at once;
* images that are not shown load no picture, unless the view shows a slab;
* a read of the volume tells first, so that no notice makes it stale;
* a notice without the images still refreshes every image, as for the
  operations of the viewer itself, and a viewer closed since is left alone;
* an image the user edited after the plugin read it - a filter, which tells of
  the time shown alone, pixels set, a cut in a window on the volume, a revert -
  is refused with staleImage and keeps the user's pixels, and so is a second
  commit of one reading; a loop that reads and commits every image of every
  time, with the notices of its own commits meanwhile, is not.

The number the image gives its pixels, and the token made of it, are compiled
as they stand too.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

SKIPPED = 2
ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)


def extract(name, pattern):
    found = re.search(pattern, (SOURCES / name).read_text(encoding='utf-8'), re.S | re.M)
    if not found:
        raise SystemExit(f'FAIL: {name} no longer has {pattern!r}; this test needs a new look')
    return found.group(0)


commit = extract('IsiXViewerAdapter.swift', r'^    func commit\(_ pixels: IsiXPixelData, replacing version: IsiXImageVersion\) throws \{\n.*?^    \}\n')
commit += extract('IsiXViewerAdapter.swift', r'^    private func token\(of pix: DCMPix\).*?^    \}\n').replace('private ', '', 1)
commit += extract('IsiXViewerAdapter.swift', r'^    static func volumeChanged\(.*?^    \}\n')
version = extract('DCMPix.swift', r'^    @nonobjc final var hasEditedPixels = .*?^    @nonobjc final func renewPixelsVersion\(\) \{[^\n]*\}\n')
version += extract('DCMPix.swift', r'^    @nonobjc final func pixelsWereEdited\(\) \{\n.*?^    \}\n')
if 'observe(.OsirixUpdateVolumeData) { IsiXViewerAdapter.volumeChanged($0) }' not in (SOURCES / 'IsiXPluginHost.swift').read_text(encoding='utf-8'):
    raise SystemExit('FAIL: the adapter is not told of the pixels the application changed')
if 'self.hasEditedPixels = false' not in extract('DCMPix+Loading.swift', r'^    final func revertLoading\(.*?^    \}\n'):
    raise SystemExit('FAIL: a revert no longer clears hasEditedPixels, which renews the number of the pixels')
borrow = extract('IsiXViewerAdapter.swift', r'^    private func borrow\(.*?^    \}\n')
changed = extract('ViewerController+VolumeData.swift', r'^@MainActor enum ViewerWrittenImages \{\n.*?^\}\n')
changed += extract('ViewerChangedPixels.swift', r'^extension DCMPix \{\n.*?^\}\n')
volume_changed = extract('ViewerController+VolumeData.swift', r'^    static func volumeChanged\(.*?^    \}\n')
if borrow.find('ViewerWrittenImages.tell()') < 0 or borrow.find('ViewerWrittenImages.tell()') > borrow.find('.fImage'):
    raise SystemExit('FAIL: the volume is lent before the commits that wrote it were told of: the notice that follows makes the read stale')

PROGRAM = r'''
import AppKit
import Synchronization

// The kit's values, with what commit reads of them.
struct IsiXPixelBuffer<Sample> {
    var width: Int, height: Int, samples: [Sample]
    var channels = 1
    func withUnsafeBufferPointer<R>(_ body: (UnsafeBufferPointer<Sample>) throws -> R) rethrows -> R { try samples.withUnsafeBufferPointer(body) }
}
enum IsiXPixelData { case float32(IsiXPixelBuffer<Float>), rgba8(IsiXPixelBuffer<UInt8>) }
struct IsiXImageVersion { var viewer = 1; var slice: Int, phase: Int, hostToken: UInt64 }
enum IsiXPluginError: Error { case staleImage, dimensionMismatch }

final class DCMPix: NSObject {
    let pwidth = 2, pheight = 2
    var isRGB = false, needToCompute8bitRepresentation = false, stack: Int16 = 1
    var fImage: UnsafeMutablePointer<Float>!, subtractedfImage: UnsafeMutablePointer<Float>!
    var minValueOfSeries: Float = -1, maxValueOfSeries: Float = -1
    var seriesList: NSArray?
    var windows = 0, ranges = 0, quantitativeFrame: Int?
    let horos_checking: NSRecursiveLock? = nil
@@VERSION@@
    init(_ value: Float) { fImage = .allocate(capacity: 4); fImage.initialize(repeating: value, count: 4) }
    func computePixMinPixMax() { ranges += 1 }
    func changeWLWW(_ level: Float, _ width: Float) { windows += 1 }
}
final class ROI: NSObject {
    var cached: Float?
    func recompute() { cached = nil }
    /// The label: what it measured once, until told to forget.
    func label(on pix: DCMPix) -> Float {
        if cached == nil { cached = (0..<4).reduce(0) { $0 + pix.fImage[$1] } / 4 }
        return cached!
    }
}
final class DCMView: NSObject {
    var curDCM: DCMPix?, curRoiList: NSMutableArray?
    var loads = 0
    func getWLWW(_ level: UnsafeMutablePointer<Float>, _ width: UnsafeMutablePointer<Float>) { (level.pointee, width.pointee) = (40, 400) }
    func setWLWW(_ level: Float, _ width: Float) { curDCM?.changeWLWW(level, width); loads += 1 }
}
final class SeriesView { let views: NSMutableArray; init(_ v: [DCMView]) { views = NSMutableArray(array: v) }; func imageViews() -> NSMutableArray! { views } }
@MainActor final class ViewerController: NSObject {
    let times: [NSMutableArray], rois: [NSMutableArray], view = DCMView()
    var horos_seriesView: SeriesView?, closed = false, redraws = 0
    var horos_imageView: DCMView? { view }
    let horos_curMovieIndex: Int16 = 0
    var horos_maxMovieIndex: Int16 { Int16(times.count) }
    var horos_movieCount: Int { times.count }
    init(times count: Int, images: Int) {
        times = (0..<count).map { t in NSMutableArray(array: (0..<images).map { DCMPix(Float(t * 100 + $0)) }) }
        rois = (0..<count).map { _ in NSMutableArray(array: (0..<images).map { _ in NSMutableArray(object: ROI()) }) }
        super.init()
        horos_seriesView = SeriesView([view])
        show(7)
    }
    func show(_ image: Int) { view.curDCM = pix(0, image); view.curRoiList = rois[0][image] as? NSMutableArray }
    func pix(_ time: Int, _ image: Int) -> DCMPix { times[time][image] as! DCMPix }
    func roi(_ time: Int, _ image: Int) -> ROI { (rois[time][image] as! NSMutableArray)[0] as! ROI }
    func horos_pixList(at time: Int) -> NSMutableArray? { times.indices.contains(time) ? times[time] : nil }
    func horos_roiList(at time: Int) -> NSMutableArray? { rois[time] }
    func horos_pixArray(_ time: Int) -> [DCMPix] { (horos_pixList(at: time) as? [DCMPix]) ?? [] }
    nonisolated func windowWillClose() -> Bool { MainActor.assumeIsolated { closed } }
    func needsDisplayUpdate() { redraws += 1 }
    var windows: Int { times.reduce(0) { $0 + $1.reduce(0) { $0 + ($1 as! DCMPix).windows } } }
    func reset() { for list in times { for case let pix as DCMPix in list { pix.windows = 0 } }; view.loads = 0 }
}
enum VRController { static let horosReadFromFilesKey = "read" }
enum ViewerUndoQueue { @MainActor static func discardPixels(in viewer: ViewerController) {} }
func postViewerNotification(_ name: Notification.Name, _ object: Any?, _ info: [AnyHashable: Any]? = nil) {
    NotificationCenter.default.post(name: name, object: object, userInfo: info)
}
@MainActor var turns: [() -> Void] = []
@MainActor func onMainRunLoop(_ body: @escaping @MainActor () -> Void) { turns.append(body) }
@MainActor func nextTurn() { let now = turns; turns = []; now.forEach { $0() } }

@@CHANGED@@
@MainActor enum ViewerVolumeData {
@@VOLUME@@
}

@MainActor final class Adapter {
    struct Located { let viewer: ViewerController; let pix: DCMPix; let slice: Int; let phase: Int; let rois: NSMutableArray? }
    let viewer: ViewerController, viewerID = 1
    init(_ viewer: ViewerController) { self.viewer = viewer }
    func locate(slice: Int?, phase: Int?) throws -> Located {
        Located(viewer: viewer, pix: viewer.pix(phase!, slice!), slice: slice!, phase: phase!, rois: viewer.rois[phase!][slice!] as? NSMutableArray)
    }
@@COMMIT@@
}

@main struct Harness {
    @MainActor static func main() throws {
        var failures = 0
        func check(_ ok: Bool, _ message: String) { if !ok { failures += 1; print("FAIL: " + message) } }
        let images = 30, viewer = ViewerController(times: 4, images: images), adapter = Adapter(viewer)
        var notices: [ObjectIdentifier] = []
        let observer = NotificationCenter.default.addObserver(forName: .OsirixUpdateVolumeData, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                notices.append(ObjectIdentifier(note.object as AnyObject))
                Adapter.volumeChanged(note)
                ViewerVolumeData.volumeChanged(note, viewer: viewer)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        func read(_ image: Int, _ time: Int) -> IsiXImageVersion {
            IsiXImageVersion(slice: image, phase: time, hostToken: adapter.token(of: viewer.pix(time, image)))
        }
        func commit(_ value: Float, _ version: IsiXImageVersion) throws {
            try adapter.commit(.float32(.init(width: 2, height: 2, samples: [value, value, value, value])), replacing: version)
        }
        func write(_ value: Float, _ image: Int, _ time: Int) throws { try commit(value, read(image, time)) }

        // Every ROI has measured its image, as after each was shown.
        for t in 0..<4 { for i in 0..<images { _ = viewer.roi(t, i).label(on: viewer.pix(t, i)) } }
        // The time shown and another, whole.
        for t in [0, 2] { for i in 0..<images { try write(1000 + Float(t * 100 + i), i, t) } }
        check(viewer.roi(0, 7).label(on: viewer.pix(0, 7)) == 1007, "the ROI of the image shown keeps the value of the former pixels")
        check(viewer.roi(2, 3).label(on: viewer.pix(2, 3)) == 1203, "the ROI of an image of another time keeps the value of the former pixels")
        check(notices.isEmpty && viewer.view.loads == 0 && viewer.windows == 0 && viewer.redraws == 0,
              "during the loop: \(notices.count) notices, \(viewer.view.loads) pictures, \(viewer.windows) windows set, \(viewer.redraws) redraws")
        nextTurn()
        check(notices == [ObjectIdentifier(viewer.times[0]), ObjectIdentifier(viewer.times[2])], "\(notices.count) notices for the 2 times written, or not of their lists")
        check(viewer.view.loads == 1, "the picture shown was loaded \(viewer.view.loads) times")
        check(viewer.windows == 1, "the window was set on \(viewer.windows) images; only the one shown needs it")
        check(viewer.pix(0, 7).needToCompute8bitRepresentation && viewer.pix(2, 3).needToCompute8bitRepresentation, "an image written keeps its former picture")
        check(viewer.pix(0, 7).hasEditedPixels && !viewer.pix(1, 7).hasEditedPixels, "an image written still measures what its file says")
        check(viewer.pix(0, 0).ranges == 1 && viewer.pix(1, 0).ranges == 0, "the ranges measured are not those of the images written")
        check(viewer.pix(0, 0).maxValueOfSeries == 0 && viewer.pix(1, 0).maxValueOfSeries == -1, "the range of the series written is the former one")
        nextTurn()
        check(notices.count == 2, "a turn without a commit posted a notice")

        // One image that is not shown.
        viewer.reset(); notices = []
        viewer.roi(0, 9).cached = -5
        try write(1, 8, 0)
        nextTurn()
        check(notices.count == 1 && viewer.view.loads == 0 && viewer.windows == 0, "an image that is not shown loaded \(viewer.view.loads) pictures and set \(viewer.windows) windows")
        check(viewer.roi(0, 9).cached == -5, "the ROI of an image that was not written was measured again")

        // The same under a slab, which is made of it.
        viewer.pix(0, 7).stack = 5
        viewer.roi(0, 7).cached = -5
        try write(2, 8, 0)
        nextTurn()
        check(viewer.view.loads == 1 && viewer.roi(0, 7).cached == nil, "the slab shown, or the ROI on it, is that of the former pixels")

        // A read of the volume tells before it starts.
        notices = []
        try write(3, 8, 0)
        ViewerWrittenImages.tell()
        check(notices.count == 1, "the read of the volume did not tell of the commit")
        nextTurn()
        check(notices.count == 1, "a notice came during the read of the volume, and makes it stale")

        // An operation of the viewer names no image.
        viewer.reset()
        viewer.roi(1, 1).cached = -5
        postViewerNotification(.OsirixUpdateVolumeData, viewer.times[0])
        check(viewer.windows == 4 * images + 1 && viewer.roi(1, 1).cached == nil, "an operation of the viewer no longer refreshes every image")

        // The user edits an image between the plugin's reading and its commit.
        func fill(_ image: Int, _ time: Int) { viewer.pix(time, image).fImage.update(repeating: -77, count: 4) }
        func refused(_ what: String, _ image: Int, _ time: Int, _ edit: () -> Void) {
            let version = read(image, time)
            fill(image, time)
            edit()
            do {
                try commit(5, version)
                check(false, "\(what): the commit of an image read before was accepted")
            } catch { check(error as? IsiXPluginError == .staleImage, "\(what): \(error)") }
            check(viewer.pix(time, image).fImage.pointee == -77, "\(what): the commit wrote over the user's pixels")
        }
        func filter() {
            for time in viewer.times { for case let pix as DCMPix in time { pix.pixelsWereEdited() } }
            postViewerNotification(.OsirixUpdateVolumeData, viewer.times[0])
        }
        refused("a filter", 9, 0, filter)
        refused("a filter, on another time", 9, 3, filter)
        refused("pixels set", 4, 1) { viewer.pix(1, 4).pixelsWereEdited() }
        refused("a window on the volume", 5, 2) { postViewerNotification(.OsirixUpdateVolumeData, viewer.times[2]) }
        refused("a revert", 6, 0) { viewer.pix(0, 6).hasEditedPixels = false }
        // One reading is committed once; a loop over the series goes on through its own notices.
        let once = read(3, 1)
        try commit(6, once)
        do { try commit(7, once); check(false, "a second commit of one reading was accepted") } catch {}
        check(viewer.pix(1, 3).fImage.pointee == 6, "the second commit of one reading was written")
        do {
            for t in 0..<4 { for i in 0..<images { let version = read(i, t); if i % 7 == 0 { nextTurn() }; try commit(8, version) } }
        } catch { check(false, "a loop that reads and commits each image was refused: \(error)") }
        check(DCMPix(0).pixelsVersion != DCMPix(0).pixelsVersion, "two images have pixels of one number")
        nextTurn()

        try write(4, 8, 0)
        notices = []; viewer.closed = true
        nextTurn()
        check(notices.isEmpty, "a viewer that closed was told of its images")
        if failures > 0 { exit(1) }
        print("ok: \(2 * images) commits, 2 notices, 1 picture and 1 window set; the ROIs measure the new pixels; an image edited since it was read is refused")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='isix-commit-refresh-') as folder:
    work = Path(folder)
    (work / 'Harness.swift').write_text(PROGRAM.replace('@@VERSION@@', version).replace('@@CHANGED@@', changed).replace('@@VOLUME@@', volume_changed).replace('@@COMMIT@@', commit))
    subprocess.run(['xcrun', 'clang', '-fobjc-arc', '-c', SOURCES / 'Notifications.m', '-o', work / 'Notifications.o'], check=True)
    built = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '5', '-suppress-warnings',
                            '-import-objc-header', SOURCES / 'Notifications.h', work / 'Notifications.o',
                            str(work / 'Harness.swift'), '-o', str(work / 'harness')], capture_output=True, text=True, timeout=600)
    if built.returncode:
        raise SystemExit('FAIL: the commit does not compile over its doubles\n' + built.stderr[-6000:])
    ran = subprocess.run([str(work / 'harness')], capture_output=True, text=True, timeout=120)
    sys.stdout.write(ran.stdout)
    sys.stderr.write(ran.stderr)
    sys.exit(ran.returncode)
