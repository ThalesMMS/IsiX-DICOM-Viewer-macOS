#!/usr/bin/env python3
"""The scan of the incoming folder, run as it is on disk: what became of every file
of an archive the user gave, and what it leaves for a later scan.

The offer to delete a ZIP file waits for ImportedArchiveTracker (IsiXDatabase),
which only knows what the import tells it. Here the scan of the incoming folder
(IncomingAdmission.swift), the links, the header and image pairs and the disposal
of what is not indexed run as they are, on disk, over a stand-in database,
indexer and file classification. The stand-in indexer refuses what the real one
does and says so to the tracker as it does; that the real one does say so is
checked in its source.

A file copied into the folder by hand, under its own name, is taken only once it
is whole, by any scan; one the application publishes there, by the next. A file
that cannot be read stays, is told of once, and is taken once it can be.

What a pass moved into the data folder is written down until it is indexed: a
process ended in between, here by a signal, leaves every file named there with
the options of the incoming folder, and no other pass leaves anything written.
"""
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

sources = root / 'Horos/Sources'
scan = (sources / 'IncomingAdmission.swift').read_text()
scan = scan[:scan.index('\nextension DatabaseIngest {')]

indexer = (sources / 'DicomFileIndexer.swift').read_text()
for wanted, why in (
        ('dicomFilesArray.count == read, let path = paths?.object(at: i) as? String {\n'
         '                            ImportedArchiveTracker.shared.refused([path])', 'a file the indexer cannot read or does not take'),
        ('if !index(into: added) { refuse(fields) }', 'a file whose rows could not be made'),
        ('refuse(fields)\n                        while studiesArray.count > before', 'a repaired file that could not be indexed'),
        ('added.rejectedReports += 1\n                    refuse(curDict)', 'a report that could not be read back')):
    if wanted not in indexer:
        raise SystemExit('FAIL: the indexer does not tell the archive of ' + why)

