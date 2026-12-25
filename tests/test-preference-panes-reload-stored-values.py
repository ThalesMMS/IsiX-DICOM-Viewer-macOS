#!/usr/bin/env python3
"""The panes show the preferences as they are now and store only what was changed in them.

A pane is made once for the whole run of the application. Routing, Annotation
Layout, Database, Hot Keys and PET read their preferences as they were made and
wrote them all back whenever they were left, so the settings loaded from a file,
synchronized from an address or reset meanwhile were shown as they had been and
then undone. The routes were stored only when the pane was left, so one that was
turned off went on sending while the window stayed open.

The five panes are compiled as they are, over stand-ins for the browser, the
databases and the alerts, with their controls made here in place of the nibs.
The preferences are changed from outside between two visits, and during one:
- the pane shows the new values when it is shown again;
- opening and leaving it writes nothing;
- a change made in it is stored alone, beside what came from outside;
- a route turned off, deleted or confirmed is stored at once, and a new one
  that is cancelled never is, nor one whose filter cannot be applied;
- a new route goes to the first node of Locations that has a name, and without
  one the pane says whether there is no node or only no name;
- the Database pane says when the location chosen is not that of the open database;
- the menus of the PET pane have the tables made after it was first opened.

    python3 tests/test-preference-panes-reload-stored-values.py [revision]

A revision reads the panes from it, the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import private_tmpdir  # noqa: F401,E402
import harness_defaults  # noqa: E402  the harness's preferences stay in its own process
import isix_modules  # noqa: E402
import process_graph_stand_in  # noqa: E402

revision = sys.argv[1] if len(sys.argv) > 1 else None
PANES = 'Preference Panes'
ANNOTATIONS = f'{PANES}/OSICustomImageAnnotations'


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'])
    return (root / path).read_bytes()


# The C functions of OSICustomImageAnnotations+CAPI.m, without the alert panels.
C_DOUBLES = r'''
#import <Cocoa/Cocoa.h>
NSComparisonResult compareViewTags(id a, id b, void *context) { return NSOrderedSame; }
NSInteger CIARunAlertPanel(NSString *t, NSString *m, NSString *d, NSString *a, NSString *o) { return 1; }
NSInteger CIARunInformationalAlertPanel(NSString *t, NSString *m, NSString *d, NSString *a, NSString *o) { return 1; }
'''

DOUBLES = r'''
import AppKit
import CoreData
import IsiXDatabase
import IsiXPreferences

extension OSICustomImageAnnotations { @objc func isUnlocked() -> Bool { true } }
extension NSWindow { func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse) {} }

@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1, alternateResponse = 0
    static var said: [String] = []
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { said.append(message); return 1 }
    static func runInformational(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { said.append(message); return 1 }
}

// What the Database pane asks of the application.
@MainActor final class PreferencesWindowController: NSWindowController {
    @objc func prepareDICOMFieldsArrays() -> NSArray { [CIADICOMField(group: 0x0010, element: 0x0010, name: "PatientsName")] }
    func reopenDatabase() {}
    func reopenApplication(droppingArgumentsFor stale: Set<String>) {}
}
@MainActor final class BrowserController {
    static func currentBrowser() -> BrowserController? { nil }
    static func compressionString(_ syntax: String) -> String? { nil }
    var window: NSWindow?, horos_databaseOutline: NSView?
    func setTableViewRowHeight() {}
    func refreshMatrix(_ sender: Any?) {}
    func refreshDatabase(_ sender: Any?) {}
    func regenerateAutoComments(_ studies: [Any]?) {}
}
enum PluginManager { static func reportPlugins() -> NSDictionary? { nil } }
enum SandboxFileAccess { static func remember(_ url: URL) -> Bool { true } }
enum ForeignDatabaseChoice { static func confirmedPath(forChosenPath path: String) -> String? { path } }
enum DatabaseFirstUse { static func canKeepDatabase(inFolder folder: String) -> Bool { true } }
enum DatabaseLocation {
    static func isOwnDataDirectoryName(_ name: String) -> Bool { false }
    static func path(of location: DatabaseLocationSetting) -> String? { (location.mode == 1 ? location.folder ?? "" : "/Documents") + "/IsiX Data" }
}
enum ApplicationPreferencesSetup { static func endDocumentsStandIn() {} }
@MainActor final class WaitRendering {
    init?(_ text: String) {}
    func showWindow(_ sender: Any?) {}
    func start() {}
    func end() {}
    func close() {}
}
enum DatabaseRoutingCatalog { static func problem(ofFilter filter: String, in database: DicomDatabase?) -> String? { filter == "BAD" ? "not a filter" : nil } }
@MainActor final class DicomDatabase {
    static func activeLocal() -> DicomDatabase? { nil }
    static func `default`() -> DicomDatabase? { DicomDatabase() }
    let baseDirPath: String! = "/Documents/IsiX Data"
}
@MainActor enum DatabaseStartupRepairs {
    static var recomputed = 0
    static func followPatientUIDFields() { recomputed += 1 }
}
extension AutoCleanupScope {
    init(preferences: any PreferenceStore) { self.init(defaultDatabase: nil, sources: preferences[DatabasePreferences.localDatabaseSources]) { $0 } }
}
enum FederatedSearch { static func displayOrigin(name: String?, path: String?) -> String { name ?? path ?? "" } }
'''

MAIN = harness_defaults.SWIFT + r'''
import AppKit
import CoreData
import PreferencePanes

nonisolated(unsafe) var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failed = true }
}
let defaults = UserDefaults.standard
func stored(_ key: String) -> NSObject? { defaults.object(forKey: key) as? NSObject }

@MainActor func visit(_ pane: NSPreferencePane, _ change: () -> Void = {}) {
    pane.willSelect()
    pane.didSelect()
    change()
    _ = pane.shouldUnselect
    pane.willUnselect()
    pane.didUnselect()
}
@MainActor func popUp(_ tags: [Int]) -> NSPopUpButton {
    let menu = NSPopUpButton(frame: .zero, pullsDown: false)
    for tag in tags {
        menu.menu!.addItem(withTitle: "\(tag)", action: nil, keyEquivalent: "").tag = tag
    }
    return menu
}
@MainActor func matrix(_ type: NSButton.ButtonType, _ mode: NSMatrix.Mode, rows: Int) -> NSMatrix {
    let cell = NSButtonCell()
    cell.setButtonType(type)
    let made = NSMatrix(frame: .zero, mode: mode, prototype: cell, numberOfRows: rows, numberOfColumns: 1)
    for row in 0..<rows { made.cell(atRow: row, column: 0)!.tag = row }
    return made
}
@MainActor func checkbox() -> NSButton { NSButton(checkboxWithTitle: "", target: nil, action: nil) }

// The controls of the panes are made here: their nibs are not in the harness.
@MainActor func routing() {
    let key = "AUTOROUTINGDICTIONARY"
    func route(_ name: String, _ more: [String: Any] = [:]) -> [String: Any] {
        ["name": name, "server": "PACS", "filter": "", "version": 1].merging(more) { $1 }
    }
    func names() -> [String] { (defaults.array(forKey: key) ?? []).map { (($0 as! [String: Any])["name"] as! String) + (($0 as! [String: Any])["activated"] as? Bool == false ? " off" : "") } }

    defaults.set([["Description": "PACS", "Activated": true, "AETitle": "PACS", "Address": "host", "Port": "104"]], forKey: "SERVERS")
    defaults.set([route("A")], forKey: key)
    let table = NSTableView()
    let activated = NSTableColumn(identifier: .init("activated")), name = NSTableColumn(identifier: .init("name"))
    table.addTableColumn(activated)
    table.addTableColumn(name)
    let pane = OSIAutoroutingPreferencePanePref()
    pane.mainView = NSView()
    pane.routesTable = table
    (pane.newName, pane.newFilter, pane.newDescription) = (NSTextField(), NSTextField(), NSTextField())
    (pane.serverPopup, pane.previousPopup, pane.failurePopup) = (popUp([]), popUp([0, 1]), popUp([0, 20]))
    (pane.fromTimePicker, pane.toTimePicker) = (NSDatePicker(), NSDatePicker())
    table.dataSource = pane
    pane.mainViewDidLoad()
    func shown() -> [String] { (0..<pane.numberOfRows(in: table)).map { pane.tableView(table, objectValueFor: name, row: $0) as! String } }
    func turn(_ row: Int, _ on: Bool) { pane.tableView(table, setObjectValue: on, for: activated, row: row) }

    var before = stored(key)
    visit(pane) { check(shown() == ["A"], "Routing shows \(shown())") }
    check(stored(key) == before, "leaving Routing without a change wrote the routes")
    defaults.set([route("B"), route("C")], forKey: key)
    before = stored(key)
    visit(pane) { check(shown() == ["B", "C"], "Routing shows \(shown()) after other routes were loaded") }
    check(stored(key) == before, "leaving Routing undid the routes that were loaded")
    visit(pane) {
        turn(0, false)
        check(names() == ["B off", "C"], "a route turned off is not stored while the pane is open: \(names())")
        // Synchronized while the pane is open.
        defaults.set([route("D"), route("B"), route("C")], forKey: key)
        turn(1, false)
        check(names() == ["D", "B", "C off"], "the change was not made to the routes there are now: \(names())")
        table.selectRowIndexes([1], byExtendingSelection: false)
        pane.deleteSelectedRow(nil)
        check(names() == ["D", "C off"], "a deleted route is still stored: \(names())")

        let ok = NSButton(), cancel = NSButton()
        ok.tag = 1
        pane.newRoute(nil)
        check(names() == ["D", "C off"], "a new route is stored before it is confirmed")
        pane.endNewRoute(cancel)
        check(names() == ["D", "C off"] && shown() == ["D", "C"], "a cancelled route stays: \(names()), \(shown())")
        pane.newRoute(nil)
        pane.newName!.stringValue = "E"
        // A filter that cannot be applied: the sheet says why and keeps the text.
        let filter = pane.newFilter!.stringValue
        pane.newFilter!.stringValue = "BAD"
        HorosAlertPanel.said = []
        pane.endNewRoute(ok)
        check(names() == ["D", "C off"] && HorosAlertPanel.said.count == 1 && HorosAlertPanel.said[0].hasSuffix("not a filter")
              && pane.newFilter!.stringValue == "BAD", "a filter that cannot be applied is stored, or not told: \(names()), \(HorosAlertPanel.said)")
        pane.newFilter!.stringValue = filter
        pane.endNewRoute(ok)
        check(names() == ["D", "C off", "E"], "a confirmed route is not stored at once: \(names())")
        pane.newRoute(nil)
    }
    check(names() == ["D", "C off", "E"], "a route nobody confirmed is stored: \(names())")

    // The nodes of Locations, whose names may be empty.
    func node(_ name: String?) -> [String: Any] {
        ["Activated": true, "AETitle": "AE", "Address": "host", "Port": "104"].merging(name.map { ["Description": $0] } ?? [:]) { $1 }
    }
    func newRoute(to nodes: [[String: Any]]) -> (server: String?, said: String?) {
        defaults.set(nodes, forKey: "SERVERS")
        defaults.set([Any](), forKey: key)
        var said: [String] = []
        visit(pane) {
            HorosAlertPanel.said = []
            pane.newRoute(nil)
            said = HorosAlertPanel.said
            let ok = NSButton()
            ok.tag = 1
            if said.isEmpty { pane.endNewRoute(ok) }
        }
        return ((defaults.array(forKey: key)?.first as? [String: Any])?["server"] as? String, said.first)
    }
    let named = newRoute(to: [node(""), node(nil), node("NAMED"), node("OTHER")])
    check(named == ("NAMED", nil), "with unnamed nodes before a named one, a new route goes to \(named)")
    let unnamed = newRoute(to: [node(""), node(nil)])
    check(unnamed.server == nil && unnamed.said?.contains("have no name") == true, "with no named node, a new route says \(unnamed)")
    let none = newRoute(to: [])
    check(none.server == nil && none.said?.hasPrefix("No destination servers exist.") == true, "with no node, a new route says \(none)")
}

@MainActor func annotations() {
    let key = "CUSTOM_IMAGE_ANNOTATIONS"
    func layout(_ title: String) -> [String: Any] { ["sameAsDefault": "0", "LowerLeft": [["title": title, "content": ["Special_Zoom"]]]] }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    let controller = PreferencesWindowController(window: window)
    defer { withExtendedLifetime(controller) {} }
    let pane = OSICustomImageAnnotations()
    pane.mainView = window.contentView!
    pane.window = NSWindow()
    (pane.modalitiesPopUpButton, pane.DICOMFieldsPopUpButton) = (NSPopUpButton(), NSPopUpButton())
    (pane.databaseFieldsPopUpButton, pane.specialFieldsPopUpButton) = (NSPopUpButton(), NSPopUpButton())
    pane.sameAsDefaultButton = checkbox()
    pane.contentTokenField = NSTokenField()
    pane.layoutView = CIALayoutView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
    window.contentView!.addSubview(pane.layoutView)
    func shown() -> [String] { (pane.layoutView.placeHolderArray[0].annotationsArray() as! [CIAAnnotation]).map { $0.title } }
    func titles() -> [String: String] {
        (defaults.dictionary(forKey: key) ?? [:]).compactMapValues { ((($0 as? [String: Any])?["LowerLeft"] as? [[String: Any]])?.first?["title"] as? String) }
    }

    defaults.set(["Default": layout("one")], forKey: key)
    var before = stored(key)
    visit(pane) { check(shown() == ["one"], "Annotation Layout shows \(shown())") }
    check(stored(key) == before, "leaving Annotation Layout without a change wrote the layouts")
    defaults.set(["Default": layout("two"), "CT": layout("ct")], forKey: key)
    before = stored(key)
    visit(pane) {
        check(shown() == ["two"], "Annotation Layout shows \(shown()) after other layouts were loaded")
        // A modality without a layout, and back.
        pane.modalitiesPopUpButton.selectItem(withTitle: "MR")
        pane.switchModality(pane.modalitiesPopUpButton)
        pane.modalitiesPopUpButton.selectItem(at: 0)
        pane.switchModality(pane.modalitiesPopUpButton)
    }
    check(stored(key) == before, "leaving Annotation Layout undid the layouts that were loaded")
    visit(pane) {
        (pane.layoutView.placeHolderArray[0].annotationsArray()[0] as! CIAAnnotation).content.add("text")
        defaults.set(["Default": layout("two"), "CT": layout("other")], forKey: key)
    }
    let content = (((stored(key) as? NSDictionary)?.value(forKeyPath: "Default.LowerLeft") as? NSArray)?.firstObject as? NSDictionary)?["content"] as? [String]
    check(content == ["Special_Zoom", "text"] && titles() == ["Default": "two", "CT": "other"],
          "a changed layout is not stored alone: \(content ?? []), \(titles())")
    // A layout put in place of the current one, as Load and Reset Default do.
    visit(pane) {
        pane.layoutController().annotationsLayoutDictionary().setObject(layout("three"), forKey: "Default" as NSString)
        pane.switchModality(pane.modalitiesPopUpButton, save: false)
    }
    check(titles() == ["Default": "three", "CT": "other"], "a layout read from a file is not stored: \(titles())")
}

@MainActor func hotKeys() {
    let key = "HOTKEYS"
    defaults.set(["a": 0, "b": 1], forKey: key)
    let pane = OSIHotKeysPref(bundle: .main)
    pane.mainView = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
    func shown() -> [String] { pane.actions!.prefix(4).map { ($0 as! NSDictionary)["key"] as? String ?? "" } }
    visit(pane)
    check(stored(key) == ["a": 0, "b": 1] as NSDictionary, "leaving Hot Keys without a change wrote the keys")
    defaults.set(["z": 0, "b": 1], forKey: key)
    visit(pane) { check(shown() == ["z", "b", "", ""], "Hot Keys shows \(shown()) after other keys were loaded") }
    check(stored(key) == ["z": 0, "b": 1] as NSDictionary, "leaving Hot Keys undid the keys that were loaded")
    visit(pane) {
        // The key of the first action goes to the second.
        (pane.actions![0] as! NSMutableDictionary)["key"] = ""
        (pane.actions![1] as! NSMutableDictionary)["key"] = "z"
        defaults.set(["z": 0, "b": 1, "y": 2], forKey: key)
    }
    check(stored(key) == ["z": 1, "y": 2] as NSDictionary, "the changed keys are not stored alone: \(stored(key) ?? NSNull())")
}

@MainActor func pet() {
    let keys = ["PET Default CLUT", "PET Blending CLUT", "PET Default Opacity Table", "PETMinimumValue"]
    func values() -> [NSObject?] { keys.map(stored) }
    func set(_ values: [Any]) { for (key, value) in zip(keys, values) { defaults.set(value, forKey: key) } }
    defaults.set(["Hot": [String: Any](), "PET": [String: Any]()], forKey: "CLUT")
    defaults.set(["Smooth Table": [Any]()], forKey: "OPACITY")
    set(["PET", "Hot", "Linear Table", 0])
    let pane = OSIPETPreferencePane()
    pane.mainView = NSView()
    (pane.DefaultCLUTMenu, pane.CLUTBlendingMenu, pane.OpacityTableMenu) = (popUp([]), popUp([]), popUp([]))
    pane.minimumValueText = NSTextField()
    pane.mainViewDidLoad()
    visit(pane)
    defaults.set(["Hot": [String: Any](), "PET": [String: Any](), "New": [String: Any]()], forKey: "CLUT")
    defaults.set(["Smooth Table": [Any](), "Steep Table": [Any]()], forKey: "OPACITY")
    set(["New", "PET", "Steep Table", 5])
    var before = values()
    visit(pane) {
        check(pane.DefaultCLUTMenu!.itemTitles == ["Hot", "New", "PET"] && pane.OpacityTableMenu!.itemTitles == ["Linear Table", "Smooth Table", "Steep Table"],
              "the PET menus lack the new tables: \(pane.DefaultCLUTMenu!.itemTitles), \(pane.OpacityTableMenu!.itemTitles)")
        let shown = [pane.DefaultCLUTMenu!.title, pane.CLUTBlendingMenu!.title, pane.OpacityTableMenu!.title, pane.minimumValueText!.stringValue]
        check(shown == ["New", "PET", "Steep Table", "5"], "the PET pane shows \(shown)")
    }
    check(values() == before, "leaving the PET pane undid the values that were loaded: \(values())")
    set(["New", "PET", "Steep Table", 5])
    visit(pane) {
        pane.CLUTBlendingMenu!.selectItem(withTitle: "Hot")
        defaults.set(7, forKey: "PETMinimumValue")
    }
    before = ["New" as NSString, "Hot" as NSString, "Steep Table" as NSString, 7 as NSNumber]
    check(values() == before, "the changed value is not stored alone: \(values())")
}

@MainActor func database() {
    let flags = ["AUTOCLEANINGDATE", "AUTOCLEANINGDELETEORIGINAL", "AUTOCLEANINGDATEPRODUCED", "AUTOCLEANINGDATEOPENED", "AUTOCLEANINGCOMMENTS"]
    let others = ["AUTOCLEANINGDONTCONTAIN", "AUTOCLEANINGCOMMENTSTEXT", "AUTOCLEANINGDATEPRODUCEDDAYS", "AUTOCLEANINGDATEOPENEDDAYS"]
    let fields = ["UsePatientIDForUID", "UsePatientBirthDateForUID", "UsePatientNameForUID"]
    let keys = flags + others + fields + ["commentFieldForAutoFill"]
    func set(_ values: [Any]) { for (key, value) in zip(keys, values) { defaults.set(value, forKey: key) } }
    func values() -> [NSObject?] { keys.map(stored) }
    set([false, false, true, false, false, 0, "", "90", "90", true, true, true, "comment"])
    let pane = OSIDatabasePreferencePanePref(bundle: .main)
    pane.mainView = NSView()
    (pane.older, pane.deleteOriginal, pane.olderType) = (checkbox(), checkbox(), matrix(.switch, .highlightModeMatrix, rows: 3))
    (pane.commentsDeleteMatrix, pane.commentsDeleteText) = (matrix(.radio, .radioModeMatrix, rows: 2), NSTextField())
    (pane.olderThanProduced, pane.olderThanOpened) = (popUp([7, 31, 90, 365]), popUp([7, 31, 90, 365]))
    let box = NSView(frame: NSRect(x: 0, y: 0, width: 854, height: 177))
    pane.locationMatrix = matrix(.radio, .radioModeMatrix, rows: 2)
    pane.locationMatrix!.frame = NSRect(x: 276, y: 135, width: 125, height: 38)
    box.addSubview(pane.locationMatrix!)
    func pending() -> [String] { box.subviews.compactMap { ($0 as? NSTextField)?.stringValue } }
    func shown() -> [Int] {
        [pane.older!.state.rawValue, pane.deleteOriginal!.state.rawValue] + (0..<3).map { pane.olderType!.cell(withTag: $0)!.state.rawValue }
            + [pane.commentsDeleteMatrix!.selectedCell()!.tag, pane.olderThanProduced!.selectedItem?.tag ?? -1, pane.olderThanOpened!.selectedItem?.tag ?? -1]
    }
    var before = values()
    visit(pane) { check(shown() == [0, 0, 1, 0, 0, 0, 90, 90], "the Database pane shows \(shown())") }
    check(values() == before, "leaving the Database pane without a change wrote preferences")

    // A default database that is not the one open waits for the next opening, which the pane says while it does.
    check(pending().isEmpty, "the location of the open database is said to wait: \(pending())")
    (defaults.set(1, forKey: "DEFAULT_DATABASELOCATION"), defaults.set("/Volumes/Data", forKey: "DEFAULT_DATABASELOCATIONURL"))
    for _ in 0..<2 {
        visit(pane)
        check(pending().count == 1 && pending()[0].contains("the next time"), "another location is shown as in use: \(pending())")
    }
    if let label = box.subviews.last, let text = label as? NSTextField {
        check(text.fittingSize.width <= label.frame.width && box.bounds.contains(label.frame) && !label.frame.intersects(NSRect(x: 405, y: 129, width: 435, height: 28)),
              "the line does not fit over the button and the path: \(label.frame)")
    }
    defaults.set(0, forKey: "DEFAULT_DATABASELOCATION")
    visit(pane)
    check(pending().isEmpty, "back to the open database, its location still waits: \(pending())")

    // 45 days are in no menu.
    set([true, true, true, true, true, 1, "keep", "365", "45", true, false, false, "comment3"])
    before = values()
    visit(pane) {
        check(shown() == [1, 1, 1, 1, 1, 1, 365, -1] && pane.commentsDeleteText!.stringValue == "keep", "the Database pane shows \(shown()) after other rules were loaded")
        check([pane.newUsePatientIDForUID, pane.newUsePatientBirthDateForUID, pane.newUsePatientNameForUID] == [true, false, false], "the Database pane shows the former fields of the identifier")
        check(pane.currentCommentsField == 3, "the Database pane shows comment field \(pane.currentCommentsField)")
    }
    check(values() == before, "leaving the Database pane undid what was loaded: \(values())")
    check(DatabaseStartupRepairs.recomputed == 0, "leaving the Database pane without a change made the identifiers again")

    visit(pane) {
        pane.deleteOriginal!.state = .off
        pane.databaseCleaning(pane.deleteOriginal)
    }
    before[1] = false as NSNumber
    check(values() == before, "one rule of the cleanup changed the others: \(values())")
    visit(pane) {
        pane.newUsePatientNameForUID = true
        defaults.set(true, forKey: "UsePatientBirthDateForUID")
    }
    (before[10], before[11]) = (true as NSNumber, true as NSNumber)
    check(values() == before && DatabaseStartupRepairs.recomputed == 1, "a field of the identifier is not stored alone, once: \(values())")
}

// The model whose fields the Annotation Layout pane lists.
let model = NSManagedObjectModel()
model.entities = ["Study", "Series", "Image"].map { let entity = NSEntityDescription(); entity.name = $0; return entity }
try! NSKeyedArchiver.archivedData(withRootObject: model, requiringSecureCoding: false)
    .write(to: URL(fileURLWithPath: Bundle.main.resourcePath! + "/OsiriXDB_DataModel.mom"))
MainActor.assumeIsolated {
    _ = NSApplication.shared
    switch CommandLine.arguments[1] {
    case "Routing": routing()
    case "Annotation Layout": annotations()
    case "Hot Keys": hotKeys()
    case "PET": pet()
    case "Database": database()
    default: check(false, "no such pane")
    }
}
exit(failed ? 1 : 0)
'''

names = subprocess.check_output(['git', '-C', str(root), 'ls-files', ANNOTATIONS]).decode().splitlines()
with tempfile.TemporaryDirectory(prefix='horos-panes-reload-') as directory:
    folder = Path(directory)
    sources = [f'{PANES}/OSIAutoroutingPreferencePane/OSIAutoroutingPreferencePanePref.swift',
               f'{PANES}/OSIHotKeysPreferencePane/OSIHotKeysPref.swift', f'{PANES}/OSIHotKeysPreferencePane/HotKeyArrayController.swift',
               f'{PANES}/OSIPETPreferencePane/OSIPETPreferencePane.swift',
               f'{PANES}/OSIDatabasePreferencePane/OSIDatabasePreferencePanePref.swift',
               *(name for name in names if name.endswith('.swift'))]
    compiled = []
    for path in sources + [name for name in names if name.endswith('.h')]:
        copy = folder / Path(path).name
        copy.write_bytes(read(path))
        if path.endswith('.swift'):
            compiled.append(str(copy))
    # Loading a nib that is not there raises.
    loader = (root / PANES / 'PaneCatalogTranslation.swift').read_text()
    without_nibs = loader.replace('guard let nib = NSNib(', 'guard Bundle.main.path(forResource: name, ofType: "nib") != nil, let nib = NSNib(')
    if without_nibs == loader:
        sys.exit('FAIL: the loader of the nibs of the panes changed')
    (folder / 'PaneCatalogTranslation.swift').write_text(without_nibs)
    compiled += [str(folder / 'PaneCatalogTranslation.swift')]
    compiled += [str(root / path) for path in ('Horos/Sources/MainActorCallbacks.swift',
                                               'Horos/Sources/AnyLanguage.swift', 'Horos/Sources/KeyboardLayoutKeys.swift')]
    (folder / 'CDoubles.m').write_text(C_DOUBLES)
    (folder / 'Bridging.h').write_text('#define HOROS_BRIDGING_HEADER 1\n#import "OSICustomImageAnnotations.h"\n')
    (folder / 'Doubles.swift').write_text(DOUBLES)
    (folder / 'main.swift').write_text(MAIN)
    subprocess.run(['xcrun', 'clang', '-fobjc-arc', '-c', str(folder / 'CDoubles.m'), '-o', str(folder / 'CDoubles.o')], check=True)
    flags = [str(process_graph_stand_in.source(folder))]
    for module in ('IsiXDatabase', 'IsiXDICOMFile', 'IsiXDICOMNetwork', 'IsiXImaging', 'IsiXPreferences', 'IsiXStorage'):
        flags += [flag for flag in isix_modules.module_flags(module, folder / 'modules') if flag not in flags]
    # Whole: the linker leaves out a category of a class it knows, as of NSString.
    flags += ['-Xlinker', '-force_load', '-Xlinker', str(folder / 'modules/libIsiXStorage.a')]
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-import-objc-header', str(folder / 'Bridging.h'),
                            *compiled, str(folder / 'Doubles.swift'), str(folder / 'main.swift'), str(folder / 'CDoubles.o'),
                            '-framework', 'PreferencePanes', *flags, '-o', str(folder / 'panes')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the panes do not compile with the stand-ins:\n'
                 + ('\n'.join(line for line in built.stderr.splitlines() if 'error:' in line) or built.stderr)[-4000:])
    failed = False
    for pane in ('Routing', 'Annotation Layout', 'Hot Keys', 'PET', 'Database'):
        ran = subprocess.run([str(folder / 'panes'), pane], capture_output=True, text=True, timeout=120)
        failed = failed or ran.returncode != 0
        if ran.stdout.strip():
            print(ran.stdout.strip())
        if ran.returncode not in (0, 1):
            reason = [line for line in ran.stderr.splitlines() if 'reason' in line or 'atal error' in line]
            print(f'FAIL: {pane} stopped: ' + (reason[0] if reason else ran.stderr[-1500:]))
if failed:
    sys.exit(1)
print('ok: the five panes show the preferences as they are, and store only what was changed in them, the routes at once')
