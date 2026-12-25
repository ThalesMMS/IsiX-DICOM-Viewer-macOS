#!/usr/bin/env python3
"""What the store package loads: the version 1 plugins inside itself, and nothing else.

The package of the store channel (MACAPPSTORE, Horos/Configuration/AppStore.xcconfig)
is sealed and sandboxed. Its plugins come inside it, signed with it, each with
a switch the user keeps, on by default. It reads no plugins folder of the user
or of the computer, takes no plugin from the command line, loads no plugin of
the former API, moves nothing out of the package, and installs, removes,
updates and downloads nothing.

The rule is PluginChannelRule (IsiXPluginLoading), whose module test holds the
cases: a bundle is loaded when it is an entry of the package's PlugIns folder,
a `.isixplugin`, and not switched off. Read here, in the sources as the store
channel compiles them:
- the discovery offers the bundles of the package's PlugIns folder to the
  version 1 loader and does none of the direct channel's discovery;
- the version 1 loader asks the rule before anything else, whoever calls it,
  and keeps its checks of protected mode and of the signature;
- the loader of the former API and the loader by path stay empty, and so do
  installation, activation, moving, deletion and the update checks;
- the plugin manager lists what the rule gives a switch, writes the switches,
  and has no command that installs, removes, downloads or shows a folder;
- the Plugins menu stays, and its placeholders lead nowhere;
- a plugin inside the package that the previous launch did not finish loading
  is switched off before any plugin is opened, and the user is told which one
  it was, once (EmbeddedPluginRecovery, with its cases in the module test).
The direct channel keeps its discovery: the same reading finds it unchanged.

What the package carries comes from Plugins/BuiltIn: the list
BuiltInPlugins.json, and a folder per plugin with a snapshot of its own
repository (Swift sources, the Objective-C some have with the bridging header
the Swift sees it through, Info.plist, the resources it reads at run time, its
licence files and ORIGIN.md, whose list of files and SHA-256 is the folder as
it is), with no build product and no project. A plugin whose build is more
than its Swift (TotalSegmentator: an engine, MLX and its Metal library) is
fetched instead: its line gives its repository on GitHub, the revision and the
script that builds it. Its ORIGIN.md names the same repository and revision
and inventories the local sources adapted in a disposable copy.
tools/build-isix-builtin-plugins.py
builds them, optimized and exporting nothing, against the IsiXPluginKit of the
application, refusing code in another language, and embeds them: each signed, then the application over them with
its entitlements and runtime kept. script/build_appstore.sh does that in both
of its modes, after the application is made and before it is audited and
described (--local) or exported (--export), and checks the exported package
has them signed as the application is; build_release.sh and build_and_run.sh,
which make the GitHub package and the development build, do not name them.
The builder itself is run by tests/test-builtin-plugins-build.py.

And what else the store package must not do, read the same way: register the
Distributed Objects name of the former SDK, which its sandbox refuses; and,
in both channels, advertise over Bonjour a DICOM listener that does not listen.
Its Plugins menu names the window as the window and the alerts do.
"""
from pathlib import Path
import hashlib
import importlib.util
import json
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)
        print('FAIL:', message)


def channels(text):
    """The lines of a source that are not directives, each with its number and
    whether the store channel and the direct channel compile it."""
    conditions, lines = [], []
    for number, line in enumerate(text.splitlines()):
        directive = line.strip()
        if directive.startswith('#if'):
            conditions.append({'MACAPPSTORE': True, '!MACAPPSTORE': False}.get(directive[3:].strip()))
        elif directive.startswith('#elseif'):
            conditions[-1] = None
        elif directive.startswith('#else'):
            conditions[-1] = None if conditions[-1] is None else not conditions[-1]
        elif directive.startswith('#endif'):
            conditions.pop()
        else:
            lines.append((number, line, all(condition is not False for condition in conditions),
                          all(condition is not True for condition in conditions)))
    return lines


def member(text, start, end='\n    }\n'):
    at = text.index(start)
    return text[at:text.index(end, at) + len(end)]


def body(text, start, store=True):
    """The code of a member's body as a channel compiles it, by the conditions
    of the whole file: no signature, no closing brace, no comment and no empty
    line."""
    first = text[:text.index(start)].count('\n')
    last = first + member(text, start).count('\n') - 1
    code = [line.strip() for number, line, in_store, in_direct in channels(text)
            if first < number < last and (in_store if store else in_direct)]
    return [line for line in code if line and not line.startswith('//')]


def in_order(code, *parts):
    text, at = '\n'.join(code), 0
    for part in parts:
        at = text.find(part, at)
        if at < 0:
            return False
        at += len(part)
    return True


configuration = (ROOT / 'Horos/Configuration/AppStore.xcconfig').read_text(encoding='utf-8')
check('SWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) MACAPPSTORE' in configuration
      and 'GCC_PREPROCESSOR_DEFINITIONS = $(inherited) MACAPPSTORE=1' in configuration,
      'the store configuration no longer defines MACAPPSTORE for Swift and Objective-C')

