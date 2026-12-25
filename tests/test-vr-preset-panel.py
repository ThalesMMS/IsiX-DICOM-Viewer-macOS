#!/usr/bin/env python3
"""Saving a 3D preset, and the group the 3D Presets panel opens on.

A preset is its name and its group; VolumePresetFolder, whose own tests are in
IsiXVolumeRendering, chooses its file. The sheet and the panel of the VR window
(VRController+Presets.swift) are compiled here over stand-ins of the window,
with a presets folder of its own, and:

* a preset of the same name in another group is saved beside it, and one with a
  slash in its name is listed under the name typed;
* one of the same name and group is replaced only after the question, and
  Cancel leaves its file as it was;
* a preset that cannot be written says so, and the sheet stays open with what
  was typed. A plug-in that saves one itself is asked nothing;
* the panel opens on the group last used, in the next window and after a
  restart: the one chosen in its pop-up or the one a preset was applied from.
  Opening it, when the pop-up still has the items of the nib, stores nothing,
  and what is stored before any choice is a group the application has.
"""
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/VRController+Presets.swift').read_text(encoding='utf-8')

registered = re.search(r'"LAST_3D_PRESET", registered: "([^"]*)"',
                       (root / 'Modules/IsiXPreferences/Sources/VolumeRenderingPreferences.swift').read_text(encoding='utf-8'))


def member(signature):
    """The declaration of `signature`, from its attributes through its closing brace."""
    at = source.find(signature)
    if at < 0:
        sys.exit('FAIL: not found: ' + signature)
    start, depth = source.rindex('\n', 0, at) + 1, 0
    before = source.rindex('\n', 0, start - 1) + 1
    if '@objc' in source[before:start]:
        start = before
    for index in range(source.index('{', at), len(source)):
        depth += {'{': 1, '}': -1}.get(source[index], 0)
        if depth == 0:
            return source[start:index + 1] + '\n'
    sys.exit('FAIL: not closed: ' + signature)


MEMBERS = ''.join(member(signature) for signature in (
    'func save3DSettings(_ sender: Any!)', 'func savePreset(', 'func save3DSettings(_ settings: NSMutableDictionary!',
    'var savedPresets: VolumePresetFolder', 'func presetsFolders()', 'func find3DSettingsGroups()',
    'func find3DSettings(forGroupName', 'func close3DSettingsSavePanel(', 'func show3DSettingsNewGroupTextField(',
    'func enable3DSettingsSaveButton(', 'func updatePresetsGroupPopUpButtonSelectingGroup(',
    'func displayPresetsForSelectedGroup(_ sender: Any!)', 'func updatePresetsGroupPopUpButton()', 'func selectGroup(withName', 'func showPresetsPanel()',
    'func load3DSettings() {', 'func load3DSettings(_ sender: Any!)', 'func applySelectedPreset()'))

