#!/usr/bin/env python3
"""The rotations the volume rendering window exports: the movie and the DICOM series.

The methods of VRView+Export.swift that turn the camera are compiled as they
stand over doubles of the view, its sheets, the movie and the DICOM exporter;
the camera turns about its view-up through its focal point, as VTK's does.

- A series of several phases gives the number of images asked for. It was
  rounded down to a multiple of the phases: fewer images than phases made none.
- No rotation is by an angle that is not finite, a movie of no frame included:
  the movie asks for its first frame once more at its end, and a turn divided by
  no frame left a camera that shows nothing and was saved with the series.
- The first frame of the movie is the view it was asked from, the others are one
  step apart, and the camera is back where it was at the end: of a movie
  written, cancelled, failed or given up at the save panel. It was left one step
  further, or where the movie had stopped.
- A rotation or a 4D series exported as DICOM stops at the first image that
  cannot be written, and one alert asks what to do with those before it; the
  image shown keeps an alert of its own. Each image after the first failure
  raised an alert, and those before were imported without a word.
- A DICOM rotation gives the view back too: whole, by half a turn, or stopped.
- Each image is written over the file of the first image of its own phase, the
  one shown, a phase of the rotation or one of the 4D series. It was the file of
  the phase the view was opened with, whose times all the images had.
"""
import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/VRView+Export.swift').read_text(encoding='utf-8')


def method(signature):
    start = source.index(signature)
    return source[start:source.index('\n    }\n', start) + 7]


METHODS = '\n'.join(method(signature) for signature in (
    '    @objc(imageForFrame:maxFrame:)', '    @IBAction @objc(endDCMExportSettings:)', '    private func exportDICOMFiles(',
    '    private func cameraReturn(',
    '    @objc(exportDCMCurrentImageIn16bit:)', '    final var firstImageOfPhaseShown', '    @IBAction @objc(endQuicktimeSettings:)')).replace('@IBAction ', '')
QUESTION = (root / 'Horos/Sources/SeriesExportBatch+Import.swift').read_text(encoding='utf-8').replace('import IsiXDICOMFile\n', '').replace('@MainActor ', '')

WRITE = method('    func writeDCMCurrentImage(in16bit fullDepth: Bool)')
at = [WRITE.find(needed) for needed in ('let source = firstImageOfPhaseShown', 'exportDCM.setSourceFile(source?.srcFile)',
                                        'exportDCM.anatomyFrame = source?.frameNo', 'exportDCM.writeDCMFile(nil)')]
if -1 in at or at != sorted(at):
    raise SystemExit('FAIL: the volume rendering does not write its image over the file of the phase shown')

