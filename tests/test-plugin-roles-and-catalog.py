#!/usr/bin/env python3
"""Plugin roles, the "No plugins" items and the plugin window's update download.

Defects found while PluginManager and PluginManagerController moved to
Swift, which kept them:

1. The "No plugins available for this menu" items target the PluginManager
   class, but -noPlugins: was an instance method, which the class did not
   answer. It is a class method now, so the items keep a target that answers
   their action. They say that a menu is empty and lead nowhere: the class
   leaves them disabled (+validateMenuItem:) and the action does nothing,
   which tests/test-plugin-load-reasons-localized.py reads. Here the action
   is only sent, to see that the class answers it.
2. A plugin whose Info.plist had no pluginType was loaded as a Pre-Process
   filter and a Report. The roles are now read by LegacyPluginDeclaration,
   whose tests cover a missing pluginType; here the menus are built from the
   declarations of synthetic plugins made for Horos or OsiriX: each role's
   menu and message, and the submenu of a plugin with several items.
3. An availability label can outlive a folder. The real move and deletion
   lookups must reject unknown labels and indices outside the chosen list.
4. +releaseInstanciedObjectsOfClass: had no caller, and +unloadPluginBundle:
   was empty, called only by a loop over the loaded bundles at discovery and
   by +unloadPluginWithName:. Both are gone; +unloadPluginWithName:, which
   plugins may call, stays and still does nothing.
   The fusion menu and +fusionPlugins, which only the discovery emptied, had
   every command once more after each +setMenus::::; and the fusion sheet
   numbered the commands by the place of their plugin's item in the menu, so a
   submenu ran its first command whatever was chosen and the plugins after it
   ran another one's. The menus are built several times here, with fusion
   plugins of one and of several commands, and each command of the sheet's
   menu, prepared and answered by ViewerFusion's code, runs itself.
5. and 6. The catalog's installed check and the catalog web views' navigation
   decision left the app with the Horos catalog tab of the Plugins Manager.

The plugin download the window keeps for updates is compiled with its
URLSession transfer and run against loopback addresses that refuse it.

The shipped Swift is compiled over doubles: +setMenus:::: with +sortMenu:,
the menus of the former plugins and IsiXPluginLoading's sources, and the
-noPlugins: declaration, over empty registries and then synthetic bundles that
hold only an Info.plist. Nothing touches a real
plugins folder or the network.

    python3 tests/test-plugin-roles-and-catalog.py [<git revision>]
"""
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def source(name):
    path = 'Horos/Sources/' + name
    return (subprocess.check_output(['git', '-C', str(root), 'show', revision + ':' + path])
            if revision else (root / path).read_bytes()).decode('utf-8')


def swift_block(text, at):
    """From `at` to the brace closing the first block that opens after it,
    outside comments and string literals."""
    index, depth, opened = at, 0, False
    while index < len(text):
        if text.startswith('//', index):
            index = text.find('\n', index)
            if index < 0:
                break
            continue
        if text.startswith('/*', index):
            index = text.index('*/', index) + 2
            continue
        if text[index] == '"':
            index += 1
            while text[index] != '"':
                index += 2 if text[index] == '\\' else 1
        elif text[index] == '{':
            depth, opened = depth + 1, True
        elif text[index] == '}':
            depth -= 1
            if opened and depth == 0:
                return text[at:index + 1]
        index += 1
    return ''


def block(text, marker):
    at = text.find(marker)
    if at < 0:
        print(f'FAIL: {marker!r} is not where it was')
        raise SystemExit(1)
    return swift_block(text, at)


