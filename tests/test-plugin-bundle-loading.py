#!/usr/bin/env python3
"""Run the production plugin loader entry against disposable plugin bundles.

PluginManager is Swift. The shipped +loadPluginAtPath:, which discovery and
--LoadPlugin call for every bundle, the loader of the plugins made for Horos or
OsiriX (+loadPluginBundle:, +loadHorosPluginAtPath:, +loadOsiriXPluginAtPath:
and the registration by the bundle's declaration), +loadIsiXPluginAtPath: and
+isPluginBundleSignatureValid: are compiled with the registry and Objective-C
messaging helpers of PluginManager.swift, IsiXPluginLoading's sources,
PluginManager+CAPI.m (load outcomes, signature, bundle loading),
HorosObjCException and IsiXPluginExceptionGuard. Only IsiXPluginHost, which
runs a version 1 plugin, is a stand-in that inspects the bundle and reports
what the real host would, without loading it, or lets an Objective-C or C++
exception escape, as a bundle's initializers can.

- A former plugin (.horosplugin, .osirixplugin) is loaded as it is: its
  principal class's +filter is registered under its menu title, and its
  -filterImage: runs. Protected mode and a broken signature block it before
  its bundle opens; one for another architecture is Incompatible with that
  reason before its bundle opens; a missing principal class is Incompatible;
  an exception raised by +filter is Load failed with its reason; a plugin
  whose SDK framework is missing (the application provides them; this test
  does not) is Load failed, with nothing registered; one whose binary looks
  for a symbol the application lacks is Load failed, and its reason and the
  log line give dyld's reason, which names the symbol.
- A mandatory deferred import must resolve before registration. A weak
  import can be absent. A later bundle can call a previous one's exports.
- Protected mode and a broken signature block a version 1 plugin before the
  host sees it; a duplicate name is blocked with an alert, across formats too.
  The alert opens at once during the discovery, and otherwise from the main run
  loop: an installation from the catalog runs in a task of the main actor, and a
  modal inside it would hold the main queue.
- A plugin deleted after it loaded and installed again is not a duplicate: it
  is recorded as Not loaded, with the restart it waits for, and nothing opens
  it beside the code still in memory. A second copy after that is a duplicate.
- The host's outcome is recorded: Loaded, or Incompatible with the inspector's
  reason, as for a former plugin renamed to .isixplugin, which is never tried
  by the former loader.
- An Objective-C or C++ exception that escapes the loading of a version 1
  plugin is recorded as Load failed with its type and reason, and the loader
  goes on.
"""
from pathlib import Path
import hashlib
import os
import subprocess
import sys
import tempfile
root = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(root / 'tests'))
from sources import source_text  # noqa: E402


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


def digest(folder):
    """Every file's path, mode and bytes under `folder`, links as their targets."""
    h = hashlib.sha256()
    for path in sorted(folder.rglob('*')):
        h.update(str(path.relative_to(folder)).encode())
        if path.is_symlink():
            h.update(os.readlink(path).encode())
        elif path.is_file():
            h.update(oct(path.stat().st_mode).encode() + path.read_bytes())
    return h.hexdigest()


source = source_text('PluginManager')
v1 = (root / 'Horos/Sources/PluginManager+IsiXPlugins.swift').read_text()
load = swift_block(source, source.index('@objc(loadPluginAtPath:)'))
# What it says of a second bundle with the name of one already loading.
load += '\n' + swift_block(source, source.index('    private class func reportDuplicate(atPath'))
# Where a bundle that did not load is recorded and kept for the notice at the end of a discovery.
load += '\n' + swift_block(source, source.index('    class func recordNotLoaded('))
# What the deletion of a plugin leaves for the loading of the same one.
load += '\n' + swift_block(source, source.index('    private class func noteDeletion(')).replace('private class', 'class')
load_v1 = swift_block(v1, v1.index('@objc(loadIsiXPluginAtPath:)'))
former = '\n'.join(swift_block(source, source.index(anchor)) for anchor in (
    '@objc(loadPluginBundle:)', '    private class func registerFormerPlugin(', '    class func filter(in bundle:',
    '@objc(loadHorosPluginAtPath:)', '@objc(loadOsiriXPluginAtPath:)'))
