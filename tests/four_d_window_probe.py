"""An orthogonal window of a 4D series opened on a time that is not the first, driven without the app.

`run(window, revision)` compiles, from `window` (OrthogonalMPRViewer or
OrthogonalMPRPETCTViewer), what the launcher tells it as it opens, the step of
Play and, where the window has one, the patient crosshair it publishes; and from
ThreeDViewerLauncher the search of the windows already open. They run on
stand-ins of the 2D viewer, of the windows and of what finds them, which as the
application's compares the nib and, by identity, the list each window answers
with. Answers the failures, one text each.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the compiler
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]

PROBE = r'''
import AppKit

func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL:", message) } }

final class ViewerController: NSObject {
    let times: [NSMutableArray]
    var horos_curMovieIndex: Int16 = 0
    var horos_maxMovieIndex: Int16 { Int16(times.count) }
    init(_ count: Int) { times = (0..<count).map { _ in NSMutableArray() } }
    func horos_pixList(at index: Int) -> NSMutableArray? { index < times.count ? times[index] : nil }
    func curMovieIndex() -> Int16 { horos_curMovieIndex }
}
final class PatientCrosshairController {
    static let shared = PatientCrosshairController()
    func publish(_ point: [Float], viewer: ViewerController?, owner: AnyObject) -> Bool { true }
}
final class KeyWindow { let isKeyWindow = true }
enum OrthogonalMPRViewer { static func getDICOMCoords(_ viewer: Any?, _ location: UnsafeMutablePointer<Float>!) {} }

final class Window: NSObject {
    var _curMovieIndex: Int16 = 0, _maxMovieIndex: Int16 = 0, shown: [Int16] = [], lastMovieTime = 0.0, movieTimer: Timer?
    let moviePosSlider: NSSlider? = NSSlider(), window: KeyWindow? = KeyWindow()
    var viewerIvar: ViewerController?
    init(_ viewer: ViewerController) {
        viewerIvar = viewer
        _maxMovieIndex = viewer.horos_maxMovieIndex
        moviePosSlider?.maxValue = Double(_maxMovieIndex - 1)
    }
    func setMovieIndex(_ i: Int16) { _curMovieIndex = i; shown.append(i) }
@@WINDOW@@
}

/// A window open on a series: the nib it is of, and the list it answers with.
final class Open: NSWindowController {
    let nib: String, list: () -> NSMutableArray
    init(_ nib: String, _ list: @escaping () -> NSMutableArray) { self.nib = nib; self.list = list; super.init(window: nil) }
    required init?(coder: NSCoder) { fatalError() }
}
struct Arranger {
    var windows: [Open] = []
    func findViewer(nibName: String?, pixList: AnyObject?) -> NSWindowController? { windows.first { $0.nib == nibName && $0.list() === pixList } }
}
enum FourDSeriesGuard {
    static func alignedTimeIndex(requested: Int, count: Int) -> Int { count > 0 ? (requested % count + count) % count : 0 }
}
struct Launcher {
    let viewer: ViewerController, windowArranger: Arranger
@@LAUNCHER@@
}

_ = NSApplication.shared
for count in [1, 2, 7] {
    for time in 0..<count {
        let viewer = ViewerController(count)
        viewer.horos_curMovieIndex = Int16(time)
        let window = Window(viewer), name = "\(count) times, opened on \(time)"
        window.opened(onMovieFrame: time)
        check(window.curMovieIndex() == Int16(time), "\(name): the window says time \(window.curMovieIndex())")
        check(window.moviePosSlider?.intValue == Int32(time), "\(name): the slider is at \(window.moviePosSlider?.intValue ?? -1)")
        check(window.shown.isEmpty, "\(name): the opening made the lists again")
        @@CROSSHAIR@@
        let timer = Timer(timeInterval: 1000, repeats: false) { _ in }
        window.movieTimer = timer
        window.performMovieAnimation(timer)
        check(window.shown == [Int16((time + 1) % count)], "\(name): Play goes on to \(window.shown)")
        timer.invalidate()

        // A window that holds every time, whichever of them it answers with now.
        for answer in 0..<count {
            let open = Open("@@NIB@@") { viewer.times[answer] }
            let launcher = Launcher(viewer: viewer, windowArranger: Arranger(windows: [Open("Other") { viewer.times[answer] }, open]))
            check(launcher.windowOnAnyFrame(nibName: "@@NIB@@") === open, "\(name): the window that answers with time \(answer) is not found")
            // One that holds the time it opened on only.
            check((launcher.windowOnShownFrame(nibName: "@@NIB@@") === open) == (answer == time),
                  "\(name): a window of time \(answer) alone is taken for one of the time shown, or the reverse")
        }
        let other = ViewerController(count)
        let launcher = Launcher(viewer: viewer, windowArranger: Arranger(windows: [Open("@@NIB@@") { other.times[0] }]))
        check(launcher.windowOnAnyFrame(nibName: "@@NIB@@") == nil, "\(name): the window of another series is found")
    }
}
print("done")
'''
CROSSHAIR = 'check(window.publishPatientCrosshair(), "\\(name): the patient crosshair is not published")'


def member(text, signature):
    at = text.find(signature)
    if at < 0:
        return ''
    depth = 0
    for index in range(text.index('{', at), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[at:index + 1].replace('private dynamic ', '').replace('private ', '') + '\n'


def run(window, revision=None):
    def read(name):
        path = f'Horos/Sources/{name}.swift'
        if revision:
            return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'], text=True)
        return (root / path).read_text(encoding='utf-8')

    text, launcher = read(window), read('ThreeDViewerLauncher')
    members = [member(text, signature) for signature in
               ('func opened(onMovieFrame time: Int)', 'private dynamic func performMovieAnimation(', 'public dynamic func curMovieIndex()')]
    lookups = [member(launcher, f'private func {name}(nibName: String)') for name in ('windowOnAnyFrame', 'windowOnShownFrame')]
    if not all(members + lookups):
        return [f'{window} or ThreeDViewerLauncher has no member this test runs: the window does not learn the time it opens on, '
                'or the open windows are not looked for in every time']
    crosshair = member(text, 'public dynamic func publishPatientCrosshair()')
    probe = (PROBE.replace('@@WINDOW@@', '\n'.join(members + [crosshair])).replace('@@LAUNCHER@@', '\n'.join(lookups))
             .replace('@@CROSSHAIR@@', CROSSHAIR if crosshair else '').replace('@@NIB@@', window))
    with tempfile.TemporaryDirectory(prefix='four-d-window-') as folder:
        source, binary = Path(folder) / 'main.swift', Path(folder) / 'probe'
        source.write_text(probe, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(source), '-o', str(binary)], capture_output=True, text=True)
        if built.returncode:
            return ['the probe does not compile:\n' + built.stderr[-3000:]]
        ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
    failed = [line[6:] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
    return failed if ran.stdout.endswith('done\n') else failed + [f'the probe ended with {ran.returncode}: {ran.stderr[-1000:]}']
