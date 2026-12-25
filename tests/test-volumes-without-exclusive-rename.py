#!/usr/bin/env python3
"""New files are written on exFAT, and files are exchanged there and on Mac OS Extended.

exFAT and FAT refuse the exclusive rename and the exchange of two names, and
Mac OS Extended the exchange, with "Operation not supported", which left every
file under a new name unwritten after it had been made.

On disk images of the three file systems, made and attached for the test: a new
movie or PDF, crops, the points file of the ROIs, a copy into a database, a
.hdr/.img pair, the first report of a study and one that is a package, and the
change of a study's identity, saved and refused. Nothing that is there is
replaced, and no file in the making is left.

    python3 tests/test-volumes-without-exclusive-rename.py

Needs hdiutil to make and attach images; exit 2 where it cannot.
"""
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

from isix_modules import module_flags

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'

# What the application places by itself goes through the same rule.
failures = [f'{name} renames without a way for volumes that cannot do it in one step'
            for name in ('DICOMTrailingDataRepair.swift', 'DICOMImportRecovery.swift')
            if 'renamex_np' in (sources / name).read_text() or 'VolumeRename.system.withoutReplacing(' not in (sources / name).read_text()]
anonymizer = (sources / 'Adapters/DCMTK/IsiXDCMTKAnonymizer.mm').read_text()
if not re.search(r'renamex_np\(.*?RENAME_EXCL\).*?ENOTSUP.*?lstat\(.*?rename\(temporary', anonymizer, re.S):
    failures.append('IsiXDCMTKAnonymizer.mm writes no teaching copy where there is no exclusive rename')

program = r'''
import Foundation
import IsiXDatabase
import IsiXROI

let files = FileManager.default
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
func check(_ value: Bool, _ what: String) { if !value { print("FAIL:", what); failed = true } }
func attempt(_ what: String, _ body: () throws -> Void) { do { try body() } catch { check(false, "\(what): \(error)") } }
func refused(_ what: String, _ body: () throws -> Void) { do { try body(); check(false, "\(what) replaced what was there") } catch {} }
func text(_ url: URL) -> String? { files.contents(atPath: url.path).map { String(decoding: $0, as: UTF8.self) } }
var failed = false

attempt("a new movie") { _ = try ExportPublication.writeFile(at: file("movie.mov")) { try Data("new".utf8).write(to: $0); return true } }
check(text(file("movie.mov")) == "new", "the new movie")
refused("a name taken while writing") {
    _ = try ExportPublication.writeFile(at: file("taken.pdf")) { try Data("mine".utf8).write(to: $0); try Data("theirs".utf8).write(to: file("taken.pdf")); return true }
}
check(text(file("taken.pdf")) == "theirs", "the file that took the name")

var crops = CropExportResult(total: 2, destination: folder)
for _ in 0..<2 { crops.write { try Data("crop".utf8).write(to: $0) } }
check(crops.state == .complete && crops.outputs.map(\.lastPathComponent) == ["cropped-0000.dcm", "cropped-0001.dcm"], "the crops: \(crops.reasons)")

attempt("the points") { try ROICSVExport.createPointsFile(Data("x".utf8), at: file("points.csv")) }
refused("the points") { try ROICSVExport.createPointsFile(Data("y".utf8), at: file("points.csv")) }
check(text(file("points.csv")) == "x", "the points file")

try Data("image".utf8).write(to: file("source.dcm"))
attempt("a copy into the database") { try DatabaseFileCopy.copy(file("source.dcm").path, to: file("1.dcm").path, readOnly: false) }
refused("a copy into the database") { try DatabaseFileCopy.copy(file("points.csv").path, to: file("1.dcm").path, readOnly: false) }
check(text(file("1.dcm")) == "image", "the copied image")
try Data("header".utf8).write(to: file("scan.hdr"))
try Data("voxels".utf8).write(to: file("scan.img"))
attempt("a header and its image") {
    try DatabaseFileCopy.movePair(header: file("scan.hdr").path, image: file("scan.img").path, to: file("2.hdr").path, beside: file("2.img").path)
}
check(text(file("2.hdr")) == "header" && text(file("2.img")) == "voxels" && text(file("scan.img")) == nil, "the header and its image")

let template = URL(fileURLWithPath: CommandLine.arguments[2])
func report(_ name: String, from source: URL) {
    var error: NSError?
    check(HorosCreateReportFromTemplate(source.path, file(name).path, { _, _ in true }, &error), "the report \(name): \(String(describing: error))")
}
report("report.rtf", from: template.appendingPathComponent("flat.rtf"))
report("report.pages", from: template.appendingPathComponent("one.pages"))
report("report.pages", from: template.appendingPathComponent("two.pages"))
check(text(file("report.rtf")) == "flat" && text(file("report.pages/text")) == "two", "the reports")

let study = ["a.dcm", "b.dcm"].map { file($0).path }
for saves in [false, true] {
    for path in study { try Data("before".utf8).write(to: URL(fileURLWithPath: path)) }
    let done = StudyIdentityTransaction.run(groups: [study], edit: { _, copies in
        copies.allSatisfy { files.createFile(atPath: $0, contents: Data("after".utf8)) }
    }, commit: { study.allSatisfy { text(URL(fileURLWithPath: $0)) == "after" } && saves })
    check(done == saves && study.allSatisfy { text(URL(fileURLWithPath: $0)) == (saves ? "after" : "before") }, "the identity, \(saves ? "saved" : "refused")")
}

let left = try files.contentsOfDirectory(atPath: folder.path).filter { name in
    // Beside a file with extended attributes, exFAT and FAT have one for them.
    if name.hasPrefix("._"), !name.hasPrefix("._."), files.fileExists(atPath: file(String(name.dropFirst(2))).path) { return false }
    return name.hasPrefix(".") && ![".Trashes", ".fseventsd", ".Spotlight-V100", ".TemporaryItems", ".HFS+ Private Directory Data\r", ".journal", ".journal_info_block"].contains(name)
}
check(left.isEmpty, "left in the volume: \(left)")
exit(failed ? 1 : 0)
'''