PROBE = r'''
import AppKit

/// The alerts shown, each answered with the button of that title.
@MainActor final class NSAlert {
    static var answer = "", shown: [String] = []
    var messageText = "", informativeText = ""
    private var titles: [String] = []
    func addButton(withTitle title: String) { titles.append(title) }
    func beginSheetModal(for window: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)?) {
        Self.shown.append(messageText)
        guard let index = titles.firstIndex(of: Self.answer) else { handler?(.OK); return }
        handler?(.init(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index))
    }
}

final class Sheet: NSWindow { var closed = false }
extension NSWindow { func orderOutAndEndSheet() { (self as! Sheet).closed = true } }
@MainActor enum PictureButtonNames { static func name(in view: NSView?) {} }
enum PresetPageLayout { static func pageCount(presetCount: Int, slots: Int) -> Int { 1 } }
struct Database { let path: String; func presetsDirPath() -> String! { path } }
struct Browser { var database: Database? }

enum VolumeRenderingPreferences { static let last3DPreset = "LAST_3D_PRESET" }
/// The preferences: what the user has stored, over what the application registers.
@MainActor final class Preferences {
    static let registered = "@@REGISTERED@@"
    var stored: String?
    func set(_ value: String?, for key: String) { stored = value }
    subscript(key: String) -> String? { stored ?? Self.registered }
}
@MainActor struct Graph { let preferences: Preferences }

final class WaitRendering { init!(_ text: String) {}; func start() {}; func end() {}; func close() {} }
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
@MainActor final class VRPresetPreview {
    func index() -> Int32 { 0 }
    func controller() -> VRController? { nil }
    func setController(_ controller: VRController) {}
    func setPixSource(_ slices: NSMutableArray?, _ volume: UnsafeMutablePointer<Float>?) -> Int { 0 }
    func setData8(_ data: UnsafeMutablePointer<UInt8>?) {}
    func setMapper(_ mapper: UnsafeMutableRawPointer?) {}
}
struct View { func data8() -> UnsafeMutablePointer<UInt8>? { nil }; func mapper() -> UnsafeMutableRawPointer? { nil } }

@MainActor final class VRController: NSObject {
    var browserWindowGraph: Browser?
    var panelInstantiated = false
    let save3DSettingsWindow: Sheet? = Sheet(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: [], backing: .buffered, defer: true)
    var window: NSWindow?, presetsPanel: NSPanel?
    var settingsCLUTTextField, settingsOpacityTextField, settingsShadingsTextField, settingsWLWWTextField,
        settingsConvolutionFilterTextField, settingsBackgroundColorTextField, settingsProjectionTextField, settingsNewGroupNameLabelTextField: NSTextField?
    let settingsNameTextField: NSTextField? = NSTextField(), settingsNewGroupNameTextField: NSTextField? = NSTextField()
    let settingsGroupPopUpButton: NSPopUpButton? = NSPopUpButton(), presetsGroupPopUpButton: NSPopUpButton? = NSPopUpButton()
    var settingsSaveButton: NSButton?, presetPreviewArray: NSMutableArray? = []
    var presetPageMax: Int32 = 0, presetPageNumber: Int32 = 0, width = 400
    static let preferences = Preferences()
    let processGraph = Graph(preferences: VRController.preferences)
    var firstTimeDisplayed = false, presetsApplyButton: NSButton?, selectedPresetPreview: VRPresetPreview? = VRPresetPreview()
    let pixLists: [NSMutableArray?] = [nil], volumeData: [NSData?] = [nil], vrView: View? = View()
    var applied: [String] = []
    func applyPreset(_ preset: NSDictionary) { applied.append(preset["name"] as! String) }

    func getCurrent3DSettings() -> NSMutableDictionary { ["ww": width] }
    @objc func controlTextDidChange(_ note: Notification) {}
    func flag(_ preset: NSDictionary, _ key: String) -> Bool { false }
    func number(_ preset: NSDictionary, _ key: String) -> Float { 0 }
    func text(_ value: Any?) -> NSObject { "" as NSString }
    func tableText(_ value: Any?) -> NSObject { "" as NSString }
    func filtersDescription(_ filters: NSArray?) -> String { "" }
    func projectionName(_ projection: Int) -> String { "" }
    func enablePresetPageButtons() {}
    func displayPresetsForSelectedGroup() {}
}

extension VRController {
@@MEMBERCODE@@
}

@main @MainActor struct Probe {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL:", message); failed = true }
    }
    nonisolated static let folder = CommandLine.arguments[1]

    static func window(_ path: String = folder) -> VRController {
        let vr = VRController()
        vr.browserWindowGraph = Browser(database: Database(path: path))
        return vr
    }

    /// The presets of the folder by group, as the panel lists them: "name: width".
    static func listed(_ vr: VRController, _ group: String) -> [String] {
        vr.find3DSettings(forGroupName: group).map { "\(($0 as! NSDictionary)["name"]!): \(($0 as! NSDictionary)["ww"]!)" }
    }

    /// Save pressed in the sheet with this name and a new group typed; whether the sheet closed.
    static func save(_ name: String, _ group: String, _ width: Int, answer: String = "", in vr: VRController) -> Bool {
        vr.width = width
        vr.settingsNameTextField?.stringValue = name
        vr.settingsNewGroupNameTextField?.stringValue = group
        vr.save3DSettingsWindow?.closed = false
        NSAlert.answer = answer; NSAlert.shown = []
        vr.save3DSettings(NSButton())
        return vr.save3DSettingsWindow!.closed
    }

    static func saving() {
        let vr = window()
        check(save("Vessels", "Chest", 400, in: vr) && save("Vessels", "Abdomen", 700, in: vr) && NSAlert.shown.isEmpty, "a new preset is not just saved")
        check(listed(vr, "Chest") == ["Vessels: 400"] && listed(vr, "Abdomen") == ["Vessels: 700"],
              "two presets of one name: \(listed(vr, "Chest")) in Chest, \(listed(vr, "Abdomen")) in Abdomen")
        check(vr.presetsGroupPopUpButton?.titleOfSelectedItem == "Abdomen", "the group of the preset saved is not shown")

        check(!save("Vessels", "Chest", 1, answer: "Cancel", in: vr) && NSAlert.shown.count == 1 && listed(vr, "Chest") == ["Vessels: 400"],
              "Cancel: \(NSAlert.shown.count) questions, then \(listed(vr, "Chest"))")
        check(save("Vessels", "Chest", 500, answer: "Replace", in: vr) && NSAlert.shown.count == 1 && listed(vr, "Chest") == ["Vessels: 500"]
              && listed(vr, "Abdomen") == ["Vessels: 700"], "Replace: \(NSAlert.shown.count) questions, then \(listed(vr, "Chest"))")

        check(save("CT w/ contrast", "Chest", 90, in: vr) && listed(vr, "Chest") == ["CT w/ contrast: 90", "Vessels: 500"],
              "a name with a slash: \(listed(vr, "Chest"))")

        NSAlert.shown = []
        vr.save3DSettings(["ww": 10], withName: "Vessels", group: "Chest")
        check(NSAlert.shown.isEmpty && listed(vr, "Chest").last == "Vessels: 10", "a preset saved by a plug-in: \(listed(vr, "Chest"))")

        // The folder is a file: nothing can be written there.
        let blocked = window(folder + "/Vessels.plist")
        check(!save("Vessels", "Chest", 1, in: blocked) && NSAlert.shown.count == 1, "a preset not written: \(NSAlert.shown), or the sheet closed")
    }

    static func lastGroup() {
        let preferences = VRController.preferences
        /// A window just opened: its pop-up has the items of the nib.
        func opened() -> (VRController, NSPopUpButton) {
            let vr = window("/nowhere/3DPRESETS"), popUp = vr.presetsGroupPopUpButton!
            popUp.addItems(withTitles: ["Item 1", "Item 2", "Item 3"])
            vr.load3DSettings(NSToolbarItem(itemIdentifier: .init("3DPresets")))
            return (vr, popUp)
        }
        var (vr, popUp) = opened()
        check(popUp.itemTitles.contains("Bone CT") && popUp.titleOfSelectedItem == Preferences.registered,
              "before any choice the panel opens on \(popUp.titleOfSelectedItem ?? "nothing") of \(popUp.itemTitles)")
        check(preferences.stored == nil, "opening the panel stores \(preferences.stored ?? "")")

        popUp.selectItem(withTitle: "Bone CT")
        vr.displayPresetsForSelectedGroup(popUp)
        (vr, popUp) = opened()
        check(popUp.titleOfSelectedItem == "Bone CT" && preferences.stored == "Bone CT",
              "Bone CT chosen in one window, the next one opens on \(popUp.titleOfSelectedItem ?? "nothing")")

        // Shown by the window itself, and a preset of it applied.
        vr.selectGroup(withName: "Basic")
        check(preferences.stored == "Bone CT", "a group the window shows is stored as a choice")
        vr.load3DSettings()
        check(vr.applied.count == 1 && opened().1.titleOfSelectedItem == "Basic", "a preset applied does not leave its group for the next window")

        // A group that is no longer there.
        preferences.stored = "Item 1"
        check(opened().1.titleOfSelectedItem == "Basic" && preferences.stored == "Item 1", "a group that does not exist")
    }

    static func main() {
        _ = NSApplication.shared
        saving()
        lastGroup()
        if failed { exit(1) }
    }
}
'''.replace('@@MEMBERCODE@@', MEMBERS).replace('@@REGISTERED@@', registered.group(1))

with tempfile.TemporaryDirectory(prefix='isix-vr-presets-') as tmp:
    code, probe = Path(tmp) / 'Probe.swift', Path(tmp) / 'probe'
    code.write_text(PROBE, encoding='utf-8')
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', str(code),
                            str(root / 'Modules/IsiXVolumeRendering/Sources/VolumePresetFolder.swift'), '-o', str(probe)],
                           capture_output=True, text=True, timeout=300)
    if build.returncode:
        sys.exit('the probe did not compile\n' + build.stderr[-4000:])
    # The presets of the application, where its bundle would have them.
    shutil.copytree(root / 'Horos/Resources/3DPRESETS', Path(tmp) / '3DPRESETS')
    run = subprocess.run([str(probe), tmp + '/user/3DPRESETS'], capture_output=True, text=True, timeout=60)
    print(run.stdout, end='')
    if run.returncode:
        sys.exit(run.stderr[-1500:] or 1)
print('ok: each 3D preset is saved as its own, and the panel opens on the group last used')
