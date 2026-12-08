#!/usr/bin/env python3
"""Compile both channel policies and verify their behavior and signed build entitlements."""
import private_tmpdir  # noqa: F401
from pathlib import Path
import os
import plistlib
import re
import subprocess
import tempfile
import uuid
import harness_defaults  # the harness's preferences stay in its own process
import process_graph_stand_in

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'


def store_lines(text):
    """The lines of a source that are not directives, each with whether the App Store build compiles it."""
    conditions, lines = [], []
    for line in text.splitlines():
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
            lines.append((line, all(condition is not False for condition in conditions)))
    return lines


# A source that `#if !MACAPPSTORE` leaves out of the App Store build as a whole
# declares types that build does not have. Any other source names them only
# where the same condition leaves the line out too: one use outside it and the
# App Store build no longer compiles, while every other build still does.
declaration = re.compile(r'^(?:@[\w.]+(?:\([^)]*\))?\s+)*(?:(?:public|internal|fileprivate|private|final|open|indirect)\s+)*'
                         r'(?:class|struct|enum|actor|protocol)\s+(\w+)')
texts = {path: store_lines(path.read_text(encoding='utf-8')) for path in sorted(sources.glob('*.swift'))}
left_out = {}
for path, lines in texts.items():
    code = [line for line, compiled in lines if compiled and line.strip() and not line.strip().startswith('//')
            and not line.startswith('import ')]
    if not code:
        for line, _ in lines:
            for name in declaration.findall(line):
                left_out[name] = path.name
assert {'UpdateInstaller', 'UpdateFeedClient'} <= set(left_out), sorted(left_out)
names = re.compile(r'(?<![\w.])(%s)\b' % '|'.join(map(re.escape, sorted(left_out))))
uses = sorted('%s:%s names %s, which %s keeps out of the App Store build' % (path.name, name, name, left_out[name])
              for path, lines in texts.items()
              for line, compiled in lines if compiled
              for name in names.findall(line.split('//')[0]))
assert not uses, '\n'.join(uses)
print('App Store sources passed: %d types left out of the build, named nowhere it compiles' % len(left_out))

# The instance variables exported for the plugins of the former SDK are fields
# of classes the App Store build compiles in a shorter form, without them: the
# linker's response file is a setting of the channel, which that build empties.
aliases = '-Wl,@$(SRCROOT)/Horos/Scripts/Horos/legacy-plugin-ivar-aliases.rsp'
pbxproj = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
assert aliases not in pbxproj and pbxproj.count('"$(HOROS_LEGACY_PLUGIN_IVAR_ALIASES)",') == 2
assert 'HOROS_LEGACY_PLUGIN_IVAR_ALIASES = %s\n' % aliases in (root / 'Horos/Horos.xcconfig').read_text()
assert 'HOROS_LEGACY_PLUGIN_IVAR_ALIASES =\n' in (root / 'Horos/Configuration/AppStore.xcconfig').read_text()
print('plugin instance variables passed: exported by the direct channel alone')

