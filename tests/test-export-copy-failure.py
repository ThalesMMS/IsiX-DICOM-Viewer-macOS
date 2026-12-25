#!/usr/bin/env python3
"""Run the actual export copy block against real success/failure filesystem paths.

The DICOM export is Swift (DICOMFolderExport.swift): its copy block runs
here as it is, through the browser's
+horos_copyFileForPublication:toPath:error:, which calls the real
HorosCopyFileForPublication. The database and DICOM reader stand-ins exercise
the selection and identity checks using the contents of the staged file. The
lock of the files' writers is taken for the copy of each file, and left with it,
failed or not.
"""
from pathlib import Path
import subprocess,sys,tempfile
from isix_modules import module_flags
root=Path(__file__).resolve().parents[1]
s=(root/'Horos/Sources/DICOMFolderExport.swift').read_text()
a=s.index('                var dest = ExportNaming.imageFile(',s.index('    private func export('))
b=s.index('                if compresses && (image.fileType()',a)
block=s[a:b]
helpers=s[s.index('    private static func resolve('):s.index('    static func installPortableViewer(')]
c=s.index('func objcReportedError(')
reported=s[c:s.index('\n}\n',c)+len('\n}\n')]
bridge=r'''
#import <Foundation/Foundation.h>
@interface BrowserController : NSObject
+ (BOOL)horos_copyFileForPublication:(nullable NSString*)source toPath:(nullable NSString*)destination error:(NSError* _Nullable * _Nullable)error;
@end
'''
native=r'''
#import "Bridge.h"
#import "HorosFileCopy.h"
@implementation BrowserController
+ (BOOL)horos_copyFileForPublication:(NSString*)source toPath:(NSString*)destination error:(NSError**)error
{
    return HorosCopyFileForPublication(NSFileManager.defaultManager, source, destination, NO, error);
}
@end
'''
program=r'''
import Foundation
import IsiXDatabase
REPORTED
struct DICOMFolderExportRequest {
 let files: [String]
 let objects: [Int]
}
struct DicomImage {
 let objectID: Int
 let uid: String?
 var type = "DICOM"
 var isDeleted = false
 var compressedSopInstanceUID: Data? { uid.map { Self.sopInstanceUIDEncode($0) } }
 func fileType() -> String? { type }
 func sopInstanceUID() -> String? { uid }
 static func sopInstanceUIDEncode(_ uid: String) -> Data { Data(uid.utf8) }
}
extension NSData {
 func isEqual(toSopInstanceUID uid: Data) -> Bool { self as Data == uid }
}
/// An identifier of the database number id / 100, whose store it names.
typealias NSManagedObjectID = Int
extension Int {
 var persistentStore: (persistentStoreCoordinator: DicomDatabase.Coordinator, Void)? { (DicomDatabase.coordinators[self / 100], ()) }
}
struct DicomDatabase {
 final class Coordinator {}
 static let coordinators = [Coordinator(), Coordinator()]
 let rows: [DicomImage]
 var managedObjectContext: (persistentStoreCoordinator: Coordinator, Void)? { (Self.coordinators[rows[0].objectID / 100], ()) }
 func objects(withIDs ids: [Int]) -> [Any]? {
  precondition(ids.allSatisfy { $0 / 100 == rows[0].objectID / 100 }, "a database is asked for the rows of another")
  return rows.filter { ids.contains($0.objectID) }
 }
}
enum DicomStudy {
 static let lock = NSRecursiveLock()
 static func dbModifyLock() -> NSRecursiveLock? { lock }
}
enum HorosObjCException {
 static var turns = 0, held = false
 static func lockedThrowing<T>(_ lock: NSLocking?, _ body: () throws -> T) throws -> T {
  precondition(lock === DicomStudy.lock && !held)
  turns += 1; held = true
  defer { held = false }
  return try body()
 }
}
enum DicomFileTag { static let sopInstanceUID = 0x00080018 }
func dicomFileString(_ text: String?, _ encoding: String.Encoding) -> NSString? { text as NSString? }
struct IsiXDCMTKFile {
 let bytes: String
 var dataset: Self { self }
 func string(forTag tag: Int) -> String? {
  precondition(tag == 0x00080018)
  return bytes.isEmpty ? nil : bytes
 }
 static func file(atPath path: String) throws -> Self {
  precondition(!path.hasSuffix("/source"))
  return Self(bytes: try String(contentsOfFile: path, encoding: .utf8))
 }
}
enum ExportProbe {
HELPERS
static func incompleteExportError(reason: String?) -> NSError { CocoaError(.fileReadCorruptFile) as NSError }
static func run() {
let root = CommandLine.arguments[1]
let files = FileManager.default
try! files.createDirectory(atPath: root, withIntermediateDirectories: true)
let source = (root as NSString).appendingPathComponent("source")
let a = DicomImage(objectID: 1, uid: "1.2.3")
let b = DicomImage(objectID: 2, uid: "1.2.4")
let frame = DicomImage(objectID: 3, uid: b.uid)
let batch = DICOMFolderExportRequest(files: ["A", "B", "B"], objects: [1, 2, 3])
precondition(resolve(batch, in: [DicomDatabase(rows: [a, b, frame])])?.paths == ["A", "B"])
precondition(resolve(batch, in: [DicomDatabase(rows: [b, frame])]) == nil)
precondition(resolve(batch, in: [DicomDatabase(rows: [b, a, frame])]) == nil)
precondition(resolve(batch, in: [DicomDatabase(rows: [a, b, DicomImage(objectID: 3, uid: a.uid)])]) == nil)
precondition(resolve(batch, in: [DicomDatabase(rows: [a, b, DicomImage(objectID: 3, uid: b.uid, isDeleted: true)])]) == nil)
// Images of two databases, exported together in the order selected.
let c = DicomImage(objectID: 101, uid: "1.3.1"), d = DicomImage(objectID: 102, uid: "1.3.2")
let mixed = DICOMFolderExportRequest(files: ["C", "A", "D", "B"], objects: [101, 1, 102, 2])
let both = resolve(mixed, in: [DicomDatabase(rows: [c, d]), DicomDatabase(rows: [b, a])])
precondition(both?.paths == ["C", "A", "D", "B"] && both?.images.map(\.objectID) == [101, 1, 102, 2])
precondition(resolve(mixed, in: [DicomDatabase(rows: [c]), DicomDatabase(rows: [a, b])]) == nil)
for scenario in 0...11 {
 let image = scenario == 5 ? DicomImage(objectID: 4, uid: nil, type: "ANALYZE") :
             scenario == 6 || scenario == 8 ? DicomImage(objectID: 5, uid: nil) : a
 let bytes = scenario == 2 || scenario == 8 ? b.uid! : scenario == 6 || scenario == 7 ? "" : a.uid!
 try! bytes.write(toFile: source, atomically: true, encoding: .utf8)
 let paths = [(scenario == 1 || scenario == 4) ? (root as NSString).appendingPathComponent("missing") : source]
 let tempPath = scenario == 3 ? source : (root as NSString).appendingPathComponent("output-\(scenario)")
 if scenario != 3 { try! files.createDirectory(atPath: tempPath, withIntermediateDirectories: false) }
 var exportError: NSError?
 var exportAborted = false
 var completed = 0
 var exportedPaths = Set<String>()
 var renames: [(oldName: String, newName: String)] = []
 let count32: Int32 = 1, imageNo: Int32 = scenario == 10 ? 10000 : scenario == 11 ? -1 : 1
 let addDICOMDIR = scenario >= 9, fileID = addDICOMDIR, pathExtension = "dcm"
 let base = ExportNaming.imageFile(folder: tempPath, seriesCount: count32, imageNumber: imageNo, pathExtension: pathExtension, addDICOMDIR: addDICOMDIR)
 if scenario == 4 || addDICOMDIR {
  try! "first".write(toFile: base, atomically: true, encoding: .utf8)
  for n: Int32 in 1...2 {
   let taken = ExportNaming.imageFile(folder: tempPath, seriesCount: count32, imageNumber: imageNo, pathExtension: pathExtension, addDICOMDIR: addDICOMDIR, attempt: n)
   try! "reserved".write(toFile: taken, atomically: true, encoding: .utf8)
  }
 }
 HorosObjCException.turns = 0
 for i in 0..<paths.count {
  let source = paths[i]
BODY
  completed += 1
 }
 precondition(HorosObjCException.turns == 1 && !HorosObjCException.held)
 if [0, 5, 6].contains(scenario) || addDICOMDIR {
  guard !exportAborted, exportError == nil, completed == 1, let dest = exportedPaths.first, files.contentsEqual(atPath: source, andPath: dest) else { exit(1) }
  if addDICOMDIR {
   precondition(renames.isEmpty && (try? String(contentsOfFile: base, encoding: .utf8)) == "first")
   precondition((dest as NSString).lastPathComponent.range(of: "^[A-Z0-9_]{1,8}$", options: .regularExpression) != nil)
  }
 } else if !exportAborted || exportError == nil || (exportError?.localizedDescription ?? "").isEmpty || completed != 0 || !renames.isEmpty || !exportedPaths.isEmpty {
  FileHandle.standardError.write("FAIL scenario \(scenario): aborted \(exportAborted) error \(String(describing: exportError)) continued \(completed)\n".data(using: .utf8)!)
  exit(1)
 }
}
print("PASS: staged identity, missing IDs, duplicate frames, two databases, legacy and non-DICOM copies, source and destination failures, DICOMDIR collisions")
}
}
ExportProbe.run()
'''.replace('BODY',block).replace('REPORTED',reported).replace('HELPERS',helpers)
with tempfile.TemporaryDirectory(prefix='horos-copy-failure-') as folder:
 p=Path(folder)
 (p/'Bridge.h').write_text(bridge);(p/'native.m').write_text(native);(p/'main.swift').write_text(program)
 subprocess.run(['xcrun','clang','-c','-fno-objc-arc','-I',str(p),'-I',str(root/'Horos/Sources'),str(p/'native.m'),'-o',str(p/'native.o')],check=True)
 subprocess.run(['xcrun','swiftc','-swift-version','5','-import-objc-header',str(p/'Bridge.h'),str(p/'main.swift'),*module_flags('IsiXDatabase',p/'modules'),str(p/'native.o'),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test'),str(p/'files')],check=True)
