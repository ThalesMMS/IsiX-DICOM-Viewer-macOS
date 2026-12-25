#!/usr/bin/env python3
"""Exercise the production 2D wheel stepping branches and the keys that move through the images.

The branches are DCMView+Scrolling.swift's, compiled as they are in a stand-in
view with IsiXImaging, whose StackNavigation (over WheelSteps) makes the steps
and ends them around the series or at its ends, and run: ordinary,
stack (Shift) and ComPACS steps, signed large deltas, an index past the
short's range, the clamp of a huge step, and the clamp or wrap after the step.

What the synchronized viewers are sent is how far the view moved, whatever the
event asked. A second view, of a series as long or longer, follows by relative
index as the application does (SyncSeriesIndex): past either end of the series,
looping or not, with the wheel, the arrows, Page Up and Down with tiles, Home and
End (DCMView+Keyboard.swift's branches), it stays as many images away as it was.
A key that shows another stack, Command with an arrow (another series) or a hot
key (another plane), sends no move.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness_defaults  # noqa: E402  - the harness's preferences stay in its own process
import isix_modules  # noqa: E402

root = Path(__file__).resolve().parents[1]
s = (root / 'Horos/Sources/DCMView+Scrolling.swift').read_text()
wheel = s[s.index('    public override dynamic func scrollWheel(with theEvent: NSEvent) {'):]
a = wheel.index('} else if modifiers.contains(.shift) {')
b = wheel.index('\n        } else if abs(Double(deltaX)) > 0.7 {', a)
branch = 'if' + wheel[a + len('} else if'):b]
a = wheel.index('        if !self.scrollThroughSeriesIfNecessary(Int32(self.horos_curImage)) {')
SEND = '        self.sendSyncMessage(Int(self.horos_curImage) - previous)\n'
finish = wheel[a:wheel.index(SEND, a) + len(SEND)]
previous = '        let previous = Int(self.horos_curImage)\n'
assert wheel.count(previous) == 1 and wheel.index('.inputWindowDidBecomeMain(') < wheel.index(previous) < wheel.index(branch[2:]), \
    'the wheel no longer keeps the image shown before it moves'
keys = (root / 'Horos/Sources/DCMView+Keyboard.swift').read_text()
keys = keys[keys.index('    public override dynamic func keyDown(with event: NSEvent) {'):keys.index('    private func deleteSelectedROIs() {')]
shown = '        let previmage = self.horos_curImage\n'
assert keys.count(shown) == 1, 'the keys no longer keep the image shown before they move'
a = keys.index('} else if Int(c) == NSLeftArrowFunctionKey {')
b = keys.index('} else if c == 9 { // Tab key', a)
moves = shown + '        if' + keys[a + len('} else if'):b] + '} else { changesPlane() }\n'
a = keys.index('        if previmage != self.horos_curImage {')
moves += keys[a:keys.index('\n        }\n', a) + len('\n        }\n')]
assert 'let settings = ScrollSettings(preferences: PreferencesSource.process.preferences)' in wheel, \
    'the wheel no longer reads its preferences through ScrollSettings'

code = harness_defaults.SWIFT + r'''
import AppKit
import IsiXImaging

nonisolated(unsafe) var compact = false
enum PluginManager { static func isComPACS() -> Bool { compact } }
final class Pix { var stack: Int16 = 3 }
func inputBeyondLast(_ index: Int, _ count: Int) -> Bool { UInt(bitPattern: index) >= UInt(bitPattern: count) }
final class Controller {
    func inputAdjustSlider() {}
    func inputSetKeyImage(_ view: View) {}
    func inputMaxMovieIndex() -> Int { 1 }
}
func inputMessages(_ controller: Controller) -> Controller? { controller }
/// The next responder: the viewer's window, which opens another series with Command and an arrow.
class Responder {
    var opensSeries: (() -> Void)?
    func keyDown(with event: NSEvent) {
        guard let opensSeries else { fatalError("the key goes on to the next responder") }
        opensSeries()
    }
}
final class View: Responder {
    var stackNavigation = StackNavigation()
    var horos_curImage: Int { get { stackNavigation.current } set { stackNavigation.current = newValue } }
    var horos_imageRows = 2, horos_imageColumns = 2
    var curDCM: Pix? = Pix()
    var dcmPixList: [Int] = []
    var horos_scaleValue: Float = 1, scaleValue: Float = 1, needsDisplay = false
    var sent: [Int] = []
    /// What a hot key does; the branch of the hot keys itself is not compiled here.
    var changesPlane: () -> Void = {}
    func sendSyncMessage(_ images: Int) { sent.append(images) }
    func inputShowCurrentImage() {}
    func is2DViewer() -> Bool { true }
    func windowController() -> Controller { Controller() }
    func scrollThroughSeriesIfNecessary(_ i: Int32) -> Bool { false }
    func step(_ deltaY: Float, reverse reverseScrollWheel: Float, modifiers: NSEvent.ModifierFlags) {
BRANCH
    }
    func finish(from previous: Int) {
        let dcmPixList = self.dcmPixList
        // ScrollSettings' loopScrollWheel, as the module tests read it.
        let settings = (loops: UserDefaults.standard.bool(forKey: "loopScrollWheel"), zooms: false)
FINISH
    }
    func wheel(_ deltaY: Float, modifiers: NSEvent.ModifierFlags) {
        let previous = horos_curImage
        step(deltaY, reverse: 1, modifiers: modifiers)
        finish(from: previous)
    }
    func press(_ key: Int, _ flags: NSEvent.ModifierFlags) {
        let c = UInt16(key), dcmPixList = self.dcmPixList, page = horos_imageRows * horos_imageColumns
        let wc = inputMessages(windowController())
        let event = NSEvent()
KEYS
    }
}
func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition { FileHandle.standardError.write("FAIL line \(line): \(what)\n".data(using: .utf8)!); exit(1) }
}
let v = View()
for shift in [false, true] { for rev: Float in [-1, 1] {
    let modifiers: NSEvent.ModifierFlags = shift ? .shift : []
    for d in -30...30 where d != 0 {
        v.horos_curImage = 100
        var change = rev * Float(d) / 2.5
        if shift { change = change >= 0 ? max(1, change.rounded(.up)) : min(-1, change.rounded(.down)) }
        else { change = change > 0 ? max(1, change) : min(-1, change) }
        let expected = Int((shift ? 3 : 4) * change)
        v.step(Float(d), reverse: rev, modifiers: modifiers)
        check(v.horos_curImage == 100 + expected, "shift \(shift) reverse \(rev) delta \(d)")
    }
    v.horos_curImage = 100; v.step(rev * 1e12, reverse: rev, modifiers: modifiers)
    check(v.horos_curImage == Int(Int32.max), "large forward")
    v.horos_curImage = 100; v.step(-rev * 1e12, reverse: rev, modifiers: modifiers)
    check(v.horos_curImage < 0, "large backward")
    v.horos_curImage = Int(Int16.max); v.step(rev * 5, reverse: rev, modifiers: modifiers)
    check(v.horos_curImage == Int(Int16.max) + (shift ? 6 : 8), "past the short's limit")
} }
// Exercise the production clamp/wrap after the safe step.
v.horos_imageRows = 1; v.horos_imageColumns = 1
v.dcmPixList = Array(0..<16)
for loop in [false, true] {
    UserDefaults.standard.set(loop, forKey: "loopScrollWheel")
    v.horos_curImage = 7; v.step(Float.greatestFiniteMagnitude, reverse: 1, modifiers: []); v.finish(from: 7)
    check(v.horos_curImage == (loop ? 0 : 15), "past the last image, loop \(loop)")
    v.horos_curImage = 7; v.step(-Float.greatestFiniteMagnitude, reverse: 1, modifiers: []); v.finish(from: 7)
    check(v.horos_curImage == (loop ? 15 : 0), "before the first image, loop \(loop)")
}
v.horos_imageRows = 2; v.horos_imageColumns = 2
compact = true; v.horos_curImage = 100
v.step(1e12, reverse: 1, modifiers: [])
check(v.horos_curImage == 104, "ComPACS steps one row of images")
compact = false
// A view that follows by relative index, some images away from the one scrolled.
for loop in [false, true] { for followed in [100, 120] { for apart in [0, 7] { for tiles in [1, 2] {
    UserDefaults.standard.set(loop, forKey: "loopScrollWheel")
    v.horos_imageRows = tiles; v.horos_imageColumns = tiles
    v.dcmPixList = Array(0..<100)
    v.horos_curImage = 90
    var other = 90 + apart
    func follows(_ what: String, _ event: () -> Void) {
        let before = v.horos_curImage
        v.sent = []
        event()
        // One message, but for a key that moved nothing, which sends none.
        check(v.sent == [v.horos_curImage - before] || (v.sent.isEmpty && v.horos_curImage == before),
              "\(what) from \(before) to \(v.horos_curImage) sends \(v.sent), loop \(loop), \(tiles * tiles) tiles")
        for images in v.sent {
            other = SyncSeriesIndex.relativeIndex(current: other, difference: images, count: followed, flippedData: false)
        }
        check(other == (v.horos_curImage + apart) % followed, "\(what): image \(v.horos_curImage), the other at \(other) of \(followed), \(apart) apart")
    }
    for delta: Float in [20, 20, 20, -7.5, -300, -40, 2.5] {
        for modifiers: NSEvent.ModifierFlags in [[], .shift] { follows("wheel \(delta)") { v.wheel(delta, modifiers: modifiers) } }
    }
    let ends = [(NSEndFunctionKey, 99), (NSHomeFunctionKey, 0)]
    for (end, image) in ends {
        follows("key \(end)") { v.press(end, []) }
        check(v.horos_curImage == image && v.sent.count == 1, "Home and End go to the ends")
        for key in [NSPageUpFunctionKey, NSPageDownFunctionKey, NSPageDownFunctionKey, NSLeftArrowFunctionKey, NSRightArrowFunctionKey, NSRightArrowFunctionKey] {
            for step in 0..<3 { follows("key \(key)") { v.press(key, step == 1 && key != NSPageUpFunctionKey && key != NSPageDownFunctionKey ? .control : []) } }
        }
    }
} } } }
// Another series in the same view, opened on its image 40, or another plane: not 50 images back.
v.dcmPixList = Array(0..<100)
v.opensSeries = { v.horos_curImage = 40 }
for key in [NSLeftArrowFunctionKey, NSRightArrowFunctionKey] {
    v.horos_curImage = 90; v.sent = []
    v.press(key, .command)
    check(v.horos_curImage == 40 && v.sent == [0], "Command and an arrow send \(v.sent) for another series")
}
v.horos_curImage = 90; v.sent = []
v.changesPlane = { v.horos_curImage = 40 }
v.press(Int(UInt8(ascii: "x")), [])
check(v.horos_curImage == 40 && v.sent == [0], "a hot key sends \(v.sent) for another plane")
print("PASS: ordinary/stack/ComPACS stepping, signed large deltas and stepping past the short's range; the wheel and the keys send how far the view moved")
'''.replace('BRANCH', branch).replace('FINISH', finish).replace('KEYS', moves)

with tempfile.TemporaryDirectory(prefix='horos-wheel-index-') as d:
    p = Path(d)
    (p / 'main.swift').write_text(code)
    flags = isix_modules.module_flags('IsiXImaging', p / 'module')
    subprocess.run(['xcrun', 'swiftc', *flags, str(p / 'main.swift'), str(root / 'Horos/Sources/SyncSeriesIndex.swift'), '-o', str(p / 'test')], check=True)
    subprocess.run([str(p / 'test')], check=True, timeout=60)
