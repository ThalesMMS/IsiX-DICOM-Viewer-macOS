#!/usr/bin/env python3
"""The Database pane chooses which local databases the automatic cleanup applies to.

The rules delete studies of the default database only, and of the local databases
checked in a menu of the pane. The menu is filled from the list of local databases,
the one the Sources list shows, and checking a database is kept in its entry there.
This runs the pane's own code over a pull-down button: the menu offers each database
of the list but the default one, unchecked until the user checks it, its title names
those checked, one that joined the list appears when the menu opens, and a choice
changes the entry of that database and nothing else. AutoCleanupScope, asked with
the same preferences, must agree: it decides what the cleanup deletes.

Every copy of the nib must have the button on its outlet, as a pull-down menu: the
first item of its menu is the title and is never one of the choices.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import harness_defaults  # noqa: E402  the harness's preferences stay in its own process
import isix_modules  # noqa: E402
import pane_titles  # noqa: E402
import private_tmpdir  # noqa: F401,E402
import process_graph_stand_in  # noqa: E402

for language, nib in pane_titles.variants('OSIDatabasePreferencePanePref.xib').items():
    text = nib.read_text(encoding='utf-8')
    button = re.search(r'<outlet property="cleanupScope" destination="([^"]+)"', text)
    if button is None or not re.search(r'<popUpButton [^>]*id="%s">.*?<popUpButtonCell [^>]*pullsDown="YES"' % re.escape(button.group(1)), text, re.S):
        raise SystemExit(f'FAIL: the pane has no menu of the databases to clean in {language}')

pane = (root / 'Preference Panes/OSIDatabasePreferencePane/OSIDatabasePreferencePanePref.swift').read_text(encoding='utf-8')
service = (root / 'Horos/Sources/DatabaseCleanupService.swift').read_text(encoding='utf-8')
menu = pane[pane.index('    /// Fills the menu of the databases the automatic cleanup'):pane.index('    @IBAction public func setSeriesOrder(')]
delegate = pane[pane.index('extension OSIDatabasePreferencePanePref: NSMenuDelegate'):]
scope = service[service.index('extension AutoCleanupScope {'):service.index('extension CleanupPreview {')]

main = harness_defaults.SWIFT + r'''
import AppKit
import IsiXDatabase
import IsiXPreferences
import IsiXStorage

@MainActor final class OSIDatabasePreferencePanePref: NSObject {
    let cleanupScope: NSPopUpButton? = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 22), pullsDown: true)
    override init() {
        super.init()
        cleanupScope?.menu?.delegate = self
        showCleanupScope()
    }
''' + menu + '}\n' + delegate + scope + r'''
@MainActor func check(_ condition: Bool, _ what: String) {
    if !condition { print("FAIL: " + what); exit(1) }
}
let folder = CommandLine.arguments[1]
let defaults = UserDefaults.standard
let archive: [String: Any] = ["Path": folder + "/Archive", "Description": "Archive DB", "FederatedSearch": true]
let backup: [String: Any] = ["Path": folder + "/Backup/"]
defaults.set(1, forKey: "DEFAULT_DATABASELOCATION")
defaults.set(folder + "/Default", forKey: "DEFAULT_DATABASELOCATIONURL")
defaults.removeObject(forKey: "localDatabasePaths")

let pane = OSIDatabasePreferencePanePref()
let button = pane.cleanupScope!
@MainActor func open() { button.menu!.delegate!.menuNeedsUpdate!(button.menu!) }
@MainActor func choices() -> [String] { button.menu!.update(); return button.itemArray.dropFirst().map { ($0.state == .on ? "+" : "-") + $0.title } }
@MainActor func choose(_ title: String) {
    let item = button.itemArray.dropFirst().first { $0.title == title }!
    _ = NSApplication.shared.sendAction(item.action!, to: item.target, from: item)
}
@MainActor func stored() -> NSArray { (defaults.array(forKey: "localDatabasePaths") ?? []) as NSArray }
@MainActor func cleaned(_ name: String) -> Bool { AutoCleanupScope(preferences: defaults).includes(((folder as NSString).resolvingSymlinksAndAliases() ?? "") + "/\(name)/IsiX Data") }

check(button.title == "No other database" && button.itemArray.dropFirst().allSatisfy { !$0.isEnabled }, "with no other database there is nothing to choose")
check(cleaned("Default") && !cleaned("Archive"), "the default database is cleaned, and only it")

defaults.set([["Path": folder + "/Default", "Description": "Documents DB"], archive, backup] as [[String: Any]], forKey: "localDatabasePaths")
open()
check(choices() == ["-Archive DB", "-Backup"] && button.itemArray.allSatisfy(\.isEnabled), "the menu offers the databases of the list but the default one, unchecked: \(choices())")
check(button.title == "No other database" && button.itemArray[1].toolTip == folder + "/Archive", "the title says that none is chosen")

choose("Archive DB")
check(choices() == ["+Archive DB", "-Backup"] && button.title == "Archive DB", "the database chosen is checked, and in the title")
var expected = archive
expected["AutomaticCleanup"] = true
check(stored() == [["Path": folder + "/Default", "Description": "Documents DB"], expected, backup] as NSArray, "only its entry changes: \(stored())")
check(cleaned("Default") && cleaned("Archive") && !cleaned("Backup"), "the cleanup applies to it too")

choose("Backup")
check(button.title == "Archive DB, Backup" && cleaned("Backup"), "the title names both")
choose("Archive DB")
check(choices() == ["-Archive DB", "+Backup"] && !cleaned("Archive") && cleaned("Backup"), "and it is no longer cleaned once unchecked")
print("ok: the pane offers the other local databases, and the cleanup applies to those checked")
exit(0)
'''

with tempfile.TemporaryDirectory(prefix='horos-cleanup-scope-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(main, encoding='utf-8')
    data = folder / 'data'
    data.mkdir()
    modules = folder / 'modules'
    flags = isix_modules.module_flags('IsiXDatabase', modules) + isix_modules.module_flags('IsiXStorage', modules)
    # Whole: the linker leaves out a category of a class it knows, as of NSString.
    flags += ['-Xlinker', '-force_load', '-Xlinker', str(modules / 'libIsiXStorage.a')]
    sources = ['DatabaseLocation.swift', 'DatabaseLocation+Default.swift', 'StorageLocations+Channel.swift', 'FederatedSearch.swift']
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', *flags, str(process_graph_stand_in.source(folder)),
                            *(str(root / 'Horos/Sources' / name) for name in sources), str(folder / 'main.swift'), '-o', str(folder / 'check')],
                           capture_output=True, text=True)
    if built.returncode:
        raise SystemExit(built.stderr)
    subprocess.run([str(folder / 'check'), str(data)], check=True, timeout=60)
