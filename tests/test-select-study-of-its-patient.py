#!/usr/bin/env python3
"""The study list selects the study asked for, not another patient's of the same UID.

A node that corrects the patient of a study keeps its UIDs, and the copy
received before the correction stays in the list under the former patient. The
selection looked for the UID alone: selecting the corrected study of the node in
the history selected the former patient's in the list, whose history came in
place of the one clicked, and a double click then opened that patient's images.

-selectThisStudy: and what it calls are taken from the source and run on a list
of plain objects. `<git revision>` as an optional argument runs those of that
revision, the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402

revision = sys.argv[1] if len(sys.argv) > 1 else None
PATH = 'Horos/Sources/BrowserController+DatabaseSwitching.swift'
source = (subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{PATH}'], text=True) if revision
          else (root / PATH).read_text(encoding='utf-8'))
start, end = source.find('@objc(refuseToSelectStudy:reason:)'), source.find('// MARK: Deprecated accessors')
if start < 0 or end < start:
    raise SystemExit('FAIL: the selection of a study is not where this test takes it from')
helpers = ''.join(re.findall(r'\nprivate func (?:listedPatient|isLocalStudy)\(.*?\n\}\n', source, re.S))
patient = re.search(r'extension StudyPatientIdentity \{.*?\n\}\n', (root / 'Horos/Sources/HorosLocalQueryReader.swift').read_text(encoding='utf-8'), re.S)
if not patient:
    raise SystemExit('FAIL: the patient of a local study is not where this test takes it from')

STUBS = r'''
import AppKit
import IsiXContracts
import IsiXDatabase

final class Store {}
final class Context { let persistentStoreCoordinator: Store? = store }
let store = Store(), context = Context()
class NSManagedObject: NSObject { let managedObjectContext: Context? = context }
final class DicomDatabase { let managedObjectContext: Context? = context; init() {}; init?(for context: Context?) { return nil } }

final class DicomStudy: NSManagedObject {
    @objc let studyInstanceUID: String?, type = "Study"
    let patientID: String?, name: String?, patientUID: String?, objectID = NSObject()
    init(_ uid: String, _ id: String, _ name: String, _ birth: String = "1950") {
        studyInstanceUID = uid; patientID = id; self.name = name; patientUID = [name, id, birth].joined(separator: "-")
    }
    override var description: String { "\(patientUID!) here" }
}
class DCMTKQueryNode: NSObject {
    let answeredPatient: StudyPatientIdentity?
    init(_ id: String, _ name: String) { answeredPatient = StudyPatientIdentity(patientID: id, name: name, databaseKey: nil) }
}
final class DCMTKStudyQueryNode: DCMTKQueryNode {
    @objc let type = "Study"
    @objc func studyInstanceUID() -> String! { "1.2" }
}
enum StudyListItem {
    static func studyInstanceUID(_ item: Any) -> String? {
        (item as? DicomStudy)?.studyInstanceUID ?? (item as? DCMTKStudyQueryNode)?.studyInstanceUID()
    }
}
enum BrowserObjC {
    static func literallyEqual(_ a: String?, _ b: String?) -> Bool { a != nil && a == b }
    static func log(_ exception: Any, _ place: String) {}
}
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }

final class Outline {
    var rows: [AnyObject] = [], selectedRowIndexes = IndexSet()
    var selectedRow: Int { selectedRowIndexes.first ?? -1 }
    func item(atRow row: Int) -> Any? { rows[row] }
    func row(forItem item: Any?) -> Int { rows.firstIndex { $0 === item as AnyObject? } ?? -1 }
    func selectRowIndexes(_ rows: IndexSet, byExtendingSelection: Bool) { selectedRowIndexes = rows }
    func scrollRowToVisible(_ row: Int) {}
}
final class AlbumTable { let selectedRow = 0 }

final class BrowserController: NSObject {
    var database: DicomDatabase? = DicomDatabase()
    var horos_databaseOutline: Outline? = Outline(), horos_albumTable: AlbumTable? = AlbumTable()
    var searchString: String?, timeIntervalType = 0, horos_modalityFilterForQueries: String?, lastStudyNotOpenedReason: String?
    /// The studies of the database, and those a search leaves in the list.
    var all: [AnyObject] = [], found: [AnyObject]?
    var horos_outlineViewArray: [Any]? { horos_databaseOutline?.rows }
    func refreshStudyList(whileHidden: Bool) { horos_databaseOutline?.rows = found ?? all }
    func showEntireDatabase() { found = nil; searchString = nil }
}
'''
MAIN = r'''
let joao = DicomStudy("1.2", "ID1", "SILVA^JOAO"), joana = DicomStudy("1.2", "ID2", "SILVA^JOANA"), other = DicomStudy("1.9", "ID3", "SOUZA^ANA")
let ofNode = DCMTKStudyQueryNode("ID2", "Silva^Joana")

func select(_ label: String, _ study: Any, selected: DicomStudy, all: [DicomStudy], found: [DicomStudy]? = nil) {
    let browser = BrowserController()
    browser.all = all; browser.found = found; browser.searchString = found == nil ? nil : "ID1"
    browser.refreshStudyList(whileHidden: true)
    let outline = browser.horos_databaseOutline!
    outline.selectedRowIndexes = IndexSet(integer: outline.row(forItem: selected))
    let answer = browser.selectThisStudy(study)
    print("\(label): \(answer), \(outline.item(atRow: outline.selectedRow)!)")
}
select("node, former copy listed", ofNode, selected: other, all: [other, joao])
select("node, former copy selected", ofNode, selected: joao, all: [other, joao])
select("node, both listed", ofNode, selected: other, all: [joao, joana, other])
select("local, former copy selected", joana, selected: joao, all: [joao, joana, other])
select("local, hidden by a search", joana, selected: joao, all: [joao, joana, other], found: [joao])
select("former copy", joao, selected: joana, all: [joana, joao, other])
select("already selected", joana, selected: joana, all: [joao, joana, other])
// Local copies that differ in the birth date, or in the Patient ID, alone.
let born = DicomStudy("1.2", "ID1", "SILVA^JOAO", "1960"), otherID = DicomStudy("1.2", "ID2", "SILVA^JOAO")
select("other birth date, former copy selected", born, selected: joao, all: [joao, born, other])
select("other ID, hidden by a search", otherID, selected: other, all: [joao, otherID, other], found: [other, joao])
'''
EXPECTED = ['node, former copy listed: false, SOUZA^ANA-ID3-1950 here', 'node, former copy selected: false, SILVA^JOAO-ID1-1950 here',
            'node, both listed: true, SILVA^JOANA-ID2-1950 here', 'local, former copy selected: true, SILVA^JOANA-ID2-1950 here',
            'local, hidden by a search: true, SILVA^JOANA-ID2-1950 here', 'former copy: true, SILVA^JOAO-ID1-1950 here',
            'already selected: true, SILVA^JOANA-ID2-1950 here', 'other birth date, former copy selected: true, SILVA^JOAO-ID1-1960 here',
            'other ID, hidden by a search: true, SILVA^JOAO-ID2-1950 here']

with tempfile.TemporaryDirectory(prefix='horos-select-patient-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(STUBS + patient.group(0) + helpers
                                       + 'extension BrowserController {\n    ' + source[start:end] + '}\n' + MAIN, encoding='utf-8')
    flags = isix_modules.module_flags('IsiXDatabase', folder / 'modules')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', *map(str, flags), str(folder / 'main.swift'),
                            str(root / 'Horos/Sources/StudyNotOpenedReason.swift'), '-o', str(folder / 'probe')],
                           capture_output=True, text=True)
    if built.returncode:
        raise SystemExit('FAIL: the selection did not compile:\n' + built.stderr[-3000:])
    ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)

lines = ran.stdout.splitlines()
wrong = [f'{line}\n    expected {expected}' for line, expected in zip(lines, EXPECTED) if line != expected]
if ran.returncode or len(lines) != len(EXPECTED) or wrong:
    print('FAIL: the list selects a study by its UID alone' if wrong else 'FAIL: the probe ended early: ' + ran.stderr[-500:])
    for line in wrong:
        print('  ' + line)
    raise SystemExit(1)
print('PASS: of two studies with one UID the list selects the one of the patient asked for, and none for a study of a node '
      'that is here under another patient alone')
