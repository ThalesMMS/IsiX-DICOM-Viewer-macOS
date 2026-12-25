#!/usr/bin/env python3
"""DisplayStudyListByPatientId and ...ByPatientName search the field they name.

Both wrote their text in the search of the database window and left the field
as it was: the one the user searched last, the patient's name when it was never
changed. A patient ID was then looked for in the names, the list came out empty
and the caller was answered success.

The two methods and their helper (XMLRPCInterface+Windows.swift), and the
choice of the field (BrowserController+Search.swift), are compiled as they are
in doubles of the interface and of the browser, with a real NSSearchField, the
real StudySearchRules and the real PatientNameMatching. From every field a
request may find chosen, each method has to find the study, show its field in
the menu and in the label, and leave the user's `searchType` preference alone;
the menu command still writes it.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import isix_modules  # noqa: E402

spec = importlib.util.spec_from_file_location('indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def member(source, signature):
    """A declaration of Swift, from `signature` through its closing brace."""
    at = source.index(signature)
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index]


def read(name):
    return (ROOT / 'Horos/Sources' / name).read_text(encoding='utf-8', errors='replace')


windows, search = read('XMLRPCInterface+Windows.swift'), read('BrowserController+Search.swift')
methods = '\n\n'.join(member(windows, signature) for signature in (
    'private func searchInBrowser(', 'public func displayStudyListByPatientName(', 'public func displayStudyListByPatientId('))
fields = '\n\n'.join(member(search, signature) for signature in (
    'func setSearchType(', 'func applySearchType('))

DRIVER = r'''
import AppKit
import IsiXDatabase

func check(_ condition: Bool, _ message: @autoclosure () -> String) {
    if !condition { print("FAIL: \(message())"); failed = true }
}
nonisolated(unsafe) var failed = false

final class Preferences {
    var values: [String: Any] = [:]
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
struct PreferencesSource {
    nonisolated(unsafe) static let process = PreferencesSource()
    let preferences = Preferences()
}

final class Outline { var selectedRow = 0; func scrollRowToVisible(_ row: Int) {} }
final class ToolbarItem { var label = "" }

final class Browser: NSObject {
    let horos_databaseOutline: Outline? = Outline()
    let horos_searchField: NSSearchField? = NSSearchField(frame: .zero)
    let horos_toolbarSearchItem: ToolbarItem? = ToolbarItem()
    var horos_searchType: Int32 = 0
    /// The fields the PACS On-Demand nodes were asked for a string in.
    var asked: [Int32] = []
    var predicate: NSPredicate?
    var searchString: String! {
        didSet {
            predicate = StudySearchRules.filterPredicate(searchString: searchString, searchType: Int(horos_searchType)) {
                PatientNameMatching.namePredicate($0, soundex: nil, anyOrder: false)
            }
            askDistantNodesForSearch()
        }
    }
    func applySearchFieldTextColour() {}
    func askDistantNodesForSearch() { if searchString != nil { asked.append(horos_searchType) } }

    FIELDS
}
struct BrowserWindow { let browser: Browser }
final class ProcessGraph { var browserWindow: BrowserWindow? }
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) { MainActor.assumeIsolated(body) }
enum RISRequestRules { static func nonEmptyText(_ value: Any?) -> String? { value as? String } }

final class XMLRPCInterface: NSObject {
    let processGraph: ProcessGraph
    init(processGraph: ProcessGraph) { self.processGraph = processGraph }
    static func parameter(_ request: NSDictionary?, _ name: String) -> Any? { request?[name] }
    static func answer(_ code: Int) -> NSDictionary { ["error": "\(code)"] }
    static func fail(_ code: Int) throws -> Never { throw CocoaError(.fileNoSuchFile) }
    static func answering(_ error: NSErrorPointer, _ body: () throws -> NSDictionary?) -> NSDictionary? { try? body() }

    METHODS
}

let browser = Browser()
let menu = NSMenu()
for (tag, title) in [(0, "Patient Name"), (1, "Patient ID"), (6, "Accession Number"), (7, "All Fields")] {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.tag = tag
    menu.addItem(item)
}
let cell = browser.horos_searchField!.cell as! NSSearchFieldCell
cell.searchMenuTemplate = menu
let graph = ProcessGraph()
graph.browserWindow = BrowserWindow(browser: browser)
let interface = XMLRPCInterface(processGraph: graph)
let study: NSDictionary = ["name": "DOE JOHN", "patientID": "1100697", "accessionNumber": "", "id": "", "studyName": "",
                           "comment": "", "comment2": "", "comment3": "", "comment4": ""]
let preferences = PreferencesSource.process.preferences

for before in [0, 1, 6, 7] {
    for (field, title, text) in [(1, "Patient ID", "1100697"), (0, "Patient Name", "DOE^JOHN")] {
        browser.setSearchType(cell.searchMenuTemplate!.item(withTag: before))
        check(preferences.values["searchType"] as? Int == before, "the menu command no longer keeps field \(before)")
        browser.asked = []
        let answer = field == 1 ? interface.displayStudyListByPatientId(["PatientID": text], error: nil)
            : interface.displayStudyListByPatientName(["PatientName": text], error: nil)
        let from = "\(title) after field \(before)"
        check(answer?["error"] as? String == "0", "\(from): answered \(String(describing: answer))")
        check(Int(browser.horos_searchType) == field && browser.searchString == text,
              "\(from): searched \(browser.searchString ?? "nil") in field \(browser.horos_searchType)")
        check(browser.predicate?.evaluate(with: study) == true, "\(from): the study is not found")
        check(browser.asked == [Int32(field)], "\(from): the nodes were asked in fields \(browser.asked)")
        check(browser.horos_toolbarSearchItem!.label == "Search by \(title)", "\(from): labelled \(browser.horos_toolbarSearchItem!.label)")
        check(cell.placeholderString == title, "\(from): the field shows \(cell.placeholderString ?? "nil")")
        let on = cell.searchMenuTemplate!.items.filter { $0.state == .on }.map(\.tag)
        check(on == [field], "\(from): the menu marks \(on)")
        check(preferences.values["searchType"] as? Int == before, "\(from): the user's field is now \(preferences.values)")
    }
}
if failed { exit(1) }
print("ok: a patient asked for by ID or by name is searched in that field, and the user's own field is kept")
'''

with tempfile.TemporaryDirectory(prefix='horos-xmlrpc-search-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(DRIVER.replace('METHODS', methods).replace('FIELDS', fields))
    built = subprocess.run(['xcrun', 'swiftc', *isix_modules.module_flags('IsiXDatabase', folder / 'modules'),
                            str(ROOT / 'Horos/Sources/PatientNameMatching.swift'), str(folder / 'main.swift'),
                            '-suppress-warnings', '-o', str(folder / 'probe')], capture_output=True, text=True)
    if built.returncode != 0:
        sys.exit('the probe did not compile:\n' + built.stderr[-4000:])
    sys.exit(subprocess.run([str(folder / 'probe')], timeout=60).returncode)