IMAGES = (('ExFAT', 'exFAT'), ('MS-DOS FAT32', 'FAT32'), ('HFS+', 'Mac OS Extended'))

with tempfile.TemporaryDirectory(prefix='isix-volumes-') as name:
    work = Path(name)
    (work / 'main.swift').write_text(program)
    (work / 'bridge.h').write_text('#import <Foundation/Foundation.h>\n#import "%s"\n' % (sources / 'HorosReportFileReplacement.h'))
    (work / 'templates').mkdir()
    (work / 'templates/flat.rtf').write_text('flat')
    for package in ('one', 'two'):
        (work / f'templates/{package}.pages').mkdir()
        (work / f'templates/{package}.pages/text').write_text(package)
    flags = module_flags('IsiXDatabase', work / 'modules')
    flags += [flag for flag in module_flags('IsiXROI', work / 'modules') if flag not in flags]
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-import-objc-header', str(work / 'bridge.h'), *flags,
                    str(work / 'main.swift'), '-o', str(work / 'probe')], check=True)
    for system, title in IMAGES:
        image = work / f'{title}.dmg'
        made = subprocess.run(['hdiutil', 'create', '-size', '48m', '-fs', system, '-volname', 'ISIXTEST', '-layout', 'MBRSPUD', str(image)], capture_output=True, text=True)
        attached = made.returncode == 0 and subprocess.run(['hdiutil', 'attach', '-nobrowse', '-plist', str(image)], capture_output=True)
        if not attached or attached.returncode:
            print('skipped: hdiutil made or attached no %s image: %s' % (title, (made.stderr or (attached and attached.stderr.decode())).strip()), file=sys.stderr)
            raise SystemExit(2)
        device, mount = next((entity['dev-entry'], entity['mount-point'])
                             for entity in plistlib.loads(attached.stdout)['system-entities'] if entity.get('mount-point'))
        try:
            ran = subprocess.run([str(work / 'probe'), mount, str(work / 'templates')], capture_output=True, text=True, timeout=120)
        finally:
            subprocess.run(['hdiutil', 'detach', '-force', device], capture_output=True)
        if ran.returncode:
            failures += [f'{title}: {line}' for line in (ran.stdout + ran.stderr).strip().splitlines()] or [f'{title}: ended with {ran.returncode}']

for failure in failures:
    print(failure if failure.startswith('FAIL') else 'FAIL: ' + failure)
if failures:
    sys.exit(1)
print('PASS: files are written under new names on %s, and exchanged there; nothing there is replaced and nothing is left behind' % ', '.join(title for _, title in IMAGES))
