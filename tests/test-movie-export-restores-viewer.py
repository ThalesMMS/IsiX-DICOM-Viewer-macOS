#!/usr/bin/env python3
"""The 2D viewer shows after an export what it showed before.

The frames of a movie are the viewer's own: it is moved to each image, blend
or 4D frame and captured. It stayed where the last one left it: on the first
image of the range (or the last one taken, with an interval), on the first 4D
frame, and with the fused series at 0%, invisible. The DICOM export of the 4D
frames left it on the last frame.

The export and the frames of ViewerMovieExport.swift, and the 4D case of the
DICOM sheet of ViewerImageExporter.swift, are compiled as they stand over a
double of the viewer. The double of QuicktimeExport asks for the frames in
order and for frame 0 once more, as the real one does also for a movie that is
cancelled or fails. Checked for each of the three ends:

- images (interval 1, 3, flipped) and key images: the image comes back;
- fusion: the slider, the percentage and the views' factor come back;
- 4D: the frame and the image come back, also when a frame has fewer images;
- DICOM 4D: the same, and a write that fails stops the series there;
- the frames taken are the ones of the plan, in their order;
- the frames are cropped to the image, as they were, when they all have one
  size, and are the whole view for images of several sizes or settings not
  propagated in the series; the preference is as it was afterwards.

    python3 tests/test-movie-export-restores-viewer.py [git revision]
"""
import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)