def build(work, name, swift, header, objc=None, links=()):
    """Compile `swift` with `header` bridged; returns the executable or None."""
    (work / (name + '.h')).write_text(header)
    # main.swift, so that its top-level code stays the entry point beside the
    # second file.
    (work / (name + '-src')).mkdir(exist_ok=True)
    (work / (name + '-src') / 'main.swift').write_text(swift)
    objects = list(links)
    if objc:
        (work / (name + '.m')).write_text(objc)
        built = subprocess.run(['xcrun', 'clang', '-c', '-fobjc-arc', '-I', str(root / 'Horos/Sources'),
                                str(work / (name + '.m')), '-o', str(work / (name + '.o'))],
                               capture_output=True, text=True)
        if built.returncode != 0:
            print(f'FAIL: {name} doubles do not build: ' + built.stderr[-2000:])
            return None
        objects.append(str(work / (name + '.o')))
    built = subprocess.run(['xcrun', 'swiftc', '-module-name', name, '-import-objc-header', str(work / (name + '.h')),
                            '-Xcc', '-I' + str(root / 'Horos/Sources'), str(work / (name + '-src') / 'main.swift'),
                            # The main-actor callbacks the plugin code uses.
                            str(root / 'Horos/Sources/MainActorCallbacks.swift')] + objects
                           + ['-o', str(work / name)], capture_output=True, text=True)
    if built.returncode != 0:
        print(f'FAIL: {name} does not build: ' + built.stderr[-3000:])
        return None
    return work / name


def run(executable):
    if executable is None:
        return 1
    result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=60)
    output = (result.stdout + result.stderr).strip()
    if output:
        print(output)
    return 0 if result.returncode == 0 else 1


manager = source('PluginManager.swift')
controller = source('PluginManagerController.swift')
viewer_fusion = source('ViewerFusion.swift')
failures = 0

# ---------------------------------------------------------------- 1 and 2

registry = block(manager, 'fileprivate enum Registry {')
objc_helpers = block(manager, 'fileprivate enum ObjC {')
set_menus = block(manager, '@objc(setMenus::::)')
former_menus = block(manager, '    private class func addFormerPluginMenuItems(')
filter_lookup = block(manager, '    class func filter(in bundle:')
availability = block(manager, '@objc public class func availabilities()')
offered = block(manager, '    public class func offeredAvailabilities()')
move = block(manager, '@objc(changeAvailabilityOfPluginWithName:to:)')
# Exercise the folder selection only. Finish before the first filesystem call.
delete = block(manager, '@objc(deletePluginWithName:availability:isActive:)')
delete = delete[:delete.index('        let pluginURL = ')] + '        return path\n        #endif\n    }'
sort_menu = block(manager, '@objc(sortMenu:)')
fusion_sheet = '\n'.join(block(viewer_fusion, marker) for marker in (
    '    static func fusionCommands(in menu', '    static func prepareFusionCommands(in menu', '    func blendingSheetDidEnd('))
if 'ViewerFusion.prepareFusionCommands(in: fusionPlugins, target: viewer,' not in block(viewer_fusion, '    func completeDragOperation('):
    print('FAIL: the fusion sheet does not prepare the commands of its menu')
    raise SystemExit(1)
no_plugins_at = manager.find('@objc(noPlugins:)')
no_plugins = manager[no_plugins_at:manager.index('{', no_plugins_at)] + '{ noPluginsCalls += 1 }'
if no_plugins_at < 0:
    print('FAIL: -noPlugins: is not where it was')
    raise SystemExit(1)
if 'forKey: "pluginType"' in manager:
    print('FAIL: PluginManager.swift reads pluginType itself, not through LegacyPluginDeclaration')
    raise SystemExit(1)

filters_objc = r'''
#import <Foundation/Foundation.h>
#import "HorosObjCException.h"
// What a plugin's principal class is to the loader: +filter and -filterImage:.
@interface SyntheticFilter : NSObject
+ (id)filter;
- (long)filterImage:(NSString *)menuName;
@end
'''
filters_impl = r'''
#import "roles.h"
@implementation SyntheticFilter
+ (id)filter { return [self new]; }
- (long)filterImage:(NSString *)menuName { return 0; }
@end
'''

