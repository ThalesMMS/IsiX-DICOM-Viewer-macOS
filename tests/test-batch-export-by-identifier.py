#!/usr/bin/env python3
"""A list of identifiers exports the studies it names, and says what happened.

The request behind this is five hundred medical record numbers and no wish to
find each one by hand. Two things make that safe to run unattended, and both are
checked here: the list is resolved by identifier and never by name, so two
patients who share a name are never merged; and the run leaves a report - per
identifier, the studies found, the files, the bytes and a digest of them - so it
can be checked afterwards instead of trusted.

-exportStudiesForIdentifiers:toDirectory:dryRun: is the browser's selector; the
work is StudyListExport.run(identifiers:to:dryRun:) (StudyListExport.swift), which
the checks read, over the rules of IdentifierListExport (IsiXDatabase), which are
compiled and run here.

The menu command ends by saying how many identifiers were exported, not found,
failed and cancelled: a destination that takes no file left all of that in a
report that was not written either. What it says is compiled as it is in the
source and run over a destination without permission: the reason of the report is
told, and the report is saved where the person then chooses. The selector, which
scripts send, asks nothing.

The digest is over the files, not over the order they were read: the same set
enumerated differently has to answer the same, and a file that changed, arrived
or went missing has to change it.
"""
from pathlib import Path
import hashlib
import json
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []
sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text  # noqa: E402
browser = source_text('StudyListExport')
facade = source_text('BrowserController+DatabaseDragExport+Selection')
if 'StudyListExport(browser: self).exportStudies(identifiers:' not in facade:
    failures.append('-exportStudiesForIdentifiers:toDirectory:dryRun: no longer hands its work to StudyListExport')

if 'run(identifiers: identifiers, to: directory, dryRun: dryRun).report' not in browser:
    failures.append('the selector no longer returns the report of the run')
if 'tell(of: run(identifiers: identifiers, to: directory, dryRun: isDryRun), dryRun: isDryRun)' not in browser:
    failures.append('the menu command ends without saying what became of the identifiers')
at = browser.find('private func run(identifiers: ')
# The method ends at the first closing brace at its own indentation after the
# Wait window is closed: the report is written after that.
body = browser[at:browser.index('\n    }\n', browser.index('wait?.close()', at))] if at >= 0 else ''
if not body:
    failures.append('exportStudiesForIdentifiers:toDirectory:dryRun: is gone')
else:
    # By identifier. A predicate on the name is what merges two people.
    if 'patientID == %@' not in body:
        failures.append('the list is no longer resolved by patient identifier')
    if re.search(r'NSPredicate\(format:\s*"name\b', body):
        failures.append('the list is resolved by name, which merges patients who share one')
    # Cancellation, and a dry run that copies nothing.
    if 'wait?.aborted()' not in body or 'wait?.setCancel(true)' not in browser[at - 4000:at + 4000]:
        failures.append('the run cannot be cancelled')
    if 'IdentifierListExport.StudyFiles(directory: directory, identifier: identifier, dryRun: dryRun)' not in body:
        failures.append('the browser does not pass the dry run choice to the file exporter')
    # The report, with the counts and the digest.
    for wanted in ('files.add(paths: paths, studyInstanceUID: study.studyInstanceUID', 'let digest = files.digest',
                   'troubled: !files.trouble.isEmpty', 'IdentifierListExport.row(identifier:', 'IdentifierListExport.reportFileName'):
        if wanted not in body:
            failures.append('the run does not produce %s' % wanted)
    if 'status: .notFound' not in body:
        failures.append('an identifier nothing answers to is not reported')

for failure in failures:
    print('FAIL: %s' % failure)
reported = len(failures)

