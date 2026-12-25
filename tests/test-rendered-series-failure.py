#!/usr/bin/env python3
"""A DICOM series of the surface rendering or of the fly-through that cannot be written whole.

endDCMExportSettings of SRView+Export.swift and flyThruQuicktimeExport of
FlyThruController.swift are compiled as they stand, with the batch of the module
(SeriesExportBatch) and its question, over doubles of the views, the alerts, the
import and a DICOM writer that fails from image k on, as on a full disk.

- The export stops there, one alert says how many images were written of how
  many, and they are imported or deleted as the user answers. The images that
  failed used to be left out, and the rest imported as the whole series, or
  nothing said when there was none.
- The view has its size and its camera back, and the window of progress is
  closed, before the alert.
- An image the view cannot give stops the series too; the current image of the
  surface rendering has the alert of one image.
- An export without a failure imports every image, with no alert.
- The film and the series of a fly-through of a 4D series have every frame of
  the path: they used to be cut to a multiple of the number of times, and were
  empty with fewer frames than times.
- Each image of the fly-through is written over the file of the phase it shows,
  whose times it keeps; they were all written over that of the first one.
"""
import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def member(path, signature):
    source = (root / path).read_text(encoding='utf-8')
    start = source.index(signature)
    return source[start:source.index('\n    }\n', start) + 7].replace('@IBAction ', '')


SURFACE = member('Horos/Sources/SRView+Export.swift', '    @IBAction @objc(endDCMExportSettings:)')
FLY = ''.join(member('Horos/Sources/FlyThruController.swift', signature) for signature in (
    '    private func firstImageOfPhaseShown()', '    @IBAction public func flyThruQuicktimeExport(')).replace('public ', '')
QUESTION = (root / 'Horos/Sources/SeriesExportBatch+Import.swift').read_text(encoding='utf-8').replace('import IsiXDICOMFile\n', '')