roles_swift = r'''
import Cocoa

var noPluginsCalls = 0

REGISTRY
OBJC

// The database window that answers Database and Report items: none in this process.
enum NativeFilterMenus { static func addItems(for plugins: NSMutableDictionary, filtersMenu: NSMenu, roisMenu: NSMenu) {} }
enum MenuShortcutCatalog { static func applyStoredAssignments(to menus: [NSMenu]) {} }

@objc(PluginManager) final class PluginManager: NSObject {
    @objc(startProtectForCrashWithFilter:) class func startProtectForCrash(withFilter filter: Any!) {}
    class func startProtectForCrash(withFilter filter: Any!, phase: PluginCrashMarker.Phase) {}
    @objc(startProtectForCrashWithPath:) class func startProtectForCrash(withPath path: String!) {}
    @objc class func endProtectForCrash() {}
    // The commands of plugins of the API version 1 are tested apart.
    class func addIsiXPluginMenuItems(_ filtersMenu: NSMenu?, _ roisMenu: NSMenu?, _ othersMenu: NSMenu?, _ dbMenu: NSMenu?,
                                      _ reportMenu: NSMenu?) {}
    // The Report menu belongs to the application's own Plugins menu, which this host does not build.
    class func reportMenu(beside menu: NSMenu?) -> NSMenu? { nil }
    class func fusionPluginsMenu() -> NSMenu! { Registry.fusionPluginsMenu }
    private class func databaseWindow() -> AnyObject? { nil }

FORMERMENUS

    FILTERLOOKUP

    static var active = ["/user", "/system", "/bundle"]
    static var inactive = ["/disabled/user", "/disabled/system", "/disabled/bundle"]
    static var source = "/user"
    static var destination: String?
    class func activeDirectories() -> [Any]! { active }
    class func inactiveDirectories() -> [Any]! { inactive }
    class func pluginToManage(_ name: String, in folders: [String]) -> String? {
        folders.contains(source) ? source + "/" + name : nil
    }
    class func movePlugin(fromPath: String, toPath: String) -> Bool { destination = toPath; return false }
    class func askForRestartAfterPluginChanges() { fatalError("no file was moved") }
    class func noteDeletion(ofPluginAt path: String, identifier: String?) { fatalError("no plugin was deleted") }

    AVAILABILITYMETHODS

    SORTMENU

    SETMENUS

    NOPLUGINS
}

// The viewer the fusion sheet belongs to: it notes what it is asked to run.
final class FusionViewer: NSObject {
    var horos_blendedWindow: NSObject?
    var ran: [(plugin: Bundle?, title: String)] = []
    var code = 0
    func clear8bitRepresentations() {}
    func executeFilter(from name: String!) { ran.append((nil, name)) }
    func executeFilter(from bundle: Bundle!, title: String!) { ran.append((bundle, title)) }
    @objc(endBlendingType:) func endBlendingType(_ sender: NSMenuItem) { code = sender.tag }
}
final class ViewerFusion {
    let viewer = FusionViewer()
    var blended: [Int32] = []
    func blend(withViewer other: NSObject?, blendingType: Int32) { blended.append(blendingType) }

    FUSIONSHEET
}

Registry.pluginsBundleDictionnary = NSMutableDictionary()
Registry.plugins = NSMutableDictionary()
Registry.pluginsDict = NSMutableDictionary()
Registry.fileFormatPlugins = NSMutableDictionary()
Registry.preProcessPlugins = NSMutableArray(capacity: 0)
Registry.reportPlugins = NSMutableDictionary()
Registry.pluginsNames = NSMutableDictionary()
Registry.fusionPlugins = NSMutableArray(capacity: 0)
Registry.fusionPluginsMenu = NSMenu(title: "")
Registry.fusionPluginsMenu!.insertItem(withTitle: "Select a fusion plug-in", action: nil, keyEquivalent: "", at: 0)

var failed = 0
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failed += 1 }
}

let filters = NSMenu(title: "Filters"), rois = NSMenu(title: "ROIs"), others = NSMenu(title: "Others"), database = NSMenu(title: "Database")
PluginManager.setMenus(filters, rois, others, database)

// "No plugins available for this menu": the ROI and database menus are empty.
for menu in [rois, database] {
    guard let placeholder = menu.items.first, menu.items.count == 1 else {
        check(false, "the \(menu.title) menu has \(menu.items.count) items, not the one placeholder"); continue
    }
    let target = placeholder.target as AnyObject?
    let action = placeholder.action ?? NSSelectorFromString("none")
    check(target?.responds(to: action) == true,
          "the \(menu.title) menu's \"\(placeholder.title)\" item targets \(String(describing: target)), which does not answer \(NSStringFromSelector(action))")
    if target?.responds(to: action) == true {
        let before = noPluginsCalls
        _ = target?.perform(action, with: placeholder)
        check(noPluginsCalls == before + 1, "choosing the \(menu.title) menu's placeholder does not reach -noPlugins:")
    }
}

let noFusion = Registry.fusionPluginsMenu?.items.map(\.title) ?? []
PluginManager.setMenus(filters, rois, others, database)
check(noFusion == ["No plugins available for this menu"] && Registry.fusionPluginsMenu?.items.map(\.title) == noFusion && Registry.fusionPlugins?.count == 0,
      "without a fusion plugin the menu says so, once: \(noFusion), then \(Registry.fusionPluginsMenu?.items.map(\.title) ?? [])")

// Plugins made for Horos or OsiriX: their items, from their Info.plist.
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("horos-roles-" + UUID().uuidString)
defer { try? FileManager.default.removeItem(at: folder) }
func former(_ name: String, _ info: [String: Any]) -> Bundle {
    let url = folder.appendingPathComponent(name + ".horosplugin")
    try! FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    var plist = info
    plist["CFBundleExecutable"] = name
    try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url.appendingPathComponent("Contents/Info.plist"))
    return Bundle(url: url)!
}
let declared: [(String, [String: Any])] = [
    ("Filter", ["pluginType": "imageFilter", "MenuTitles": ["Filter Item"]]),
    ("Tool", ["pluginType": "roiTool", "MenuTitles": ["Tool Item"]]),
    ("Fusion", ["pluginType": "fusionFilter", "MenuTitles": ["Fusion Item"]]),
    ("Data", ["pluginType": "Database", "MenuTitles": ["Data Item"]]),
    ("Report", ["pluginType": "Report", "MenuTitles": ["Report Item"]]),
    ("Several", ["pluginType": "imageFilter", "MenuTitles": ["One", "(-", "Two"]]),
    ("Mixed", ["pluginType": "roiTool", "MenuTitles": [["title": "Start"], "(-", "Middle", "-", ["title": "Settings"]] as [Any],
               "ToolbarNames": ["Start", "Bar"]]),
    ("OtherTool", ["pluginType": "roiTool", "MenuTitles": [["title": "Settings"]]]),
    ("OnlySeparator", ["pluginType": "imageFilter", "MenuTitles": ["-"], "ToolbarNames": ["Bar2"]]),
]
let dict = NSMutableDictionary()
var owners: [String: SyntheticFilter] = [:]
for (name, info) in declared {
    let bundle = former(name, info)
    let filter = SyntheticFilter()
    owners[name] = filter
    guard case .filter(let titles) = LegacyPluginDeclaration(info: info).registration(answersFilterImage: true) else {
        check(false, "missing filter registration for \(name)"); continue
    }
    var entries = Registry.value(\.formerFilters)
    entries[bundle] = (filter, Set(titles))
    Registry.set(\.formerFilters, entries)
    for title in titles {
        dict[title] = bundle
        Registry.change(\.plugins) { $0?[title] = filter }
    }
}
Registry.pluginsDict = dict
Registry.fusionPlugins = NSMutableArray(capacity: 0)
PluginManager.setMenus(filters, rois, others, database)
func item(_ menu: NSMenu?, _ title: String) -> NSMenuItem? { menu?.items.first { $0.title == title } }
check(item(filters, "Filter Item")?.action == NSSelectorFromString("executeFilter:") && item(filters, "Filter Item")?.target == nil,
      "an imageFilter item goes to the image filters and sends -executeFilter: to the viewer")
check(item(rois, "Tool Item")?.action == NSSelectorFromString("executeFilter:"), "a roiTool item goes to the ROI tools")
check(item(Registry.fusionPluginsMenu, "Fusion Item")?.action == NSSelectorFromString("endBlendingType:")
      && (Registry.fusionPlugins as? [String]) == ["Fusion Item"], "a fusionFilter item goes to the fusion menu and its list")
check(item(database, "Data Item")?.action == NSSelectorFromString("executeFilterDB:"), "a Database item goes to the database menu")
check(item(others, "Report Item")?.action == NSSelectorFromString("executeFilterDB:"), "a Report item goes to the other menu and needs no viewer")
let several = item(filters, "Several")?.submenu
check(several?.items.map(\.title) == ["One", "", "Two"] && several?.items[1].isSeparatorItem == true
      && (item(filters, "Several")?.representedObject as? Bundle)?.bundleURL.lastPathComponent == "Several.horosplugin",
      "a plugin with several items has a submenu named after its executable: \(several?.items.map(\.title) ?? [])")
check(item(rois, "No plugins available for this menu") == nil && item(database, "No plugins available for this menu") == nil,
      "a menu with a plugin's item has no placeholder")
let mixed = item(rois, "Mixed")?.submenu
check(mixed?.items.map(\.title) == ["Start", "", "Middle", "", "Settings"] &&
      mixed?.items.map(\.isSeparatorItem) == [false, true, false, true, false],
      "mixed declarations keep the original command order and both separators")
check(item(filters, "-") == nil && item(filters, "(-") == nil && item(filters, "OnlySeparator") == nil &&
      PluginManager.filter(in: nil, title: "-") == nil && PluginManager.filter(in: nil, title: "(-") == nil,
      "separators cannot be invoked, even when they are the only menu entry")
for (menu, name) in [(mixed, "Mixed"), (rois, "OtherTool")] {
    guard let action = item(menu, "Settings"), let bundle = action.representedObject as? Bundle,
          let filter = PluginManager.filter(in: bundle, title: action.title) as? SyntheticFilter else {
        check(false, "missing action owner for \(name)"); continue
    }
    check(filter === owners[name], "duplicate title selected another plugin's filter")
    check(PluginManager.filter(in: bundle, title: "Data Item") == nil, "a bundle cannot invoke an unrelated command")
}
check(PluginManager.filter(in: nil, title: "Settings") as? SyntheticFilter === owners["OtherTool"] &&
      PluginManager.filter(in: nil, title: "Bar") as? SyntheticFilter === owners["Mixed"],
      "string and toolbar calls keep their unqualified lookup")

// The fusion sheet, after the menus were built several times: one item per
// command, and each runs itself, also in a submenu, after one, and when another
// plugin has a command of the same title.
let fusionMenu = Registry.fusionPluginsMenu
let fusions: [(String, [String])] = [("Many", ["First", "(-", "Second", "Settings"]), ("Angio", ["Subtraction Angio-CT"]), ("Late", ["Settings"]), ("More", ["Third", "Fourth"])]
var expected: [String: Set<String>] = ["Fusion": ["Fusion Item"]]
for (name, titles) in fusions {
    var entries = Registry.value(\.formerFilters)
    let commands = titles.filter { $0 != "(-" }
    entries[former(name, ["pluginType": "fusionFilter", "MenuTitles": titles])] = (SyntheticFilter(), Set(commands))
    Registry.set(\.formerFilters, entries)
    expected[name] = Set(commands)
}
for _ in 0..<3 { PluginManager.setMenus(filters, rois, others, database) }
let commands = ViewerFusion.fusionCommands(in: fusionMenu)
check(fusionMenu === Registry.fusionPluginsMenu && fusionMenu?.items.first?.title == "Select a fusion plug-in" && fusionMenu?.numberOfItems == 6,
      "the fusion menu keeps its heading and one item per plugin: \(fusionMenu?.items.map(\.title) ?? [])")
check(commands.count == 8 && (Registry.fusionPlugins as? [String]) == commands.map(\.title),
      "one item per fusion command, in the menu and in the list: \(Registry.fusionPlugins ?? [])")
let sheet = ViewerFusion()
ViewerFusion.prepareFusionCommands(in: fusionMenu, target: sheet.viewer, action: #selector(FusionViewer.endBlendingType(_:)))
func choose(_ item: NSMenuItem) {
    sheet.viewer.code = 99
    _ = (item.target as? NSObject)?.perform(item.action, with: item)
    sheet.blendingSheetDidEnd(nil, returnCode: Int32(sheet.viewer.code), contextInfo: nil)
}
if let heading = fusionMenu?.items.first { choose(heading) }
check(sheet.viewer.code == 0 && sheet.viewer.ran.isEmpty && sheet.blended.isEmpty, "the heading runs nothing")
var ran: [String: Set<String>] = [:]
for command in commands {
    sheet.viewer.ran = []
    sheet.blended = []
    choose(command)
    let owner = (command.representedObject as? Bundle)?.bundleURL.deletingPathExtension().lastPathComponent ?? "none"
    if command.title == "Subtraction Angio-CT" {
        check(sheet.blended == [9] && sheet.viewer.ran.isEmpty, "the angiographic subtraction is the application's own")
    } else {
        check(sheet.viewer.ran.count == 1 && sheet.blended.isEmpty && sheet.viewer.ran.first?.title == command.title
              && sheet.viewer.ran.first?.plugin === command.representedObject as? Bundle,
              "\(command.title) of \(owner) ran \(sheet.viewer.ran.map(\.title))")
    }
    ran[owner, default: []].insert(command.title)
}
check(ran == expected, "every fusion command can be chosen: \(ran)")

let labels = PluginManager.availabilities() as! [String]
let name = "Test.horosplugin"
func destination(_ label: String) -> String? {
    PluginManager.destination = nil
    PluginManager.changeAvailabilityOfPlugin(withName: name, to: label)
    return PluginManager.destination
}
func selected(_ label: String?, active: Bool) -> String? {
    PluginManager.deletePlugin(withName: name, availability: label, isActive: active)
}
check(destination(labels[1]) == "/system/" + name, "an active plugin moves to the active system folder")
check(destination(labels[2]) == nil && destination("Unknown") == nil, "no move into the app or an unknown location")
check(selected(labels[0], active: true) == "/user/" + name && selected(labels[0], active: false) == nil,
      "deletion selects only the requested activation state")
check(selected("Unknown", active: true) == nil, "unknown deletion label refused")
PluginManager.source = "/disabled/user"
check(destination(labels[1]) == "/disabled/system/" + name, "a disabled plugin moves to the disabled system folder")
PluginManager.source = "/disabled/bundle"
check(selected(labels[2], active: false) == "/disabled/bundle/" + name,
      "an old installation inside the app can still be selected")
PluginManager.source = "/disabled/user"
PluginManager.inactive = ["/disabled/user"]
check(destination(labels[1]) == nil && selected(labels[1], active: false) == nil,
      "a label with no corresponding folder is refused by both operations")
check(selected(nil, active: true) == "/disabled/user/" + name, "a call without a label checks both sets of folders")
if failed > 0 { exit(1) }
'''

