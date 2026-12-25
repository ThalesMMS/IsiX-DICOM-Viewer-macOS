#!/usr/bin/env python3
"""The question for the access to a disk, in the sandboxed edition, gives it, and ends with the disk.

- The App Sandbox gives what is chosen in an open panel only once the answer of
  the panel is read: Allow is enough, and the question does not come back.
- A disk ejected with the question on screen takes it along, and the panel the
  question opened too: neither is left to answer over a disk that is gone.
- The ejection of another disk leaves the question.
- The name of a disk that was not read has the width it needs before the reason
  beside it, which its tooltip has too; the count of an album keeps its width.

The methods of SourceList.swift and SandboxFileAccess.swift are compiled as they
are, over doubles of the alert and of the panel that run real modal loops, in
windows nobody sees. PrettyCell.swift is drawn in a picture.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(name):
    path = f'Horos/Sources/{name}.swift'
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode()
    return (root / path).read_text()


def method(text, start):
    at = text.index(start)
    return text[at:text.index('\n    }\n', at)] + '\n    }\n'


sources = read('SourceList')
members = method(sources, '    func removeVolume(atDevicePath') + method(sources, '    func askForAccess(to volume')
members += ''.join(line + '\n' for line in sources.splitlines() if 'private var accessQuestions:' in line)
ask = method(read('SandboxFileAccess'), '    @MainActor static func ask(forVolume')

SOURCE = r'''
import AppKit

class DataNodeIdentifier: NSObject {}
final class MountedDatabaseNodeIdentifier: DataNodeIdentifier {
    let devicePath: String?
    init(_ path: String) { devicePath = path }
    func willUnmount() {}
}
func literallyEqual(_ one: String?, _ other: String?) -> Bool { one == other }
final class Browser { let database: Int? = nil }
enum DicomDatabase { static func `default`() -> Int? { nil } }

@MainActor func unseen(_ window: NSWindow) { window.alphaValue = 0; window.isReleasedWhenClosed = false; window.ignoresMouseEvents = true }
@MainActor func soon(_ seconds: Double, _ body: @escaping @MainActor () -> Void) -> Timer {
    let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(body) }
    RunLoop.main.add(timer, forMode: .common)
    return timer
}
/// What happens while a window is up, and what the user answers if it is still there after a second.
var events: [String] = [], alertAnswers: [NSApplication.ModalResponse] = [], during: [String: () -> Void] = [:]
@MainActor func modal(_ name: String, _ window: NSWindow, answer: NSApplication.ModalResponse) -> NSApplication.ModalResponse {
    events.append(name)
    let happening = soon(0.05) { during[name]?() }, answering = soon(during[name] == nil ? 0.05 : 1) { events.append("answered"); NSApp.stopModal(withCode: answer) }
    defer { happening.invalidate(); answering.invalidate(); window.orderOut(nil) }
    return NSApp.runModal(for: window)
}
@MainActor final class NSAlert {
    var messageText = "", informativeText = ""
    let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [.titled], backing: .buffered, defer: false)
    init() { unseen(window) }
    func addButton(withTitle title: String) {}
    func runModal() -> NSApplication.ModalResponse {
        modal("alert", window, answer: alertAnswers.isEmpty ? .alertSecondButtonReturn : alertAnswers.removeFirst())
    }
}
final class NSOpenPanel: NSPanel {
    static var isRead = false
    var canChooseDirectories = false, canChooseFiles = true, allowsMultipleSelection = true, directoryURL: URL?, message = "", prompt = ""
    convenience init() {
        self.init(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [.titled], backing: .buffered, defer: false)
        unseen(self)
    }
    var urls: [URL] { Self.isRead = true; return [directoryURL!] }
    var url: URL? { urls.first }
    func runModal() -> NSApplication.ModalResponse { modal("panel", self, answer: .OK) }
}
enum SandboxFileAccess {
    @MainActor static func isKept(_ path: String) -> Bool { !NSOpenPanel.isRead }
ASK
}
@MainActor final class SourceList {
    var browser: Browser? = Browser(), content: [Any] = []
    var arranged: [Any] { content }
    func source(for database: Int?) -> DataNodeIdentifier? { nil }
    func showLater(_ database: Int?) {}
    func redraw() {}
    func remove(_ source: DataNodeIdentifier) { content.removeAll { $0 as? DataNodeIdentifier === source } }
    func analyzeVolume(atPath path: String) { events.append("read") }
MEMBERS
}

@MainActor func check(_ what: String, _ expected: [String], answers: [NSApplication.ModalResponse], _ happening: (SourceList) -> [String: () -> Void]) {
    let list = SourceList(), disk = MountedDatabaseNodeIdentifier("/Volumes/EXAMS")
    list.content = [disk, MountedDatabaseNodeIdentifier("/Volumes/OTHER")]
    (events, alertAnswers, during, NSOpenPanel.isRead) = ([], answers, happening(list), false)
    list.askForAccess(to: disk)
    if events != expected { print("FAIL: \(what): \(events), not \(expected)"); failed = true }
}

/// The columns of a cell 150 points wide that the title and the text beside it take, the title drawn alone being `alone`.
@MainActor func columns(_ title: String, _ right: String?, yields: Bool) -> (first: Int, title: Int) {
    let cell = PrettyCell()
    cell.title = title
    cell.font = NSFont.systemFont(ofSize: 12)
    cell.rightText = right as NSString?
YIELDS
    let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 150, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
    _ = cell.drawTitle(cell.attributedTitle, withFrame: NSRect(x: 0, y: 0, width: 150, height: 20), in: NSView(frame: NSRect(x: 0, y: 0, width: 150, height: 20)))
    NSGraphicsContext.restoreGraphicsState()
    let width = Int(ceil(cell.attributedTitle.size().width)) + 4
    var hash = 0, last = 0
    for x in 0..<150 { for y in 0..<20 where picture.colorAt(x: x, y: y)!.alphaComponent > 0.1 {
        if x < width { hash = hash &* 31 &+ x &* 20 &+ y }
        last = x
    } }
    return (hash, last)
}

var failed = false
NSApplication.shared.setActivationPolicy(.accessory)
check("Allow", ["alert", "answered", "panel", "answered", "read"], answers: [.alertFirstButtonReturn, .alertFirstButtonReturn]) { _ in [:] }
check("the disk ejected with the question on screen", ["alert"], answers: [.alertFirstButtonReturn]) { list in
    ["alert": { list.removeVolume(atDevicePath: "/Volumes/EXAMS") }]
}
check("the disk ejected with the panel on screen", ["alert", "answered", "panel"], answers: [.alertFirstButtonReturn]) { list in
    ["panel": { list.removeVolume(atDevicePath: "/Volumes/EXAMS") }]
}
check("another disk ejected", ["alert", "answered"], answers: [.alertSecondButtonReturn]) { list in
    ["alert": { list.removeVolume(atDevicePath: "/Volumes/OTHER") }]
}
let name = "EXAMS 3493 CD"
if columns(name, "No permission", yields: true).first != columns(name, nil, yields: false).first {
    print("FAIL: the name of the disk is shortened for the reason beside it"); failed = true
}
if columns("CD", "No permission", yields: true).title < 140 { print("FAIL: the reason is not shown beside a short name"); failed = true }
if columns("A long name of an album here", "1234", yields: false).title < 140 { print("FAIL: the count of an album is not shown"); failed = true }
exit(failed ? 1 : 0)
'''

with tempfile.TemporaryDirectory(prefix='isix-access-question-') as folder:
    folder = Path(folder)
    cell = read('PrettyCell')
    yields = '    cell.rightTextYields = yields' if 'rightTextYields' in cell else ''
    (folder / 'main.swift').write_text(SOURCE.replace('ASK\n', ask).replace('MEMBERS\n', members).replace('YIELDS', yields))
    (folder / 'PrettyCell.swift').write_text(cell)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', str(folder / 'main.swift'), str(folder / 'PrettyCell.swift'),
                            '-o', str(folder / 'question')], capture_output=True, text=True)
    if built.returncode:
        print('\n'.join(line for line in built.stderr.splitlines() if 'error:' in line) or built.stderr[-4000:])
        print('FAIL: the question does not compile')
        sys.exit(1)
    run = subprocess.run([str(folder / 'question')], capture_output=True, text=True, timeout=60)
print(run.stdout, end='')
if run.returncode:
    print(run.stderr[-2000:])
    sys.exit(1)
print('PASS: Allow gives the access at once, the question ends with its disk, and the name of the disk comes before the reason')
