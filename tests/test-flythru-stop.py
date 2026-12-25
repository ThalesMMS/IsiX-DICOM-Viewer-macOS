#!/usr/bin/env python3
"""Stop leaves the fly-through on the frame its slider shows, and gives the panels back.

The slider and curMovieIndex count the frames from 1 and the path's cameras
start at 0. Stop did not take the 1 off: it showed the frame after the one of
the slider, and on the last frame it read past the end, an exception that left
Compute and Export disabled.

curMovieIndex, the camera of a frame, Play/Stop and the step of the animation
are compiled from FlyThruController.swift as they stand, over doubles of the
adapter and the 3D window, with the rule of IsiXVolumeRendering. The array of
cameras is Foundation's: a read past its end stops the program.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/FlyThruController.swift').read_text(encoding='utf-8')


def member(signature):
    """The member of the class that starts with `signature`, up to its closing brace."""
    start = source.index(signature)
    return source[start:source.index('\n    }\n', start) + 7]


MEMBERS = '\n'.join(map(member, (
    '    @objc public dynamic var curMovieIndex: Int32 = 0 {', '    private func pathCamera(atFrame', '    @objc(flyThruPlayStop:)',
    '    private func setMovieFrame(forShortIndex', '    @objc(performMovieAnimation:)')))
# The end of the slider that Compute sets is the last frame.
assert 'framesSlider?.maxValue = Double(flyThru?.numberOfFrames ?? 0)\n' in source, 'the slider does not end at the last frame'

MAIN = r'''
import Cocoa

@MainActor var failed = false
@MainActor func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }

public final class Camera: NSObject { let frame: Int; init(_ frame: Int) { self.frame = frame } }
@MainActor final class Adapter {
    var shown = 0, panelsHidden: () -> Bool = { false }, hiddenWhenShown = false
    func setCurrentViewToCamera(_ camera: Camera?) { if let camera { shown = camera.frame; hiddenWhenShown = panelsHidden() } }
    func setCurrentViewToLowResolutionCamera(_ camera: Camera?) { setCurrentViewToCamera(camera) }
}
final class Path {
    let pathCameras: NSMutableArray?
    var numberOfFrames: Int32 { Int32(pathCameras?.count ?? 0) }
    init(_ frames: Int) { pathCameras = NSMutableArray(array: (0..<frames).map { Camera($0 + 1) }) }
}
@MainActor final class Window3D {
    var time = -1
    func movieFrames() -> Int { 4 }
    func setMovieFrame(_ time: Int) { self.time = time }
}
@MainActor public final class FlyThruController: NSObject {
    var flyThru: Path?, ftAdapter: Adapter? = Adapter(), playButton: NSButton? = NSButton()
    var hideComputeBox = false, hideExportBox = false
    private var movieTimer: Timer?, lastMovieTime: TimeInterval = 0
    let window3D = Window3D()
    func window3DController() -> Window3D? { window3D }
    init(frames: Int?) {
        super.init()
        flyThru = frames.map { Path($0) }
        ftAdapter!.panelsHidden = { [unowned self] in hideComputeBox || hideExportBox }
    }
MEMBERS
}

@MainActor func run() {
    for frames in [1, 2, 10, 50] {
        for frame in 0...frames {
            let panel = FlyThruController(frames: frames)
            panel.flyThruPlayStop(nil)
            check(panel.hideComputeBox && panel.hideExportBox, "Play leaves the panels")
            if frame > 0 { panel.curMovieIndex = Int32(frame) }
            panel.ftAdapter!.shown = -1
            panel.flyThruPlayStop(nil)
            let what = "Stop at frame \(frame) of \(frames)"
            check(panel.ftAdapter!.shown == max(frame, 1), "\(what) shows frame \(panel.ftAdapter!.shown)")
            check(!panel.hideComputeBox && !panel.hideExportBox && !panel.ftAdapter!.hiddenWhenShown, "\(what): the panels are not back before the view moves")
        }
        // The animation: from the first frame to the last, and again.
        let panel = FlyThruController(frames: frames)
        for tick in 0..<(2 * frames + 1) {
            panel.performMovieAnimation(nil)
            let frame = tick % frames + 1
            check(panel.ftAdapter!.shown == frame && panel.curMovieIndex == Int32(frame) && panel.window3D.time == (frame - 1) % 4,
                  "tick \(tick) of \(frames) frames: frame \(panel.ftAdapter!.shown), time \(panel.window3D.time)")
        }
    }
    // Without a path, and with a place left from a longer one.
    for frames in [nil, 0] as [Int?] {
        let panel = FlyThruController(frames: frames)
        panel.curMovieIndex = 3
        panel.flyThruPlayStop(nil)
        panel.flyThruPlayStop(nil)
        check(panel.ftAdapter!.shown == 0 && !panel.hideExportBox, "Stop without a path")
    }
    let shorter = FlyThruController(frames: 80)
    shorter.curMovieIndex = 80
    shorter.flyThru = Path(50)
    shorter.flyThruPlayStop(nil)
    shorter.flyThruPlayStop(nil)
    check(shorter.ftAdapter!.shown == 50, "Stop past the end of a shorter path shows frame \(shorter.ftAdapter!.shown)")
}
MainActor.assumeIsolated {
    run()
    exit(failed ? 1 : 0)
}
'''

with tempfile.TemporaryDirectory(prefix='horos-flythru-stop-') as temp:
    folder = Path(temp)
    (folder / 'main.swift').write_text(MAIN.replace('MEMBERS\n', MEMBERS), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'),
                            str(root / 'Modules/IsiXVolumeRendering/Sources/FlyThruPath.swift'), '-o', str(folder / 'test')],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: does not compile\n' + built.stderr[-3000:])
    done = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=60)
print(done.stdout, end='')
if done.returncode:
    sys.exit(f'FAIL: exit {done.returncode} {done.stderr[-600:]}')
print('PASS: Stop shows the frame of the slider, from the first to the last, and gives the panels back')
