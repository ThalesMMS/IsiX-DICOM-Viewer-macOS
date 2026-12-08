#!/usr/bin/env python3
"""Assignable plugin and reconstruction shortcuts persist and refuse conflicts.

Configure shortcuts for plugins, MPR and VR inside Horos, persist
them, and detect a clash with a command that already owns the same key.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402
source = root / 'Horos/Sources/MenuShortcutCatalog.swift'
if not source.is_file():
    raise SystemExit('FAIL MenuShortcutCatalog.swift is the new Swift component')

code = r'''
import AppKit
import Foundation

var failures = 0
func check(_ condition: Bool, _ what: String) {
    if !condition { print("FAIL \(what)"); failures += 1 }
}

let catalog = MenuShortcutCatalog.self
let command = UInt(NSEvent.ModifierFlags.command.rawValue)
let suite = "horos-menu-shortcut-test-\(ProcessInfo.processInfo.processIdentifier)"
let defaults = UserDefaults(suiteName: suite)!
defaults.removePersistentDomain(forName: suite)

let reconstructions = catalog.reconstructionCommands()
let reconstructionIDs = reconstructions.compactMap { $0["id"] as? String }
check(reconstructionIDs.contains(catalog.orthogonalMPRID), "2D Orthogonal MPR is assignable")
check(reconstructionIDs.contains(catalog.threeDMPRID), "3D MPR is assignable")
check(reconstructionIDs.contains(catalog.curvedMPRID), "curved MPR is assignable")
check(reconstructionIDs.contains(catalog.vesselAnalysisID), "Vessel Analysis is assignable")
check(reconstructions.contains { ($0["id"] as? String) == catalog.vesselAnalysisID && ($0["selector"] as? String) == "cprViewer:"
                                 && ($0["tag"] as? Int) == 11 }, "Vessel Analysis is the curved MPR's action with tag 11")
check(reconstructionIDs.contains(catalog.mipID), "MIP is assignable")
check(reconstructionIDs.contains(catalog.volumeRenderingID), "volume rendering is assignable")
check(reconstructions.allSatisfy { ($0["group"] as? String) == "reconstruction" },
      "reconstructions stay in their own group")

let plugins = catalog.pluginCommands(fromDescriptors: [
    ["name": "BoneRemoval", "menuTitles": ["Bone Removal", "(-", "Settings"]],
    ["name": "T2Fit", "menuTitles": ["T2 Fit Map"]],
])
let pluginIDs = plugins.compactMap { $0["id"] as? String }
check(pluginIDs.contains(catalog.pluginCommandID(plugin: "BoneRemoval", menuTitle: "Bone Removal")),
      "a plugin menu title is addressable")
check(pluginIDs.contains(catalog.pluginCommandID(plugin: "BoneRemoval", menuTitle: "Settings")),
      "a second title on the same plugin is a distinct command")
check(!pluginIDs.contains(where: { $0.contains("(-") }), "separators are not assignable")
check(plugins.allSatisfy { ($0["group"] as? String) == "plugin" }, "plugins stay in their own group")

let assignable = catalog.assignableCommands(pluginDescriptors: [
    ["name": "BoneRemoval", "menuTitles": ["Bone Removal"]],
])
let natives = catalog.nativeFilterCommands()
let nativeIDs = natives.compactMap { $0["id"] as? String }
check(nativeIDs == [catalog.t1FitMapID, catalog.t2FitMapID, catalog.roiEnhancementID],
      "the three filters of the application are assignable, each under an identifier of its own")
check(nativeIDs == ["native.t1FitMap", "native.t2FitMap", "native.roiEnhancement"],
      "the identifier of a filter of the application changed: a shortcut stored for it is lost")
check(natives.allSatisfy { ($0["group"] as? String) == "plugin" && !(($0["title"] as? String) ?? "").isEmpty },
      "the filters of the application are listed with the plugins, each with a title")
check(assignable.count == reconstructions.count + natives.count + 1
      && nativeIDs.allSatisfy { id in assignable.contains { ($0["id"] as? String) == id } },
      "the list is reconstructions, the filters of the application and loaded plugins")
// A loaded plugin that declares the title of one of those filters has the item of that title.
let withFormer = catalog.assignableCommands(pluginDescriptors: [["name": "MappingT1Fit", "menuTitles": ["T1 Fit Map"]]])
check(!withFormer.contains { ($0["id"] as? String) == catalog.t1FitMapID }
      && withFormer.contains { ($0["id"] as? String) == catalog.pluginCommandID(plugin: "MappingT1Fit", menuTitle: "T1 Fit Map") }
      && withFormer.contains { ($0["id"] as? String) == catalog.t2FitMapID },
      "a filter of the application whose title a loaded plugin declares is listed twice, or the plugin's is missing")

let cmdM = catalog.menuBinding(keyEquivalent: "m", modifierFlags: 0)
check((cmdM["keyEquivalent"] as? String) == "m", "a typed letter is kept")
check((cmdM["modifierFlags"] as? UInt) == command, "a typed letter becomes a menu Command shortcut")

let alreadyCmdM = catalog.menuBinding(keyEquivalent: "m", modifierFlags: command)
check((alreadyCmdM["modifierFlags"] as? UInt) == command, "Command+M is stored as typed")

let empty = catalog.assignments(from: defaults)
check(empty.isEmpty, "nothing is stored until the user assigns a shortcut")

var stored: [String: [String: Any]] = [:]
let first = catalog.proposing(
    assignment: cmdM,
    forCommand: catalog.volumeRenderingID,
    currentAssignments: stored,
    occupiedMenuShortcuts: [],
    viewerHotKeys: ["m": 14]
)
check((first["accepted"] as? Bool) == true, "Command+M does not clash with the viewer Move hot key")
stored = first["assignments"] as? [String: [String: Any]] ?? [:]
catalog.save(stored, to: defaults)
let loaded = catalog.assignments(from: defaults)
check(loaded[catalog.volumeRenderingID]?["keyEquivalent"] as? String == "m",
      "the VR shortcut is persisted")
check(loaded[catalog.volumeRenderingID]?["modifierFlags"] as? UInt == command,
      "the persisted VR shortcut keeps Command")

let pluginID = catalog.pluginCommandID(plugin: "BoneRemoval", menuTitle: "Bone Removal")
let clashAssignment = catalog.proposing(
    assignment: cmdM,
    forCommand: pluginID,
    currentAssignments: stored,
    occupiedMenuShortcuts: [],
    viewerHotKeys: ["m": 14]
)
check((clashAssignment["accepted"] as? Bool) == false, "the same shortcut cannot bind two commands")
check((clashAssignment["conflict"] as? [String: Any])?["kind"] as? String == "assignment",
      "the clash names the other assignment")
check((clashAssignment["assignments"] as? [String: [String: Any]])?.keys.contains(pluginID) != true,
      "a refused assignment is not stored")

let quit: [String: Any] = [
    "title": "Quit Horos",
    "keyEquivalent": "q",
    "modifierFlags": command,
]
let clashMenu = catalog.proposing(
    assignment: catalog.menuBinding(keyEquivalent: "q", modifierFlags: command),
    forCommand: catalog.threeDMPRID,
    currentAssignments: stored,
    occupiedMenuShortcuts: [quit],
    viewerHotKeys: [:]
)
check((clashMenu["accepted"] as? Bool) == false, "a built-in menu command keeps its shortcut")
check((clashMenu["conflict"] as? [String: Any])?["kind"] as? String == "menu",
      "the clash names the existing menu command")
check((clashMenu["conflict"] as? [String: Any])?["title"] as? String == "Quit Horos",
      "the user sees which command already owns the key")

let bareM = catalog.binding(keyEquivalent: "m", modifierFlags: 0)
let clashHotkey = catalog.proposing(
    assignment: bareM,
    forCommand: catalog.orthogonalMPRID,
    currentAssignments: stored,
    occupiedMenuShortcuts: [],
    viewerHotKeys: ["m": 14]
)
check((clashHotkey["accepted"] as? Bool) == false, "a bare key still owned by the Hot Keys pane is refused")
check((clashHotkey["conflict"] as? [String: Any])?["kind"] as? String == "hotkey",
      "the clash names the viewer hot key")

let replace = catalog.proposing(
    assignment: catalog.menuBinding(keyEquivalent: "p", modifierFlags: command),
    forCommand: catalog.volumeRenderingID,
    currentAssignments: stored,
    occupiedMenuShortcuts: [],
    viewerHotKeys: ["m": 14]
)
check((replace["accepted"] as? Bool) == true, "the same command may change its shortcut")
stored = replace["assignments"] as? [String: [String: Any]] ?? [:]
check(stored[catalog.volumeRenderingID]?["keyEquivalent"] as? String == "p",
      "the new VR shortcut replaces the old one")

let cleared = catalog.proposing(
    assignment: nil,
    forCommand: catalog.volumeRenderingID,
    currentAssignments: stored,
    occupiedMenuShortcuts: [quit],
    viewerHotKeys: ["m": 14]
)
check((cleared["accepted"] as? Bool) == true, "clearing a shortcut is always allowed")
stored = cleared["assignments"] as? [String: [String: Any]] ?? [:]
check(stored[catalog.volumeRenderingID] == nil, "a cleared shortcut is forgotten")

let main = NSMenu(title: "Main")
let viewer3D = NSMenuItem(title: "3D Viewer", action: nil, keyEquivalent: "")
let reconstructionsMenu = NSMenu(title: "3D Viewer")
let mpr = NSMenuItem(title: "3D MPR", action: Selector(("mprViewer:")), keyEquivalent: "")
mpr.tag = 10
let cpr = NSMenuItem(title: "3D Curved-MPR", action: Selector(("cprViewer:")), keyEquivalent: "")
cpr.tag = 1
let ortho = NSMenuItem(title: "2D Orthogonal MPR", action: Selector(("orthogonalMPRViewer:")), keyEquivalent: "")
ortho.tag = 8
let mip = NSMenuItem(title: "3D MIP", action: Selector(("VRViewer:")), keyEquivalent: "")
mip.tag = 3
let vr = NSMenuItem(title: "3D Volume Rendering", action: Selector(("VRViewer:")), keyEquivalent: "")
vr.tag = 4
let vessels = NSMenuItem(title: "Vessel Analysis", action: Selector(("cprViewer:")), keyEquivalent: "")
vessels.tag = 11
for item in [mpr, cpr, vessels, ortho, mip, vr] { reconstructionsMenu.addItem(item) }
viewer3D.submenu = reconstructionsMenu
main.addItem(viewer3D)

let pluginsMenu = NSMenuItem(title: "Plugins", action: nil, keyEquivalent: "")
let filters = NSMenu(title: "Image Filters")
let bone = NSMenuItem(title: "Bone Removal", action: Selector(("executeFilter:")), keyEquivalent: "")
bone.representedObject = "BoneRemoval"
filters.addItem(bone)
pluginsMenu.submenu = filters
main.addItem(pluginsMenu)

let quitItem = NSMenuItem(title: "Quit Horos", action: Selector(("terminate:")), keyEquivalent: "q")
quitItem.keyEquivalentModifierMask = .command
main.addItem(quitItem)

check(catalog.commandID(for: mpr) == catalog.threeDMPRID, "3D MPR is identified by its action")
check(catalog.commandID(for: cpr) == catalog.curvedMPRID, "curved MPR is identified by its action")
check(catalog.commandID(for: vessels) == catalog.vesselAnalysisID, "Vessel Analysis is the curved MPR action with tag 11")
check(catalog.commandID(for: ortho) == catalog.orthogonalMPRID, "2D MPR is identified by its action")
check(catalog.commandID(for: mip) == catalog.mipID, "MIP is the VR action with tag 3")
check(catalog.commandID(for: vr) == catalog.volumeRenderingID, "VR is the VR action with tag 4")
check(catalog.commandID(for: bone) == pluginID, "a plugin item is identified by bundle and title")

// The items of the filters of the application name no plugin: each is identified by the title
// its filter is registered under, also when it shows another, and takes and gives up a shortcut.
let nativeMenu = NSMenu(title: "ROI Tools")
for (title, _) in catalog.nativeFilters {
    nativeMenu.addItem(NSMenuItem(title: title, action: Selector(("executeFilter:")), keyEquivalent: ""))
}
nativeMenu.items[2].attributedTitle = NSAttributedString(string: "Realce de ROI")
nativeMenu.items[2].title = "ROI Enhancement"
check(nativeMenu.items.map { catalog.commandID(for: $0) ?? "" } == nativeIDs, "an item of a filter of the application is not identified")
let unknownFilter = NSMenuItem(title: "Some Filter", action: Selector(("executeFilter:")), keyEquivalent: "")
check(catalog.commandID(for: unknownFilter) == nil, "a filter item that names no plugin and is not the application's got an identifier")
let databaseItem = NSMenuItem(title: "T1 Fit Map", action: Selector(("executeFilterDB:")), keyEquivalent: "")
check(catalog.commandID(for: databaseItem) == nil, "an item of the database menu was taken for a filter of the application")
let formerT1 = NSMenuItem(title: "T1 Fit Map", action: Selector(("executeFilter:")), keyEquivalent: "")
formerT1.representedObject = "MappingT1Fit"
check(catalog.commandID(for: formerT1) == catalog.pluginCommandID(plugin: "MappingT1Fit", menuTitle: "T1 Fit Map"),
      "the item of a plugin with the title of a filter of the application is not the plugin's")
catalog.apply([catalog.roiEnhancementID: catalog.menuBinding(keyEquivalent: "e", modifierFlags: command | UInt(NSEvent.ModifierFlags.option.rawValue))],
              to: nativeMenu)
check(nativeMenu.items[2].keyEquivalent == "e" && nativeMenu.items[2].keyEquivalentModifierMask == [.command, .option]
      && nativeMenu.items[0].keyEquivalent.isEmpty, "the shortcut of ROI Enhancement did not reach its item")
check(catalog.occupiedShortcuts(in: nativeMenu).contains { ($0["commandID"] as? String) == catalog.roiEnhancementID },
      "the shortcut of a filter of the application is not known as its own")
let nativeClash = catalog.conflict(assigning: catalog.menuBinding(keyEquivalent: "e", modifierFlags: command | UInt(NSEvent.ModifierFlags.option.rawValue)),
                                   toCommand: catalog.t1FitMapID,
                                   currentAssignments: [catalog.roiEnhancementID: catalog.menuBinding(keyEquivalent: "e", modifierFlags: command | UInt(NSEvent.ModifierFlags.option.rawValue))],
                                   occupiedMenuShortcuts: [], viewerHotKeys: [:])
check((nativeClash?["commandID"] as? String) == catalog.roiEnhancementID && !((nativeClash?["title"] as? String) ?? "").hasPrefix("native."),
      "a key a filter of the application has is given to another command, or the refusal names it by its identifier")
catalog.apply([:], to: nativeMenu)
check(nativeMenu.items[2].keyEquivalent.isEmpty, "a shortcut removed stays on the item of the filter")

// Every reconstruction command is identified from a menu item of its action and tag,
// as the 2D/3D pull-down and the 3D Viewer menu carry them.
let pullDown = NSMenu(title: "2D/3D")
pullDown.addItem(NSMenuItem(title: "", action: nil, keyEquivalent: ""))
for entry in reconstructions {
    let item = NSMenuItem(title: "untitled", action: Selector((entry["selector"] as? String) ?? ""), keyEquivalent: "")
    item.tag = (entry["tag"] as? Int) ?? 0
    pullDown.addItem(item)
    check(catalog.commandID(for: item) == (entry["id"] as? String), "\(entry["id"] ?? "?") is identified by its action and tag")
}
check(reconstructions.count == 8 && catalog.reconstructionTitleKeys.count == 8, "eight reconstruction commands, each with its English title")

// The pull-down of a nib that is not translated: an item with the English title of its
// command takes the command's title; one a nib translated keeps it; the others stay.
for (index, entry) in reconstructions.enumerated() {
    pullDown.items[index + 1].title = catalog.reconstructionTitleKeys[(entry["id"] as? String) ?? ""] ?? "missing"
}
pullDown.items[2].title = "MPR 3D (nib)"
pullDown.addItem(NSMenuItem(title: "3D MIP", action: Selector(("somethingElse:")), keyEquivalent: ""))
catalog.localizeReconstructionTitles(in: pullDown)
for (index, entry) in reconstructions.enumerated() where index != 1 {
    check(pullDown.items[index + 1].title == (entry["title"] as? String), "\(entry["id"] ?? "?") takes the title of its command")
}
check(pullDown.items[2].title == "MPR 3D (nib)", "a title the nib translated is kept")
check(pullDown.items[0].title == "" && pullDown.items[9].title == "3D MIP", "items that are no reconstruction command are left alone")

let occupied = catalog.occupiedShortcuts(in: main)
check(occupied.contains { ($0["title"] as? String) == "Quit Horos" },
      "occupied shortcuts include built-in menu commands")

let toApply: [String: [String: Any]] = [
    catalog.threeDMPRID: catalog.menuBinding(keyEquivalent: "3", modifierFlags: command),
    pluginID: catalog.menuBinding(keyEquivalent: "b", modifierFlags: command),
    catalog.vesselAnalysisID: catalog.menuBinding(keyEquivalent: "v", modifierFlags: command),
]
catalog.apply(toApply, to: main)
check(mpr.keyEquivalent == "3", "the 3D MPR menu item receives its shortcut")
check(vessels.keyEquivalent == "v" && cpr.keyEquivalent == "", "Vessel Analysis takes its own shortcut, not the curved MPR's")
check(mpr.keyEquivalentModifierMask == .command, "3D MPR keeps Command")
check(bone.keyEquivalent == "b", "the plugin menu item receives its shortcut")
check(vr.keyEquivalent == "", "an unassigned reconstruction is left without a shortcut")
check(quitItem.keyEquivalent == "q", "applying does not steal a built-in shortcut")

catalog.apply([:], to: main)
check(mpr.keyEquivalent == "", "removing the assignment clears the reconstruction shortcut")
check(bone.keyEquivalent == "", "removing the assignment clears the plugin shortcut")
check(quitItem.keyEquivalent == "q", "clearing assignments leaves built-in shortcuts alone")

// A command of a plugin of the current API: an item that sends runCommand:
// and names its plugin and its command. It is listed, takes its shortcut
// from the assignments as the others do, and the shortcut it suggests for
// itself is offered once, through the same refusal of a key already used.
let kitID = catalog.kitCommandID(plugin: "org.example.segmenter", command: "toggle-masks")
check(kitID == "isixplugin.org.example.segmenter.toggle-masks" && !kitID.hasPrefix("plugin."),
      "a command of the current API is told apart from a former plugin's title")
let listed = catalog.kitCommand(plugin: "org.example.segmenter", pluginName: "Segmenter", command: "toggle-masks", title: "Toggle Masks")
check((listed["id"] as? String) == kitID && (listed["group"] as? String) == "plugin" && (listed["plugin"] as? String) == "Segmenter"
      && (listed["title"] as? String) == "Toggle Masks", "the panel lists the command under its plugin")
let toggle = NSMenuItem(title: "Toggle Masks", action: Selector(("runCommand:")), keyEquivalent: "")
toggle.representedObject = ["org.example.segmenter", "toggle-masks"] as NSArray
main.addItem(toggle)
check(catalog.commandID(for: toggle) == kitID, "the item of the command is identified by its plugin and its command, not its title")
let foreign = NSMenuItem(title: "Other", action: Selector(("runCommand:")), keyEquivalent: "")
check(catalog.commandID(for: foreign) == nil, "an item that names no plugin and command is not a command of a plugin")

let offerSuite = suite + "-offers"
let offers = UserDefaults(suiteName: offerSuite)!
offers.removePersistentDomain(forName: offerSuite)
let shift = UInt(NSEvent.ModifierFlags.shift.rawValue)
func offer(_ key: String, _ flags: UInt, to id: String = kitID, hotKeys: [String: Any] = [:]) -> [String: Any]? {
    catalog.offerSuggested(keyEquivalent: key, modifierFlags: flags, toCommand: id, defaults: offers,
                           occupiedMenuShortcuts: catalog.occupiedShortcuts(in: main), viewerHotKeys: hotKeys)
}
// Taken by a built-in command: refused, and the command stays without a shortcut.
let refusedOffer = offer("q", command)
check((refusedOffer?["kind"] as? String) == "menu" && (refusedOffer?["title"] as? String) == "Quit Horos",
      "a suggested shortcut a built-in command has is refused: \(String(describing: refusedOffer))")
check(catalog.assignments(from: offers)[kitID] == nil, "a refused suggestion assigns nothing")
// The same keys are not offered again; other keys, of a later version of the plugin, are, once.
check(offer("q", command) == nil && catalog.assignments(from: offers)[kitID] == nil, "a refused suggestion is not offered again")
check(offer("m", shift) == nil, "free keys are not refused")
let given = catalog.assignments(from: offers)[kitID]
check((given?["keyEquivalent"] as? String) == "m" && (given?["modifierFlags"] as? UInt) == (command | shift),
      "free keys become the command's shortcut, with Command: \(String(describing: given))")
catalog.applyStoredAssignments(from: offers, to: [main])
check(toggle.keyEquivalent == "m" && toggle.keyEquivalentModifierMask == [.command, .shift],
      "the item of the command takes the shortcut it was given")
check(quitItem.keyEquivalent == "q", "giving a plugin its shortcut does not touch a built-in one")
// The shortcut is the user's from then on: removed, it does not come back.
let removedByUser = catalog.proposing(assignment: nil, forCommand: kitID, currentAssignments: catalog.assignments(from: offers),
                                      occupiedMenuShortcuts: catalog.occupiedShortcuts(in: main), viewerHotKeys: [:])
catalog.save((removedByUser["assignments"] as? [String: [String: Any]]) ?? [:], to: offers)
check(offer("m", shift) == nil && catalog.assignments(from: offers)[kitID] == nil,
      "a shortcut the user removed is not given back at the next launch")
catalog.applyStoredAssignments(from: offers, to: [main])
check(toggle.keyEquivalent == "", "the item of the command loses the shortcut the user removed")
// A second command that suggests the keys another was given: refused, by name.
let secondID = catalog.kitCommandID(plugin: "org.example.segmenter", command: "copy-phrase")
check(offer("j", command, to: secondID) == nil, "the first command to ask for free keys gets them")
let thirdID = catalog.kitCommandID(plugin: "org.example.other", command: "run")
let taken = offer("j", command, to: thirdID)
check((taken?["kind"] as? String) == "assignment" && (taken?["commandID"] as? String) == secondID,
      "keys another command was given are refused: \(String(describing: taken))")
// A command the user gave a shortcut before it suggested one keeps the user's,
// and gets no other when the user removes it.
let fourthID = catalog.kitCommandID(plugin: "org.example.other", command: "user-first")
var withUser = catalog.assignments(from: offers)
withUser[fourthID] = catalog.menuBinding(keyEquivalent: "u", modifierFlags: command)
catalog.save(withUser, to: offers)
check(offer("y", command, to: fourthID) == nil
      && (catalog.assignments(from: offers)[fourthID]?["keyEquivalent"] as? String) == "u", "the user's shortcut stands")
withUser.removeValue(forKey: fourthID)
catalog.save(withUser, to: offers)
check(offer("y", command, to: fourthID) == nil && catalog.assignments(from: offers)[fourthID] == nil,
      "a suggestion the user's shortcut made unnecessary is not made later")
// A key with no menu modifier of its own gets Command, and is no hot key of the viewer then.
let fifthID = catalog.kitCommandID(plugin: "org.example.other", command: "plain")
check(offer("w", 0, to: fifthID, hotKeys: ["w": 1]) == nil
      && (catalog.assignments(from: offers)[fifthID]?["modifierFlags"] as? UInt) == command,
      "a suggested key without modifiers is a Command shortcut")
offers.removePersistentDomain(forName: offerSuite)

if failures == 0 {
    print("ok: plugin and reconstruction shortcuts persist and refuse conflicts")
} else {
    print("FAIL \(failures) checks")
    exit(1)
}
'''

with tempfile.TemporaryDirectory(prefix='horos-menu-shortcut-') as temp:
    folder = Path(temp)
    (folder / 'main.swift').write_text(code)
    binary = folder / 'probe'
    # The catalog asks IsiXPreferences who has a key already.
    build = subprocess.run(
        ['xcrun', 'swiftc',
         str(source),
         str(folder / 'main.swift'),
         '-framework', 'AppKit',
         *isix_modules.module_flags('IsiXPreferences', folder / 'modules'),
         '-o', str(binary)],
        capture_output=True, text=True)
    assert build.returncode == 0, build.stderr
    result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=20)
    assert result.returncode == 0, result.stdout + result.stderr
    print(result.stdout, end='')
