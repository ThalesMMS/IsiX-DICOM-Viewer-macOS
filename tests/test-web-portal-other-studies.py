#!/usr/bin/env python3
"""The other studies of a patient, as the page of a study in the web portal lists them.

With PACS On Demand the DICOM nodes are asked what they have of the patient,
and their answer is kept for a while:
- each account gets its own list of the database, whoever opened a study of the
  same patient before; the list made for one account was given to the next;
- an account with a filter is not shown what the nodes have, as in the albums,
  and neither is a deleted one; the filter "(YES == YES)" is none;
- what the nodes answered is asked again 30 seconds after they answered,
  however often the page is opened meanwhile;
- a distant study has no objectID, a patient may have no ID, and a study the
  nodes have more images of takes the place of the local one: the list stands.

The patient is the one the database groups studies by. Another person with the
same patient ID is not listed, nor is one who also has none, and what the nodes
answered of one is not given for the other. A study that says nothing of its
patient lists itself alone. A row whose patient has another name than the study
of the page, which the identity settings can allow, says it.

The list and its cache are compiled as they are from WebPortalResponse.swift,
with the rule of the unrestricted accounts from FederatedSearch.swift, the real
HorosObjCException and stubs for the application around them.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import process_graph_stand_in

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc, clang)', file=sys.stderr)
    sys.exit(2)

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
response = (sources / 'WebPortalResponse.swift').read_text()
federated = (sources / 'FederatedSearch.swift').read_text()


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at)]


SLICES = {
    'HELPERS': between(response, '/// The former `@synchronized(WebPortalResponseLock)`', '// MARK: - WebPortalResponse'),
    'CACHE': between(response, '    private final class DistantStudiesCache', '    @objc public class func clearOtherStudies'),
    'OTHER_STUDIES': between(response, '    /// Whether `user` is shown what the DICOM nodes have', '\n}\n\n// MARK: - DicomSeriesTransformer'),
    'UNRESTRICTED': between(federated, '    @objc public static func isUnrestrictedPermission(', '    @objc public static func permissionLabel('),
}

MAIN = r"""
import CoreData
import Foundation
import IsiXPreferences

HELPERS

@objc(FederatedSearch) final class FederatedSearch: NSObject {
UNRESTRICTED
}
@objc(DCMTKStudyQueryNode)
final class DCMTKStudyQueryNode: NSObject {
    @objc let name: String, studyInstanceUID: String, date: Date, noFiles: NSNumber
    init(_ name: String, _ uid: String, _ date: Double, files: Int = 3) {
        (self.name, studyInstanceUID, self.date, noFiles) = (name, uid, Date(timeIntervalSince1970: date), NSNumber(value: files))
    }
}
final class DicomStudy: NSObject {
    @objc let name: String, studyInstanceUID: String, date: Date, patientID: String?, patientUID: String?
    init(_ name: String, id: String?, patient: String?, _ uid: String, _ date: Double) {
        (self.name, patientID, patientUID, studyInstanceUID) = (name, id, patient, uid)
        self.date = Date(timeIntervalSince1970: date)
    }
}
/// Which has more files is decided there, under a test of its own; a local study here has 2.
enum StudyListItem {
    static func hasMoreFiles(_ distant: Any?, than item: Any) -> Bool {
        item is DicomStudy && (distant as! DCMTKStudyQueryNode).noFiles.intValue > 2
    }
}
var localStudies: [DicomStudy] = []
/// What the nodes have of the patient of a study, by the name of the study.
var distantStudies: [String: [DCMTKStudyQueryNode]] = [:]
var queries = 0
var clock = Date(timeIntervalSinceReferenceDate: 1_000_000)

