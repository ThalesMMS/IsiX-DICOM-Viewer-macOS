#!/usr/bin/env python3
"""Each export button of the 3D MPR opens its own sheet, whatever was refused before.

The two buttons share the code that opens a sheet, which a mark told the DICOM
images from the movie. Movie Export set the mark before asking whether the
source series had arrived whole: refused then, it left the window marked, and
the DICOM button opened the sheet of the movie once the series was complete.

The two actions and what they share are compiled as MPRController.swift has
them, on stand-ins of the window, of the source and of the planes: an export
of each kind refused, and one asked for while a sheet is open, say nothing
about the next.

    python3 tests/test-mpr-export-sheet-mode.py [<git revision>]

A revision reads the sources from it instead of the tree: the negative control.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler

ROOT = Path(__file__).resolve().parents[1]
PATH = 'Horos/Sources/MPRController.swift'
source = (subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{sys.argv[1]}:{PATH}'], text=True) if len(sys.argv) > 1
          else (ROOT / PATH).read_text(encoding='utf-8'))


def member(signature):
    """The function that begins with `signature`, whole; '' without one."""
    at = source.find(signature)
    if at < 0:
        return ''
    depth = 0
    for index in range(source.index('{', at), len(source)):
        depth += {'{': 1, '}': -1}.get(source[index], 0)
        if depth == 0:
            return source[at:index + 1]
    raise ValueError(signature)


# The selectors a menu, a toolbar item and a plugin send.
actions = [member(f'@objc({name}:)\n    private dynamic func {name}(_ sender: Any!)') for name in ('exportDICOMFile', 'exportQuicktime')]
if not all(actions):
    raise SystemExit('FAIL: the 3D MPR has no exportDICOMFile: or no exportQuicktime:')
code = '\n\n'.join(actions + [member('private func beginExport(asMovie: Bool)')]).replace('private ', '')

HARNESS = r'''
import Foundation

final class Sheet { let name: String; var isVisible = false; init(_ name: String) { self.name = name } }
final class Window {
    var opened: [String] = []
    func beginSheet(_ sheet: Sheet, completionHandler: (() -> Void)?) { opened.append(sheet.name); sheet.isVisible = true }
}
/// The source series: refuses, with its alert, until every image arrived.
final class Source { var isComplete = false, refusals = 0; func allowsVolumeOperation() -> Bool { if !isComplete { refusals += 1 }; return isComplete } }
final class Plane { var displayCrossLines = false; let curRoiList: [Int]? = [] }
struct Key<Value> { let value: Value }
enum ReconstructionPreferences {
    static let exportMatrixFor3D = Key(value: 0), exportIncludesAllViews = Key(value: false), lastMPRExportMode = Key(value: 1)
}
struct Store {
    subscript<Value>(key: Key<Value>) -> Value { key.value }
    func set<Value>(_ value: Value, for key: Key<Value>) {}
}
final class MPRController: NSObject {
    let window: Window? = Window(), reconstructionSource: Source? = Source()
    let quicktimeWindow: Sheet? = Sheet("movie"), dcmWindow: Sheet? = Sheet("DICOM")
    let mprView1: Plane? = Plane(), mprView2: Plane? = Plane(), mprView3: Plane? = Plane()
    var curExportView: Plane?, quicktimeExportMode = false
    var _clippingRangeThickness: Float = 1, _clippingRangeMode: Int32 = 1
    var dcmInterval: Float = 0, dcmSameIntervalAndThickness = false, dcmQuality: Int32 = 0, dcmFormat: Int32 = 0, dcmMode: Int32 = 0
    let preferenceStore = Store()
    func selectedView() -> Plane? { mprView1 }
    func getClippingRangeThicknessInMm() -> Float { 1 }
    func getMovieDataAvailable() -> Bool { false }
    /// The end of a sheet, as -endDCMExportSettings: leaves the window.
    func endSheet() { quicktimeWindow?.isVisible = false; dcmWindow?.isVisible = false; quicktimeExportMode = false }

    %s
}

var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }
let names = [false: "DICOM", true: "movie"]
func ask(_ window: MPRController, movie: Bool) { if movie { window.exportQuicktime(nil) } else { window.exportDICOMFile(nil) } }
for refused in [false, true] {
    for next in [false, true] {
        let window = MPRController(), which = "after a \(names[refused]!) export was refused"
        ask(window, movie: refused)
        check(window.window!.opened.isEmpty && window.reconstructionSource!.refusals == 1, "\(names[refused]!): a sheet opens over a series that is incomplete")
        window.reconstructionSource!.isComplete = true
        ask(window, movie: next)
        check(window.window!.opened == [names[next]!], "\(which) the \(names[next]!) button opens \(window.window!.opened)")
        check(window.quicktimeExportMode == next, "\(which) the \(names[next]!) sheet makes the other kind")
        // The current image alone is no movie.
        check(window.dcmMode == (next ? 0 : 1), "\(which) the \(names[next]!) sheet opens on what to export \(window.dcmMode)")
        // Asked for again, with the sheet open.
        ask(window, movie: !next)
        check(window.window!.opened.count == 1 && window.quicktimeExportMode == next, "a second request changes the open \(names[next]!) sheet")
        window.endSheet()
        ask(window, movie: !next)
        check(window.window!.opened.last == names[!next]!, "\(which) and a \(names[next]!) sheet, the other button opens \(window.window!.opened)")
    }
}
exit(failed ? 1 : 0)
'''

with tempfile.TemporaryDirectory(prefix='horos-mpr-export-sheet-') as folder:
    main = Path(folder) / 'main.swift'
    main.write_text(HARNESS % code)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(main), '-o', str(main.with_suffix(''))], check=True)
    if subprocess.run([str(main.with_suffix(''))], timeout=60).returncode:
        sys.exit(1)
print('PASS: each export button of the 3D MPR opens its own sheet, also after a refused export')
