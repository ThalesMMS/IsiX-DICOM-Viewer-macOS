#!/usr/bin/env python3
"""The same-patient row background is a background, not a text colour.

A long patient/study list must not gain **black areas
covering names** while scrolling, selecting or resizing, in light and dark and on
Retina.

`-[BrowserController outlineView:willDisplayCell:...]` hands the cell to the
study list's cells (StudyListCellStyler.swift), which fill the name cell when
`displaySamePatientWithColorBackground` is on and the row above is the same
patient. It filled it with `disabledControlTextColor` — a **text** colour. That
is pure black at 25 % alpha in Aqua and pure white at 25 % in Dark Aqua, so the
band over consecutive studies of one patient is literally black, and its mirror
in dark mode. The commented-out original beside it was
`secondarySelectedControlColor`, an actual row background.

This resolves the colour the shipped code names — parsed out of the source, so
the test measures what runs — and requires it to stay readable behind text in
both appearances.

The icons the cell draws beside the text are checked too: they stand upright in
the lists, which are flipped views.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources

root = Path(__file__).resolve().parents[1]
failures = []

browser = (root / 'Horos/Sources/StudyListCellStyler.swift').read_text()
block = re.search(r'textCell\?\.drawsBackground = background\n\s*if background \{(.*?)\n\s*\}', browser, re.S)
if not block:
    failures.append('the same-patient background is no longer set in StudyListCellStyler.swift')
    colour = None
else:
    named = re.search(r'textCell\?\.backgroundColor = NSColor\.(\w+)', block.group(1))
    if not named:
        failures.append('the same-patient background no longer names an NSColor')
        colour = None
    else:
        colour = named.group(1)

# Text colours are not backgrounds. These are the ones a reader could reach for.
TEXT_COLOURS = {
    'disabledControlTextColor', 'textColor', 'labelColor', 'secondaryLabelColor',
    'tertiaryLabelColor', 'quaternaryLabelColor', 'controlTextColor',
    'selectedTextColor', 'headerTextColor', 'blackColor',
}
if colour in TEXT_COLOURS:
    failures.append('%s is a text colour, not a background' % colour)

# ImageAndTextCell is Swift; the assertions read its Swift spelling.
cell = sources.source_text('ImageAndTextCell')
if cell.count('if self.drawsBackground, let backgroundColor = self.backgroundColor {') != 2:
    failures.append('ImageAndTextCell must not fill with a nil background colour; a nil colour '
                    'leaves whatever the context had, which is black')
if cell.count('imageFrame.fill(using: .sourceOver)') != 2:
    failures.append('ImageAndTextCell must blend the background instead of overwriting alpha')
if re.search(r'\n\s*(imageFrame\.fill\(\)|NSRectFill\(imageFrame\)|__NSRectFill\(imageFrame\))', cell):
    failures.append('ImageAndTextCell still fills with NSRectFill, which writes alpha rather than blending')

if colour and not failures:
    driver = ('''
import AppKit

@main struct Check {
    static func main() {
        let background = NSColor.%s
        var worst = 1.0
        for appearance in [NSAppearance(named: .aqua)!, NSAppearance(named: .darkAqua)!] {
            appearance.performAsCurrentDrawingAppearance {
                let b = background.usingColorSpace(.deviceRGB)!
                let t = NSColor.textColor.usingColorSpace(.deviceRGB)!
                func luma(_ c: NSColor) -> Double {
                    0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
                }
                // A text colour used as a background is opaque-ish black or white
                // and sits right on top of the text: the contrast collapses.
                let separation = abs(luma(b) - luma(t))
                print(String(format: "%%@: background luma %%.3f alpha %%.3f, text luma %%.3f, separation %%.3f",
                             appearance.name.rawValue, luma(b), b.alphaComponent, luma(t), separation))
                worst = min(worst, separation)
                // A row background has to be opaque, or the row beneath shows
                // through and the band changes with what is under it.
                precondition(b.alphaComponent > 0.99, "the row background is translucent")
            }
        }
        precondition(worst > 0.4, "text would not read against this background: \\(worst)")
        print(String(format: "separation at least %%.3f in both appearances", worst))
    }
}
''' % colour)
    with tempfile.TemporaryDirectory(prefix='horos-row-background-') as folder:
        path = Path(folder)
        (path / 'Check.swift').write_text(driver)
        build = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', str(path / 'Check.swift'),
                                '-o', str(path / 'check')], capture_output=True, text=True)
        if build.returncode:
            failures.append('cannot resolve NSColor.%s: %s' % (colour, build.stderr.strip()[-300:]))
        else:
            run = subprocess.run([str(path / 'check')], capture_output=True, text=True)
            print(run.stdout.strip())
            if run.returncode:
                failures.append('%s does not read as a row background: %s'
                                % (colour, run.stderr.strip()[-300:]))

# The icon before a name and the one after it stand upright in the lists, which
# are flipped views: a warning triangle, the pie of what has arrived and the
# report's page were drawn upside down. The cell itself draws an image red at
# the top and blue at the bottom, in a flipped view and in one that is not.
ICONS = '''
import AppKit

let HorosObjCExceptionKey = "exception"
enum HorosObjCException { static func perform(_ body: () -> Void) throws { body() } }
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ place: String) {}
struct Browser { func alternateButtonPressed(_ sender: Any?) {} }
struct BrowserWindow { let browser = Browser() }
struct Graph { func browserWindow(of window: NSWindow?) -> BrowserWindow? { nil } }
struct PreferencesSource { static let process = PreferencesSource(); let processGraph = Graph() }

let icon = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
    NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1).setFill(); rect.fill()
    NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1).setFill(); NSRect(x: 0, y: 5, width: 10, height: 5).fill()
    return true
}
class Upright: NSView {
    var atPoint = false
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        if atPoint { return icon.draw(at: NSPoint(x: 3, y: 5), from: .zero, operation: .sourceOver, fraction: 1) }
        let cell = ImageAndTextCell(textCell: "")
        cell.image = icon; cell.setLastImage(icon)
        cell.draw(withFrame: bounds, in: self)
    }
}
final class Flipped: Upright { override var isFlipped: Bool { true } }

@main struct Check {
    /// The colours at the top and at the bottom of an icon, 2 points inside it.
    @MainActor static func icon(in view: Upright, x: Int) -> String {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        view.cacheDisplay(in: view.bounds, to: rep)
        return [7, 12].map { y in
            let colour = rep.colorAt(x: x, y: y)!
            return colour.redComponent > 0.8 && colour.blueComponent < 0.4 ? "red" : colour.blueComponent > 0.8 && colour.redComponent < 0.4 ? "blue" : "none"
        }.joined(separator: "/")
    }
    @MainActor static func main() {
        let frame = NSRect(x: 0, y: 0, width: 60, height: 20)
        let flipped = Flipped(frame: frame), upright = Upright(frame: frame), former = Flipped(frame: frame)
        former.atPoint = true
        // The last image takes the 13 points at the right, 3 of them its margin.
        print(icon(in: flipped, x: 8), icon(in: flipped, x: 55), icon(in: upright, x: 8), icon(in: upright, x: 55), icon(in: former, x: 8))
    }
}
'''
with tempfile.TemporaryDirectory(prefix='horos-cell-icons-') as folder:
    path = Path(folder)
    (path / 'Check.swift').write_text(ICONS)
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', str(path / 'Check.swift'),
                            str(root / 'Horos/Sources/ImageAndTextCell.swift'), '-o', str(path / 'check')], capture_output=True, text=True)
    if build.returncode:
        failures.append('the cell of the lists did not compile: ' + build.stderr.strip()[-1500:])
    else:
        run = subprocess.run([str(path / 'check')], capture_output=True, text=True, timeout=60)
        # The last is an image drawn at a point of a flipped view, as the cell did.
        if run.stdout.split() != ['red/blue'] * 4 + ['blue/red']:
            failures.append('the icons of a row are not drawn upright (first and last icon in a flipped view, in one that '
                            'is not, and drawn at a point): %s %s' % (run.stdout.strip(), run.stderr.strip()[-300:]))

if failures:
    print('FAIL:')
    for item in failures:
        print(' ', item)
    raise SystemExit(1)

print('PASS: the same-patient row uses %s, opaque and readable in light and dark, and its icons stand upright' % colour)