# The rule, as the module states it for the store channel.
rule = (ROOT / 'Modules/IsiXPluginLoading/Sources/PluginChannelRule.swift').read_text(encoding='utf-8')
check('''        case .appStore:
            guard candidate.location == .insidePackage else { return .outsidePackage }
            guard kind == .version1 else { return .formerAPI }
            if let identifier = candidate.identifier, !switches.isOn(identifier) { return .switchedOff }
            return .load
''' in rule, 'the rule of the store channel is no longer: inside the package, version 1, not switched off')
check('return parent == folder ? .insidePackage : .pluginsFolder' in rule,
      'a bundle is no longer inside the package only as an entry of its PlugIns folder')
check((ROOT / 'Modules/IsiXPluginLoading/Tests/PluginChannelRuleTests.swift').exists(), 'the cases of the rule have no module test')

# A switch is a list of the plugins turned off, with nothing registered: on by default.
preferences = (ROOT / 'Modules/IsiXPreferences/Sources/ApplicationPreferences.swift').read_text(encoding='utf-8')
check('    public static let embeddedPluginsSwitchedOff = PreferenceKey<[String]?>("IsiXEmbeddedPluginsSwitchedOff")\n' in preferences,
      'the switches are no longer kept as the plugins turned off, with no registered value')

manager = (SOURCES / 'PluginManager.swift').read_text(encoding='utf-8')
version1 = (SOURCES / 'PluginManager+IsiXPlugins.swift').read_text(encoding='utf-8')

# The discovery runs in both channels, and is not the same one.
check('PluginManager.discoverPlugins()' in body(manager, '    public override init() {'),
      'the store channel no longer discovers its plugins at launch')
DISCOVERY = '    @objc public class func discoverPlugins() {'
store, direct = body(manager, DISCOVERY), body(manager, DISCOVERY, store=False)
check('PluginManager.loadEmbeddedPlugins()' in store and 'PluginManager.loadEmbeddedPlugins()' not in direct,
      'the discovery of the store channel no longer loads the plugins inside the package, or the direct one does')
DIRECT_ONLY = ['takePluginsOutOfApplication', 'discoveryFolders', 'userPluginsDomain', 'systemPluginsDomain', '--LoadPlugin',
               'ProcessInfo', 'builtInPlugInsPath', 'contentsOfDirectory', 'DoNotLoad.txt', 'PluginFolderScan', 'SameNamePlugins',
               'PluginManager.loadPlugin(atPath', 'PluginUpdateRecovery', 'PluginManager.movePlugin', 'PluginsNotLoadedNotice']
for word in DIRECT_ONLY:
    check(not any(word in line for line in store), f'the discovery of the store channel reaches {word}')
    check(any(word in line for line in direct), f'the discovery of the direct channel no longer reaches {word}')
check(in_order(store, 'Registry.set(\\.plugins, NSMutableDictionary())', 'PluginManager.loadEmbeddedPlugins()',
               'T2FitMapFilter.register(in: plugins)'),
      'the store channel no longer sets the registry up, loads its plugins and registers the application\'s own filters')

# Moving a plugin out of the package is the direct channel's alone.
check(manager.count('takePluginsOutOfApplication()') == 2 and manager.count('BundledPluginMigration(') == 1
      and 'BundledPluginMigration(' in member(manager, '    private class func takePluginsOutOfApplication() -> Set<String> {'),
      'the move of plugins out of the application is reached from somewhere else than the direct discovery')

# What the store channel's discovery is: the package's PlugIns folder, through the version 1 loader.
check(body(version1, '    class func embeddedPlugins() -> [EmbeddedPlugin] {')
      == ['EmbeddedPlugins.list(inPlugInsFolder: Bundle.main.builtInPlugInsURL)'],
      'the store channel lists something else than the PlugIns folder of its package')
check(body(version1, '    class func loadEmbeddedPlugins() {')
      == ['PluginManager.switchOffEmbeddedPluginThatStoppedTheLaunch()',
          'for plugin in PluginManager.embeddedPlugins() {', 'PluginManager.loadIsiXPlugin(atPath: plugin.url.path)', '}'],
      'the store channel offers its loader something else than the bundles inside its package, '
      'or no longer looks first for a plugin that stopped the previous launch')

# A plugin inside the package that the previous launch did not finish loading: the note the loader
# keeps while a plugin loads is read and removed, the rule says which plugin is switched off, the
# switch is stored where the loader reads it, and one alert names the plugin.
RECOVERY = '    class func switchOffEmbeddedPluginThatStoppedTheLaunch() {'
recovery = body(version1, RECOVERY)
check(in_order(recovery, 'PluginManager.crashMarkerPath()', 'guard FileManager.default.fileExists(atPath: notePath) else { return }',
               'PluginCrashMarker(contents:', 'try? FileManager.default.removeItem(atPath: notePath)',
               'EmbeddedPluginRecovery(note: note, embedded: PluginManager.embeddedPlugins(), rule: PluginManager.embeddedPluginRule())',
               'guard let stopped = recovery.stopped else {', 'return',
               'PreferencesSource.process.preferences.set(recovery.switches.stored, for: ApplicationPreferences.embeddedPluginsSwitchedOff)',
               'HorosAlertPanel.runInformational(', 'stopped.name'),
      'the store channel no longer reads and removes the note of the previous launch, switches the plugin it names off '
      'and then says which one it was')