driver = r'''
import AppKit
import CoreData
import IsiXContracts
import IsiXDatabase
import IsiXPreferences

func fail(_ message: String) -> Never { FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8)); exit(1) }
func check(_ ok: Bool, _ message: String) { if !ok { fail(message) } }

// MARK: What the scan stands on

struct DicomDatabaseObjC {
    static func arg(_ object: Any?) -> CVarArg { (object as? NSObject) ?? "(null)" as NSString }
    static func appending(_ path: String?, _ component: String) -> String? { (path as NSString?)?.appendingPathComponent(component) }
    static func fileExists(_ path: String?) -> Bool { path.map { FileManager.default.fileExists(atPath: $0) } ?? false }
    static func isEqual(_ string: String?, _ other: String?) -> Bool { string != nil && string == other }
    static func localizedFileCount(_ count: Int) -> String { "\(count) files" }
    static func log(_ exception: NSException, stack: Bool, _ function: String) { fail("\(function) raised \(exception)") }
}

final class DicomDatabase {
    let root: String
    var stored = 0
    var refusals: [String] = []
    var freeSizeLimitReached = false
    var timeOfLastFreeSizeVerification: TimeInterval = 0
    let importFilesFromIncomingDirLock: NSRecursiveLock? = NSRecursiveLock(), processFilesLock: NSRecursiveLock? = NSRecursiveLock()
    var managedObjectContext: NSManagedObjectContext? { nil }
    var name: String? { "test" }
    init(root: String) {
        self.root = root
        for folder in ["INCOMING", "DATABASE", "NOT READABLE", "DECOMPRESSION"] {
            try! FileManager.default.createDirectory(atPath: root + "/" + folder, withIntermediateDirectories: true)
        }
    }
    var dataBaseDirPath: String? { root }
    func incomingDirPath() -> String! { root + "/INCOMING" }
    func dataDirPath() -> String! { root + "/DATABASE" }
    func errorsDirPath() -> String! { root + "/NOT READABLE" }
    func decompressionDirPath() -> String! { root + "/DECOMPRESSION" }
    func cleanForFreeSpace() {}
    let importFeedbackLog = ImportFeedbackLog()
    func addImportRefusalSummary(_ summary: String!) { refusals.append(summary); importFeedbackLog.addRefusals(summary) }
    func uniquePathForNewDataFile(withExtension ext: String?) -> String? {
        stored += 1
        return dataDirPath() + "/\(stored).\(ext ?? "")"
    }
}

/// The indexer: takes DICOM, or anything when `takesAnything`, and disposes of
/// the rest, telling the tracker as DicomFileIndexer does.
final class DatabaseIngest {
    var takesAnything = false
    /// Raised for the next pass, then forgotten: the pass indexes nothing.
    var failsNext = false
    var requested = 0, requestedLater = 0
    /// The next pass ends the process, as a reader that crashes.
    var diesNext = false
    func copiedFilesJournal(of database: DicomDatabase) -> CopiedFilesJournal? {
        CopiedFilesJournal(databaseFolder: database.root, dataFolder: database.dataDirPath())
    }
    func isPassRunning(over database: DicomDatabase) -> Bool { false }
    func requestImport(of database: DicomDatabase?) { requested += 1 }
    func requestImport(of database: DicomDatabase?, after seconds: TimeInterval) { requestedLater += 1 }
    func incomingFolderPath(of database: DicomDatabase?) -> String? { database?.incomingDirPath() }
    func indexReturningIDs(_ paths: [Any], preset: IngestPreset, in database: DicomDatabase,
                           refusals: ImportRefusals? = nil) -> (objectIDs: [Any]?, unindexed: [String]) {
        let paths = paths as! [String]
        if diesNext { kill(getpid(), SIGKILL) }
        if failsNext {
            failsNext = false
            return (nil, paths)
        }
        var added: [Any] = []
        for path in paths {
            if takesAnything || content(path).hasPrefix("DICOM") { added.append(path); continue }
            ImportDisposal(database: database).disposeOfUnreadable(path, dataDirPath: database.dataDirPath(), errorsDirPath: database.errorsDirPath(),
                                                                   deleteFileListener: true)
            ImportedArchiveTracker.shared.refused([path])
        }
        return (added, [])
    }
}

final class DatabaseFileConversion {
    var isConverting: Bool { false }
    var queued: [String] = []
    static func isWorthCompressing(_ path: String?) -> Bool { false }
    func convertScanned(_ paths: [String], mode: FileConversionMode) { queued += paths }
}

func content(_ path: String?) -> String {
    (path.flatMap { FileManager.default.contents(atPath: $0) }).map { String(decoding: $0.prefix(64), as: UTF8.self) } ?? ""
}

final class DICOMTriageFile {
    let path: String
    init(path: String) { self.path = path }
    var readFailed: Bool { !FileManager.default.isReadableFile(atPath: path) }
    var isDeflated: Bool { content(path).hasPrefix("DEFLATED") }
}

enum DicomFile {
    static func isDICOMFile(_ path: String?, compressed: UnsafeMutablePointer<ObjCBool>?, image: UnsafeMutablePointer<ObjCBool>?,
                            mayTranscode: UnsafeMutablePointer<ObjCBool>?, triage: DICOMTriageFile?) -> Bool {
        image?.pointee = true
        if content(path).hasPrefix("DICOM cancel") { Thread.current.cancel() }
        return content(path).hasPrefix("DICOM")
    }
    static func isNRRDFile(_ path: String) -> Bool { content(path).hasPrefix("NRRD") }
    static func isFVTiffFile(_ path: String) -> Bool { false }
    static func isTiffFile(_ path: String) -> Bool { content(path).hasPrefix("TIFF") }
    static func isNIfTIFile(_ path: String) -> Bool { false }
    static func isImageFile(_ path: String) -> Bool { content(path).hasPrefix("PDF") || content(path).hasPrefix("JPG") }
}

struct Assessment {
    var mayMergeIntoIncoming = true, appliesToFile = false
    var recordedError: String?
}
enum EnhancedImportTriage {
    static func assess(_ file: DICOMTriageFile) -> Assessment {
        content(file.path).hasPrefix("DICOM without pixels") ? Assessment(mayMergeIntoIncoming: false, recordedError: "no pixels") : Assessment()
    }
}
enum IVUSImportTriage { static func assess(_ file: DICOMTriageFile) -> Assessment { Assessment() } }

final class ListenerCompressionSuspension: Sendable {
    static let shared = ListenerCompressionSuspension()
    func value(in preferences: UserDefaults) -> Int { 0 }
}
final class ArchiveImportLedger {
    nonisolated(unsafe) static let shared = ArchiveImportLedger()
    static func isArchiveName(_ name: String) -> Bool { (name as NSString).pathExtension.lowercased() == "zip" }
    static func archiveComponent(ofRelativePath path: String) -> String? { nil }
    func recordIndexedEntry(inArchive archive: String) {}
    func recordQueuedEntry(inArchive archive: String) {}
    func recordNestedArchive(inArchive archive: String) {}
    func recordKeptEntry(inArchive archive: String) {}
    func recordDeletedEntry(inArchive archive: String) {}
    func verdictForArchive(_ archive: String, keptDirectoryName: String) -> String { "" }
}
final class ThreadsManager {
    static func `default`() -> ThreadsManager? { nil }
    func addThreadAndStart(_ thread: Thread) {}
}
enum PluginManager {
    static func preProcessPlugins() -> NSArray? { nil }
    static func startProtectForCrash(withFilter filter: Any) {}
    static func endProtectForCrash() {}
}
extension Thread {
    var status: String? { get { nil } set {} }
}
extension NSString {
    func byIterativelyResolvingSymlinkOrAlias() -> String? {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: self as String)) ?? (self as String)
    }
}

/// Folders before what they hold, as the application's enumerator.
final class N2DirectoryEnumerator {
    private let base: String
    private let inner: FileManager.DirectoryEnumerator?
    private var current = ""
    init(_ base: String) { self.base = base; inner = FileManager.default.enumerator(atPath: base) }
    func nextObject() -> Any? {
        let next = inner?.nextObject() as? String
        current = next ?? ""
        return next
    }
    var fileAttributes: [FileAttributeKey: Any]? { inner?.fileAttributes }
    func skipDescendents() {
        if inner?.fileAttributes?[.type] as? FileAttributeType == .typeDirectory { inner?.skipDescendants() }
    }
    func stat(_ st: UnsafeMutablePointer<Darwin.stat>) -> Int32 { lstat(base + "/" + current, st) }
}
extension FileManager {
    func enumerator(atPath path: String?, limitTo: Int) -> N2DirectoryEnumerator { N2DirectoryEnumerator(path ?? "") }
    @discardableResult func confirmNoIndexDirectory(atPath path: String?) -> Bool { true }
}

// MARK: The cases

let preferences = UserDefaults(suiteName: "archive-import-outcome-\(getpid())")!
preferences.register(defaults: ["onlyDICOM": true, "DELETEFILELISTENER": true, "maxNumberOfFilesForCheckIncoming": 10000, "LISTENERCHECKINTERVAL": 15])
let files = FileManager.default

final class Case {
    let database: DicomDatabase
    let ingest = DatabaseIngest(), conversion = DatabaseFileConversion()
    var outcome: ImportedArchiveOutcome?
    let folder: String

    /// Publishes a folder as ArchiveImport does.
    init(_ contents: [String: String], published: ((String) -> Void)? = nil) {
        database = DicomDatabase(root: CommandLine.arguments[1] + "/" + UUID().uuidString)
        folder = database.incomingDirPath() + "/unzip-" + UUID().uuidString
        let staging = database.incomingDirPath() + "/.horos-extract-1"
        for (name, text) in contents {
            let path = staging + "/" + name
            try! files.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            files.createFile(atPath: path, contents: Data(text.utf8))
        }
        published?(staging)
        nonisolated(unsafe) let me = self
        ImportedArchiveTracker.shared.follow(ImportedArchiveTracker.contents(of: staging), in: folder) { me.outcome = $0 }
        try! files.moveItem(atPath: staging, toPath: folder)
    }

    func scan() {
        // The gate and the closed index are importFolder's; the scan is what follows.
        _ = IncomingAdmission(database: database, ingest: ingest, conversion: conversion, preferences: preferences, showReceiving: { _ in })
            .importAdmittedFilesFromIncomingDir(nil, listenerCompressionSettings: 0)
        check(!files.fileExists(atPath: database.root + "/COPIED.noindex"), "a pass left what it moved written down as not indexed")
    }

    func expect(_ accepted: Int, _ refused: [String], _ message: String) {
        check(outcome == ImportedArchiveOutcome(accepted: accepted, refused: refused), "\(message): \(String(describing: outcome))")
    }
}

// A process that ends after moving the files and before indexing them, and the next launch.
let interrupted = CommandLine.arguments[1] + "/interrupted"
if CommandLine.arguments.count > 2 {
    if CommandLine.arguments[2] == "die" {
        let dying = Case(["IM1": "DICOM 1", "ST/IM2": "DICOM 2", "IM3": "DICOM 3"])
        try! dying.database.root.write(toFile: interrupted, atomically: true, encoding: .utf8)
        dying.ingest.diesNext = true
        dying.scan()
        fail("the process outlived the pass")
    }
    let database = DicomDatabase(root: try! String(contentsOfFile: interrupted, encoding: .utf8))
    let journal = DatabaseIngest().copiedFilesJournal(of: database)!
    let left = journal.entriesLeftByEarlierRuns()
    check(left.count == 1, "\(left.count) batches are written down, not one")
    let batch = journal.read(left[0])
    let moved = try! files.contentsOfDirectory(atPath: database.dataDirPath()).map { database.dataDirPath() + "/" + $0 }
    check(moved.count == 3 && batch?.files.sorted() == moved.sorted(), "the files moved and not indexed are not those written down: \(String(describing: batch))")
    check(batch?.preset == IngestPreset.incoming.name, "they are not written down with the options of the incoming folder")
    check(!journal.wasInterruptedInAttempt(left[0]), "the next launch would not index them")
    exit(0)
}

// The factory settings: the report and the photo are refused at the door and
// deleted, a TIFF goes through it and the indexer refuses it.
let mixed = Case(["IM1": "DICOM 1", "ST/IM2": "DICOM 2", "laudo.pdf": "PDF", "ST/foto.jpg": "JPG", "scan.tif": "TIFF", "DICOMDIR": "directory",
                  "volume.nrrd": "NRRD", "bad.dcm": "DICOM without pixels", ".DS_Store": "s", "__MACOSX/._IM1": "a", "._IM1": "a"])
mixed.scan()
mixed.expect(2, ["ST/foto.jpg", "bad.dcm", "laudo.pdf", "scan.tif", "volume.nrrd"], "mixed archive")

let plain = Case(["IM1": "DICOM 1", "IM2": "DICOM 2", "DICOMDIR": "directory", "__MACOSX/._IM1": "a", ".DS_Store": "s"])
plain.scan()
plain.expect(2, [], "archive of DICOM files")

let documents = Case(["laudo.pdf": "PDF"])
documents.scan()
documents.expect(0, ["laudo.pdf"], "archive with no DICOM file")

// A database that takes them has them.
preferences.set(false, forKey: "onlyDICOM")
let taken = Case(["IM1": "DICOM", "laudo.pdf": "PDF"])
taken.ingest.takesAnything = true
taken.scan()
taken.expect(2, [], "archive of a database that takes documents")

// Files of the same name in the folders of two patients: each is stored, and
// what is written in it tells them apart. Two of one folder stay together.
let patients = Case(["A/1.jpg": "JPG a", "B/1.jpg": "JPG b", "A/2.jpg": "JPG c", "A/laudo.pdf": "PDF a", "B/laudo.pdf": "PDF b"])
patients.ingest.takesAnything = true
patients.scan()
patients.expect(5, [], "archive with files of the same name")
let storedFolder = patients.database.dataDirPath()!
var origins: [String: ImportedFileOrigin] = [:]
for name in try! files.contentsOfDirectory(atPath: storedFolder) {
    origins[content(storedFolder + "/" + name)] = ImportedFileOrigin.written(at: storedFolder + "/" + name)
}
check(origins.count == 5, "\(origins.count) of the 5 files are stored with their origin")
check(origins["JPG a"]?.name == "1.jpg" && origins["JPG b"]?.name == "1.jpg" && origins["PDF b"]?.name == "laudo.pdf", "\(origins)")
check(Set(["JPG a", "JPG c", "PDF a"].map { origins[$0]!.folderKey }).count == 1, "the files of one folder came apart")
check(origins["JPG a"] != origins["JPG b"] && origins["PDF a"] != origins["PDF b"], "two patients' files are one")
preferences.set(true, forKey: "onlyDICOM")

// A pass that indexes nothing gives the files back; the next one takes them.
let retried = Case(["ST/IM1": "DICOM 1", "IM2": "DICOM 2", "laudo.pdf": "PDF"])
retried.ingest.failsNext = true
retried.scan()
check(retried.outcome == nil, "the archive was settled with its images back in the incoming folder")
retried.scan()
retried.expect(2, ["laudo.pdf"], "archive of a pass that failed")

// A pass cancelled after it moved some files gives them back too.
let cancelled = Case(["IM1": "DICOM 1", "IM2": "DICOM cancel", "IM3": "DICOM 3"])
nonisolated(unsafe) let cancelledCase = cancelled
let ended = DispatchSemaphore(value: 0)
Thread { cancelledCase.scan(); ended.signal() }.start()
ended.wait()
check(cancelled.database.stored > 0 && (try! files.contentsOfDirectory(atPath: cancelled.database.dataDirPath())).isEmpty, "a cancelled pass left files in the data folder")
check(cancelled.outcome == nil, "the archive of a cancelled pass was settled")

// What is converted comes back later, under a name of its own.
let deflated = Case(["IM1": "DICOM 1", "IM2": "DEFLATED"])
deflated.scan()
check(deflated.outcome == nil && deflated.conversion.queued.count == 1, "the archive was settled with an image being converted")
let queued = deflated.conversion.queued[0], back = deflated.database.incomingDirPath() + "/IM2-1"
files.createFile(atPath: back, contents: Data("DICOM 2".utf8))
try! files.removeItem(atPath: queued)
ImportedArchiveTracker.shared.moved(queued, to: back)
deflated.scan()
deflated.expect(2, [], "archive with a converted image")

// A header takes its image into the database; a link is removed.
let paired = Case(["brain.hdr": "HDR", "brain.img": "IMG", "IM1": "DICOM"]) { staging in
    try! files.createSymbolicLink(atPath: staging + "/link.dcm", withDestinationPath: "/etc/hosts")
}
paired.ingest.takesAnything = true
paired.scan()
paired.expect(2, ["link.dcm"], "archive with a pair and a link")
let uppercase = Case(["BRAIN.HDR": "HDR", "BRAIN.IMG": "IMG"])
uppercase.ingest.takesAnything = true
uppercase.scan()
uppercase.expect(1, [], "archive with a pair named in capitals")

// A copy into the folder under the file's own name takes several scans. Taken
// before its end, a ZIP file or a cine was refused and deleted.
let byHand = Case(["IM0": "DICOM 0"])
byHand.scan()
let incoming = byHand.database.incomingDirPath()!
func write(_ name: String, _ text: String, age: TimeInterval = 0) {
    files.createFile(atPath: incoming + "/" + name, contents: Data(text.utf8))
    try! files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: incoming + "/" + name)
}
func waits(_ names: [String], _ message: String) {
    byHand.ingest.requested = 0
    byHand.ingest.requestedLater = 0
    byHand.scan()
    check(names.allSatisfy { files.fileExists(atPath: incoming + "/" + $0) }, "\(message): not left in the incoming folder")
    check(byHand.ingest.requestedLater == 1 && byHand.ingest.requested == 0, "\(message): another scan was not asked for once, later")
}
let stored = byHand.database.stored
write("exam.zip", "PK first block")
write("cine.dcm", "DICOM first block")
write("brain.hdr", "HDR", age: 60)
write("brain.img", "IMG first block")
waits(["exam.zip", "cine.dcm", "brain.hdr", "brain.img"], "files being written")
// The copy goes on and stops for a while: its date is old, and it is not what it was.
write("exam.zip", "PK first block, second block", age: 60)
write("cine.dcm", "DICOM first block, second block", age: 60)
write("brain.img", "IMG first block, second block", age: 60)
waits(["exam.zip", "cine.dcm", "brain.hdr", "brain.img"], "files that grew since the last scan")
check(byHand.conversion.queued.isEmpty && byHand.database.stored == stored && byHand.database.refusals.isEmpty, "part of a copy was taken")
byHand.ingest.takesAnything = true
byHand.ingest.requestedLater = 0
byHand.scan()
check(byHand.conversion.queued.map { content($0) } == ["PK first block, second block"], "the whole ZIP file was not taken once: \(byHand.conversion.queued)")
let storedNow = Set(try! files.contentsOfDirectory(atPath: byHand.database.dataDirPath()).map { content(byHand.database.dataDirPath() + "/" + $0) })
check(storedNow == ["DICOM 0", "DICOM first block, second block", "HDR", "IMG first block, second block"], "the whole files were not taken: \(storedNow)")
check(byHand.ingest.requestedLater == 0 && (try! files.contentsOfDirectory(atPath: incoming)) == [], "whole files were left for later")
// What the application publishes, by a rename, goes in with the next scan.
write(".IM1", "DICOM published")
IncomingArrivals.shared.published(incoming + "/.IM1")
try! files.moveItem(atPath: incoming + "/.IM1", toPath: incoming + "/IM1")
byHand.scan()
check(!files.fileExists(atPath: incoming + "/IM1") && byHand.database.stored == stored + 3, "a file published by the application waited")
// A damaged file that nobody writes is refused as before.
write("damaged.zip.horos-unexpanded", "PK cut", age: 60)
byHand.scan()
check(!files.fileExists(atPath: incoming + "/damaged.zip.horos-unexpanded") && byHand.database.refusals.count == 1, "a damaged file was not refused: \(byHand.database.refusals)")

// A file the user may not read stays, with its reason told once.
let unreadable = Case(["IM0": "DICOM 0"])
unreadable.scan()
let locked = ["IM1": "DICOM 1", "exam.zip": "PK"]
func lock(_ name: String, _ mode: Int) {
    try! files.setAttributes([.posixPermissions: mode], ofItemAtPath: unreadable.database.incomingDirPath() + "/" + name)
}
func place(_ name: String, _ mode: Int) {
    let path = unreadable.database.incomingDirPath() + "/" + name
    files.createFile(atPath: path, contents: Data(locked[name]!.utf8), attributes: [.modificationDate: Date(timeIntervalSinceNow: -60)])
    lock(name, mode)
}
for name in locked.keys { place(name, 0) }
for _ in 1...3 { unreadable.scan() }
let denied = CocoaError(.fileReadNoPermission).localizedDescription
check(unreadable.database.refusals.sorted() == ["IM1: " + denied, "exam.zip: " + denied], "files that cannot be read were not told once each: \(unreadable.database.refusals)")
check(unreadable.database.importFeedbackLog.refusalSummary?.contains(denied) == true, "the window says nothing of a file that cannot be read")
check(locked.keys.allSatisfy { files.fileExists(atPath: unreadable.database.incomingDirPath() + "/" + $0) }, "a file that cannot be read left the folder")
for name in locked.keys { lock(name, 0o600) }
unreadable.scan()
check(unreadable.database.stored == 2 && unreadable.conversion.queued.count == 1, "files that can be read by now were not taken")
// Another file of the same name is told of again.
place("IM1", 0)
unreadable.scan()
check(unreadable.database.refusals.count == 3, "another file that cannot be read was not told of: \(unreadable.database.refusals)")
lock("IM1", 0o600)

preferences.removePersistentDomain(forName: "archive-import-outcome-\(getpid())")
print("PASS: the scan tells the archive of every file it takes, refuses, gives back or sends to be converted, and leaves a file still being written or that cannot be read")
'''

