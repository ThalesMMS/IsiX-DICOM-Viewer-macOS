#!/usr/bin/env python3
"""Check that the "unknown plugin" diagnostic does not raise, and cannot skip launch.

`+[PluginManager startProtectForCrashWithFilter:]` matches a filter against the
loaded plugin bundles by `-class`, and its diagnostic for the no-match case
asked the filter for `-principalClass`, which belongs to NSBundle. Every filter
without a matching bundle therefore raised NSInvalidArgumentException out of
`-[AppController applicationWillFinishLaunching:]`, whose remaining statements
are DCMTK, the store SCP, the database and browser classes, the Web Portal, the
Bonjour publisher and the XML-RPC interface. The application stayed on screen
with none of them initialised.

The first check compiles the shipped body of the method and calls it with a
filter that matches nothing. PluginManager is Swift: the method is
compiled with the Objective-C messaging helpers of PluginManager.swift, and a
raised NSException is caught by HorosObjCException and reported. The second requires the launch-time call into the
plugins to be inside a handler, so a third-party plugin cannot take the rest of
the sequence with it. The launch is ApplicationLifecycle's: the handler is a
`HorosObjCException.caught` closure, HorosObjCException.perform returning the raised
exception, followed by the block that logs it, as the Swift spelling of
@try/@catch.

The diagnostic is for a filter of a plugin whose bundle is not found. The
application's own filters (T1 Fit Map, T2 Fit Map, ROI Enhancement) stand in
the registry beside the plugins' and come from no plugin bundle: each launch
and each build of the plugin menus logged three "unknown plugin" lines for
them. The compiled method is called with a filter of the executable's own,
which must log nothing and write no note, and with one of another bundle,
which is still reported.
"""
from pathlib import Path
import re
import subprocess
import sys
sys.path.insert(0, str(__import__('pathlib').Path(__file__).resolve().parent))
import objc_exception_guards
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_path  # noqa: E402


def source(name, path=None):
    path = path or 'Horos/Sources/' + name
    return (subprocess.check_output(['git', 'show', sys.argv[1] + ':' + path])
            if len(sys.argv) > 1 else (root / path).read_bytes()).decode('utf-8' if path.endswith('.swift') else 'latin1')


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


# PluginManager is Swift: the shipped method is compiled with the
# helpers it calls, the Objective-C messaging of PluginManager.swift.
plugins = source('PluginManager.swift', str(source_path('PluginManager').relative_to(root)))
# The selector plugins and the app's own callers send guards a running command;
# the matching itself takes the phase, which the launch's -setMenus pass gives as loading.
method = swift_block(plugins, plugins.index('@objc(startProtectForCrashWithFilter:)'))
if 'phase: .running' not in method:
    print('FAIL: +startProtectForCrashWithFilter: no longer notes the plugin as running a command', file=sys.stderr)
    raise SystemExit(1)
method += '\n' + swift_block(plugins, plugins.index('    class func startProtectForCrash(withFilter filter: Any!, phase: PluginCrashMarker.Phase)'))
helpers = swift_block(plugins, plugins.index('fileprivate enum ObjC {'))
registry = swift_block(plugins, plugins.index('fileprivate enum Registry {'))

code = r'''
import AppKit

REGISTRY

HELPERS

// IsiXPluginLoading's, as far as the method names it.
enum PluginCrashMarker { enum Phase { case loading, running } }

nonisolated(unsafe) var notesWritten = 0

@objc(PluginManager) final class PluginManager: NSObject {
    class func writeCrashMarker(forPluginAt path: String!, phase: PluginCrashMarker.Phase) { notesWritten += 1 }

METHOD
}

// A filter is a plugin's filter instance, not its bundle: it answers -class and
// nothing else the diagnostic might reach for. This one is the executable's
// own, as the application's filters are the application's.
@objc(ROIEnhancementFilter) final class ROIEnhancementFilter: NSObject {}

func attempt(_ what: String, filter: Any = ROIEnhancementFilter()) -> Bool {
    do {
        try HorosObjCException.perform {
            PluginManager.startProtectForCrash(withFilter: filter)
        }
        return true
    } catch {
        let e = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException
        FileHandle.standardError.write("FAIL: the diagnostic raised \(what)\(e?.name.rawValue ?? ""): \(e?.reason ?? "")\n".data(using: .utf8)!)
        return false
    }
}

// No bundle matches, which is the path that used to raise.
Registry.pluginsBundleDictionnary = NSMutableDictionary()
if !attempt("") { exit(1) }
// A real bundle in the dictionary must still be matched by principal class.
Registry.pluginsBundleDictionnary = NSMutableDictionary(object: Bundle.main, forKey: "main" as NSString)
if !attempt("with a bundle present ") { exit(1) }
// A filter of another bundle that no loaded plugin owns is the unknown one.
if !attempt("for a filter of another bundle ", filter: NSDate()) { exit(1) }
if notesWritten != 0 {
    FileHandle.standardError.write("FAIL: a note was written for a filter that belongs to no plugin\n".data(using: .utf8)!)
    exit(1)
}
print("PASS: the unknown-plugin diagnostic returns instead of raising")
'''.replace('REGISTRY', registry).replace('HELPERS', helpers).replace('METHOD', method)

