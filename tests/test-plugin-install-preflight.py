#!/usr/bin/env python3
"""Verify rejected updates cannot reach deletion of the installed plugin.

PluginManager is Swift: the shipped +installPluginFromPath: and the refusal it
asks first (+pluginInstallRefusal: of PluginManager+IsiXPlugins.swift, which is
IsiXPluginLoading's PluginAdmission) are compiled with the Objective-C messaging
helpers of PluginManager.swift, the module's sources and the preflight and
signature check of PluginManager+CAPI.m; the atomic installer is a counting
stand-in.

The three formats are installed: a version 1 bundle and a plugin made for
Horos or OsiriX (.horosplugin, .osirixplugin), the latter updated in place
under the extension it was installed with, and a version 1 bundle beside the
former plugin of its name, which then goes to the Trash. A former plugin renamed to
.isixplugin, a bundle of either API for another architecture or with a broken
signature, and a missing one are refused with an alert, before anything is
deleted or moved and without any of their code running.
"""
from pathlib import Path
import argparse
import os
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(root / 'tests'))
from sources import source_path  # noqa: E402
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--source', type=Path, default=source_path('PluginManager'))
args = parser.parse_args()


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


source = args.source.read_text()
v1 = (root / 'Horos/Sources/PluginManager+IsiXPlugins.swift').read_text()
# The atomic installer is replaced by a stand-in that records the destination.
method = '\n'.join(swift_block(source, source.index(marker)) for marker in (
    '@objc(installPluginFromPath:)', '    struct Installation {', '    class func installPlugin(at path'))
method += '\n' + swift_block(source, source.index('    private class func folderChange()')).replace('PluginManagerCAPIInstallPlugin(', 'FixtureInstall(').replace(
    'try FileManager.default.trashItem(at: $0, resultingItemURL: nil)', 'trashed.append($0.path)')
