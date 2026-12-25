#!/usr/bin/env python3
"""A file that cannot be indexed does not stay in the database folder.

The incoming import moves a file into the database folder first and indexes it
afterwards. When the indexing refuses it, it has to leave: deleted, or kept in
NOT READABLE, according to `DELETEFILELISTENER`. That was done only for a file
that opened and produced no dictionary:

    if (curFile)
    {
        curDict = [curFile dicomElements];
        ...
        else  // curDict == nil
        {
            if (dataDirPath && [newFile hasPrefix: dataDirPath]) { delete or move }
        }
    }

A file `-[DicomFile init:]` could not construct at all - a truncated one, say -
fell outside that `if (curFile)` and was left where it was. Measured on an import
of 1204 files with one truncated instance among them:

    (importFilesFromIncomingDir): 1201 file(s) taken from the incoming folder,
                                  1200 indexed, in 1.4 s
      DATABASE.noindex   1201 file(s)
      NOT READABLE       0 file(s)

1201 files for 1200 images, and nothing said. Both failures share one disposal
now, and it says which of the two happened:

    ---- import: 739.dcm could not be indexed; deleted (DELETEFILELISTENER)
      DATABASE.noindex   1200 file(s)

    ---- import: 739.dcm could not be indexed; kept in NOT READABLE
      DATABASE.noindex   1200 file(s)      NOT READABLE  3 file(s)
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import isix_modules

root = Path(__file__).resolve().parents[1]
failures = []
# DicomDatabase is Swift: -addFilesAtPaths:... and the file reader it calls
# are DicomFileIndexer.swift, and the disposal they share is a method of
# ImportDisposal.swift.
database = (root / 'Horos/Sources/DicomFileIndexer.swift').read_text()
cleanup = (root / 'Horos/Sources/ImportDisposal.swift').read_text()

start = database.find('func addFiles(atPaths paths: NSArray?, postNotifications: Bool, '
                      'dicomOnly: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool,')
if start < 0:
    failures.append('-addFilesAtPaths:... is gone')
else:
    region = re.sub(r'//[^\n]*', '', database[start:database.find('// MARK: - Add files described in dictionaries', start + 10)])
    call = ('disposeOfUnreadable(newFile, dataDirPath: dataDirPath, errorsDirPath: errorsDirPath, '
            'deleteFileListener: deleteFileListener)')

    if 'disposeOfUnreadable' not in region or 'func disposeOfUnreadable(' not in cleanup:
        failures.append('there is no single place that gets an unindexable file out of the '
                        'database folder')
    else:
        if region.count(call) != 2:
            failures.append('only one of the two ways indexing can refuse a file disposes of it: '
                            'a file that could not be opened at all, and one that opened and '
                            'produced no dictionary (%d of 2)'
                            % region.count(call))
        if region.count('if !rebuilding, let newFile { disposal.disposeOfUnreadable(') != 2:
            failures.append('rebuild can still dispose of a rejected or unreadable input')
        if 'indexer.rebuilding = preset == .rebuild' not in (root / 'Horos/Sources/DatabaseIngest.swift').read_text():
            failures.append('the rebuild preset no longer protects existing input')
        at = cleanup.find('func disposeOfUnreadable(')
        body = cleanup[at:cleanup.find('\n    }\n', at)]
        if 'DatabaseCopyRule.isManagedFile(unreadable, in: dataDirPath) else { return }' not in body:
            failures.append('a file outside the database folder would be deleted too')
        # The preference is read once per import and handed to the disposal,
        # which deletes or keeps as it says.
        if ('let deleteFileListener = preferences[DatabasePreferences.deletesListenerFiles]' not in region
                or 'if deleteFileListener {' not in body):
            failures.append('the preference that decides between deleting and keeping is not read')
        if 'availablePath(inDirectory: errorsDirPath, name: name)' not in body:
            failures.append('a second unreadable file of the same name is moved onto the first, '
                            'and the failed move then deletes it')
        for outcome in ('deleted (DELETEFILELISTENER)', 'kept in', 'could not be deleted',
                        'could not be kept'):
            if outcome not in body:
                failures.append('the disposal does not say what happened when it %r' % outcome)

    if 'Unreadable file' in region:
        failures.append('the old branch is still here beside the new one')

if 'func availablePath(inDirectory directory: String?, name: String) -> String? {' not in cleanup:
    failures.append('the helper that finds a free name is gone')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)

# Use the actual removal and quarantine operations with disposable originals.
driver = r'''
import Foundation

nonisolated(unsafe) var refused: [String] = []
struct DicomDatabase {
    func incomingDirPath() -> String? { nil }
    func errorsDirPath() -> String! { errors }
    func addImportRefusalSummary(_ summary: String!) { refused.append(summary) }
}
final class FullVolume: FileManager, @unchecked Sendable {
    var attempts = 0
    override func moveItem(atPath source: String, toPath destination: String) throws {
        attempts += 1
        throw POSIXError(.ENOSPC)
    }
}
enum ImportedFileNames { static func name(forPath path: String) -> String? { nil } }
enum DicomDatabaseObjC {
    static func arg(_ value: String?) -> String { value ?? "" }
    static func appending(_ root: String?, _ name: String) -> String? { (root as NSString?)?.appendingPathComponent(name) }
    static func fileExists(_ path: String?) -> Bool { FileManager.default.fileExists(atPath: path ?? "") }
}

let files = FileManager.default
let root = CommandLine.arguments[1]
let managed = root + "/DATABASE.noindex", backup = managed + "-backup", errors = root + "/errors"
for path in [managed + "/1000", backup + "/1000", errors] {
    try files.createDirectory(atPath: path, withIntermediateDirectories: true)
}
try files.createSymbolicLink(atPath: managed + "/link", withDestinationPath: backup)
let disposal = ImportDisposal(database: DicomDatabase())
// A photo that has the name of another one is not lost, also with the preference
// that deletes what is refused; one that is not the database's stays where it is.
for path in [managed + "/1000/other.jpg", backup + "/1000/other.jpg"] {
    try Data([1]).write(to: URL(fileURLWithPath: path))
    disposal.keepOtherContent(path, dataDirPath: managed, rebuilding: true)
    precondition(files.fileExists(atPath: path))
    disposal.keepOtherContent(path, dataDirPath: managed, rebuilding: false)
}
precondition(!files.fileExists(atPath: managed + "/1000/other.jpg") && files.fileExists(atPath: errors + "/other.jpg"))
precondition(files.fileExists(atPath: backup + "/1000/other.jpg") && refused.count == 4 && refused[0].hasPrefix("other.jpg was not imported"))

for name in ["study.nii", "scan.tiff", "report.pdf"] {
    let path = managed + "/1000/" + name
    try Data([7, 8, 9]).write(to: URL(fileURLWithPath: path))
    precondition(ImportDisposal.readFailure(path) == nil)
    // An unavailable errors directory must never turn a move into deletion.
    disposal.disposeOfUnreadable(path, dataDirPath: managed, errorsDirPath: errors + "/missing", deleteFileListener: false)
    precondition(files.fileExists(atPath: path))
    let full = FullVolume()
    disposal.disposeOfUnreadable(path, dataDirPath: managed, errorsDirPath: errors, deleteFileListener: false, manager: full)
    precondition(full.attempts == 1 && files.fileExists(atPath: path))
    try files.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
    precondition(ImportDisposal.readFailure(path) == CocoaError(.fileReadNoPermission).localizedDescription)
    disposal.removeUnreadableDescribedFile(path, dataDirPath: managed, errorsDirPath: errors, deleteFileListener: true)
    try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    precondition(data == Data([7, 8, 9]))
}
let original = backup + "/1000/2.dcm"
try Data([42]).write(to: URL(fileURLWithPath: original))
for delete in [false, true] {
    for described in [false, true] {
        let name = "input-\(delete)-\(described).dcm"
        let local = managed + "/1000/" + name
        try Data([1]).write(to: URL(fileURLWithPath: local))
        for path in [original, managed + "/link/1000/2.dcm", managed + "/../DATABASE.noindex-backup/1000/2.dcm", local] {
            if described {
                disposal.removeUnreadableDescribedFile(path, dataDirPath: managed, errorsDirPath: errors, deleteFileListener: delete)
            } else {
                disposal.disposeOfUnreadable(path, dataDirPath: managed, errorsDirPath: errors, deleteFileListener: delete)
            }
        }
        let contents = try Data(contentsOf: URL(fileURLWithPath: original))
        precondition(contents == Data([42]) && !files.fileExists(atPath: local))
        precondition(files.fileExists(atPath: errors + "/" + name) == !delete)
    }
}
'''
with tempfile.TemporaryDirectory(prefix='isix-disposal-') as scratch:
    work = Path(scratch)
    (work / 'main.swift').write_text(driver)
    subprocess.run(['xcrun', 'swiftc', *isix_modules.module_flags('IsiXDatabase', work / 'modules'),
                    root / 'Horos/Sources/ImportDisposal.swift', root / 'Horos/Sources/HeaderImagePair.swift',
                    work / 'main.swift', '-o', work / 'check'], check=True)
    subprocess.run([work / 'check', work], check=True)
print('ok: rejected input is preserved on rebuild, a read failure or a failed quarantine move')