with tempfile.TemporaryDirectory(prefix='horos-batch-export-') as tmp:
    p = Path(tmp)
    # Files whose digests are known independently, so the Swift answer can be
    # checked against one computed here rather than against itself.
    contents = [b'first', b'second', b'third']
    paths = []
    for index, data in enumerate(contents):
        path = p / str(index) / 'image.bin'
        path.parent.mkdir()
        path.write_bytes(data)
        paths.append(str(path))
    expected = hashlib.sha256()
    for digest in sorted(hashlib.sha256(data).hexdigest() for data in contents):
        expected.update(digest.encode())

    main = '''import Foundation

let paths = %s
var digest = IdentifierListExport.FileSetDigest()
for path in paths { precondition(digest.add(path: path), path) }
precondition(digest.fileCount == 3)
precondition(digest.byteCount == %d)
precondition(digest.unreadable.isEmpty)
print("digest", digest.hexDigest)

// One multiframe file and two more files with the same leaf name. The
// preview must create nothing. Running again must reuse identical files.
let directory = CommandLine.arguments[1]
for preview in [true, false, false] {
    var run = IdentifierListExport.StudyFiles(directory: directory, identifier: "AB", dryRun: preview)
    run.add(paths: paths + Array(repeating: paths[0], count: 3), studyInstanceUID: "123", fallbackID: "")
    precondition(run.trouble.isEmpty)
    precondition(run.digest.fileCount == digest.fileCount && run.digest.byteCount == digest.byteCount)
    precondition(run.digest.hexDigest == digest.hexDigest)
    if preview { precondition(try! FileManager.default.contentsOfDirectory(atPath: directory).isEmpty) }
}

// The same files in another order answer the same.
var reversed = IdentifierListExport.FileSetDigest()
for path in paths.reversed() { reversed.add(path: path) }
precondition(reversed.hexDigest == digest.hexDigest, "the order of reading changed the answer")

// One file fewer does not.
var fewer = IdentifierListExport.FileSetDigest()
for path in paths.dropLast() { fewer.add(path: path) }
precondition(fewer.hexDigest != digest.hexDigest)
precondition(IdentifierListExport.FileSetDigest().hexDigest == "", "nothing hashed is not a digest of nothing")

// A file that cannot be read is named rather than passed over in silence.
var missing = IdentifierListExport.FileSetDigest()
precondition(!missing.add(path: paths[0] + "-not-here"))
precondition(missing.unreadable.count == 1 && missing.fileCount == 0)

// The list: one per line, comments and blanks dropped, each kept once, and a
// spreadsheet column taken as its first field.
let identifiers = IdentifierListExport.identifiers(fromText: """
MRN-1
  MRN-2  # the second

MRN-1
# a whole line
"MRN-3",Silva Maria,2026
""")
precondition(identifiers == ["MRN-1", "MRN-2", "MRN-3"], "\\(identifiers)")
precondition(IdentifierListExport.identifiers(fromText: "").isEmpty)

// A row says all of it, in the order the header promises.
let row = IdentifierListExport.row(identifier: "MRN-1", status: "exported", names: ["A", "B"],
                                  studies: 2, files: 5, bytes: 1234, digest: "abc", detail: "")
precondition(row.count == IdentifierListExport.header.count)
precondition(row[0] == "MRN-1" && row[1] == "exported" && row[2] == "A; B")
precondition(row[3] == "2" && row[4] == "5" && row[5] == "1234" && row[6] == "abc")

print("PASS: the digest is over the files, not their order, and the list is read once each")
''' % (json.dumps(paths), sum(len(data) for data in contents))

    (p / 'main.swift').write_text(main)
    build = subprocess.run(['swiftc', str(root / 'Modules/IsiXDatabase/Sources/IdentifierListExport.swift'),
                            str(root / 'Modules/IsiXDatabase/Sources/IdentifierListFiles.swift'),
                            str(root / 'Modules/IsiXDatabase/Sources/StudyMetadataCSV.swift'),
                            str(p / 'main.swift'), '-o', str(p / 'test')],
                           capture_output=True, text=True)
    if build.returncode:
        print(build.stderr.strip()[-2000:])
        sys.exit('the manifest did not compile')
    output = p / 'output'
    output.mkdir()
    checks = subprocess.run([str(p / 'test'), str(output)], capture_output=True, text=True)
    print((checks.stdout + checks.stderr).strip())
    if checks.returncode:
        failures.append('the manifest does not hold together')
    else:
        delivered = sorted(path.read_bytes() for path in output.rglob('*') if path.is_file())
        if delivered != sorted(contents):
            failures.append('the physical copies differ from the files in the manifest')
        answered = re.search(r'digest ([0-9a-f]{64})', checks.stdout)
        if not answered:
            failures.append('the digest was not reported')
        elif answered.group(1) != expected.hexdigest():
            failures.append('the digest is %s where SHA-256 over the sorted file digests is %s'
                            % (answered.group(1), expected.hexdigest()))

