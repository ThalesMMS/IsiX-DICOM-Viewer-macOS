#!/usr/bin/env python3
"""The volume rendering player uploads each time of a 4D series once.

Each change of time let go of the volume on the GPU and copied the next one, at
every lap of the player. The volumes of the times shown stay on the GPU now,
within a limit, and go when their voxels change or the window closes.

VRController+VolumeMetal.swift and the renderer run whole, on Metal, over a
stand-in of the window whose -setMovieFrame: and -updateVolumeData: are those of
VRController+Movie.swift. Uploads are counted and the projection of each time is
read, of the image and of a fused series:
- laps after the first upload nothing, and show each time's values;
- a time edited while another is shown, a change of every time told of one only
  (a filter in the 2D viewer), one the view makes itself and an edit in the fused
  series' viewer all show when their time comes; another series' edit costs nothing;
- the bytes on the GPU are those of the times held, and none once the window
  lets go of them; past the limit the times that fit stay, and the others are
  uploaded again.

    python3 tests/test-vr-4d-held-volumes.py [--measure]

--measure times a change of time of a volume of 512 x 512 x 250 with and without
the volumes held, in the volume renderer, and with one texture and a new one in
the MPR's reslicer, and gives what the renderer's own performance trace counts.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the compiler
import process_graph_stand_in  # the Metal sources read their development switches through PreferencesSource

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ['VolumeAllocation.swift', 'VolumeSession.swift', 'MPRMetalReslicer.swift', 'VolumeMetalRenderer.swift', 'MetalPerformanceTrace.swift',
           'MetalComputePipelineCache.swift', 'Metal4ComputeSubmitter.swift', 'VRController+VolumeMetal.swift']


def method(declaration):
    text = (ROOT / 'Horos/Sources/VRController+Movie.swift').read_text(encoding='utf-8')
    found = re.search(r'\n    [^\n]*?(' + re.escape(declaration) + r'.*?\n    \})\n', text, re.S)
    if not found:
        sys.exit(f'FAIL: no {declaration} in VRController+Movie.swift; this test needs a new look')
    return found.group(1)


view = (ROOT / 'Horos/Sources/VRView+Volume.swift').read_text(encoding='utf-8')
shown = view[view.index('    func showMovieFrame('):]
shown = shown[:shown.index('\n    }\n')]
if 'horosVolumeMetalRelease' in shown or 'cinematic?.invalidate()' not in shown:
    sys.exit('FAIL: a change of time lets go of the volumes, or goes on refining the picture of the time before')
if view.count('horos_controller?.horosVolumeMetalRelease()') != 1:
    sys.exit('FAIL: a volume read again is no longer let go of first')

DRIVER = r'''
import AppKit
import Metal
import simd

enum FourDSeriesGuard { static func wrappedIndex(_ index: Int, count: Int) -> Int { index % count } }
final class Slider { var intValue: Int32 = 0 }
final class Cinematic { func invalidate() {} }
final class Pix: NSObject { let isRGB = false }
typealias DCMPix = Pix

let side = 8, voxelCount = side * side * side
/// A series of times whose voxels all have one value.
final class Series {
    let lists: [NSMutableArray], volumes: [NSMutableData]
    init(_ values: [Float]) {
        lists = values.map { _ in NSMutableArray(object: Pix()) }
        volumes = values.map { _ in NSMutableData(length: voxelCount * 4)! }
        for (time, value) in values.enumerated() { fill(time, value) }
    }
    func fill(_ time: Int, _ value: Float) {
        volumes[time].mutableBytes.assumingMemoryBound(to: Float.self).update(repeating: value, count: voxelCount)
    }
}
final class ViewerController {
    let series: Series
    init(_ series: Series) { self.series = series }
    func maxMovieIndex() -> Int16 { Int16(series.lists.count) }
    func pixList(_ time: Int) -> NSMutableArray! { series.lists[time] }
}
final class View: NSObject {
    let cinematic: Cinematic? = Cinematic()
    unowned let window: VRController
    init(_ window: VRController) { self.window = window }
    func snapshot(_ volume: NSData) -> NSDictionary {
        ["volume": volume, "volumeWidth": side, "volumeHeight": side, "volumeDepth": side, "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
         "camera": [3.5, 3.5, -20, 3.5, 3.5, 3.5, 0, 1, 0, 1, 2, 30], "near": 0, "far": -1, "level": 50, "width": 100, "clut": NSMutableData(length: 1024)!,
         "opacity": [0, 0, 256, 1], "mode": 1, "shading": [0, 0.15, 0.9, 0.3, 15], "sampleStep": 1, "scalarBackground": -1]
    }
    func horosVolumeSnapshot() -> NSDictionary { snapshot(window.volumeData[Int(window.curMovieIndexStorage)]!) }
    // As the view's: the times stay, and a volume read again is let go of first.
    func showMovieFrame(_ volume: UnsafeMutablePointer<Float>!) {}
    func movieChangeSource(_ volume: UnsafeMutablePointer<Float>!) { window.horosVolumeMetalRelease() }
    func recomputeValueFactorAfterRangeChange() -> Bool { false }
}
final class VRController: NSObject {
    let pixLists: [NSMutableArray?], volumeData: [NSData?], blendingControllerStorage: ViewerController?
    let maxMovieIndex: Int16, moviePosSlider: Slider? = Slider()
    var curMovieIndexStorage: Int16 = 0, vrView: View?
    var volumeView: View? { vrView }
    static let horosReadFromFilesKey = "read"
    var volumeRangeAwaited = false, horos_windowWillClose = false
    struct Scale { func describesValues(of slice: Pix) -> Bool { true } }
    let undoScale: Scale? = nil
    func horosForgetUndo() {}
    func readRange() {}
    func horosVolumeMayHaveChangedElsewhere() {}
    func horosVolumeWasReadFromFiles(tiltGone: Bool) {}
    func displayROIVolumes() {}
    func notifyVolumeManager() {}
    func titleFollows(time: Int) {}
    func curPixList() -> NSMutableArray! { pixLists[Int(curMovieIndexStorage)] }
    init(_ series: Series, fused: ViewerController? = nil) {
        (pixLists, volumeData, maxMovieIndex, blendingControllerStorage) = (series.lists, series.volumes, Int16(series.lists.count), fused)
        super.init()
        vrView = View(self)
    }
    METHODS

    /// The largest value the rays of the picture of the time shown met.
    func value(fused: Bool = false) throws -> Float {
        let scalars = NSMutableData(length: 16 * 4)!
        let snapshot = fused ? vrView!.snapshot(blendingControllerStorage!.series.volumes[Int(curMovieIndexStorage)]) : horosVolumeSnapshot()
        _ = try horosVolumeMetalRender(snapshot, fused: fused, width: 4, height: 4, imageRegion: [], geometryDepth: nil, scalarOut: scalars)
        return UnsafeBufferPointer(start: scalars.bytes.assumingMemoryBound(to: Float.self), count: 16).max()!
    }
    func renderer(fused: Bool = false) -> VolumeRendererBridge? {
        VolumeMetalSlots.get(self, fused ? VolumeMetalSlots.key(&VolumeMetalSlots.fusedRenderer) : VolumeMetalSlots.key(&VolumeMetalSlots.renderer)) as? VolumeRendererBridge
    }
    func tell(_ list: NSMutableArray, _ info: [String: Any]? = nil) { updateVolumeData(Notification(name: Notification.Name("update"), object: list, userInfo: info)) }
}

@main @MainActor struct Check {
    static var failed = false
    static func check(_ value: Bool, _ message: String) { if !value { failed = true; print("FAIL: " + message) } }

    static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { print("skipped: no Metal device"); exit(2) }
        if CommandLine.arguments.contains("--measure") { try measure(device); return }
        let bytes = voxelCount * 4, series = Series([10, 20, 30, 40]), other = Series([1, 2, 3, 4])
        let window = VRController(series, fused: ViewerController(other))
        func lap(_ image: [Float], _ fused: [Float], _ what: String) throws -> Int {
            let before = (window.renderer()?.volumeUploads ?? 0) + (window.renderer(fused: true)?.volumeUploads ?? 0)
            for time in 0..<4 {
                window.setMovieFrame(time)
                let read = [try window.value(), try window.value(fused: true)]
                check(read == [image[time], fused[time]], "\(what): time \(time) shows \(read), not \([image[time], fused[time]])")
            }
            return window.renderer()!.volumeUploads + window.renderer(fused: true)!.volumeUploads - before
        }
        check(try lap([10, 20, 30, 40], [1, 2, 3, 4], "the first lap") == 8, "the first lap does not upload each time once")
        for number in 2...3 { check(try lap([10, 20, 30, 40], [1, 2, 3, 4], "lap \(number)") == 0, "lap \(number) uploads a volume again") }
        check(window.horosVolumeMetalBytes() == 8 * bytes, "\(window.horosVolumeMetalBytes()) bytes on the GPU, not \(8 * bytes)")
        // Time 3 is shown. An edit of time 1 in the 2D viewer.
        series.fill(1, 21); window.tell(series.lists[1])
        check(try lap([10, 21, 30, 40], [1, 2, 3, 4], "time 1 edited") <= 4, "an edit of the series uploads the fused one again")
        // A filter of every time, told of the one the 2D viewer shows: time 0.
        for time in 0..<4 { series.fill(time, Float(time) + 5) }
        window.tell(series.lists[0])
        _ = try lap([5, 6, 7, 8], [1, 2, 3, 4], "a filter")
        // The same, told of the time this window shows, and then by its own view.
        for time in 0..<4 { series.fill(time, Float(time) + 50) }
        window.tell(series.lists[3])
        _ = try lap([50, 51, 52, 53], [1, 2, 3, 4], "a filter told of the time shown")
        series.fill(2, 60); window.tell(series.lists[2], ["sender": window.vrView!])
        _ = try lap([50, 51, 60, 53], [1, 2, 3, 4], "a cut of the view")
        for time in 0..<4 { other.fill(time, Float(time) + 90) }
        window.tell(other.lists[1])
        check(try lap([50, 51, 60, 53], [90, 91, 92, 93], "the fused series edited") == 4, "an edit of the fused series does not upload its times alone")
        window.tell(Series([0]).lists[0])
        check(try lap([50, 51, 60, 53], [90, 91, 92, 93], "another series edited") == 0, "an edit of another series uploads a volume again")
        weak var renderer = window.renderer()
        window.horosVolumeMetalRelease()
        check(window.horosVolumeMetalBytes() == 0 && renderer?.volumeBytes == 0, "volumes let go of stay on the GPU")
        _ = try lap([50, 51, 60, 53], [90, 91, 92, 93], "shown again")
        autoreleasepool { window.horosVolumeMetalDropRenderers() }
        check(renderer == nil && window.horosVolumeMetalBytes() == 0, "the renderer outlives the closing of the window")

        // Five times where three fit, on either submission.
        for backend in [MetalComputeBackend.metal3, .metal4] where backend == .metal3 || Metal4ComputeSubmitter.isSupported(device) {
            let bridge = try VolumeRendererBridge.make(device: device, backend: backend), many = Series([1, 2, 3, 4, 5])
            let identity: [NSNumber] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
            var former: NSData?, most = 0
            for lap in 1...6 {
                let before = bridge.volumeUploads
                for volume in many.volumes {
                    if try !bridge.showHeldVolume(of: volume, leaving: former, width: side, height: side, depth: side, transform: identity, colour: false, limit: 3 * bytes) {
                        try bridge.uploadVolume(volume, width: side, height: side, depth: side, transform: identity)
                    }
                    former = volume
                    most = max(most, bridge.volumeBytes)
                }
                check(lap == 1 || bridge.volumeUploads - before <= 3, "\(bridge.backendName), lap \(lap) past the limit: \(bridge.volumeUploads - before) of 5 times uploaded again")
            }
            check(most == 3 * bytes, "\(bridge.backendName): \(most) bytes on the GPU where \(3 * bytes) are allowed")
            // Placed or read otherwise, a volume is not the one held.
            var moved = identity; moved[3] = 5
            check(try !bridge.showHeldVolume(of: many.volumes[3], leaving: former, width: side, height: side, depth: side, transform: moved, colour: false, limit: 3 * bytes)
                  && !bridge.isReady, "\(bridge.backendName): a volume held in another place is shown there")
        }
        // The limit follows the machine's: volumes past it are shown one at a time.
        let bridge = try VolumeRendererBridge.make()
        check(bridge.heldVolumesLimit > 0 && bridge.heldVolumesLimit <= Int(device.recommendedMaxWorkingSetSize / 4), "the limit is not a quarter of what Metal advises")
        if failed { exit(1) }
        print("PASS: the volume rendering player uploads each time of a 4D series once, and again only when its voxels change")
    }

    /// Milliseconds of a change of time, the median of nine.
    static func measure(_ device: MTLDevice) throws {
        let w = 512, h = 512, d = 250, identity: [NSNumber] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        let volumes = (0..<2).map { time -> NSData in
            let data = NSMutableData(length: w * h * d * 4)!, values = data.mutableBytes.assumingMemoryBound(to: Float.self)
            for i in 0..<w * h * d { values[i] = Float((i * 7 + time) % 4001) - 1000 }
            return NSData(bytesNoCopy: data.mutableBytes, length: data.length) { _, _ in _ = data }
        }
        /// The samples the trace has of an operation, on either submission.
        func traced(_ operation: String) -> String {
            let samples = (MetalPerformanceTrace.snapshot()["samples"] as? [[String: Any]] ?? [])
                .filter { ($0["operation"] as? String)?.hasPrefix(operation) == true }
            let total = samples.compactMap { ($0["total_ms"] as? NSNumber)?.doubleValue }.reduce(0, +)
            return String(format: "%d of \(operation), %.0f ms", samples.count, total)
        }
        func median(_ body: (Int) throws -> Void) rethrows -> Double {
            for i in 0..<4 { try body(i) }
            let times = try (0..<9).map { i -> Double in
                let start = DispatchTime.now().uptimeNanoseconds
                try body(i)
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            }
            return times.sorted()[4]
        }
        try autoreleasepool {
            let bridge = try VolumeRendererBridge.make()
            let uploaded = try median { i in
                bridge.releaseVolume()
                try bridge.uploadVolume(volumes[i % 2], width: w, height: h, depth: d, transform: identity)
            }
            let anew = traced("vr.upload")
            bridge.releaseVolume()
            MetalPerformanceTrace.reset()
            var former: NSData?
            let held = try median { i in
                if try !bridge.showHeldVolume(of: volumes[i % 2], leaving: former, width: w, height: h, depth: d, transform: identity, colour: false, limit: .max) {
                    try bridge.uploadVolume(volumes[i % 2], width: w, height: h, depth: d, transform: identity)
                }
                former = volumes[i % 2]
            }
            print(String(format: "volume rendering, \(bridge.backendName), 512 x 512 x 250: %.2f ms a change of time uploaded, %.4f ms held", uploaded, held))
            print("    in the trace, 13 changes between two times: \(anew) uploaded, \(traced("vr.upload")) held")
            bridge.releaseVolume()
        }
        MetalPerformanceTrace.reset()
        try autoreleasepool {
            let engine = try MPRMetalReslicer(device: device, backend: MetalComputeBackend.host(device: device).backend)
            let times = try volumes.map { try ResliceVolume(width: w, height: h, depth: d, voxels: $0 as Data, voxelToWorld: matrix_identity_float4x4) }
            let kept = try median { try engine.upload(times[$0 % 2]) }
            let anew = try median { engine.release(); try engine.upload(times[$0 % 2]) }
            print(String(format: "MPR, 512 x 512 x 250: %.2f ms a change of time with a new texture, %.2f ms in the same one", anew, kept))
        }
    }
}
'''
measured = sys.argv[1:] == ['--measure']
with tempfile.TemporaryDirectory(prefix='horos-vr-4d-held-') as directory:
    work = Path(directory)
    methods = '\n\n    '.join(method(each) for each in ('func setMovieFrame(', 'func updateVolumeData(', 'func volumeValuesChanged('))
    (work / 'Check.swift').write_text(DRIVER.replace('METHODS', methods, 1))
    build = subprocess.run(['xcrun', 'swiftc', '-O', '-swift-version', '5', '-parse-as-library', '-suppress-warnings',
                            *[str(ROOT / 'Horos/Sources' / name) for name in SOURCES], *process_graph_stand_in.swift_flags(work / 'isix'),
                            str(work / 'Check.swift'), '-o', str(work / 'check')], capture_output=True, text=True)
    if build.returncode:
        print(build.stderr[-6000:])
        sys.exit('FAIL: the window and its renderers do not compile over the stand-ins')
    sys.exit(subprocess.run([str(work / 'check'), *(['-HorosMetalPerformanceTrace', 'YES', '--measure'] if measured else [])], timeout=300).returncode)
