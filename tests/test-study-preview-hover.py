#!/usr/bin/env python3
"""Control-hover previews local studies and series without reserving a button in the name cell."""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import tempfile

import sources

outline = sources.source_text('MyOutlineView')
assert 'systemSymbolName: "eye"' not in outline and 'previewRect(' not in outline
if 'override func mouseDown(' in outline:
    mouse_down = outline.split('override func mouseDown(', 1)[1].split('\n    }', 1)[0]
    assert 'StudyPreview.present(' not in mouse_down
start = outline.index('    // MARK: Control-hover')
hover = outline[start:outline.index('    public override func reloadData()', start)]
key = outline.index('    public override func keyDown(')
hover += outline[key:outline.index('\n    }\n', key) + 7]
# Run the dwell timer offscreen with the pointer and modifier state of the
# test, independent of the person using the machine while the test runs.
hover = (hover.replace('window.mouseLocationOutsideOfEventStream', 'self.pointer')
          .replace('NSEvent.pressedMouseButtons', 'buttons')
          .replace('NSEvent.modifierFlags', 'flagsHeld')
          .replace('window.isMainWindow || window.isKeyWindow', 'active')
          .replace('window.isVisible, NSApp.isActive', 'active')
          .replace('NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)', 'frontWindow'))
code = r'''
import AppKit
final class DicomStudy: NSObject {}
final class DicomSeries: NSObject {}
enum StudyStates { static func applyShortcut(_ event: NSEvent, in window: NSWindowController?) -> Bool { false } }
@MainActor final class Database { var local = true; func isLocal() -> Bool { local } }
@MainActor final class Window { let database: Database? = Database(); let browser = 0 }
@MainActor enum StudyPreview {
    static var presented: [Int] = []
    static func present(in list: NSOutlineView, at row: Int, browser: Int, hover: NSPoint? = nil) { presented.append(row) }
    static func dismiss(in list: NSOutlineView) {}
    static func leaveRow(in list: NSOutlineView) {}
    static func isShowing(in list: NSOutlineView, at row: Int) -> Bool { false }
}
@MainActor final class List: NSOutlineView {
    var browserWindow: Window? = Window()
    var pointer = NSPoint.zero, buttons = 0, flagsHeld: NSEvent.ModifierFlags = [], active = true
    var frontWindow = 0
    func hover(_ row: Int, _ flags: NSEvent.ModifierFlags) {
        pointer = convert(NSPoint(x: 255, y: rect(ofRow: row).midY), to: nil)
        flagsHeld = flags
        previewHover(flags)
    }
HOVER
}
@MainActor final class Source: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let studies = (0..<3).map { _ in DicomStudy() }, series = DicomSeries()
    func outlineView(_ v: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? 3 : 1 }
    func outlineView(_ v: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { item == nil ? studies[index] : series }
    func outlineView(_ v: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as AnyObject) === studies[0] }
    func outlineView(_ v: NSOutlineView, objectValueFor column: NSTableColumn?, byItem item: Any?) -> Any? { "" }
}
MainActor.assumeIsolated {
    _ = NSApplication.shared
    let list = List(frame: NSRect(x: 0, y: 0, width: 900, height: 200)), source = Source()
    for (name, width) in [("name", 180), ("comment", 300), ("comment4", 400)] as [(String, CGFloat)] {
        let column = NSTableColumn(identifier: .init(name))
        column.dataCell = NSTextFieldCell(textCell: "")
        column.width = width
        list.addTableColumn(column)
        if name == "name" { list.outlineTableColumn = column }
    }
    list.dataSource = source
    list.delegate = source
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 160))
    scroll.hasHorizontalScroller = true
    scroll.documentView = list
    let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = scroll
    list.reloadData()
    list.expandItem(source.studies[0])
    precondition(list.numberOfRows == 4)

    list.selectRowIndexes([0], byExtendingSelection: false)
    let edge = list.rect(ofColumn: 0).maxX - 10
    for row in [2, 1] {
        let y = list.rect(ofRow: row).midY
        precondition(list.frameOfCell(atColumn: 0, row: row).maxX >= edge, "space reserved for the old button")
        for x in [edge, 255] {
            let point = NSPoint(x: x, y: y)
            precondition(list.previewRow(at: point, flags: .control) == row)
            for flags: NSEvent.ModifierFlags in [[], .option, .shift, .command, [.control, .option], [.control, .shift], [.command, .control]] {
                precondition(list.previewRow(at: point, flags: flags) == nil)
            }
        }
    }
    precondition(StudyPreview.presented.isEmpty && list.selectedRow == 0)
    list.selectRowIndexes([1], byExtendingSelection: false)
    list.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: " ",
                                       charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!)
    precondition(StudyPreview.presented == [1] && list.selectedRow == 1)
    list.frontWindow = window.windowNumber
    list.hover(0, .control)
    list.hover(1, .control)
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    precondition(StudyPreview.presented == [1, 1], "hover displayed a row crossed in transit or missed the series")
    list.hover(0, .control)
    list.hover(0, [])
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    precondition(StudyPreview.presented.count == 2, "a released modifier still opened a preview")
    list.hover(2, .control)
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    precondition(StudyPreview.presented == [1, 1, 2] && list.selectedRow == 1)
    list.browserWindow?.database?.local = false
    precondition(list.previewRow(at: NSPoint(x: 255, y: list.rect(ofRow: 1).midY), flags: .control) == nil)
    print("PASS: Control-hover and Option-Space preview local study and series rows without changing selection")
}
'''.replace('HOVER', hover)
with tempfile.TemporaryDirectory(prefix='horos-study-preview-hover-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(code)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(work / 'main.swift'), '-o', str(work / 'test')], check=True)
    subprocess.run([str(work / 'test')], check=True, timeout=60)
