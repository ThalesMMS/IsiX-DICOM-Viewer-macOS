#!/usr/bin/env python3
"""The lists of Settings > Locations: Load, Save As, and what leaves the list.

The pane's own code runs here over array controllers bound to the preferences as
the nib binds them, with stand-ins for the panels, the alerts and the Keychain.
For the DICOM nodes and for the shared databases:

- Load of the file of General, of a list of texts or of a list of something else
  says so, asks nothing and leaves the list as it was;
- what Save As writes comes back the same with Load, by Add and by Replace, and
  Replace leaves nothing of the former list;
- Save As to a folder that cannot be written says so.

While the pane is shown, a node that is deleted, or left out by Replace, by the
list of the URL or as a repeated one, takes its WADO password out of the Keychain.
The password of a node the new list has too stays, and so does the one another
node uses. A Keychain that refuses does not bring the node back.

Cancel in the TLS sheet of a node leaves its cipher suites as they were, in the list
and in what the next change of another node writes; OK writes the ones chosen with
Select All, Deselect All and the box of the table.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import harness_defaults  # noqa: E402  the harness's preferences stay in its own process
import isix_modules  # noqa: E402

if shutil.which('xcrun') is None:
    print('skipped: needs macOS and xcrun', file=sys.stderr)
    raise SystemExit(2)

source = (root / 'Preference Panes/OSILocationsPreferencePane/OSILocationsPreferencePanePref.swift').read_text(encoding='utf-8')


def piece(start, end, text=source):
    offset = text.index(start)
    return text[offset:text.index(end, offset)]


STAND_INS = r'''
import AppKit
import IsiXDICOMNetwork
import IsiXPreferences
import UniformTypeIdentifiers

typealias DNDArrayController = NSArrayController
struct PreferencesSource {
    var preferences: UserDefaults { .standard }
    static let process = PreferencesSource()
}
/// The alerts, by their message, and the answers of the user.
@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1
    static var shown: [String] = []
    static var answer = 1
    static func runInformational(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        shown.append(message)
        return answer
    }
}
/// The file the user chooses in a panel.
@MainActor var chosenFile = URL(fileURLWithPath: "/")
@MainActor class FilePanel {
    var allowedContentTypes: [UTType] = []
    var nameFieldStringValue = ""
    var url: URL? { chosenFile }
    func begin(_ handler: (NSApplication.ModalResponse) -> Void) { handler(.OK) }
}
final class NSOpenPanel: FilePanel {}
final class NSSavePanel: FilePanel {}

struct TLSCertificateVerificationType { var rawValue: UInt32 }
let IgnorePeerCertificate = TLSCertificateVerificationType(rawValue: 2)
enum DICOMTLS {
    static func availableCipherSuites() -> [String] { ["A", "B", "C"] }
CIPHER_SUITE_ROWS
}

final class Items: @unchecked Sendable { var data: [String: Data] = [:]; var refuses = false }
let keychain = Items()

@MainActor final class Pane: NSObject {
    var osiriXServers: NSArrayController? = Pane.controller("OSIRIXSERVERS")
    var dicomNodes: NSArrayController? = Pane.controller("SERVERS")
    static func controller(_ key: String) -> NSArrayController {
        let controller = NSArrayController()
        controller.bind(.contentArray, to: NSUserDefaultsController.shared, withKeyPath: "values." + key,
                        options: [.handlesContentAsCompoundValue: true])
        return controller
    }
    func resetTest() {}

    // What the TLS sheet asks of the pane, and the application, which is what the user does in the sheet.
    final class Sheet { var user: () -> NSApplication.ModalResponse = { .abort }; func runModal(for window: NSWindow) -> NSApplication.ModalResponse { user() } }
    let NSApp = Sheet()
    let mainView = NSView()
    var TLSSettings: NSWindow? = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 50), styleMask: [.titled], backing: .buffered, defer: true)
    @objc dynamic var TLSSupportedCipherSuite: NSArray?
    var TLSEnabled = false, TLSAuthenticated = false, TLSUseDHParameterFileURL = false
    var TLSDHParameterFileURL: URL?
    var TLSCertificateVerification = IgnorePeerCertificate
    func getTLSCertificate() {}
    func selectedRow(_ controller: NSArrayController?) -> Int { 0 }
    func show(_ shown: Bool) { followNodes(shown) }
'''

MAIN = r'''
}

DICOMwebCredentials.backend = DICOMwebCredentials.Backend(
    read: { id, wantData in keychain.data[id].map { (wantData ? $0 : nil, nil) } },
    add: { id, data, _ in keychain.data[id] = data },
    update: { id, data, _ in
        guard keychain.data[id] != nil else { return false }
        if let data { keychain.data[id] = data }
        return true
    },
    delete: { id in
        if keychain.refuses { throw NSError(domain: "keychain", code: -25308) }
        keychain.data[id] = nil
    })

@MainActor func scenario() throws -> Int32 {
let defaults = UserDefaults.standard
var failures = 0
func check(_ condition: Bool, _ what: String) {
    if !condition { failures += 1; print("FAIL: \(what)") }
}
func stored(_ key: String) -> NSArray { (defaults.array(forKey: key) ?? []) as NSArray }
/// The rows a table starts from, put in it as the user puts them: the table
/// takes a value written to the preferences from elsewhere some time later.
func put(_ rows: [[String: Any]], in controller: NSArrayController?) {
    controller?.remove(contentsOf: controller?.arrangedObjects as? [Any] ?? [])
    controller?.add(contentsOf: rows.map { NSMutableDictionary(dictionary: $0) })
    settle()
}
func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let nodes = [["Address": "10.0.0.4", "AETitle": "PACS", "Port": 104, "Description": "Main", "Send": true],
             ["Address": "10.0.0.5", "AETitle": "WADO", "Port": "11112", "Description": "Web", "retrieveMode": 2]] as NSArray
let databases = [["Address": "10.0.0.6", "Description": "Room 1"], ["Address": "10.0.0.7", "Description": "Room 2"]] as NSArray
defaults.set(nodes, forKey: "SERVERS")
defaults.set(databases, forKey: "OSIRIXSERVERS")
let pane = Pane()

let wrong: [(String, Any)] = [("the file of General", ["AETITLE": "PACS"]), ("a list of texts", ["one", "two"]),
                              ("a list of paths", [["Path": "/tmp", "Description": "DB"]])]
for (key, controller, list, load, save) in [("SERVERS", pane.dicomNodes, nodes, pane.loadFrom, pane.saveAs),
                                            ("OSIRIXSERVERS", pane.osiriXServers, databases, pane.OsiriXDBloadFrom, pane.OsiriXDBsaveAs)] {
    chosenFile = folder.appendingPathComponent("wrong.plist")
    HorosAlertPanel.answer = 0
    for (name, content) in wrong {
        try PropertyListSerialization.data(fromPropertyList: content, format: .xml, options: 0).write(to: chosenFile)
        HorosAlertPanel.shown = []
        load(nil)
        check(HorosAlertPanel.shown == ["Could not load the locations file."], "\(key), \(name) shows \(HorosAlertPanel.shown)")
        check(stored(key) == list, "\(key), \(name) leaves \(stored(key))")
    }

    HorosAlertPanel.shown = []
    chosenFile = folder.appendingPathComponent(key + ".plist")
    save(nil)
    check(HorosAlertPanel.shown.isEmpty && FileManager.default.fileExists(atPath: chosenFile.path), "\(key) is not saved")
    HorosAlertPanel.answer = 1
    load(nil)
    check(stored(key) == list, "\(key) after Add is \(stored(key))")
    put([["Address": "10.0.0.9", "AETitle": "OTHER", "Port": 1, "Description": "Other"]], in: controller)
    check(stored(key).count == 1, "the list of \(key) was not replaced for the test")
    HorosAlertPanel.answer = 0
    load(nil)
    check(stored(key) == list, "\(key) after Replace is \(stored(key))")

    HorosAlertPanel.shown = []
    chosenFile = folder.appendingPathComponent("locked/list.plist")
    save(nil)
    check(HorosAlertPanel.shown == ["Could not save the locations file."], "\(key) that cannot be written shows \(HorosAlertPanel.shown)")
}

/// A list of nodes, each with a password of its own unless it names another's.
func node(_ name: String, _ credential: String) -> [String: Any] {
    ["Address": name, "AETitle": name, "Port": 104, "Description": name, "retrieveMode": 2, "WADOCredential": credential]
}
let made = try (0..<4).map { try DICOMwebCredentials.store(kind: .basic, username: "u\($0)", secret: "SYNTHETIC", headerName: "") }
func left() -> [Int] { made.indices.filter { keychain.data[made[$0]] != nil } }
put([node("A", made[0]), node("B", made[1]), node("C", made[2]), node("C2", made[2]), node("D", made[3])], in: pane.dicomNodes)
pane.show(true)
pane.dicomNodes?.remove(atArrangedObjectIndex: 0)
settle()
check(left() == [1, 2, 3], "after A is deleted there are \(left())")
pane.dicomNodes?.remove(atArrangedObjectIndex: 1)
settle()
check(left() == [1, 2, 3], "C2 loses the password it shares: \(left())")

// Replace: B is in the new list too; C and D are not.
func write(_ list: [[String: Any]], _ name: String) throws {
    chosenFile = folder.appendingPathComponent(name)
    try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0).write(to: chosenFile)
}
try write([node("B", made[1]), ["Address": "E", "AETitle": "E", "Port": 104]], "replace.plist")
HorosAlertPanel.answer = 0
pane.loadFrom(nil)
settle()
check(left() == [1] && stored("SERVERS").count == 2, "after Replace there are \(left()), of \(stored("SERVERS").count) nodes")

// Add: the node of the file takes the place of the same one, which had the password.
try write([["Address": "B", "AETitle": "B", "Port": 104]], "add.plist")
HorosAlertPanel.answer = 1
keychain.refuses = true
pane.loadFrom(nil)
settle()
check(left() == [1] && stored("SERVERS").count == 2, "with a Keychain that refuses there are \(stored("SERVERS").count) nodes")
keychain.refuses = false

// The list of the URL, and the node deleted just before the pane is left.
let more = try (0..<2).map { try DICOMwebCredentials.store(kind: .basic, username: "m\($0)", secret: "SYNTHETIC", headerName: "") }
put([node("F", more[0]), node("G", more[1])], in: pane.dicomNodes)
try write([node("G", more[1])], "url.plist")
defaults.set(true, forKey: "syncDICOMNodes")
defaults.set(chosenFile.absoluteString, forKey: "syncDICOMNodesURL")
pane.refreshNodesListURL(nil)
for _ in 0..<100 where stored("SERVERS").count != 1 { settle() }
settle()
check(keychain.data[more[0]] == nil && keychain.data[more[1]] != nil, "the list of the URL leaves the wrong passwords")
pane.dicomNodes?.remove(atArrangedObjectIndex: 0)
pane.show(false)
check(keychain.data[more[1]] == nil && stored("SERVERS").count == 0, "a node deleted before the pane is left keeps its password")

// The TLS sheet of a node that has its suites chosen, with the table bound as in the nib.
let chosen = [["Cipher": "A", "Supported": true], ["Cipher": "B", "Supported": false], ["Cipher": "C", "Supported": true]] as NSArray
let table = NSArrayController()
table.bind(.contentArray, to: pane, withKeyPath: "TLSSupportedCipherSuite", options: [.handlesContentAsCompoundValue: true])
func marks(_ rows: Any?) -> [Bool] { (rows as? NSArray ?? []).map { (($0 as? NSDictionary)?["Supported"] as? NSNumber)?.boolValue ?? false } }
func suites(_ servers: Any?) -> Any? { ((servers as? NSArray)?.firstObject as? NSDictionary)?["TLSCipherSuites"] }
let changes: [(String, [Bool], () -> Void)] = [
    ("Deselect All", [false, false, false], { pane.deselectAllSuites(nil) }),
    ("Select All", [true, true, true], { pane.selectAllSuites(nil) }),
    ("the box", [true, true, true], { ((table.arrangedObjects as? NSArray)?.object(at: 1) as? NSObject)?.setValue(true, forKey: "Supported") })]
for (name, marked, change) in changes {
    for response in [NSApplication.ModalResponse.abort, .stop] {
        put([["Address": "T", "AETitle": "T", "Port": 104, "TLSEnabled": true, "TLSCipherSuites": chosen]], in: pane.dicomNodes)
        pane.NSApp.user = {
            check(marks(table.arrangedObjects) == marks(chosen), "the sheet opens with \(marks(table.arrangedObjects))")
            change()
            check(marks(table.arrangedObjects) == marked, "\(name) marks \(marks(table.arrangedObjects))")
            return response
        }
        pane.editTLS(nil)
        let expected = response == .stop ? marked : marks(chosen), button = response == .stop ? "OK" : "Cancel"
        check(marks(suites(pane.dicomNodes?.arrangedObjects)) == expected, "\(name) and \(button) leave the node with \(marks(suites(pane.dicomNodes?.arrangedObjects)))")
        // Any change of another node writes the whole list.
        pane.dicomNodes?.addObject(NSMutableDictionary(dictionary: ["Address": "N", "AETitle": "N", "Port": 1]))
        check(stored("SERVERS").count == 2 && marks(suites(stored("SERVERS"))) == expected, "after \(name) and \(button), another node writes \(marks(suites(stored("SERVERS"))))")
    }
}

if failures == 0 { print("PASS: the files of the lists, the passwords of the nodes that leave them, and the TLS sheet of a node") }
return failures == 0 ? 0 : 1
}
exit(try MainActor.assumeIsolated { try scenario() })
'''

rows = piece('    @objc public static func defaultCipherSuites()', '    // MARK: Files', (root / 'Horos/Sources/DICOMTLS.swift').read_text(encoding='utf-8'))
program = harness_defaults.SWIFT + STAND_INS.replace('CIPHER_SUITE_ROWS', rows.replace('@objc ', ''))
program += piece('    @IBAction public func editTLS(', '    @IBAction public func chooseTLSCertificate(')
program += piece('    @IBAction public func selectAllSuites(', '    // MARK: Objective-C messaging')
program += piece('    /// Makes the nodes chosen for PACS On-Demand follow', "    /// The nib's top-level objects")
program += piece('    private func followNodes(', '    deinit {')
program += piece('    @IBAction public func OsiriXDBsaveAs(', '    /// Runs on the thread -test: detaches')
program += piece('    /// -[NSArrayController arrangedObjects] of a controller outlet', '    /// The selected row')
program += MAIN + piece('/// An element the former code typed NSMutableDictionary*', '/// Returns 0 when the value is 2')

with tempfile.TemporaryDirectory(prefix='isix-locations-lists-') as temporary:
    work = Path(temporary)
    (work / 'main.swift').write_text(program, encoding='utf-8')
    files = work / 'files'
    (files / 'locked').mkdir(parents=True)
    (files / 'locked').chmod(0o500)
    executable = work / 'lists'
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', str(work / 'main.swift'),
                    *[str(root / 'Horos/Sources' / name) for name in ('WADOCredentials.swift', 'DICOMwebCredentials.swift',
                                                                     'NonInteractiveKeychainRead.swift')],
                    *isix_modules.module_flags('IsiXDICOMNetwork', work / 'modules'), '-o', str(executable)], check=True)
    ran = subprocess.run([str(executable), str(files)], capture_output=True, text=True, timeout=120)
    print(ran.stdout + (ran.stderr[-3000:] if ran.returncode else ''), end='')
    sys.exit(1 if ran.returncode else 0)