check('\n'.join(recovery).count('HorosAlertPanel.') == 1 and '\n'.join(recovery).count('removeItem') == 1,
      'the plugin that stopped the previous launch is said more than once, or its note is not removed once')
for word in ('movePlugin', 'PluginUpdateRecovery', 'PluginQuarantine', 'ProtectedMode', 'trashItem', '.moveItem', 'copyItem'):
    check(not any(word in line for line in recovery), f'the recovery of the store channel reaches {word}: the package is sealed')
check(not body(version1, RECOVERY, store=False), 'the direct channel compiles the recovery of the store channel')
check('guard let path else { return }\n        let note = PluginCrashMarker(pluginPath: path, phase: phase).contents' in manager
      and 'PluginManager.startProtectForCrash(withPath: resolved)' in body(version1, '    class func loadIsiXPlugin(atPath path: String!) {'),
      'the version 1 loader no longer leaves the note the recovery reads while a plugin loads')
check('public struct EmbeddedPluginRecovery' in rule and 'note.phase == .loading' in rule
      and 'rule.hasSwitch($0.candidate) && rule.verdict(for: $0.candidate) == .load' in rule,
      'the recovery rule is no longer: a plugin the rule loads, with a switch, that was loading')
check('@Suite struct EmbeddedPluginRecoveryTests' in (ROOT / 'Modules/IsiXPluginLoading/Tests/PluginChannelRuleTests.swift').read_text(encoding='utf-8'),
      'the cases of the recovery rule have no module test')
switches = body(version1, '    class func embeddedPluginRule() -> PluginChannelRule {')
check(in_order(switches, 'PluginChannelRule(channel: .appStore,',
               'PluginSwitches(stored: PreferencesSource.process.preferences[ApplicationPreferences.embeddedPluginsSwitchedOff])'),
      'the rule the store channel asks is not the store channel\'s, or does not read the switches')
for start in ('    class func embeddedPlugins() -> [EmbeddedPlugin] {', '    class func loadEmbeddedPlugins() {',
              '    class func embeddedPluginRule() -> PluginChannelRule {'):
    check(not body(version1, start, store=False), f'the direct channel compiles{start.strip().removeprefix("class func").split("(")[0]}')

# The version 1 loader asks the rule first, whoever calls it, then checks what it always checked.
LOADER = '    class func loadIsiXPlugin(atPath path: String!) {'
loader = body(version1, LOADER)
check(in_order(loader, 'PluginManager.embeddedPluginRule().verdict(for: EmbeddedPlugins.candidate(',
               'plugInsFolder: Bundle.main.builtInPlugInsURL))', 'guard verdict == .load else {', 'return', '}',
               'DCMPix.isRunOsiriXInProtectedModeActivated() == false', 'PluginManager.isPluginBundleSignatureValid(path)',
               'PluginManager.startProtectForCrash(withPath: resolved)', 'IsiXPluginHost.shared.loadPlugin(at: URL(fileURLWithPath: resolved))'),
      'the version 1 loader of the store channel no longer asks the rule before protected mode, the signature and the load')
direct_loader = body(version1, LOADER, store=False)
check(not any('embeddedPluginRule' in line for line in direct_loader)
      and in_order(direct_loader, 'DCMPix.isRunOsiriXInProtectedModeActivated() == false', 'PluginManager.isPluginBundleSignatureValid(path)',
                   'IsiXPluginHost.shared.loadPlugin(at: URL(fileURLWithPath: resolved))'),
      'the version 1 loader of the direct channel changed: it asks the store rule, or lost a check')

# Nothing else loads, installs, moves or removes a plugin in the store channel.
RETURNS_NOTHING = {'return nil', 'return false', 'return []'}
for start in ('    class func loadPluginBundle(_ path: String!) {',
              '    public class func loadPlugin(atPath path: String!) {',
              '    public class func installPlugin(fromPath path: String!) {',
              '    public class func movePlugin(fromPath sourcePath: String!, toPath destinationPath: String!) -> Bool {',
              '    class func replaceInstalledPlugin(at installed: URL, with source: URL) throws {',
              '    public class func activatePlugin(withName pluginName: String!) {',
              '    public class func deactivatePlugin(withName pluginName: String!) {',
              '    public class func changeAvailabilityOfPlugin(withName pluginName: String!, to availability: String!) {',
              '    public class func createDirectory(_ directoryPath: String!) {',
              '    public class func deletePlugin(withName pluginName: String!, availability: String!, isActive: Bool) -> String! {',
              '    @objc public class func activeDirectories() -> [Any]! {',
              '    @objc public class func inactiveDirectories() -> [Any]! {',
              '    @objc public class func pluginsList() -> [Any]! {',
              '    nonisolated func checkForUpdatesInBackground(_ sender: Any!) {'):
    name = start.split('func ')[1].split('(')[0]
    check(set(body(manager, start)) <= RETURNS_NOTHING, f'{name} does something in the store channel')
    check(body(manager, start, store=False) not in ([], body(manager, start)), f'{name} no longer does its work in the direct channel')