signature_method = swift_block(source, source.index('@objc(isPluginBundleSignatureValid:)'))
helpers = swift_block(source, source.index('fileprivate enum ObjC {'))
registry = '\n'.join(swift_block(source, source.index(anchor)) for anchor in ('fileprivate enum Registry {', 'fileprivate enum PluginSession {'))
module = sorted((root / 'Modules/IsiXPluginLoading/Sources').glob('*.swift'))
header = (root / 'Horos/Sources/PluginManager.h').read_bytes().decode('latin1')
# What PluginManager.h declares to the Swift class, from PluginManager+CAPI.m.
declarations = header[header.index('@class PluginManager;') + len('@class PluginManager;'):header.index('#elif __has_include("Horos-Swift.h")')]
bridge = ('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n#import "IsiXPluginExceptionGuard.h"\n'
          'void TestHostRaise(const char *kind);\n' + declarations)
# What the host stand-in calls to let an exception escape, in each language.
raiser = '''#import <Foundation/Foundation.h>
#include <cstring>
#include <stdexcept>
extern "C" void TestHostRaise(const char *kind)
{
    if (std::strcmp(kind, "cxx") == 0) throw std::runtime_error("the host stand-in threw");
    [NSException raise:@"TestHostException" format:@"the host stand-in raised"];
}
'''

