#!/usr/bin/env python3
"""An isolated development launch leaves the user's plugins alone.

The isolated launches (`tools/native_app.py`, `script/build_and_run.sh`) kept
their own database, listener and updates, and still loaded the plugins of
whoever ran them from the user's plugins folder in Application Support. Stopping
the development app while one loaded left the marker naming it beside that folder,
and the next launch offered, as its default button, to move the user's real
plugin to the disabled folder.

`-IsolatedPluginsFolder <folder>`, honoured only by the development bundle
identifier, stands that folder in for the user's and the computer's plugins
folders, and puts the marker there too; `--LoadPlugin <bundle>` still loads a
given plugin, version 1 or made for Horos or OsiriX. Checked here with the
production `+discoverPlugins`, its folder helpers, the crash marker, the loader
entry, the version 1 and the former loaders and `+pluginsList`, compiled from
PluginManager.swift and PluginManager+IsiXPlugins.swift into a probe bundle
with the development identifier or the released one; only IsiXPluginHost, which runs a version 1
plugin, is a stand-in that records what it is asked to load and the marker at
that moment. The probe runs with a temporary home that holds, in
Application Support/IsiX/Plugins, one plugin of each supported format, with
a marker left behind naming the version 1 one in the recovery scenarios.
Application Support/Horos and Application Support/Horos App hold other plugins.
Only plugins in IsiX are discovered and listed. The probe records every folder
listed and every existence check, and refuses listings outside the temporary folder, so the real /Library
folders are never enumerated. The real home is never used.

Symbolic links in the plugins folders, which a user or an installer leaves to
keep one copy of a plugin, are discovered with the rest: a link to a bundle
that is gone, with a plugin's name or without, and links that lead back to one
another, leave the other plugins of the folder loading, and the row of one with
a plugin's name says why; a bundle reached by two entries, in one folder or in
the user's and the computer's, loads once, with no alert; a link whose own name
is not a plugin's loads nothing, as the plugins list shows nothing for it. A
launch after the single offer was answered offers, once, the higher version
the Horos folder has of a plugin of IsiX, and loads it in that launch.

`<git revision>` as an optional argument reads the sources from that revision:
before the fix the isolated launch lists the home's plugins folder, reads its
marker and loads the plugin there. IsiXStorage is always the working tree's;
the import prompt is too when the revision's does not know every reason the
module gives. With a revision before discovery passed over the entries that
lead nowhere, a link to nothing stops its folder with an exception, a bundle
reached twice reads Blocked, and a link with no extension loads.
"""
from pathlib import Path
import json
import plistlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
sys.path.insert(0, str(Path(__file__).resolve().parent))
from isix_modules import module_flags  # noqa: E402
import process_graph_stand_in  # noqa: E402

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
DEVELOPMENT = 'thalesmms.isis.workstation.local-development'
RELEASE = 'thalesmms.isis.workstation'
failures = []


def read(path):
    """The file at `revision`, or in the working tree; Objective-C headers may be Latin-1."""
    data = subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']) if revision \
        else (root / path).read_bytes()
    return data.decode('latin1' if path.endswith(('.h', '.m')) else 'utf-8')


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


if shutil.which('xcrun') is None:
    sys.stderr.write('needs xcrun (Xcode command line tools)\n')
    sys.exit(2)

# The launchers pass the switch, pointing inside the test root.
native_app = read('tools/native_app.py')
namespace = {'__file__': str(root / 'tools/native_app.py'), '__name__': 'native_app_under_test'}
exec(compile(native_app, 'tools/native_app.py', 'exec'), namespace)
arguments = namespace['isolation_arguments'](Path('/isolated/root'))
if '-IsolatedPluginsFolder' not in arguments:
    failures.append('tools/native_app.py: isolation_arguments does not pass -IsolatedPluginsFolder')
else:
    folder = arguments[arguments.index('-IsolatedPluginsFolder') + 1]
    if not folder.startswith('/isolated/root/'):
        failures.append(f'tools/native_app.py: the isolated plugins folder {folder} is not inside the test root')
launcher = read('script/build_and_run.sh')
launch_arguments = re.search(r'^ARGS=\((.*)\)$', launcher, re.M)
if not launch_arguments or not re.search(r'-IsolatedPluginsFolder "\$TEST_ROOT/[^"]+"', launch_arguments.group(1)):
    failures.append('script/build_and_run.sh: ARGS does not pass -IsolatedPluginsFolder inside $TEST_ROOT')

# The production code, in slices the probe can compile.
source = read('Horos/Sources/PluginManager.swift')
startup = read('Horos/Sources/ApplicationLifecycle.swift')
if 'LegacySupportImportPrompt.offerPluginsIfNeeded()' not in startup[:startup.index('Once.pluginManager = PluginManager()')]:
    failures.append('startup does not offer the copy before plugin discovery')
section = source[source.index('    // MARK: directories'):source.index('    // MARK: activation')]
methods = [swift_block(source, source.index(anchor)) for anchor in (
    # Absent from the revisions whose discovery did not pass over such an entry.
    '    private class func reportEntryThatLeadsNowhere(',
    '@objc public class func crashMarkerPath()',
    '@objc(startProtectForCrashWithPath:)',
    '    private class func writeCrashMarker(forPluginAt',
    '@objc public class func endProtectForCrash()',
    '@objc(isPluginBundleSignatureValid:)',
    '@objc(loadPluginBundle:)',
    '    private class func registerFormerPlugin(',
    '@objc(loadHorosPluginAtPath:)',
    '@objc(loadOsiriXPluginAtPath:)',
    '@objc(loadPluginAtPath:)',
    '    private class func takePluginsOutOfApplication()',
    '    class func refusalBeforeOpening(bundleAt',
    '    class func recordNotLoaded(',
    '    private class func reportDuplicate(atPath',
    '    private class func folderRank(of folder',
    '@objc public class func discoverPlugins()',
    '    class func replaceInstalledPlugin(at installed',
    '    private class func folderChange()',
    '@objc(installPluginFromPath:)',
    '    struct Installation {',
    '    class func installPlugin(at path',
    '    private static func askForRestart(title',
    '    class func askForRestartAfterPluginChanges()',
    '@objc(movePluginFromPath:toPath:)',
    '@objc public class func pluginsList()',
    '@objc public class func availabilities()',
    '    public class func offeredAvailabilities()',
) if anchor in source]
v1 = read('Horos/Sources/PluginManager+IsiXPlugins.swift')
methods += [swift_block(v1, v1.index(anchor)) for anchor in (
    '@objc(loadIsiXPluginAtPath:)', '    class func isIsiXPluginCompatible(atPath', '    class func pluginInstallRefusal(atPath')]
# The Trash of the user who runs this is not the probe's: its own stands in.
methods = [method.replace('try FileManager.default.trashItem(at: $0, resultingItemURL: nil)', 'try probeTrash($0)') for method in methods]
# What the application does with plugins opened from the Finder or chosen with Install Plugin…
requests = read('Horos/Sources/ExternalRequestHandler.swift')
opening = swift_block(requests, requests.index('    func installPlugins(_ paths: [Any])'))
helpers = swift_block(source, source.index('fileprivate enum ObjC {'))
registry = '\n'.join(swift_block(source, source.index(anchor)) for anchor in ('fileprivate enum Registry {', 'fileprivate enum PluginSession {') if anchor in source)
header = read('Horos/Sources/PluginManager.h')
declarations = header[header.index('@class PluginManager;') + len('@class PluginManager;'):header.index('#elif __has_include("Horos-Swift.h")')]

# IsiXStorage, compiled from the working tree, now resolves aliases itself
# (the former NSString category's selectors); a stand-in is needed only with
# an IsiXStorage that does not.
storage = '\n'.join(p.read_text(encoding='utf-8') for p in sorted((root / 'Modules/IsiXStorage/Sources').rglob('*.swift')))
aliases = '' if '@objc(stringByResolvingAlias)' in storage else '''extension NSString {
    @objc(stringByResolvingAlias) func resolvingAlias() -> String! { return self.resolvingSymlinksInPath }
    @objc(stringByResolvingSymlinksAndAliases) func resolvingSymlinksAndAliases() -> String! { return self.resolvingSymlinksInPath }
}'''

bridge = '''#import <Foundation/Foundation.h>
#import "HorosObjCException.h"
#import "IsiXPluginExceptionGuard.h"
void _N2LogExceptionImpl(NSException *e, BOOL logStack, const char *pf);
void ProbeInstall(NSArray<NSString *> *allowedRoots);
NSArray<NSString *> *ProbeListed(void);
NSArray<NSString *> *ProbeChecked(void);
NSArray<NSString *> *ProbeRefused(void);
''' + declarations

recorder = r'''#import <Foundation/Foundation.h>
#import <objc/runtime.h>

void _N2LogExceptionImpl(NSException *e, BOOL logStack, const char *pf) { NSLog(@"%s: %@", pf, e); }

static NSMutableArray *listed, *checked, *refused;
static NSArray *allowed;
static IMP contentsIMP, existsIMP, existsDirectoryIMP;

static BOOL permitted(NSString *path) {
    for (NSString *prefix in allowed) if ([path hasPrefix:prefix]) return YES;
    return NO;
}

static NSArray *contents(id self, SEL _cmd, NSString *path, NSError **error) {
    [listed addObject:path ?: @"(nil)"];
    if (!path || !permitted(path)) {
        // Outside the temporary folder: recorded, never enumerated.
        [refused addObject:path ?: @"(nil)"];
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadNoSuchFileError userInfo:nil];
        return nil;
    }
    return ((NSArray *(*)(id, SEL, NSString *, NSError **))contentsIMP)(self, _cmd, path, error);
}

static BOOL exists(id self, SEL _cmd, NSString *path) {
    [checked addObject:path ?: @"(nil)"];
    return ((BOOL (*)(id, SEL, NSString *))existsIMP)(self, _cmd, path);
}

static BOOL existsDirectory(id self, SEL _cmd, NSString *path, BOOL *directory) {
    [checked addObject:path ?: @"(nil)"];
    return ((BOOL (*)(id, SEL, NSString *, BOOL *))existsDirectoryIMP)(self, _cmd, path, directory);
}

void ProbeInstall(NSArray<NSString *> *allowedRoots) {
    listed = [NSMutableArray new]; checked = [NSMutableArray new]; refused = [NSMutableArray new];
    allowed = [allowedRoots copy];
    Class manager = [NSFileManager class];
    contentsIMP = method_setImplementation(class_getInstanceMethod(manager, @selector(contentsOfDirectoryAtPath:error:)), (IMP)contents);
    existsIMP = method_setImplementation(class_getInstanceMethod(manager, @selector(fileExistsAtPath:)), (IMP)exists);
    existsDirectoryIMP = method_setImplementation(class_getInstanceMethod(manager, @selector(fileExistsAtPath:isDirectory:)), (IMP)existsDirectory);
}

NSArray<NSString *> *ProbeListed(void) { return [[listed copy] autorelease]; }
NSArray<NSString *> *ProbeChecked(void) { return [[checked copy] autorelease]; }
NSArray<NSString *> *ProbeRefused(void) { return [[refused copy] autorelease]; }
'''

