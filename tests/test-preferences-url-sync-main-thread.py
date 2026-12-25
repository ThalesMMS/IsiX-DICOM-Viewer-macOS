#!/usr/bin/env python3
"""The settings read from a URL are written on the main thread.

The URL sync reads its file on a thread of its own, and the user defaults
controller tells its observers and bindings of a change on the thread that
makes it. The real General pane and DICOM discovery are compiled with stand-ins
for what they reach in the application, in a disposable preferences domain:

* `sync`: `+addPreferencesFromURL:` on a background thread applies a local
  property list, an observer of the defaults controller is told on the main
  thread, and the switch and the address of the sync stay as they were;
* `replace`: of the settings a file names as being at their default value, the
  sync of each launch changes none, and `+replacePreferencesFromURL:`, which
  follows the user's confirmation, takes them back to it;
* `observer`: a default written by a background thread reaches the search of
  DICOM nodes, on the main thread, without ending the process.

    python3 tests/test-preferences-url-sync-main-thread.py [git revision]

With a revision, the two sources are those of that revision (negative control)."""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules

PANE = 'Preference Panes/OSIGeneralPreferencePane/OSIGeneralPreferencePanePref.swift'
DISCOVERY = 'Horos/Sources/DICOMBonjourDiscovery.swift'
TARGET = ('-target', 'arm64-apple-macos15.0')

BRIDGING = '''#define HOROS_BRIDGING_HEADER 1
#import <Cocoa/Cocoa.h>
#import <PreferencePanes/PreferencePanes.h>
#import "HorosObjCException.h"
#import "HorosAlertPanel.h"
void _N2LogExceptionImpl(NSException *e, BOOL logStack, const char *pf);
'''

ALERTS = '''#import "HorosAlertPanel.h"
void _N2LogExceptionImpl(NSException *e, BOOL logStack, const char *pf) { NSLog(@"%@", e); }
@implementation HorosAlertPanel
+ (NSInteger)defaultResponse { return 1; }
+ (NSInteger)alternateResponse { return 0; }
+ (NSInteger)otherResponse { return -1; }
+ (NSInteger)runWithTitle:(NSString *)t message:(NSString *)m defaultButton:(NSString *)d alternateButton:(NSString *)a otherButton:(NSString *)o {
    NSLog(@"alert: %@", m); return 1;
}
+ (NSInteger)runInformationalWithTitle:(NSString *)t message:(NSString *)m defaultButton:(NSString *)d alternateButton:(NSString *)a otherButton:(NSString *)o {
    return 1;
}
@end
'''

# What DICOM discovery reaches: its browser starts no search on the network here.
STANDINS = '''
import AppKit
import IsiXPreferences

struct PreferencesSource: Sendable {
    static let process = PreferencesSource()
    var preferences: UserDefaults { .standard }
}
final class BonjourService: NetService {}
@MainActor protocol HorosBonjourBrowserDelegate: AnyObject {}
@MainActor final class HorosBonjourBrowser {
    static var searches = 0
    weak var delegate: (any HorosBonjourBrowserDelegate)?
    func searchForServices(ofType type: String, inDomain domain: String) { Self.searches += 1 }
}
@MainActor final class DICOMNodeService {
    var publisher: NetService?
    func replaceServices(with services: [BonjourService]) {}
    func addService(_ service: BonjourService) {}
    func removeService(_ service: BonjourService) -> Bool { false }
    func contains(_ service: BonjourService) -> Bool { false }
    static func postServicesDidChange() {}
}
'''

