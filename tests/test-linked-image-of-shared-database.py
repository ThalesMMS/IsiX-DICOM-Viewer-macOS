#!/usr/bin/env python3
"""The file of an exam that the computer sharing its database only links to is found here.

An exam imported there with its files left where they were has paths of that
computer in the index. In another computer such an image opened, since the
viewer asks the server for the file, but the commands that take the path of the
image (send, export, print) had the server's, which is no file here.

The real methods of DicomImage.swift that answer the path are compiled here
over doubles of the databases, whose shared one keeps its copies in a folder and
counts what it is asked for. It is checked that:

- of a linked image of a shared database the path to use is that of the copy
  here, fetched when a file is asked for and only named when it is not, and what
  lies at the server's path is not taken for it once the copy is here;
- a file added from this computer stays where it is until the server has it, and
  what goes to the server is that file, also when an older copy of the image is
  here and its path was answered before;
- the images in the folder of the databases, the linked ones of a local one, and
  those of no database answer the paths they did.

No app and no DICOM file are needed.
"""
from pathlib import Path
import importlib.util
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', root / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def member(source, signature):
    """A declaration of Swift, from `signature` through its closing brace."""
    at = source.index(signature)
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index]


PROGRAM = r'''
import Foundation

func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ place: String) {}
enum HorosObjCException {
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}
enum BrowserController { static func defaultFolderSizeForDB() -> Int { 10000 } }

class DicomDatabase {
    let folder: String
    var dataBaseDirPath: String! { folder }
    init(_ folder: String) { self.folder = folder }
    func isLocal() -> Bool { true }
}
final class RemoteDicomDatabase: DicomDatabase {
    var fetched: [String] = []
    /// The copy here, whether or not it was fetched.
    func localPath(for image: DicomImage?) -> String? { folder + "/TEMP/" + (image?.uid ?? "") + ".dcm" }
    func cacheData(for image: DicomImage?, maxFiles: Int) -> String? {
        let copy = localPath(for: image)!
        if FileManager.default.fileExists(atPath: copy) { return copy }
        fetched.append(image?.path() ?? "nil")
        write("of the server", copy)
        return copy
    }
    override func isLocal() -> Bool { false }
}
/// The database of an image, whose context it stands for here.
func database(of context: AnyObject?) -> DicomDatabase? { context as? DicomDatabase }

@HELPERS@

final class DicomImage: NSObject {
    let uid: String, stored: String, linked: Bool
    var managedObjectContext: AnyObject?
    var completePathCache: String?
    init(_ uid: String, _ stored: String, linked: Bool, in database: DicomDatabase?) {
        (self.uid, self.stored, self.linked, managedObjectContext) = (uid, stored, linked, database)
    }
    func path() -> String! { stored }
    func inDatabaseFolder() -> NSNumber! { NSNumber(value: !linked) }

    @METHODS@
}

func write(_ text: String, _ path: String) {
    try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try! text.write(toFile: path, atomically: true, encoding: .utf8)
}
var failures = 0
func check(_ answered: String?, _ expected: String?, _ what: String) {
    if answered != expected { print("FAIL: \(what): \(answered ?? "nil"), not \(expected ?? "nil")"); failures += 1 }
}

let work = CommandLine.arguments[1]
let shared = RemoteDicomDatabase(work + "/shared"), local = DicomDatabase(work + "/local")
let elsewhere = "/Volumes/A disk of the server/1.dcm"

// Linked there, and not here.
let linked = DicomImage("linked", elsewhere, linked: true, in: shared)
let copy = shared.localPath(for: linked)
check(linked.completePath(), copy, "the path of a linked image not fetched yet")
check("\(shared.fetched)", "[]", "naming the copy fetched it")
check(linked.completePathResolved(), copy, "the file of a linked image")
check(copy.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }, "of the server", "the file fetched")
check("\(shared.fetched)", "\([elsewhere])", "what the server was asked for")
check(linked.completePath(), copy, "the path of a linked image fetched before")
check(linked.completePathWithNoDownloadAndLocalOnly(), elsewhere, "the path of a linked image as the database has it")
check(DicomImage("linked", elsewhere, linked: true, in: shared).completePath(), copy, "the copy fetched by another row")

// The same path is another file here.
let same = work + "/same path/2.dcm"
write("of the server", shared.localPath(for: DicomImage("same", same, linked: true, in: shared))!)
write("another", same)
check(DicomImage("same", same, linked: true, in: shared).completePathResolved(), work + "/shared/TEMP/same.dcm", "the copy, over what has its path here")

// Added from here, and not at the server yet.
let source = work + "/desktop/3.dcm"
write("new", source)
let added = DicomImage("added", source, linked: true, in: shared)
check(added.completePath(), source, "the file added here")
check(added.completePathResolved(), source, "the file added here, asked for")
check(added.completePathOfAddedFile(), source, "what goes to the server")
check("\(shared.fetched.count)", "1", "a file that is here was asked of the server")
// The server had another file of the image, fetched before.
let edited = DicomImage("edited", source, linked: true, in: shared)
write("old", shared.localPath(for: edited)!)
_ = edited.completePath()
check(edited.completePathOfAddedFile(), source, "what goes to the server, over a copy of what it had")

// In the folder of the database that shares it.
let stored = DicomImage("stored", "7.dcm", linked: false, in: shared)
check(stored.completePath(), work + "/shared/TEMP/stored.dcm", "an image in the folder of the server")
check(stored.completePathResolved(), work + "/shared/TEMP/stored.dcm", "its file")
check(shared.fetched.last, "7.dcm", "what the server was asked for")
check(stored.completePathOfAddedFile(), work + "/shared/TEMP/stored.dcm", "its file, to the server")
let arrived = DicomImage("arrived", "8.dcm", linked: false, in: shared)
write("new", work + "/shared/DATABASE.noindex/10000/8.dcm")
check(arrived.completePath(), work + "/shared/DATABASE.noindex/10000/8.dcm", "a file made here, in the data folder")
check(arrived.completePathOfAddedFile(), work + "/shared/DATABASE.noindex/10000/8.dcm", "the same, to the server")

// Local.
for download in [false, true] {
    check(DicomImage("a", "9.dcm", linked: false, in: local).completePath(withDownload: download), work + "/local/DATABASE.noindex/10000/9.dcm", "an image of the folder of a local database")
    check(DicomImage("b", elsewhere, linked: true, in: local).completePath(withDownload: download), elsewhere, "a linked image of a local database, its disk out")
    check(DicomImage("c", source, linked: true, in: local).completePath(withDownload: download), source, "a linked image of a local database")
    check(DicomImage("d", elsewhere, linked: true, in: nil).completePath(withDownload: download), elsewhere, "a linked image of no database")
}
check(DicomImage("a", "9.dcm", linked: false, in: local).completePathWithNoDownloadAndLocalOnly(), work + "/local/DATABASE.noindex/10000/9.dcm", "the same, as the database has it")

if failures == 0 { print("ok") }
exit(failures == 0 ? 0 : 1)
'''