refusal = swift_block(v1, v1.index('    class func pluginInstallRefusal('))
helpers = swift_block(source, source.index('fileprivate enum ObjC {')) + '\n' + swift_block(source, source.index('fileprivate enum Registry {'))
module = sorted((root / 'Modules/IsiXPluginLoading/Sources').glob('*.swift'))
header = (root / 'Horos/Sources/PluginManager.h').read_bytes().decode('latin1')
declarations = header[header.index('@class PluginManager;') + len('@class PluginManager;'):header.index('#elif __has_include("Horos-Swift.h")')]
bridge = '#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n' + declarations
program = r'''
import AppKit

HELPERS

// No fixture of this test is an alias.
extension NSString { func resolvingAlias() -> String! { return self as String } }
var trashed: [String] = []
var deletions = 0, moves = 0, alerts = 0
var duplicateInstallations = false, inactiveInstallation = false, insideApplication = false
var installRoot: NSString = ""
var lastDestination: String? = nil
var lastMessage = ""
func FixtureInstall(_ source: String?, _ destination: String?, _ error: NSErrorPointer) -> Bool { moves += 1; lastDestination = destination; return true }
@objc(HorosAlertPanel) final class HorosAlertPanel: NSObject {
    @discardableResult @objc static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { alerts += 1; lastMessage = message; return 1 }
}
@objc(HorosArchitectureAudit) final class HorosArchitectureAudit: NSObject {
    @objc(pluginDiagnosisAtPath:) static func pluginDiagnosis(at path: String) -> String? { return nil }
}
final class Authentication {
    func authenticate(_ commands: [Any]!) -> Bool { return false }
    func executeCommand(_ command: String!, withArgs arguments: [Any]!) -> Bool { return false }
}
@objc(PluginManager) final class PluginManager: NSObject {
    @objc class func isPluginBundleSignatureValid(_ path: String!) -> Bool { return PluginManagerCAPISignatureAllowsLoading(path, nil) }
REFUSAL
    @objc class func pluginsList() -> [Any]! {
        let name = "QAVersion1.isixplugin"
        let user = (userActivePluginsDirectoryPath() as NSString).appendingPathComponent(name), app = (appActivePluginsDirectoryPath() as NSString).appendingPathComponent(name)
        if duplicateInstallations {
            return [["entryPath": user, "availability": "User", "active": true], ["entryPath": app, "availability": "App", "active": true]]
        }
        if insideApplication {
            return [["entryPath": app, "availability": "App", "active": true]]
        }
        return inactiveInstallation ? [["entryPath": (userInactivePluginsDirectoryPath() as NSString).appendingPathComponent("QAVersion1.horosplugin"), "availability": "User", "active": false]] : []
    }
    @objc class func availabilities() -> [Any]! { return ["User", "System", "App"] }
    @objc class func activeDirectories() -> [Any]! { return [userActivePluginsDirectoryPath()!, systemActivePluginsDirectoryPath()!] }
    @objc class func inactiveDirectories() -> [Any]! { return [userInactivePluginsDirectoryPath()!, systemInactivePluginsDirectoryPath()!] }
    @objc class func deletePlugin(withName name: String!) -> String! { deletions += 1; return nil }
    // The folders of this test are the user's: no password.
    class func authentication() -> Authentication? { return nil }
    @objc class func movePlugin(fromPath source: String!, toPath destination: String!) { moves += 1 }
DIRECTORY_METHODS
METHOD
}

func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); exit(1) }
}

let root = CommandLine.arguments[1] as NSString
let markers = CommandLine.arguments[2]
installRoot = root
var rejected = ["Missing.isixplugin", "QAVersion1InvalidSignature.isixplugin", "QAInvalidSignature.horosplugin", "QARenamed.isixplugin"]
#if arch(arm64)
rejected += ["QAVersion1Intel.isixplugin", "QAIntel.horosplugin"]
#endif
for name in rejected {
    let before = alerts
    PluginManager.installPlugin(fromPath: root.appendingPathComponent(name))
    check(deletions == 0 && moves == 0, "Rejected update must preserve installed plugin: \(name)")
    check(alerts == before + 1, "The rejection of \(name) must explain the failure")
    if name == "QARenamed.isixplugin" {
        check(lastMessage.contains("former plugin API"), "A renamed former plugin is refused by what it declares: \(lastMessage)")
    }
    if name.hasSuffix("Intel.horosplugin") {
        check(lastMessage.contains("x86_64"), "A former plugin for another architecture is refused with that reason: \(lastMessage)")
    }
}
// Plugins made for Horos or OsiriX install as they are.
for name in ["QAUniversal.horosplugin", "QAOsiriX.osirixplugin"] {
    let before = moves
    PluginManager.installPlugin(fromPath: root.appendingPathComponent(name))
    check(moves == before + 1 && lastDestination == (PluginManager.userActivePluginsDirectoryPath() as NSString).appendingPathComponent(name),
          "A former plugin installs in the user's active folder: \(name) -> \(lastDestination ?? "nil")")
}
// An update keeps the extension the former plugin was installed with.
let installedOsiriX = (PluginManager.userActivePluginsDirectoryPath() as NSString).appendingPathComponent("QAUniversal.osirixplugin")
try? FileManager.default.createDirectory(atPath: installedOsiriX, withIntermediateDirectories: true, attributes: nil)
PluginManager.installPlugin(fromPath: root.appendingPathComponent("QAUniversal.horosplugin"))
check(moves == 3 && lastDestination == installedOsiriX, "A former plugin is updated under its installed extension: \(lastDestination ?? "nil")")
try? FileManager.default.removeItem(atPath: installedOsiriX)
moves = 0
PluginManager.installPlugin(fromPath: root.appendingPathComponent("QAVersion1.isixplugin"))
check(deletions == 0 && moves == 1, "A compatible version 1 candidate must reach the installation")
check(lastDestination == (PluginManager.userActivePluginsDirectoryPath() as NSString).appendingPathComponent("QAVersion1.isixplugin"),
      "A new plugin goes to the user's active folder: \(lastDestination ?? "nil")")
// A plugin an earlier version installed inside the application is updated into
// the user's folder: nothing is written into the application, whose signature
// seals what it holds and which an update replaces whole.
insideApplication = true
PluginManager.installPlugin(fromPath: root.appendingPathComponent("QAVersion1.isixplugin"))
check(moves == 2 && lastDestination == (PluginManager.userActivePluginsDirectoryPath() as NSString).appendingPathComponent("QAVersion1.isixplugin"),
      "The update of a plugin inside the application goes to the user's folder: \(lastDestination ?? "nil")")
insideApplication = false
moves = 1
inactiveInstallation = true
let former = (PluginManager.userInactivePluginsDirectoryPath() as NSString).appendingPathComponent("QAVersion1.horosplugin")
try? FileManager.default.createDirectory(atPath: former, withIntermediateDirectories: true, attributes: nil)
PluginManager.installPlugin(fromPath: root.appendingPathComponent("QAVersion1.isixplugin"))
check(moves == 2 && lastDestination == (PluginManager.userInactivePluginsDirectoryPath() as NSString).appendingPathComponent("QAVersion1.isixplugin"),
      "An update keeps the inactive location and never takes a former plugin's place: \(lastDestination ?? "nil")")
check(trashed == [former], "Once the port is in, the plugin it was made from goes to the Trash, and only it: \(trashed)")
duplicateInstallations = true
PluginManager.installPlugin(fromPath: root.appendingPathComponent("QAVersion1.isixplugin"))
check(deletions == 0 && moves == 2 && alerts == rejected.count + 1, "Ambiguous duplicates must be preserved without installing")
check(NSClassFromString("QAVersion1") == nil && NSClassFromString("QAUniversal") == nil && NSClassFromString("QAOsiriX") == nil, "Preflight must not execute candidate code")
check(((try? FileManager.default.contentsOfDirectory(atPath: markers)) ?? []).isEmpty, "No candidate's +load ran")
print("PASS: renamed, missing, invalid-signature and incompatible plugins of either API rejected before deletion; former and version 1 plugins install without their code running, preserving the installed extension and activation state on update")
'''
names = [f'{scope}{state}PluginsDirectoryPath' for scope in ('user', 'system', 'app') for state in ('Active', 'Inactive')]
program = program.replace('DIRECTORY_METHODS', '\n'.join(f'    @objc class func {n}() -> String! {{ return installRoot.appendingPathComponent("{n}") }}' for n in names)).replace('HELPERS', helpers).replace('REFUSAL', refusal).replace('METHOD', method)
with tempfile.TemporaryDirectory(prefix='horos-install-preflight-') as directory:
    p = Path(directory)
    subprocess.run(['python3', str(root/'tools/generate-plugin-load-fixtures.py'), str(p/'fixtures')], check=True, capture_output=True)
    (p/'markers').mkdir()
    (p/'main.swift').write_text(program)
    (p/'bridge.h').write_text(bridge)
    for name in ('PluginManager+CAPI', 'HorosObjCException'):
        subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-fsanitize=address', '-I', str(root/'Horos/Sources'),
                        str(root/'Horos/Sources'/(name + '.m')), '-o', str(p/(name + '.o'))], check=True)
    subprocess.run(['xcrun', 'swiftc', '-module-name', 'InstallPreflight', '-sanitize=address', '-import-objc-header', str(p/'bridge.h'),
                    '-Xcc', '-I' + str(root/'Horos/Sources'), str(p/'main.swift'), *map(str, module),
                    str(p/'PluginManager+CAPI.o'), str(p/'HorosObjCException.o'),
                    # The stand-in IsiXPluginKit, as the application provides the real one.
                    '-Xlinker', '-rpath', '-Xlinker', str(p/'fixtures/Kit'),
                    '-framework', 'Security', '-o', str(p/'test')], check=True)
    subprocess.run([str(p/'test'), str(p/'fixtures'), str(p/'markers')], check=True, timeout=60,
                   env=dict(os.environ, HOROS_PLUGIN_MARKER_DIR=str(p/'markers')))
