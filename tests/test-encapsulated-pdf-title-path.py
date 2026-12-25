#!/usr/bin/env python3
"""The PDF of a series is written for the PDF application inside a folder of its own.

The title of the document, which comes with the DICOM file, was the name of
the file in TEMP.noindex as it stood. A "/" made the name a path into a folder
that does not exist and nothing was written; "../" took it out of the folder,
where a PDF of that name was removed and replaced.

ViewerOpener.writePDF is compiled as it is, with the naming rule of
IsiXDatabase, and writes titles of each kind in a throwaway folder: the file
is always a readable PDF in a new folder of it, under the title, and the files
where the old path led keep their bytes. The former lines run beside it and
must reach them, so that the case measures something. A folder that cannot be
written gives no file, and the caller then says so. Nor may the opening stop
the application for a fixed time once the document is handed over.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
opener = (root / 'Horos/Sources/ViewerOpener.swift').read_text(encoding='utf-8')
rules = (root / 'Modules/IsiXDatabase/Sources/ExportRules.swift').read_text(encoding='utf-8')


def block(text, signature, indent):
    """The declaration that starts with `signature`, up to the brace that closes it."""
    start = text.index(signature)
    return text[start:text.index(f'\n{indent}}}\n', start) + len(indent) + 3]


opening = block(opener, '    private func openExternally(_ item: NSManagedObject?) -> Bool {', '    ')
call = opening.index('path = Self.writePDF(pdfData, title: dcmObject?.attributeValue(withName: "DocumentTitle") as? String, in: database?.tempDirPath())')
refused = opening[call:opening.index('} else if DICOMSOPClass.isStructuredReport', call)]
assert refused.index('if path == nil {') < refused.index('HorosAlertPanel.run(') < refused.index('return false'), \
    'a PDF that could not be written is not announced'
assert opening.count('"DocumentTitle"') == 1, 'the title of the document is read for something else than the name of the file'

# The application goes on at once after it hands the document over, and a
# document no application opened goes to the 2D viewer.
assert 'sleep(' not in opening, 'opening a document outside stops the application for a fixed time'
handed = opening[opening.index('if let path, NSWorkspace.shared.open(URL(fileURLWithPath: path)) == false {'):opening.index('// RTSTRUCT')]
assert ''.join(handed.split()).startswith('ifletpath,NSWorkspace.shared.open(URL(fileURLWithPath:path))==false{r=false}else{r=true}'), \
    'a document that no application opened is said to be open'

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

MAIN = r'''
import Foundation

enum ViewerOpener {
WRITE
    static func written(_ title: String?, in folder: String?) -> String? { writePDF(pdf, title: title, in: folder) }
}

let pdf = Data("%PDF-1.4 received".utf8), kept = Data("kept".utf8)
var failures: [String] = []
func check(_ condition: Bool, _ message: String) { if !condition { failures.append(message) } }

let files = FileManager.default
let base = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let temporary = base.appendingPathComponent("Database/TEMP.noindex")
try files.createDirectory(at: temporary, withIntermediateDirectories: true)
let outside = base.appendingPathComponent("Contract.pdf"), beside = temporary.appendingPathComponent("Report.pdf")

/// The former lines.
func formerly(_ title: String) {
    let path = (temporary.path as NSString).appendingPathComponent((title as NSString).appendingPathExtension("pdf")!)
    try? files.removeItem(atPath: path)
    (pdf as NSData).write(toFile: path, atomically: true)
}
try kept.write(to: outside)
formerly("../../Contract")
check((try? Data(contentsOf: outside)) == pdf, "the former path does not reach the file outside: the case measures nothing")
formerly("Laudo 10/12/2026")
check((try? files.contentsOfDirectory(atPath: temporary.path)) == [], "the former path was written with a slash in the title")

try kept.write(to: outside)
try kept.write(to: beside)
let titles: [(String?, String?)] = [
    ("Report", "Report.pdf"), ("Report.PDF", "Report.PDF"), ("Laudo 10/12/2026", "Laudo 10-12-2026.pdf"), ("../../Contract", "Contract.pdf"),
    ("", "PDFFile.pdf"), (nil, "PDFFile.pdf"), ("..", "PDFFile.pdf"), ("one\ntwo", "one two.pdf"),
    (String(repeating: "a", count: 300), nil), (String(repeating: "\u{E9}", count: 300), nil), (String(repeating: "\u{D55C}", count: 300), nil)]
var folders = Set<String>()
for (title, name) in titles {
    let label = String((title ?? "nil").prefix(24))
    guard let path = ViewerOpener.written(title, in: temporary.path) else { failures.append("\(label): not written"); continue }
    let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    check((try? Data(contentsOf: file)) == pdf, "\(label): the file does not hold the document")
    check(file.deletingLastPathComponent().deletingLastPathComponent().path == temporary.path, "\(label): written at \(path)")
    check(folders.insert(file.deletingLastPathComponent().path).inserted, "\(label): the folder was used before")
    if let name { check(file.lastPathComponent == name, "\(label): named \(file.lastPathComponent)") }
    check(file.pathExtension.lowercased() == "pdf", "\(label): not a .pdf")
}
check((try? Data(contentsOf: outside)) == kept, "a file outside the folder was replaced")
check((try? Data(contentsOf: beside)) == kept, "a file of the folder was replaced")

check(ViewerOpener.written("Report", in: nil) == nil, "written without a folder")
check(ViewerOpener.written("Report", in: outside.path) == nil, "a file taken for the folder is said to be written")

for failure in failures { print("FAIL: \(failure)") }
exit(failures.isEmpty ? 0 : 1)
'''

with tempfile.TemporaryDirectory(prefix='horos-pdf-title-') as tmp:
    tmp = Path(tmp)
    (tmp / 'Naming.swift').write_text('import Foundation\n' + block(rules, 'public enum ExportNaming {', ''), encoding='utf-8')
    write = block(opener, '    nonisolated private static func writePDF(', '    ')
    (tmp / 'main.swift').write_text(MAIN.replace('WRITE', write), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(tmp / 'Naming.swift'), str(tmp / 'main.swift'), '-o', str(tmp / 'probe')],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe did not build: ' + built.stderr[-3000:])
    run = subprocess.run([str(tmp / 'probe'), str(tmp / 'files')], capture_output=True, text=True, timeout=60)
    if run.returncode:
        sys.exit(run.stdout + run.stderr[-2000:])
print('PASS: the PDF of a series is written under its title in a new folder of TEMP.noindex, never elsewhere')