scan = scan.replace('    private func importAdmittedFilesFromIncomingDir(', '    func importAdmittedFilesFromIncomingDir(')
# The free space of the test's volume is not what is tested.
full = '    func isVolumeFull() -> Bool {\n'
assert full in scan
scan = scan.replace(full, full + '        if !freeSpaceTested { return false }\n') + '\nprivate let freeSpaceTested = false\n'

with tempfile.TemporaryDirectory(prefix='horos-archive-outcome-') as temporary:
    folder = Path(temporary).resolve()
    (folder / 'main.swift').write_text(driver)
    (folder / 'IncomingAdmission.swift').write_text(scan)
    (folder / 'Bridge.h').write_text('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n'
                                     'void _N2LogExceptionImpl(NSException * _Nonnull e, BOOL logStack, const char * _Nonnull pf);\n')
    (folder / 'log.m').write_text('#import "Bridge.h"\nvoid _N2LogExceptionImpl(NSException *e, BOOL logStack, const char *pf) { NSLog(@"%s: %@", pf, e); }\n')
    flags = [flag for module in ('IsiXContracts', 'IsiXPreferences', 'IsiXStorage', 'IsiXDatabase')
             for flag in isix_modules.module_flags(module, folder / 'modules')]
    real = ['IncomingLinkEntry', 'HeaderImagePair', 'ImportedFileNames', 'ImportRefusals', 'IncomingImportGate', 'ImportDisposal', 'HorosObjCException+Guards']
    for command in (['xcrun', 'clang', '-c', '-fobjc-arc', '-I', str(sources), str(sources / 'HorosObjCException.m'), '-o', str(folder / 'exception.o')],
                    ['xcrun', 'clang', '-c', '-fobjc-arc', '-I', str(folder), '-I', str(sources), str(folder / 'log.m'), '-o', str(folder / 'log.o')],
                    ['xcrun', 'swiftc', '-swift-version', '5', '-import-objc-header', str(folder / 'Bridge.h'), '-Xcc', '-I', '-Xcc', str(sources), *flags,
                     *[str(sources / (name + '.swift')) for name in real], str(folder / 'IncomingAdmission.swift'), str(folder / 'main.swift'),
                     str(folder / 'exception.o'), str(folder / 'log.o'), '-o', str(folder / 'check')],
                    [str(folder / 'check'), str(folder / 'work')],
                    [str(folder / 'check'), str(folder / 'work'), 'die'],
                    [str(folder / 'check'), str(folder / 'work'), 'launch']):
        done = result if command[-1] == 'die' else None
        result = subprocess.run(command, capture_output=True, text=True, timeout=300)
        if done:
            if result.returncode != -signal.SIGKILL:
                raise SystemExit('FAIL: the process was not ended between moving the files and indexing them: ' + result.stderr[-2000:])
            result, passed = done, done
        if result.returncode:
            print((result.stdout + '\n'.join(line for line in result.stderr.splitlines() if 'warning:' not in line))[-6000:])
            raise SystemExit(1)
    print(passed.stdout.strip())