program = r'''
import AppKit
import IsiXPluginLoading
import IsiXPreferences
import IsiXStorage
import Synchronization

REGISTRY

HELPERS

var alerts: [String] = []
var alertMessages: [String] = []
let probeTrashFolder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Trash")
func probeTrash(_ item: URL) throws {
    if ProcessInfo.processInfo.arguments.contains("--ProbeTrashRefuses") { throw CocoaError(.fileWriteNoPermission) }
    try FileManager.default.createDirectory(at: probeTrashFolder, withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: item, to: probeTrashFolder.appendingPathComponent(item.lastPathComponent))
}
var alertButtons: [[String]] = []

ALIASES
// What the host says of an exception that escaped a plugin; the real one
// (IsiXPluginCommandGuard.swift) needs the plugin kit.
struct IsiXPluginException: CustomStringConvertible {
    let description: String
    init(_ error: NSError) { description = error.localizedDescription }
}
func onMainActorSync<Result>(_ body: @MainActor @Sendable () throws -> Result) rethrows -> Result {
    try MainActor.assumeIsolated { try body() }
}
// The import command shows its second sheet from the main run loop; the probe opens no window.
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) {}
func onMainRunLoopSync(_ body: @MainActor () -> Void) { MainActor.assumeIsolated { body() } }
// The plugin manager's window and the application's menus, rebuilt after an installation.
final class PluginManagerController: NSWindowController { @objc func refreshPluginList() {} }
@MainActor final class ProbeRequests {
    final class Controller { var menusBuiltAfter: [[String]] = []; @MainActor func installPluginMenus() { menusBuiltAfter.append(IsiXPluginHost.requested) } }
    let controller = Controller()
OPENING
}
// The end of a discovery hands what did not load to PluginsNotLoadedNotice,
// compiled as it is: it writes its record beside the plugins folders and keeps
// its alert for the end of the launch, which the probe records and never shows.
nonisolated(unsafe) var keptForLaunchEnd: [String] = []
@MainActor enum LaunchEnd {
    static func keeps(_ name: String, _ show: @escaping @MainActor @Sendable () -> Void) -> Bool {
        keptForLaunchEnd.append(name)
        return true
    }
}
final class BrowserController: NSObject {
    var pluginManagerController: NSWindowController? { nil }
}
// The notice reaches the browser through the process graph; the probe has none.
extension ProcessGraph {
    @MainActor var currentBrowser: BrowserController? { nil }
}
// The host that runs version 1 plugins: it records each bundle it is asked to
// load, and what the crash marker says at that moment, and loads nothing.
@MainActor final class IsiXPluginHost {
    static let shared = IsiXPluginHost()
    nonisolated(unsafe) static var requested: [String] = []
    nonisolated(unsafe) static var markerDuring: [String] = []
    struct Outcome {
        enum State { case loaded, incompatible, duplicate, failed }
        var state: State
        var reason: String
    }
    func loadPlugin(at url: URL) -> Outcome {
        if url.lastPathComponent == "QAFails.isixplugin" { return Outcome(state: .failed, reason: "It cannot start here.") }
        Self.requested.append(url.lastPathComponent)
        Self.markerDuring.append((try? String(contentsOfFile: PluginManager.crashMarkerPath(), encoding: .utf8)) ?? "")
        return Outcome(state: .loaded, reason: "")
    }
}
@objc(HorosArchitectureAudit) final class HorosArchitectureAudit: NSObject {
    @objc(pluginDiagnosisAtPath:) static func pluginDiagnosis(at path: String) -> String? { return nil }
}
@objc(DCMPix) final class DCMPix: NSObject {
    static var protected = false
    @objc static func isRunOsiriXInProtectedModeActivated() -> Bool { return protected }
    @objc static func setRunOsiriXInProtectedMode(_ value: Bool) { protected = value }
}
enum T2FitMapFilter { static func register(in plugins: NSMutableDictionary) {} }
final class T1FitMapFilter: NSObject { static let menuTitle = "T1 Fit Map" }
enum ROIEnhancementFilter { static func register(in plugins: NSMutableDictionary) {} }
// Every panel answers its alternate button: "Continue" for the marker left
// behind, so the probe never moves a plugin even in the temporary home.
enum HorosAlertPanel {
    static let defaultResponse = 1
    static let alternateResponse = 0
    static let otherResponse = -1
    @discardableResult static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        alertMessages.append(message)
        // The question before an installation is answered OK.
        alerts.append(title ?? ""); return title == "Plugins Installation" ? defaultResponse : NSAlertAlternateReturn
    }
    @discardableResult static func runInformational(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        alerts.append(title ?? "")
        alertMessages.append(message)
        alertButtons.append([defaultButton, alternateButton, otherButton].compactMap { $0 })
        // The default button also for the note of a plugin that was running a
        // command: there it keeps the plugin, and the alternate one disables it.
        // And the default button of what a later launch offers: Import.
        return title == "Copy plugins to IsiX?" || title == "IsiX DICOM Viewer did not quit normally"
            || title == "Import Plugins from Horos or OsiriX" ? defaultResponse : alternateResponse
    }
    @discardableResult static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        alertMessages.append(message)
        alerts.append(title ?? ""); return NSAlertAlternateReturn
    }
}
final class ProbeAuthentication {
    func authenticate(_ forCommands: [Any]?) -> Bool { return false }
    func executeCommand(_ command: String, withArgs arguments: [Any]?) -> Bool { return false }
}

@objc(PluginManager) final class PluginManager: NSObject {
    class func authentication() -> ProbeAuthentication? { return nil }
SECTION
METHODS
}

let temporary = ProcessInfo.processInfo.environment["PROBE_ALLOWED"]!.components(separatedBy: ":")
ProbeInstall(temporary)
// The type icons the Plugins window shows come from the application's assets.
for name in ["horosplugin", "osirixplugin"] { _ = NSImage(size: NSSize(width: 1, height: 1)).setName(name) }
guard temporary.contains(where: { NSHomeDirectory().hasPrefix($0) }) else {
    print("PROBE-ABORT home is not temporary: \(NSHomeDirectory())")
    exit(3)
}
// The plugin manager's Import Plugins from Horos or OsiriX command, without its
// window: the survey with the loader's own rules, the lines the sheet shows, and
// the copy, a newer version going through the installer that updates a plugin.
var importLines: [String: [String]] = [:]
if ProcessInfo.processInfo.arguments.contains("--ProbeImportAgain") {
    let again = LegacyPluginImport(userDomain: StorageLocations.runningUserDomain, systemDomain: StorageLocations.runningSystemDomain)
    let survey = again.survey(rules: LegacySupportImportPrompt.pluginRules)
    let lines = LegacySupportImportPrompt.lines(of: survey)
    importLines["additions"] = lines.additions
    importLines["leftOut"] = lines.leftOut
    let failed = try! again.add(survey.additions, rules: LegacySupportImportPrompt.pluginRules) { source, installed in
        try PluginManager.replaceInstalledPlugin(at: installed, with: source)
    }
    importLines["failed"] = LegacySupportImportPrompt.lines(of: LegacyPluginImport.Survey(skipped: failed)).leftOut
    // The installer refuses a bundle of the other format too, whoever hands it one.
    if let port = (try? FileManager.default.contentsOfDirectory(atPath: PluginManager.userActivePluginsDirectoryPath()))?.first(where: { $0 == "QAPort.isixplugin" }) {
        let installed = URL(fileURLWithPath: PluginManager.userActivePluginsDirectoryPath()).appendingPathComponent(port)
        let former = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Horos/Plugins/QAPort.horosplugin")
        do {
            try PluginManager.replaceInstalledPlugin(at: installed, with: former)
            importLines["refused"] = ["replaced"]
        } catch {
            importLines["refused"] = [error.localizedDescription]
        }
    }
    let afterwards = again.survey(rules: LegacySupportImportPrompt.pluginRules)
    importLines["additionsAfterwards"] = LegacySupportImportPrompt.lines(of: afterwards).additions
}
if ProcessInfo.processInfo.arguments.contains("--ProbeCopyLegacyPlugins") {
    MainActor.assumeIsolated {
        LegacySupportImportPrompt.offerPluginsIfNeeded()
        LegacySupportImportPrompt.offerPluginsIfNeeded()
    }
}
// A plugin installed from a file in an earlier run: what follows is the next launch.
if let at = ProcessInfo.processInfo.arguments.firstIndex(of: "--ProbeInstall") {
    PluginManager.installPlugin(fromPath: ProcessInfo.processInfo.arguments[at + 1])
}
let installMessages = alertMessages
alertMessages = []
alerts.removeAll { _ in ProcessInfo.processInfo.arguments.contains("--ProbeInstall") }
PluginManager.discoverPlugins()
// Plugins opened in this session, after the launch loaded its own.
var opened: [String: Any] = [:]
if ProcessInfo.processInfo.arguments.contains("--ProbeOpen") {
    let arguments = ProcessInfo.processInfo.arguments
    if let at = arguments.firstIndex(of: "--ProbeDeleteFirst") {
        try! FileManager.default.removeItem(atPath: (PluginManager.userActivePluginsDirectoryPath() as NSString).appendingPathComponent(arguments[at + 1]))
    }
    let before = (alerts.count, alertMessages.count, IsiXPluginHost.requested.count)
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let requests = ProbeRequests()
        requests.installPlugins(arguments.indices.filter { arguments[$0] == "--ProbeOpen" }.map { arguments[$0 + 1] })
        opened["menus"] = requests.controller.menusBuiltAfter.map { Array($0.dropFirst(before.2)) }
    }
    opened["alerts"] = Array(alerts.dropFirst(before.0))
    opened["messages"] = Array(alertMessages.dropFirst(before.1))
}
let rows = (PluginManager.pluginsList() ?? []).compactMap { $0 as? NSDictionary }
let listedPlugins = rows.compactMap { $0["name"] as? String }
let listedFolders = ProbeListed(), checkedPaths = ProbeChecked()
let marker = PluginManager.crashMarkerPath()!
PluginManager.startProtectForCrash(withPath: "probe")
let markerWritten = FileManager.default.fileExists(atPath: marker)
PluginManager.endProtectForCrash()
// What the loader was asked to do with the home's plugin and the given one.
let arguments = ProcessInfo.processInfo.arguments
let givenPaths = arguments.indices.filter { arguments[$0] == "--LoadPlugin" }.map { arguments[$0 + 1] }
let given = givenPaths.first { $0.hasSuffix(".isixplugin") } ?? ""
let support = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support")
let homePlugin = support + "/IsiX/Plugins/QAVersion1.isixplugin"
let givenFormer = givenPaths.first { $0.hasSuffix(".horosplugin") } ?? ""
func outcome(_ path: String) -> String {
    return PluginManagerCAPILoadOutcome((path as NSString).resolvingSymlinksInPath, true)["loadState"] as? String ?? ""
}
let report: [String: Any] = [
    "home": NSHomeDirectory(),
    "protected": DCMPix.isRunOsiriXInProtectedModeActivated(),
    "outcomes": ["home": outcome(homePlugin), "given": outcome(given), "givenFormer": outcome(givenFormer)],
    "bundle": Bundle.main.bundleIdentifier ?? "",
    "alerts": alerts,
    "alertButtons": alertButtons,
    "installMessages": installMessages,
    "opened": opened,
    "keptForLaunchEnd": keptForLaunchEnd,
    // The bundles the launch did not load, as the record beside the plugins folders keeps them.
    "notLoadedRecord": PluginsNotLoadedNotice.notice.recorded().map { "\(($0.key as NSString).lastPathComponent) \($0.value)" }.sorted(),
    "protectedModeAlert": ProtectedMode.alertMessage,
    "listed": listedFolders,
    "checked": checkedPaths,
    "refused": ProbeRefused(),
    "loaded": IsiXPluginHost.requested,
    "markerDuring": IsiXPluginHost.markerDuring,
    "marker": marker,
    "markerWritten": markerWritten,
    "markerRemoved": !FileManager.default.fileExists(atPath: marker),
    "active": PluginManager.activeDirectories() as? [String] ?? [],
    "inactive": PluginManager.inactiveDirectories() as? [String] ?? [],
    "listedPlugins": listedPlugins,
    "importLines": importLines,
    "loadOf": Dictionary(rows.compactMap { row in
        (row["path"] as? String).map { (($0 as NSString).lastPathComponent, "\(row["version"] ?? "") \(row["loadState"] ?? ""): \(row["loadReason"] ?? "")") }
    }, uniquingKeysWith: { first, _ in first }),
    "availabilityOf": Dictionary(rows.compactMap { row in (row["name"] as? String).map { ($0, row["availability"] as? String ?? "") } }, uniquingKeysWith: { first, _ in first }),
    "offeredAvailabilities": PluginManager.offeredAvailabilities().compactMap { $0 as? String },
    "allAvailabilities": (PluginManager.availabilities() ?? []).compactMap { $0 as? String },
    "loadedPlugins": rows.filter { ($0["loadState"] as? String) == "Loaded" }.compactMap { $0["name"] as? String },
    // The names the loader took a bundle for, listed or not.
    "registeredNames": (Registry.pluginsNames?.allKeys ?? []).compactMap { $0 as? String }.sorted(),
    "installedOutcomes": [
        "Horos": outcome(support + "/IsiX/Plugins/QADisabled.horosplugin"),
        "OsiriX": outcome(support + "/IsiX/Plugins/QAOsiriX.osirixplugin"),
    ],
]
let data = try! JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
print("PROBE-REPORT " + String(data: data, encoding: .utf8)!)
'''.replace('REGISTRY', registry).replace('ALIASES', aliases).replace('HELPERS', helpers).replace('SECTION', section).replace('OPENING', opening).replace('METHODS', '\n'.join(methods))


