#!/usr/bin/env python3
"""A text export that cannot be written says why, and keeps the file that was there.

Export XML and Export Text of the metadata window and File > Export > Database
List closed their panel as if all had gone well when the disk was full, the
share was gone or the folder took no file; the first two wrote over the file of
the same name from its start, and left it cut. Export Text of a file that is not
DICOM did nothing at all.

The three commands are compiled as they are in the sources, with a save panel
that answers a file at once, and write into a folder without permission, where
a file of that name is, and then into the same folder with it. With a git
revision as argument, the commands are those of that revision.
"""
from pathlib import Path
import re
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


window, listing = read('Horos/Sources/XMLController.swift'), read('Horos/Sources/StudyListExport.swift')
writer = read('Horos/Sources/ExportedTextFile.swift')
identifiers = '\n'.join(re.findall(r'^private let \w+ToolbarItemIdentifier = .*$', window, re.M))
at = window.index('private func isEqualToString(')
equal = window[at:window.index('\n}\n', at) + 3]

code = r'''
import AppKit
import UniformTypeIdentifiers

/// The panel answers the file of the harness as soon as it opens.
@MainActor final class NSSavePanel {
    static var file: URL!
    var canSelectHiddenExtension = false, allowedContentTypes: [UTType] = [], nameFieldStringValue = ""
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
struct Study { let name: String? = "DOE^JOHN", studyName: String? = "Chest" }
struct Series { let study: Study? = Study() }
struct Image { let series: Series? = Series() }
struct Dataset: CustomStringConvertible { let description = "the text" }

IDENTIFIERS
EQUAL
@MainActor final class XMLController: NSObject {
    let _imObj: Image? = Image(), _viewer: NSObject? = nil
    var xmlDocument: XMLDocument? = XMLDocument(rootElement: XMLElement(name: "DICOMObject")), dcmDocument: Dataset? = Dataset()
WINDOW}
@MainActor final class StudyListExport {
    func databaseList(onlySelected: Bool) -> String { "the list" }
LISTING}

@main @MainActor struct Harness {
    static func main() {
        let files = FileManager.default, folder = URL(fileURLWithPath: CommandLine.arguments[1])
        var failures = 0
        func check(_ holds: Bool, _ what: String) { if !holds { print("FAIL:", what); failures += 1 } }
        func protect(_ protected: Bool) { try! files.setAttributes([.posixPermissions: protected ? 0o555 : 0o755], ofItemAtPath: folder.path) }

        let window = XMLController(), former = "the export of yesterday"
        let commands: [(String, String, () -> Void)] = [("Export XML", window.xmlDocument!.xmlString, { window.exportXML(nil) }),
                                                        ("Export Text", "the text", { window.exportText(nil) }),
                                                        ("Database List", "the list", { StudyListExport().saveDatabaseList() })]
        for (name, text, export) in commands {
            NSSavePanel.file = folder.appendingPathComponent(name + ".txt")
            try! former.write(to: NSSavePanel.file, atomically: true, encoding: .utf8)
            HorosAlertPanel.told = []
            protect(true)
            let before = try! files.contentsOfDirectory(atPath: folder.path).sorted()
            export()
            check(HorosAlertPanel.told.count == 1 && HorosAlertPanel.told.first?.isEmpty == false, "\(name): the reason is not told: \(HorosAlertPanel.told)")
            check(try! String(contentsOf: NSSavePanel.file, encoding: .utf8) == former, "\(name): the file that was there is lost")
            check(try! files.contentsOfDirectory(atPath: folder.path).sorted() == before, "\(name): part of a file is left")
            protect(false)
            HorosAlertPanel.told = []
            export()
            check(HorosAlertPanel.told.isEmpty && (try! String(contentsOf: NSSavePanel.file, encoding: .utf8)) == text, "\(name): the file is not written: \(HorosAlertPanel.told)")
        }

        // A NIfTI file has XML to show and no DICOM dataset to write as text.
        func isEnabled(_ identifier: String) -> Bool { window.validateToolbarItem(NSToolbarItem(itemIdentifier: .init(identifier))) }
        check(isEnabled(ExportTextToolbarItemIdentifier) && isEnabled(ExportToolbarItemIdentifier), "the exports of a DICOM file are disabled")
        window.dcmDocument = nil
        check(!isEnabled(ExportTextToolbarItemIdentifier), "Export Text is enabled for a file that is not DICOM")
        check(isEnabled(ExportToolbarItemIdentifier), "Export XML is disabled for a file that is not DICOM")
        if failures > 0 { exit(1) }
        print("ok: the three exports say why they failed, and keep the file that was there")
    }
}
'''
code = (code.replace('IDENTIFIERS', identifiers).replace('EQUAL', equal)
        .replace('WINDOW', ''.join(member(window, '    @objc(%s:)' % name) for name in ('exportXML', 'exportText', 'validateToolbarItem')))
        .replace('LISTING', member(listing, '    func saveDatabaseList() {')))

with tempfile.TemporaryDirectory(prefix='horos-export-failures-') as directory:
    work = Path(directory)
    (work / 'harness.swift').write_text(code, encoding='utf-8')
    (work / 'writer.swift').write_text(writer, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-suppress-warnings', '-swift-version', '6', str(work / 'harness.swift'),
                    str(work / 'writer.swift'), '-o', str(work / 'harness')], check=True)
    (work / 'out').mkdir()
    ran = subprocess.run([str(work / 'harness'), str(work / 'out')]).returncode
    (work / 'out').chmod(0o755)
sys.exit(ran)
