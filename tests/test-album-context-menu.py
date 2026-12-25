#!/usr/bin/env python3
"""The albums' contextual menu edits and deletes the album clicked.

Edit Album read the selected row while Delete Album, beside it, read the
clicked one: a click with the right button selects nothing, so Edit Album did
nothing with the database selected and edited another album with one selected.

Compiled and run here, over stand-ins of the browser and of its table: the
commands of the menu (BrowserToolbar.menuWillOpen) for a click on an empty
place (row -1), on the database (0) and on an album (2) while row 1 is
selected, and the row each of the two commands hands on.
-albumTableDoublePressed:, which plugins may send, still edits the selected
album.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []


def read(name):
    return (root / 'Horos/Sources' / name).read_text(encoding='utf-8')


def cut(text, start):
    """The declaration or statement that starts with `start`, braces included."""
    if start not in text:
        sys.exit('FAIL: %r is gone' % start)
    at = text.index(start)
    index = text.index('{', at)
    depth = 0
    while True:
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        index += 1
        if depth == 0:
            return text[at:index]


toolbar = read('BrowserToolbar.swift')
albums = read('BrowserController+Albums.swift')
menu = cut(toolbar, '        if let albums = browser.horos_albumTable?.menu, menu === albums {')
edit = cut(toolbar, '    @objc func editClickedAlbum(')
delete = cut(albums, '    @objc(removeAlbum:)')
double = cut(albums, '    @objc(albumTableDoublePressed:)')

PROBE = r'''
import AppKit

final class Table: NSTableView {
    var clicked = -1, selected = 1
    override var clickedRow: Int { clicked }
    override var selectedRow: Int { selected }
}
struct Database { let isReadOnly: Bool; func isLocal() -> Bool { true } }
@MainActor final class Content {
    var calls: [String] = []
    func album(atRow row: Int) -> Int? { row > 0 ? row : nil }
    func remove(_ album: Int) { calls.append("delete \(album)") }
    func editAlbum(atRow row: Int?) { calls.append("edit \(row ?? -99)") }
}
@MainActor final class BrowserController: NSObject {
    let horos_albumTable: Table? = Table()
    var database: Database? = Database(isReadOnly: false)
    var horos_databaseIvar: Database? { database }
    let studyList = Content()
    @objc(addAlbum:) func addAlbum(_ sender: Any!) {}
    @objc(addSmartAlbum:) func addSmartAlbum(_ sender: Any!) {}
    @objc(saveAlbums:) func saveAlbums(_ sender: Any!) {}
    @objc(addAlbums:) func addAlbums(_ sender: Any!) {}
    @objc(defaultAlbums:) func defaultAlbums(_ sender: Any!) {}
@@DELETE@@
@@DOUBLE@@
}
@MainActor final class BrowserToolbar: NSObject {
    let browser: BrowserController
    init(browser: BrowserController) { self.browser = browser }
    func menuWillOpen(_ menu: NSMenu) {
@@MENU@@
    }
@@EDIT@@
}

@main struct Main {
    @MainActor static func main() {
        var failed = false
        func check(_ is: [String], _ expected: [String], _ what: String) {
            if `is` != expected { failed = true; print("\(what): \(`is`), expected \(expected)") }
        }
        let browser = BrowserController(), toolbar = BrowserToolbar(browser: browser)
        let table = browser.horos_albumTable!
        table.menu = NSMenu(title: "albums")
        func open(_ row: Int, readOnly: Bool = false) -> NSMenu {
            browser.database = Database(isReadOnly: readOnly)
            table.clicked = row
            let menu = table.menu!
            menu.removeAllItems()
            toolbar.menuWillOpen(menu)
            return menu
        }
        let others = ["Save Albums", "Import Albums", "-", "Create Default Albums"]
        func titles(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "-" : $0.title } }
        for row in [-1, 0] {
            check(titles(open(row)), ["Add Album", "Add Smart Album", "-"] + others, "the menu of row \(row)")
        }
        let menu = open(2)
        check(titles(menu), ["Edit Album", "-", "Add Album", "Add Smart Album", "-", "Delete Album", "-"] + others, "the menu of row 2")
        check(titles(open(2, readOnly: true)), others, "the menu of a read-only database")
        for title in ["Edit Album", "Delete Album"] {
            guard let item = open(2).item(withTitle: title), let action = item.action, let target = item.target as? NSObject,
                  target.responds(to: action) else { failed = true; print("\(title) reaches nothing"); continue }
            _ = target.perform(action, with: item)
        }
        browser.albumTableDoublePressed(nil)
        check(browser.studyList.calls, ["edit 2", "delete 2", "edit 1"], "the albums the commands act on")
        exit(failed ? 1 : 0)
    }
}
'''
for key, code in (('@@MENU@@', menu), ('@@EDIT@@', edit), ('@@DELETE@@', delete), ('@@DOUBLE@@', double)):
    PROBE = PROBE.replace(key, code)

# The row handed on is the one edited, never that of the database.
content = cut(read('StudyListContent.swift'), '    func editAlbum(atRow row: Int?) {')
if 'guard let row, row > 0,' not in content or 'album(atRow: row)' not in content or 'selectedRow' in content:
    failures.append('the album edited is not that of the row given')

with tempfile.TemporaryDirectory(prefix='horos-album-menu-') as folder:
    source, program = Path(folder) / 'probe.swift', Path(folder) / 'probe'
    source.write_text(PROBE, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '6', '-o', str(program), str(source)],
                           capture_output=True, text=True, timeout=300)
    if built.returncode:
        sys.exit('FAIL: the menu does not compile over its stand-ins:\n' + built.stderr[-3000:])
    ran = subprocess.run([str(program)], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        failures.append('the menu acts on another album:\n' + (ran.stdout + ran.stderr)[-3000:])

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print("ok: Edit Album and Delete Album act on the album clicked, and are not offered elsewhere")
