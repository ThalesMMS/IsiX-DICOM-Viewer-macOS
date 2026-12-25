#!/usr/bin/env python3
"""The items of a database toolbar saved by an earlier version.

The time interval and the modality were items of their own and are one item
now. AppKit drops from a saved toolbar what its delegate no longer makes, so
the saved items are updated first: the filters stay where the first of the two
was, whichever the toolbar had, and a toolbar without them stays without.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import tempfile

import harness_defaults  # the harness's preferences stay in its own process
import sources

source = sources.source_text('DatabaseToolbarConfiguration')
configuration = source[source.index('/// The items of a database toolbar saved before'):]
toolbar = sources.source_text('BrowserToolbar')
install = toolbar[toolbar.index('    func install()'):]
assert install.index('DatabaseToolbarConfiguration.update(') < install.index('NSToolbar(identifier:'), \
    'FAIL: the toolbar reads its saved items before they are updated'
for old in ('"TimeInterval"', '"ModalityFilter"'):
    assert old not in toolbar, f'FAIL: the toolbar still makes the item {old}'

code = harness_defaults.SWIFT + 'import AppKit\n' + configuration + r'''
typealias C = DatabaseToolbarConfiguration
func check(_ found: [String], _ wanted: [String], line: Int = #line) { precondition(found == wanted, "line \(line): \(found), not \(wanted)") }
let old = ["Import", "TimeInterval", "ModalityFilter", "Search"]
check(C.updated(old), ["Import", "DatabaseFilters", "Search"])
check(C.updated(["ModalityFilter", "Import", "TimeInterval"]), ["DatabaseFilters", "Import"])
check(C.updated(["Import", "ModalityFilter", "Search"]), ["Import", "DatabaseFilters", "Search"])
check(C.updated(["Import"]), ["Import"])
check(C.updated([]), [])
let present = ["Import", "DatabaseFilters", "Search"]
check(C.updated(present), present)

// AppKit writes the configuration past the harness's own preferences, to the file every harness shares: the toolbar
// has a name of this run, and what was written is taken out at the end.
let probe = "Probe-\(UUID().uuidString)"
let defaults = UserDefaults.standard, key = "NSToolbar Configuration \(probe)"
C.update(toolbar: probe, defaults: present, in: defaults)
precondition(defaults.object(forKey: key) == nil, "a toolbar never saved was given items")
defaults.set(["TB Item Identifiers": old, "TB Default Item Identifiers": old, "TB Display Mode": 1], forKey: key)

// The toolbar AppKit makes of it, and what it keeps when an item is taken off.
@MainActor final class Bar: NSObject, NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { present.map { .init($0) } }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { present.map { .init($0) } }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        present.contains(id.rawValue) ? NSToolbarItem(itemIdentifier: id) : nil
    }
}
@MainActor func open(removing removed: String? = nil) -> [String] {
    C.update(toolbar: probe, defaults: present, in: defaults)
    let bar = Bar(), toolbar = NSToolbar(identifier: probe)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    toolbar.allowsUserCustomization = true
    toolbar.autosavesConfiguration = true
    toolbar.delegate = bar
    window.toolbar = toolbar
    if let removed, let index = toolbar.items.firstIndex(where: { $0.itemIdentifier.rawValue == removed }) { toolbar.removeItem(at: index) }
    let items = toolbar.items.map(\.itemIdentifier.rawValue)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    return items
}
MainActor.assumeIsolated {
    _ = NSApplication.shared
    check(open(), present)
    precondition(defaults.dictionary(forKey: key)?["TB Display Mode"] as? Int == 1, "the rest of the configuration was lost")
    let without = ["Import", "Search"]
    check(open(removing: "DatabaseFilters"), without)
    var kept = defaults.dictionary(forKey: key) ?? [:]
    kept["TB Item Identifiers"] = without
    defaults.set(kept, forKey: key)
    check(open(), without)
}
defaults.removeObject(forKey: key)
CFPreferencesSetAppValue(key as CFString, nil, kCFPreferencesCurrentApplication)
CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
print("PASS: saved toolbars get the filters in one item, and stay without them once they are taken off")
'''
with tempfile.TemporaryDirectory(prefix='horos-toolbar-configuration-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(code)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(work / 'main.swift'), '-o', str(work / 'test')], check=True)
    subprocess.run([str(work / 'test')], check=True)