# Both entry points forward to the same channel-specific implementation.
for start in ('    public func checkForUpdates(_ sender: Any!) {',
              '    public func displayUpdateMessage(_ messageDictionary: NSDictionary!) {'):
    for store in (True, False):
        check(body(manager, start, store=store) == ['checkForUpdatesInBackground(nil)'],
              f'{start} must only forward to the channel-specific update check')
updates = '    nonisolated func checkForUpdatesInBackground(_ sender: Any!) {'
check(not body(manager, updates) and 'PluginCatalogPane.checkUpdates()' in '\n'.join(body(manager, updates, store=False)),
      'only the direct channel may check the plugin catalog')
check(manager.count('registerFormerPlugin(') == 2
      and 'registerFormerPlugin(atPath: resolved, declaration: declaration)' in member(manager, '    class func loadPluginBundle(_ path: String!) {'),
      'a plugin of the former API is registered from somewhere else than its loader, which the store channel leaves empty')
requests = (SOURCES / 'ExternalRequestHandler.swift').read_text(encoding='utf-8')
check(not body(requests, '    func installPlugins(_ paths: [Any]) {'), 'a plugin handed to the application is installed in the store channel')
bridge = (SOURCES / 'PluginManager+CAPI.m').read_text(encoding='latin-1')
check('BOOL PluginManagerCAPILoadBundle(NSBundle *bundle, NSError **error)\n{\n    return [bundle loadAndReturnError:error];\n}\n' in bridge,
      'the bundle loader of the version 1 path does not load in every channel')
check('BOOL PluginManagerCAPIPreflightBundle(NSBundle *bundle, NSError **error)\n{\n    #ifdef MACAPPSTORE\n    return NO;\n' in bridge,
      'the preflight of a plugin to install answers in the store channel')

# The placeholders of the empty plugin menus are text: disabled, and they open nothing, in both channels.
VALIDATION = '    class func validateMenuItem(_ item: NSMenuItem) -> Bool {'
check(body(version1, VALIDATION) == body(version1, VALIDATION, store=False) == ['item.action != NSSelectorFromString("noPlugins:")'],
      'the placeholders of the empty plugin menus are not disabled in both channels')
check(not body(manager, '    class func noPlugins(_ sender: Any!) {') and not body(manager, '    class func noPlugins(_ sender: Any!) {', store=False),
      'a placeholder of an empty plugin menu does something when chosen')

# The plugin manager of the store channel: a list of switches.
controller = (SOURCES / 'PluginManagerController.swift').read_text(encoding='utf-8')
check(controller.count('\n#if MACAPPSTORE\n') == 1 and controller.count('\n#else\n') == 1, 'PluginManagerController.swift is no longer one class per channel')
window = [line.strip() for line in controller[controller.index('\n#if MACAPPSTORE\n'):controller.index('\n#else\n')].splitlines()]
window = [line for line in window if line and not line.startswith('//')]
for word in ('NSOpenPanel', 'NSSavePanel', 'installPlugin', 'deletePlugin', 'activatePlugin', 'deactivatePlugin', 'movePlugin',
             'changeAvailability', 'loadPlugin', 'ownload', 'URLSession', 'NSWorkspace', 'FileManager', 'trashItem', 'removeItem',
             'Install Plugin', 'Import Plugins'):
    check(not any(word in line for line in window), f'the plugin manager of the store channel names {word}')
check(in_order(window, 'public override func showWindow(_ sender: Any?) {', 'window = makeWindow()', 'fillRows()', 'super.showWindow(sender)'),
      'the plugin manager of the store channel no longer opens a window made in code')
check(in_order(window, 'let rule = PluginManager.embeddedPluginRule()',
               'listed = PluginManager.embeddedPlugins().filter { rule.hasSwitch($0.candidate) }',
               'toggle.state = rule.verdict(for: plugin.candidate) == .switchedOff ? .off : .on'),
      'the plugin manager of the store channel no longer lists what the rule gives a switch, as the rule reads it')
check(in_order(window, 'var switches = PluginSwitches(stored: preferences[ApplicationPreferences.embeddedPluginsSwitchedOff])',
               'switches.set(sender.state == .on, for: identifier)',
               'preferences.remove(ApplicationPreferences.embeddedPluginsSwitchedOff)',
               'preferences.set(switches.stored, for: ApplicationPreferences.embeddedPluginsSwitchedOff)'),
      'a switch of the plugin manager is no longer written where the rule reads it')
