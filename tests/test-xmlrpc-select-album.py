#!/usr/bin/env python3
"""SelectAlbum selects the album it is asked for, not the one before it.

The albums table of the browser has a "Database" row before the albums. The
request looked for the name among the albums and gave its place there to the
table: the album before was selected, "Database" for the first one, and the
caller was answered success.

The method of XMLRPCInterface+Display.swift and the selection by name it goes
through (BrowserController+Albums.swift and StudyListContent.swift) are
compiled as they are over doubles of the albums, with a real NSTableView. For
each album, the first and the last included, the name in the selected row is
the one asked for, from the main thread (a link, a script) and from the thread
of a connection; an unknown name is answered -1 and leaves the selection.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

ROOT = Path(__file__).resolve().parents[1]
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc) and AppKit', file=sys.stderr)
    sys.exit(2)


def member(name, start):
    text = (ROOT / 'Horos/Sources' / name).read_text(encoding='utf-8')
    at = text.index(start)
    return text[at:text.index('\n    }\n', at) + 7]


DOUBLES = r'''
import AppKit

final class DicomAlbum: NSObject {
    let name: String?
    init(_ name: String) { self.name = name }
}
final class DicomDatabase {
    let managedObjectContext: NSObject? = NSObject()
    let stored = ["CT", "MR", "Teaching", "Today"].map(DicomAlbum.init)
}
struct CoreDataAlbumStore {
    let database: DicomDatabase
    func fetchAlbums() -> [DicomAlbum] { database.stored }
}
enum BrowserObjC { static func literallyEqual(_ a: String?, _ b: String?) -> Bool { a == b } }

@MainActor final class StudyListContent {
    let database: DicomDatabase? = DicomDatabase()
    let albumTable: NSTableView? = NSTableView()
    func albums() -> [DicomAlbum] { database?.stored ?? [] }
''' + ''.join(member('StudyListContent.swift', start) for start in (
    '    func albumRows() -> [Any] {', '    @discardableResult\n    func selectAlbumRow(', '    @discardableResult\n    func selectAlbum(named')) + r'''}

@MainActor final class BrowserController: NSObject, NSTableViewDataSource {
    let studyList = StudyListContent()
    func numberOfRows(in tableView: NSTableView) -> Int { studyList.albumRows().count }
''' + member('BrowserController+Albums.swift', '    @objc(selectAlbumWithName:)') + r'''}

struct BrowserWindow: Sendable { let browser: BrowserController }
final class ProcessGraph: Sendable {
    @MainActor var browserWindow: BrowserWindow?
}

func onMainRunLoopSync<Value: Sendable>(_ body: @escaping @MainActor @Sendable () -> Value) -> Value {
    if Thread.isMainThread { return MainActor.assumeIsolated(body) }
    return DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
}
enum RISRequestRules { static func nonEmptyText(_ value: Any?) -> String? { (value as? String).flatMap { $0.isEmpty ? nil : $0 } } }

final class XMLRPCInterface: NSObject {
    let processGraph = ProcessGraph()
    static func parameter(_ request: NSDictionary?, _ name: String) -> Any? { request?[name] }
    static func answer(_ code: Int) -> NSDictionary { ["error": "\(code)"] }
    static func error(withCode code: Int) -> NSError { NSError(domain: "XMLRPC", code: code) }
    static func answering(_ error: NSErrorPointer, _ body: () throws -> NSDictionary?) -> NSDictionary? {
        do { return try body() } catch let failure { error?.pointee = failure as NSError; return nil }
    }
''' + member('XMLRPCInterface+Display.swift', '    @objc(SelectAlbum:error:)') + '}\n'

MAIN = r'''
import AppKit

nonisolated(unsafe) var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { failed = true; print("FAIL:", message) }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    let browser = BrowserController(), table = browser.studyList.albumTable!
    table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")))
    table.dataSource = browser
    table.reloadData()
    let interface = XMLRPCInterface()
    interface.processGraph.browserWindow = BrowserWindow(browser: browser)
    @MainActor func selected() -> String? { (browser.studyList.albumRows()[max(table.selectedRow, 0)] as? DicomAlbum)?.name }

    @MainActor func ask(_ name: String, onConnection: Bool) -> String? {
        nonisolated(unsafe) var answer: String?
        nonisolated(unsafe) let asked = interface
        if !onConnection { return asked.selectAlbum(["name": name], error: nil)?["error"] as? String }
        nonisolated(unsafe) var done = false
        Thread.detachNewThread {
            answer = asked.selectAlbum(["name": name], error: nil)?["error"] as? String
            DispatchQueue.main.async { done = true }
        }
        while !done { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
        return answer
    }

    for onConnection in [false, true] {
        for name in ["CT", "Today", "MR", "Teaching"] {
            check(ask(name, onConnection: onConnection) == "0", "\(name) is not answered 0")
            check(selected() == name, "\(name) was asked for and \(selected() ?? "Database") is selected")
        }
        check(ask("today", onConnection: onConnection) == "-1", "an unknown name is not answered -1")
        check(selected() == "Teaching", "an unknown name changed the selection")
    }
    var error: NSError?
    check(interface.selectAlbum([:], error: &error) == nil && error?.code == 400, "a request without a name is not refused")
    if failed { exit(1) }
    print("PASS: SelectAlbum selects the album of the name asked for, and answers -1 for one the list does not have")
}
'''

with tempfile.TemporaryDirectory(prefix='horos-select-album-') as tmp:
    work = Path(tmp)
    (work / 'Doubles.swift').write_text(DOUBLES)
    (work / 'main.swift').write_text(MAIN)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(work / 'Doubles.swift'), str(work / 'main.swift'), '-o', str(work / 'driver')], check=True)
    run = subprocess.run([str(work / 'driver')], capture_output=True, text=True, timeout=120)
    sys.stdout.write(run.stdout)
    if run.returncode:
        sys.stderr.write(run.stderr[-3000:])
        sys.exit(1)
