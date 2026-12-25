#!/usr/bin/env python3
"""A series that is still arriving waits for the 3D window on its volume.

The 2D viewer reads its series again as its images arrive. While a volume
rendering or an MPR uses the volume the change was refused, a beep for each
batch, and the viewer never got the images that came meanwhile.

ReloadHeldForWindows (ProgressiveRetrieveState.swift), compiled with
DeferredCalls: nothing runs while no window closes, however many reloads are
held; the last one runs once, a moment after a window closed; one that finds
the volume still in use is held again and waits for the next window; one
dropped never runs. In the sources: the refresh asks whether the volume is in
use before its coalescer and before it opens the series, and the changes of
series that end on another image ask before they move.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs

sources = Path(__file__).resolve().parents[1] / 'Horos/Sources'
failures = []
state = (sources / 'ProgressiveRetrieveState.swift').read_text(encoding='utf-8')
start = state.index('@MainActor final class ReloadHeldForWindows')
held = state[start:state.index('\n}\n', start) + 3]

DRIVER = r'''
@MainActor func turn(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
@MainActor func windowCloses() { NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: nil) }
@MainActor func expect(_ ran: [String], _ expected: [String], _ what: String) {
    if ran != expected { print("FAIL: \(what): \(ran)") }
}

@main struct Driver {
    @MainActor static func main() {
        let waiting = ReloadHeldForWindows()
        var ran: [String] = [], inUse = false
        func ask(_ name: String) {
            if inUse { waiting.hold { ask(name) } } else { waiting.drop(); ran.append(name) }
        }

        inUse = true
        for batch in 1...5 { ask("batch \(batch)") }
        turn(0.5)
        expect(ran, [], "a reload ran while the volume was in use")

        windowCloses()                      // another window
        turn(0.5)
        expect(ran, [], "a reload ran when a window that does not use the volume closed")

        windowCloses()
        inUse = false                       // the controller lets go after the notification
        expect(ran, [], "the reload ran inside the closing")
        turn(0.5)
        expect(ran, ["batch 5"], "the reload held did not run once the 3D window closed")
        windowCloses()
        turn(0.5)
        expect(ran, ["batch 5"], "the reload ran again")

        inUse = true
        ask("dropped")
        windowCloses()
        waiting.drop()
        turn(0.5)
        expect(ran, ["batch 5"], "a dropped reload ran")
        print("done")
    }
}
'''
with tempfile.TemporaryDirectory(prefix='reload-held-') as folder:
    folder = Path(folder)
    (folder / 'Driver.swift').write_text('import AppKit\n' + held + DRIVER)
    program = folder / 'driver'
    built = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '6', str(sources / 'DeferredCalls.swift'),
                            str(folder / 'Driver.swift'), '-o', str(program)], capture_output=True, text=True, timeout=300)
    if built.returncode:
        sys.exit('FAIL: ReloadHeldForWindows does not compile with its driver:\n' + built.stderr[-3000:])
    ran = subprocess.run([str(program)], capture_output=True, text=True, timeout=60)
    if not ran.stdout.strip().endswith('done'):
        failures.append('the driver stopped: ' + (ran.stdout + ran.stderr)[-1000:])
    failures += [line for line in ran.stdout.splitlines() if line.startswith('FAIL')]


def in_order(text, *parts):
    places = [text.find(part) for part in parts]
    return -1 not in places and places == sorted(places)


refresh = state[state.index('private func refreshOnce('):state.index('private struct Frame')]
if not in_order(refresh, 'if plan.reloadSeries {', 'horosSeriesLoad.volumeIsUsedByOtherWindows', 'heldReload.hold', 'heldReload.drop()',
                'coalescer?.request(at: now)', '.openViewer(fromImages:'):
    failures.append('the refresh does not hold the reload of a series whose volume is in use')
navigation = (sources / 'ViewerController+StudyNavigation.swift').read_text(encoding='utf-8')
next_series = navigation[navigation.index('func openNextSeriesHere('):]
if not in_order(next_series, 'horosSeriesLoad.acceptsAnotherSeries', 'tellSeriesStays()', 'showEdgeImage(movingBy: direction)'):
    failures.append('the next series moves the one shown to its end before asking whether it can be changed')

if failures:
    print('\n'.join(failures))
    sys.exit(1)
print('PASS: a series that arrives behind a 3D window is read again when the window closes, once and without a beep')