# What the command says at the end, over a destination that takes no file.
tells = r'''
import AppKit
import UniformTypeIdentifiers

/// The panel answers, one by one, the files of the harness; nil is Cancel.
@MainActor final class NSSavePanel {
    static var files: [URL?] = []
    var allowedContentTypes: [UTType] = [], nameFieldStringValue = "", url: URL?
    func runModal() -> NSApplication.ModalResponse { url = Self.files.removeFirst(); return url == nil ? .cancel : .OK }
}
@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1
    static var told: [String] = [], failed: [String] = [], answers: [Int] = []
    @discardableResult static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        told.append(message)
        return 1
    }
    static func runCritical(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        failed.append(message)
        return answers.removeFirst()
    }
}
@MainActor final class StudyListExport {
MEMBERS
    /// The end of a run whose destination is `folder`, as the command has it.
    func end(_ rows: [[String]], in folder: URL, dryRun: Bool = false) {
        let report = IdentifierListExport.report(rows: rows)
        tell(of: (rows, report, StudyListExport.write(report: report, to: folder.appendingPathComponent(IdentifierListExport.reportFileName))), dryRun: dryRun)
    }
}
@main @MainActor struct Harness {
    static func main() throws {
        let files = FileManager.default, root = URL(fileURLWithPath: CommandLine.arguments[1])
        let good = root.appendingPathComponent("good"), bad = root.appendingPathComponent("bad")
        for folder in [good, bad] { try files.createDirectory(at: folder, withIntermediateDirectories: false) }
        func row(_ identifier: String, _ status: IdentifierListExport.Status) -> [String] { IdentifierListExport.row(identifier: identifier, status: status) }
        let export = StudyListExport(), header = [IdentifierListExport.header]
        let rows = header + [row("A", .exported), row("B", .exported), row("C", .notFound), row("D", .failed), row("E", .cancelled), row("F", .cancelled), row("G", .cancelled)]
        let counts = "Identifiers exported: 2\nNot found: 1\nFailed, in whole or in part: 1\nCancelled: 3"
        export.end(rows, in: good)
        precondition(HorosAlertPanel.failed.isEmpty && HorosAlertPanel.told.count == 1 && HorosAlertPanel.told[0].hasPrefix(counts + "\n\n"), "\(HorosAlertPanel.told)")
        export.end(header + [row("A", .dryRun), row("B", .notFound)], in: good, dryRun: true)
        precondition(HorosAlertPanel.told.last!.hasPrefix("Identifiers found, nothing copied (dry run): 1\nNot found: 1\nFailed, in whole or in part: 0\nCancelled: 0\n\n"), "\(HorosAlertPanel.told)")

        // Another place that takes no file, a panel cancelled, and one that does.
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: bad.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bad.path) }
        let saved = good.appendingPathComponent("saved.csv")
        HorosAlertPanel.told = []; HorosAlertPanel.answers = [1, 1, 1]
        NSSavePanel.files = [bad.appendingPathComponent("again.csv"), nil, saved]
        export.end(rows, in: bad)
        let reason = "The report of the export could not be written: "
        precondition(HorosAlertPanel.told.isEmpty && HorosAlertPanel.failed.count == 3 && HorosAlertPanel.failed.allSatisfy { $0.hasPrefix(counts + "\n\n" + reason) && !$0.hasSuffix(reason) },
                     "\(HorosAlertPanel.failed)")
        let written = try Data(contentsOf: saved)
        precondition(written == StudyMetadataCSV.data(forCSV: IdentifierListExport.report(rows: rows)))
        // Given up.
        HorosAlertPanel.failed = []; HorosAlertPanel.answers = [0]
        export.end(rows, in: bad)
        let left = try files.contentsOfDirectory(atPath: bad.path)
        precondition(HorosAlertPanel.failed.count == 1 && left.isEmpty)
        print("PASS: the end of an export is told, and a report that could not be written is saved elsewhere")
    }
}
'''


def member(start):
    begin = browser.index(start)
    return browser[begin:browser.index('\n    }\n', begin) + 7]


with tempfile.TemporaryDirectory(prefix='horos-batch-export-end-') as tmp:
    p = Path(tmp)
    members = ''.join([browser[browser.index('    private typealias Run = '):].split('\n', 1)[0] + '\n',
                       member('    private func tell(of run: Run, dryRun: Bool) {'), member('    private static func write(report: ')])
    (p / 'end.swift').write_text(tells.replace('MEMBERS', members), encoding='utf-8')
    build = subprocess.run(['swiftc', '-parse-as-library', '-swift-version', '6',
                            *(str(root / 'Modules/IsiXDatabase/Sources' / name) for name in
                              ('IdentifierListExport.swift', 'IdentifierListFiles.swift', 'StudyMetadataCSV.swift')),
                            str(p / 'end.swift'), '-o', str(p / 'end')], capture_output=True, text=True)
    if build.returncode:
        failures.append('what the command says at the end did not compile: ' + build.stderr.strip()[-2000:])
    else:
        (p / 'out').mkdir()
        end = subprocess.run([str(p / 'end'), str(p / 'out')], capture_output=True, text=True)
        print((end.stdout + end.stderr).strip()[-2000:])
        if end.returncode:
            failures.append('the end of an export is not told as it was')

for failure in failures[reported:]:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: identifiers resolve one by one, and the report can be checked against the files')