final class WebPortalUser: NSObject {
    let isExistingAccount: Bool, studyPredicate: String?
    init(_ filter: String?, exists: Bool = true) { (studyPredicate, isExistingAccount) = (filter, exists) }
    class func studies(for user: WebPortalUser!, predicate: NSPredicate!, sortBy sortValue: String!) -> [Any]! {
        if let user, !user.isExistingAccount { return [] }
        let filter = NSPredicate(format: (user?.studyPredicate).flatMap { $0.isEmpty ? nil : $0 } ?? "YES == YES")
        return localStudies.filter { filter.evaluate(with: $0) && predicate.evaluate(with: $0) }
    }
}
final class WebPortalConnection: NSObject {
    let templateLock = NSRecursiveLock()
    let user: WebPortalUser?
    init(_ user: WebPortalUser?) { self.user = user }
}
final class PACSOnDemandNodes: Sendable { func comparativeServers() -> [Any]! { ["PACS"] } }
final class PACSOnDemandStandIn: Sendable { let nodes = PACSOnDemandNodes() }
extension ProcessGraph { var pacsOnDemand: PACSOnDemandStandIn { PACSOnDemandStandIn() } }
final class QueryController: NSObject {
    class func queryStudies(forPatient study: DicomStudy!, usePatientID: Bool, usePatientName: Bool, usePatientBirthDate: Bool, servers: [Any]!, showErrors: Bool) -> [Any]! {
        queries += 1
        return distantStudies[study.name]
    }
}

final class DicomStudyTransformer: NSObject {
    private static let otherStudiesForThisPatientCache = DistantStudiesCache(now: { clock })
CACHE
    private static var pacsOnDemand: Bool { true }
OTHER_STUDIES
    func list(_ study: DicomStudy, _ user: WebPortalUser?) -> String {
        guard let list = otherStudies(for: study, wpc: WebPortalConnection(user)) else { return "nil" }
        return list.map { ($0 as AnyObject).value(forKey: "name") as! String }.joined(separator: ",")
    }
}

let page = DicomStudyTransformer()
var failed = false
func check(_ found: String, _ expected: String, _ what: String) {
    if found != expected { print("FAIL: \(what): \(found), expected \(expected)"); failed = true }
}
func asked(_ count: Int, _ what: String) {
    if queries != count { print("FAIL: \(what): the nodes were asked \(queries) times, expected \(count)"); failed = true }
    queries = 0
}

// Two accounts, one after the other, for the same patient.
let everyone = WebPortalUser(""), one = WebPortalUser("name == 'A'")
let a = DicomStudy("A", id: "P1", patient: "ANN-P1-", "1.1", 1_000), b = DicomStudy("B", id: "P1", patient: "ANN-P1-", "1.2", 2_000)
let c = DicomStudy("C", id: "P2", patient: "BOB-P2-", "2.1", 1_000), d = DicomStudy("D", id: "P2", patient: "BOB-P2-", "2.2", 2_000)
localStudies = [a, b, c, d]
distantStudies = ["A": [DCMTKStudyQueryNode("FAR", "1.3", 3_000)], "C": [DCMTKStudyQueryNode("FAR2", "2.3", 3_000)]]
check(page.list(a, everyone), "FAR,B,A", "an account without a filter")
check(page.list(a, one), "A", "an account with a filter, after one without")
asked(1, "the two accounts")
check(page.list(c, WebPortalUser("name == 'C'")), "C", "an account with a filter, first")
asked(0, "an account with a filter")
check(page.list(c, WebPortalUser("(YES == YES)")), "FAR2,D,C", "an account that sees every study, after one with a filter")
check(page.list(c, nil), "FAR2,D,C", "a portal without sign-in")
asked(1, "the accounts without a filter")
check(page.list(c, WebPortalUser(nil, exists: false)), "", "a deleted account")

// 30 seconds from the answer, however often it is read.
clock += 100
check(page.list(a, everyone), "FAR,B,A", "after the time")
asked(1, "after the time")
distantStudies["A"] = [DCMTKStudyQueryNode("NEW", "1.4", 4_000)]
for _ in 0..<5 {
    clock += 5
    check(page.list(a, everyone), "FAR,B,A", "within the time")
}
asked(0, "within the time")
clock += 5
check(page.list(a, everyone), "NEW,B,A", "30 seconds after the answer")
asked(1, "30 seconds after the answer")