with tempfile.TemporaryDirectory(prefix='horos-plugin-crash-guard-') as name:
    directory = Path(name)
    (directory / 'main.swift').write_text(code)
    (directory / 'bridge.h').write_text('#import "HorosObjCException.h"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(root / 'Horos/Sources'),
                    str(root / 'Horos/Sources/HorosObjCException.m'), '-o', str(directory / 'exception.o')], check=True)
    subprocess.run(['xcrun', 'swiftc', '-module-name', 'CrashGuard', '-import-objc-header', str(directory / 'bridge.h'),
                    '-Xcc', '-I' + str(root / 'Horos/Sources'), str(directory / 'main.swift'), str(directory / 'exception.o'),
                    '-o', str(directory / 'test')], check=True)
    ran = subprocess.run([str(directory / 'test')], check=True, stderr=subprocess.PIPE, text=True)
    sys.stderr.write(ran.stderr)
    unknown = [line for line in ran.stderr.splitlines() if 'unknown plugin' in line]
    if any('ROIEnhancementFilter' in line for line in unknown):
        print('FAIL: a filter of the application itself is reported as an unknown plugin', file=sys.stderr)
        raise SystemExit(1)
    if len(unknown) != 1 or 'startProtectForCrashWithFilter' not in unknown[0]:
        print('FAIL: a filter of another bundle that no plugin owns is no longer reported, once: %r' % unknown, file=sys.stderr)
        raise SystemExit(1)
    print('PASS: the application\'s own filters are not reported as unknown plugins, and a stray filter still is')

# The launch sequence must survive a plugin that raises anyway. AppController is
# Swift, and its -applicationWillFinishLaunching: is ApplicationLifecycle's
# willFinishLaunching() (ApplicationLifecycle.swift). @try is
# `HorosObjCException.caught { ... }`, HorosObjCException.perform returning the
# NSException raised, and the @catch is the `if let exception` it answers;
# the plugin menus are AppController's installPluginMenus().
controller = source('AppController.swift', str(source_path('AppController').relative_to(root)))
facade = swift_block(controller, controller.index('@objc(applicationWillFinishLaunching:)'))
if 'lifecycle.willFinishLaunching()' not in facade:
    print('FAIL: -applicationWillFinishLaunching: no longer hands the launch to ApplicationLifecycle', file=sys.stderr)
    raise SystemExit(1)
menus = swift_block(controller, controller.index('    func installPluginMenus() {'))
if 'PluginManager.setMenus(' not in menus:
    print('FAIL: installPluginMenus no longer sets the plugin menus', file=sys.stderr)
    raise SystemExit(1)
support = source('HorosObjCException+Guards.swift')
attempt = swift_block(support, support.index('static func caught(_ body: () -> Void) -> NSException? {'))
if 'try perform(body)' not in attempt or 'catch' not in attempt:
    print('FAIL: HorosObjCException.caught no longer catches what its block raises', file=sys.stderr)
    raise SystemExit(1)
lifecycle = source('ApplicationLifecycle.swift')
method = swift_block(lifecycle, lifecycle.index('    func willFinishLaunching() {'))
guarded = re.search(r'if let exception = HorosObjCException\.caught\(\{ controller\.installPluginMenus\(\) \}\) \{[^}]*\}', method)
if not guarded:
    print('FAIL: the launch-time PluginManager call is not inside a HorosObjCException.caught with a handler', file=sys.stderr)
    raise SystemExit(1)
after = method[guarded.end():]
for required in ('initDCMTK()', 'restartSTORESCP', 'NetworkPreferences.xmlrpcServer'):
    if required not in after:
        print('FAIL: %s no longer follows the handler; the check has drifted' % required,
              file=sys.stderr)
        raise SystemExit(1)
print('PASS: the launch-time plugin menu setup is handled and the DICOM stack follows it')
