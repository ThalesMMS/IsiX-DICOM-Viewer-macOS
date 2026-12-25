#!/usr/bin/env python3
"""A file the import refuses has to be named where someone can see it.

Both refusal paths used to reach the log only: the scan's own check, which drops
a file before it ever becomes an instance, and the one inside addFilesAtPaths:.
A study then arrived with images missing, or nothing arrived at all, and the
window said nothing - which is what "rejected with no visible error" means to
the person who sent the files.

And the line was cleared by each batch of files indexed: by that of the very scan
that had refused one of them, and by the next batch of the same copy.
"""
from pathlib import Path
import subprocess, sys, tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources  # noqa: E402
database = sources.class_text('DicomDatabase')  # DicomDatabase is Swift
header = (root / 'Horos/Sources/DicomDatabase.h').read_bytes().decode('latin1')
# The window's description is built by -outlineViewRefresh, in Swift.
# The database description is written where the list is built (StudyListContent.swift).
browser = (root / 'Horos/Sources/StudyListContent.swift').read_text()
failures = []

if 'lastImportRefusalSummary' not in header:
    failures.append('the database no longer publishes what the last import refused')
if 'addImportRefusalSummary(refusals.summary)' not in database:
    failures.append('the refusals of addFilesAtPaths: no longer reach the window')
if 'is not a DICOM file this database can index", comment: ""), lastPathComponent))' not in database:
    failures.append("the scan's own refusal no longer reaches the window")
if 'if let summary = database?.lastImportRefusalSummary, !summary.isEmpty' not in browser:
    failures.append('the window no longer shows what the last import refused')
if 'LAST IMPORT: ' not in browser:
    failures.append('the line that names the refusal is gone')
# Neither an idle scan, nor the batch that follows, nor the indexing of the very
# scan that refused a file may wipe a refusal the person has not read yet: only the
# start of an import does, in ImportFeedbackLog, whose rule the module's tests cover.
indexer = (root / 'Horos/Sources/DicomFileIndexer.swift').read_text()
if 'setLastImportRefusalSummary(nil)' in indexer or 'setRefusalSummary(' in indexer:
    failures.append('the indexing of a batch clears what the import refused before it')
admission = (root / 'Horos/Sources/IncomingAdmission.swift').read_text()
taking = admission[admission.index('private func takeIncomingFile('):]
if admission.count('importFeedbackLog.importBegins(pass)') != 1 or 'importFeedbackLog.importBegins(pass)' not in taking:
    failures.append('a scan begins an import before it takes a file, or never does')
if 'importFeedbackLog.importEnds(pass)' not in admission:
    failures.append('the import of a scan never ends')
job = (root / 'Horos/Sources/MediaImportJob.swift').read_text()
copying = job[job.index('private func importing() -> MediaImportOutcome'):]
if not -1 < copying.find('importFeedbackLog.importBegins(pass)') < copying.find('while i < filesInput.count'):
    failures.append('a copy of several batches is not one import')
if job.count('.alertMessage(') != 1 or '$0.refusedSources += refusals.damagedFiles' not in job:
    failures.append('the alert of an incomplete import does not name what the indexing refused')
# And the description has to keep carrying the other two states.
for expected in ('IMPORT PAUSED', 'Local Database'):
    if expected not in browser:
        failures.append(f'the database description lost {expected!r}')

source = r'''
import Foundation
// The sentence the window shows comes from this type; it has to name files.
let refusals = ImportRefusals(considered: 3)
refusals.refuse("/tmp/one.dcm", reason: "is DICOM the parser could not read")
refusals.refuse("/tmp/two.dcm", reason: "is empty")
let summary = refusals.summary
precondition(summary.contains("2 of 3"), summary)
precondition(summary.contains("one.dcm") && summary.contains("two.dcm"), summary)
precondition(summary.contains("is empty"), summary)
// A folder of a thousand refusals must not print a thousand names.
let many = ImportRefusals(considered: 1000)
for index in 0..<1000 { many.refuse("/tmp/\(index).dcm", reason: "is empty") }
let long = many.summary
precondition(long.count < 600, "\(long.count) characters")
precondition(long.contains("and 992 more"), long)
precondition(ImportRefusals(considered: 5).summary.isEmpty)

// A disc copied under numbers: the damaged image is named as the person knows it,
// its index is no refusal, and its leaflets are not damaged files.
let folder = NSTemporaryDirectory() + "isix-refusals-\(getpid())"
try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(atPath: folder) }
func write(_ name: String, _ content: Data) -> String {
    let path = folder + "/" + name
    try! content.write(to: URL(fileURLWithPath: path))
    return path
}
let dicom = Data(count: 128) + Data("DICM".utf8)
let index = write("1.dcm", dicom + Data("..UI..1.2.840.10008.1.3.10\0".utf8)), leaflet = write("2.txt", Data("Read me".utf8))
let readme = write("3.dcm", Data("Read me".utf8)), cut = write("4.dcm", dicom + Data("cut".utf8)), blank = write("5.dcm", Data())
let disc = ImportRefusals(considered: 6, sources: [index: "/cd/DICOMDIR", leaflet: "/cd/LEIAME.TXT", readme: "/cd/LEIAME",
                                                   cut: "/cd/IMAGES/IM7", blank: "/cd/IMAGES/IM8.dcm"])
for path in [index, leaflet, readme] { disc.refuse(path) }
precondition(disc.damagedFiles.isEmpty, "\(disc.damagedFiles)")
precondition(disc.count == 2 && !disc.summary.contains("DICOMDIR"), disc.summary)
disc.refuse(cut)
disc.refuse(blank)
disc.refuse(unreadable: leaflet, reason: "cannot be read")
precondition(disc.damagedFiles == ["/cd/IMAGES/IM7", "/cd/IMAGES/IM8.dcm", "/cd/LEIAME.TXT"], "\(disc.damagedFiles)")
precondition(disc.summary.contains("could not be indexed: IM7 is DICOM the parser could not read, IM8.dcm is empty"), disc.summary)
let whole = ImportRefusals(considered: 6, sources: [:])
whole.include(disc)
precondition(whole.damagedFiles == disc.damagedFiles)
print("PASS: the sentence names the files and their reasons, stays short for a bad folder and tells a damaged image from a leaflet")
'''
with tempfile.TemporaryDirectory(prefix='horos-import-refusal-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(source)
    subprocess.run(['xcrun', 'swiftc', str(root / 'Horos/Sources/ImportRefusals.swift'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    done = subprocess.run([str(p / 'test')], capture_output=True, text=True)
    if done.returncode:
        failures.append('the refusal sentence: ' + (done.stderr.strip() or done.stdout.strip()))
    else:
        print(done.stdout.strip())

for failure in failures:
    print('FAIL: %s' % failure)
sys.exit(1 if failures else 0)