PROGRAM = r'''
import AppKit

@MainActor var failed = false
@MainActor func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }

let HorosAlertDefaultResponse = 1
@MainActor enum Log {
    static let folder = CommandLine.arguments[1]
    static var alerts: [String] = [], imports = false, writes = 0, failsAt = 0, blankAt = 0, pictures = 0
    static var imported: [String] = [], waitsOpen = 0, resized = false
    static var frames = 5, times = 1, filmed = -1, sources: [String?] = []
    static var files: [String] { try! FileManager.default.contentsOfDirectory(atPath: folder).sorted() }
}
enum HorosAlertPanel {
    @MainActor @discardableResult static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        check(Log.waitsOpen == 0 && !Log.resized, "an alert while the export still holds the window")
        Log.alerts.append(message)
        return alternateButton == nil || Log.imports ? 1 : 0
    }
}
@MainActor enum ViewSecondaryCapture { static func reportFailure() { Log.alerts.append("one image") } }
@MainActor final class GeneratedSeriesImport {
    static let process = GeneratedSeriesImport()
    func add(_ paths: [Any]) { Log.imported += paths.map { ($0 as! String as NSString).lastPathComponent } }
}
final class Progress { var maxValue = 0.0 }
@MainActor final class Wait {
    init?(string: String) {}
    func showWindow(_ sender: Any?) { Log.waitsOpen += 1 }
    func progress() -> Progress? { nil }
    func increment(by step: Int) {}
    func close() { Log.waitsOpen -= 1 }
}
final class DCMPix { let srcFile: String?, frameNo = 0; init(_ file: String? = nil) { srcFile = file } }
@MainActor final class DICOMExport {
    var anatomyFrame: Int?
    var source: String?
    func setSourceFile(_ file: String?) { source = file }
    func setSeriesNumber(_ number: Int) {}
    func setSeriesDescription(_ name: String?) {}
    func beginSeries(withNumber number: Int) {}
    func clearGeometry() {}
    func setOrientation(_ o: UnsafeMutablePointer<Float>) {}
    func setPixelSpacing(_ x: Float, _ y: Float) {}
    func setPixelData(_ data: UnsafeMutablePointer<UInt8>, samplesPerPixel: Int32, bitsPerSample: Int32, width: Int, height: Int) {}
    func writeNextAsPlaneOfItsOwn() {}
    func writeDCMFile(_ path: String?) -> String! {
        Log.writes += 1
        Log.sources.append(source)
        if Log.failsAt > 0 && Log.writes >= Log.failsAt { return nil }
        let path = Log.folder + "/\(Log.writes).dcm"
        FileManager.default.createFile(atPath: path, contents: Data([1]))
        return path
    }
}
enum VolumeRenderingPreferences { static let exportOrientationIn3DExport = 0 }
struct Preferences { subscript(_ key: Int) -> Bool { true } }
struct Graph { let preferences = Preferences() }
@MainActor func picture() -> UnsafeMutablePointer<UInt8>? {
    Log.pictures += 1
    return Log.pictures == Log.blankAt ? nil : malloc(3)!.assumingMemoryBound(to: UInt8.self)
}

// The surface rendering.
final class Cell { var tag = 0 }
final class Matrix { let cell = Cell(); func selectedCell() -> Cell? { cell } }
final class Slider { var intValue: Int32 = 0 }
final class Name { let stringValue = "Turn" }
final class Sheet {
    func makeFirstResponder(_ responder: NSResponder?) {}
    func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse) {}
}
final class Camera { var position = 0.0, focalPoint = 0.0, viewUp = 0.0, phase = 0 }
final class Scene {
    let camera = Camera()
    var actors = ["outline"], texts = ["letters"]
    func contains(_ actor: String) -> Bool { actors.contains(actor) }
    func addActor(_ actor: String) { actors.append(actor) }
    func removeActor(_ actor: String) { actors.removeAll { $0 == actor } }
    func addText(_ text: String) { texts.append(text) }
    func removeText(_ text: String) { texts.removeAll { $0 == text } }
    func resetCameraClippingRange() {}
}
@MainActor final class SRView: NSObject {
    let scene = Scene(), processGraph = Graph()
    var outline: String? = "outline", textX: String? = "letters"
    var exportDCM: DICOMExport?, exportDCMWindow: Sheet?, firstObject: DCMPix?, dcmSeriesName: Name?
    var dcmframesSlider: Slider? = Slider(), dcmrotation: Matrix? = Matrix(), dcmorientation: Matrix? = Matrix(), dcmExportMode: Matrix? = Matrix()
    var numberOfFramesValue = 0, rotationValue: Float = 0, rotationOrientation = 0
    func setViewSizeToMatrix3DExport() { Log.resized = true }
    func restoreViewSizeAfterMatrix3DExport() { Log.resized = false }
    func getRawPixels(_ w: UnsafeMutablePointer<Int>, _ h: UnsafeMutablePointer<Int>, _ s: UnsafeMutablePointer<Int>, _ b: UnsafeMutablePointer<Int>,
                      _ screen: Bool, _ bits: Bool) -> UnsafeMutablePointer<UInt8>? { picture() }
    func getOrientation(_ o: UnsafeMutablePointer<Float>) {}
    func azimuth(_ angle: Float) { scene.camera.position += Double(angle) }
    func vertical(_ angle: Float) { scene.camera.position += Double(angle) }
    func display() {}
SURFACE
}

// The fly-through.
final class QuicktimeExport {
    @MainActor init?(selector: Any, _ method: Selector, _ frames: Int) { Log.filmed = frames }
    func createMovieQTKit(_ open: Bool, _ files: Bool, _ name: String?) -> String! { nil }
}
@MainActor final class FlyView {
    func getRawPixels(_ w: UnsafeMutablePointer<Int>, _ h: UnsafeMutablePointer<Int>, _ s: UnsafeMutablePointer<Int>, _ b: UnsafeMutablePointer<Int>,
                      _ screen: Bool, _ bits: Bool) -> UnsafeMutablePointer<UInt8>? { picture() }
    func getOrientation(_ o: UnsafeMutablePointer<Float>) {}
    var getResolution: (() -> Double)? { nil }
}
func flyThruView(_ view: FlyView?) -> FlyView? { view }
@MainActor class Controller3D: NSObject {
    let shown = FlyView()
    func view() -> FlyView? { shown }
    func pixList() -> NSArray? { [DCMPix("phase 0"), DCMPix("phase 0, last")] }
    func movieFrames() -> Int { Log.times }
    func fileList() -> NSArray? { NSArray(object: ["series": ["study": ["name": "Fly"]]]) }
}
@MainActor final class VRController: Controller3D {
    var phase = 0
    func curPixList() -> NSArray? { [DCMPix("phase \(phase)"), DCMPix("phase \(phase), last")] }
}
@MainActor final class Adapter {
    weak var controller: VRController?
    func prepareMovieGenerating() { Log.resized = true }
    func endMovieGenerating() { Log.resized = false }
    // As the volume rendering does: the camera has the phase it was given.
    func setCurrentViewToCamera(_ camera: Camera?) { if let camera { controller?.phase = camera.phase } }
    func getCurrentCameraImage(_ quality: Bool) -> NSImage? { nil }
}
@MainActor final class Path { let numberOfFrames = Int32(Log.frames); let pathCameras: NSArray? = NSArray(array: (0..<Log.frames).map { Path.camera($0) })
    static func phase(_ frame: Int) -> Int { frame * 3 % Log.times }
    static func camera(_ frame: Int) -> Camera { let camera = Camera(); camera.phase = phase(frame); return camera }
}
final class Field { func selectText(_ sender: Any?) {} }
@MainActor final class FlyThruController: NSObject {
    let controller3D: Controller3D?, ftAdapter: Adapter? = Adapter(), flyThru: Path? = Path()
    let numberOfFramesTextField: Field? = nil, preferenceStore = Preferences(), dcmSeriesName = "Fly"
    var exportFormat: Int32 = 1, levelOfDetailType: Int32 = 0
    func window3DController() -> Controller3D? { controller3D }
    init(_ controller: Controller3D) {
        controller3D = controller
        ftAdapter?.controller = controller as? VRController
    }
    func setMovieFrame(forShortIndex index: Int16) { (controller3D as? VRController)?.phase = Int(index) % Log.times }
    @objc func imageForFrame(_ frame: NSNumber?, maxFrame: NSNumber?) -> NSImage? { nil }
FLY
}

@MainActor func run() {
    func prepare(failsAt: Int, blankAt: Int, imports: Bool) {
        for file in Log.files { try! FileManager.default.removeItem(atPath: Log.folder + "/" + file) }
        (Log.alerts, Log.imported, Log.writes, Log.pictures) = ([], [], 0, 0)
        (Log.failsAt, Log.blankAt, Log.imports) = (failsAt, blankAt, imports)
    }
    let ok = NSButton()
    ok.tag = 1
    func surface(_ mode: Int, failsAt: Int = 0, blankAt: Int = 0, imports: Bool = false) {
        prepare(failsAt: failsAt, blankAt: blankAt, imports: imports)
        let view = SRView()
        view.dcmframesSlider?.intValue = 5
        view.dcmExportMode?.cell.tag = mode
        view.endDCMExportSettings(ok)
        check(view.scene.actors == ["outline"] && view.scene.texts == ["letters"], "the outline or the letters are not back")
        let failure = failsAt + blankAt > 0
        check(view.scene.camera.position == (mode == 0 || failure ? 0 : 180), "the camera is left at \(view.scene.camera.position)")
    }
    func fly(failsAt: Int = 0, blankAt: Int = 0, imports: Bool = false) {
        prepare(failsAt: failsAt, blankAt: blankAt, imports: imports)
        FlyThruController(Controller3D()).flyThruQuicktimeExport(nil)
    }
    for (name, export) in [("surface rendering", { surface(1, failsAt: $0, blankAt: $1, imports: $2) }),
                           ("fly-through", { fly(failsAt: $0, blankAt: $1, imports: $2) })] as [(String, (Int, Int, Bool) -> Void)] {
        for imports in [true, false] {
            let kept = imports ? ["1.dcm", "2.dcm"] : []
            for (failsAt, blankAt) in [(3, 0), (0, 3)] {
                export(failsAt, blankAt, imports)
                check(Log.pictures == 3, "\(name): \(Log.pictures) images tried, the third fails")
                check(Log.alerts.count == 1 && Log.alerts[0].contains(": 2 of 5 images"), "\(name): \(Log.alerts)")
                check(Log.imported == kept && Log.files == kept, "\(name): imported \(Log.imported), in the folder \(Log.files)")
            }
        }
        export(1, 0, true)
        check(Log.alerts.count == 1 && Log.alerts[0].contains(": 0 of 5 images") && Log.imported.isEmpty, "\(name), no image: \(Log.alerts)")
        export(0, 0, false)
        check(Log.alerts.isEmpty && Log.imported == (1...5).map { "\($0).dcm" }, "\(name) without a failure: \(Log.alerts) \(Log.imported)")
        check(Log.waitsOpen == 0 && !Log.resized, "\(name): the window is not as it was")
    }
    // A 4D series: every frame of the path, whether or not the times divide them, and with more times than frames.
    for (frames, times) in [(50, 20), (10, 20), (40, 20), (5, 1)] {
        (Log.frames, Log.times) = (frames, times)
        fly()
        check(Log.imported.count == frames && Log.alerts.isEmpty, "\(frames) frames, \(times) times: \(Log.imported.count) images")
        let film = FlyThruController(Controller3D())
        film.exportFormat = 0
        film.flyThruQuicktimeExport(nil)
        check(Log.filmed == frames, "\(frames) frames, \(times) times: a film of \(Log.filmed)")
    }
    // The file each image is written over: of a series of 1, of 4 and of 20 phases, and of the surface rendering, which has one.
    for (controller, frames, times) in [(VRController(), 5, 1), (VRController(), 10, 4), (VRController(), 10, 20), (Controller3D(), 5, 1)] {
        (Log.frames, Log.times) = (frames, times)
        prepare(failsAt: 0, blankAt: 0, imports: false)
        Log.sources = []
        FlyThruController(controller).flyThruQuicktimeExport(nil)
        check(Log.sources == (0..<frames).map { "phase \(Path.phase($0))" }, "\(times) phases: written over \(Log.sources)")
    }
    for (failsAt, blankAt) in [(1, 0), (0, 1)] {
        surface(0, failsAt: failsAt, blankAt: blankAt)
        check(Log.alerts == ["one image"] && Log.imported.isEmpty, "the current image, not written: \(Log.alerts)")
    }
    surface(0)
    check(Log.alerts.isEmpty && Log.imported == ["1.dcm"], "the current image: \(Log.alerts) \(Log.imported)")
}
MainActor.assumeIsolated {
    run()
    if failed { exit(1) }
}
print("PASS: a series of the surface rendering or of the fly-through stops at the first image not written, and the user is asked once")
'''

with tempfile.TemporaryDirectory(prefix='horos-rendered-series-') as directory:
    folder = Path(directory)
    (folder / 'files').mkdir()
    (folder / 'main.swift').write_text(PROGRAM.replace('SURFACE\n', SURFACE).replace('FLY\n', FLY), encoding='utf-8')
    (folder / 'question.swift').write_text(QUESTION, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'), str(folder / 'question.swift'),
                    str(root / 'Modules/IsiXDICOMFile/Sources/SeriesExportBatch.swift'), '-o', str(folder / 'test')], check=True)
    raise SystemExit(subprocess.run([str(folder / 'test'), str(folder / 'files')], timeout=60).returncode)
