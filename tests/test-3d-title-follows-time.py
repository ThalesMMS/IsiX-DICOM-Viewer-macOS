#!/usr/bin/env python3
"""The title of a 3D window on a 4D series says the series of the time it shows.

Compiles, from the application's sources, the title a 2D viewer makes for a time
(ViewerSessionGraph+WindowLife), the one the launcher gives a window that opens
(ThreeDViewerLauncher), what makes it follow (Window3DController) and the change
of time of the volume rendering, of the 3D and curved MPR and of the orthogonal
windows. They run on stand-ins of the viewer and of the windows: a series with a
phase in each of its times, a cine of one series, and a series of one time.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the compiler
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []


def member(name, signature):
    """The declaration that starts with `signature`, to the brace that closes the body."""
    text = (root / 'Horos/Sources' / f'{name}.swift').read_text(encoding='utf-8')
    at = text.find(signature)
    if at < 0:
        sys.exit(f'FAIL: {name}.swift has no {signature!r}')
    depth = 0
    for index in range(at, len(text)):
        # Not a brace of a default value in the parameters.
        depth += {'{': 1, '}': -1, '(': 1, ')': -1}.get(text[index], 0)
        if depth == 0 and text[index] == '}':
            return text[at:index + 1].replace('private ', '').replace('public override ', 'override ')
    sys.exit(f'FAIL: {name}.swift does not close {signature!r}')


PROBE = r'''
import Foundation

func check(_ found: String?, _ expected: String, _ name: String) {
    if found != expected { print("FAIL: \(name): «\(found ?? "nil")», not «\(expected)»") }
}

final class DicomStudy: NSObject { let name: String? = "DOE", dateOfBirth: Date? = nil; func yearOld() -> String? { nil } }
final class DicomSeries: NSObject {
    let name: String?, id: NSNumber?, study: DicomStudy? = DicomStudy()
    init(_ name: String, _ id: Int) { self.name = name; self.id = NSNumber(value: id) }
}
final class DicomImage: NSObject {
    let series: DicomSeries?
    init(_ series: DicomSeries) { self.series = series }
    func completePath() -> String? { "/images/1.dcm" }
}
final class DCMPix: NSObject { let generated = false, generatedName: String? = nil; var valuesAreSUV = false }
enum AnnotationLevel { nonisolated(unsafe) static var currentLevelShowsPatientName = false }
extension UserDefaults { static func dateFormatter() -> DateFormatter? { nil } }
func describedObject(_ object: Any?) -> String { object.map { ($0 as AnyObject).description } ?? "(null)" }
final class Window { var title = "" }
final class ImageView { var curDCM: DCMPix? }
final class ViewerController {
    let files: [NSArray], pixels: [NSArray], window: Window? = Window(), horos_imageView: ImageView? = ImageView()
    var horos_curMovieIndex: Int16 = 0
    var horos_maxMovieIndex: Int16 { Int16(files.count) }
    init(_ series: [DicomSeries]) {
        files = series.map { [DicomImage($0)] }
        pixels = series.map { _ in [DCMPix()] }
    }
    func show(_ time: Int) {
        horos_curMovieIndex = Int16(time)
        horos_imageView?.curDCM = pixels[time][0] as? DCMPix
        window?.title = sessionGraph.windowTitle(ofTime: time)!
    }
    func horos_fileList(at time: Int) -> NSArray? { files[time] }
    func horos_pixList(at time: Int) -> NSArray? { pixels[time] }
    var sessionGraph: ViewerSessionGraph { ViewerSessionGraph(viewer: self) }
}
struct ViewerSessionGraph {
    let viewer: ViewerController?
    @@TITLE@@
    @@PLACEHOLDER@@
}

class Window3DController: NSObject {
    let window: Window? = Window()
    var titleOfTimes: ReconstructionWindowTitle?
    @@FOLLOWS@@
    func setMovieFrame(_ l: Int) {}
}
final class Slider { var intValue: Int32 = 0 }
final class VRView { func showMovieFrame(_ data: UnsafeMutablePointer<Float>) {} }
final class VRController: Window3DController {
    var curMovieIndexStorage: Int16 = 0, maxMovieIndex: Int16 = 2, vrView: VRView?
    let moviePosSlider: Slider? = Slider(), volumeData: [NSData?] = [NSMutableData(length: 4), NSMutableData(length: 4)]
    func displayROIVolumes() {}
    func notifyVolumeManager() {}
    @@VR@@
}
final class MPRController: Window3DController {
    var _curMovieIndex: Int32 = 0
    func setCurMovieIndexValue(_ m: Int32) { _curMovieIndex = Int32(FourDSeriesGuard.wrappedIndex(Int(m), count: 2)) }
    @@MPR@@
}
final class CPRController: Window3DController {
    var _curMovieIndex: Int32 = 0
    func setCurMovieIndexValue(_ m: Int32) { if m >= 0, m < 2 { _curMovieIndex = m } }
    @@CPR@@
}
final class OrthogonalMPRViewer: Window3DController {
    @@ORTHOGONAL@@
    func setMovieIndex(_ i: Int16) { _curMovieIndex = i; if i >= 2 { _curMovieIndex = 0 } }
}
final class OrthogonalMPRPETCTViewer: Window3DController {
    @@PETCT@@
    func setMovieIndex(_ i: Int16) { _curMovieIndex = i; if i >= 2 { _curMovieIndex = 0 } }
}

struct Launcher {
    let viewer: ViewerController
    func open(_ window: Window3DController, _ name: String, before: ((Int) -> String)? = nil) {
        window.window?.title = name
        if let before { retitle(window, before: before) } else { retitle(window) }
    }
    @@RETITLE@@
    func described(_ string: String?) -> String { string ?? "(null)" }
}

let phases = [DicomSeries("CTA 10%", 4), DicomSeries("CTA 70%", 5)]
for opened in [0, 1] {
    let viewer = ViewerController(phases), launcher = Launcher(viewer: viewer)
    viewer.show(opened)
    let mpr = MPRController(), cpr = CPRController(), vr = VRController()
    let orthogonal = OrthogonalMPRViewer(), petct = OrthogonalMPRPETCTViewer()
    vr.setMovieFrame(opened)
    let windows: [(String, Window3DController, (Int) -> Void)] = [
        ("3D MPR", mpr, { mpr.curMovieIndex = Int32($0) }), ("Curved MPR", cpr, { cpr.curMovieIndex = Int32($0) }),
        ("3D VR", vr, { vr.setMovieFrame($0) }),
        ("Orthogonal MPR", orthogonal, { orthogonal.setMovieIndex(Int16($0)) }), ("PET-CT", petct, { petct.setMovieIndex(Int16($0)) }),
    ]
    for (name, window, show) in windows {
        let dated = window is OrthogonalMPRViewer || window is OrthogonalMPRPETCTViewer
        launcher.open(window, name, before: dated ? { "day \($0) - " } : nil)
        func expected(_ time: Int) -> String { name + ": " + (dated ? "day \(time) - " : "") + ["CTA 10% (4)", "CTA 70% (5)"][time] }
        check(window.window?.title, expected(opened), "\(name) opened on time \(opened)")
        for time in [1, 0, 1, 1, 0] {
            show(time)
            check(window.window?.title, expected(time), "\(name) opened on time \(opened), at \(time)")
        }
        show(1); show(2)
        check(window.window?.title, expected(window === cpr ? 1 : 0), "\(name), past the last time")
    }
}

// One series in several times keeps its name, and SUV is said of the times that have it.
let cine = ViewerController([phases[0], phases[0]])
(cine.pixels[1][0] as? DCMPix)?.valuesAreSUV = true
cine.show(0)
let cineWindow = MPRController()
Launcher(viewer: cine).open(cineWindow, "3D MPR")
check(cineWindow.window?.title, "3D MPR: CTA 10% (4)", "a cine")
cineWindow.curMovieIndex = 1
check(cineWindow.window?.title, "3D MPR: CTA 10% (4) (SUV Converted)", "a cine in SUV")

// The patient, when the annotations show it.
AnnotationLevel.currentLevelShowsPatientName = true
let named = ViewerController(phases), namedWindow = VRController()
named.show(0)
Launcher(viewer: named).open(namedWindow, "3D VR")
namedWindow.setMovieFrame(1)
check(namedWindow.window?.title, "3D VR: DOE - CTA 70% (5)", "with the patient's name")

// One time: the title of the 2D viewer as it is, for good.
let single = ViewerController([phases[0]]), singleWindow = MPRController()
single.show(0)
single.window?.title = "as the 2D viewer says"
Launcher(viewer: single).open(singleWindow, "3D MPR")
singleWindow.curMovieIndex = 0
check(singleWindow.window?.title, "3D MPR: as the 2D viewer says", "one time")
print("done")
'''

PARTS = {
    'TITLE': member('ViewerSessionGraph+WindowLife', 'func windowTitle(ofTime time: Int) -> String?'),
    'PLACEHOLDER': member('ViewerSessionGraph+WindowLife', 'private static func isPlaceholder('),
    'FOLLOWS': member('Window3DController', 'final func titleFollows(time: Int)'),
    'VR': member('VRController+Movie', 'public override func setMovieFrame(_ l: Int)'),
    'MPR': member('MPRController', 'public dynamic var curMovieIndex: Int32').replace('dynamic ', ''),
    'CPR': member('CPRController', 'public dynamic var curMovieIndex: Int32').replace('dynamic ', ''),
    'ORTHOGONAL': member('OrthogonalMPRViewer', 'private var _curMovieIndex: Int16 = 0'),
    'PETCT': member('OrthogonalMPRPETCTViewer', 'private var _curMovieIndex: Int16 = 0'),
    'RETITLE': member('ThreeDViewerLauncher', 'private func retitle('),
}
probe = PROBE
for key, text in PARTS.items():
    probe = probe.replace(f'@@{key}@@', text)

with tempfile.TemporaryDirectory(prefix='3d-title-') as folder:
    source, binary = Path(folder) / 'main.swift', Path(folder) / 'probe'
    source.write_text(probe, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(source),
                            str(root / 'Horos/Sources/FourDSeriesGuard.swift'),
                            str(root / 'Modules/IsiXImaging/Sources/ViewerReconstruction/ReconstructionWindowTitle.swift'),
                            '-o', str(binary)], capture_output=True, text=True)
    if built.returncode:
        failures.append('the probe does not compile:\n' + built.stderr[-3000:])
    else:
        ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
        failures += [line[6:] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
        if not ran.stdout.endswith('done\n'):
            failures.append(f'the probe ended with {ran.returncode}: {ran.stderr[-1000:]}')

if failures:
    print('\n'.join('FAIL: ' + failure for failure in failures))
    sys.exit(1)
print('PASS: the 3D windows of a 4D series say the series of the time they show')