with tempfile.TemporaryDirectory(prefix='distribution-channels-') as temporary:
    work = Path(temporary)
    stub = work / 'PluginManagerController.swift'
    stub.write_text('import AppKit\n@MainActor final class PluginManagerController: NSWindowController {}\n')
    main = work / 'main.swift'
    main.write_text(harness_defaults.SWIFT + '''import AppKit
let domain = Bundle.main.bundleIdentifier!
defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
UserDefaults.standard.set(false, forKey: "MACAPPSTORE")
UserDefaults.standard.set(true, forKey: "CheckHorosUpdates")
UserDefaults.standard.set(true, forKey: "checkForUpdatesPlugins")
DistributionChannel.configurePreferences()
let store = CommandLine.arguments.last == "appstore"
precondition(DistributionChannel.isAppStore == store)
precondition(DistributionChannel.supportsExternalPlugins == !store)
precondition(DistributionChannel.supportsGitHubUpdates == !store)
precondition(UserDefaults.standard.bool(forKey: "MACAPPSTORE") == store)
if store {
    precondition(!UserDefaults.standard.bool(forKey: "CheckHorosUpdates"))
    precondition(!UserDefaults.standard.bool(forKey: "checkForUpdatesPlugins"))
}
// Mutable defaults do not change the compiled channel's capabilities.
UserDefaults.standard.set(!store, forKey: "MACAPPSTORE")
precondition(DistributionChannel.supportsExternalPlugins == !store)
let menu = NSMenu()
let update = NSMenuItem(title: "Update", action: NSSelectorFromString("checkForUpdates:"), keyEquivalent: "")
menu.addItem(update)
let plugins = NSMenuItem(title: "Plugins", action: nil, keyEquivalent: "")
let submenu = NSMenu()
let manager = NSMenuItem(title: "Manager", action: NSSelectorFromString("showWindow:"), keyEquivalent: "")
let controller = PluginManagerController(window: nil)
manager.target = controller
submenu.addItem(manager)
plugins.submenu = submenu
menu.addItem(plugins)
let viewer = NSMenuItem(title: "Viewer", action: nil, keyEquivalent: "")
menu.addItem(viewer)
// A check for updates below the top level leaves the App Store build's menus too.
let nested = NSMenuItem(title: "Update Plugins", action: NSSelectorFromString("checkForUpdates:"), keyEquivalent: "")
submenu.addItem(nested)
DistributionChannel.configureMenu(menu)
// The Plugins menu stays in both channels: the App Store build has the
// plugins inside its package, and the item that opens their list.
precondition(menu.items.count == (store ? 2 : 3))
precondition(menu.items.contains { $0 === plugins } && submenu.items.contains { $0 === manager })
precondition(menu.items.contains { $0 === update } == !store && submenu.items.contains { $0 === nested } == !store)
precondition(menu.items.last === viewer)
print("channel behavior passed: \\(store ? "appstore" : "github")")
''')
    for channel in ('github', 'appstore'):
        app = work / f'{channel}.app'
        (app / 'Contents/MacOS').mkdir(parents=True)
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
            'CFBundleIdentifier': 'test.isis.channels.' + uuid.uuid4().hex,
            'CFBundleExecutable': 'test', 'CFBundlePackageType': 'APPL'}))
        program = app / 'Contents/MacOS/test'
        command = ['xcrun', 'swiftc', '-swift-version', '6', '-target', 'arm64-apple-macos26.0',
                   *process_graph_stand_in.swift_flags(work / 'isix', ['-target', 'arm64-apple-macos26.0']),
                   str(sources / 'DistributionChannel.swift'), str(sources / 'SandboxFileAccess.swift'),
                   str(stub), str(main), '-o', str(program)]
        if channel == 'appstore':
            command += ['-D', 'MACAPPSTORE']
        subprocess.run(command, check=True)
        subprocess.run([str(program), channel], check=True)

    absent = work / 'StoreExcluded.dylib'
    subprocess.run(['xcrun', 'swiftc', '-emit-library', '-D', 'MACAPPSTORE',
                    *[str(sources / f'{name}.swift') for name in ('UpdateArchive', 'UpdateInstaller', 'UpdateFeedClient')],
                    '-o', str(absent)], check=True)
    symbols = subprocess.check_output(['nm', '-g', str(absent)], text=True)
    assert all(name not in symbols for name in ('HorosUpdateInstaller', 'UpdateFeedClient', 'UpdateDownload'))

    # Execute the archive's real signing phase on a disposable helper.
    project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
    phase = re.search(r'CED88262125064F70085A861 /\* CodeSigning \*/ = \{(.*?)\n\t\t\};', project, re.S).group(1)
    signing = re.search(r'shellScript = "(.*)";', phase).group(1).encode().decode('unicode_escape')
    fixture = work / 'helper.c'
    fixture.write_text('int main(void) { return 0; }\n')
    for channel, entitlements in [('github', 'Decompress/Decompress.entitlements'),
                                  ('appstore', 'Horos/Configuration/AppStoreHelper.entitlements')]:
        products = work / ('archive-' + channel)
        resources = products / 'Fixture.app/Contents/Resources'
        resources.mkdir(parents=True)
        helper = resources / 'helper'
        subprocess.run(['xcrun', 'clang', str(fixture), '-o', str(helper)], check=True)
        subprocess.run(['/bin/sh', '-c', signing], check=True, env={**os.environ,
            'CODE_SIGNING_ALLOWED': 'YES', 'TARGET_BUILD_DIR': str(products),
            'UNLOCALIZED_RESOURCES_FOLDER_PATH': 'Fixture.app/Contents/Resources',
            'SRCROOT': str(root), 'HOROS_HELPER_ENTITLEMENTS': entitlements,
            'EXPANDED_CODE_SIGN_IDENTITY': '-'})
        actual = plistlib.loads(subprocess.check_output(['codesign', '-d', '--entitlements', ':-', str(helper)],
                                                        stderr=subprocess.DEVNULL))
        expected = plistlib.loads((root / entitlements).read_bytes())
        assert actual == expected
        print(f'archive helper signing passed: {channel}')

