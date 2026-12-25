#!/usr/bin/env python3
"""The last picture of a view is the one on screen, also when it follows another in one event.

The layer of a view presents with the Core Animation transaction, which shows
one drawable of it: a slice displayed and then centred in the same event stayed
on screen where the former pan put it, with the graphics of the new one over it,
and the renderer, which had presented the second picture, drew no other until
the next zoom. Checks PlanarPictureSettling (PlanarHostRenderer.swift) as it
stands, on a running run loop: the last of several pictures is drawn once more,
and a picture by itself is not. What reaches the screen needs a window and is
checked in the application.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs

SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'
source = (SOURCES / 'PlanarHostRenderer.swift').read_text(encoding='utf-8')
start = source.index('@MainActor final class PlanarPictureSettling {')
settling = source[start:source.index('\n}\n', start) + 3]

# Every picture presented is followed, and the one drawn again is not taken for the one already there.
for presented in source.split('drawable.present()')[1:]:
    assert 'settle(layer)' in presented[:presented.index('\n    }\n')], 'a picture is presented and not followed'
again = source[source.index('    private func settle(_ layer: CAMetalLayer) {'):]
again = again[:again.index('\n    }\n')]
assert 'presentation = nil' in again and 'view.needsDisplay = true' in again, 'the picture drawn again is not presented'

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

PROGRAM = r'''
import AppKit

SETTLING
@MainActor final class Screen {
    let settling = PlanarPictureSettling()
    var drawn = 0, again = 0
    func draw() { drawn += 1; settling.presented { [unowned self] in again += 1; draw() } }
}
@MainActor func run(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
@MainActor func check(_ name: String, again: Int, _ event: @escaping @MainActor (Screen) -> Void) {
    let screen = Screen()
    run(0.05)
    RunLoop.main.perform { MainActor.assumeIsolated { event(screen) } }
    run(0.7)
    guard screen.again == again else {
        FileHandle.standardError.write(Data("FAIL: \(name): drawn again \(screen.again) times, not \(again)\n".utf8)); exit(1)
    }
}
check("one picture", again: 0) { $0.draw() }
check("two in an event", again: 1) { $0.draw(); $0.draw() }
check("two in an event that takes long between them", again: 1) { $0.draw(); usleep(150_000); $0.draw() }
check("two events within a refresh", again: 1) { screen in
    screen.draw()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { MainActor.assumeIsolated { screen.draw() } }
}
check("two events apart", again: 0) { screen in
    screen.draw()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { screen.draw() } }
}
check("many in an event", again: 1) { for _ in 0..<8 { $0.draw() } }
// Images that play after two pictures in one event: the picture drawn again comes at rest, not between them.
for interval in [0.017, 0.04, 0.066] {
    let screen = Screen(), images = 24
    run(0.05)
    screen.draw(); screen.draw()
    for i in 1...images {
        DispatchQueue.main.asyncAfter(deadline: .now() + interval * Double(i)) { MainActor.assumeIsolated { screen.draw() } }
    }
    run(interval * Double(images) + 0.5)
    // A busy machine delays an image now and then; one for every two or for each image is the fault.
    guard (1...5).contains(screen.again) else {
        FileHandle.standardError.write(Data("FAIL: \(images) images every \(interval) s: drawn again \(screen.again) times\n".utf8)); exit(1)
    }
}
'''.replace('SETTLING', settling)

with tempfile.TemporaryDirectory() as work:
    main, probe = Path(work) / 'main.swift', Path(work) / 'probe'
    main.write_text(PROGRAM, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(main), '-o', str(probe)], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not build:\n' + built.stderr[-4000:])
    ran = subprocess.run([str(probe)], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        sys.exit(ran.stderr or f'FAIL: the probe stopped with {ran.returncode}')
print('PASS: the last of several pictures is drawn once more, at rest, and a picture by itself is not')
