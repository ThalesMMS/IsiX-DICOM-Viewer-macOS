#!/usr/bin/env python3
"""Indexing the app's own report SR keeps the study on the file being edited.

When the app becomes active it archives each changed report as a DICOM SR and
indexes that SR. The importer compares the attached report with the SR's
contents and, when they differ, moves the study to a new file extracted from
the SR. Pages saves the document when it loses focus, which is the moment the
app becomes active, so the save can land between the copy and the comparison:
the study then moved to an older copy, the document still open in Pages was no
longer its report, and every report command opened another copy.

Compiles the production report branch of the importer - Swift, in
DicomFileIndexer.swift, or Objective-C in DicomDatabase.mm before the class
moved - with the production HorosReportsHaveSameContents (through
DicomDatabase+CAPI.m's wrapper for the Swift branch) and ReportArchiveIndexing,
and checks that:

- an SR the study archived itself, indexed while registered, keeps the attached
  file even though the file changed during the archive;
- a report SR from elsewhere, with other contents, is still attached as a new
  file, and the previous report is not overwritten;
- one from before the last edit of the attached file leaves that file attached, in
  an import, which archives it again once the document that came is copied, and in
  a rebuild;
- the report it replaces is retired with the SRs the study had, and one the
  study archived itself never is;
- a received report goes back and forth between computers ten times with one
  identifier in its name, a name former versions made too long is imported, and
  no report is overwritten;
- the registration covers the same file reached through /tmp or /private/tmp,
  ends with the indexing, and the archive registers its SR around the indexing.

`<git revision>` as an optional argument reads the importer and the archive from
that revision, the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
failures = []


def read(path):
    if revision:
        result = subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True)
        return result.stdout.decode('utf-8', 'replace') if result.returncode == 0 else None
    file = root / path
    return file.read_text(encoding='utf-8', errors='replace') if file.exists() else None


def block(text, opening_line):
    at = text.find(opening_line)
    if at < 0:
        return None
    opening = text.index('{', at + len(opening_line))
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[at:index + 1]
    return None


# DicomDatabase is Swift: the branch is in DicomFileIndexer.swift and the
# report helpers are reached through DicomDatabase+CAPI.m. A revision from before
# the move has DicomDatabase.mm, whose Objective-C branch is compiled instead.
swift_import = read('Horos/Sources/DicomFileIndexer.swift')
database = swift_import if swift_import is not None else (read('Horos/Sources/DicomDatabase.mm') or '')
capi = read('Horos/Sources/DicomDatabase+CAPI.m') or ''
study = read('Horos/Sources/DicomStudy.swift') or ''
project = read('Horos.xcodeproj/project.pbxproj') or ''
registry = (root / 'Horos/Sources/ReportArchiveIndexing.swift')

if swift_import is not None:
    branch = block(database, 'if DICOMSR && isEqualString(curDict.object(forKey: "seriesDescription"), "OsiriX Report SR")')
    helpers = [block(database, 'private func %s(' % name) for name in ('isEqualString', 'objcLength')]
    same = block(capi, 'BOOL DicomDatabaseReportsHaveSameContents(NSString* existing, NSString* incoming)')
    prepare = [block(read('Horos/Sources/HorosImportFileSafety.h') or '', 'static inline NSString *HorosPrepareImportedReport('),
               block(capi, 'NSString* DicomDatabasePrepareImportedReport(')]
    declaration = re.search(r'NSString\* _Nullable DicomDatabasePrepareImportedReport\([^;]*;', read('Horos/Sources/DicomDatabase+CAPI.h') or '')
    if None in helpers + prepare or same is None or declaration is None:
        failures.append('the helpers the report branch uses were not found')
        branch = None
else:
    branch = block(database, 'if (DICOMSR && [[curDict valueForKey:@"seriesDescription"] isEqualToString: @"OsiriX Report SR"])')
archive = block(study, 'public dynamic func archiveReportAsDICOMSR()') or ''
if branch is None:
    failures.append('the report branch of the importer was not found')
if 'ReportArchiveIndexing.indexing(dstPath)' not in archive or \
        archive.find('ReportArchiveIndexing.indexing(dstPath)') > archive.find('dicomStudyAddGeneratedFiles('):
    failures.append('archiveReportAsDICOMSR does not register its SR around the indexing')
if not re.search(r'switch ReportAttachment\.absence\(of: self\.reportURL.*?case \.onVolumeThatIsOut:\s*break\b', archive, re.S):
    failures.append('a report on a volume that is out is taken for one that was deleted')
if 'ReportArchiveIndexing.swift in Sources' not in project:
    failures.append('ReportArchiveIndexing.swift is not compiled into the app')
if not registry.exists():
    failures.append('ReportArchiveIndexing.swift does not exist')

header = r'''
#import <Foundation/Foundation.h>
#ifdef __cplusplus
extern "C"
#endif
NSString *HarnessImport(NSString *srPath, NSString *attachedReport, NSString *extracted, NSString *reportsDirectory);
'''

harness = r'''
#import "harness.h"
#import "HorosReportFileReplacement.h"

@interface HorosReportArchiveIndexing : NSObject
+ (BOOL)isIndexingOwnArchiveAtPath:(NSString *)path;
@end

typedef NSObject N2ManagedObjectContext;
typedef NSObject DicomImage;

// Production names the new file this way; the transaction around it is not
// what is tested here.
static NSString *HorosPrepareImportedReport(N2ManagedObjectContext *context, NSString *extractedPath,
                                            NSString *reportsDirectory, NSError **error)
{
    NSString *filename = [NSString stringWithFormat:@"%@-%@", NSUUID.UUID.UUIDString, extractedPath.lastPathComponent];
    NSString *destination = [reportsDirectory stringByAppendingPathComponent:filename];
    return [NSFileManager.defaultManager moveItemAtPath:extractedPath toPath:destination error:error] ? destination : nil;
}

@interface Study : NSObject
@property (strong) NSMutableDictionary *values;
@property (strong) DicomImage *image;
@end
@implementation Study
- (NSString *)reportURL { return self.values[@"reportURL"]; }
- (DicomImage *)reportImage { return self.image; }
- (void)setPrimitiveValue:(id)value forKey:(NSString *)key
{
    if (value) self.values[key] = value; else [self.values removeObjectForKey:key];
}
@end

@interface Importer : NSObject
@property (strong) id managedObjectContext;
@end
@implementation Importer
- (NSString *)import:(NSString *)newFile study:(Study *)study extracted:(NSString *)preparedReportPath
           directory:(NSString *)reportsDirPath
{
    BOOL DICOMSR = YES;
    NSDictionary *curDict = @{@"seriesDescription": @"OsiriX Report SR", @"patientName": @"SYNTHETIC^REPORT"};
    DicomImage *image = study.image;
    BRANCH
    return [study reportURL];
}
@end

NSString *HarnessImport(NSString *srPath, NSString *attachedReport, NSString *extracted, NSString *reportsDirectory)
{
    Study *study = [Study new];
    study.values = [NSMutableDictionary dictionaryWithObject:attachedReport forKey:@"reportURL"];
    study.image = [NSObject new];
    return [[Importer new] import:srPath study:study extracted:extracted directory:reportsDirectory];
}
'''

# The Swift branch, in a stand-in of the importer with the names it reads.
swift_header = r'''
#import <CoreData/CoreData.h>
BOOL DicomDatabaseReportsHaveSameContents(NSString * _Nullable existing, NSString * _Nullable incoming);
#pragma clang assume_nonnull begin
PREPARE_DECLARATION
#pragma clang assume_nonnull end
'''

swift_wrappers = r'''
#import <Foundation/Foundation.h>
#import <CoreData/CoreData.h>
#import "HorosReportFileReplacement.h"
#import "HorosReportExtraction.h"

// The transaction around the new file is not what is tested here: there is no context.
@interface N2ManagedObjectContext : NSManagedObjectContext
- (void)performAfterDiscardingChanges:(void (^)(void))work;
@end

PREPARE

SAME
'''

swift_branch = r'''
import CoreData

enum DicomDatabaseObjC {
    static func arg(_ object: Any?) -> CVarArg {
        if let object = object as? NSObject { return object }
        return "(null)" as NSString
    }
}

HELPERS

final class Study: NSObject {
    var values: [String: Any] = [:]
    var image: NSObject?
    var reportURL: String? { values["reportURL"] as? String }
    func reportImage() -> NSObject? { image }
    func primitiveValue(forKey key: String) -> Any? { values[key] }
    func setPrimitiveValue(_ value: Any?, forKey key: String) {
        if let value { values[key] = value } else { values.removeValue(forKey: key) }
    }
}

// The report of another version of the app, under the name it gave: none here.
struct DatabaseReportConsistency {
    let database: Importer
    func formerReport(of study: Study?, withContentsOf archived: String) -> String? { nil }
    func retireReport(_ stored: String?, archivedIn archives: [String], telling: @escaping (String) -> Void) { retired.append((stored, archives)); telling("retired") }
    func keepReceived(_ received: String?, archivedIn archives: [String], telling: @escaping (String) -> Void) -> Bool {
        if keeps, archives == ["former.dcm"], received != nil { telling("received") }
        return keeps
    }
    // What says so is test-report-attachment-discovery.py's.
    func hasEditedReport(_ study: Study, archivedIn archives: [String]) -> Bool {
        archives == ["former.dcm", newSR] && study.reportURL == edited
    }
}
// The document that was edited after the SR that comes, and that SR.
nonisolated(unsafe) var edited: String?, newSR = ""
// Whether the document of the SR that comes can be copied, and what the user was told of.
nonisolated(unsafe) var keeps = true, told: [String] = []
final class ImportBatch { var editedReports: [Study] = [] }
nonisolated(unsafe) var added = ImportBatch()
// The document each replacement asks to retire, with the SRs the study had: test-report-attachment-discovery.py retires them.
nonisolated(unsafe) var retired: [(document: String?, archives: [String])] = []

final class Importer: NSObject {
    var managedObjectContext: NSManagedObjectContext? = nil
    // The indexer, a type of its own, reaches its database as `database`.
    var database: Importer { self }
    func isLocal() -> Bool { !shared }
    var shared = false
    func tellingOfOtherReport(of study: Study?) -> (String) -> Void { { told.append($0) } }
    func importReport(_ path: String, study: Study?, extracted preparedReportPath: String?, directory reportsDirPath: String, rebuilding: Bool) -> String? {
        let newFile: String? = path
        let DICOMSR = true, formerArchives = ["former.dcm"]
        let curDict: NSMutableDictionary = ["seriesDescription": "OsiriX Report SR", "patientName": "SYNTHETIC^REPORT"]
        let image = study?.image
        BRANCH
        return study?.reportURL
    }
}

func HarnessImport(_ srPath: String, _ attachedReport: String, _ extracted: String, _ reportsDirectory: String, rebuilding: Bool = false, shared: Bool = false) -> String? {
    let study = Study()
    study.values = ["reportURL": attachedReport]
    study.image = NSObject()
    let importer = Importer()
    importer.shared = shared
    return importer.importReport(srPath, study: study, extracted: extracted, directory: reportsDirectory, rebuilding: rebuilding)
}
'''

edited_report = r'''
// A report edited after the SR that comes stays, in an import, which archives it
// again, and in a rebuild, which archives them all at its end. In the copy of a
// shared database the other computer says which report the study has. The document
// of the SR an import archives over is kept first; without a copy the SR stays.
if told != ["retired"] { failures.append("the user is told of a report that was replaced: \(told)") }
retired = []
(edited, newSR) = (attached, sr)
for (rebuilding, shared, copied) in [(false, false, true), (false, false, false), (true, false, true), (false, true, true)] {
    (keeps, told) = (copied, [])
    let before = copies()
    added = ImportBatch()
    result = HarnessImport(sr, attached, extracted(), reports, rebuilding: rebuilding, shared: shared)
    let kept = result == attached && copies() == before && retired.isEmpty
    if kept == shared || added.editedReports.count != (rebuilding || shared || !copied ? 0 : 1) ||
        told != (shared ? ["retired"] : rebuilding || !copied ? [] : ["received"]) {
        failures.append("an edited report, rebuilding \(rebuilding), shared \(shared), copied \(copied), told \(told): \(result ?? "no report"), archived again \(added.editedReports.count)")
    }
}
(edited, keeps) = (nil, true)
'''

driver = r'''
import Foundation

let directory = CommandLine.arguments[1]
let manager = FileManager.default
let reports = (directory as NSString).appendingPathComponent("REPORTS")
let attached = (reports as NSString).appendingPathComponent("SYNTHETIC-1.pages")
let sr = (directory as NSString).appendingPathComponent("sr.dcm")
var failures: [String] = []

func write(_ text: String, _ path: String) {
    try! manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: URL(fileURLWithPath: path))
}
func contents(_ path: String) -> String? {
    return (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { String(data: $0, encoding: .utf8) }
}
func copies() -> [String] {
    return ((try? manager.contentsOfDirectory(atPath: reports)) ?? []).filter { $0 != "SYNTHETIC-1.pages" }
}
/// The report as the SR carries it: the version before the editor's last save.
func extracted() -> String {
    let path = (directory as NSString).appendingPathComponent("extracted-\(UUID().uuidString)/SYNTHETIC-1.pages")
    write("first draft", path)
    return path
}

write("archived", sr)
write("first draft and the last sentence", attached)

// Own archive: the editor saved between the copy and the comparison.
var result: String? = nil
ReportArchiveIndexing.indexing(sr) {
    result = HarnessImport(sr, attached, extracted(), reports)
}
if !retired.isEmpty { failures.append("the study's own SR retired the document being edited") }
if result != attached { failures.append("the study's own SR moved it to \(result ?? "no report")") }
if !copies().isEmpty { failures.append("the study's own SR left copies in REPORTS: \(copies())") }
if contents(attached) != "first draft and the last sentence" { failures.append("the edited report changed") }

// The same SR reached through a symbolic link, as /tmp is to /private/tmp.
let link = (directory as NSString).appendingPathComponent("link")
try! manager.createSymbolicLink(atPath: link, withDestinationPath: directory)
let other = (link as NSString).appendingPathComponent("sr.dcm")
var seen = false
ReportArchiveIndexing.indexing(other) { seen = ReportArchiveIndexing.isIndexingOwnArchive(atPath: sr) }
if !seen { failures.append("\(other) and \(sr) were not the same SR") }
var nested = false
ReportArchiveIndexing.indexing(sr) {
    ReportArchiveIndexing.indexing(sr) {}
    nested = ReportArchiveIndexing.isIndexingOwnArchive(atPath: sr)
}
if !nested { failures.append("an inner indexing of the same SR ended the outer registration") }
if ReportArchiveIndexing.isIndexingOwnArchive(atPath: sr) { failures.append("the registration outlived the indexing") }
if ReportArchiveIndexing.isIndexingOwnArchive(atPath: nil) || ReportArchiveIndexing.isIndexingOwnArchive(atPath: "") {
    failures.append("an empty path counted as registered")
}
var ran = false
ReportArchiveIndexing.indexing(nil) { ran = true }
if !ran { failures.append("indexing without a path did not run its body") }

// A report SR from elsewhere, with other contents, is attached as a new file.
result = HarnessImport(sr, attached, extracted(), reports)
let received = copies()
if result == attached || received.count != 1 {
    failures.append("a received report SR was not attached: \(result ?? "no report"), copies \(received)")
} else if contents((reports as NSString).appendingPathComponent(received[0])) != "first draft" {
    failures.append("the received report does not hold the SR's contents")
}
if retired.map({ $0.document }) != [attached] || retired.first?.archives != ["former.dcm"] {
    failures.append("the report a received one replaced is not retired: \(retired)")
}
if contents(attached) != "first draft and the last sentence" { failures.append("a received report overwrote the previous one") }

EDITEDREPORT
// The report goes to another computer and back, edited each time: the SR names
// the document as this computer did. It starts with a name some trips made
// under a former version, which another identifier makes too long for a volume.
func trip(_ name: String, _ text: String) -> String? {
    let path = (directory as NSString).appendingPathComponent("extracted-\(UUID().uuidString)/\(name)")
    write(text, path)
    var imported: String?
    imported = HarnessImport(sr, attached, path, reports)
    return imported.map { ($0 as NSString).lastPathComponent }
}
let before = copies()
var name = (0..<6).map { _ in UUID().uuidString + "-" }.joined() + "SYNTHETIC-1.pages"
for number in 1...10 {
    guard let next = trip(name, "trip \(number)") else { failures.append("trip \(number) does not import a name of \(name.count) characters"); break }
    name = next
}
let made = copies().filter { !before.contains($0) }
if made.count != 10 || Set(made.compactMap { contents((reports as NSString).appendingPathComponent($0)) }).count != 10 {
    failures.append("ten trips left \(made.count) reports, not one each")
}
if name.count != 37 + "SYNTHETIC-1.pages".count || !name.hasSuffix("-SYNTHETIC-1.pages") { failures.append("after ten trips the report is \(name)") }

for failure in failures { print("FAIL: \(failure)") }
exit(failures.isEmpty ? 0 : 1)
'''

if branch is not None and registry.exists() and swift_import is not None:
    with tempfile.TemporaryDirectory(prefix='horos-own-report-archive-') as directory:
        work = Path(directory)
        (work / 'harness.h').write_text(swift_header.replace('PREPARE_DECLARATION', declaration.group()))
        (work / 'wrappers.m').write_text(swift_wrappers.replace('SAME', same).replace('PREPARE', '\n\n'.join(prepare)))
        (work / 'branch.swift').write_text(swift_branch.replace('HELPERS', '\n\n'.join(helpers)).replace('BRANCH', branch))
        (work / 'main.swift').write_text(driver.replace('EDITEDREPORT', edited_report))
        compile_objc = subprocess.run(['xcrun', 'clang', '-c', '-fobjc-arc', '-x', 'objective-c',
                                       '-I', str(root / 'Horos/Sources'), '-I', str(work),
                                       str(work / 'wrappers.m'), '-o', str(work / 'wrappers.o')],
                                      capture_output=True, text=True)
        if compile_objc.returncode != 0:
            failures.append('the report helpers do not compile:\n' + compile_objc.stderr[-3000:])
        else:
            link = subprocess.run(['xcrun', 'swiftc', '-import-objc-header', str(work / 'harness.h'),
                                   str(registry), str(root / 'Modules/IsiXDatabase/Sources/ReportFiles.swift'),
                                   str(work / 'branch.swift'), str(work / 'main.swift'), '-larchive',
                                   str(work / 'wrappers.o'), '-o', str(work / 'driver')],
                                  capture_output=True, text=True)
            if link.returncode != 0:
                failures.append('the importer branch does not compile:\n' + link.stderr[-3000:])
            else:
                data = work / 'data'
                data.mkdir()
                run = subprocess.run([str(work / 'driver'), str(data)], capture_output=True, text=True, timeout=60)
                failures += [line[len('FAIL: '):] for line in run.stdout.splitlines() if line.startswith('FAIL: ')]
                if run.returncode != 0 and not run.stdout.strip():
                    failures.append('the driver failed:\n' + run.stderr[-3000:])
elif branch is not None and registry.exists():
    with tempfile.TemporaryDirectory(prefix='horos-own-report-archive-') as directory:
        work = Path(directory)
        (work / 'harness.h').write_text(header)
        (work / 'harness.mm').write_text(harness.replace('BRANCH', branch))
        # That importer retires nothing: the driver is told that it did.
        (work / 'main.swift').write_text(driver.replace('EDITEDREPORT', '').replace('retired.map({ $0.document }) != [attached]', 'false').replace('retired.first?.archives != ["former.dcm"]', 'false')
                                         .replace('!retired.isEmpty', 'false').replace(': \\(retired)', ''))
        compile_objc = subprocess.run(['xcrun', 'clang', '-c', '-fobjc-arc', '-x', 'objective-c++',
                                       '-I', str(root / 'Horos/Sources'), '-I', str(work),
                                       str(work / 'harness.mm'), '-o', str(work / 'harness.o')],
                                      capture_output=True, text=True)
        if compile_objc.returncode != 0:
            failures.append('the importer branch does not compile:\n' + compile_objc.stderr[-3000:])
        else:
            link = subprocess.run(['xcrun', 'swiftc', '-import-objc-header', str(work / 'harness.h'),
                                   str(registry), str(work / 'main.swift'), str(work / 'harness.o'),
                                   '-lc++', '-o', str(work / 'driver')], capture_output=True, text=True)
            if link.returncode != 0:
                failures.append('the driver does not build:\n' + link.stderr[-3000:])
            else:
                data = work / 'data'
                data.mkdir()
                run = subprocess.run([str(work / 'driver'), str(data)], capture_output=True, text=True)
                failures += [line[len('FAIL: '):] for line in run.stdout.splitlines() if line.startswith('FAIL: ')]
                if run.returncode != 0 and not run.stdout.strip():
                    failures.append('the driver failed:\n' + run.stderr[-3000:])

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: indexing the study\'s own report SR keeps the file being edited; received reports are still attached')