program = r'''
import AppKit
import Synchronization

REGISTRY

HELPERS

var protectedDepth = 0
var protectedMode = false
var hostCalls: [String] = []
var alerts = 0
/// What waits for the main run loop.
var fromRunLoop: [@MainActor @Sendable () -> Void] = []
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) { fromRunLoop.append(body) }
func turnRunLoop() {
    let waiting = fromRunLoop
    fromRunLoop = []
    MainActor.assumeIsolated { waiting.forEach { $0() } }
}
var hostRaises: String?

extension NSString {
    @objc(stringByResolvingAlias) func resolvingAlias() -> String! { return self.resolvingSymlinksInPath }
}
// What the host says of an exception that escaped a plugin; the real one
// (IsiXPluginCommandGuard.swift) needs the plugin kit.
struct IsiXPluginException: CustomStringConvertible {
    let description: String
    init(_ error: NSError) { description = "\(error.localizedFailureReason ?? ""): \(error.localizedDescription)" }
}
func onMainActorSync<Result>(_ body: @MainActor @Sendable () throws -> Result) rethrows -> Result {
    try MainActor.assumeIsolated { try body() }
}
@objc(DCMPix) final class DCMPix: NSObject {
    @objc static func isRunOsiriXInProtectedModeActivated() -> Bool { return protectedMode }
}
@objc(HorosAlertPanel) final class HorosAlertPanel: NSObject {
    @discardableResult @objc static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { alerts += 1; return 1 }
}
enum PluginUpdateRecovery {
    static func discardPrevious(forDestination path: String!) {}
}
// The host that runs version 1 plugins: it answers from the inspector, as the
// real one does before it loads anything, and loads nothing.
@MainActor final class IsiXPluginHost {
    static let shared = IsiXPluginHost()
    struct Outcome {
        enum State { case loaded, incompatible, duplicate, failed }
        var state: State
        var reason: String
    }
    func loadPlugin(at url: URL) -> Outcome {
        hostCalls.append(url.lastPathComponent)
        if let kind = hostRaises { TestHostRaise(kind) }
        let inspection = PluginInspector().inspect(bundleAt: url)
        return inspection.isLoadable ? Outcome(state: .loaded, reason: "") : Outcome(state: .incompatible, reason: inspection.summary)
    }
}
@objc(PluginManager) final class PluginManager: NSObject {
SIGNATURE_METHOD
    @objc(startProtectForCrashWithPath:) class func startProtectForCrash(withPath path: String!) { protectedDepth += 1 }
    @objc class func endProtectForCrash() { protectedDepth -= 1 }
LOAD
FORMER
LOAD_V1
}

func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); exit(1) }
}
func state(_ path: String) -> String? { PluginManagerCAPILoadOutcome(path, true)["loadState"] as? String }
func reason(_ path: String) -> String { (PluginManagerCAPILoadOutcome(path, true)["loadReason"] as? String) ?? "" }

Registry.pluginsNames = NSMutableDictionary(); Registry.pluginsBundleDictionnary = NSMutableDictionary()
Registry.fileFormatPlugins = NSMutableDictionary(); Registry.plugins = NSMutableDictionary(); Registry.pluginsDict = NSMutableDictionary()
Registry.reportPlugins = NSMutableDictionary(); Registry.preProcessPlugins = NSMutableArray()
let root = CommandLine.arguments[1] as NSString
let markers = CommandLine.arguments[2] as NSString

// Former plugins: protected mode blocks them before their bundle opens.
protectedMode = true
for name in ["QAUniversal.horosplugin", "QAOsiriX.osirixplugin"] {
    let path = root.appendingPathComponent(name)
    PluginManager.loadPlugin(atPath: path)
    check(state(path) == "Blocked", "\(name): protected mode blocks it, got \(state(path) ?? "nil")")
}
check(NSClassFromString("QAUniversal") == nil && NSClassFromString("QAOsiriX") == nil, "Protected mode opens no former plugin")
protectedMode = false
Registry.pluginsNames = NSMutableDictionary()

// Loaded as they are, registered under their menu titles, and run.
for (name, title) in [("QAUniversal.horosplugin", "QAUniversal"), ("QAOsiriX.osirixplugin", "QAOsiriX")] {
    let path = root.appendingPathComponent(name)
    PluginManager.loadPlugin(atPath: path)
    check(state(path) == "Loaded", "\(name): expected Loaded, got \(state(path) ?? "nil") \(reason(path))")
    let filter = Registry.plugins?[title] as AnyObject?
    check(filter.map { NSStringFromClass(type(of: $0)) } == title, "\(name): +filter is registered under its title")
    check((Registry.pluginsDict?[title] as? Bundle)?.bundlePath == path && Registry.pluginsBundleDictionnary?[path] != nil,
          "\(name): its bundle is kept under its title and path")
    let owned = PluginManager.filter(in: Registry.pluginsDict?[title] as? Bundle, title: title) as AnyObject?
    check(owned === filter, "\(name): its menu addresses the same filter by bundle and title")
    _ = filter?.perform(NSSelectorFromString("filterImage:"), with: title)
    check(FileManager.default.fileExists(atPath: markers.appendingPathComponent(title + ".executed")), "\(name): -filterImage: ran")
}
check(hostCalls.isEmpty && protectedDepth == 0, "No former plugin reaches the version 1 host, and the crash protection ends")

// What stops the former loader.
let broken1 = root.appendingPathComponent("QAInvalidSignature.horosplugin")
PluginManager.loadPlugin(atPath: broken1)
check(state(broken1) == "Blocked" && NSClassFromString("QAInvalidSignature") == nil, "A broken signature blocks a former plugin before it opens")
let intel = root.appendingPathComponent("QAIntel.horosplugin")
PluginManager.loadPlugin(atPath: intel)
#if arch(arm64)
check(state(intel) == "Incompatible" && reason(intel).contains("x86_64") && NSClassFromString("QAIntel") == nil,
      "A former plugin for another architecture is named before it opens: \(state(intel) ?? "nil") \(reason(intel))")
#endif
let missing = root.appendingPathComponent("QAMissingClass.horosplugin")
PluginManager.loadPlugin(atPath: missing)
check(state(missing) == "Incompatible" && reason(missing).contains("principal class"), "A missing principal class: \(reason(missing))")
let failing = root.appendingPathComponent("QAInitializationFailure.horosplugin")
PluginManager.loadPlugin(atPath: failing)
check(state(failing) == "Load failed" && reason(failing).contains("Synthetic initialization failure") && protectedDepth == 0,
      "An exception raised by +filter is recorded: \(state(failing) ?? "nil") \(reason(failing))")
let linked = root.appendingPathComponent("QAHostLinked.horosplugin")
PluginManager.loadPlugin(atPath: linked)
check(state(linked) == "Load failed" && Registry.pluginsBundleDictionnary?[linked] == nil,
      "A former plugin whose SDK framework is missing is recorded as Load failed: \(state(linked) ?? "nil") \(reason(linked))")
let unbound = root.appendingPathComponent("QAMissingSymbol.horosplugin")
PluginManager.loadPlugin(atPath: unbound)
check(state(unbound) == "Load failed" && reason(unbound).contains("(dyld: symbol not found in flat namespace '_QAAbsentHostSymbol')")
      && !reason(unbound).contains("dlopen(") && Registry.pluginsBundleDictionnary?[unbound] == nil,
      "A former plugin that looks for a symbol the application lacks names it: \(state(unbound) ?? "nil") \(reason(unbound))")
let deferred = root.appendingPathComponent("QADeferredRequired.horosplugin")
PluginManager.loadPlugin(atPath: deferred)
check(state(deferred) == "Load failed" && reason(deferred).contains("_QAAbsentFunction")
      && !reason(deferred).contains("dlopen(") && protectedDepth == 0,
      "A missing function used only by a command stops registration: \(state(deferred) ?? "nil") \(reason(deferred))")
check(Registry.pluginsBundleDictionnary?[deferred] == nil && Registry.plugins?["QADeferredRequired"] == nil
      && Registry.pluginsDict?["QADeferredRequired"] == nil && NSClassFromString("QADeferredRequired") == nil
      && !FileManager.default.fileExists(atPath: markers.appendingPathComponent("QADeferredRequired.loaded"))
      && !FileManager.default.fileExists(atPath: markers.appendingPathComponent("QADeferredRequired.created")),
      "Neither an initializer nor a command runs for a required import the host lacks")
let optional = root.appendingPathComponent("QADeferredOptional.horosplugin")
PluginManager.loadPlugin(atPath: optional)
let fallback = Registry.plugins?["QADeferredOptional"] as AnyObject?
_ = fallback?.perform(NSSelectorFromString("filterImage:"), with: "QADeferredOptional")
check(state(optional) == "Loaded" && FileManager.default.fileExists(atPath: markers.appendingPathComponent("QADeferredOptional.executed")),
      "An optional import can be absent and the next plugin runs its fallback")
let provider = root.appendingPathComponent("QADeferredProvider.horosplugin")
let consumer = root.appendingPathComponent("QADeferredConsumer.horosplugin")
PluginManager.loadPlugin(atPath: provider)
PluginManager.loadPlugin(atPath: consumer)
let dependent = Registry.plugins?["QADeferredConsumer"] as AnyObject?
_ = dependent?.perform(NSSelectorFromString("filterImage:"), with: "QADeferredConsumer")
check(state(provider) == "Loaded" && state(consumer) == "Loaded" &&
      FileManager.default.fileExists(atPath: markers.appendingPathComponent("QADeferredConsumer.executed")),
      "A plugin can still use the exports of an earlier plugin: \(reason(consumer))")
let copy = root.appendingPathComponent("Copy/QAUniversal.isixplugin")
PluginManager.loadPlugin(atPath: copy)
check(state(copy) == "Blocked" && hostCalls.isEmpty, "A plugin of another format with a loaded plugin's name is blocked")
check(alerts == 0 && fromRunLoop.count == 1, "The alert of a duplicate opens where the plugin is installed, which may be a task of the main actor")
turnRunLoop()
check(alerts == 1, "The duplicate is not said")

// Version 1: protected mode and the signature come first.
let version1 = root.appendingPathComponent("QAVersion1.isixplugin")
protectedMode = true
PluginManager.loadPlugin(atPath: version1)
check(state(version1) == "Blocked" && hostCalls.isEmpty, "Protected mode blocks a version 1 plugin before the host")
protectedMode = false
Registry.pluginsNames = NSMutableDictionary()
let broken = root.appendingPathComponent("QAVersion1InvalidSignature.isixplugin")
PluginManager.loadPlugin(atPath: broken)
check(state(broken) == "Blocked" && hostCalls.isEmpty, "A broken signature blocks a version 1 plugin before the host: \(state(broken) ?? "nil")")
PluginManager.loadPlugin(atPath: version1)
check(state(version1) == "Loaded" && hostCalls == ["QAVersion1.isixplugin"] && protectedDepth == 0, "A version 1 plugin reaches the host and is recorded as loaded")
let duplicate = root.appendingPathComponent("Copy/QAVersion1.isixplugin")
PluginSession.isDiscovering.withLock { $0 = true }
PluginManager.loadPlugin(atPath: duplicate)
PluginSession.isDiscovering.withLock { $0 = false }
check(state(duplicate) == "Blocked" && alerts == 2 && hostCalls.count == 1, "A second plugin of the same name is blocked with an alert")

// Deleted and installed again: the copy that was not loaded says nothing of the
// one that was, and the reinstallation waits for the restart, without an alert.
PluginManager.noteDeletion(ofPluginAt: duplicate, identifier: nil)
PluginManager.loadPlugin(atPath: duplicate)
turnRunLoop()
check(state(duplicate) == "Blocked" && alerts == 3, "The deletion of a copy that did not load lets a second one load")
PluginManager.noteDeletion(ofPluginAt: version1, identifier: DeletedPlugins.identifier(ofBundleAt: URL(fileURLWithPath: version1)))
PluginManager.loadPlugin(atPath: version1)
check(state(version1) == "Not loaded" && reason(version1).contains("Restart") && hostCalls.count == 1,
      "A plugin deleted and installed again waits for the restart: \(state(version1) ?? "nil") \(reason(version1))")
check(fromRunLoop.isEmpty && alerts == 3, "A plugin deleted and installed again is said to be a duplicate")
PluginManager.loadPlugin(atPath: duplicate)
turnRunLoop()
check(state(duplicate) == "Blocked" && alerts == 4 && hostCalls.count == 1, "A second copy beside a reinstalled plugin is a duplicate")
// Disabled first, which moves it to another folder, and deleted there: the same.
let disabled = root.appendingPathComponent("Disabled/QAVersion1.isixplugin")
try! FileManager.default.createDirectory(atPath: root.appendingPathComponent("Disabled"), withIntermediateDirectories: false)
try! FileManager.default.moveItem(atPath: version1, toPath: disabled)
PluginManager.noteDeletion(ofPluginAt: disabled, identifier: nil)
try! FileManager.default.moveItem(atPath: disabled, toPath: version1)
try! FileManager.default.removeItem(atPath: root.appendingPathComponent("Disabled"))
PluginManager.loadPlugin(atPath: version1)
check(state(version1) == "Not loaded" && fromRunLoop.isEmpty && alerts == 4 && hostCalls.count == 1,
      "A plugin disabled, deleted and installed again is said to be a duplicate: \(state(version1) ?? "nil")")
let renamed = root.appendingPathComponent("QARenamed.isixplugin")
PluginManager.loadPlugin(atPath: renamed)
check(state(renamed) == "Incompatible" && reason(renamed).contains("former plugin API"), "A renamed former plugin is refused by what it declares: \(reason(renamed))")
check(hostCalls.last == "QARenamed.isixplugin" && Registry.pluginsBundleDictionnary?[renamed] == nil && Bundle(path: renamed)?.isLoaded != true,
      "The renamed former plugin goes to the version 1 host only, and its bundle is not loaded")
// An exception that escapes the loading: recorded, and the loader goes on.
for (kind, expected) in [("cxx", "std::runtime_error: the host stand-in threw"), ("objc", "TestHostException: the host stand-in raised")] {
    Registry.pluginsNames = NSMutableDictionary()
    hostRaises = kind
    PluginManager.loadPlugin(atPath: version1)
    hostRaises = nil
    check(state(version1) == "Load failed" && reason(version1).contains(expected) && protectedDepth == 0,
          "An exception (\(kind)) that escapes the loading is recorded: \(state(version1) ?? "nil") \(reason(version1))")
}
Registry.pluginsNames = NSMutableDictionary()
PluginManager.loadPlugin(atPath: version1)
check(state(version1) == "Loaded", "The loader goes on after a caught exception")
print("PASS: former plugins loaded as they are, registered and run, refused before they open for protected mode, signature and architecture, a missing class, an exception, a missing framework and missing symbols recorded, mandatory deferred import rejected, weak fallback and dependent plugin executed; protected mode, signature, duplicates, the host's verdict for version 1 plugins and exceptions that escape the loading")
'''.replace('REGISTRY', registry).replace('HELPERS', helpers).replace('SIGNATURE_METHOD', signature_method).replace('LOAD_V1', load_v1).replace('FORMER', former).replace('LOAD', load)
with tempfile.TemporaryDirectory(prefix='horos-bundle-load-') as directory:
    p = Path(directory)
    subprocess.run(['python3', str(root/'tools/generate-plugin-load-fixtures.py'), '--deferred', str(p/'fixtures')], check=True)
    subprocess.run(['ditto', str(p/'fixtures/QAVersion1.isixplugin'), str(p/'fixtures/Copy/QAVersion1.isixplugin')], check=True)
    subprocess.run(['ditto', str(p/'fixtures/QAVersion1.isixplugin'), str(p/'fixtures/Copy/QAUniversal.isixplugin')], check=True)
    (p/'markers').mkdir()
    (p/'main.swift').write_text(program)
    (p/'bridge.h').write_text(bridge)
    (p/'raiser.mm').write_text(raiser)
    for name, path in (('PluginManager+CAPI', root/'Horos/Sources/PluginManager+CAPI.m'),
                       ('HorosObjCException', root/'Horos/Sources/HorosObjCException.m'),
                       ('IsiXPluginExceptionGuard', root/'Horos/Sources/IsiXPluginExceptionGuard.mm'),
                       ('raiser', p/'raiser.mm')):
        subprocess.run(['xcrun', 'clang++' if path.suffix == '.mm' else 'clang', '-c', '-fno-objc-arc',
                        '-I', str(root/'Horos/Sources'), str(path), '-o', str(p/(name + '.o'))], check=True)
    subprocess.run(['xcrun', 'swiftc', '-module-name', 'BundleLoading', '-import-objc-header', str(p/'bridge.h'),
                    '-Xcc', '-I' + str(root/'Horos/Sources'), str(p/'main.swift'), *map(str, module),
                    str(p/'PluginManager+CAPI.o'), str(p/'HorosObjCException.o'), str(p/'IsiXPluginExceptionGuard.o'),
                    str(p/'raiser.o'), '-lc++', '-framework', 'Security', '-o', str(p/'test')], check=True)
    before = digest(p/'fixtures')
    run = subprocess.run([str(p/'test'), str(p/'fixtures'), str(p/'markers')], timeout=60, stderr=subprocess.PIPE, text=True,
                         env=dict(os.environ, HOROS_PLUGIN_MARKER_DIR=str(p/'markers')))
    sys.stderr.write(run.stderr)
    if run.returncode:
        raise SystemExit(run.returncode)
    # The log gives dyld's whole reason: the dlopen of the plugin's executable and the symbol.
    logged = [line for line in run.stderr.splitlines() if 'Plugin load failed:' in line and 'QAMissingSymbol' in line]
    if not any("dyld: dlopen(" in line and "QAMissingSymbol.horosplugin/Contents/MacOS/QAMissingSymbol" in line
               and "symbol not found in flat namespace '_QAAbsentHostSymbol'" in line for line in logged):
        raise SystemExit('FAIL: the log does not give dyld\'s reason for QAMissingSymbol: %r' % logged)
    if digest(p/'fixtures') != before:
        raise SystemExit('FAIL: loading changed a bundle')