check(any('NSLocalizedString("Restart IsiX DICOM Viewer to apply the changes to the plugins.", comment: "")' in line for line in window),
      'the plugin manager of the store channel no longer says that a change is for the next launch')
check(not any('IsiXPluginHost' in line or 'loadIsiXPlugin' in line for line in window),
      'a switch of the plugin manager loads or unloads a plugin at once')

# The Plugins menu stays in the store channel; only the update checks leave the menus.
channel = (SOURCES / 'DistributionChannel.swift').read_text(encoding='utf-8')
menu = body(channel, '    @MainActor static func configureMenu(_ menu: NSMenu?) {')
check(in_order(menu, 'if item.action == NSSelectorFromString("checkForUpdates:") {', 'menu.removeItem(item)', 'configureMenu(item.submenu)')
      and not any('PluginManagerController' in line for line in menu),
      'the store channel removes the Plugins menu, or keeps the update checks')
check(not body(channel, '    @MainActor static func configureMenu(_ menu: NSMenu?) {', store=False), 'the direct channel changes its menus')

# The plugin manager's item in the Plugins menu says the window's name, in the
# menu of every build: the nib names it, not the store's controller.
main_menu = (ROOT / 'Horos/Resources/en.lproj/MainMenu.xib').read_text(encoding='utf-8')
check('<menuItem title="Plugin Manager..." id="12989">' in main_menu
      and 'awakeFromNib' not in controller[controller.index('\n#if MACAPPSTORE\n'):controller.index('\n#else\n')],
      'the Plugins menu names the plugin manager otherwise than its window and the alerts do')

# The plugins the package carries: the list, and a snapshot of each plugin's repository.
BUILT_IN = ROOT / 'Plugins/BuiltIn'
spec = importlib.util.spec_from_file_location('builtin_plugins', ROOT / 'tools/build-isix-builtin-plugins.py')
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)
entries = tool.manifest()
CARRIED = {'IsiXBackup', 'TransferSyntaxFinder', 'Dcmtag2table', 'IsiXAIChat', 'AnySeg', 'TotalSegmentator'}
check(CARRIED <= {entry['folder'] for entry in entries},
      f'the list of the plugins the store package carries lost one of {sorted(CARRIED)}')
manifest_lines = (BUILT_IN / 'BuiltInPlugins.json').read_text(encoding='utf-8').splitlines()
check(all(sum(f'"folder": "{entry["folder"]}"' in line for line in manifest_lines) == 1 for entry in entries),
      'a plugin of the list is not one line of BuiltInPlugins.json')
