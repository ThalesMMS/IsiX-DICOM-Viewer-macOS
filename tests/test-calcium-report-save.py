#!/usr/bin/env python3
"""The calcium scoring window says whether its report was saved.

With a full disk, or an incoming folder that cannot be written, Save did
nothing visible: the report was not in the study and nobody was told. It was as
silent when it worked, and the file prepared for the database stayed in its
folder when it could not be published.

The delivery of CalciumScoringWindowController+Report.swift and what it shows
are compiled as they are, with publish and discard of DatabaseIngest.swift, over
throwaway folders. Checked:

* a report written and published is in the folder with its bytes and no other
  file, and nothing is reported;
* a write that fails, in a folder without permission or for a reason of its
  own, and a publication that fails, give a reason in the system's words and
  leave nothing prepared behind;
* a failure is a sheet of the window with that reason, and a success a note that
  is no sheet and runs no modal session.

No DICOM file and no database are needed.

    python3 tests/test-calcium-report-save.py
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
from isix_modules import module_flags  # noqa: E402

SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'
report = (SOURCES / 'CalciumScoringWindowController+Report.swift').read_text(encoding='utf-8')
ingest = (SOURCES / 'DatabaseIngest.swift').read_text(encoding='utf-8')


def method(source, signature):
    start = source.index('    ' + signature)
    return source[start:source.index('\n    }\n', start) + 7]


PROGRAM = r'''
import AppKit
import IsiXContracts

struct DatabaseIngest {
INGEST
}

final class CalciumScoringWindowController: NSWindowController {
REPORT
}

let files = FileManager.default
let base = URL(fileURLWithPath: CommandLine.arguments[1])
let pdf = Data("%PDF-1.4 score".utf8), dicom = Data("DICM score".utf8)
var failures = 0
@MainActor func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failures += 1 } }

/// Delivers a report into a new folder; what is in it after, and the reason given.
@MainActor func deliver(_ name: String, prepare: (URL) throws -> Void = { _ in }, write: (String) -> Bool) -> (left: [String], reason: NSError?) {
    let folder = base.appendingPathComponent(name)
    try! files.createDirectory(at: folder, withIntermediateDirectories: true)
    try! prepare(folder)
    let draft = IngestDraft(folder: IngestFolder(path: folder.path), name: "CalciumScore11.dcm")
    let reason = CalciumScoringWindowController.deliver(draft, of: pdf, through: DatabaseIngest(), write: write)
    try! files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    return (try! files.contentsOfDirectory(atPath: folder.path).sorted(), reason)
}
@MainActor func written(_ path: String) -> Bool { (try? dicom.write(to: URL(fileURLWithPath: path))) != nil }

@MainActor func run() {
    let saved = deliver("saved", write: { written($0) })
    check(saved.reason == nil && saved.left == ["CalciumScore11.dcm"], "a report saved: \(saved)")
    check(files.contents(atPath: base.path + "/saved/CalciumScore11.dcm") == dicom, "the report published is not the one written")

    let locked = deliver("locked", prepare: { try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: $0.path) }, write: { written($0) })
    check(locked.left == [] && locked.reason?.code == CocoaError.fileWriteNoPermission.rawValue, "a folder without permission: \(locked)")

    let refused = deliver("refused") { path in
        try? Data("half".utf8).write(to: URL(fileURLWithPath: path))
        return false
    }
    check(refused.left == [] && refused.reason != nil, "a write that fails half way: \(refused)")

    // Something that a file cannot take the place of has its name.
    let taken = deliver("taken", prepare: { try files.createDirectory(at: $0.appendingPathComponent("CalciumScore11.dcm/inside"), withIntermediateDirectories: true) },
                        write: { written($0) })
    check(taken.left == ["CalciumScore11.dcm"] && taken.reason?.domain == NSPOSIXErrorDomain && taken.reason?.code == Int(EISDIR),
          "a publication that fails: \(taken)")

    NSApplication.shared.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    // A pop-over needs a window that is on: this one is away from every screen and transparent.
    window.alphaValue = 0
    window.orderFrontRegardless()
    let button = NSButton(title: "Save", target: nil, action: nil)
    window.contentView?.addSubview(button)
    let controller = CalciumScoringWindowController(window: window)
    func texts(in view: NSView?) -> [String] {
        view.map { ($0 as? NSTextField).map { [$0.stringValue] } ?? $0.subviews.flatMap { texts(in: $0) } } ?? []
    }
    controller.showSent(from: button)
    let note = NSApp.windows.first { texts(in: $0.contentView).contains("The report was sent to the database.") }
    check(note != nil && note !== window && window.attachedSheet == nil && NSApp.modalWindow == nil, "a report saved shows no note, or a modal one")
    controller.showNotSaved(locked.reason)
    let shown = texts(in: window.attachedSheet?.contentView)
    check(shown.contains("The report could not be saved.") && shown.contains(locked.reason?.localizedDescription ?? "-"),
          "the sheet of a failure says \(shown)")
}
MainActor.assumeIsolated { run() }
exit(failures == 0 ? 0 : 1)
'''


def main():
    save = method(report, 'func saveDocument(_ sender: Any!)')
    steps = [save.find(step) for step in ('Self.deliver(draft', 'return showNotSaved(failure)', 'showSent(from: sender)')]
    if -1 in steps or steps != sorted(steps) or 'return showNotSaved(nil)' not in save:
        print('FAIL: Save does not say how the delivery of the report went')
        return 1
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return 2
    code = (PROGRAM.replace('INGEST\n', method(ingest, 'func publish(fileAt path: String') + method(ingest, 'func publish(_ draft: IngestDraft')
                            + method(ingest, 'func discard(_ draft: IngestDraft)'))
            .replace('REPORT\n', method(report, 'static func deliver(') + method(report, 'func showNotSaved(') + method(report, 'func showSent(')))
    with tempfile.TemporaryDirectory(prefix='horos-calcium-report-') as directory:
        work = Path(directory)
        (work / 'main.swift').write_text(code, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'main', *module_flags('IsiXContracts', work / 'modules'),
                                str(SOURCES.parents[1] / 'Modules/IsiXDatabase/Sources/IncomingArrivals.swift'),
                                str(work / 'main.swift'), '-o', str(work / 'check')], capture_output=True, text=True, timeout=400)
        if built.returncode:
            print('FAIL: the delivery of the report does not compile alone\n' + built.stderr[-4000:])
            return 1
        run = subprocess.run([str(work / 'check'), str(work / 'folders')], capture_output=True, text=True, timeout=60)
        if run.returncode:
            print((run.stdout.strip() or run.stderr.strip()[-1500:]) + f'\nFAIL: exit {run.returncode}')
            return 1
    print('PASS: a calcium score report that is not saved says why and leaves nothing behind, and one that is saved is announced')
    return 0


if __name__ == '__main__':
    sys.exit(main())
