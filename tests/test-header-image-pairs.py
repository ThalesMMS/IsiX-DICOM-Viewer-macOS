#!/usr/bin/env python3
"""An Analyze or two-file NIfTI volume goes into the database as a pair.

The header, `volume.hdr`, and its voxels, `volume.img`, have to stay side by side
under one name: `-[DicomFile getAnalyze]` and `-getNIfTI` open the image from the
header's path. The database stores what it imports under numbers of its own, and
it numbered the two files separately: through INCOMING or with "copy files", the
header became `123.hdr` beside no image and could not be read, and the image, not a
file the database indexes on its own, was refused - and deleted, with
DELETEFILELISTENER (the default) - in INCOMING. Analyze 7.5 headers carry no
NIfTI magic, so INCOMING refused and deleted them too.

`HorosHeaderImagePair` says which files are a pair; the import takes the image
along with its header, under the header's new name, and an unreadable header
leaves the database folder with its image.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []

# The scan is IncomingAdmission.swift, read with DicomDatabase, the disposal its
# extension, the copy MediaImportJob.swift.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources  # noqa: E402
import isix_modules  # noqa: E402
database = sources.class_text('DicomDatabase')


def block(text, start, end):
    begin = text.index(start)
    return text[begin:text.index(end, begin)]


incoming = block(database, 'func importFolder(showGUI: NSNumber!, listenerCompressionSettings', 'func importFilesFromIncomingDirThread()')
skip = incoming.index('HeaderImagePair.headerPath(forImage: srcPath)') if 'HeaderImagePair.headerPath(forImage: srcPath)' in incoming else -1
if skip < 0:
    failures.append('INCOMING takes an .img with its header beside it on its own')
elif skip > incoming.index('isDicomFile = DicomFile.isDICOMFile(srcPath'):
    failures.append('INCOMING decides about an .img of a pair only after reading it as a file of its own')
if 'pairedImage != nil ||' not in incoming:
    failures.append('INCOMING does not accept a header with its image beside it (an Analyze header has no NIfTI magic)')
link = (root / 'Horos/Sources/IncomingLinkEntry.swift').read_text()
if not 0 <= incoming.find('IncomingLinkEntry.takeIn(') < skip or 'bringPartner(' not in link:
    failures.append('the partner of an alias is not brought in before admission')
if 'try DatabaseFileCopy.movePair(header: srcPath, image: pairedImage, to: dstPath,' not in incoming:
    failures.append('INCOMING does not require both files before indexing a header')

copying = block((root / 'Horos/Sources/MediaImportJob.swift').read_text(encoding='utf-8'), 'private func importing() -> MediaImportOutcome', 'lane.deliver(')
if 'if let imageHeader = HeaderImagePair.headerPath(forImage: srcPath), inputHeaders.contains((imageHeader as NSString).lowercased) {\n' not in copying:
    failures.append('the copy import copies an .img whose header it is also importing on its own')
if 'HeaderImagePair.imagePath(besideStoredHeader: dstPath ?? "")' not in copying:
    failures.append('the copy import does not copy the image beside the copied header')

unreadable = block(database, 'func disposeOfUnreadable(', '\n    }\n')
if 'HeaderImagePair.imagePath(forHeader: unreadable)' not in unreadable:
    failures.append('an unreadable header leaves its image behind in the database folder')

# A linked pair copied into the data folder, and one copied to another database.
linked = block((root / 'Horos/Sources/BrowserController+DatabaseImport.swift').read_text(encoding='utf-8'),
               'func copy(_ file: String, of image: DicomImage) throws', '\n    }\n')
other = block((root / 'Horos/Sources/SourceCopyJob.swift').read_text(encoding='utf-8'), 'private func copyToLocalDatabase()', 'private func reportFailures(')
for text, original, what in ((linked, 'file', 'Copy Linked Files to Database Folder'), (other, 'sourcePath', 'the copy to another local database')):
    if f'try DatabaseFileCopy.copyPair(header: {original}, image: HeaderImagePair.imagePath(forHeader: {original}), to: ' not in text \
            or 'HeaderImagePair.imagePath(besideStoredHeader:' not in text or 'HeaderImagePair.isHeader(' not in text:
        failures.append(what + ' takes the header without its image')

project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
if project.count('/* HeaderImagePair.swift in Sources */') != 2 or 'path = "HeaderImagePair.swift";' not in project:
    failures.append('HeaderImagePair.swift is not built into the app')

source = r'''
import Foundation
import IsiXDatabase

let manager = FileManager.default
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
func touch(_ name: String) -> String {
    let path = folder.appendingPathComponent(name).path
    precondition(manager.createFile(atPath: path, contents: Data([1])))
    return path
}

// A header with its image, and the image with its header.
let header = touch("volume.hdr"), image = touch("volume.img")
precondition(HeaderImagePair.imagePath(forHeader: header) == image)
precondition(HeaderImagePair.headerPath(forImage: image) == header)

// Upper-case names: the file that is there, whatever the case of the other one.
let upperHeader = touch("SCAN.HDR"), upperImage = touch("SCAN.IMG")
precondition(HeaderImagePair.imagePath(forHeader: upperHeader) != nil)
precondition(HeaderImagePair.headerPath(forImage: upperImage) != nil)

// Half a pair, other files and nothing at all.
let lonelyHeader = touch("lonely.hdr"), lonelyImage = touch("alone.img")
precondition(HeaderImagePair.imagePath(forHeader: lonelyHeader) == nil)
precondition(HeaderImagePair.headerPath(forImage: lonelyImage) == nil)
precondition(HeaderImagePair.imagePath(forHeader: image) == nil, "an image is not a header")
precondition(HeaderImagePair.headerPath(forImage: header) == nil, "a header is not an image")
let nifti = touch("brain.nii")
_ = touch("brain.img")
precondition(HeaderImagePair.imagePath(forHeader: nifti) == nil)
precondition(HeaderImagePair.imagePath(forHeader: nil) == nil)
precondition(HeaderImagePair.imagePath(forHeader: "") == nil)
precondition(HeaderImagePair.headerPath(forImage: nil) == nil)

// A directory named like the image is not one.
precondition((try? manager.createDirectory(atPath: folder.appendingPathComponent("folder.img").path,
                                           withIntermediateDirectories: false)) != nil)
precondition(HeaderImagePair.imagePath(forHeader: touch("folder.hdr")) == nil)

// Where the image of a stored header goes: the header's name, with the extension the readers open.
precondition(HeaderImagePair.imagePath(besideStoredHeader: "/db/10000/123.hdr") == "/db/10000/123.img")
precondition(HeaderImagePair.imagePath(besideStoredHeader: "/db/10000/124.HDR") == "/db/10000/124.img")

// What the index has as Analyze or NIfTI under a .hdr is a header, with its image there or not;
// DICOM, and what a plugin reads in one file, is not.
precondition(HeaderImagePair.isHeader(lonelyHeader, fileType: "ANALYZE") && HeaderImagePair.isHeader(upperHeader, fileType: "NIfTI"))
precondition(!HeaderImagePair.isHeader(header, fileType: "DICOM") && !HeaderImagePair.isHeader(header, fileType: nil))
precondition(!HeaderImagePair.isHeader(header, fileType: "IMAGE") && !HeaderImagePair.isHeader(nifti, fileType: "NIfTI"))

// The two copies: the pair under one name, or nothing at all when the image is missing.
let copy = folder.appendingPathComponent("7.hdr").path, copiedImage = HeaderImagePair.imagePath(besideStoredHeader: copy)
precondition((try? DatabaseFileCopy.copyPair(header: lonelyHeader, image: HeaderImagePair.imagePath(forHeader: lonelyHeader),
                                             to: copy, beside: copiedImage, readOnly: false)) == nil)
precondition(!manager.fileExists(atPath: copy) && !manager.fileExists(atPath: copiedImage))
try DatabaseFileCopy.copyPair(header: header, image: HeaderImagePair.imagePath(forHeader: header), to: copy, beside: copiedImage, readOnly: false)
precondition(HeaderImagePair.imagePath(forHeader: copy) == copiedImage)
precondition(manager.fileExists(atPath: header) && manager.fileExists(atPath: image))

let target = folder.appendingPathComponent("42.hdr").path
let targetImage = HeaderImagePair.imagePath(besideStoredHeader: target)
func transfer() -> Bool {
    do {
        try DatabaseFileCopy.movePair(header: header, image: image, to: target, beside: targetImage)
        return true
    } catch {
        return false
    }
}
try Data([77]).write(to: URL(fileURLWithPath: targetImage))
precondition(!transfer())
precondition(!manager.fileExists(atPath: target))
precondition(manager.contents(atPath: targetImage) == Data([77]))
precondition(manager.fileExists(atPath: header) && manager.fileExists(atPath: image))
try manager.removeItem(atPath: targetImage)
_ = touch("42.hdr")
precondition(!transfer())
precondition(!manager.fileExists(atPath: targetImage))
precondition(manager.fileExists(atPath: header) && manager.fileExists(atPath: image))
try manager.removeItem(atPath: target)
precondition(transfer())
precondition(!manager.fileExists(atPath: header) && !manager.fileExists(atPath: image))
precondition(manager.contents(atPath: targetImage) == Data([1]))
precondition(manager.contents(atPath: target) == Data([1]))
print("ok")
'''

with tempfile.TemporaryDirectory() as temporary:
    work = Path(temporary)
    (work / 'main.swift').write_text(source)
    binary = work / 'pairs'
    compiled = subprocess.run(['xcrun', 'swiftc', *isix_modules.module_flags('IsiXDatabase', work / 'modules'),
                               '-module-name', 'Pairs', str(root / 'Horos/Sources/HeaderImagePair.swift'),
                               str(work / 'main.swift'), '-o', str(binary)], capture_output=True, text=True)
    if compiled.returncode != 0:
        failures.append('HeaderImagePair.swift does not compile: ' + compiled.stderr[-800:])
    else:
        files = work / 'files'
        files.mkdir()
        run = subprocess.run([str(binary), str(files)], capture_output=True, text=True)
        if run.returncode != 0 or run.stdout.strip() != 'ok':
            failures.append('the pair helper answered wrongly: ' + (run.stderr or run.stdout)[-800:])

if failures:
    print('\n'.join(failures))
    sys.exit(1)
print('header/image pairs: INCOMING, the copies and unreadable files keep them together')
