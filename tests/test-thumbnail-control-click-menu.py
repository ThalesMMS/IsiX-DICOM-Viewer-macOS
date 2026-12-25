#!/usr/bin/env python3
"""A Control-click on a thumbnail of the database selects it before its menu opens.

The commands of the thumbnails' menu act on the selected thumbnails. The right
button selected the thumbnail clicked and gave the thumbnails the focus before
the menu opened. AppKit asks for the menu of a Control-click with the press of
the left button and sends no right button event, so it opened the menu of the
thumbnail clicked with another one selected and the study list focused: Delete
then deleted the whole study, or the series selected before.

Shift extends the selection to the thumbnail clicked. With none selected, as
after a click on an empty place, it read the first of an empty list and
raised: it selects the thumbnail clicked. With one selected, it left the
thumbnail clicked alone in the selection.

Command adds the thumbnail clicked to the selection, by a click that opens the
menu or by a drag. It was added without its highlight: Delete and the exports
acted on a thumbnail that did not look selected. On a thumbnail already
selected, Command leaves the selection as it is.

The production selection and menu of BrowserMatrix (BrowserMatrix.swift) run
here in a matrix of three thumbnails and an empty place whose menus have no item, so that nothing
is shown. A window off every screen hands it the clicks, and what is
selected and focused is read when AppKit asks a thumbnail for its menu.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/BrowserMatrix.swift').read_text(encoding='utf-8')


def member(start):
    begin = source.index(start)
    return source[begin:source.index('\n    }\n', begin) + 7]


members = '\n'.join(member(start) for start in (
    '    public override func selectedCell() -> NSCell?', '    public override var selectedCells: [NSCell]',
    '    @objc(selectCellEvent:)', '    private func prepareMenu(for event: NSEvent)',
    '    public override func rightMouseDown(with theEvent: NSEvent)', '    public override func menu(for event: NSEvent) -> NSMenu?'))

code = r'''
import AppKit

@MainActor final class Browser {
    var pressed = 0
    func matrixPressed(_ sender: Any?) {
        pressed += 1
        (sender as? NSView)?.window?.makeFirstResponder(sender as? NSView)
    }
}
@MainActor struct BrowserWindow { let browser: Browser }

final class BrowserMatrix: NSMatrix {
    var browserWindow: BrowserWindow?
''' + members + r'''
}

/// What was selected and focused when AppKit asked for the menu of a thumbnail.
@MainActor var asked: [String] = []

final class Thumbnail: NSButtonCell {
    override func menu(for event: NSEvent, in cellFrame: NSRect, of view: NSView) -> NSMenu? {
        let matrix = view as! BrowserMatrix
        asked.append("menu of \(tag), selected \(matrix.selectedCells.map(\.tag).sorted()), focus \(view.window?.firstResponder === matrix), pressed \(matrix.browserWindow!.browser.pressed)")
        return menu
    }
}

final class List: NSView { override var acceptsFirstResponder: Bool { true } }

@MainActor func run() -> Bool {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
    // Only a window that is ordered in dispatches its events: it lies far off every screen.
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFrontRegardless()
    let list = List(frame: NSRect(x: 0, y: 150, width: 400, height: 50))
    let matrix = BrowserMatrix(frame: NSRect(x: 0, y: 0, width: 400, height: 100), mode: .listModeMatrix, prototype: Thumbnail(), numberOfRows: 1, numberOfColumns: 4)
    matrix.cellSize = NSSize(width: 100, height: 100)
    matrix.intercellSpacing = .zero
    for (tag, cell) in matrix.cells.enumerated() {
        cell.tag = tag
        cell.menu = NSMenu()
    }
    (matrix.cells[3] as! NSButtonCell).isTransparent = true
    window.contentView!.addSubview(list)
    window.contentView!.addSubview(matrix)

    func click(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, on column: Int, selected: Int?, focus: NSView) -> [String] {
        matrix.browserWindow = BrowserWindow(browser: Browser())
        // Without one, the selection the click before left.
        if let selected { matrix.selectCell(atRow: 0, column: selected) }
        window.makeFirstResponder(focus)
        asked = []
        let point = matrix.convert(NSPoint(x: 100 * column + 50, y: 50), to: nil)
        window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        return Array(Set(asked))
    }

    var ok = true
    func check(_ what: String, _ got: [String], _ expected: String) { check(what, got, [expected]) }
    func check(_ what: String, _ got: [String], _ expected: [String]) {
        if got != expected { print("FAIL: \(what): \(got), not \(expected)"); ok = false }
    }
    let right = click(.rightMouseDown, [], on: 2, selected: 0, focus: list)
    check("right button, list focused", right, "menu of 2, selected [2], focus true, pressed 1")
    check("Control-click, list focused", click(.leftMouseDown, .control, on: 2, selected: 0, focus: list), "menu of 2, selected [2], focus true, pressed 1")
    check("Control-click, thumbnails focused", click(.leftMouseDown, .control, on: 1, selected: 0, focus: matrix), "menu of 1, selected [1], focus true, pressed 1")
    let empty = 3
    check("Shift and right button, an empty place clicked before", click(.rightMouseDown, .shift, on: 1, selected: empty, focus: matrix), "menu of 1, selected [1], focus true, pressed 1")
    check("Shift and Control-click, an empty place clicked before", click(.leftMouseDown, [.shift, .control], on: 2, selected: empty, focus: matrix), "menu of 2, selected [2], focus true, pressed 1")
    check("Shift and right button, a thumbnail before selected", click(.rightMouseDown, .shift, on: 2, selected: 0, focus: matrix), "menu of 2, selected [0, 1, 2], focus true, pressed 1")
    check("the thumbnails highlighted", matrix.cells.map { String($0.isHighlighted) }, ["true", "true", "true", "false"])
    check("Shift and right button, a thumbnail after selected", click(.rightMouseDown, .shift, on: 0, selected: 1, focus: matrix), "menu of 0, selected [0, 1], focus true, pressed 1")

    func highlighted() -> [String] { matrix.cells.map { String($0.isHighlighted) } }
    check("Command and right button, another thumbnail selected", click(.rightMouseDown, .command, on: 2, selected: 0, focus: matrix), "menu of 2, selected [0, 2], focus true, pressed 1")
    check("the thumbnail added by Command and the one before highlighted", highlighted(), ["true", "false", "true", "false"])
    for column in [2, 0] {
        check("Command and right button, thumbnail \(column) of two selected", click(.rightMouseDown, .command, on: column, selected: nil, focus: matrix), "menu of \(column), selected [0, 2], focus true, pressed 1")
        check("the two thumbnails selected still highlighted", highlighted(), ["true", "false", "true", "false"])
    }
    check("Command and Control-click, another thumbnail selected", click(.leftMouseDown, [.command, .control], on: 0, selected: 1, focus: matrix), "menu of 0, selected [0, 1], focus true, pressed 1")
    check("the thumbnails of a Command and Control-click highlighted", highlighted(), ["true", "true", "false", "false"])
    // A drag begun with Command selects through the same method, without a menu.
    matrix.selectCell(atRow: 0, column: 2)
    matrix.selectCellEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: matrix.convert(NSPoint(x: 150, y: 50), to: nil), modifierFlags: .command, timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    check("a drag begun with Command", matrix.selectedCells.map { String($0.tag) }.sorted(), ["1", "2"])
    check("the thumbnails of a drag begun with Command highlighted", highlighted(), ["false", "true", "true", "false"])
    return ok
}

@main struct Main {
    @MainActor static func main() {
        _ = NSApplication.shared
        exit(run() ? 0 : 1)
    }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-thumbnail-menu-') as folder:
    folder = Path(folder)
    (folder / 'probe.swift').write_text(code, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', str(folder / 'probe.swift'), '-o', str(folder / 'probe')], check=True, timeout=300)
    ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
if ran.returncode:
    print(ran.stdout + ran.stderr)
    sys.exit(1)
print('PASS: a Control-click selects the thumbnail clicked and focuses the thumbnails before its menu opens, as the right button does; with Shift it extends the selection, when there is one, and with Command it adds the thumbnail, highlighted')
