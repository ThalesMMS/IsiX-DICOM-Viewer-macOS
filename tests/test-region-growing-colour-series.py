#!/usr/bin/env python3
"""Grow Region is disabled over colour images, and says why when it is called.

The four bytes of a colour pixel were handed to the filter as one number: a grey
of 100 is 1.7e22, no interval holds it, and nothing grew, without a word.

The menu's case of the validation (ViewerMenuValidation.swift) and the opening
of the window (ThreeDViewerLauncher.swift) run as they stand over a stand-in of
the viewer. Over a colour image the item is disabled, and a call from a shortcut
or a plugin shows an alert, opens no window and leaves the growing mode of the
preferences; over a grey one the item is enabled and the window opens. The
toolbar's item is ViewerToolbarCatalogTests'; here, that the factory gives the
rule the colour of the image shown, and that the texts have a translation.

    python3 tests/test-region-growing-colour-series.py
"""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

root = Path(__file__).resolve().parents[1]
MESSAGE = 'This tool currently does not work with RGB data series.'


def between(name, start, end):
    text = (root / 'Horos/Sources' / name).read_text(encoding='utf-8')
    first = text.index(start)
    return text[first:text.index(end, first + len(start))]


case = between('ViewerMenuValidation.swift', '        case #selector(ViewerController.segmentationTest(_:)):', '\n        case ')
opening = between('ThreeDViewerLauncher.swift', '    func openRegionGrowing(', '\n    }\n') + '\n    }\n'
toolbar = between('ViewerToolbarItemFactory.swift', '        case .valuesToGrow:', '\n        }')
if 'facts.isColour = viewer.horos_imageView?.curDCM?.isRGB ?? false' not in toolbar:
    sys.exit('FAIL: the toolbar does not tell its rule the colour of the image shown')
for language in ('ar', 'de', 'es', 'fr', 'hi', 'it-IT', 'ja-JP', 'ko', 'pt-BR', 'ru', 'zh-Hans'):
    strings = json.loads(subprocess.check_output(
        ['plutil', '-convert', 'json', '-o', '-', str(root / f'Horos/Resources/{language}.lproj/Localizable.strings')]))
    for text in (MESSAGE, 'Growing Region'):
        if strings.get(text, text) == text:
            sys.exit(f'FAIL: {language}: no translation of {text!r}')

PROGRAM = r'''
import AppKit

struct DCMPix { var isRGB = false, pixelSpacingX = 1.0, pixelSpacingY = 1.0 }
final class ImageView { var curDCM: DCMPix? = DCMPix() }
@MainActor final class ViewerController: NSObject {
    let horos_imageView: ImageView? = ImageView()
    let horos_curMovieIndex: Int16 = 0
    func horos_pixArray(_ index: Int) -> [DCMPix] { [horos_imageView!.curDCM!, DCMPix()] }
    func isDataVolumicIn4D(_ all: Bool) -> Bool { false }
    func displayAWarningIfNonTrueVolumicData() {}
    func clear8bitRepresentations() {}
    func computeInterval() -> Float { 1 }
    func putSlicesInSpatialOrder() {}
    func setThicknessInterval(_ sender: Any?) {}
    @objc func segmentationTest(_ sender: Any!) {}
}
final class ITKSegmentation3DController: NSWindowController {
    static var opened = 0
    static func segmentationController(forViewer viewer: ViewerController) -> ITKSegmentation3DController? { nil }
    init(viewer: ViewerController) { super.init(window: nil); Self.opened += 1 }
    required init?(coder: NSCoder) { nil }
    override func showWindow(_ sender: Any?) {}
}
enum VolumeRenderingPreferences { case growingRegionType }
@MainActor final class Preferences {
    var mode = 1
    func set(_ value: Int, for key: VolumeRenderingPreferences) { mode = value }
}
@MainActor struct Launcher {
    let viewer: ViewerController, preferences = Preferences(), shiftHeld = false
    static var alerts: [String] = []
    func alert(_ title: String, _ message: String) { Self.alerts.append(title + ": " + message) }
    func handOver(_ controller: AnyObject?) {}
OPENING
}
@MainActor func isEnabled(_ viewer: ViewerController) -> Bool {
    let imageView = viewer.horos_imageView, action: Selector? = #selector(ViewerController.segmentationTest(_:))
    var state = (isEnabled: true, isChecked: false)
    switch action {
CASE
    default: break
    }
    return state.isEnabled
}
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); exit(1) } }
MainActor.assumeIsolated {
    let grey = Launcher(viewer: ViewerController())
    check(isEnabled(grey.viewer), "Grow Region is disabled over a grey image")
    grey.openRegionGrowing(nil)
    check(ITKSegmentation3DController.opened == 1 && Launcher.alerts.isEmpty && grey.preferences.mode == 0, "a grey series does not open the window as before")

    let colour = Launcher(viewer: ViewerController())
    colour.viewer.horos_imageView?.curDCM?.isRGB = true
    check(!isEnabled(colour.viewer), "Grow Region is enabled over a colour image")
    colour.openRegionGrowing(nil)
    check(ITKSegmentation3DController.opened == 1, "the window opens over a colour image")
    check(Launcher.alerts == ["Growing Region: MESSAGE"], "a call over a colour image is not told why: \\(Launcher.alerts)")
    check(colour.preferences.mode == 1, "a refused call changed the growing mode of the preferences")
}
print("ok: Grow Region is disabled over a colour image, refuses with a reason, and opens over a grey one")
'''
program = PROGRAM.replace('OPENING\n', opening).replace('CASE\n', case + '\n').replace('MESSAGE', MESSAGE)
with tempfile.TemporaryDirectory(prefix='horos-region-growing-colour-') as folder:
    (Path(folder) / 'main.swift').write_text(program, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', str(Path(folder) / 'main.swift'), '-o', str(Path(folder) / 'check')],
                           capture_output=True, text=True, timeout=300)
    if built.returncode:
        sys.exit('FAIL: the validation and the opening do not compile over the stand-ins:\n' + built.stderr[-4000:])
    sys.exit(subprocess.run([str(Path(folder) / 'check')], timeout=60).returncode)
