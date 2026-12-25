#!/usr/bin/env python3
"""A path is not a cache key; the file's revision is.

Compiles `Horos/Sources/FileRevision.swift` with a driver that rewrites a file
every way the product and the outside world do — a rename over the path (new
inode), an in-place rewrite of the same size, a delete-and-recreate under the
same name (the database reuses numbers) — and checks that each yields a new
key, that the unchanged file keeps its key and still `matchesDisk`, that a
removed file no longer matches, and that the refusal names the cause. It also
times the check: one `stat` per lookup, well under a redraw budget.

The application also rewrites files it has open, to put into them a key image's
mark, a comment or a study's state. The driver runs the entities' writer,
`XMLController.annotateDicom` as the source has it, over a stand-in for the tag
editor that publishes a file as the editor does, and checks that what was
loaded before still matches: after one write, after a chain of two, and while a
write is published and not recorded yet. A file somebody else wrote before,
between or after them, a removed one, an edit of the metadata editor, a failed
write and a field that is no annotation are refused as before. A write that
files did not take is told once for all its files, with the reason. The source of the
three entity writers, of the slices and of the reconstruction windows is read
for the use of both.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
source = root / 'Horos/Sources/FileRevision.swift'
project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
failures = []
if project.count('FileRevision.swift in Sources') < 1:
    failures.append('FileRevision.swift is not in the Horos target')

sources = root / 'Horos/Sources'
for entity in ('DicomImage', 'DicomSeries', 'DicomStudy'):
    text = (sources / (entity + '.swift')).read_text()
    writer = text[text.index('func dcmodifyThread('):]
    writer = writer[:writer.index('\n    }\n')]
    if 'XMLController.annotateDicom(' not in writer or 'modifyDicom(' in writer:
        failures.append(entity + ' writes its annotations without recording the files it rewrites')
if 'annotateDicom(' in (sources / 'XMLController.swift').read_text():
    failures.append('the metadata editor records its edits as annotations: they can change geometry and rescale')
monitor = (sources / 'ProgressiveRetrieveState.swift').read_text()
monitor = monitor[monitor.index('final class ReconstructionSourceMonitor'):monitor.index('final class ProgressiveRetrieveState')]
if monitor.count('.matchesDisk()') != 2 or 'cacheKey' in monitor:
    failures.append('the reconstruction windows do not ask FileRevision.matchesDisk whether their files are the ones loaded')
if 'revision.matchesDisk()' not in (sources / 'DCMPix.swift').read_text():
    failures.append('a slice does not ask FileRevision.matchesDisk whether its file is the one loaded')

editing = (sources / 'XMLController+DICOMEditing.swift').read_text()
ANNOTATE = editing[editing.index('    private nonisolated static let annotationFields'):]
ANNOTATE = ANNOTATE[:ANNOTATE.index('\n    }\n') + len('\n    }\n')]

DRIVER = r'''
import Foundation
func expect(_ ok: Bool, _ reason: String) { if !ok { print("FAIL: " + reason); exit(1) } }
let directory = FileManager.default.temporaryDirectory.appendingPathComponent("file-revision-" + UUID().uuidString)
try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }
let path = directory.appendingPathComponent("17.dcm").path
try! Data(repeating: 0x11, count: 4096).write(to: URL(fileURLWithPath: path))

// 1. A revision describes a regular file; a directory or a missing path is refused.
expect(FileRevision(path: directory.path) == nil, "a directory is not a file revision")
expect(FileRevision(path: directory.appendingPathComponent("none.dcm").path) == nil, "a missing file has no revision")
expect(FileRevision(path: "") == nil, "an empty path has no revision")
let first = FileRevision(path: path)!
expect(first.size == 4096 && first.path == path, "size and path are recorded")
expect(first.cacheKey.hasPrefix(path + "|dev="), "the key starts with the path so two files never collide: \(first.cacheKey)")
expect(first.matchesDisk(), "an untouched file matches its own revision")
expect(FileRevision(path: path)! == first, "re-reading an untouched file yields an equal revision")
expect(FileRevision.cacheKey(forPath: path) == first.cacheKey, "the static key equals the instance key")
expect(FileRevision.refusalForReusingFile(loaded: first, current: FileRevision(path: path)) == nil, "no refusal while unchanged")

// 2. Rename over the path: the way an import publishes a file. New inode.
let staging = directory.appendingPathComponent("staging.dcm").path
try! Data(repeating: 0x22, count: 4096).write(to: URL(fileURLWithPath: staging))
_ = try! FileManager.default.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: staging))
let renamed = FileRevision(path: path)!
expect(renamed != first, "a rename over the path is a new revision")
expect(renamed.cacheKey != first.cacheKey, "a rename over the path is a new key")
expect(!first.matchesDisk(), "the old revision no longer matches the disk after a rename")
let renameRefusal = FileRevision.refusalForReusingFile(loaded: first, current: renamed)
expect(renameRefusal?.contains("replaced") == true || renameRefusal?.contains("rewritten") == true, "the refusal names the replacement: \(renameRefusal ?? "nil")")

// 3. In-place rewrite of the same size: an editor or a metadata tool. Same inode.
let handle = FileHandle(forWritingAtPath: path)!
handle.seek(toFileOffset: 0); handle.write(Data(repeating: 0x33, count: 4096)); try! handle.close()
let rewritten = FileRevision(path: path)!
expect(rewritten.inode == renamed.inode, "an in-place rewrite keeps the inode (the case a path key cannot see)")
expect(rewritten != renamed && rewritten.cacheKey != renamed.cacheKey, "an in-place same-size rewrite is a new revision")
expect(!renamed.matchesDisk(), "the pre-rewrite revision no longer matches")
expect(FileRevision.refusalForReusingFile(loaded: renamed, current: rewritten)?.contains("rewritten") == true, "the refusal names the rewrite")

// 4. Delete and recreate under the same name: the database reuses numbers.
try! FileManager.default.removeItem(atPath: path)
expect(!rewritten.matchesDisk(), "a removed file matches nothing")
expect(FileRevision.refusalForReusingFile(loaded: rewritten, current: FileRevision(path: path))?.contains("no longer there") == true, "the refusal says the file is gone")
try! Data(repeating: 0x44, count: 2048).write(to: URL(fileURLWithPath: path))
let reused = FileRevision(path: path)!
expect(reused.cacheKey != rewritten.cacheKey, "a reused path is a new key")
expect(FileRevision.refusalForReusingFile(loaded: rewritten, current: reused) != nil, "a reused path is refused")

// 5. Another path with identical contents is never the same key.
let other = directory.appendingPathComponent("18.dcm").path
try! Data(repeating: 0x44, count: 2048).write(to: URL(fileURLWithPath: other))
expect(FileRevision(path: other)!.cacheKey != reused.cacheKey, "two files with equal bytes have different keys")
expect(FileRevision.refusalForReusingFile(loaded: reused, current: FileRevision(path: other))?.contains("cannot stand for") == true, "another path is refused by name")
expect(FileRevision.refusalForReusingFile(loaded: nil, current: reused) != nil, "an unknown loaded revision is refused")

// 6. Cost: one stat per check. Report the number; fail only if absurd.
let started = Date()
var matched = 0
for _ in 0..<10_000 where reused.matchesDisk() { matched += 1 }
let microseconds = Date().timeIntervalSince(started) * 1_000_000 / 10_000
expect(matched == 10_000, "the file did not change during the timing loop")
expect(microseconds < 500, "a revision check costs \(microseconds) µs; that is not one stat")

// 7. The application's own annotations. The stand-in publishes a new file by a
// rename, or fails and leaves the file, as the tag editor does.
final class DICOMAttributeTag { let stringValue: String!; init(_ text: String) { stringValue = text } }
func publish(_ byte: UInt8) {
    let staged = directory.appendingPathComponent("staged-" + UUID().uuidString).path
    try! Data(repeating: byte, count: 4096).write(to: URL(fileURLWithPath: staged))
    expect(rename(staged, path) == 0, "the stand-in published")
}
enum XMLController {
    nonisolated(unsafe) static var editor: () -> Bool = { publish(0x55); return true }
    @discardableResult static func modifyDicom(_ tagAndValues: [Any]!, dicomFiles: [Any]!) -> Bool { editor() }
    static func refusals(writing tagAndValues: [Any]?, inDicomFiles files: [Any]) -> [String]? {
        expect(files.count == 1, "one file at a time")
        return editor() ? nil : ["Saved 0 edits", ((files[0] as! String) as NSString).lastPathComponent + ": (0032,4000): IR 87"]
    }
ANNOTATE_SOURCE
}
/// What the user and the log are told, one line for each notice.
nonisolated(unsafe) var told: [String] = []
enum AnnotationWriteNotice {
    static func tell(of fields: [String], refusedBy refused: Int, of files: Int, reasons: [String]) {
        told.append("\(fields) \(refused)/\(files) \(reasons)")
    }
}
func annotate(_ field: String = "0028,6022") {
    XMLController.annotateDicom([[DICOMAttributeTag(field), "0"]], dicomFiles: [path])
}
func fresh() -> FileRevision { publish(0x10); return FileRevision(path: path)! }

var loaded = fresh()
annotate()
expect(FileRevision(path: path)! != loaded, "an annotation is a new revision, so the caches read the file again")
expect(loaded.matchesDisk(), "a key image's mark leaves what was loaded current")
let second = FileRevision(path: path)!
XMLController.annotateDicom([[DICOMAttributeTag("0032,4000")]], dicomFiles: [path])
annotate("0020,4000"); annotate("4008,0212")
expect(loaded.matchesDisk() && second.matchesDisk(), "a chain of own writes connects every revision of it")

publish(0x66)
expect(!loaded.matchesDisk() && !second.matchesDisk(), "a file replaced after the chain is refused")
annotate()
expect(!loaded.matchesDisk() && !second.matchesDisk(), "an external write between two own ones breaks the chain")

loaded = fresh()
XMLController.modifyDicom([[DICOMAttributeTag("0028,0030"), "1"]], dicomFiles: [path])
expect(!loaded.matchesDisk(), "an edit of the metadata editor is refused")
annotate()
expect(!loaded.matchesDisk(), "and so it stays after an own write")

loaded = fresh()
annotate("0028,0030")
expect(!loaded.matchesDisk(), "a field that is no annotation is refused, whoever sends it")

loaded = fresh()
XMLController.editor = { false }
annotate()
expect(loaded.matchesDisk(), "a write that published nothing leaves the file as loaded")
expect(told == ["[\"0028,6022\"] 1/1 [\"(0032,4000): IR 87\"]"], "a mark the file did not take is told: \(told)")
let other19 = directory.appendingPathComponent("19.dcm").path
try! Data(repeating: 0x44, count: 64).write(to: URL(fileURLWithPath: other19))
told = []
XMLController.annotateDicom([[DICOMAttributeTag("0032,4000"), "猫"]],
                            dicomFiles: [path, other19, directory.appendingPathComponent("gone.dcm").path])
expect(told == ["[\"0032,4000\"] 2/3 [\"(0032,4000): IR 87\"]"], "a comment two files did not take is told once, a deleted file apart: \(told)")
told = []
XMLController.editor = { publish(0x77); return false }
annotate()
expect(!loaded.matchesDisk(), "a file replaced under a write that failed is refused")

loaded = fresh()
let published = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
XMLController.editor = { publish(0x55); published.signal(); usleep(300_000); return true }
Thread.detachNewThread { annotate(); ended.signal() }
published.wait()
expect(loaded.matchesDisk(), "a revision published and not recorded yet waits for its record")
ended.wait()

XMLController.editor = { publish(0x55); return true }
annotate()
try! FileManager.default.removeItem(atPath: path)
expect(!loaded.matchesDisk(), "a removed file is refused after own writes too")
expect(told.count == 1, "writes the files took are not told: \(told)")
print(String(format: "ok: file revisions distinguish rename, rewrite and reuse; check costs %.1f µs", microseconds))
'''

if not failures:
    with tempfile.TemporaryDirectory() as tmp:
        driver = Path(tmp) / 'main.swift'
        driver.write_text(DRIVER.replace('ANNOTATE_SOURCE', ANNOTATE))
        binary = Path(tmp) / 'driver'
        build = subprocess.run(['xcrun', 'swiftc', '-O', str(source), str(root / 'Modules/IsiXDICOMFile/Sources/AnnotationWriteFailures.swift'), str(driver), '-o', str(binary)],
                               capture_output=True, text=True)
        if build.returncode != 0:
            failures.append('driver did not compile:\n' + build.stderr[-3000:])
        else:
            run = subprocess.run([str(binary)], capture_output=True, text=True)
            if run.returncode != 0:
                failures.append((run.stdout + run.stderr).strip() or 'driver failed without output')
            else:
                print(run.stdout.strip())

if failures:
    for failure in failures:
        print('FAIL:', failure)
    raise SystemExit(1)