products = [path for path in BUILT_IN.rglob('*')
            if path.suffix in ('.isixplugin', '.xcodeproj', '.framework', '.dSYM', '.o', '.swiftmodule', '.a', '.dylib')
            or path.name in ('SDK', 'Package.swift', 'project.pbxproj')
            or (path.is_file() and path.open('rb').read(4) in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe'))]
check(not products, f'Plugins/BuiltIn holds build products or projects: {products[:3]}')
fetched = [entry for entry in entries if tool.is_fetched(entry)]
for entry in fetched:
    folder = BUILT_IN / entry['folder']
    origin = (folder / 'ORIGIN.md').read_text(encoding='utf-8')
    if entry['folder'] == 'TotalSegmentator':
        listed = {path: digest for digest, path in re.findall(r'^([0-9a-f]{64})  (\S[^\n]*)$', origin, re.M)}
        present = {path.relative_to(folder).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
                   for path in folder.rglob('*') if path.is_file() and path.name != 'ORIGIN.md'}
        check(present == listed and 'Plugin/Sources/SeriesPlan.swift' in listed,
              'the local TotalSegmentator adapters no longer match their inventory')
        check(all(re.fullmatch(r'Plugin/(Info\.plist|Resources/(en|pt-BR)\.lproj/(InfoPlist|Localizable)\.strings'
                               r'|Sources/\w+\.swift)|Tests/\w+\.swift', path) for path in present),
              'the local TotalSegmentator adapters include an unexpected file')
        with tempfile.TemporaryDirectory() as scratch:
            checkout = Path(scratch) / 'checkout'
            (checkout / 'Plugin/Sources').mkdir(parents=True)
            upstream = checkout / 'Plugin/Sources/Chooser.swift'
            upstream.write_text('original')
            (checkout / 'engine').write_text('pinned')
            staged = tool.build_sources(entry, checkout, scratch)
            check(upstream.read_text() == 'original' and (staged / 'engine').read_text() == 'pinned'
                  and not (staged / 'Tests').exists() and not (checkout / 'Plugin/Sources/SeriesPlan.swift').exists()
                  and all(hashlib.sha256((staged / name).read_bytes()).hexdigest() == digest
                          for name, digest in present.items() if name.startswith('Plugin/')),
                  'the staged TotalSegmentator adapters modified the checkout or misplaced files')
            copy_root = Path(scratch) / 'BuiltIn'
            shutil.copytree(folder, copy_root / entry['folder'])
            tool.BUILT_IN = copy_root
            try:
                (copy_root / entry['folder'] / 'Plugin/Sources/SeriesPlan.swift').write_text('changed')
                try:
                    tool.build_sources(entry, checkout, Path(scratch) / 'changed')
                    check(False, 'a modified TotalSegmentator adapter was accepted without its new checksum')
                except SystemExit as error:
                    check('ORIGIN.md' in str(error), 'the builder rejected the adapter for an unrelated reason')
            finally:
                tool.BUILT_IN = BUILT_IN
    else:
        check(sorted(path.name for path in folder.rglob('*')) == ['ORIGIN.md'],
              f'{entry["folder"]} is built from its repository, and its folder holds more than ORIGIN.md')
    if entry['folder'] == 'AnySeg':
        with tempfile.TemporaryDirectory() as scratch:
            checkout = Path(scratch) / 'checkout'
            (checkout / 'script').mkdir(parents=True)
            package = '.product(name: "MLX", package: "mlx-swift")'
            script = "OBJECTS = ['AnySegEngine', 'MLX', 'Cmlx']\nargs = ['EXCLUDED_SOURCE_FILE_NAMES=*_nax.cpp',]"
            (checkout / 'Package.swift').write_text(package)
            (checkout / 'script/build.py').write_text(script)
            staged = tool.build_sources(entry, checkout, scratch)
            build = (staged / 'script/build.py').read_text()
            compile(build, 'script/build.py', 'exec')
            check('moduleAliases: ["MLX": "IsiXAnySegMLX"]' in (staged / 'Package.swift').read_text()
                  and "'IsiXAnySegMLX'" in build and '-DCmlx=IsiXAnySegCmlx' in build
                  and '-Dmlx_swift_Cmlx_SWIFTPM_MODULE_BUNDLER_FINDER=IsiXAnySegBundleFinder' in build
                  and (checkout / 'Package.swift').read_text() == package
                  and (checkout / 'script/build.py').read_text() == script,
                  'the staged MLX build lost its private class names or touched the checkout')
            (checkout / 'Package.swift').write_text(package + package)
            try:
                tool.build_sources(entry, checkout, Path(scratch) / 'changed')
                check(False, 'ambiguous package reference accepted')
            except SystemExit as error:
                check('MLX class isolation' in str(error), 'unexpected staging failure')
    source = re.search(r'^\| Source \| (https://github\.com/ThalesMMS/\S+), branch `[^`]+` \|$', origin, re.M)
    check(source and entry['repository'] in (source.group(1), source.group(1) + '.git')
          and f'| Revision | `{entry["revision"]}` ' in origin and '| Licence | LGPL-3.0-only' in origin,
          f'{entry["folder"]}/ORIGIN.md does not give the repository and revision of the list, and the licence')
carried_count = len(entries)
entries = [entry for entry in entries if not tool.is_fetched(entry)]
modules = set()
for entry in entries:
    folder = BUILT_IN / entry['folder']
    settings = tool.plugin(entry)
    modules.add(settings['module'])
    for name in ('Info.plist', 'LICENSE', 'COPYING', 'COPYING.LESSER', 'ORIGIN.md'):
        check((folder / name).is_file(), f'{entry["folder"]} has no {name}')
    check('SPDX-License-Identifier: LGPL-3.0-only' in (folder / 'LICENSE').read_text(encoding='utf-8'),
          f'{entry["folder"]} is not under LGPL-3.0-only')
    origin = (folder / 'ORIGIN.md').read_text(encoding='utf-8')
    check(re.search(r'^\| Source \| https://github\.com/ThalesMMS/\S+, branch `[^`]+` \|$', origin, re.M)
          and re.search(r'^\| Revision \| `[0-9a-f]{40}` ', origin, re.M) and '| Licence | LGPL-3.0-only' in origin
          and '## Left out' in origin, f'{entry["folder"]}/ORIGIN.md does not give the repository, branch, revision, licence and what was left out')
    listed = dict((path, digest) for digest, path in re.findall(r'^([0-9a-f]{64})  (\S[^\n]*)$', origin, re.M))
    present = {path.relative_to(folder).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
               for path in folder.rglob('*') if path.is_file() and path.name != 'ORIGIN.md'}
    check(listed == present, f'{entry["folder"]}/ORIGIN.md does not list the folder as it is: '
          f'{sorted(set(listed.items()) ^ set(present.items()))[:3]}')
    info = settings['info']
    check(info.get('CFBundleExecutable') == settings['module'] and str(info.get('CFBundleGetInfoString', '')).strip(),
          f'{entry["folder"]}/Info.plist does not name its module as executable, or gives the manager no line')
    check(settings['sources'] and all(path.suffix == '.swift' for path in settings['sources']),
          f'{entry["folder"]} has no Swift sources')
check(len(modules) == len(entries), 'two plugins of the list would be the same bundle')
backup = tool.plugin(next(entry for entry in entries if entry['folder'] == 'IsiXBackup'))
check(sorted(destination for _, destination in backup['resources'])
      == ['en.lproj/InfoPlist.strings', 'en.lproj/Localizable.strings', 'pt-BR.lproj/InfoPlist.strings', 'pt-BR.lproj/Localizable.strings'],
      'the strings of IsiXBackup no longer go to its bundle\'s Contents/Resources/<language>.lproj')
finder = tool.plugin(next(entry for entry in entries if entry['folder'] == 'TransferSyntaxFinder'))
check({'en.lproj/Localizable.strings', 'pt-BR.lproj/Localizable.strings'} <= {destination for _, destination in finder['resources']},
      'the window of Transfer Syntax Finder no longer reads its texts from its bundle, in English and pt-BR')
# The line the plugin manager shows under each plugin's name, in English and pt-BR: the
# InfoPlist.strings of each language, which the manager reads in the application's language.
check('languages: [String] = Bundle.main.preferredLocalizations' in rule and 'localizedInfo(ofBundleAt: url, info: info, languages: languages' in rule,
      'the plugin manager no longer reads a plugin\'s name and line in the localization of the application\'s languages')
for entry in entries:
    lines = {}
    for path, destination in tool.plugin(entry)['resources']:
        language, _, name = destination.partition('/')
        if name == 'InfoPlist.strings':
            shown = subprocess.run(['plutil', '-convert', 'json', '-o', '-', str(path)], capture_output=True)
            lines[language] = json.loads(shown.stdout).get('CFBundleGetInfoString', '').strip() if shown.returncode == 0 else ''
    check(set(lines) >= {'en.lproj', 'pt-BR.lproj'} and all(lines.values()) and lines.get('en.lproj') != lines.get('pt-BR.lproj'),
          f'{entry["folder"]} does not give the plugin manager its line in English and pt-BR: {lines}')
chat = tool.plugin(next(entry for entry in entries if entry['folder'] == 'IsiXAIChat'))
check([path.name for path in chat['objc']] == ['IXACExceptionTrap.m']
      and chat['bridgingHeader'] is not None and chat['bridgingHeader'].name == 'IsiXAIChat-Bridging-Header.h',
      'IsiX AI Chat\'s Objective-C exception trap is no longer compiled, or its Swift no longer sees it through its bridging header')
check(all(not tool.plugin(entry)['objc'] and tool.plugin(entry)['bridgingHeader'] is None
          for entry in entries if entry['folder'] != 'IsiXAIChat'),
      'a plugin of the list other than IsiX AI Chat compiles Objective-C')

# A folder with code in another language, or with two bridging headers, is refused.
with tempfile.TemporaryDirectory(prefix='isix-builtin-folder-') as scratch:
    tool.BUILT_IN = Path(scratch)
    sample = Path(scratch) / 'Sample'
    (sample / 'Sources').mkdir(parents=True)
    shutil.copy2(BUILT_IN / 'IsiXAIChat/Info.plist', sample / 'Info.plist')
    (sample / 'Sources/Entry.swift').write_text('final class Entry {}\n')
    (sample / 'Sources/Trap.m').write_text('')
    (sample / 'Sources/A-Bridging-Header.h').write_text('')
    accepted = tool.plugin({'folder': 'Sample', 'swiftVersion': '5'})
    check([path.name for path in accepted['objc']] == ['Trap.m'] and accepted['bridgingHeader'].name == 'A-Bridging-Header.h',
          'a folder with Swift, Objective-C and one bridging header is not built as such')
    for name in ('B-Bridging-Header.h', 'Native.cpp'):
        (sample / 'Sources' / name).write_text('')
        try:
            tool.plugin({'folder': 'Sample', 'swiftVersion': '5'})
            check(False, f'a folder with {name} besides its sources is accepted')
        except SystemExit:
            pass
        (sample / 'Sources' / name).unlink()
    tool.BUILT_IN = BUILT_IN

# The builder: the example builder, extended; optimized, exporting nothing, signed, then the application over them.
example = (ROOT / 'tools/build-isix-example-plugin.py').read_text(encoding='utf-8')
check("sorted((plugin / 'Sources').rglob('*.swift'))" in example and "'-swift-version', swift_version" in example
      and "for source, destination in resources:" in example and "'--sign', identity" in example
      and in_order(example.splitlines(), "for index, source in enumerate(objc_sources):", "'xcrun', 'clang', '-c'",
                   "'-fobjc-arc'", "'-fvisibility=hidden'", "objects.append(str(obj))",
                   "'-import-objc-header', str(bridging_header)", "*extra, *files, *objects]"),
      'the example builder no longer takes nested sources, a language mode, Objective-C with its bridging header, '
      'resources and an identity')
builder_text = (ROOT / 'tools/build-isix-builtin-plugins.py').read_text(encoding='utf-8')
check(in_order(builder_text.splitlines(), 'def build(', 'sdk, archs = kit_folder(kit, scratch)', 'builder.build(sdk, output, arch',
               "swift_version=settings['swiftVersion'], optimize=True,",
               "objc_sources=settings['objc'], bridging_header=settings['bridgingHeader'],", "'-exported_symbols_list'",
               "subprocess.run(['codesign', '--verify', '--strict', str(bundle)], check=True)"),
      'the builder no longer builds each plugin against the kit, optimized, exporting nothing, and checks its signature')
check(in_order(builder_text.splitlines(), 'def embed(', "app / 'Contents' / 'Frameworks' / f'{KIT}.framework'",
               'identity = identity or signing_identity(app)', "bundles = build(kit, app / 'Contents' / 'PlugIns', names=names, identity=identity, dsyms=dsyms)",
               "'--preserve-metadata=identifier,entitlements,flags,runtime'",
               "subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)"),
      'the embedding no longer builds against the application\'s kit into its PlugIns, then signs the application over them, '
      'keeping its entitlements and runtime')

# The script: both modes embed them; the direct channel's scripts do not name them.
appstore = (ROOT / 'script/build_appstore.sh').read_text(encoding='utf-8')
check('exec "$ROOT_DIR/script/build_release.sh"' not in appstore
      and in_order(appstore.splitlines(), 'if [[ "$MODE" == --local ]]; then', '"$ROOT_DIR/script/build_release.sh"',
                   'python3 "$BUILTIN_PLUGINS" --embed "$STAGED_APP" --sign -',
                   'audit-release-bundle.py" "$STAGED_APP" --strict --notices --channel appstore',
                   'release-metadata.py"', 'mv "$STAGING/$item" "$OUTPUT/$item"', 'exit 0'),
      'the local store build no longer embeds the plugins, signed ad hoc, then audits and describes the package with them')
check(in_order(appstore.splitlines(), 'merge-appstore-archives.py', '--stage-package-notices',
               'python3 "$BUILTIN_PLUGINS" --embed "$APP" --dsyms "$ARCHIVE/dSYMs"', 'xcodebuild -exportArchive',
               "embedded = sorted(apps[0].glob('Contents/PlugIns/*.isixplugin'))",
               'if authority(bundle) != authority(apps[0]):'),
      'the export no longer embeds the plugins in the merged archive before exporting, or no longer checks them in the package')
for script in ('build_release.sh', 'build_and_run.sh'):
    text = (ROOT / 'script' / script).read_text(encoding='utf-8')
    check('build-isix-builtin-plugins' not in text and 'Plugins/BuiltIn' not in text,
          f'{script}, a script of the GitHub package or the development build, names the store package\'s plugins')
check('Plugins/BuiltIn' not in (ROOT / 'Horos.xcodeproj/project.pbxproj').read_text(encoding='utf-8'),
      'an Xcode target builds the store package\'s plugins')

# The store package registers no Mach name: the former SDK's Distributed Objects port is the direct channel's.
window_source = (SOURCES / 'BrowserController+Window.swift').read_text(encoding='utf-8')
registration = [(line.strip(), in_store, in_direct) for _, line, in_store, in_direct in channels(window_source)
                if 'horos_registerLegacyDistributedBrowser(self)' in line]
check(registration == [('if DistributionChannel.opensDistributedObjectsPort '
                        '{ BrowserController.horos_registerLegacyDistributedBrowser(self) }', True, True)]
      and '    static var opensDistributedObjectsPort: Bool { !isAppStore }\n' in channel
      and body(channel, '    @objc public static var isAppStore: Bool {') == ['true']
      and body(channel, '    @objc public static var isAppStore: Bool {', store=False) == ['false'],
      'the store package registers the Distributed Objects name its sandbox refuses, or the direct channel no longer does')

# Both channels: the DICOM Bonjour advertisement waits for a listener on the port it gives.
listener = (SOURCES / 'DICOMListenerController.swift').read_text(encoding='utf-8')
check('MACAPPSTORE' not in listener and in_order(body(listener, '    func restart() {'), 'if settings.publishesBonjour {',
                                                  'guard self.answersOnAdvertisedPort else {', 'return', 'self.publishBonjour()')
      and 'listeners().plain?.running() == true || preferences[NetworkPreferences.externalStoreSCP]'
      in member(listener, '    nonisolated var answersOnAdvertisedPort: Bool {'),
      'the DICOM listener is advertised over Bonjour while no listener answers on its port')

if failures:
    sys.exit(1)
print('store package plugins passed: only the version 1 plugins inside the package, by the rule, with their switches; '
      f'{carried_count} plugins carried ({len(fetched)} fetched from their repository), built and signed by the store build alone')
