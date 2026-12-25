#!/usr/bin/env python3
"""Patient history uses the selected study, preserves criteria and filters only the completed list.

The command of the database window and its double click are compiled with
stand-ins of the rows of the list (a local study and series, a study and a series
of a node, the surgical record as it is) and of the windows they talk to: the
query is by the Patient ID of the study of the row, a row without one is not
queried, and a double click on a study of a node retrieves it also when the node
does not say how many images it has.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

sources = Path(__file__).resolve().parents[1] / "Horos/Sources"
menu = (sources / "BrowserToolbar.swift").read_text()
assert menu.count('"querySelectedStudy:"') == 1
assert re.search(r'"searchForCurrentPatient:"\)\s+if isWritable \{\s+add\([^\n]+"querySelectedStudy:"\)\s+\}', menu)

network = (sources / "BrowserController+Network.swift").read_text()

query = (sources / "QueryController+Query.swift").read_text()
patient = query.split("public func queryPatientID(", 1)[1].split("\n    }", 1)[0]
positions = [patient.index(call) for call in ["savePresetInDictionary(", "emptyPreset(", "searchFieldID.stringValue = ID",
                                              "query(self)", "applyPresetDictionary(savedSettings)"]]
assert positions == sorted(positions)
local = query.split("private func filterReturnedStudies(", 1)[1].split("\n    }", 1)[0]
assert "replaceDisplayedStudies(" in local and "filter.studies[" in local
assert not re.search(r"query\(|queryAnswers\(|retrieve|applyPreset|emptyPreset", local, re.I)
refresh = query.split("public func refreshList(", 1)[1].split("\n    }", 1)[0]
assert "resultFilter?.accessory.removeFromParent()" in refresh and "resultFilter = nil" in refresh


def method(source, start):
    """The member of `source` whose declaration starts with `start`, whole."""
    begin = source.index("    " + start)
    return source[begin:source.index("\n    }\n", begin) + 7]


def function(source, start):
    begin = source.index(start)
    return source[begin:source.index("\n}\n", begin) + 3]


outline = (sources / "BrowserController+OutlineSelection.swift").read_text()
rows = (sources / "BrowserController+OutlineDataSource.swift").read_text()
selection = (sources / "BrowserController+DatabaseDragExport+Selection.swift").read_text(errors="replace")
# The command as a whole, from the first function of its own to its end.
command = network[network.index("    /// Query/Retrieve on the patient ID of the study selected"):]
command = method(command, "func querySelectedStudy(")
helper = method(network, "func patientID(ofRow") if "func patientID(ofRow" in network else ""

DRIVER = r'''
import AppKit

class Row: NSObject {
    let values: [String: Any]
    init(_ values: [String: Any]) { self.values = values }
    override func value(forKey key: String) -> Any? { values[key] }
    @objc func numberOfImages() -> NSNumber? { values["numberOfImages"] as? NSNumber }
}
/// In place of Core Data's: the rows need no store here.
class NSManagedObject: NSObject {}
class Local: NSManagedObject {
    let values: [String: Any]
    required init(_ values: [String: Any]) { self.values = values }
    var patientID: String? { values["patientID"] as? String }
    override func value(forKey key: String) -> Any? { values[key] }
    @objc func numberOfImages() -> NSNumber? { values["numberOfImages"] as? NSNumber }
    @objc func isDistant() -> Bool { false }
}
final class DicomStudy: Local {}
final class DicomSeries: Local { var study: DicomStudy? { values["study"] as? DicomStudy } }
class Node: Row { @objc func isDistant() -> Bool { true } }
final class DCMTKStudyQueryNode: Node {}
final class DCMTKSeriesQueryNode: Node { var study: DCMTKStudyQueryNode? { values["study"] as? DCMTKStudyQueryNode } }

@MainActor var log: [String] = []

@MainActor final class QueryController {
    static var shared: QueryController?
    static func current() -> QueryController? { shared }
    init(autoQuery: Bool) { Self.shared = self }
    func showWindow(_ sender: Any?) { log.append("window") }
    func queryPatientID(_ ID: String!) { log.append("query \(ID.map { "[" + $0 + "]" } ?? "nothing")") }
}
@MainActor enum HorosAlertPanel {
    static func runInformational(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) { log.append("alert") }
}
@MainActor final class Outline {
    var items: [Any] = [], selectedRowIndexes = IndexSet(), clickedRow = -1
    var selectedRow: Int { selectedRowIndexes.first ?? -1 }
    func item(atRow row: Int) -> Any? { items.indices.contains(row) ? items[row] : nil }
}
@MainActor final class BrowserController: NSObject {
    let horos_databaseOutline: Outline? = Outline()
    var window: NSWindow? { nil }
    func retrieveComparativeStudy(_ study: DCMTKStudyQueryNode!, select: Bool, open: Bool) { log.append("retrieve \(study?.values["patientID"] ?? "nothing")") }
    func databaseOpenStudy(_ item: NSManagedObject!) { log.append("open") }
MEMBERS
}
FUNCTIONS

@main struct Driver {
    @MainActor static func main() {
        let study = DicomStudy(["type": "Study", "patientID": "LOCAL", "numberOfImages": 3])
        let series = DicomSeries(["type": "Series", "study": study, "numberOfImages": 3])
        let node = DCMTKStudyQueryNode(["type": "Study", "patientID": "NODE"])
        let nodeSeries = DCMTKSeriesQueryNode(["type": "Series", "patientID": "WRONG", "study": node])
        let counted = DCMTKStudyQueryNode(["type": "Study", "patientID": "COUNTED", "numberOfImages": 12])
        let surgery = SurgicalProcedureOutlineRow(event: ["eventID": "1", "patientID": "SURG"])
        let browser = BrowserController()
        let outline = browser.horos_databaseOutline!
        var failed = false
        func expect(_ expected: [String], _ row: Any?, _ what: String, _ action: () -> Void) {
            log = []
            outline.items = row.map { [$0] } ?? []
            outline.selectedRowIndexes = row == nil ? [] : [0]
            action()
            if log != expected { print("FAIL: \(what): \(log), not \(expected)"); failed = true }
        }
        let query = { browser.querySelectedStudy(nil) }
        for (row, ID, what) in [(study, "LOCAL", "a local study"), (series, "LOCAL", "a local series"), (node, "NODE", "a study of a node"),
                                (nodeSeries, "NODE", "a series of a node"), (surgery, "SURG", "a surgical record")] as [(Any, String, String)] {
            expect(["window", "query [\(ID)]"], row, what, query)
        }
        for values in [["type": "Study"], ["type": "Study", "patientID": ""], ["type": "Study", "patientID": "  "]] {
            expect(["alert"], DicomStudy(values), "a local study without a Patient ID", query)
            expect(["alert"], DCMTKStudyQueryNode(values), "a study of a node without a Patient ID", query)
        }
        expect(["window"], nil, "nothing selected", query)

        let click = { browser.databaseDoublePressed(nil) }
        expect(["retrieve NODE"], node, "a double click on a study of a node that gives no count", click)
        expect(["retrieve NODE"], nodeSeries, "a double click on its series", click)
        expect(["retrieve COUNTED"], counted, "a double click on a study of a node", click)
        expect(["open"], study, "a double click on a local study", click)
        expect(["window", "query [EMPTY]"], DicomStudy(["type": "Study", "patientID": "EMPTY", "numberOfImages": 0]),
               "a double click on a local study without images", click)
        expect([], surgery, "a double click on a surgical record", click)
        if !failed { print("ok") }
    }
}
'''
members = [command, helper, method(outline, "func selectedOutlineItem()"), method(outline, "func studyOfRow("),
           method(selection, "func databaseDoublePressed(")]
functions = [function(rows, "@MainActor func rowValue("), function(rows, "@MainActor func isRowType("),
             *(function(selection, f"fileprivate func {name}(") for name in ("objcSend", "objcIsDistant", "objcIntValue"))]
with tempfile.TemporaryDirectory(prefix="query-patient-") as directory:
    folder = Path(directory)
    (folder / "driver.swift").write_text(DRIVER.replace("MEMBERS", "\n".join(members)).replace("FUNCTIONS", "\n".join(functions)))
    built = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-suppress-warnings", "-swift-version", "5",
                            "-target", "arm64-apple-macos15.0", "-module-cache-path", str(folder / "cache"), str(folder / "driver.swift"),
                            str(sources / "SurgicalProcedureOutline.swift"), "-o", str(folder / "tool")], capture_output=True, text=True)
    if built.returncode != 0:
        sys.exit("FAIL: the command does not compile with the test's rows\n" + built.stderr[-3500:])
    ran = subprocess.run([str(folder / "tool")], capture_output=True, text=True, timeout=60)
    if ran.stdout.strip() != "ok":
        sys.exit(f"FAIL: exit {ran.returncode}\n" + (ran.stdout + ran.stderr)[-4000:])
print("PASS: writable patient command, selected study or series, criteria restoration and local-only filtering")