# ---------------------------------------------------------------- the update download

download_plugin = block(controller, 'private func downloadPlugin(from downloadURL: String?)')
download_swift = r'''
import Foundation
var destinations: [String] = []
final class NSURLDownload: NSObject {
    init(request: URLRequest, delegate: NSObject) { super.init() }
    func setDestination(_ path: String, allowOverwrite: Bool) { destinations.append(path) }
}
extension FileManager { func tmpDirPath() -> String { "/tmp/synthetic-plugins" } }
extension Thread { var status: String? { get { nil } set {} } }
final class ThreadsManager {
    static func `default`() -> ThreadsManager { ThreadsManager() }
    func addThreadAndStart(_ thread: Thread) {} // no app thread is started
}
final class DownloadController: NSObject {
    let downloadingPlugins = NSMutableDictionary()
    static func request(forURLString string: String?) -> URLRequest { URLRequest(url: URL(string: string!)!) }
    @objc nonisolated func fakeThread(_ object: Any?) {}
DOWNLOAD
    func exercise(_ string: String) { downloadPlugin(from: string) }
}
let downloader = DownloadController()
downloader.exercise("https://example.invalid/package%20%2B%2520.zip?ticket=%2F#fragment")
downloader.exercise("https://example.invalid/%E6%97%A5%E6%9C%AC.zip")
precondition(destinations == ["/tmp/synthetic-plugins/package +%20.zip", "/tmp/synthetic-plugins/日本.zip"])
downloader.exercise("https://example.invalid/%2e%2e")
downloader.exercise("https://example.invalid/a%2Fb.zip")
downloader.exercise("https://example.invalid/folder/")
precondition(destinations.count == 2)
print("PASS: actual plugin download uses one decoded path segment, excludes query/fragment and rejects directory escapes")
'''
# The transport is now URLSession. Compile its actual production helper;
# filename checks use loopback port 1 (no external server or real package),
# then cancel the disposable transfers. UI/activity recording stays a double.
if 'private final class PluginPackageDownload:' in controller:
    # The class alone: the file goes on past it, to an #endif.
    package_helper = '\n'.join(block(controller, marker) for marker in (
        'private final class PluginPackageDownload:', 'private final class PluginDownloadActivity:'))
    download_swift = r'''
import AppKit
import Synchronization
extension FileManager { func tmpDirPath() -> String { "/tmp/synthetic-plugins" } }
extension Thread {
    var status: String? { get { nil } set {} }
    var supportsCancel: Bool { get { false } set {} }
}
final class ThreadsManager {
    static func `default`() -> ThreadsManager { ThreadsManager() }
    func addThreadAndStart(_ thread: Thread) {} // no app activity thread
}
@MainActor final class DownloadController: NSObject {
    private nonisolated let downloadingPlugins = Mutex<[String: PluginPackageDownload]>([:])
    @objc nonisolated func fakeThread(_ object: Any?) {}
    let downloadStatusTextField: NSTextField? = nil
    func statusControls(forPath path: String) -> (NSTextField?, NSProgressIndicator?) { (nil, nil) }
    private func finishDownload(_ download: PluginPackageDownload, atPath path: String, error: Error?) {}
DOWNLOAD
    func exercise(_ string: String) { downloadPlugin(from: string) }
    var paths: [String] { downloadingPlugins.withLock { Array($0.keys).sorted() } }
    func cancelAll() {
        let downloads = downloadingPlugins.withLock { value in
            let pending = Array(value.values); value.removeAll(); return pending
        }
        for download in downloads { download.cancel() }
    }
}
HELPER
MainActor.assumeIsolated {
    let downloader = DownloadController()
    defer { downloader.cancelAll() }
    downloader.exercise("https://127.0.0.1:1/package%20%2B%2520.zip?ticket=%2F#fragment")
    downloader.exercise("https://127.0.0.1:1/%E6%97%A5%E6%9C%AC.zip")
    let expected = ["/tmp/synthetic-plugins/package +%20.zip", "/tmp/synthetic-plugins/日本.zip"].sorted()
    precondition(downloader.paths == expected)
    downloader.exercise("https://127.0.0.1:1/%2e%2e")
    downloader.exercise("https://127.0.0.1:1/a%2Fb.zip")
    downloader.exercise("https://127.0.0.1:1/folder/")
    precondition(downloader.paths == expected)
    print("PASS: actual plugin download uses one decoded path segment, excludes query/fragment and rejects directory escapes")
}
'''.replace('HELPER', package_helper)

