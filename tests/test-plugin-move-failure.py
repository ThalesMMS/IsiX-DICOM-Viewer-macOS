#!/usr/bin/env python3
"""Exercise the real plugin move helper with controlled authorization outcomes.

A move between folders the user can write needs no authorization: it
must succeed while the authorization would refuse, and without calling it. A
folder the user cannot write still goes through the authorization, and a
refused move there is reported without copying. A destination folder
that is missing and that the user cannot make, as the folders of all users
under /Library until a plugin goes there, is made by the same authorization:
one authentication for both commands, then mkdir -p and the move.

A plugin of all users is deleted and updated in place with one authentication:
the bundle comes out by an authorized move and goes to the Trash as the user's,
the new one goes in, and a refused password changes nothing and says so. The
order of the steps and what a failure halfway leaves are PluginFolderChangeTests'.

PluginManager is Swift: the shipped +movePluginFromPath:toPath: is
compiled with the Objective-C messaging helpers of PluginManager.swift.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(root / 'tests'))
from sources import source_text  # noqa: E402
import isix_modules  # noqa: E402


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


source = source_text('PluginManager')
method = '\n'.join(swift_block(source, source.index(marker)) for marker in (
    '@objc(movePluginFromPath:toPath:)', 'private class func pluginToManage(', 'private class func setActive(',
    '@objc(activatePluginWithName:)', '@objc(deactivatePluginWithName:)', '@objc(changeAvailabilityOfPluginWithName:to:)',
    '@objc(deletePluginWithName:)', '@objc(deletePluginWithName:availability:isActive:)',
    'private class func folderChange()', 'class func replaceInstalledPlugin(at installed'))
# Only the final transfer to the system Trash is replaced. Keep its arguments
# so the probe can verify the exact entry selected, without touching the Trash.
trash = 'try FileManager.default.trashItem(at: $0, resultingItemURL: nil)'
assert method.count(trash) == 1
method = method.replace(trash, 'try recordTrash($0)').replace('PluginManagerCAPIInstallPlugin(', 'copyBundle(').replace('@objc(deletePluginWithName:', '@discardableResult @objc(deletePluginWithName:')
assert 'trashItem' not in method
controller = (root / 'Horos/Sources/PluginManagerController.swift').read_text()
actions = '\n'.join(swift_block(controller, controller.index(marker)) for marker in (
    'private func arrangedPlugin(', 'private static func boolValue(', '@IBAction @objc(modifiyActivation:)',
    '@IBAction @objc(delete:)'))
# How the method reaches [BLAuthentication sharedInstance].
authentication = swift_block(source, source.index('private class func authentication()'))
helpers = swift_block(source, source.index('fileprivate enum ObjC {'))
program = r'''
import AppKit
import IsiXPluginLoading

HELPERS

var denyMove = false, denyMkdir = false
var alerts = 0, copies = 0, authorizations = 0
var authenticated: [[String]] = [], commands: [String] = []
var unlockForMkdir: String? = nil
var unlockSystem = false
var trashed = [String](), noted = [String](), restarts = 0
func recordTrash(_ url: URL) throws { trashed.append(url.path) }
var denyPassword = false, lastMessage = ""
// The installer checks a real bundle; here it only copies, as the user.
func copyBundle(_ source: String, _ destination: String, _ error: NSErrorPointer) -> Bool {
    let parent = (destination as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
    if FileManager.default.isWritableFile(atPath: parent) { try? FileManager.default.removeItem(atPath: destination) }
    do { try FileManager.default.copyItem(atPath: source, toPath: destination); return true } catch let failure { error?.pointee = failure as NSError; return false }
}
func onMainRunLoopSync(_ body: () -> Void) { body() }
@objc(HorosAlertPanel) final class HorosAlertPanel: NSObject {
    static let defaultResponse = 1
    static func runInformational(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { defaultResponse }
    @discardableResult @objc static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { alerts += 1; lastMessage = message; return 1 }
}
@objc(BLAuthentication) final class BLAuthentication: NSObject {
    static let instance = BLAuthentication()
    @objc static func sharedInstance() -> Any! { return instance }
    @objc(authenticate:) func authenticate(_ forCommands: [Any]!) -> Bool {
        authenticated.append(forCommands.map { $0 as! String })
        return !denyPassword
    }
    @objc(executeCommand:withArgs:) func executeCommand(_ command: String!, withArgs args: [Any]!) -> Bool {
        authorizations += 1
        commands.append(command)
        if command == "/bin/mkdir" {
            if denyMkdir { return false }
            // As root: the locked folder does not stop it.
            precondition(args.first as? String == "-p", "The folder must be made with its parents")
            let locked = unlockForMkdir!
            try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked)
            defer { try! FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked) }
            return (try? FileManager.default.createDirectory(atPath: args.last as! String, withIntermediateDirectories: true, attributes: nil)) != nil
        }
        let source = args[args.count - 2] as! String, destination = args.last as! String
        if command == "/bin/mv" {
            precondition(args[0] as? String == "-n", "An authorized move must never replace another installation")
            if denyMove { return false }
            let system = root.appendingPathComponent("systemActive")
            if unlockSystem { try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: system) }
            defer { if unlockSystem { try! FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: system) } }
            let target = (destination as NSString).appendingPathComponent((source as NSString).lastPathComponent)
            return (try? FileManager.default.moveItem(atPath: source, toPath: target)) != nil
        }
        precondition(command == "/bin/cp", "Unexpected command")
        copies += 1
        return (try? FileManager.default.copyItem(atPath: source, toPath: destination)) != nil
    }
}
@objc(PluginManager) final class PluginManager: NSObject {
    class func activeDirectories() -> [Any]! { [root.appendingPathComponent("active/"), root.appendingPathComponent("systemActive/")] }
    class func inactiveDirectories() -> [Any]! { [root.appendingPathComponent("inactive/"), root.appendingPathComponent("systemInactive/")] }
    class func availabilities() -> [Any]! { ["User", "System"] }
    class func offeredAvailabilities() -> [Any] { availabilities() }
    class func askForRestartAfterPluginChanges() { restarts += 1 }
    // tests/test-plugin-bundle-loading.py is about what it changes.
    class func noteDeletion(ofPluginAt path: String, identifier: String?) { noted.append(path) }
    AUTHENTICATION
METHOD
}

final class Table {
    var selectedRow = 0, clickedRow = 0, numberOfRows = 1
    var arrangedObjects: Any?
    func selectRowIndexes(_ rows: IndexSet, byExtendingSelection extend: Bool) {}
}
final class Controller: NSObject {
    let pluginTable: Table? = Table()
    var pluginsArrayController: Table? { pluginTable }
    let pluginManager = PluginManager.self
    func refreshPluginList() {}
ACTIONS
}

func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); exit(1) }
}

let root = CommandLine.arguments[1] as NSString
let active = root.appendingPathComponent("active/QA.horosplugin")
let inactive = root.appendingPathComponent("inactive/QA.horosplugin")
let fm = FileManager.default
try! fm.createDirectory(atPath: active, withIntermediateDirectories: true, attributes: nil)
let bytes = "synthetic plugin bytes".data(using: .utf8)!
try! bytes.write(to: URL(fileURLWithPath: (active as NSString).appendingPathComponent("payload")), options: .atomic)
let lockedParent = root.appendingPathComponent("locked")
let locked = (lockedParent as NSString).appendingPathComponent("QA.horosplugin")
try! fm.createDirectory(atPath: lockedParent, withIntermediateDirectories: true, attributes: nil)
try! fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedParent)
denyMove = true
PluginManager.movePlugin(fromPath: active, toPath: locked)
try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedParent)
check(authorizations == 1, "A folder the user cannot write must go through the authorization")
check(copies == 0, "Failed move must not become a copy that leaves the plugin active")
check(alerts == 1, "Failed move must be reported")
check(fm.fileExists(atPath: active) && !fm.fileExists(atPath: locked), "Denied move must preserve source without creating a duplicate")
// The authorization still refuses: writable folders must not need it.
PluginManager.movePlugin(fromPath: active, toPath: inactive)
check(!fm.fileExists(atPath: active) && fm.fileExists(atPath: inactive), "Successful disable must remove active source")
check(fm.contents(atPath: (inactive as NSString).appendingPathComponent("payload")) == bytes, "Move must preserve bytes")
PluginManager.movePlugin(fromPath: inactive, toPath: active)
check(fm.fileExists(atPath: active) && !fm.fileExists(atPath: inactive) && alerts == 1, "Reactivation must move back without errors")
check(authorizations == 1, "Moves between writable folders must not ask for authorization")
check(authenticated.isEmpty, "A destination folder that exists needs no extra authentication")

// All users' folder, missing, under a folder the user cannot write.
let systemRoot = root.appendingPathComponent("system")
let systemPlugins = (systemRoot as NSString).appendingPathComponent("Library/Application Support/IsiX/Plugins")
let systemPlugin = (systemPlugins as NSString).appendingPathComponent("QA.horosplugin")
try! fm.createDirectory(atPath: systemRoot, withIntermediateDirectories: true, attributes: nil)
try! fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: systemRoot)
unlockForMkdir = systemRoot
denyMove = false
PluginManager.movePlugin(fromPath: active, toPath: systemPlugin)
try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: systemRoot)
check(authenticated == [["/bin/mkdir", "/bin/mv"]], "One authentication must cover making the folder and the move")
check(commands.suffix(2) == ["/bin/mkdir", "/bin/mv"], "The folder must be made before the move")
check(!fm.fileExists(atPath: active) && fm.fileExists(atPath: systemPlugin) && alerts == 1, "The plugin must arrive in the folder made for it, without an error")
check(fm.contents(atPath: (systemPlugin as NSString).appendingPathComponent("payload")) == bytes, "Move must preserve bytes")
print("PASS: writable moves need no authorization; a refused one is reported without copying; a missing locked folder is made under one authentication; bytes preserved")

let selected = root.appendingPathComponent("active/Reader.v2.isixplugin")
let shorter = root.appendingPathComponent("active/Reader.isixplugin")
let otherFormat = root.appendingPathComponent("active/Reader.v2.horosplugin")
let otherUser = root.appendingPathComponent("systemActive/Reader.v2.isixplugin")
let disabled = root.appendingPathComponent("inactive/Reader.v2.isixplugin")
let otherDisabled = root.appendingPathComponent("systemInactive/Reader.v2.isixplugin")
let payload = { (path: String) in (path as NSString).appendingPathComponent("payload") }
for path in [selected, shorter, otherFormat, otherUser, disabled] {
    try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
    try Data(path.utf8).write(to: URL(fileURLWithPath: payload(path)))
}
let table = Controller()
func arrange(_ entry: String, active: Bool) {
    table.pluginTable?.arrangedObjects = [["name": "Reader.v2", "entryPath": entry, "path": shorter, "active": active]]
}
arrange(selected, active: false)
let previousAuthorizations = authorizations
table.modifiyActivation(nil)
check(restarts == 0 && alerts == 2 && authorizations == previousAuthorizations, "Collision should be refused without authorization")
for path in [selected, shorter, otherFormat, otherUser, disabled] {
    check(fm.contents(atPath: payload(path)) == Data(path.utf8), "Collision changed " + path)
}
table.delete(nil)
check(trashed == [selected], "Trash must receive the selected entry, not its name or alias target")
table.pluginTable?.selectedRow = -1
table.delete(nil)
PluginManager.deletePlugin(withName: "Reader.v2")
PluginManager.deletePlugin(withName: root.appendingPathComponent("elsewhere/Reader.v2.isixplugin"))
check(trashed == [selected], "An ambiguous, missing or unselected entry must do nothing")
PluginManager.deletePlugin(withName: "Reader.v2.isixplugin", availability: "User", isActive: false)
check(trashed == [selected, disabled], "Full names must respect availability and activation")
check(noted == trashed, "What was deleted, and nothing else, is noted for this session")
try fm.moveItem(atPath: disabled, toPath: root.appendingPathComponent("saved"))
table.modifiyActivation(nil)
check(!fm.fileExists(atPath: selected) && fm.contents(atPath: payload(disabled)) == Data(selected.utf8), "Disable the selected entry")
PluginManager.changeAvailabilityOfPlugin(withName: disabled, to: "System")
check(!fm.fileExists(atPath: disabled) && fm.contents(atPath: payload(otherDisabled)) == Data(selected.utf8), "Moving between users must preserve disabled state")
PluginManager.changeAvailabilityOfPlugin(withName: otherDisabled, to: "User")
arrange(disabled, active: true)
table.modifiyActivation(nil)
check(!fm.fileExists(atPath: disabled), "Reactivation must move the selected entry back")
for path in [selected, shorter, otherFormat, otherUser] {
    check(fm.contents(atPath: payload(path)) == Data(path.utf8), "Activation changed " + path)
}
try fm.createSymbolicLink(atPath: disabled, withDestinationPath: root.appendingPathComponent("missing"))
check(!PluginManager.movePlugin(fromPath: selected, toPath: disabled), "A dangling link occupies its name")
check((try? fm.destinationOfSymbolicLink(atPath: disabled)) != nil && fm.fileExists(atPath: selected), "Preserve both entries")
denyMkdir = true
try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedParent)
let unavailable = (lockedParent as NSString).appendingPathComponent("missing/Reader.v2.isixplugin")
check(!PluginManager.movePlugin(fromPath: selected, toPath: unavailable), "Refused mkdir must stop the move")
try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedParent)
check(commands.last == "/bin/mkdir" && fm.fileExists(atPath: selected), "Do not rename a plugin to a missing folder")
print("PASS: dotted names, same-name packages, both states, changing users, exact Trash target and occupied destinations")

// The folder of all users, which the user cannot write, with a plugin in it.
let shared = root.appendingPathComponent("systemActive") as NSString
let everyones = shared.appendingPathComponent("Everyone.isixplugin"), update = root.appendingPathComponent("update/Everyone.isixplugin")
for (path, bytes) in [(everyones, "version 1"), (update, "version 2")] {
    try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
    try Data(bytes.utf8).write(to: URL(fileURLWithPath: payload(path)))
}
try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: shared as String)
unlockSystem = true
denyMove = false
func installed() -> String? { fm.contents(atPath: payload(everyones)).map { String(decoding: $0, as: UTF8.self) } }
func replace() -> Error? {
    do { try PluginManager.replaceInstalledPlugin(at: URL(fileURLWithPath: everyones), with: URL(fileURLWithPath: update)); return nil } catch { return error }
}
trashed = []; restarts = 0; authenticated = []
denyPassword = true
let before = (alerts, authorizations)
PluginManager.deletePlugin(withName: everyones)
check(alerts == before.0 + 1 && lastMessage.contains("administrator password") && restarts == 0, "A refused password must be explained: \(lastMessage)")
check(replace() as? PluginFolderChange.Failure == .authorizationRefused, "An update without the password must say why")
check(authorizations == before.1 && trashed.isEmpty && installed() == "version 1", "A refused password must leave the plugin of all users as it was")
denyPassword = false
authenticated = []
check(replace() == nil && installed() == "version 2" && authenticated == [["/bin/mv"]], "An update in the folder of all users must ask once and swap the version in place")
check(trashed.count == 1 && trashed[0].hasSuffix("/Everyone.isixplugin") && !trashed[0].hasPrefix(shared as String), "The replaced copy must go to the Trash")
for path in trashed { try? fm.removeItem(atPath: ((path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent) }
authenticated = []; trashed = []
PluginManager.deletePlugin(withName: everyones)
check(authenticated == [["/bin/mv"]] && installed() == nil && restarts == 1, "Deleting a plugin of all users must ask once and take it out")
check(trashed.count == 1 && trashed[0].hasSuffix("/Everyone.isixplugin") && !trashed[0].hasPrefix(shared as String),
      "It must go to the Trash from a folder of the user: \(trashed)")
for path in trashed { try? fm.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
authenticated = []
let own = root.appendingPathComponent("active/Own.isixplugin")
try fm.createDirectory(atPath: own, withIntermediateDirectories: true)
try PluginManager.replaceInstalledPlugin(at: URL(fileURLWithPath: own), with: URL(fileURLWithPath: update))
PluginManager.deletePlugin(withName: own)
check(authenticated.isEmpty && trashed.last == own, "A plugin of the user must need no password")
try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shared as String)
print("PASS: deleting and updating a plugin of all users asks once; a refused password changes nothing; the user's own need none")
'''.replace('HELPERS', helpers).replace('AUTHENTICATION', authentication).replace('METHOD', method).replace('ACTIONS', actions)
with tempfile.TemporaryDirectory(prefix='horos-plugin-move-') as directory:
    p = Path(directory)
    (p/'main.swift').write_text(program)
    (p/'bridge.h').write_text('#import "HorosObjCException.h"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-fsanitize=address', '-I', str(root/'Horos/Sources'),
                    str(root/'Horos/Sources/HorosObjCException.m'), '-o', str(p/'HorosObjCException.o')], check=True)
    subprocess.run(['xcrun', 'swiftc', '-module-name', 'MoveFailure', '-sanitize=address', '-import-objc-header', str(p/'bridge.h'),
                    *isix_modules.module_flags('IsiXPluginLoading', p/'modules'),
                    '-Xcc', '-I' + str(root/'Horos/Sources'), str(p/'main.swift'), str(p/'HorosObjCException.o'),
                    '-o', str(p/'test')], check=True)
    subprocess.run([str(p/'test'), str(p/'data')], check=True, timeout=30)
