#!/usr/bin/env python3
"""A file that is not DICOM keeps the name it arrived with, long enough to be read.

A raster file has no identity but its name: `-[DicomFile getImageFile]` makes the
study, the series and the instance out of it, and a trailing number is what turns
`scan001.jpg`, `scan002.jpg`, ... into one series. The database copies the file
into its own numbered layout first - `2173.tif` - and the reader then saw that
number: stripping four digits from `2173` leaves nothing, so every raster file
came out with the same empty stem and they all fell into a single series, which
also took one of their extensions as its modality.

The database now leaves the original name where the reader can take it.

Only the scan of the incoming folder did. A photo dropped on the database, or
opened, and copied there was still known by its number, and the photos of two
patients were one study. The copy of MediaImportJob is compiled as written and run
over files made here: what is written in each copy identifies it, also once it is
copied to another database.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []

# DicomDatabase is Swift (DicomDatabase.swift and its DicomDatabase+*.swift
# extensions); the assertions read its Swift spelling.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402
import sources as dicom_database_sources  # noqa: E402
database = dicom_database_sources.class_text('DicomDatabase')
if ('ImportedFileOrigin(incomingFile: srcPath, in: ingest.incomingFolderPath(of: database)' not in database
        or 'ImportedFileNames.remember(origin, forPath: dstPath)' not in database):
    failures.append('the name a non-DICOM file arrived with is not kept')
if 'if isDicomFile == false {\n' not in database:
    failures.append('the name is kept for DICOM files too, which do not need it')

legacy_reader = root / 'Horos/Sources/DicomFile.mm'
if legacy_reader.exists():
    reader = legacy_reader.read_bytes().decode('latin1')
    block = reader[reader.index('-(short) getImageFile'):]
    block = block[:block.index('fileType = [@"IMAGE" retain];')]
    asked, fallback, stored = ('HorosImportedFileNames nameForPath: filePath', 'importedName = [filePath lastPathComponent];',
                               '[filePath lastPathComponent]')
    taken = ('studyID = [[NSString alloc] initWithString:importedName]', 'self.serieID = importedName',
             'name = [[NSString alloc] initWithString:importedName]',
             'study = [[NSString alloc] initWithString:importedName]')
else:
    # The image reader is Swift (DicomFile+NonDICOMReaders.swift); the identifiers
    # of a name are IsiXDICOMFile's (ImportFormats.identifiers), which the module's
    # tests and the equivalence test cover.
    reader = (root / 'Horos/Sources/DicomFile+NonDICOMReaders.swift').read_text()
    block = reader[reader.index('    func readImageFile() -> Bool {'):]
    block = block[:block.index('if ImportFormats.movieExtensions.contains(fileExtension)')]
    asked, fallback, stored = 'let file = NamedFile(path), importedName = file.name', '', 'lastPathComponent'
    taken = ('fullName: importedName, folderKey: file.folderKey)', 'ImportFormats.identifiers(ofName: file.stem as NSString',
             'study: importedName', 'name: importedName')
if asked not in block:
    failures.append('the reader does not ask for the name the file arrived with')
if stored in block.replace(fallback, ''):
    failures.append('the identity is still made out of the stored name somewhere')
    # The movies and the microscopes' formats are identified by their names too.
    if reader.count('NamedFile(path)') != 6 or reader.count('.lastPathComponent') != 4:
        failures.append('a reader of a file known by its name takes the stored number')
for what in taken:
    if what not in block:
        failures.append('%s is not taken from the name it arrived with' % what.split(' =')[0])

def member(source, signature):
    start = source.index(signature)
    depth = 0
    for index in range(source.index('{', start), len(source)):
        depth += {'{': 1, '}': -1}.get(source[index], 0)
        if depth == 0:
            return source[start:index + 1]
    raise ValueError(signature)


job = (root / 'Horos/Sources/MediaImportJob.swift').read_text(encoding='utf-8')

source = r'''
import Foundation
import IsiXDatabase
import IsiXDICOMFile

let folder = CommandLine.arguments[1]
func file(_ name: String) -> String {
    let path = folder + "/" + name
    try! Data(name.utf8).write(to: URL(fileURLWithPath: path))
    return path
}

// Left for the reader, once, and written in the file for the readers after it.
ImportedFileNames.forgetAll()
let stored = file("2173.jpg"), origin = ImportedFileOrigin(path: "/exam/scan001.jpg", importedBy: "today")
ImportedFileNames.remember(origin, forPath: stored)
precondition(ImportedFileNames.count == 1)
precondition(ImportedFileNames.origin(forPath: stored) == origin)
precondition(ImportedFileNames.count == 0, "it was kept")
precondition(ImportedFileNames.name(forPath: stored) == "scan001.jpg", "a rebuild reads the number")
precondition(ImportedFileOrigin.written(at: stored) == origin)

// A file read where it is belongs to somebody else: nothing is written in it.
let linked = file("holiday.jpg")
ImportedFileNames.rememberInPlace(linked)
precondition(ImportedFileNames.origin(forPath: linked) == ImportedFileOrigin(inPlace: linked))
precondition(ImportedFileOrigin.written(at: linked) == nil && ImportedFileNames.origin(forPath: linked) == nil)

// Nothing to remember, and nothing to answer.
ImportedFileNames.rememberInPlace("")
precondition(ImportedFileNames.count == 0)
precondition(ImportedFileNames.name(forPath: nil) == nil)
precondition(ImportedFileNames.name(forPath: "/never/asked") == nil)

// The selector plug-ins were built with, which has the name and no folder.
ImportedFileNames.remember("scan001.jpg", forPath: "/db/3.jpg")
ImportedFileNames.remember("scan002.jpg", forPath: "/db/4.jpg")
for (name, path) in [(nil, "/db/5.jpg"), ("", "/db/5.jpg"), ("a.jpg", nil), ("a.jpg", "")] as [(String?, String?)] { ImportedFileNames.remember(name, forPath: path) }
precondition(ImportedFileNames.count == 2)
let given = ImportedFileNames.origin(forPath: "/db/3.jpg")!, next = ImportedFileNames.origin(forPath: "/db/4.jpg")!
precondition(given.name == "scan001.jpg" && next.name == "scan002.jpg" && given.folderKey == next.folderKey)

// The same path twice keeps the last origin and stays one entry.
ImportedFileNames.remember(origin, forPath: "/db/2.jpg")
ImportedFileNames.remember(ImportedFileOrigin(path: "/exam/second.jpg", importedBy: "today"), forPath: "/db/2.jpg")
precondition(ImportedFileNames.count == 1)
precondition(ImportedFileNames.name(forPath: "/db/2.jpg") == "second.jpg")

// An entry nobody takes is dropped once the table is well past a batch, and the
// newest are the ones kept.
ImportedFileNames.forgetAll()
for index in 0..<20_100 { ImportedFileNames.rememberInPlace("/db/f\(index).jpg") }
precondition(ImportedFileNames.count == 20_000, "\(ImportedFileNames.count)")
precondition(ImportedFileNames.name(forPath: "/db/f0.jpg") == nil, "the oldest was kept")
precondition(ImportedFileNames.name(forPath: "/db/f20099.jpg") == "f20099.jpg")
ImportedFileNames.forgetAll()
precondition(ImportedFileNames.count == 0)

// The copies of an import of files, as MediaImportJob makes them, each under the
// next number of the data folder; `paths` come in one drop.
enum DicomFile { static func isDICOMFile(_ path: String) -> Bool { false } }
nonisolated(unsafe) var number = 12_345
func copies(_ paths: [String]) -> [String] {
    let pass = UUID(), copySucceeded = true
    var copiedFiles: [String] = [], sourceOfCopy: [String: String] = [:]
    for srcPath in paths {
        let fileExtension = (srcPath as NSString).pathExtension
        number += 1
        var dstPath: String? = folder + "/\(number)." + fileExtension
        try! FileManager.default.copyItem(atPath: srcPath, toPath: dstPath!)
@COPY@
        _ = dstPath
    }
    precondition(sourceOfCopy.count == paths.count)
    return copiedFiles
}
// As the image reader makes them.
func identifiers(_ path: String) -> ImportFormats.NameIdentifiers {
    let origin = ImportedFileNames.origin(forPath: path)!
    return ImportFormats.identifiers(ofName: (origin.name as NSString).deletingPathExtension as NSString, fullName: origin.name, folderKey: origin.folderKey)
}
let photo = copies([file("foto-paciente-A.png")])[0], exam = copies([file("exame-paciente-B.jpg")])[0]
let one = identifiers(photo), other = identifiers(exam)
precondition(one.studyID != other.studyID && one.seriesID != other.seriesID && one.sopUID != other.sopUID)
precondition(ImportedFileNames.name(forPath: photo) == "foto-paciente-A.png" && ImportedFileNames.name(forPath: exam) == "exame-paciente-B.jpg")
let sequence = copies((1...3).map { file("scan00\($0).jpg") })
let numbered = sequence.map(identifiers)
precondition(Set(numbered.map(\.seriesID)).count == 1 && Set(numbered.map(\.studyID)).count == 1 && Set(numbered.map(\.sopUID)).count == 3)
precondition(numbered.map(\.imageID) == ["001", "002", "003"])
precondition(identifiers(copies([folder + "/scan001.jpg"])[0]).studyID != numbered[0].studyID, "another day's files of the same names")

// Another database, whose numbers are its own, and an index built again there.
ImportedFileNames.forgetAll()
for (index, path) in sequence.enumerated() {
    let copy = folder + "/other-\(index).jpg"
    try DatabaseFileCopy.copy(path, to: copy, readOnly: false)
    precondition(identifiers(copy) == numbered[index] && identifiers(copy) == numbered[index])
}

print("PASS: the origin is kept once, taken once, written in the file, and a table nobody drains does not grow without end")
'''
with tempfile.TemporaryDirectory(prefix='horos-imported-names-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(source.replace('@COPY@', member(job, 'if copySucceeded, var copied = dstPath {')))
    (p / 'files').mkdir()
    subprocess.run(['xcrun', 'swiftc', *isix_modules.module_flags('IsiXDatabase', p / 'modules'), *isix_modules.module_flags('IsiXDICOMFile', p / 'modules'),
                    str(root / 'Horos/Sources/ImportedFileNames.swift'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    subprocess.run([str(p / 'test'), str(p / 'files')], check=True)

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: the database keeps the arrival name for a file that is not DICOM, and the reader '
      'makes the identity out of it')