with tempfile.TemporaryDirectory(prefix='horos-plugin-roles-') as temporary:
    work = Path(temporary)

    exception = subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(root / 'Horos/Sources'),
                                str(root / 'Horos/Sources/HorosObjCException.m'), '-o', str(work / 'exception.o')],
                               capture_output=True, text=True)
    if exception.returncode != 0:
        print('FAIL: HorosObjCException does not build: ' + exception.stderr[-2000:])
        raise SystemExit(1)

    code = (roles_swift.replace('REGISTRY', registry).replace('OBJC', objc_helpers, 1).replace('FILTERLOOKUP', filter_lookup)
            .replace('AVAILABILITYMETHODS', '\n'.join([availability, offered, move, delete]))
            .replace('SORTMENU', sort_menu).replace('FUSIONSHEET', fusion_sheet).replace('FORMERMENUS', former_menus).replace('SETMENUS', set_menus).replace('NOPLUGINS', no_plugins))
            
    module = [str(path) for path in sorted((root / 'Modules/IsiXPluginLoading/Sources').glob('*.swift'))]
    status = run(build(work, 'roles', code, filters_objc, filters_impl, [str(work / 'exception.o')] + module))
    if status == 0:
        print('PASS: plugin menus, owner-specific command lookup, empty menus and availability folder selection')
    failures += status

    status = run(build(work, 'download', download_swift.replace('DOWNLOAD', download_plugin),
                       '#import <Foundation/Foundation.h>\n'))
    failures += status

# ---------------------------------------------------------------- 4

dead = [code for code in ('@objc(releaseInstanciedObjectsOfClass:)', 'releaseInstanciedObjects(',
                          '@objc(unloadPluginBundle:)', 'unloadPluginBundle(')
        if code in manager]
if dead or '@objc(unloadPluginWithName:)' not in manager:
    print('FAIL: ' + (f'dead code remains: {", ".join(dead)}' if dead else '+unloadPluginWithName:, which plugins may call, is gone'))
    failures += 1
else:
    print('PASS: +releaseInstanciedObjectsOfClass: and +unloadPluginBundle: are gone; +unloadPluginWithName: stays')

raise SystemExit(1 if failures else 0)