PROGRAM = r'''
import AppKit

var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }

final class Choice { var tag: Int; init(_ tag: Int) { self.tag = tag }; func selectedTag() -> Int { tag }; var isEnabled = true }
func selectedTag(_ choice: Choice?) -> Int { choice?.tag ?? 0 }
func senderTag(_ sender: Any?) -> Int { 1 }
func seriesNumberMinuteAndSecond() -> Int { 0 }
final class Slider { var intValue: Int32 = 0 }
final class Name { var stringValue = "Rotation" }
final class Sheet {
    func makeFirstResponder(_ responder: NSResponder?) {}
    func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse) {}
}
final class DCMPix: NSObject { let srcFile: String; init(_ file: String) { srcFile = file } }
final class VRController: NSObject {
    var lists: [NSMutableArray] = []
    func curPixList() -> NSMutableArray! { lists.indices.contains(phase) ? lists[phase] : nil }
    var phases: Int16 = 1, phase = 0
    func movieFrames() -> Int16 { phases }
    func setMovieFrame(_ frame: Int) { phase = frame }
    func fileList() -> [Any]? { nil }
}
final class Window { var windowController: NSObject? }
final class Progress { var maxValue = 0.0 }
final class Wait {
    init?(string: String) {}
    func showWindow(_ sender: Any?) {}
    func progress() -> Progress? { nil }
    func setCancel(_ value: Bool) {}
    func increment(by step: Int) {}
    func aborted() -> Bool { false }
    func close() {}
}
enum HorosObjCException {
    /// What an export that raises has done by then.
    static var raisingAfter: (() -> Void)?
    static func caught(_ body: () -> Void) -> NSException? {
        guard let raisingAfter else { body(); return nil }
        raisingAfter()
        return NSException(name: .genericException, reason: "the export raised")
    }
}
final class DICOMExport { func setSeriesNumber(_ number: Int) {} }
final class GeneratedSeriesImport {
    static let process = GeneratedSeriesImport()
    var files: [String] = []
    @discardableResult func add(_ paths: [Any]) -> [Any]? { files += paths.compactMap { $0 as? String }; return nil }
}
let HorosAlertDefaultResponse = 1
enum HorosAlertPanel {
    static var alerts: [String] = [], imports = false
    @discardableResult static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        alerts.append(message)
        return alternateButton == nil || imports ? 1 : 0
    }
}
enum ViewSecondaryCapture { static func reportFailure() { HorosAlertPanel.alerts.append("one image") } }

/// VTK's camera, as far as a rotation reaches it.
final class Camera {
    var position = [3.0, -100.0, 7.0], focalPoint = [3.0, 0.0, 7.0], viewUp = [0.0, 0.0, 1.0], angles: [Float] = []
    func turn(about k: [Double], _ degrees: Float) {
        angles.append(degrees)
        clippingRange[0] += 1
        let a = Double(degrees) * .pi / 180, v = (0..<3).map { position[$0] - focalPoint[$0] }
        let kv = [k[1] * v[2] - k[2] * v[1], k[2] * v[0] - k[0] * v[2], k[0] * v[1] - k[1] * v[0]]
        let kd = zip(k, v).reduce(0) { $0 + $1.0 * $1.1 }
        position = (0..<3).map { focalPoint[$0] + v[$0] * cos(a) + kv[$0] * sin(a) + k[$0] * kd * (1 - cos(a)) }
    }
    var clippingRange = [10.0, 900.0]
    func getCameraPosition(_ p: UnsafeMutablePointer<Double>) { for i in 0..<3 { p[i] = position[i] } }
    func getCameraFocalPoint(_ p: UnsafeMutablePointer<Double>) { for i in 0..<3 { p[i] = focalPoint[i] } }
    func getCameraViewUp(_ p: UnsafeMutablePointer<Double>) { for i in 0..<3 { p[i] = viewUp[i] } }
    func getCameraClippingRange(_ p: UnsafeMutablePointer<Double>) { (p[0], p[1]) = (clippingRange[0], clippingRange[1]) }
    func setCameraPosition(_ p: UnsafePointer<Double>) { position = (0..<3).map { p[$0] } }
    func setCameraFocalPoint(_ p: UnsafePointer<Double>) { focalPoint = (0..<3).map { p[$0] } }
    func setCameraViewUp(_ p: UnsafePointer<Double>) { viewUp = (0..<3).map { p[$0] } }
    func setCameraClippingRangeNear(_ near: Double, far: Double) { clippingRange = [near, far] }
    var place: [Double] { position + focalPoint + viewUp + clippingRange }
    func setRendererDraws(_ draws: Bool) {}
    func hideCropBox() {}
    func removeOutline() {}
    func showCornerText(_ shows: Bool) {}
}

/// Asks for the frames as the movie does, and for the first again at its end.
final class QuicktimeExport {
    enum End { case written, cancelled, failed, givenUp }
    static var frames = 0, end = End.written, places: [[Double]] = []
    let view: VRView, selector: Selector, count: Int
    init?(selector view: VRView, _ selector: Selector, _ count: Int) { (self.view, self.selector, self.count) = (view, selector, count) }
    func createMovieQTKit(_ open: Bool, _ produce: Bool, _ name: String?) {
        func ask(_ frame: Int) { _ = view.perform(selector, with: NSNumber(value: frame), with: NSNumber(value: count)) }
        if Self.end == .givenUp { return }
        for frame in 0..<count {
            ask(frame)
            Self.places.append(view.horos_vtk.position)
            Self.frames += 1
            if Self.end != .written && frame == 2 { break }
        }
        ask(0)
    }
}

final class VRView: NSObject {
    var needsDisplay = false
    let horos_vtk = Camera()
    var window: Window? = Window()
    let horos_controller: VRController? = VRController()
    let export3DWindow: Sheet? = Sheet(), exportDCMWindow: Sheet? = Sheet()
    let framesSlider: Slider? = Slider(), dcmframesSlider: Slider? = Slider(), dcmSeriesName: Name? = Name()
    let quality: Choice? = Choice(0), rotationMatrix: Choice? = Choice(1), orientation: Choice? = Choice(0)
    let dcmquality: Choice? = Choice(0), dcmrotation: Choice? = Choice(1), dcmorientation: Choice? = Choice(0)
    let dcmExportDepth: Choice? = Choice(0), dcmExportMode: Choice? = Choice(1)
    var horos_numberOfFrames = 0, horos_rotationValue: Float = 0, horos_rotationOrientation = 0
    var bestRenderingMode = false, renderingMode = 0, dcmSeriesString: String?, exportDCM: DICOMExport!, written = 0
    override init() { super.init(); window?.windowController = horos_controller }

    func rotation() -> Float { horos_rotationValue }
    func azimuth(_ angle: Float) { horos_vtk.turn(about: horos_vtk.viewUp, angle) }
    /// Then the view-up is made square to the new direction, as -Vertical: does.
    func vertical(_ angle: Float) {
        let camera = horos_vtk
        camera.turn(about: [1, 0, 0], angle)
        let d = (0..<3).map { camera.focalPoint[$0] - camera.position[$0] }
        camera.viewUp = [0, -d[2], d[1]].map { $0 / (d[1] * d[1] + d[2] * d[2]).squareRoot() }
    }
    func nsimageQuicktime() -> NSImage! { NSImage(size: NSSize(width: 1, height: 1)) }
    var failsAt = Int.max, sources: [String?] = []
    let horos_firstObject: DCMPix? = DCMPix("opened")
    func writeDCMCurrentImage(in16bit depth: Bool) -> String? { sources.append(firstImageOfPhaseShown?.srcFile); written += 1; return written < failsAt ? "/\(written).dcm" : nil }
    func setViewSizeToMatrix3DExport() {}
    func restoreSizeAfterMatrix3DExport() {}
    /// The capture of the volume, or of a series fused over one in colour alone.
    var horosFullDepthMode = false, horos_fusedFullDepth = false
    func prepareFullDepthCapture() {}
    func restoreFullDepthCapture() { (horosFullDepthMode, horos_fusedFullDepth) = (false, false) }
    func resetAutorotate(_ sender: Any?) {}
    func endRenderImageWithBestQuality() {}
}
extension VRView {
METHODS
}

for phases: Int16 in [1, 10] {
    for count: Int32 in [0, 1, 5, 10, 17] {
        let what = "\(count) images of a series of \(phases) phases"
        let view = VRView()
        view.horos_controller?.phases = phases
        view.framesSlider?.intValue = count
        view.dcmframesSlider?.intValue = count
        QuicktimeExport.frames = 0
        view.endQuicktimeSettings(nil)
        check(QuicktimeExport.frames == Int(count), "\(what): the movie has \(QuicktimeExport.frames)")
        GeneratedSeriesImport.process.files = []
        view.endDCMExportSettings(nil)
        check(GeneratedSeriesImport.process.files.count == Int(count), "\(what): the DICOM series has \(GeneratedSeriesImport.process.files.count)")
        check(view.horos_vtk.angles.allSatisfy(\.isFinite), "\(what): turned by \(view.horos_vtk.angles)")
        check(view.horos_vtk.position.allSatisfy(\.isFinite), "\(what): the camera is at \(view.horos_vtk.position)")
    }
}

for (rotation, degrees) in [(1, 360.0), (0, 180.0)] {
    for orientation in [0, 1] {
        for end in [QuicktimeExport.End.written, .cancelled, .failed, .givenUp] {
            let what = "a movie of \(Int(degrees)) degrees, orientation \(orientation), \(end)"
            let view = VRView(), before = view.horos_vtk.place
            view.framesSlider?.intValue = 20
            view.rotationMatrix?.tag = rotation
            view.orientation?.tag = orientation
            (QuicktimeExport.end, QuicktimeExport.places) = (end, [])
            for _ in 0..<2 { view.endQuicktimeSettings(nil) }
            check(view.horos_vtk.place == before && view.needsDisplay, "\(what): the camera is left at \(view.horos_vtk.place), not \(before)")
            let frames = end == .written ? 20 : end == .givenUp ? 0 : 3, places = QuicktimeExport.places
            check(places.count == 2 * frames, "\(what): \(places.count) frames")
            if end == .givenUp { continue }
            check(places[0] == Array(before[0..<3]) && places[frames] == places[0], "\(what): begins at \(places[0])")
            let step = zip(places[1], places[0]).map { $0 - $1 }.reduce(0) { $0 + $1 * $1 }.squareRoot()
            check(abs(step - 200 * sin(degrees / 20 * .pi / 360)) < 1e-3, "\(what): the second frame is \(step) mm away")
            check(view.horos_vtk.angles.count == 2 * (frames - 1), "\(what): \(view.horos_vtk.angles.count) turns")
        }
    }
}

// The image shown, the rotation and the 4D series, on a disk full from the third image on, or from the first.
for (mode, total) in [(0, 1), (1, 12), (2, 10)] {
    for (failsAt, imports) in [(3, true), (3, false), (1, false)] where mode != 0 || failsAt == 1 {
        let what = "mode \(mode), image \(failsAt) not written", written = failsAt - 1
        let view = VRView()
        view.horos_controller?.phases = 10
        view.dcmframesSlider?.intValue = 12
        view.dcmExportMode?.tag = mode
        view.failsAt = failsAt
        let before = view.horos_vtk.place
        (HorosAlertPanel.alerts, HorosAlertPanel.imports, GeneratedSeriesImport.process.files) = ([], imports, [])
        view.endDCMExportSettings(nil)
        check(view.written == failsAt, "\(what): \(view.written) images tried")
        check(view.horos_vtk.place == before, "\(what): the camera is left at \(view.horos_vtk.place)")
        let alerts = HorosAlertPanel.alerts
        check(alerts.count == 1 && (mode == 0 ? alerts[0] == "one image" : alerts[0].contains(": \(written) of \(total) images")), "\(what): \(alerts)")
        check(GeneratedSeriesImport.process.files == (imports ? ["/1.dcm", "/2.dcm"] : []), "\(what): imported \(GeneratedSeriesImport.process.files)")
    }
}

// The file each image is written over, of a series of 1 and of 3 phases of 2 images, opened in the phase 1 of 3.
for phases in [1, 3] {
    for (mode, expected) in [(0, [phases / 2]), (1, (0..<5).map { $0 % phases }), (2, Array(0..<phases))] {
        let view = VRView()
        view.horos_controller?.phases = Int16(phases)
        view.horos_controller?.lists = (0..<phases).map { [DCMPix("phase \($0)"), DCMPix("phase \($0), last")] }
        view.horos_controller?.phase = phases / 2
        view.dcmframesSlider?.intValue = 5
        view.dcmExportMode?.tag = mode
        view.endDCMExportSettings(nil)
        check(view.sources == expected.map { "phase \($0)" }, "mode \(mode) of \(phases) phases: written over \(view.sources)")
    }
}
check(VRView().firstImageOfPhaseShown?.srcFile == "opened", "a view without the images of its window has no file to write over")
for rotation in [0, 1] {
    let view = VRView(), before = view.horos_vtk.place
    view.dcmframesSlider?.intValue = 12
    view.dcmrotation?.tag = rotation
    view.endDCMExportSettings(nil)
    check(view.written == 12 && view.horos_vtk.place == before, "a DICOM rotation leaves the camera at \(view.horos_vtk.place)")
}
// An export that raises between the two leaves no 16-bit capture in the window, whose opacities are not those on screen.
_ = NSApplication.shared // Which is told of the exception.
for fused in [false, true] {
    let view = VRView()
    HorosObjCException.raisingAfter = { if fused { view.horos_fusedFullDepth = true } else { view.horosFullDepthMode = true } }
    view.endDCMExportSettings(nil)
    HorosObjCException.raisingAfter = nil
    check(!view.horosFullDepthMode && !view.horos_fusedFullDepth, "an export that raised leaves the capture on\(fused ? " in the fused series" : "")")
}
if failed { exit(1) }
print("PASS: the rotations of the volume rendering have the images asked for and finite angles, the movie gives the view back, a series stops at the first image not written, and each image is over the file of its phase")
'''

with tempfile.TemporaryDirectory(prefix='horos-vr-rotation-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(PROGRAM.replace('METHODS', METHODS), encoding='utf-8')
    (folder / 'question.swift').write_text(QUESTION, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'), str(folder / 'question.swift'),
                    str(root / 'Modules/IsiXDICOMFile/Sources/SeriesExportBatch.swift'), '-o', str(folder / 'test')], check=True)
    raise SystemExit(subprocess.run([str(folder / 'test')], timeout=60).returncode)