MAIN = r'''
import AppKit
import IsiXPreferences

func fail(_ message: String) -> Never { print("FAIL: " + message); exit(1) }

final class Listener: NSObject {
    // Told on any thread, read once the writing thread has ended.
    nonisolated(unsafe) var onMain: [Bool] = []
    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        onMain.append(Thread.isMainThread)
    }
}

/// Runs `body` on a thread of its own while the main run loop goes on.
@MainActor func inBackground(_ body: @escaping @Sendable () -> Void) {
    let thread = Thread(block: body)
    thread.start()
    let limit = Date(timeIntervalSinceNow: 20)
    while !thread.isFinished {
        if Date() > limit { fail("the background thread did not end") }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
}

let defaults = UserDefaults.standard
let key = NetworkPreferences.searchDICOMBonjour
let keyPath = NetworkPreferences.controllerKeyPath(key)
defaults.register(defaults: [key.name: true])

if CommandLine.arguments[1] == "sync" {
    let file = URL(fileURLWithPath: CommandLine.arguments[2])
    defaults.set(true, forKey: "SyncPreferencesFromURL")
    defaults.set(file.absoluteString, forKey: "SyncPreferencesURL")
    let listener = Listener()
    NSUserDefaultsController.shared.addObserver(listener, forKeyPath: keyPath, options: .new, context: nil)
    inBackground { OSIGeneralPreferencePanePref.addPreferences(from: file) }
    if defaults.bool(forKey: key.name) { fail("the setting of the file was not applied") }
    if listener.onMain.isEmpty { fail("the observer was not told") }
    if listener.onMain.contains(false) { fail("the observer was told on a background thread") }
    if !defaults.bool(forKey: "SyncPreferencesFromURL") { fail("the sync was switched off by the file") }
    if defaults.string(forKey: "SyncPreferencesURL") != file.absoluteString { fail("the address of the sync was replaced by the file") }
} else if CommandLine.arguments[1] == "replace" {
    let file = URL(fileURLWithPath: CommandLine.arguments[2]), unit = "ROILengthUnit"
    defaults.set(2, forKey: unit)
    inBackground { OSIGeneralPreferencePanePref.addPreferences(from: file) }
    if defaults.integer(forKey: unit) != 2 { fail("the sync of a launch took back a setting of this Mac") }
    // By its selector: a former revision, given to this test, has none.
    let replace = NSSelectorFromString("replacePreferencesFromURL:")
    if !OSIGeneralPreferencePanePref.responds(to: replace) { fail("no settings are replaced") }
    inBackground { _ = (OSIGeneralPreferencePanePref.self as AnyObject).perform(replace, with: file) }
    if defaults.object(forKey: unit) != nil { fail("the setting did not go back to its default value") }
} else {
    defaults.set(false, forKey: key.name)
    let owner = DICOMNodeService()
    let discovery = DICOMBonjourDiscovery(owner: owner)
    inBackground { UserDefaults.standard.set(true, forKey: "searchDICOMBonjour") }
    if HorosBonjourBrowser.searches == 0 { fail("the search did not start") }
    withExtendedLifetime((owner, discovery)) {}
}
print("ok: " + CommandLine.arguments[1])
'''


def source(path, folder):
    """The file of the checkout, or of the revision given."""
    if len(sys.argv) < 2:
        return ROOT / path
    copy = folder / Path(path).name
    copy.write_bytes(subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{sys.argv[1]}:{path}']))
    return copy


with tempfile.TemporaryDirectory(prefix='horos-url-sync-') as folder:
    folder = Path(folder)
    contents = folder / 'Probe.app/Contents'
    (contents / 'MacOS').mkdir(parents=True)
    domain = 'org.horosproject.test-url-sync.' + folder.name
    (contents / 'Info.plist').write_bytes(plistlib.dumps({
        'CFBundleIdentifier': domain, 'CFBundleExecutable': 'Probe', 'CFBundlePackageType': 'APPL'}))
    settings = folder / 'settings.plist'
    settings.write_bytes(plistlib.dumps({
        'searchDICOMBonjour': False, 'SyncPreferencesFromURL': False, 'SyncPreferencesURL': 'https://example.invalid/other.plist',
        'IsiXSettingsAtDefault': ['ROILengthUnit']}))
    for name, text in (('bridging.h', BRIDGING), ('alerts.m', ALERTS), ('Standins.swift', STANDINS), ('main.swift', MAIN)):
        (folder / name).write_text(text)
    objects = []
    for path in (folder / 'alerts.m', ROOT / 'Horos/Sources/HorosObjCException.m'):
        objects.append(folder / (path.stem + '.o'))
        subprocess.run(['xcrun', 'clang', *TARGET, '-fobjc-exceptions', '-I', str(ROOT / 'Horos/Sources'),
                        '-c', str(path), '-o', str(objects[-1])], check=True)
    probe = contents / 'MacOS/Probe'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', *TARGET, '-module-name', 'Probe',
                    '-import-objc-header', str(folder / 'bridging.h'), '-I', str(ROOT / 'Horos/Sources'),
                    *isix_modules.module_flags('IsiXPreferences', folder / 'modules', TARGET),
                    '-framework', 'Cocoa', '-framework', 'PreferencePanes',
                    str(source(PANE, folder)), str(source(DISCOVERY, folder)),
                    *(str(ROOT / path) for path in (
                        'Horos/Sources/MainActorCallbacks.swift', 'Horos/Sources/DefaultPreferences+Application.swift',
                        'Nitrogen/Sources/NSWindow+N2.swift', 'Preference Panes/PaneCatalogTranslation.swift')),
                    str(folder / 'Standins.swift'), str(folder / 'main.swift'), *map(str, objects), '-o', str(probe)], check=True)
    failed = False
    for scenario in ('sync', 'replace', 'observer'):
        try:
            run = subprocess.run([str(probe), scenario, str(settings)], timeout=60, capture_output=True, text=True)
        finally:
            subprocess.run(['defaults', 'delete', domain], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if run.returncode:
            failed = True
            print(f'FAIL {scenario}: exit {run.returncode}: {run.stdout.strip()} {run.stderr.strip()[-400:]}')
        else:
            print(run.stdout.strip())
    sys.exit(1 if failed else 0)
