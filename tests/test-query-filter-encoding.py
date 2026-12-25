#!/usr/bin/env python3
"""A filter that the character set of the queries cannot write asks for nothing.

A text with a character that the set lacks (a Polish name or a typographic dash
in ISO_IR 100) went out empty, which asks a node for every study it has: the
Query window listed other patients, and a link that retrieves what it finds
retrieved the whole node.

These run as they are in the sources, over stand-ins of the network and the
alert: the search of a node (query(withValues:identifier:) with its reading of
values, DCMTKQueryNode+Query.swift), what the Query window gives a node and how
it asks the forms of a name (QueryController+Query.swift), and how the browser's
distant search asks one of them (QueryControllerDistantStudies.swift).

* a value that fits is sent in the bytes of the set, one that is absent leaves
  the attribute empty, and one that does not fit ends the query before the
  association or the HTTP request, with the reason and without the value in
  the log;
* the window asks about a patient ID and an accession number too, and Cancel
  sends nothing;
* a name that does not fit is still asked without its diacritics.

    python3 tests/test-query-filter-encoding.py
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402
from isix_modules import module_flags  # noqa: E402

SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)


def read(name):
    return (SOURCES / name).read_text(encoding='utf-8')


def part(text, first, last):
    """`text` from `first` up to the first `last` after it, left out."""
    start = text.index(first)
    return text[start:text.index(last, start)]


node, window, distant = read('DCMTKQueryNode+Query.swift'), read('QueryController+Query.swift'), read('QueryControllerDistantStudies.swift')
SEARCH = part(node, '    func query(withValues values: [Any]?, identifier given:', '    // MARK: DICOMweb search')
ADD_FILTERS = part(window, '    nonisolated func addFilters(of run: QueryWindowRun', '    /// The answers of one more node')
ASK_NAME = part(window, '{ (term: String) -> PatientNameQueryForms.Answer<Any> in', ', uid: { (study: Any)')
DISTANT = part(distant, '    func studiesNow(matching filters: [String: PropertyListValue], on server: DistantServer)', '    /// The studies of the patient of')
assert re.search(r'if filters\.givenUp \{[^{}]*\bbreak\s*\}', part(window, 'let filters = self.addFilters(of: run', 'if filters.asksForSomething {')), \
    'the Query window goes on after Cancel'
assert 'rootNode.lastQueryRefusal ??' in read('XMLRPCInterface+Retrieve.swift'), 'a RIS is not told why its Retrieve was not sent'

HARNESS = r'''
import Foundation
import IsiXContracts
import IsiXDICOMNetwork
import IsiXPreferences

struct ProcessSource { let preferences = MemoryPreferences(["allow_qr_name": true, "allow_qr_id": true, "allow_qr_accession_number": true]) }
enum PreferencesSource { nonisolated(unsafe) static let process = ProcessSource() }
extension NSString {
    class func encoding(forDICOMCharacterSet characterSet: String?) -> UInt {
        (characterSet == "ISO_IR 192" ? String.Encoding.utf8 : .isoLatin1).rawValue
    }
}
final class DICOMCalendarDate { func queryString() -> String? { nil } }
nonisolated(unsafe) var logged: [String] = []
func NSLog(_ format: String, _ arguments: CVarArg...) { logged.append(String(format: format, arguments: arguments)) }
enum QueryLog { static func term(key: String?, value: Any?) -> String { key ?? "?" } }
enum LogText { static func error(_ error: Error) -> String { "\(error)" } }
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
enum DICOMwebSources { static func isDICOMwebServer(_ server: Any?) -> Bool { server as? String == "web" } }
enum DICOMKeyword {
    static func standardTag(for keyword: String?) -> (group: UInt32, element: UInt32)? { keyword == "StationName" ? (0x0008, 0x1010) : nil }
}

/// A node that keeps what it is asked, and finds the studies of LUKASZ.
final class Node {
    var lastQuerySucceededValue = false, lastQueryNotImplementedValue = false, lastQueryStatus: UInt16?
    var lastQueryRefusal: String?
    var showErrorMessageValue = true, web = false
    var asked: DICOMQueryIdentifier?
    var notices: [String] { Self.notices }
    nonisolated(unsafe) static var notices: [String] = []
    static func postNotice(_ title: String, _ message: String) { notices.append(message) }
    func synchronized(_ body: () -> Void) { body() }
    @discardableResult func endedNormally(_ exception: NSException?) -> Bool { exception == nil }
    func purgeChildren() {}
    func queryPrototype() -> DICOMQueryIdentifier? { DICOMQueryIdentifier() }
    func uid() -> String? { nil }
    func extraParameters() -> Any? { web ? "web" : nil }
    func queryDICOMweb(_ identifier: DICOMQueryIdentifier) -> Bool { asked = identifier; return true }
    func setupNetwork(service: QueryRetrieveService, identifier: DICOMQueryIdentifier?) -> Bool {
        asked = identifier
        lastQuerySucceededValue = true
        return true
    }

SEARCH
}

/// Asks a node for the filters it was given, and keeps them all.
final class QueryArrayController {
    var filters: [String: String] = [:]
    var asked: [String] = []
    func addFilter(_ filter: Any!, forDescription description: String!) { filters[description] = filter as? String }
    func ask() -> (studies: [Any], answered: Bool) {
        let node = Node()
        node.showErrorMessageValue = false
        node.query(withValues: filters.map { NSDictionary(dictionary: ["name": $0.key, "value": $0.value]) }, identifier: nil)
        guard let sent = node.asked else { return ([], false) }
        asked.append(sent.string(.patientName) ?? "")
        return (asked.last == "LUKASZ*" ? ["study"] : [], node.lastQuerySucceededValue)
    }
}

let HorosAlertDefaultResponse = 1
@MainActor enum HorosAlertPanel {
    static var answer = HorosAlertDefaultResponse, shown = 0
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        shown += 1
        return answer
    }
}

/// The name form of each spelling the application gives: capitals, then capitals without diacritics.
enum PatientNameMatching {
    static func alternativeRemoteTerms(for name: String, encoding: UInt) -> [String] { ["LUKASZ"].filter { $0 != name } }
}

final class QueryController {
    let preferences: any PreferenceStore = PreferencesSource.process.preferences

ADDFILTERS
    func ask(_ manager: QueryArrayController, days: [QueryDateFilter.DayQuery], showError: Bool) -> (studies: [Any], answered: Bool) { manager.ask() }

    /// The loop of queryAnswers over the forms of a name.
    func find(_ name: String, showError: Bool, manager: QueryArrayController) -> [Any] {
        let filters = (days: [QueryDateFilter.DayQuery](), nameAlternatives: PatientNameMatching.alternativeRemoteTerms(for: name, encoding: 0))
        let steps = PatientNameQueryForms.steps(for: name, spellings: filters.nameAlternatives, anyWordOrder: true)
        let encoding = NSString.encoding(forDICOMCharacterSet: self.preferences[NetworkPreferences.queryCharacterSet])
        var answered = true // The loop's: whether the node answered at all.
        let found = PatientNameQueryForms.answers(of: steps, ask: ASKNAME, uid: { $0 as? String })
        return answered ? found.studies : []
    }

    nonisolated(unsafe) static var manager = QueryArrayController()
    static func queryStudies(forFilters filters: [String: Any], server: [String: Any], showErrors: Bool) -> (studies: [Any]?, answered: Bool) {
        for (key, value) in filters { manager.addFilter(value, forDescription: key) }
        return manager.ask()
    }
}

struct DistantServer { let properties: [String: Any] = [:] }
struct DistantNodeAnswer { let studies: [String], answered: Bool }
struct Distant {
    static func summaries(of studies: [Any]) -> [String] { studies.map { "\($0)" } }
DISTANT
}

@MainActor func run() {
    var failed = false
    func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failed = true } }
    func query(_ name: String, _ value: Any?, web: Bool = false, quiet: Bool = false) -> Node {
        let node = Node()
        (node.web, node.showErrorMessageValue) = (web, !quiet)
        (Node.notices, logged) = ([], [])
        let filter = NSMutableDictionary(dictionary: ["name": name])
        filter["value"] = value
        node.query(withValues: [filter], identifier: nil)
        return node
    }
    let station = DICOMTag(0x0008, 0x1010)
    for web in [false, true] {
        for (name, tag, text) in [("PatientsName", DICOMTag.patientName, "Łukasz*"), ("PatientID", .patientID, "Ω7"), ("AccessionNumber", .accessionNumber, "12345–6"),
                                  ("StationName", station, "O’Brien")] {
            let refused = query(name, text, web: web)
            check(refused.asked == nil && !refused.lastQuerySucceededValue, "\(name) \(text) reached the \(web ? "DICOMweb" : "DICOM") node as \(refused.asked?.string(tag) ?? "nil")")
            check(refused.notices.count == 1 && refused.notices[0].contains(name) && refused.notices[0].contains("ISO_IR 100") && refused.lastQueryRefusal == refused.notices[0],
                  "\(name) \(text) says \(refused.notices)")
            check(!logged.contains { $0.contains(text) }, "the log has the value of \(name): \(logged)")
            let quiet = query(name, text, web: web, quiet: true)
            check(quiet.asked == nil && quiet.notices.isEmpty && quiet.lastQueryRefusal != nil, "\(name) \(text) without notices")
            for fits in ["Müller*", ""] {
                let sent = query(name, fits, web: web)
                let bytes = sent.asked?.elements.first { $0.tag == tag }?.value
                check(sent.lastQuerySucceededValue && bytes.map(Array.init) == Array(fits.data(using: .isoLatin1)!) && sent.lastQueryRefusal == nil && sent.notices.isEmpty,
                      "\(name) «\(fits)» asks for \(String(describing: bytes))")
            }
            let absent = query(name, nil, web: web)
            check(absent.lastQuerySucceededValue && absent.asked?.elements.first { $0.tag == tag }?.value.isEmpty == true, "\(name) without a value is refused")
        }
    }

    let controller = QueryController()
    let characterSet = NetworkPreferences.queryCharacterSet
    func give(_ field: QueryWindowField, _ text: String) -> (givenUp: Bool, name: String?) {
        var filters = QueryWindowFilters()
        filters.fieldIndex = Int32(field.rawValue)
        filters.setText(text, of: field)
        let given = controller.addFilters(of: QueryWindowRun(filters: filters, customFieldKeyword: nil, sources: QueryWindowState()), to: QueryArrayController(), showError: true)
        return (given.givenUp, given.patientName)
    }
    for (field, text) in [(QueryWindowField.patientID, "Ω7"), (.accessionNumber, "12345–6"), (.patientName, "Łukasz")] {
        controller.preferences.set("ISO_IR 100", for: characterSet)
        HorosAlertPanel.shown = 0
        check(!give(field, "Müller").givenUp && HorosAlertPanel.shown == 0, "\(field) asks about a value that fits")
        HorosAlertPanel.answer = 0
        check(give(field, text).givenUp && HorosAlertPanel.shown == 1 && controller.preferences[characterSet] == "ISO_IR 100", "Cancel sends the \(field)")
        HorosAlertPanel.answer = HorosAlertDefaultResponse
        check(!give(field, text).givenUp && controller.preferences[characterSet] == "ISO_IR 192", "OK does not send the \(field) in UTF-8")
    }

    controller.preferences.set("ISO_IR 100", for: characterSet)
    let manager = QueryArrayController()
    check(controller.find("Łukasz", showError: false, manager: manager).count == 1 && manager.asked == ["LUKASZ*"], "the window asks for \(manager.asked)")
    let nowhere = Distant().studiesNow(matching: ["PatientsName": .string("Łukasz*")], on: DistantServer())
    check(nowhere.studies.isEmpty && nowhere.answered && QueryController.manager.asked.isEmpty, "the distant search asks for \(QueryController.manager.asked)")
    check(Distant().studiesNow(matching: ["PatientsName": .string("LUKASZ*")], on: DistantServer()).studies == ["study"], "the distant search does not ask without the diacritics")
    if failed { exit(1) }
    print("ok")
}
MainActor.assumeIsolated { run() }
'''
source = (HARNESS.replace('SEARCH\n', SEARCH).replace('ADDFILTERS\n', ADD_FILTERS).replace('ASKNAME', ASK_NAME).replace('DISTANT\n', DISTANT))
with tempfile.TemporaryDirectory(prefix='isix-query-encoding-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(source, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'),
                            *module_flags('IsiXDICOMNetwork', folder / 'modules'), '-o', str(folder / 'test')],
                           capture_output=True, text=True, timeout=280)
    if built.returncode:
        sys.exit('FAIL: does not compile:\n' + built.stderr[-4000:])
    run = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=60)
lines = [line for line in run.stdout.splitlines() if line.startswith('FAIL: ')]
if run.returncode or lines or not run.stdout.strip().endswith('ok'):
    print('\n'.join(lines) or 'FAIL: the harness stopped: ' + (run.stderr or run.stdout)[-1500:])
    sys.exit(1)
print('PASS: a filter that the character set cannot write asks no node, says why, and a name is still asked without its diacritics')