def source(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


movie = source('Horos/Sources/ViewerMovieExport.swift')
plan = movie[movie.index('struct ViewerMoviePlan'):movie.index('// MARK: - The export')]
# From the export of a choice to the end of the class, its closing brace included.
start = movie.index('    func export(dimension: Int')
export = movie[start:movie.index('\n}\n', start) + 3]
dicom = source('Horos/Sources/ViewerImageExporter.swift')
at = dicom.index('            case .frames4D:\n', dicom.index('func endDICOMSheet(')) + len('            case .frames4D:\n')
frames4D = dicom[at:dicom.index('            case .range, .keyImagesAndROIs, nil:', at)]

PROGRAM = r'''
import AppKit

var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { print("failed: " + what); failed = true } }

enum ReconstructionPreferences { static let opensViewer = "opens" }
struct Preferences { subscript(_ key: String) -> Bool { false } }
enum HorosAlertPanel { static func run(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) -> Int { 0 } }

final class Study { let name: String? = nil }
final class Series { let study: Study? = Study() }
final class DicomImage: NSObject {
    let series: Series? = Series()
    let key: Bool, size: CGSize
    init(key: Bool, size: CGSize) { self.key = key; self.size = size }
    func isKeyImage() -> NSNumber? { NSNumber(value: key) }
    func width() -> NSNumber! { NSNumber(value: Double(size.width)) }
    func height() -> NSNumber! { NSNumber(value: Double(size.height)) }
}
final class DCMPix: NSObject {
    let size: CGSize, loaded: Bool
    init(_ size: CGSize, loaded: Bool) { self.size = size; self.loaded = loaded }
    func isLoaded() -> Bool { loaded }
    var pwidth: Int { check(loaded, "an image is read before the movie"); return Int(size.width) }
    var pheight: Int { Int(size.height) }
}

enum ViewerPreferences { static let allowSmartCropping = "crop" }
/// The preference as the views read it; what is stored has no setter.
struct TemporaryPreference {
    static var crops = true
    init(_ key: String) {}
    func set(_ value: Bool) { Self.crops = value }
    func restore() { Self.crops = true }
}

/// The image view: an image out of the ones there are goes to the last one.
@MainActor final class ImageView {
    unowned var viewer: Viewer!
    var curImage = 0, flippedData = false, syncs = 0, factor: Float = 0, copysettingsinseries = true
    func setIndex(_ index: Int) { curImage = min(index, viewer.counts[Int(viewer.horos_curMovieIndex)] - 1) }
    func sendSyncMessage(_ inc: Int) { syncs += 1 }
    func nsimage(_ original: Bool, allViewers: Bool) -> NSImage? { viewer.capture(); return NSImage() }
}
@MainActor final class SeriesView { func imageViews() -> NSArray? { [] } }

@MainActor final class Viewer {
    let counts: [Int]
    var horos_imageView: ImageView? = ImageView()
    var horos_seriesView: SeriesView? = SeriesView()
    var horos_curMovieIndex: Int16 = 0, horos_maxMovieIndex: Int16
    var horos_qt_dimension: Int32 = 0, horos_qt_from: Int32 = 0, horos_qt_to: Int32 = 0, horos_qt_interval: Int32 = 0
    var horos_qt_allViewers: Int32 = 0, horos_current_qt_interval: Int32 = 1
    var horos_dcmSeriesName: NSTextField?
    var percentage = "", slices: [Int] = [], phases: [Int] = [], blends: [Int] = [], crops: Set<Bool> = []
    /// The images that are not 512 x 512, by index, and whether they are loaded.
    var otherSizes: [Int: CGSize] = [:], loaded = true
    private let blend = NSSlider(value: 0, minValue: -256, maxValue: 256, target: nil, action: nil)
    private let position: NSSlider
    init(counts: [Int]) {
        self.counts = counts
        horos_maxMovieIndex = Int16(counts.count)
        position = NSSlider(value: 0, minValue: 0, maxValue: Double(max(counts.count - 1, 1)), target: nil, action: nil)
        horos_imageView?.viewer = self
    }
    func capture() {
        slices.append(horos_imageView!.curImage)
        phases.append(Int(horos_curMovieIndex))
        blends.append(Int(horos_imageView!.factor))
        crops.insert(TemporaryPreference.crops)
    }
    func getNumberOfImages() -> Int { counts[0] }
    func maxMovieIndex() -> Int16 { horos_maxMovieIndex }
    func frameRate() -> Float { 10 }
    func frame4DRate() -> Float { 10 }
    func size(_ image: Int) -> CGSize { otherSizes[image] ?? CGSize(width: 512, height: 512) }
    func fileList() -> NSArray? { horos_fileList(at: 0) }
    func horos_fileList(at phase: Int) -> NSMutableArray? { NSMutableArray(array: (0..<counts[phase]).map { DicomImage(key: $0 == 2 || $0 == 5, size: size($0)) }) }
    func horos_pixList(at phase: Int) -> NSMutableArray? { NSMutableArray(array: (0..<counts[phase]).map { DCMPix(size($0), loaded: loaded) }) }
    func adjustSlider() {}
    func blendingSlider() -> NSSlider! { blend }
    func blendingSlider(_ sender: Any!) {
        let value = (sender as! NSSlider).floatValue
        horos_imageView?.factor = value
        percentage = String(format: "%0.0f%%", (Double(value) + 256) / 5.12)
    }
    func moviePosSlider() -> NSSlider! { position }
    func moviePosSliderAction(_ sender: Any!) { setMovieIndex(Int16(position.intValue)) }
    func setMovieIndex(_ index: Int16) {
        let image = horos_imageView!.curImage
        horos_curMovieIndex = index
        position.intValue = Int32(index)
        horos_imageView?.setIndex(image)
    }
}

enum End: CaseIterable { case completed, cancelled, failed }
/// Asks for the frames as QuicktimeExport does: in order, up to where the user
/// cancels or the writer fails, and frame 0 once more.
final class QuicktimeExport: NSObject {
    static var end = End.completed
    let object: NSObject, selector: Selector, frames: Int
    init!(selector object: NSObject, _ selector: Selector, _ frames: Int) { (self.object, self.selector, self.frames) = (object, selector, frames) }
    func createMovieQTKit(_ openIt: Bool, _ files: Bool, _ name: String?, _ rate: Int) -> String? {
        func ask(_ frame: Int) { _ = object.perform(selector, with: NSNumber(value: frame), with: NSNumber(value: frames)) }
        for frame in 0..<(Self.end == .completed ? frames : min(frames, 3)) { ask(frame) }
        ask(0)
        return nil
    }
}
''' + plan + r'''
@MainActor final class MovieExport: NSObject {
    let viewer: Viewer
    let preferences = Preferences()
    init(_ viewer: Viewer) { self.viewer = viewer }
''' + export + r'''

/// The 4D case of the DICOM sheet.
@MainActor final class ImageExporter {
    enum Kind { case sheet, series }
    static var series: SeriesExportBatch?
    let viewer: Viewer
    var failsAt = Int.max, begun = 0
    init(_ viewer: Viewer) { self.viewer = viewer }
    func beginDICOMExportSeries(_ kind: Kind, name: String?) { begun += 1 }
    func export() {
        let batch = SeriesExportBatch()
        let imageView = viewer.horos_imageView
        let write = {
            self.viewer.capture()
            batch.take(self.viewer.phases.count > self.failsAt ? nil : "file")
        }
''' + frames4D + r'''
    }
}

@MainActor func run() {
    for end in End.allCases {
        QuicktimeExport.end = end
        let complete = end == .completed

        for (interval, flipped) in [(1, false), (3, false), (1, true)] {
            let viewer = Viewer(counts: [20])
            viewer.horos_imageView?.flippedData = flipped
            viewer.horos_imageView?.curImage = 12
            MovieExport(viewer).export(dimension: 1, from: 4, to: 14, interval: interval, allViewers: false, mode: nil)
            check(viewer.horos_imageView?.curImage == 12, "images by \(interval), flipped \(flipped), \(end): the viewer is on \(viewer.horos_imageView!.curImage), not on 12")
            if complete {
                let taken = stride(from: 4, to: 14, by: interval).map { flipped ? 19 - $0 : $0 }
                check(Array(viewer.slices.prefix(taken.count)) == taken, "images by \(interval): the frames are \(viewer.slices), not \(taken)")
            }
        }

        var viewer = Viewer(counts: [20])
        viewer.horos_imageView?.curImage = 12
        MovieExport(viewer).export(dimension: 3, from: 0, to: 20, interval: 1, allViewers: false, mode: nil)
        check(viewer.horos_imageView?.curImage == 12, "key images, \(end): the viewer is on \(viewer.horos_imageView!.curImage), not on 12")
        if complete { check(viewer.slices == [2, 5], "key images: the frames are \(viewer.slices)") }

        viewer = Viewer(counts: [20])
        viewer.horos_imageView?.curImage = 12
        viewer.blendingSlider().doubleValue = 51.2
        viewer.blendingSlider(viewer.blendingSlider())
        let percentage = viewer.percentage
        MovieExport(viewer).export(dimension: 0, from: 0, to: 0, interval: 1, allViewers: false, mode: nil)
        check(viewer.blendingSlider().doubleValue == 51.2 && viewer.horos_imageView?.factor == 51.2 && viewer.percentage == percentage,
              "fusion, \(end): the blend is \(viewer.blendingSlider().doubleValue), \(viewer.percentage), not 51.2, \(percentage)")
        check(viewer.horos_imageView?.curImage == 12, "fusion, \(end): the image stays")
        if complete { check(viewer.blends.count == 21 && viewer.blends.first == -256 && viewer.blends[19] == 256, "fusion: the blends are \(viewer.blends)") }

        viewer = Viewer(counts: [20, 20, 8, 20])
        viewer.setMovieIndex(1)
        viewer.horos_imageView?.curImage = 12
        MovieExport(viewer).export(dimension: 2, from: 0, to: 0, interval: 1, allViewers: false, mode: nil)
        check(viewer.horos_curMovieIndex == 1 && viewer.moviePosSlider().intValue == 1 && viewer.horos_imageView?.curImage == 12,
              "4D, \(end): the viewer is on frame \(viewer.horos_curMovieIndex), image \(viewer.horos_imageView!.curImage), not on 1, 12")
        if complete { check(viewer.phases == [0, 1, 2, 3, 0], "4D: the frames are \(viewer.phases)") }

        // From image 4 to 13; image 8 is a lateral view beside frontal ones.
        let other = CGSize(width: 512, height: 400)
        for (name, dimension, sizes, propagates, crops) in [
            ("one size", 1, [:], true, true), ("one size, own settings", 1, [:], false, false),
            ("two sizes", 1, [8: other], true, false), ("another size out of the range", 1, [2: other], true, true),
            ("key images of two sizes", 3, [5: other], true, false), ("another size, not a key image", 3, [8: other], true, true),
            ("fusion on one image, own settings", 0, [8: other], false, true),
            ("4D, own settings", 2, [:], false, false), ("4D", 2, [8: other], true, true)] as [(String, Int, [Int: CGSize], Bool, Bool)] {
            for loaded in [true, false] {
                viewer = Viewer(counts: dimension == 2 ? [20, 20] : [20])
                (viewer.otherSizes, viewer.loaded, viewer.horos_imageView!.copysettingsinseries) = (sizes, loaded, propagates)
                MovieExport(viewer).export(dimension: dimension, from: 4, to: 14, interval: 1, allViewers: false, mode: nil)
                check(viewer.crops == [crops], "\(name), loaded \(loaded), \(end): the frames are cropped: \(viewer.crops), not \(crops)")
                check(TemporaryPreference.crops, "\(name), \(end): the frames of the viewer stay uncropped after the movie")
            }
        }
    }

    for failsAt in [Int.max, 3] {
        let viewer = Viewer(counts: [20, 20, 8, 20]), exporter = ImageExporter(viewer)
        viewer.setMovieIndex(1)
        viewer.horos_imageView?.curImage = 12
        viewer.horos_imageView?.flippedData = true
        exporter.failsAt = failsAt
        exporter.export()
        let failure = failsAt == 3
        check(viewer.horos_curMovieIndex == 1 && viewer.horos_imageView?.curImage == 12 && viewer.horos_imageView?.flippedData == true,
              "DICOM 4D, failure \(failure): the viewer is on frame \(viewer.horos_curMovieIndex), image \(viewer.horos_imageView!.curImage), not on 1, 12")
        check(viewer.phases == [0, 1, 2, 3] && exporter.begun == 1, "DICOM 4D, failure \(failure): the frames are \(viewer.phases), in \(exporter.begun) series")
    }
}

NSApplication.shared.setActivationPolicy(.prohibited)
MainActor.assumeIsolated { run() }
if failed { exit(1) }
print("PASS: the viewer shows after an export what it showed before")
'''

with tempfile.TemporaryDirectory(prefix='horos-movie-restores-') as folder:
    d = Path(folder)
    (d / 'main.swift').write_text(PROGRAM)
    # As it is in the checkout: the export of an earlier revision has none.
    batch = root / 'Modules/IsiXDICOMFile/Sources/SeriesExportBatch.swift'
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(d / 'main.swift'), str(batch),
                            '-o', str(d / 'test')], capture_output=True, text=True)
    if build.returncode != 0:
        print('FAIL: the exports do not compile:\n' + build.stderr[-4000:])
        sys.exit(1)
    run = subprocess.run([str(d / 'test')], capture_output=True, text=True, timeout=120)
    print(run.stdout.strip() + run.stderr.strip()[:1500])
    sys.exit(1 if run.returncode else 0)
