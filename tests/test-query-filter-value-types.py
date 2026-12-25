#!/usr/bin/env python3
"""A filter reaches the node whether its value is a text, a number or a query date.

The Query window's custom field makes a query date of every filter named after
a date or a time, Repetition Time included, and the query took only text for
the attributes it did not know by name; a link or an XML-RPC request gives
Study Date as text, or as a number, and the query took only a query date for
it. Both ended before the node was asked: the window showed no study, and the
link said that the node could not be queried.

The search itself (query(withValues:identifier:) of DCMTKQueryNode+Query.swift,
with its reading of values), the query manager's addFilter and the module's
filter attributes are compiled as they are, with a node that keeps what it
would send. A value that is no date or time still ends the query, and says so
when the errors are shown.

    python3 tests/test-query-filter-value-types.py
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402

root = Path(__file__).resolve().parents[1]
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)


def read(path):
    return (root / path).read_text(encoding='utf-8')


node = read('Horos/Sources/DCMTKQueryNode+Query.swift')
start, end = node.index('    func query(withValues values: [Any]?, identifier given:'), node.index('    // MARK: DICOMweb search')
manager = read('Horos/Sources/QueryArrayController.swift')
at = manager.index('    public func addFilter(_ filter: Any!, forDescription description: String!) {')
add_filter = manager[at:manager.index('\n    }\n', at) + 7]
MODULES = [root / 'Modules' / path for path in (
    'IsiXDICOMNetwork/Sources/DICOMTag.swift', 'IsiXDICOMNetwork/Sources/QueryIdentifier.swift',
    'IsiXDICOMNetwork/Sources/QueryKeys.swift')]
DATES = [f'Modules/IsiXDICOMFile/Sources/{name}.swift' for name in ('DICOMCalendarDate', 'DICOMDateLayout')]

HARNESS = r'''
import Foundation

public protocol DICOMDateTimeValue { func dicomDateTimeString(defaultOffset: String) -> String? }
enum NetworkPreferences { static let queryCharacterSet = "STRINGENCODING" }
struct Preferences { subscript(key: String) -> String? { "ISO_IR 100" } }
struct ProcessSource { let preferences = Preferences() }
enum PreferencesSource { static let process = ProcessSource() }
extension NSString {
    class func encoding(forDICOMCharacterSet characterSet: String?) -> UInt { String.Encoding.isoLatin1.rawValue }
}
enum QueryLog { static func term(key: String?, value: Any?) -> String { key ?? "?" } }
enum LogText { static func error(_ error: Error) -> String { "\(error)" } }
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
enum DICOMwebSources { static func isDICOMwebServer(_ server: Any?) -> Bool { false } }
enum DICOMKeyword {
    static func standardTag(for keyword: String?) -> (group: UInt32, element: UInt32)? {
        ["SeriesDate": (0x0008, 0x0021), "ContentTime": (0x0008, 0x0033), "RepetitionTime": (0x0018, 0x0080)][keyword ?? ""]
    }
}

final class Node {
    var lastQueryRefusal: String?
    var lastQuerySucceededValue = false, lastQueryNotImplementedValue = false, lastQueryStatus: UInt16?
    var showErrorMessageValue = true
    var asked: DICOMQueryIdentifier?
    static var notices: [String] = []
    static func postNotice(_ title: String, _ message: String) { notices.append(message) }
    func synchronized(_ body: () -> Void) { body() }
    @discardableResult func endedNormally(_ exception: NSException?) -> Bool { exception == nil }
    func purgeChildren() {}
    func queryPrototype() -> DICOMQueryIdentifier? { DICOMQueryIdentifier() }
    func uid() -> String? { nil }
    func extraParameters() -> Any? { nil }
    func queryDICOMweb(_ identifier: DICOMQueryIdentifier) -> Bool { false }
    func setupNetwork(service: QueryRetrieveService, identifier: DICOMQueryIdentifier?) -> Bool {
        asked = identifier
        lastQuerySucceededValue = true
        return true
    }

QUERY
}

final class QueryManager {
    var filtersValue: NSMutableDictionary? = NSMutableDictionary()
ADDFILTER
}

var failed = false
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failed = true } }

/// What the node is asked for `name` when the filter has `value`; nil when it is not asked.
func asked(_ name: String, _ value: Any, _ tag: DICOMTag, showsErrors: Bool = true) -> (value: String?, notices: [String]) {
    let node = Node()
    node.showErrorMessageValue = showsErrors
    Node.notices = []
    node.query(withValues: [NSDictionary(objects: [value, name], forKeys: ["value" as NSString, "name" as NSString])], identifier: nil)
    check(node.lastQuerySucceededValue == (node.asked != nil), "\(name): the query of a node that was not asked succeeded")
    return (node.asked?.string(tag), Node.notices)
}
func sends(_ name: String, _ value: Any, _ tag: DICOMTag, _ expected: String, _ what: String) {
    let (sent, notices) = asked(name, value, tag)
    check(sent == expected && notices.isEmpty, "\(what) \(name) \(value) asks for \(sent ?? "nothing: the node is not asked"), not \(expected)")
}
/// As the Query window gives it.
func typed(_ name: String, _ text: String) -> Any {
    let manager = QueryManager()
    manager.addFilter(text, forDescription: name)
    return manager.filtersValue![name]!
}
let seriesDate = DICOMTag(0x0008, 0x0021), contentTime = DICOMTag(0x0008, 0x0033), repetitionTime = DICOMTag(0x0018, 0x0080)

// A link or an XML-RPC request.
for (name, tag) in [("StudyDate", DICOMTag.studyDate), ("PatientBirthDate", .patientBirthDate)] {
    for text in ["20260115", "20260101-20260131", "20260101-"] { sends(name, text, tag, text, "the text of") }
    sends(name, NSNumber(value: 20260115), tag, "20260115", "the number of")
}
for text in ["0930", "080000-120000"] { sends("StudyTime", text, .studyTime, text, "the text of") }
sends("PatientID", NSNumber(value: 296228), .patientID, "296228", "the number of")
sends("PatientID", "0296228", .patientID, "0296228", "the text of")
sends("SeriesDate", "20260115", seriesDate, "20260115", "the text of")
sends("RepetitionTime", NSNumber(value: 500), repetitionTime, "500", "the number of")
// The Query window.
sends("StudyDate", typed("StudyDate", "20260101-20260131"), .studyDate, "20260101-20260131", "the query date of")
sends("SeriesDate", typed("SeriesDate", "20260115"), seriesDate, "20260115", "the custom field")
sends("ContentTime", typed("ContentTime", "080000-120000"), contentTime, "080000-120000", "the custom field")
sends("RepetitionTime", typed("RepetitionTime", "500"), repetitionTime, "500", "the custom field")
// No date, no time, nothing that can be written.
for (name, value, tag) in [("StudyDate", "yesterday", DICOMTag.studyDate), ("StudyDate", "2026-01-15", .studyDate), ("StudyDate", "", .studyDate),
                           ("StudyTime", "morning", .studyTime), ("PatientBirthDate", ["19700101"], .patientBirthDate),
                           ("PatientID", ["1"], .patientID)] as [(String, Any, DICOMTag)] {
    let (sent, notices) = asked(name, value, tag)
    check(sent == nil && notices.count == 1 && notices[0].contains(name), "\(name) \(value) asks for \(sent ?? "nothing") with the notices \(notices)")
    let quiet = asked(name, value, tag, showsErrors: false)
    check(quiet.value == nil && quiet.notices.isEmpty, "\(name) \(value) shows a notice where the errors are not shown")
}
if failed { exit(1) }
print("ok")
'''

source = HARNESS.replace('QUERY\n', node[start:end]).replace('ADDFILTER\n', add_filter)
with tempfile.TemporaryDirectory(prefix='isix-query-values-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(source, encoding='utf-8')
    dates = [folder / Path(path).name for path in DATES]
    for path, copy in zip(DATES, dates):
        copy.write_text(read(path).replace('import IsiXImaging\n', ''), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', *map(str, [*MODULES, *dates]),
                            str(folder / 'main.swift'), '-o', str(folder / 'test')], capture_output=True, text=True, timeout=280)
    if built.returncode:
        sys.exit('FAIL: does not compile:\n' + built.stderr[-4000:])
    run = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=60)
lines = [line for line in run.stdout.splitlines() if line.startswith('FAIL: ')]
if run.returncode or lines or not run.stdout.strip().endswith('ok'):
    print('\n'.join(lines) or 'FAIL: the harness stopped: ' + (run.stderr or run.stdout)[-1500:])
    sys.exit(1)
print('PASS: a date, a time and a number reach the node as text, as a number and as the query date of the window; a value '
      'that is no date or time ends the query and says so')
