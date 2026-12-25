#!/usr/bin/env python3
"""A copy into the database ends when the database's disk is gone.

The place of each new file in the data folder is asked for before the copy, and
asking raises when the folder cannot be made: `/Volumes/<disk>` belongs to the
system. The exception left the loop of MediaImportJob before it went on to the
next file, so the same file was tried again without end, and the files copied
since the last batch were neither written down in the journal nor indexed.

The loop is compiled as written, with stand-ins for what it calls, and run over
files whose place is refused from the fourth one on, and over one whose header
raises each time it is looked at. It must end, count what was not copied, keep
the reason for the alert, and hand over what was copied.

`<git revision>` as an optional argument reads the loop from that revision, the
negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
path = 'Horos/Sources/MediaImportJob.swift'
job = (subprocess.check_output(['git', '-C', str(root), 'show', f'{sys.argv[1]}:{path}']).decode()
       if len(sys.argv) > 1 else (root / path).read_text(encoding='utf-8'))


def loop(source):
    start = source.index('            while i < filesInput.count {')
    depth = 0
    for index in range(source.index('{', start), len(source)):
        depth += {'{': 1, '}': -1}.get(source[index], 0)
        if depth == 0:
            return source[start:index + 1]


main = r'''
import Foundation

enum DicomDatabaseObjC {
    static func log(_ exception: NSException, stack: Bool, _ name: String) {}
    static func localizedCount(_ count: Int, _ one: String, _ many: String) -> String { "\(count)" }
}
extension Thread { var status: String { get { "" } set {} }; var progress: CGFloat { get { 0 } set {} } }
enum BrowserController { static let lock = NSObject(); static func horos_oneCopyAtATimeLock() -> NSObject { lock } }
struct DicomFile { static func isDICOMFile(_ path: String) -> Bool { true }; static func isMovieFile(_ path: String) -> Bool { false }; init?(_ path: String) {} }
struct DICOMTriageFile { let path: String; var hasRepairableOpenJPEG: Bool { false } }
struct ImportRefusals { let considered: Int; func refuse(_ path: String) {} }
struct ImportedFileOrigin { let path: String, importedBy: String }
enum ImportedFileNames { static func remember(_ origin: ImportedFileOrigin, forPath: String) {} }
enum DataFileExtension { static func forImportedFile(pathExtension: String, isDICOM: Bool) -> String { "dcm" } }
nonisolated(unsafe) var tries = 0, raisesFor = ""
func attempt() {
    tries += 1
    if tries > 50 { print("the same file is tried again without end"); exit(1) }
}
enum HeaderImagePair {
    static func headerPath(forImage path: String) -> String? {
        if path == raisesFor { attempt(); NSException(name: .genericException, reason: "no header", userInfo: nil).raise() }
        return nil
    }
    static func imagePath(forHeader path: String) -> String? { nil }
    static func imagePath(besideStoredHeader path: String) -> String { path }
}
func DicomDatabaseCopyFileForPublication(_ from: String, _ to: String, _ mounted: Bool, _ error: inout NSError?) -> Bool { true }
struct Database {
    var refusedFrom: Int
    nonisolated(unsafe) static var given = 0
    func uniquePathForNewDataFile(withExtension ext: String) -> String! {
        attempt()
        Database.given += 1
        if Database.given >= refusedFrom {
            NSException(name: .genericException, reason: "Cannot create directory", userInfo: nil).raise()
        }
        return "/db/\(Database.given).dcm"
    }
}
struct Preferences { subscript(_ key: Int) -> Bool { false } }
enum DatabasePreferences { static let validateFilesBeforeImporting = 0 }
struct Graph { let preferences = Preferences() }
struct Ingest { let processGraph = Graph() }
struct MediaImportBatch { let files: [String], sources: [String: String], recorded: Int? }
final class Lane { var batches: [MediaImportBatch] = []; func deliver(_ batch: MediaImportBatch) { batches.append(batch) } }
final class Journal { var files: [String] = []; func record(_ files: [String], preset: String) -> Int? { self.files += files; return 1 } }

func copy(_ filesInput: [String], refusedFrom: Int) -> (Lane, Journal, failed: Int, reason: String?) {
    tries = 0
    Database.given = 0
    let database = Database(refusedFrom: refusedFrom), lane = Lane(), copyFiles = true, mountedVolume = false, ingest = Ingest()
    let journal: Journal? = Journal(), presetName = "preset", pass = UUID(), inputHeaders = Set<String>(), unread = ImportRefusals(considered: 0)
    var failedCopies = 0, firstFailure: String?, deliveredBatches = 0
    var i = 0
@LOOP@
    precondition(deliveredBatches == lane.batches.count)
    _ = (mountedVolume, ingest, unread)
    return (lane, journal!, failedCopies, firstFailure)
}
func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL: " + what); exit(1) } }

let files = (1...10).map { "/exam/IM\($0)" }
var (lane, journal, failed, reason) = copy(files, refusedFrom: 4)
check(tries == 4, "the place of a file is asked for again after it was refused: \(tries)")
check(failed == 7 && reason == "Cannot create directory", "not said: \(failed) \(reason ?? "")")
check(lane.batches.flatMap(\.files) == ["/db/1.dcm", "/db/2.dcm", "/db/3.dcm"], "the files copied are not indexed")
check(lane.batches.first?.sources["/db/3.dcm"] == "/exam/IM3" && journal.files == lane.batches.flatMap(\.files), "nor written down")

// Anything else that raises there costs the import its own file alone.
raisesFor = "/exam/IM5"
(lane, journal, failed, reason) = copy(files, refusedFrom: 100)
check(failed == 1 && reason == "no header", "a file that raises is not counted: \(failed)")
check(lane.batches.flatMap(\.files).count == 9 && journal.files.count == 9, "the others are lost")
raisesFor = ""
(lane, journal, failed, reason) = copy(files, refusedFrom: 100)
check(failed == 0 && reason == nil && lane.batches.flatMap(\.files).count == 10, "a copy without failures changed")
print("ok: a copy whose destination is gone ends, says what is missing and hands over what it copied")
'''

with tempfile.TemporaryDirectory(prefix='horos-import-destination-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(main.replace('@LOOP@', loop(job)))
    (p / 'bridging.h').write_text('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n'
                                  'extern void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf);\n')
    (p / 'n2.m').write_text('#import <Foundation/Foundation.h>\n'
                            'void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf) {}\n')
    sources = root / 'Horos/Sources'
    for source, name, flags in ((sources / 'HorosObjCException.m', 'exception.o', ['-fno-objc-arc', '-I', str(sources)]), (p / 'n2.m', 'n2.o', [])):
        subprocess.run(['xcrun', 'clang', '-c', *flags, str(source), '-o', str(p / name)], check=True)
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-import-objc-header', str(p / 'bridging.h'), '-Xcc', '-I' + str(sources),
                    str(p / 'main.swift'), str(sources / 'HorosObjCException+Guards.swift'), str(p / 'exception.o'), str(p / 'n2.o'),
                    '-o', str(p / 'copy')], check=True)
    sys.exit(subprocess.run([str(p / 'copy')], timeout=60).returncode)
