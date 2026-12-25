#!/usr/bin/env python3
"""The list of query results is exported with every value under its title.

The titles were those of the columns the first study had a value for, while
every row had a tab for each column: when the node did not send an attribute of
the first study, the values after it were under the title of another one.

The export and Save As of the query window are compiled as they are in the
sources, over an outline with the columns of the window and nodes without some
attributes. With a git revision as argument, they are those of that revision.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

root = Path(__file__).resolve().parents[1]


def read(path):
    if len(sys.argv) > 1:
        shown = subprocess.run(['git', '-C', str(root), 'show', sys.argv[1] + ':' + path], capture_output=True)
        return shown.stdout.decode('utf-8', 'replace') if shown.returncode == 0 else ''
    return (root / path).read_text(encoding='utf-8', errors='replace')


def member(text, start):
    """A method of a class, from `start` through the brace at its indentation."""
    at = text.index(start)
    end = '\n    }\n'
    return text[at:text.index(end, at) + len(end)]


results = read('Horos/Sources/QueryController+Results.swift')
members = (member(results, '    @objc(exportDBListOnlySelected:)') + member(results, '    @IBAction @objc(saveDBListAs:)')
           + member(read('Horos/Sources/QueryController.swift'), '    @IBAction @objc(copy:)')
           + member(read('Horos/Sources/QueryController+Query.swift'), '    nonisolated static func text(_ value: Any?) -> String {'))

code = r'''
import AppKit
import UniformTypeIdentifiers

/// The panel answers the file of the harness as soon as it opens.
@MainActor final class NSSavePanel {
    static var file: URL!
    var allowedContentTypes: [UTType] = [], nameFieldStringValue = ""
    var url: URL? { Self.file }
    func begin(_ answer: (NSApplication.ModalResponse) -> Void) { answer(.OK) }
}
@MainActor enum HorosAlertPanel {
    static var told: [String] = []
    @discardableResult static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        told.append(message)
        return 1
    }
}
/// The pasteboard of the harness, not that of the person at this Mac.
@MainActor final class NSPasteboard {
    enum PasteboardType { case string }
    static let general = NSPasteboard()
    private(set) var text: String?
    func declareTypes(_ types: [PasteboardType], owner: Any?) { text = nil }
    func setString(_ string: String, forType type: PasteboardType) { text = string }
}
enum HorosObjCException { static func perform(_ body: () -> Void) throws { body() } }

/// A result, with the attributes the node sent.
class DCMTKQueryNode: NSObject {
    let sent: [String: Any]
    init(_ sent: [String: Any]) { self.sent = sent }
    override func value(forKey key: String) -> Any? { sent[key] }
    @objc func numberImages() -> NSNumber! { sent["numberImages"] as? NSNumber }
}
final class DCMTKStudyQueryNode: DCMTKQueryNode {}
final class DCMTKSeriesQueryNode: DCMTKQueryNode {}

final class Outline: NSOutlineView {
    var items: [Any] = [], selected = IndexSet()
    override var numberOfRows: Int { items.count }
    override var selectedRowIndexes: IndexSet { selected }
    override func item(atRow row: Int) -> Any? { items[row] }
}
@MainActor final class QueryController: NSObject {
    let outlineView = Outline()
    /// The values of the list: 0 for a number of images the node did not say, as the window's data source answers.
    func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any? {
        let identifier = tableColumn!.identifier.rawValue, value = (item as! DCMTKQueryNode).value(forKey: identifier)
        if identifier == "numberImages" { return value ?? NSNumber(value: 0) }
        return identifier == "localCompleteness" ? "50%" : value
    }
MEMBERS}

@main @MainActor struct Harness {
    static func main() {
        var failures = 0
        func check(_ holds: Bool, _ what: String) { if !holds { print("FAIL:", what); failures += 1 } }
        let window = QueryController()
        for (identifier, title) in [("name", "Name"), ("Button", ""), ("patientID", "ID"), ("date", "Date"), ("numberImages", "Images"), ("accessionNumber", "Accession"),
                                    ("institutionName", "Institution"), ("referringPhysician", "Referring"), ("localCompleteness", "Local %")] {
            let column = NSTableColumn(identifier: .init(identifier))
            column.headerCell.stringValue = title
            window.outlineView.addTableColumn(column)
        }
        let first = DCMTKStudyQueryNode(["name": "DOE^JOHN", "patientID": "7", "institutionName": "Clinic"])
        let second = DCMTKStudyQueryNode(["name": "ROE^JANE", "date": "20260102", "numberImages": NSNumber(value: 12), "accessionNumber": "A9", "referringPhysician": "House"])
        window.outlineView.items = [first, DCMTKSeriesQueryNode(["name": "a series"]), second]
        window.outlineView.selected = [0, 1, 2]

        let expected = ["Name\tID\tDate\tImages\tAccession\tInstitution\tReferring", "DOE^JOHN\t7\t\t\t\tClinic\t", "ROE^JANE\t\t20260102\t12\tA9\t\tHouse"].joined(separator: "\r")
        for selected in [false, true] {
            let list = window.exportDBList(onlySelected: selected)
            check(list == expected, "the list is \(list.debugDescription)")
            check(Set(list.components(separatedBy: "\r").map { $0.components(separatedBy: "\t").count }).count == 1, "the rows do not have the columns of the titles")
        }

        // One row copies the name alone; more of them, the list.
        window.outlineView.selected = [2]
        window.copy(nil)
        check(NSPasteboard.general.text == "ROE^JANE", "one row copies \(NSPasteboard.general.text ?? "nothing")")
        window.outlineView.selected = [0, 2]
        window.copy(nil)
        check(NSPasteboard.general.text == expected, "two rows copy \(NSPasteboard.general.text ?? "nothing")")

        // Save As into a folder that takes no file, and then into one that does.
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        NSSavePanel.file = folder.appendingPathComponent("list.txt")
        try! FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        window.saveDBListAs(nil)
        check(HorosAlertPanel.told.count == 1 && HorosAlertPanel.told.first?.isEmpty == false, "a list that is not saved is not told of")
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        HorosAlertPanel.told = []
        window.saveDBListAs(nil)
        check(HorosAlertPanel.told.isEmpty && (try? String(contentsOf: NSSavePanel.file, encoding: .utf8)) == expected, "the list is not saved")
        if failures > 0 { exit(1) }
        print("ok: every value of the query results is exported under its title")
    }
}
'''.replace('MEMBERS', members)

with tempfile.TemporaryDirectory(prefix='horos-query-list-') as directory:
    work = Path(directory)
    (work / 'harness.swift').write_text(code, encoding='utf-8')
    (work / 'writer.swift').write_text(read('Horos/Sources/ExportedTextFile.swift'), encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-suppress-warnings', '-swift-version', '6', str(work / 'harness.swift'),
                    str(work / 'writer.swift'), str(root / 'Modules/IsiXDatabase/Sources/StudyMetadataCSV.swift'), '-o', str(work / 'harness')], check=True)
    (work / 'out').mkdir()
    ran = subprocess.run([str(work / 'harness'), str(work / 'out')]).returncode
    (work / 'out').chmod(0o755)
sys.exit(ran)