store = plistlib.loads((root / 'Horos/Configuration/AppStore.entitlements').read_bytes())
assert store['com.apple.security.app-sandbox']
assert store['com.apple.security.network.client'] and store['com.apple.security.network.server']
assert store['com.apple.security.files.user-selected.read-write']
assert store['com.apple.security.files.bookmarks.app-scope']
assert not store.get('com.apple.security.cs.disable-library-validation')
helper = plistlib.loads((root / 'Horos/Configuration/AppStoreHelper.entitlements').read_bytes())
assert helper == {'com.apple.security.app-sandbox': True, 'com.apple.security.inherit': True}
# The Decompress XPC service has a sandbox of its own (an XPC service does not
# inherit one), and WebKit, which prints the reports, needs network.client in it.
service = plistlib.loads((root / 'Horos/Configuration/AppStoreDecompress.entitlements').read_bytes())
assert service == {'com.apple.security.app-sandbox': True, 'com.apple.security.network.client': True}
channels = {name: (root / f'Horos/Configuration/{name}.xcconfig').read_text() for name in ('AppStore', 'GitHub')}
assert 'HOROS_SERVICE_ENTITLEMENTS = Horos/Configuration/AppStoreDecompress.entitlements' in channels['AppStore']
assert 'HOROS_SERVICE_ENTITLEMENTS = Decompress/Decompress.entitlements' in channels['GitHub']
assert not plistlib.loads((root / 'Horos/Horos.entitlements').read_bytes()).get('com.apple.security.app-sandbox')

# Both channels build the application target, whose product name is the bundle
# and executable name a new installation gets.
project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
names = set(re.findall(r'PRODUCT_NAME = "([^"]*DICOM Viewer)";', project))
assert names == {'IsiX DICOM Viewer'}, names
assert len(re.findall(r'PRODUCT_NAME = "IsiX DICOM Viewer";', project)) == 2
assert 'path = "IsiX DICOM Viewer.app"; sourceTree = BUILT_PRODUCTS_DIR;' in project
scheme = (root / 'Horos.xcodeproj/xcshareddata/xcschemes/Horos.xcscheme').read_text()
assert set(re.findall(r'BuildableName = "([^"]*)\.app"', scheme)) == {'IsiX DICOM Viewer'}
for script in ('build_release.sh', 'build_appstore.sh'):
    text = (root / 'script' / script).read_text()
    assert 'IsiX DICOM Viewer.app' in text and not re.search(r'(?<![A-Za-z0-9_])Isis DICOM Viewer', text), script
print('product name passed: IsiX DICOM Viewer for both channels')

# Optional artifacts come from the two real build entry points, not a fixture.
if os.environ.get('ISIS_VERIFY_CHANNEL_BUILDS') == '1':
    for channel, folder in [('github', 'Release'), ('appstore', 'AppStore')]:
        app = root / 'build' / folder / 'IsiX DICOM Viewer.app'
        subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
        data = subprocess.check_output(['codesign', '-d', '--entitlements', ':-', str(app)], stderr=subprocess.DEVNULL)
        entitlements = plistlib.loads(data)
        assert bool(entitlements.get('com.apple.security.app-sandbox')) == (channel == 'appstore')
        info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
        assert info['CFBundleExecutable'] == info['CFBundleName'] == 'IsiX DICOM Viewer', info
        if channel == 'appstore':
            symbols = subprocess.check_output(['nm', '-g', str(app / 'Contents/MacOS' / info['CFBundleExecutable'])], text=True)
            assert '_OBJC_CLASS_$_HorosUpdateInstaller' not in symbols
            assert '_OBJC_CLASS_$_HorosUpdateFeedClient' not in symbols
        print(f'signed artifact passed: {channel}')
print('distribution channel checks passed')
