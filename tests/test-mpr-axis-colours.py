#!/usr/bin/env python3
"""The axes of the 3D MPR and of the curved MPR take any colour the colour panel gives.

A colour well gives whatever was picked: a grey, a CMYK or a named colour (the
System list) too, and NSColor raises an exception when one that is not RGB is
asked for its red. The window kept the colour before asking, so from there on
each redraw of a plane, which asks it too, ended before the reference lines,
the frame and the texts.

The three setters of MPRController.swift and of CPRController.swift, and
roiColor(axis:) of their planes, are compiled as they are with
ReconstructionAxisColour.swift. An RGB, a grey, a CMYK and a named colour are
taken without an exception, drawn, stored, and read back as the opening does
as the colour the window keeps; the curved view gets the same one. A pattern
leaves the colour and what is stored as they were.

    python3 tests/test-mpr-axis-colours.py [<git revision>]

A revision reads the setters from it instead of the tree: the negative control.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import isix_modules  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        shown = subprocess.run(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], capture_output=True)
        return shown.stdout.decode('utf-8') if shown.returncode == 0 else ''
    return (ROOT / path).read_text(encoding='utf-8')


def member(text, signature):
    """The declaration of `signature`, from its line through its closing brace."""
    at = text.index(signature)
    depth = 0
    for index in range(text.index('{', at), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[text.rindex('\n', 0, at) + 1:index + 1] + '\n'
    raise AssertionError('not closed: ' + signature)


WINDOW = '''
@MainActor final class @@NAME@@Window: NSObject, AxisWindow {
    let preferenceStore: any PreferenceStore
    var mprView1: Plane?, mprView2: Plane?, mprView3: Plane?, cprView: CurvedView? = CurvedView()
    private var _colorAxis1: NSColor?, _colorAxis2: NSColor?, _colorAxis3: NSColor?
    init(_ store: any PreferenceStore) { preferenceStore = store }
    var colours: [NSColor?] { [colorAxis1, colorAxis2, colorAxis3] }
    func choose(_ colour: NSColor?) { colorAxis1 = colour; colorAxis2 = colour; colorAxis3 = colour }
@@SETTERS@@
}
@MainActor final class @@NAME@@Plane {
    var windowControllerIvar: @@NAME@@Window?
    var drawn: [Float] = []
    func roiColor4f(_ r: Float, _ g: Float, _ b: Float, _ a: Float) { drawn = [r, g, b, a] }
@@DRAW@@
}
@MainActor func check@@NAME@@(_ store: UserDefaults) {
    let window = @@NAME@@Window(store), plane = @@NAME@@Plane()
    plane.windowControllerIvar = window
    check(window, curved: @@CURVED@@, store: store) { plane.roiColor(axis: $0); return plane.drawn }
}
'''

MAIN = r'''
final class Plane { var needsDisplay = false }
final class CurvedView { var orangePlaneColor: NSColor!, purplePlaneColor: NSColor!, bluePlaneColor: NSColor! }
@MainActor protocol AxisWindow: AnyObject {
    var colours: [NSColor?] { get }
    var cprView: CurvedView? { get }
    func choose(_ colour: NSColor?)
}

@MainActor func check(_ window: any AxisWindow, curved: Bool, store: UserDefaults, drawn: (Int) -> [Float]) {
    let name = String(describing: type(of: window))
    func stored(_ axis: Int) -> [Float] { ReconstructionPreferences.axisColour(axis).map { store[$0] } }
    func near(_ a: [Float], _ b: [Float]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-5 } }
    let picks: [(String, NSColor, [Float]?)] = [
        ("RGB", NSColor(deviceRed: 1, green: 0.67, blue: 0.25, alpha: 0.8), [1, 0.67, 0.25, 0.8]),
        ("grey", NSColor(deviceWhite: 0.5, alpha: 0.75), [0.5, 0.5, 0.5, 0.75]),
        ("CMYK", NSColor(deviceCyan: 0.2, magenta: 0.9, yellow: 0.1, black: 0, alpha: 1), nil),
        ("named", .systemRed, nil)]
    for (kind, colour, expected) in picks {
        window.choose(colour)
        for axis in 1...3 {
            guard let kept = window.colours[axis - 1], kept.colorSpace == .deviceRGB else { print("FAIL: \(name): a \(kind) colour is not kept in RGB"); return }
            let components = [kept.redComponent, kept.greenComponent, kept.blueComponent, kept.alphaComponent].map { Float($0) }
            if let expected, !near(components, expected) { print("FAIL: \(name): a \(kind) colour is kept as \(components)") }
            if !near(drawn(axis), components) { print("FAIL: \(name): a \(kind) colour is drawn as \(drawn(axis)), not \(components)") }
            if !near(stored(axis), components) { print("FAIL: \(name): a \(kind) colour is stored as \(stored(axis)), not \(components)") }
        }
        if curved, let view = window.cprView, [view.orangePlaneColor, view.purplePlaneColor, view.bluePlaneColor] != window.colours {
            print("FAIL: \(name): the curved view has another colour than the planes for a \(kind) one")
        }
    }
    let before = window.colours, values = (1...3).map(stored)
    window.choose(NSColor(patternImage: NSImage(size: NSSize(width: 4, height: 4))))
    if window.colours != before || (1...3).map(stored) != values { print("FAIL: \(name): a pattern changed the colour") }
}

@main @MainActor struct Probe {
    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        NSSetUncaughtExceptionHandler { print("FAIL: an exception: \($0.reason ?? "")") }
        let suite = "isix-axis-colours-\(getpid())", store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        checkMPR(store)
        checkCPR(store)
        print("done")
    }
}
'''

text = 'import AppKit\nimport IsiXPreferences\n' + MAIN
for name, controller, view in (('MPR', 'MPRController', 'MPRDCMView'), ('CPR', 'CPRController', 'CPRMPRDCMView')):
    source = read(f'Horos/Sources/{controller}.swift')
    setters = ''.join(member(source, f'@objc public dynamic var colorAxis{axis}: NSColor!') for axis in (1, 2, 3))
    draw = member(read(f'Horos/Sources/{view}.swift'), 'func roiColor(axis: Int)').replace('private ', '')
    for mark, value in (('@@NAME@@', name), ('@@SETTERS@@', setters), ('@@DRAW@@', draw), ('@@CURVED@@', 'true' if name == 'CPR' else 'false')):
        text = (text if mark != '@@NAME@@' else text + WINDOW).replace(mark, value)

with tempfile.TemporaryDirectory(prefix='isix-axis-colours-') as folder:
    folder = Path(folder)
    (folder / 'Probe.swift').write_text(text, encoding='utf-8')
    rule = read('Horos/Sources/ReconstructionAxisColour.swift')
    (folder / 'Rule.swift').write_text(rule, encoding='utf-8')
    (folder / 'modules').mkdir()
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-parse-as-library', '-o', folder / 'probe',
                            folder / 'Probe.swift', folder / 'Rule.swift', *isix_modules.module_flags('IsiXPreferences', folder / 'modules')], capture_output=True, text=True)
    if built.returncode:
        print(built.stderr[-4000:])
        print('FAIL: the colours of the axes do not compile with the stand-ins')
        sys.exit(1)
    ran = subprocess.run([folder / 'probe'], capture_output=True, text=True, timeout=60)

failures = [line for line in ran.stdout.splitlines() if line.startswith('FAIL')]
if not failures and 'done' not in ran.stdout:
    failures = [f'FAIL: the probe ended with {ran.returncode}: {(ran.stdout + ran.stderr).strip()[-400:]}']
if failures:
    print('\n'.join(failures))
    sys.exit(1)
print('PASS: the axes of the 3D MPR and of the curved MPR keep, draw and store an RGB, a grey, a CMYK and a named colour in RGB, '
      'and a pattern changes nothing')