def main():
    image = (root / 'Horos/Sources/DicomImage.swift').read_text(encoding='utf-8')
    methods = [member(image, signature) for signature in (
        '@objc(completePathForLocalPath:directory:)', '@objc(completePathWithDownload:supportNonLocalDatabase:)', '@objc(completePathWithDownload:)',
        '@objc public func completePathResolved()', '@objc public func completePathWithNoDownloadAndLocalOnly()', '@objc public func completePath() -> String!',
        'func completePathOfAddedFile()')]
    helpers = [member(image, f'fileprivate func {name}(') for name in ('dicomImageFirstCharacter', 'dicomImageAppendingPathComponent')]
    # The double of the context is the database itself.
    text = '\n\n'.join(methods).replace('DicomDatabase(for: self.managedObjectContext)', 'database(of: self.managedObjectContext)')
    remote = (root / 'Horos/Sources/RemoteDicomDatabase.swift').read_text(encoding='utf-8')
    added = member(remote, 'public override func addFilesDescribed(')
    if 'let found = image.completePathOfAddedFile()' not in added or 'image.completePath()' in added:
        print('FAIL: what is added to a shared database is sent from the path of its copy here')
        return 1

    with tempfile.TemporaryDirectory(prefix='horos-linked-shared-') as directory:
        work = Path(directory)
        (work / 'main.swift').write_text(PROGRAM.replace('@HELPERS@', '\n\n'.join(helpers)).replace('@METHODS@', text))
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-target', 'arm64-apple-macos15.0',
                                str(work / 'main.swift'), '-o', str(work / 'check')], capture_output=True, text=True, timeout=600)
        if built.returncode:
            print('FAIL: the paths do not compile with their doubles\n' + built.stderr[-4000:])
            return 1
        (work / 'files').mkdir()
        run = subprocess.run([str(work / 'check'), str((work / 'files').resolve())], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout + run.stderr).strip()[-4000:] or f'FAIL: the check exited with {run.returncode}')
            return 1
    print('PASS: a linked image of a shared database has the copy of its file here, and what is added from here goes to the server from where it is')
    return 0


if __name__ == '__main__':
    sys.exit(main())
