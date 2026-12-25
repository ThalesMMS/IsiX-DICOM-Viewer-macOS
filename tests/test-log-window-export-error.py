#!/usr/bin/env python3
"""The export of the network logs says when its file could not be written.

LogWindowController.swift is compiled as it is and its export is driven as a
button of the window drives it, with stand-ins for the save panel, which
answers with a destination, for the alert, which records how it was shown, and
for the log. A destination that takes no file must show one alert with the
reason, over the window when it is open and by itself when it was closed
meanwhile, and write one line in the log without the exported text; a
destination that takes it must hold the same CSV as ever and show nothing.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import isix_modules  # the preference keys the window reads, and LogText

if shutil.which('xcrun') is None:
    print('skipped: needs macOS and xcrun (Swift compiler)', file=sys.stderr)
    raise SystemExit(2)

ROOT = Path(__file__).resolve().parents[1]

DRIVER = r'''
import AppKit
import CoreData
import IsiXPreferences
import UniformTypeIdentifiers

// MARK: What the window asks of the rest of the application

final class DicomDatabase { var managedObjectModel: NSManagedObjectModel? }
@MainActor final class BrowserController {
    func isNetworkLogsActive() -> Bool { true }
    func setNetworkLogs() {}
}
@MainActor final class BrowserWindowGraph {
    let browser = BrowserController()
    let database: DicomDatabase? = DicomDatabase()
}
@MainActor final class ProcessGraph { let browserWindow: BrowserWindowGraph? = BrowserWindowGraph() }
struct Preferences { func set(_ value: Bool, for key: PreferenceKey<Bool>) {} }
@MainActor final class PreferencesSource {
    static let process = PreferencesSource()
    let processGraph = ProcessGraph()
    let preferences = Preferences()
}
enum HorosAlertPanel {
    static func runInformational(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { 0 }
}
extension NSWindowController { func loadWindowReadingCatalog() -> Bool { false } }
extension UserDefaults { class func dateTimeFormatter() -> DateFormatter { DateFormatter() } }

// MARK: The panel, the alert and the log, declared here over AppKit's

@MainActor final class NSSavePanel {
    static var answer: (NSApplication.ModalResponse, URL?) = (.cancel, nil)
    var allowedContentTypes: [UTType] = []
    var nameFieldStringValue = ""
    var url: URL? { Self.answer.1 }
    func begin(completionHandler: @escaping (NSApplication.ModalResponse) -> Void) { completionHandler(Self.answer.0) }
}
@MainActor final class NSAlert {
    static var shown: [(how: String, text: String)] = []
    let error: NSError
    init(error: any Error) { self.error = error as NSError }
    func runModal() -> NSApplication.ModalResponse { Self.shown.append(("alone", error.localizedDescription)); return .OK }
    func beginSheetModal(for window: NSWindow, completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        Self.shown.append((window === Harness.window ? "sheet" : "another window", error.localizedDescription))
    }
}
@MainActor var logged: [String] = []
func NSLog(_ format: String, _ arguments: CVarArg...) {
    let line = String(format: format, arguments: arguments)
    MainActor.assumeIsolated { logged.append(line) }
}

/// The window of the logs, open or closed without showing anything on screen.
final class LogWindow: NSWindow {
    var open = true
    override var isVisible: Bool { open }
}

@main @MainActor struct Harness {
    static let window = LogWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)

    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let entity = NSEntityDescription()
        entity.name = "LogEntry"
        entity.properties = ["message", "patientName", "endTime"].map { name in
            let attribute = NSAttributeDescription()
            attribute.name = name
            attribute.attributeType = .stringAttributeType
            attribute.isOptional = true
            return attribute
        }
        let model = NSManagedObjectModel()
        model.entities = [entity]
        PreferencesSource.process.processGraph.browserWindow?.database?.managedObjectModel = model
        let row = NSManagedObject(entity: entity, insertInto: nil)
        row.setValue("Complete, with details", forKey: "message")
        row.setValue("Harness^Patient", forKey: "patientName")

        let controller = LogWindowController()
        controller.window = window
        controller.receive = NSArrayController(content: [row])
        let button = NSButton()
        button.tag = 1

        let names = (entity.value(forKey: "attributesByName") as! NSDictionary).allKeys as! [String]
        let values = ["message": "Complete  with details", "patientName": "Harness^Patient", "endTime": "void"]
        let expected = names.joined(separator: ",") + "\n" + names.map { values[$0]! }.joined(separator: ",") + "\n"

        func export(_ answer: NSApplication.ModalResponse, to url: URL, windowOpen: Bool = true) {
            NSAlert.shown = []
            logged = []
            window.open = windowOpen
            NSSavePanel.answer = (answer, url)
            controller.export(button)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        func expect(_ condition: Bool, _ what: String) {
            print((condition ? "ok: " : "WRONG: ") + what + (condition ? "" : " \(NSAlert.shown) \(logged)"))
        }
        func failed(_ how: String) -> Bool {
            NSAlert.shown.count == 1 && NSAlert.shown[0].how == how && !NSAlert.shown[0].text.isEmpty
                && logged.count == 1 && logged[0].contains("NSCocoaErrorDomain") && !logged[0].contains("Harness")
        }

        let absent = folder.appendingPathComponent("absent/ReceiveLog.csv")
        export(.OK, to: absent)
        expect(failed("sheet"), "a folder that is not there: the alert is a sheet of the window")
        export(.OK, to: absent, windowOpen: false)
        expect(failed("alone"), "the window was closed: the alert shows by itself")

        let locked = folder.appendingPathComponent("locked")
        let old = locked.appendingPathComponent("ReceiveLog.csv")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try "old".write(to: old, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        export(.OK, to: old)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
        expect(try failed("sheet") && String(contentsOf: old, encoding: .utf8) == "old", "a read-only folder: the older file stays and the alert says so")

        let good = folder.appendingPathComponent("ReceiveLog.csv")
        export(.cancel, to: good)
        expect(NSAlert.shown.isEmpty && logged.isEmpty && !FileManager.default.fileExists(atPath: good.path), "a cancelled panel: nothing")
        export(.OK, to: good)
        expect(try NSAlert.shown.isEmpty && logged.isEmpty && String(contentsOf: good, encoding: .utf8) == expected, "a good destination: the CSV and nothing else")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='log-window-export-') as directory:
    work = Path(directory)
    (work / 'harness.h').write_text('#import <AppKit/AppKit.h>\n#import <CoreData/CoreData.h>\n')
    (work / 'driver.swift').write_text(DRIVER)
    executable = work / 'test'
    built = subprocess.run(['xcrun', 'swiftc', '-Onone', '-swift-version', '6', '-parse-as-library', '-module-name', 'Horos',
                            '-import-objc-header', str(work / 'harness.h'),
                            *isix_modules.module_flags('IsiXPreferences', work / 'modules'), *isix_modules.log_text_sources(),
                            str(ROOT / 'Horos/Sources/LogWindowController.swift'), str(ROOT / 'Horos/Sources/MainActorCallbacks.swift'),
                            str(work / 'driver.swift'), '-o', str(executable)], capture_output=True, text=True, timeout=600)
    assert built.returncode == 0, built.stderr
    result = subprocess.run([str(executable), str(work / 'files')], capture_output=True, text=True, timeout=60)
    print(result.stdout, end='')
    lines = result.stdout.splitlines()
    assert result.returncode == 0 and len(lines) == 5 and all(line.startswith('ok: ') for line in lines), result.stderr[-3000:]
print('PASS: the export of the network logs says when its file could not be written')