// A local study the nodes have more images of.
UserDefaults.standard.register(defaults: ["preferStudyWithMoreImages": true])
let part = DicomStudy("PART", id: "P3", patient: "CAT-P3-", "3.1", 1_000), whole = DicomStudy("WHOLE", id: "P3", patient: "CAT-P3-", "3.2", 500)
localStudies = [part, whole]
distantStudies["PART"] = [DCMTKStudyQueryNode("MORE", "3.1", 1_000), DCMTKStudyQueryNode("SAME", "3.2", 500, files: 2)]
check(page.list(part, everyone), "MORE,WHOLE", "more images")
CASES
exit(failed ? 1 : 0)
"""

CASES = r"""
// Two people with one patient ID, and two without any.
let doe = DicomStudy("DOE", id: "1234", patient: "DOE-1234-", "4.1", 1_000), roe = DicomStudy("ROE", id: "1234", patient: "ROE-1234-", "4.2", 2_000)
let doeAgain = DicomStudy("DOE2", id: "1234", patient: "Doe-1234-", "4.3", 3_000)
localStudies = [doe, roe, doeAgain]
distantStudies = ["DOE": [DCMTKStudyQueryNode("DOE3", "4.4", 4_000)], "ROE": [DCMTKStudyQueryNode("ROE3", "4.5", 4_000)]]
check(page.list(doe, everyone), "DOE3,DOE2,DOE", "a patient whose ID another has")
check(page.list(roe, everyone), "ROE3,ROE", "the other patient of the same ID")
let dan = DicomStudy("DAN", id: nil, patient: "DAN--", "5.1", 1_000), eve = DicomStudy("EVE", id: "", patient: "EVE--19700101", "5.2", 2_000)
let blank = DicomStudy("BLANK", id: "", patient: "--", "5.3", 3_000), blank2 = DicomStudy("BLANK2", id: "", patient: "--", "5.4", 4_000)
let nameless = DicomStudy("NAMELESS", id: "", patient: "NO NAME--", "5.5", 5_000), nameless2 = DicomStudy("NAMELESS2", id: "", patient: "NO NAME--", "5.6", 6_000)
let unread = DicomStudy("UNREAD", id: nil, patient: nil, "5.7", 7_000)
localStudies = [dan, eve, blank, blank2, nameless, nameless2, unread]
for study in localStudies { check(page.list(study, everyone), study.name, "a study without a patient ID") }
"""

SLICES['CASES'] = CASES
for name, text in SLICES.items():
    MAIN = MAIN.replace(f'\n{name}\n', f'\n{text}\n', 1)

row = '%[IF:!ComparativeStudy.name==Study.name%%X:ComparativeStudy.name% - %]IF:!ComparativeStudy.name==Study.name%'
if row not in (root / 'Horos/Resources/WebServicesHTML/English/study.html').read_text():
    print('FAIL: a row of the page does not say that its patient has another name')
    sys.exit(1)

with tempfile.TemporaryDirectory(prefix='horos-portal-other-studies-') as tmp:
    folder = Path(tmp)
    (folder / 'bridging.h').write_text('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n')
    (folder / 'main.swift').write_text(MAIN)
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(sources), str(sources / 'HorosObjCException.m'),
                    '-o', str(folder / 'exception.o')], check=True)
    build = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(folder / 'bridging.h'),
                            '-Xcc', '-I' + str(sources), *process_graph_stand_in.swift_flags(folder / 'isix'),
                            str(folder / 'main.swift'), str(folder / 'exception.o'), '-o', str(folder / 'probe')],
                           capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stderr[-4000:])
        print('FAIL: the harness did not compile')
        sys.exit(1)
    run = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=120)
print(run.stdout.strip())
if run.returncode != 0:
    print(run.stderr[-2000:])
    print('FAIL: the other studies of a patient')
    sys.exit(1)
print('PASS: each account has its own list, only an unrestricted one what the nodes have, asked again 30 seconds after the answer')