def snapshot(folder):
    """Every entry under `folder` with its size and contents, to compare before and after."""
    state = {}
    for path in sorted(folder.rglob('*')):
        key = str(path.relative_to(folder))
        state[key] = path.read_bytes() if path.is_file() and not path.is_symlink() else ('dir' if path.is_dir() else 'other')
    return state


def under(path, *prefixes):
    return any(path == prefix.rstrip('/') or path.startswith(prefix.rstrip('/') + '/') for prefix in prefixes)


with tempfile.TemporaryDirectory(prefix='horos-isolated-plugins-') as directory:
    work = Path(directory)
    real = Path(os.path.realpath(directory))
    allowed = sorted({str(work), str(real)})
    fixtures = work / 'fixtures'
    generated = subprocess.run(['python3', str(root / 'tools/generate-plugin-load-fixtures.py'), str(fixtures)],
                               capture_output=True, text=True)
    if generated.returncode != 0:
        print('FAIL: the synthetic plugins were not built')
        print(generated.stdout + generated.stderr)
        sys.exit(1)

    (work / 'bridge.h').write_text(bridge)
    (work / 'recorder.m').write_text(recorder)
    (work / 'main.swift').write_text(program)
    (work / 'PluginUpdateRecovery.swift').write_text(read('Horos/Sources/PluginUpdateRecovery.swift'))
    (work / 'PluginQuarantine.swift').write_text(read('Horos/Sources/PluginQuarantine.swift'))
    (work / 'ProtectedMode.swift').write_text(read('Horos/Sources/ProtectedMode.swift'))
    notice = root / 'Horos/Sources/PluginsNotLoadedNotice.swift'
    (work / 'PluginsNotLoadedNotice.swift').write_text(notice.read_text(encoding='utf-8') if notice.exists() else '')
    prompt = read('Horos/Sources/LegacySupportImportPrompt.swift')
    if revision and '.otherFormat' not in prompt:
        # Its switch over the module's reasons would not compile with the module as it is now.
        prompt = (root / 'Horos/Sources/LegacySupportImportPrompt.swift').read_text(encoding='utf-8')
    (work / 'LegacySupportImportPrompt.swift').write_text(prompt)
    objects = []
    for name, path in (('PluginManager+CAPI', root / 'Horos/Sources/PluginManager+CAPI.m'),
                       ('HorosObjCException', root / 'Horos/Sources/HorosObjCException.m'),
                       ('IsiXPluginExceptionGuard', root / 'Horos/Sources/IsiXPluginExceptionGuard.mm'),
                       ('recorder', work / 'recorder.m')):
        built = subprocess.run(['xcrun', 'clang++' if path.suffix == '.mm' else 'clang', '-c', '-fno-objc-arc',
                                '-I', str(root / 'Horos/Sources'),
                                str(path), '-o', str(work / (name + '.o'))], capture_output=True, text=True)
        if built.returncode != 0:
            print(f'FAIL: {name} did not compile')
            print(built.stderr)
            sys.exit(1)
        objects.append(str(work / (name + '.o')))
    executable = work / 'probe'
    built = subprocess.run(['xcrun', 'swiftc', '-module-name', 'IsolatedPlugins', '-import-objc-header', str(work / 'bridge.h'),
                            '-Xcc', '-I' + str(root / 'Horos/Sources'), str(work / 'main.swift'),
                            str(work / 'PluginUpdateRecovery.swift'), str(work / 'PluginQuarantine.swift'),
                            str(work / 'ProtectedMode.swift'), str(work / 'PluginsNotLoadedNotice.swift'),
                            str(work / 'LegacySupportImportPrompt.swift'),
                            *objects, *module_flags('IsiXStorage', work / 'modules'),
                            *module_flags('IsiXPluginLoading', work / 'modules'),
                            # PluginManager reads its preferences through PreferencesSource.
                            *process_graph_stand_in.swift_flags(work / 'modules'),
                            # IsiXStorage's NSString path methods are an Objective-C
                            # category called by selector: no symbol pulls their
                            # object file out of the static library unless it is
                            # loaded whole. Only that library: each module library
                            # carries IsiXLogging, and -ObjC would load it twice.
                            '-Xlinker', '-force_load', '-Xlinker', str(work / 'modules' / 'libIsiXStorage.a'), '-lc++', '-framework', 'Security', '-o', str(executable)],
                           capture_output=True, text=True, cwd=directory)
    if built.returncode != 0:
        print('FAIL: the PluginManager probe did not compile')
        print(built.stderr[-4000:])
        sys.exit(1)

    def bundle(identifier, folder=None):
        """The probe as an application bundle, so Bundle.main has this identifier."""
        app = work / f'{folder or identifier}.app'
        (app / 'Contents/MacOS').mkdir(parents=True)
        shutil.copy2(executable, app / 'Contents/MacOS/probe')
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(
            {'CFBundleIdentifier': identifier, 'CFBundleExecutable': 'probe', 'CFBundlePackageType': 'APPL'}))
        return app / 'Contents/MacOS/probe'

    probes = {DEVELOPMENT: bundle(DEVELOPMENT), RELEASE: bundle(RELEASE)}
    # Given on the command line: a version 1 plugin and a former one.
    shutil.copytree(fixtures / 'QAVersion1.isixplugin', fixtures / 'QAGiven.isixplugin', symlinks=True)
    load_isix = str(fixtures / 'QAGiven.isixplugin')
    load_former = str(fixtures / 'QAUniversal.horosplugin')

    def scenario(label, identifier, isolated, recovery=True, copy_legacy=False, running=False, probe=None, prepare=None, extra=()):
        """Run discovery and listing in a fresh temporary home."""
        case = work / label
        home = case / 'home'
        support = home / 'Library/Application Support'
        user_plugins = support / 'IsiX/Plugins'
        user_plugins.mkdir(parents=True)
        store_plugins = support / 'Horos App/Plugins'
        store_plugins.mkdir(parents=True)
        shutil.copytree(fixtures / 'QAOsiriX.osirixplugin', store_plugins / 'QAStore.osirixplugin')
        shutil.copytree(fixtures / 'QADisabled.horosplugin', user_plugins / 'QADisabled.horosplugin')
        shutil.copytree(fixtures / 'QAOsiriX.osirixplugin', user_plugins / 'QAOsiriX.osirixplugin')
        shutil.copytree(fixtures / 'QAVersion1.isixplugin', user_plugins / 'QAVersion1.isixplugin', symlinks=True)
        if recovery:
            # The note of a plugin that was loading is its path; one that was
            # running a command says so on a second line.
            (support / f'IsiX/Plugin_Loading.{identifier}').write_text(
                str(user_plugins / 'QAVersion1.isixplugin') + ('\nrunning' if running else ''))
        own_former_before = snapshot(user_plugins / 'QADisabled.horosplugin')
        # The folder earlier versions used: a legacy plugin and an old marker naming it.
        legacy_plugins = support / 'Horos/Plugins'
        legacy_plugins.mkdir(parents=True)
        shutil.copytree(fixtures / 'QADisabled.horosplugin', legacy_plugins / 'QALegacy.horosplugin')
        (support / f'Horos/Plugin_Loading.{identifier}').write_text(str(legacy_plugins / 'QALegacy.horosplugin'))
        legacy_before = snapshot(support / 'Horos')
        isolated_folder = case / 'test root' / 'Isolated Plugins'
        if prepare:
            prepare(support)
        before = snapshot(support)
        command = [str(probe or probes[identifier])]
        if isolated:
            command += ['-IsolatedPluginsFolder', str(isolated_folder)]
        if copy_legacy:
            isolated_support = isolated_folder / 'User/Library/Application Support'
            shutil.copytree(fixtures / 'QAUniversal.horosplugin', isolated_support / 'Horos/Plugins/QAUniversal.horosplugin')
            shutil.copytree(fixtures / 'QAOsiriX.osirixplugin', isolated_support / 'OsiriX/Plugins Disabled/QAOsiriX.osirixplugin')
            command += ['--ProbeCopyLegacyPlugins']
        else:
            command += ['--LoadPlugin', load_former, '--LoadPlugin', load_isix]
        command += list(extra)
        # The fixtures' +load would leave a file here if any of their code ran.
        ran_folder = case / 'ran'
        ran_folder.mkdir()
        environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), PROBE_ALLOWED=':'.join(allowed),
                           HOROS_PLUGIN_MARKER_DIR=str(ran_folder))
        try:
            ran = subprocess.run(command, capture_output=True, text=True, env=environment, timeout=60)
        except subprocess.TimeoutExpired:
            # Links that lead back to one another used to be followed for ever.
            failures.append(f'{label}: the probe did not finish in 60 seconds')
            return None
        line = next((entry for entry in ran.stdout.splitlines() if entry.startswith('PROBE-REPORT ')), None)
        if ran.returncode != 0 or line is None:
            failures.append(f'{label}: the probe did not report (exit {ran.returncode})\n{ran.stdout[-2000:]}{ran.stderr[-2000:]}')
            return None
        report = json.loads(line[len('PROBE-REPORT '):])
        report['case'], report['support'], report['isolated'] = case, support, isolated_folder
        # What the loader logged, the exception of a folder whose reading stopped included.
        report['stderr'] = ran.stderr
        report['unchanged'] = before == snapshot(support)
        report['legacyUnchanged'] = legacy_before == snapshot(support / 'Horos')
        report['ownFormerUnchanged'] = own_former_before == snapshot(user_plugins / 'QADisabled.horosplugin')
        report['ran'] = sorted(path.name for path in ran_folder.iterdir()) + \
            [entry for entry in ran.stderr.splitlines() if 'PLUGINFIXTURE' in entry]
        return report

    def user_folders(report, *names):
        home = report['support']
        return [str(home / name) for name in names] + [os.path.realpath(home / name) for name in names]

    SYSTEM = '/Library/Application Support/IsiX'
    LEGACY_SYSTEM = '/Library/Application Support/Horos'

    def touched(report, folders):
        return sorted({path for path in report['listed'] + report['checked'] if under(path, *folders)})

    # Isolated: the development bundle with the switch.
    isolated = scenario('isolated', DEVELOPMENT, True)
    if isolated:
        iso = [str(isolated['isolated']), os.path.realpath(isolated['isolated'])]
        read_home = touched(isolated, user_folders(isolated, 'IsiX', 'Horos App', 'Horos'))
        if read_home:
            failures.append('isolated: the user\'s plugins folders were read: ' + ', '.join(read_home))
        read_system = touched(isolated, [SYSTEM, LEGACY_SYSTEM])
        if read_system:
            failures.append('isolated: the computer\'s plugins folders were read: ' + ', '.join(read_system))
        if isolated['alerts'] or isolated['protected']:
            failures.append(f'isolated: the marker left in the home raised {isolated["alerts"]}, '
                            f'protected mode {isolated["protected"]}')
        if isolated['outcomes'] != {'home': 'Not loaded', 'given': 'Loaded', 'givenFormer': 'Loaded'}:
            failures.append(f'isolated: load outcomes {isolated["outcomes"]}')
        if isolated['loaded'] != ['QAGiven.isixplugin']:
            failures.append(f'isolated: the host was asked to load {isolated["loaded"]}, not only the given version 1 plugin')
        if not isolated['unchanged']:
            failures.append('isolated: something under the home\'s Application Support changed (plugin moved or marker written or removed)')
        if not under(isolated['marker'], *iso):
            failures.append(f'isolated: the crash marker is {isolated["marker"]}, outside the isolated folder')
        if not (isolated['markerWritten'] and isolated['markerRemoved']):
            failures.append('isolated: the crash marker was not written and removed in the isolated folder')
        if not (under(isolated['marker'], *iso) and len(isolated['markerDuring']) == 1
                and os.path.realpath(isolated['markerDuring'][0]) == os.path.realpath(load_isix)):
            failures.append(f'isolated: while the given bundle loaded, the marker in the isolated folder said {isolated["markerDuring"]}')
        bundle_plugins = str(probes[DEVELOPMENT].parents[1] / 'PlugIns')
        outside = [path for path in isolated['active'] + isolated['inactive']
                   if not under(path, *iso) and not path.startswith(bundle_plugins)]
        if outside:
            failures.append('isolated: Plugin Manager\'s folders include ' + ', '.join(outside))
        if isolated['listedPlugins']:
            failures.append(f'isolated: the Plugins window would list {isolated["listedPlugins"]}')
        if not isolated['legacyUnchanged']:
            failures.append('isolated: the folder earlier versions used changed')
        if isolated['ran']:
            failures.append(f'isolated: plugin code ran: {isolated["ran"]}')
        # Beside the isolated folder, only the bundle's own PlugIns, the folder
        # of the --LoadPlugin bundle, where a loaded plugin's previous copy is
        # discarded, and the folder the given former plugin's +load looks into.
        ran_folder = isolated['case'] / 'ran'
        strays = [path for path in isolated['listed'] if not (
            under(path, *iso) or path.startswith(bundle_plugins) or under(path, str(fixtures), os.path.realpath(fixtures))
            or under(path, str(ran_folder), os.path.realpath(ran_folder)))]
        if not isolated['listed'] or strays:
            failures.append('isolated: listed outside the isolated folder: ' + ', '.join(strays))

    # Normal launches still read the user's folder, so the probe can see a read:
    # the development bundle without the switch, and a release bundle given it.
    for label, identifier, switch in (('development without the switch', DEVELOPMENT, False),
                                      ('release given the switch', RELEASE, True)):
        report = scenario(label.replace(' ', '-'), identifier, switch)
        if not report:
            continue
        if not touched(report, user_folders(report, 'IsiX')):
            failures.append(f'{label}: the user\'s plugins folder was not read, so the probe cannot see a read')
        if SYSTEM + '/Plugins' not in report['listed'] and SYSTEM + '/Plugins/' not in report['listed']:
            failures.append(f'{label}: the computer\'s plugins folder was not listed')
        # The marker left in the home is read: the recovery alert, then no plugin
        # code in this run, the home's plugin included.
        if 'IsiX DICOM Viewer crashed' not in report['alerts']:
            failures.append(f'{label}: the marker left in the home did not raise the recovery alert')
        if not report['protected'] or report['outcomes'] != {'home': 'Blocked', 'given': 'Blocked', 'givenFormer': 'Blocked'}:
            failures.append(f'{label}: expected the marker to block the home\'s plugin and the given ones, '
                            f'got protected={report["protected"]} {report["outcomes"]}')
        if not under(report['marker'], str(report['support'] / 'IsiX'), os.path.realpath(report['support'] / 'IsiX')) \
                or not report['markerWritten']:
            failures.append(f'{label}: the crash marker {report["marker"]} is not written beside the user\'s plugins')
        if report['loaded'] or report['ran']:
            failures.append(f'{label}: protected mode let the host load {report["loaded"]}, or plugin code ran: {report["ran"]}')
        if set(report['listedPlugins']) != {'QAVersion1', 'QADisabled', 'QAOsiriX'}:
            failures.append(f'{label}: the Plugins window listed {report["listedPlugins"]}')
        old_paths = touched(report, user_folders(report, 'Horos App', 'Horos') + [LEGACY_SYSTEM])
        if old_paths:
            failures.append(f'{label}: discovery or listing accessed {old_paths}')
        if not report['ownFormerUnchanged']:
            failures.append(f'{label}: the former plugin in the app\'s own folder changed')
        if not report['legacyUnchanged']:
            failures.append(f'{label}: the folder earlier versions used changed')
        if report['alerts'].count('IsiX DICOM Viewer crashed') != 1:
            failures.append(f'{label}: expected one recovery alert, for the IsiX marker only: {report["alerts"]}')
        # The plugin stopped while loading: switching it off is the default answer,
        # and the Protected Mode that follows says why, not which keys to release.
        if report['alertButtons'][:1] != [['Disable Plugin', 'Continue']]:
            failures.append(f'{label}: the recovery alert offers {report["alertButtons"][:1]}')
        if 'stopped while loading a plugin' not in report['protectedModeAlert'] or 'Shift' in report['protectedModeAlert']:
            failures.append(f'{label}: Protected Mode after a plugin note says: {report["protectedModeAlert"]}')
        if report['refused'] and not all(under(path, SYSTEM) for path in report['refused']):
            failures.append(f'{label}: refused listings outside the system folder: {report["refused"]}')

    # The note of a plugin that had loaded and was running a command when the
    # run ended: the alert does not say it crashed the application, keeping the
    # plugin is the default answer, and the session opens with its plugins.
    ran = scenario('release-with-the-note-of-a-running-plugin', RELEASE, False, running=True)
    if ran:
        if ran['alerts'] != ['IsiX DICOM Viewer did not quit normally']:
            failures.append(f'running note: alerts {ran["alerts"]}')
        if ran['alertButtons'] != [['Continue', 'Disable Plugin']]:
            failures.append(f'running note: the alert offers {ran["alertButtons"]}, not keeping the plugin by default')
        if ran['protected'] or ran['outcomes']['home'] != 'Loaded':
            failures.append(f'running note: protected={ran["protected"]}, outcomes {ran["outcomes"]}: the session must open with its plugins')
        if 'Shift and Option' not in ran['protectedModeAlert']:
            failures.append('running note: the Protected Mode asked for with the keys lost its sentence about them')
        if not (ran['support'] / 'IsiX/Plugins/QAVersion1.isixplugin').is_dir() or (ran['support'] / 'IsiX/Plugins Disabled').exists():
            failures.append('running note: the plugin was moved')

    normal = scenario('release-without-crash-marker', RELEASE, False, recovery=False)
    if normal:
        if normal['outcomes']['home'] != 'Loaded' or normal['installedOutcomes'] != {'Horos': 'Loaded', 'OsiriX': 'Loaded'}:
            failures.append(f'release: IsiX plugins did not load: {normal["outcomes"]}, {normal["installedOutcomes"]}')
        if set(normal['listedPlugins']) != {'QAVersion1', 'QADisabled', 'QAOsiriX'}:
            failures.append(f'release: the Plugins window listed {normal["listedPlugins"]}')
        old_paths = touched(normal, user_folders(normal, 'Horos App', 'Horos') + [LEGACY_SYSTEM])
        if old_paths:
            failures.append(f'release: discovery or listing accessed {old_paths}')

    # Plugins that an earlier version installed inside the application, with the
    # "IsiX DICOM Viewer bundle" availability: the launch moves them to the user's
    # folders, active and disabled, and loads the active one from there. What
    # the application itself keeps in that folder stays, and the application is
    # no longer offered as a place to put a plugin.
    inside_probe = bundle(RELEASE, 'release-with-plugins-inside')
    inside_app = inside_probe.parents[1]
    # A plugin no other part of the scenario loads: two bundles cannot both own one class.
    shutil.copytree(fixtures / 'QAModalDialog.horosplugin', inside_app / 'PlugIns/QAModalDialog.horosplugin')
    shutil.copytree(fixtures / 'QADisabled.horosplugin', inside_app / 'PlugIns Disabled/QAInsideOff.horosplugin')
    (inside_app / 'PlugIns/Preview.appex/Contents').mkdir(parents=True)
    (inside_app / 'PlugIns/Preview.appex/Contents/Info.plist').write_text('the application\'s own extension')
    inside = scenario('release-with-plugins-inside-the-application', RELEASE, False, recovery=False, probe=inside_probe)
    if inside:
        user = inside['support'] / 'IsiX'
        if not (user / 'Plugins/QAModalDialog.horosplugin/Contents/MacOS/QAModalDialog').is_file() \
                or not (user / 'Plugins Disabled/QAInsideOff.horosplugin/Contents/MacOS/QADisabled').is_file():
            failures.append('inside the application: the plugins were not moved to the user\'s folders')
        if sorted(entry.name for entry in (inside_app / 'PlugIns').iterdir()) != ['Preview.appex'] or (inside_app / 'PlugIns Disabled').exists():
            failures.append('inside the application: the application still holds what was installed in it, or lost something of its own: '
                            + ', '.join(sorted(str(entry.relative_to(inside_app)) for entry in inside_app.rglob('*.horosplugin'))))
        if 'QAModalDialog' not in inside['loadedPlugins'] or 'QAInsideOff' in inside['loadedPlugins']:
            failures.append(f'inside the application: loaded {inside["loadedPlugins"]}')
        if inside['availabilityOf'].get('QAModalDialog') != 'Current user' or inside['availabilityOf'].get('QAInsideOff') != 'Current user':
            failures.append(f'inside the application: the moved plugins are listed as {inside["availabilityOf"]}')
        if inside['alerts']:
            failures.append(f'inside the application: the move raised {inside["alerts"]}')
        if inside['offeredAvailabilities'] != ['Current user', 'All users']:
            failures.append(f'the plugin manager offers {inside["offeredAvailabilities"]}')
        # The selector of the former SDK still answers the three names.
        if inside['allAvailabilities'] != ['Current user', 'All users', 'IsiX DICOM Viewer bundle']:
            failures.append(f'+availabilities answers {inside["allAvailabilities"]}')

    # One plugin under two bundles in the plugins folder, as two installers of one
    # author leave it: QA.horosplugin 1.0 and QA.osirixplugin 2.0. The higher
    # version loads; the other is listed as blocked, with both versions.
    def both(support):
        for name in ('QA.horosplugin', 'QA.osirixplugin'):
            shutil.copytree(fixtures / name, support / 'IsiX/Plugins' / name)
    twice = scenario('release-with-one-plugin-twice', RELEASE, False, recovery=False, prepare=both)
    if twice:
        loaded, blocked = twice['loadOf'].get('QA.osirixplugin', ''), twice['loadOf'].get('QA.horosplugin', '')
        if not loaded.startswith('2.0 Loaded'):
            failures.append(f'one plugin twice: QA.osirixplugin 2.0 is {loaded!r}')
        if not blocked.startswith('1.0 Blocked') or 'QA.osirixplugin (2.0)' not in blocked or '(1.0)' not in blocked:
            failures.append(f'one plugin twice: QA.horosplugin 1.0 is {blocked!r}, not blocked with both versions')
        if twice['alerts'] != ['Plugins']:
            failures.append(f'one plugin twice: alerts {twice["alerts"]}')

    # Builds of QA that this Mac cannot run: only the other architecture's code,
    # as the Intel-only build of a plugin, with a build number (300) above the
    # 2.0 of its universal successor, signed ad hoc again. What could not be
    # made is a failure of its own, and the scenario that needed it is not judged.
    probe_architectures = subprocess.run(['lipo', '-archs', str(executable)], capture_output=True, text=True).stdout.split()
    foreign = {'arm64': 'x86_64', 'x86_64': 'arm64'}.get(probe_architectures[0]) if len(probe_architectures) == 1 else None
    # The Intel-only probe runs under Rosetta on Apple silicon, where the
    # remedy is the native package. An Intel Mac needs another plugin build.
    def explains_architecture(reason):
        if foreign == 'x86_64':
            return 'The plugin is built for x86_64;' in reason
        return ('The plugin is built for arm64' in reason
                and ('Install and open the arm64 version' in reason or 'Intel Mac requires an x86_64 version' in reason))

    if foreign is None:
        failures.append(f'the probe is built for {probe_architectures}, not for one known architecture: '
                        'no build this Mac cannot run could be made')
    setup_errors = []

    def foreign_build(destination):
        shutil.copytree(fixtures / 'QA.horosplugin', destination)
        info = plistlib.loads((destination / 'Contents/Info.plist').read_bytes())
        info['CFBundleVersion'] = '300'
        (destination / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        code = destination / 'Contents/MacOS/QA'
        for command in (['lipo', str(code), '-thin', foreign, '-output', str(code)],
                        ['codesign', '--force', '--sign', '-', str(destination)]):
            made = subprocess.run(command, capture_output=True, text=True)
            if made.returncode != 0:
                setup_errors.append(f'{command[0]} on {destination}: {(made.stdout + made.stderr).strip()}')
                return

    def judged(label, report):
        """The report, or None when the scenario's builds could not be made."""
        if setup_errors:
            failures.append(f'{label}: the build this Mac cannot run was not made: ' + '; '.join(setup_errors))
            setup_errors.clear()
            return None
        return report

    # The same plugin beside that build: the build that runs loads, and the
    # other is listed as incompatible, with why, which one loads instead and
    # both versions. Choosing the higher version first set the one that runs
    # aside and then refused the other, and the plugin left the menus.
    def unrunnable_build(support):
        shutil.copytree(fixtures / 'QA.osirixplugin', support / 'IsiX/Plugins/QA.osirixplugin')
        foreign_build(support / 'IsiX/Plugins/QA.horosplugin')
    unrunnable = foreign and judged('beside a build this Mac cannot run', scenario(
        'release-beside-a-build-this-mac-cannot-run', RELEASE, False, recovery=False, prepare=unrunnable_build))
    if unrunnable:
        loaded, refused = unrunnable['loadOf'].get('QA.osirixplugin', ''), unrunnable['loadOf'].get('QA.horosplugin', '')
        if not loaded.startswith('2.0 Loaded'):
            failures.append(f'beside a {foreign} build: QA.osirixplugin 2.0 is {loaded!r}')
        if not refused.startswith('300 Incompatible') or not explains_architecture(refused) \
                or 'QA.osirixplugin (2.0)' not in refused or '(300)' not in refused:
            failures.append(f'beside a {foreign} build: QA.horosplugin 300 is {refused!r}, not incompatible '
                            'with its reason, the one that loads instead and both versions')
        if unrunnable['alerts'] != ['Plugins']:
            failures.append(f'beside a {foreign} build: alerts {unrunnable["alerts"]}')
        # Set aside for its name, it is said by the alert about duplicates, not by the notice.
        if any(entry.startswith('QA.') for entry in unrunnable.get('notLoadedRecord', [])):
            failures.append(f'beside a {foreign} build: the notice recorded {unrunnable["notLoadedRecord"]}')

    # The build this Mac cannot run, alone: what an installer made for Horos
    # leaves and the import copies. It is listed as incompatible, and the end
    # of the discovery hands it, with its version, to the notice that says it
    # at the end of the launch; nothing is said during the discovery.
    alone = foreign and judged('a build this Mac cannot run, alone', scenario(
        'release-a-build-this-mac-cannot-run-alone', RELEASE, False, recovery=False,
        prepare=lambda support: foreign_build(support / 'IsiX/Plugins/QA.horosplugin')))
    if alone:
        refused = alone['loadOf'].get('QA.horosplugin', '')
        if not refused.startswith('300 Incompatible') or not explains_architecture(refused):
            failures.append(f'a {foreign} build alone: QA.horosplugin is {refused!r}, not incompatible with its reason')
        if 'QA.horosplugin 300' not in alone.get('notLoadedRecord', []) \
                or alone.get('keptForLaunchEnd') != ['PluginsNotLoadedNotice']:
            failures.append(f'a {foreign} build alone: the notice recorded {alone.get("notLoadedRecord")} '
                            f'and kept {alone.get("keptForLaunchEnd")} for the end of the launch')
        if alone['alerts']:
            failures.append(f'a {foreign} build alone: alerts during the discovery {alone["alerts"]}')

    # A plugin of IsiX that the last launch did not load, numbered by date
    # (20250228), and the build its author numbered 2.0 since, which its
    # installer left in the Horos folder only. With the record of the last
    # launch, the launch offers the other build whatever the versions say, and
    # it loads; without the record, the dated build stands, as a newer version.
    def dated_build(support, failed):
        dated = support / 'IsiX/Plugins/QA.osirixplugin'
        shutil.copytree(fixtures / 'QA.osirixplugin', dated)
        info = plistlib.loads((dated / 'Contents/Info.plist').read_bytes())
        for key in ('CFBundleVersion', 'CFBundleShortVersionString'):
            if key in info:
                info[key] = '20250228'
        (dated / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        subprocess.run(['codesign', '--force', '--sign', '-', str(dated)], capture_output=True)
        shutil.copytree(fixtures / 'QA.osirixplugin', support / 'Horos/Plugins/QA.osirixplugin')
        (support / 'IsiX/.ImportLegacyPlugins.json').write_text('[]')
        if failed:
            (support / 'IsiX/.RefusedPlugins.json').write_text(json.dumps({str(dated): '20250228'}))
    for failed in (True, False):
        label = 'a dated build that failed at the last launch' if failed else 'a dated build that loaded'
        dated = scenario('release-dated-build-' + ('failed' if failed else 'loaded'), RELEASE, False, recovery=False,
                         prepare=lambda support, failed=failed: dated_build(support, failed),
                         extra=['--ProbeCopyLegacyPlugins'])
        if not dated:
            continue
        state = dated['loadOf'].get('QA.osirixplugin', '')
        offered = 'Import Plugins from Horos or OsiriX' in dated['alerts']
        if failed and (not offered or not state.startswith('2.0 Loaded')):
            failures.append(f'{label}: offered {offered}, QA.osirixplugin is {state!r}, not the 2.0 build loaded')
        if not failed and (offered or not state.startswith('20250228')):
            failures.append(f'{label}: offered {offered}, QA.osirixplugin is {state!r}, not the dated build kept')

    # The same with a build this Mac could run but whose seal no longer
    # validates, as a plugin that writes into its own bundle leaves it: its
    # Info.plist changed after it was signed, declaring 300. The loader refuses
    # it for its signature before it reads its files, so it does not stand for
    # the plugin either: the intact one loads, and the other is listed as
    # blocked, with the signature's reason, the one that loads instead and both
    # versions.
    def broken_seal(support):
        shutil.copytree(fixtures / 'QA.osirixplugin', support / 'IsiX/Plugins/QA.osirixplugin')
        other = support / 'IsiX/Plugins/QA.horosplugin'
        shutil.copytree(fixtures / 'QA.horosplugin', other)
        signed = subprocess.run(['codesign', '--force', '--sign', '-', str(other)], capture_output=True, text=True)
        if signed.returncode != 0:
            setup_errors.append(f'codesign on {other}: {(signed.stdout + signed.stderr).strip()}')
            return
        info = plistlib.loads((other / 'Contents/Info.plist').read_bytes())
        info['CFBundleVersion'] = '300'
        (other / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
    sealed = judged('beside a build whose seal is broken', scenario(
        'release-beside-a-build-whose-seal-is-broken', RELEASE, False, recovery=False, prepare=broken_seal))
    if sealed:
        loaded, refused = sealed['loadOf'].get('QA.osirixplugin', ''), sealed['loadOf'].get('QA.horosplugin', '')
        if not loaded.startswith('2.0 Loaded'):
            failures.append(f'beside a broken seal: QA.osirixplugin 2.0 is {loaded!r}')
        if not refused.startswith('300 Blocked: The plugin signature is invalid:') \
                or 'QA.osirixplugin (2.0)' not in refused or '(300)' not in refused:
            failures.append(f'beside a broken seal: QA.horosplugin 300 is {refused!r}, not blocked '
                            'for its signature with the one that loads instead and both versions')
        if sealed['alerts'] != ['Plugins']:
            failures.append(f'beside a broken seal: alerts {sealed["alerts"]}')

    # The Import Plugins from Horos or OsiriX command over that build: an earlier
    # copy brought it into IsiX, and the Horos folder has it beside its universal
    # successor. The successor is the one offered, the other is left out for its
    # name, and the successor takes the place of the build IsiX has, which its
    # higher version alone would have kept; then the plugin loads.
    def unrunnable_in_isix(support):
        (support / 'IsiX/.ImportLegacyPlugins.json').write_text('[]')
        foreign_build(support / 'IsiX/Plugins/QA.horosplugin')
        foreign_build(support / 'Horos/Plugins/QA.horosplugin')
        shutil.copytree(fixtures / 'QA.osirixplugin', support / 'Horos/Plugins/QA.osirixplugin')
    repaired = foreign and judged('import over a build this Mac cannot run', scenario(
        'release-import-again-over-a-build-this-mac-cannot-run', RELEASE, False, recovery=False,
        prepare=unrunnable_in_isix, extra=['--ProbeImportAgain']))
    if repaired:
        lines = repaired['importLines']
        if lines.get('additions') != ['QA.osirixplugin (2.0) replaces QA.horosplugin (300)', 'QALegacy.horosplugin (1.0)',
                                      'QAStore.osirixplugin (1.0)']:
            failures.append(f'import over a {foreign} build: would copy {lines.get("additions")}')
        if lines.get('leftOut') != ['QA.horosplugin (300): QA.osirixplugin (2.0) has the same name and is used instead.']:
            failures.append(f'import over a {foreign} build: left out {lines.get("leftOut")}')
        if lines.get('failed') or lines.get('additionsAfterwards'):
            failures.append(f'import over a {foreign} build: failed {lines.get("failed")}, '
                            f'still to copy afterwards {lines.get("additionsAfterwards")}')
        installed = repaired['support'] / 'IsiX/Plugins/QA.horosplugin/Contents/Info.plist'
        version = plistlib.loads(installed.read_bytes()).get('CFBundleVersion') if installed.is_file() else None
        if version != '2.0' or not repaired['loadOf'].get('QA.horosplugin', '').startswith('2.0 Loaded'):
            failures.append(f'import over a {foreign} build: IsiX has QA at {version}, and it is '
                            f'{repaired["loadOf"].get("QA.horosplugin")!r}')
        if repaired['alerts']:
            failures.append(f'import over a {foreign} build: alerts {repaired["alerts"]}')

    # The Import Plugins from Horos or OsiriX command: IsiX has QA 1.0 and QAUniversal;
    # the Horos folder got QA 2.0 under the other extension, the same QAUniversal
    # and a link to it, links under two names, there and in the Horos App folder,
    # to a plugin IsiX does not have and that is kept outside those folders, a
    # link to a bundle that is gone and one to something that is not a bundle.
    # A link stands for the bundle it leads to: the one to QAUniversal adds
    # nothing and is not mentioned, and the plugin kept outside is copied once,
    # from where it is and under its own name.
    def later(support):
        shutil.copytree(fixtures / 'QA.horosplugin', support / 'IsiX/Plugins/QA.horosplugin')
        shutil.copytree(fixtures / 'QAUniversal.horosplugin', support / 'IsiX/Plugins/QAUniversal.horosplugin')
        (support / 'IsiX/.ImportLegacyPlugins.json').write_text('[]')
        horos = support / 'Horos/Plugins'
        shutil.copytree(fixtures / 'QA.osirixplugin', horos / 'QA.osirixplugin')
        shutil.copytree(fixtures / 'QAUniversal.horosplugin', horos / 'QAUniversal.horosplugin')
        (horos / 'QAUniversalAgain.horosplugin').symlink_to('QAUniversal.horosplugin')
        outside = support / 'Kept Elsewhere/QAModalDialog.horosplugin'
        shutil.copytree(fixtures / 'QAModalDialog.horosplugin', outside)
        (horos / 'QALinked.horosplugin').symlink_to(outside)
        (support / 'Horos App/Plugins/QAModalDialog.horosplugin').symlink_to('../../Kept Elsewhere/QAModalDialog.horosplugin')
        (horos / 'QAGone.horosplugin').symlink_to(support / 'Kept Elsewhere/QAGone.horosplugin')
        (support / 'Kept Elsewhere/notes.txt').write_text('not a bundle')
        (horos / 'QANotes.osirixplugin').symlink_to(support / 'Kept Elsewhere/notes.txt')
    again = scenario('release-import-again', RELEASE, False, recovery=False, prepare=later, extra=['--ProbeImportAgain'])
    if again:
        lines = again['importLines']
        # QALegacy and QAStore are what every scenario leaves in the Horos and Horos App folders.
        if lines.get('additions') != ['QA.osirixplugin (2.0) replaces QA.horosplugin (1.0)', 'QALegacy.horosplugin (1.0)',
                                      'QAModalDialog.horosplugin (1.0)', 'QAStore.osirixplugin (1.0)']:
            failures.append(f'import again: would copy {lines.get("additions")}')
        if lines.get('leftOut') != ['QAGone.horosplugin: the link leads to an item that no longer exists.',
                                    'QANotes.osirixplugin: it is a symbolic link, not a plugin.']:
            failures.append(f'import again: left out {lines.get("leftOut")}')
        copy, outside = again['support'] / 'IsiX/Plugins/QAModalDialog.horosplugin', again['support'] / 'Kept Elsewhere/QAModalDialog.horosplugin'
        if copy.is_symlink() or not copy.is_dir() or snapshot(copy) != snapshot(fixtures / 'QAModalDialog.horosplugin') \
                or snapshot(outside) != snapshot(fixtures / 'QAModalDialog.horosplugin'):
            failures.append('import again: the plugin kept outside the folders was not copied from where it is, or it changed')
        if not (again['support'] / 'Horos/Plugins/QALinked.horosplugin').is_symlink():
            failures.append('import again: the link in the source folder changed')
        if lines.get('failed') or lines.get('additionsAfterwards'):
            failures.append(f'import again: failed {lines.get("failed")}, still to copy afterwards {lines.get("additionsAfterwards")}')
        isix = again['support'] / 'IsiX/Plugins'
        # The newer build took the place of the old one, under the name it was installed with.
        info = plistlib.loads((isix / 'QA.horosplugin/Contents/Info.plist').read_bytes()) if (isix / 'QA.horosplugin').is_dir() else {}
        if info.get('CFBundleVersion') != '2.0' or (isix / 'QA.osirixplugin').exists():
            failures.append(f'import again: IsiX has QA at {info.get("CFBundleVersion")}, and QA.osirixplugin beside it: {(isix / "QA.osirixplugin").exists()}')
        if not again['loadOf'].get('QA.horosplugin', '').startswith('2.0 Loaded') \
                or not again['loadOf'].get('QAModalDialog.horosplugin', '').startswith('1.0 Loaded'):
            failures.append(f'import again: after the import the plugins are {again["loadOf"]}')
        if snapshot(fixtures / 'QA.osirixplugin') != snapshot(again['support'] / 'Horos/Plugins/QA.osirixplugin'):
            failures.append('import again: the source folder changed')
        if again['alerts']:
            failures.append(f'import again: alerts {again["alerts"]}')

    # A port to the current API in IsiX, at 1.0, and the plugin it was made
    # from in the Horos folder, at 300: the higher number took the port's place
    # under the port's name, where the version 1 loader refused it, and neither
    # loaded. It is left out, with its own reason, the installer refuses the
    # same exchange, and the port loads.
    def ported(support):
        (support / 'IsiX/.ImportLegacyPlugins.json').write_text('[]')
        shutil.copytree(fixtures / 'QAVersion1.isixplugin', support / 'IsiX/Plugins/QAPort.isixplugin', symlinks=True)
        shutil.copytree(fixtures / 'QA.osirixplugin', support / 'Horos/Plugins/QAPort.horosplugin')
    port = scenario('release-import-beside-a-port', RELEASE, False, recovery=False, prepare=ported, extra=['--ProbeImportAgain'])
    if port:
        lines = port['importLines']
        info = plistlib.loads((fixtures / 'QAVersion1.isixplugin/Contents/Info.plist').read_bytes())
        left = f'QAPort.horosplugin (2.0): IsiX already has QAPort.isixplugin ({info["CFBundleShortVersionString"]}), the same plugin in another format, and keeps it.'
        if lines.get('additions') != ['QALegacy.horosplugin (1.0)', 'QAStore.osirixplugin (1.0)'] or lines.get('leftOut') != [left]:
            failures.append(f'beside a port: would copy {lines.get("additions")}, left out {lines.get("leftOut")}')
        if lines.get('refused') != ['QAPort.horosplugin is a plugin of another format than QAPort.isixplugin and cannot take its place.']:
            failures.append(f'beside a port: the installer answered {lines.get("refused")}')
        if snapshot(port['support'] / 'IsiX/Plugins/QAPort.isixplugin') != snapshot(fixtures / 'QAVersion1.isixplugin') \
                or 'Loaded' not in port['loadOf'].get('QAPort.isixplugin', '') or (port['support'] / 'IsiX/Plugins/QAPort.horosplugin').exists():
            failures.append(f'beside a port: the port changed or is {port["loadOf"].get("QAPort.isixplugin")!r}')
        if port['alerts']:
            failures.append(f'beside a port: alerts {port["alerts"]}')

    # A port to the current API installed over the plugin it was made from, whose
    # version (2.0) is above the port's (1.0): the confirmation says
    # it is replaced. Both stayed, with an alert at every launch, and the former
    # one loaded. Now only the port is left, active or disabled as the plugin
    # was, the former one is in the Trash and the next launch says nothing.
    port_bundle, former_bundle = fixtures / 'ports/QAPort.isixplugin', fixtures / 'formers/QAPort.horosplugin'
    shutil.copytree(fixtures / 'QAVersion1.isixplugin', port_bundle, symlinks=True)
    shutil.copytree(fixtures / 'QA.osirixplugin', former_bundle)

    def installing(label, bundle, installed, extra=(), locked=False):
        """Install `bundle` where `installed` maps folders of IsiX to the bundle they hold, then launch."""
        folder = work / label / 'home/Library/Application Support/IsiX/Plugins'

        def prepare(support):
            for place, original in installed.items():
                shutil.copytree(original, support / 'IsiX' / place / original.name, symlinks=True)
            if locked:
                folder.chmod(0o555)
        report = scenario(label, RELEASE, False, recovery=False, prepare=prepare, extra=['--ProbeInstall', str(bundle), *extra])
        if locked:
            folder.chmod(0o755)
        if report:
            isix = report['support'] / 'IsiX'
            report['places'] = sorted(str(path.relative_to(isix)) for path in isix.glob('Plugins*/QAPort.*'))
            trash = report['case'] / 'home/Trash'
            report['trash'] = sorted(path.name for path in trash.iterdir()) if trash.is_dir() else []
        return report

    for place in ('Plugins', 'Plugins Disabled'):
        over = installing('release-port-over-' + place.lower().replace(' ', '-'), port_bundle, {place: former_bundle})
        if not over:
            continue
        if over['places'] != [place + '/QAPort.isixplugin'] or over['trash'] != ['QAPort.horosplugin']:
            failures.append(f'a port over a plugin of {place}: installed {over["places"]}, in the Trash {over["trash"]}')
        elif snapshot(over['case'] / 'home/Trash/QAPort.horosplugin') != snapshot(former_bundle):
            failures.append(f'a port over a plugin of {place}: the former plugin changed on its way to the Trash')
        if over['installMessages'] or over['alerts']:
            failures.append(f'a port over a plugin of {place}: said {over["installMessages"]}, and at the next launch {over["alerts"]}')
        if ('QAPort' in over['loadedPlugins']) != (place == 'Plugins'):
            failures.append(f'a port over a plugin of {place}: loaded {over["loadedPlugins"]}')
    # The Trash refuses the former one: it is said, with where it is, and the port is the one that loads.
    both_left = installing('release-port-over-a-plugin-that-stays', port_bundle, {'Plugins': former_bundle}, extra=['--ProbeTrashRefuses'])
    if both_left:
        if both_left['places'] != ['Plugins/QAPort.horosplugin', 'Plugins/QAPort.isixplugin'] or len(both_left['installMessages']) != 1 \
                or 'both are now installed' not in both_left['installMessages'][0] or '/IsiX/Plugins/QAPort.horosplugin' not in both_left['installMessages'][0]:
            failures.append(f'a port over a plugin that stays: {both_left["places"]}, said {both_left["installMessages"]}')
        if ' Loaded' not in both_left['loadOf'].get('QAPort.isixplugin', '') or ' Blocked' not in both_left['loadOf'].get('QAPort.horosplugin', ''):
            failures.append(f'a port over a plugin that stays: {both_left["loadOf"]}')
    # The port cannot be published, in a folder that asks for a password not given: the former one stays, whole.
    refused = installing('release-port-not-published', port_bundle, {'Plugins': former_bundle}, locked=True)
    if refused and (refused['places'] != ['Plugins/QAPort.horosplugin'] or refused['trash'] or len(refused['installMessages']) != 1
                    or snapshot(refused['support'] / 'IsiX/Plugins/QAPort.horosplugin') != snapshot(former_bundle)
                    or 'QAPort' not in refused['loadedPlugins']):
        failures.append(f'a port not published: {refused["places"]}, Trash {refused["trash"]}, said {refused["installMessages"]}, loaded {refused["loadedPlugins"]}')
    # The other way round the installation is refused: a former plugin never comes in beside its port, or under its name.
    back = installing('release-former-over-its-port', former_bundle, {'Plugins Disabled': port_bundle})
    if back and (back['places'] != ['Plugins Disabled/QAPort.isixplugin'] or back['trash'] or len(back['installMessages']) != 1
                 or 'QAPort.isixplugin, the version of this plugin for the current plugin API' not in back['installMessages'][0]
                 or snapshot(back['support'] / 'IsiX/Plugins Disabled/QAPort.isixplugin') != snapshot(port_bundle)):
        failures.append(f'a former plugin over its port: {back["places"]}, Trash {back["trash"]}, said {back["installMessages"]}')

    # Plugins opened from a file while the application runs. New ones load at
    # once, before the menus are built again, one time for all of them; one that
    # fails says why. Before, nothing loaded and nothing was said.
    RESTART = 'Restart IsiX DICOM Viewer to apply the changes to the plugins.'

    def opening_files(label, bundles, prepare=None, extra=()):
        return scenario(label, RELEASE, False, recovery=False, prepare=prepare,
                        extra=[argument for bundle in bundles for argument in ('--ProbeOpen', str(bundle))] + list(extra))
    fails = fixtures / 'ports/QAFails.isixplugin'
    shutil.copytree(fixtures / 'QAVersion1.isixplugin', fails, symlinks=True)
    new = opening_files('release-open-new-plugins', [port_bundle, fixtures / 'QA.osirixplugin', fails])
    if new:
        rows = {name: new['loadOf'].get(name, '') for name in ('QAPort.isixplugin', 'QA.osirixplugin', 'QAFails.isixplugin')}
        if ' Loaded' not in rows['QAPort.isixplugin'] or ' Loaded' not in rows['QA.osirixplugin'] or ' Load failed' not in rows['QAFails.isixplugin']:
            failures.append(f'new plugins opened: {rows}')
        if new['opened']['menus'] != [['QAPort.isixplugin']]:
            failures.append(f'new plugins opened: the menus were built after {new["opened"]["menus"]}')
        if new['opened']['alerts'] != ['Plugins Installation', 'Plugins Not Loaded'] \
                or not new['opened']['messages'][-1].endswith('\n\nQAFails.isixplugin\nIt cannot start here.'):
            failures.append(f'new plugins opened: said {new["opened"]["alerts"]}, {new["opened"]["messages"][-1:]}')

    # Over plugins this session loaded: nothing is loaded over them, their rows
    # do not say the new version is loaded, and the restart is asked for once.
    newer = fixtures / 'newer'
    for name in ('QAVersion1.isixplugin', 'QAOsiriX.osirixplugin'):
        shutil.copytree(fixtures / name, newer / name, symlinks=True)
    over_loaded = opening_files('release-open-over-loaded-plugins', sorted(newer.iterdir()))
    if over_loaded:
        rows = {name: over_loaded['loadOf'].get(name, '') for name in ('QAVersion1.isixplugin', 'QAOsiriX.osirixplugin')}
        if not all(' Not loaded: ' in row and 'Restart IsiX DICOM Viewer to load it' in row for row in rows.values()):
            failures.append(f'over loaded plugins: {rows}')
        if over_loaded['opened']['alerts'] != ['Plugins Installation', 'Plugins'] or over_loaded['opened']['messages'][-1] != RESTART \
                or over_loaded['opened']['menus'] != [[]]:
            failures.append(f'over loaded plugins: {over_loaded["opened"]}')

    # Over a disabled one: it stays disabled, in its folder, and nothing loads.
    # Both are build 1 of the plugin: the question names their releases, as the
    # plugins list does.
    def release_of_port(version):
        numbered = fixtures / version / 'QAPort.isixplugin'
        shutil.copytree(port_bundle, numbered, symlinks=True)
        info = plistlib.loads((numbered / 'Contents/Info.plist').read_bytes())
        info.update(CFBundleVersion='1', CFBundleShortVersionString=version)
        (numbered / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        subprocess.run(['codesign', '--force', '--sign', '-', str(numbered)], check=True, capture_output=True)
        return numbered
    installed_port, newer_port = release_of_port('1.0.4'), release_of_port('1.2.0')
    off = opening_files('release-open-over-a-disabled-plugin', [newer_port],
                        prepare=lambda support: shutil.copytree(installed_port, support / 'IsiX/Plugins Disabled/QAPort.isixplugin', symlinks=True))
    if off and (off['opened']['alerts'] != ['Plugins Installation'] or off['opened']['menus'] != [[]] or ' Installed' not in off['loadOf'].get('QAPort.isixplugin', '')
                or [str(path.relative_to(off['support'] / 'IsiX')) for path in (off['support'] / 'IsiX').glob('Plugins*/QAPort.*')] != ['Plugins Disabled/QAPort.isixplugin']):
        failures.append(f'over a disabled plugin: {off["opened"]}, {off["loadOf"].get("QAPort.isixplugin")!r}')

    if off and (not off['opened']['messages'][0].endswith('QAPort version 1.0.4 will be replaced by QAPort version 1.2.0.')
                or not off['loadOf'].get('QAPort.isixplugin', '').startswith('1.2.0 ')):
        failures.append(f'over a disabled plugin: asked {off["opened"]["messages"][:1]}, listed as {off["loadOf"].get("QAPort.isixplugin")!r}')

    # Deleted in this session and installed again: the deleted one is still
    # loaded, so this asks for the restart too, and is not taken for a duplicate.
    again_installed = opening_files('release-open-a-plugin-deleted-in-the-session', [fixtures / 'QAVersion1.isixplugin'],
                                    extra=['--ProbeDeleteFirst', 'QAVersion1.isixplugin'])
    if again_installed and (again_installed['opened']['alerts'] != ['Plugins Installation', 'Plugins'] or again_installed['opened']['messages'][-1] != RESTART
                            or ' Not loaded' not in again_installed['loadOf'].get('QAVersion1.isixplugin', '')):
        failures.append(f'a plugin deleted in the session: {again_installed["opened"]}, {again_installed["loadOf"].get("QAVersion1.isixplugin")!r}')

    # --- symbolic links in the plugins folders of IsiX -------------------------------
    EXCEPTION = '+[PluginManager discoverPlugins]'
    NOWHERE = 'This plugin is a link or an alias to an item that no longer exists ('

    def rest_loaded(label, report):
        """The plugins every scenario keeps in the folder still load, and no folder's reading stopped."""
        if report['outcomes']['home'] != 'Loaded' or report['installedOutcomes'] != {'Horos': 'Loaded', 'OsiriX': 'Loaded'}:
            failures.append(f'{label}: the other plugins of the folder are {report["outcomes"]}, {report["installedOutcomes"]}')
        stopped = [line for line in report['stderr'].splitlines() if EXCEPTION in line]
        if stopped:
            failures.append(f'{label}: the reading of a folder stopped: {stopped[0][:300]}')
        if report['alerts']:
            failures.append(f'{label}: alerts {report["alerts"]}')

    # (a) A link to a bundle that is gone, with a plugin's name and without. The
    # exception it raised stopped the folder wherever the listing put the link,
    # so this does not depend on the order of the directory.
    def gone(support):
        (support / 'IsiX/Plugins/QAGone.osirixplugin').symlink_to(support / 'Removed/QAGone.osirixplugin')
        (support / 'IsiX/Plugins/gone link').symlink_to('../Removed/QAGone.osirixplugin')
    dangling = scenario('release-with-links-to-nothing', RELEASE, False, recovery=False, prepare=gone)
    if dangling:
        rest_loaded('links to nothing', dangling)
        row = dangling['loadOf'].get('QAGone.osirixplugin', '')
        if not row.startswith(' Load failed: ' + NOWHERE) or 'Removed/QAGone.osirixplugin)' not in row:
            failures.append(f'links to nothing: the row of QAGone.osirixplugin is {row!r}')
        if 'gone link' in dangling['listedPlugins'] or 'gone link' in dangling['loadOf']:
            failures.append('links to nothing: the link with no plugin name is listed')
        if not dangling['unchanged']:
            failures.append('links to nothing: discovery changed the folder')

    # (b) A second entry of the folder that leads to a bundle of it: one load,
    # and both rows say what became of that one bundle.
    def twice_linked(support):
        (support / 'IsiX/Plugins/QAOsiriXAgain.osirixplugin').symlink_to('QAOsiriX.osirixplugin')
    linked = scenario('release-with-a-link-to-a-bundle-of-the-folder', RELEASE, False, recovery=False, prepare=twice_linked)
    if linked:
        rest_loaded('a link to a bundle of the folder', linked)
        states = {name: linked['loadOf'].get(name, '') for name in ('QAOsiriX.osirixplugin', 'QAOsiriXAgain.osirixplugin')}
        if not all(state.startswith('1.0 Loaded') for state in states.values()):
            failures.append(f'a link to a bundle of the folder: the two rows are {states}')
        if 'it is the same bundle as' not in linked['stderr']:
            failures.append('a link to a bundle of the folder: the log does not say the second entry is the same bundle')

    # (c) A link whose own name is not a plugin's, to a plugin kept elsewhere:
    # the plugins list, the import and the commands that disable or delete a
    # plugin go by the name of the entry, and so does what loads.
    def unnamed(support):
        (support / 'IsiX/Plugins/QAModalDialog').symlink_to(fixtures / 'QAModalDialog.horosplugin')
    nameless = scenario('release-with-a-link-that-has-no-plugin-name', RELEASE, False, recovery=False, prepare=unnamed)
    if nameless:
        rest_loaded('a link with no plugin name', nameless)
        if 'QAModalDialog' in nameless['registeredNames'] or 'QAModalDialog' in nameless['listedPlugins']:
            failures.append(f'a link with no plugin name: loaded {nameless["registeredNames"]}, listed {nameless["listedPlugins"]}')
        if 'does not have the name of a plugin' not in nameless['stderr']:
            failures.append('a link with no plugin name: the log does not say why its plugin is not loaded')

    # (d) Links that lead back to one another, and one that names itself: the
    # launch finishes, and they are entries that lead nowhere.
    def loops(support):
        (support / 'IsiX/Plugins/QALoopA.osirixplugin').symlink_to('QALoopB.osirixplugin')
        (support / 'IsiX/Plugins/QALoopB.osirixplugin').symlink_to('QALoopA.osirixplugin')
        (support / 'IsiX/Plugins/QAItself.horosplugin').symlink_to(support / 'IsiX/Plugins/QAItself.horosplugin')
    looped = scenario('release-with-links-in-a-loop', RELEASE, False, recovery=False, prepare=loops)
    if looped:
        rest_loaded('links in a loop', looped)
        rows = {name: looped['loadOf'].get(name, '') for name in ('QALoopA.osirixplugin', 'QALoopB.osirixplugin', 'QAItself.horosplugin')}
        if not all(row.startswith(' Load failed: ' + NOWHERE) for row in rows.values()):
            failures.append(f'links in a loop: their rows are {rows}')

    # A link in the user's folder to the bundle in the computer's, in the folders
    # an isolated launch stands in for them: one bundle, loaded once, and its
    # two rows say so. Before, the second entry read Blocked, with an alert at
    # every launch.
    def across(support):
        folder = support.parents[2] / 'test root/Isolated Plugins'
        system = folder / 'System/Library/Application Support/IsiX/Plugins'
        user = folder / 'User/Library/Application Support/IsiX/Plugins'
        system.mkdir(parents=True)
        user.mkdir(parents=True)
        shutil.copytree(fixtures / 'QAOsiriX.osirixplugin', system / 'QAOsiriX.osirixplugin')
        (user / 'QAOsiriX.osirixplugin').symlink_to(system / 'QAOsiriX.osirixplugin')
    shared = scenario('isolated-with-a-link-to-the-computers-bundle', DEVELOPMENT, True, recovery=False, prepare=across)
    if shared:
        if shared['listedPlugins'].count('QAOsiriX') != 2 or shared['loadedPlugins'].count('QAOsiriX') != 2:
            failures.append(f'a link to the computer\'s bundle: listed {shared["listedPlugins"]}, loaded {shared["loadedPlugins"]}')
        if shared['alerts'] or EXCEPTION in shared['stderr']:
            failures.append(f'a link to the computer\'s bundle: alerts {shared["alerts"]}, or the reading of a folder stopped')
        if 'it is the same bundle as' not in shared['stderr']:
            failures.append('a link to the computer\'s bundle: the log does not say the second entry is the same bundle')

    # A launch after the single offer was answered: the Horos folder has QA 2.0
    # and IsiX has 1.0, as after the installer of a plugin updated it there.
    # The launch offers it once, the probe answers Import, and the 2.0 loads in
    # that launch. The plugins IsiX does not have were there when the record
    # of what was offered began: taken as declined, they are not offered.
    def updated(support):
        (support / 'IsiX/.ImportLegacyPlugins.json').write_text('[]')
        shutil.copytree(fixtures / 'QA.horosplugin', support / 'IsiX/Plugins/QA.horosplugin')
        shutil.copytree(fixtures / 'QA.osirixplugin', support / 'Horos/Plugins/QA.osirixplugin')
    offered = scenario('release-launch-after-an-update-in-the-horos-folder', RELEASE, False, recovery=False,
                       prepare=updated, extra=['--ProbeCopyLegacyPlugins'])
    if offered:
        if offered['alerts'] != ['Import Plugins from Horos or OsiriX'] or offered['alertButtons'] != [['Import', 'Not Now']]:
            failures.append(f'a launch after an update: alerts {offered["alerts"]}, with {offered["alertButtons"]}')
        if not offered['loadOf'].get('QA.horosplugin', '').startswith('2.0 Loaded'):
            failures.append(f'a launch after an update: QA is {offered["loadOf"].get("QA.horosplugin")!r}')
        record = offered['support'] / 'IsiX/.ImportLegacyPlugins-offered.json'
        versions = json.loads(record.read_text()) if record.is_file() else None
        if versions != {'qa': '2.0', 'qalegacy': '1.0', 'qastore': '1.0'}:
            failures.append(f'a launch after an update: the record of what was offered is {versions}')
        if (offered['support'] / 'IsiX/Plugins/QALegacy.horosplugin').exists() or (offered['support'] / 'IsiX/Plugins/QAStore.osirixplugin').exists():
            failures.append('a launch after an update: plugins that were not offered were copied')
        if snapshot(fixtures / 'QA.osirixplugin') != snapshot(offered['support'] / 'Horos/Plugins/QA.osirixplugin'):
            failures.append('a launch after an update: the source folder changed')

    copied = scenario('copy-legacy-plugins', DEVELOPMENT, True, recovery=False, copy_legacy=True)
    if copied:
        if copied['alerts'] != ['Copy plugins to IsiX?']:
            failures.append(f'import: expected a single prompt, got {copied["alerts"]}')
        if set(copied['listedPlugins']) != {'QAUniversal', 'QAOsiriX'} or copied['loadedPlugins'] != ['QAUniversal']:
            failures.append(f'import: listed {copied["listedPlugins"]}, loaded {copied["loadedPlugins"]}')
        support = copied['isolated'] / 'User/Library/Application Support'
        for product, plugin in (('Horos', 'Plugins/QAUniversal.horosplugin'),
                                ('OsiriX', 'Plugins Disabled/QAOsiriX.osirixplugin')):
            source = support / product / plugin
            destination = support / 'IsiX' / plugin
            if not source.is_dir() or not destination.is_dir() or snapshot(source) != snapshot(destination):
                failures.append(f'import: source and copied plugin differ for {plugin}')

if failures:
    for failure in failures:
        print('FAIL: ' + failure)
    sys.exit(1)
print('PASS: discovery and listing use only the IsiX folders; the release probe loads .isixplugin, .horosplugin '
      'and .osirixplugin from IsiX. Crash recovery, isolated development, links in the plugins folders, the one-time '
      'copy prompt and the offer of a later launch pass.')
