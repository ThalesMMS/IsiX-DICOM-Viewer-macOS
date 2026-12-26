#!/usr/bin/env python3
"""Run actual patient-folder handling with real temporary folders and controlled answers.

The block is the exporter's own, over the real folder claims: a folder that was
there before the export is asked about once; a second patient that comes to the
same name gets a numbered sibling and no question about a folder the export
itself just made. A combined ZIP export packs the folders into one archive, named
after the folder they were asked for, or «DICOM Export» when the names differ.

The export is Swift (DICOMFolderExport.swift): the block and the folder
question run here as they are; the question's modal is the only stand-in.

The question needs the main thread, which may be waiting for the lock of the
files' writers: that lock is free at the question and after each file.

A merge that writes a DICOMDIR leaves the portable viewer of the folder out of
its copy, as a DICOMDIR refuses those files, and the export installs it again.

What deletes for good is never one Return away: of the two questions before a
deletion, that one and the one before a burn empties a USB volume
(BurnerWindowController.swift), the buttons, their keys and what each of them
answers are read from the alerts themselves.
"""
from pathlib import Path
import subprocess,tempfile,sys
root=Path(__file__).resolve().parents[1]
s=(root/'Horos/Sources/DICOMFolderExport.swift').read_text()
a=s.index('                // Two patients of this export')
b=s.index('                if request.folderTreeTag == 0 {',a)
# What the export does between its last declaration and the loop over the files.
c=s.index('        let files = FileManager.default\n',s.index('    private func export('))
c=s.index('\n',c)+1
prelude=s[c:s.index('        if let exception = HorosObjCException.caught({',c)]
def member(text,signature):
 c=text.index('    '+signature)
 return text[c:text.index('\n    }\n',c)+len('\n    }\n')]
helper=''.join(member(s,x) for x in ('@MainActor static func existingFolderQuestion(','static func mergesExistingFolder(','static func confirmExistingFolder(',
                                     'private static func identity('))
burner=(root/'Horos/Sources/BurnerWindowController.swift').read_text()
volume=''.join(member(burner,x) for x in ('static func volumeErasureQuestion(','static func erasesVolume('))
burn=burner[burner.index('public func burn(_ sender: Any?)'):burner.index('private func burnJob(')]
assert 'for folder in patientFolders where request.includePortableViewer || viewerFolders.contains(folder) {' in s, \
    'a merge does not install again the viewer it left out'
assert 'BurnerWindowController.erasesVolume(answer) == false' in burn, 'the burn does not read the answer to its question'
code=r'''
import Cocoa
import CoreData
var prompts = 0, answer = NSApplication.ModalResponse.abort
// The question is asked from the main run loop: here its answer is given.
func onMainRunLoopSync<Value>(_ body: @escaping @MainActor @Sendable () -> Value) -> Value {
 prompts += 1
 if !DicomStudy.lockIsFree { fail("FAIL the question is asked with the lock of the files held") }
 return answer as! Value
}
enum DicomStudy {
 static let lock = NSRecursiveLock()
 static func dbModifyLock() -> NSRecursiveLock? { lock }
 /// Whether another thread, as the main one is for an export, can take it.
 static var lockIsFree: Bool {
  let answered = DispatchSemaphore(value: 0)
  var free = false
  Thread.detachNewThread {
   free = lock.try()
   if free { lock.unlock() }
   answered.signal()
  }
  answered.wait()
  return free
 }
}
struct Study { var patientUID: String?; var studyInstanceUID: String? }
struct Result { var patientFolderNames: [String] = [] }
final class Outcome { var result = Result() }
final class DICOMFolderExport {
 var completed = 0
 var exportAborted = false
 var exportError: NSError?
 var used: [String] = [], archive = "", viewers: [String] = []
HELPER
 private static func identity(_ identifiers: String?..., of object: Study?) -> String {
  identifiers.lazy.compactMap { $0 }.first { !$0.isEmpty } ?? ""
 }
 func run(_ requests: [[String: String]], addDICOMDIR: Bool = false) {
  let dir = (requests[0]["path"]! as NSString).deletingLastPathComponent
  try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
  let publication = try! ExportPublication(directory: dir)
  var replacements = Set<String>()
  let zipExport = false
  struct Request { var includePortableViewer = false }
  let request = Request()
  var reviewedPatientFolders = Set<String>()
  var patientFolders: [String] = []
  var archives = DICOMExportArchives(perPatient: false)
  var viewerFolders = Set<String>()
  var indexedFolders: [String] = []
  let outcome = Outcome()
  let folderClaims = ExportFolderClaims()
  let files = FileManager.default
  let componentLimit = 0
  var exportAborted = false
  var exportError: NSError?
PRELUDE
  var i = 0
  while i < requests.count {
   defer { i += 1 }
   let row = requests[i]
   var tempPath = (publication.staging.appendingPathComponent((row["path"]! as NSString).lastPathComponent)).path
   let study: Study? = Study(patientUID: row["patient"]!, studyInstanceUID: nil)
BODY
   try! "image".write(toFile: (tempPath as NSString).appendingPathComponent("\(i).dcm"), atomically: true, encoding: .utf8)
   if !DicomStudy.lockIsFree { fail("FAIL the lock of the files is held between them") }
   completed += 1
  }
  self.exportAborted = exportAborted; self.exportError = exportError
  if !exportAborted { try! publication.publish(replacing: replacements, cancelled: { false }) }
  viewers = viewerFolders.map { ($0 as NSString).lastPathComponent }
  used = patientFolders.map { (dir as NSString).appendingPathComponent(($0 as NSString).lastPathComponent) }
  archive = (dir as NSString).appendingPathComponent((folderClaims.archivePath(forFolders: patientFolders) as NSString).lastPathComponent)
  if !exportAborted && outcome.result.patientFolderNames != requests.map({ ($0["expected"]! as NSString).lastPathComponent }) {
   FileHandle.standardError.write("FAIL folders \(outcome.result.patientFolderNames)\n".data(using: .utf8)!); exit(1)
  }
 }
}
@MainActor enum BurnerWindowController {
VOLUME
}
func fail(_ message: String) -> Never { FileHandle.standardError.write((message + "\n").data(using: .utf8)!); exit(1) }
/// The title and the key of each button of the alert, laid out as it is shown.
@MainActor func buttons(_ alert: NSAlert) -> [String] {
 alert.layout()
 return alert.buttons.map { $0.title + ($0.keyEquivalent == "\r" ? " [return]" : $0.keyEquivalent == "\u{1b}" ? " [escape]" : $0.keyEquivalent.isEmpty ? "" : " [other]")
  + ($0.hasDestructiveAction ? " !" : "") }
}
@main struct Main {
 @MainActor static func main() {
  let responses: [NSApplication.ModalResponse] = [.alertFirstButtonReturn, .alertSecondButtonReturn, .alertThirdButtonReturn, .abort]
  let folder = DICOMFolderExport.existingFolderQuestion("SMITH")
  if buttons(folder) != ["Merge [return]", "Cancel [escape]", "Replace !"] || !folder.informativeText.contains("(SMITH)") { fail("FAIL folder question \(buttons(folder))") }
  if responses.map(DICOMFolderExport.mergesExistingFolder) != [true, nil, false, nil] { fail("FAIL answers of the folder question") }
  let volume = BurnerWindowController.volumeErasureQuestion("/Volumes/USB")
  if buttons(volume) != ["Erase !", "Cancel [escape]"] || !volume.informativeText.contains("(/Volumes/USB)") { fail("FAIL volume question \(buttons(volume))") }
  if responses.map(BurnerWindowController.erasesVolume) != [true, false, false, false] { fail("FAIL answers of the volume question") }
  let root = CommandLine.arguments[1]
  let fm = FileManager.default
  func count(_ path: String) -> Int { (try? fm.contentsOfDirectory(atPath: path))?.count ?? 0 }
  // 0: new folder; 1: there before, Merge; 2: there before, Cancel; 3: there before, Replace.
  for scenario in 0..<4 {
   let path = (root as NSString).appendingPathComponent("\(scenario)")
   let sibling = path + "_2"
   let peer = DICOMFolderExport()
   prompts = 0
   answer = scenario == 2 ? .alertSecondButtonReturn : (scenario == 3 ? .alertThirdButtonReturn : .alertFirstButtonReturn)
   let a = ["path": path, "patient": "A", "expected": path], b = ["path": path, "patient": "B", "expected": sibling]
   let sentinel = (path as NSString).appendingPathComponent("existing.txt")
   if scenario != 0 {
    try! fm.createDirectory(atPath: path, withIntermediateDirectories: true)
    try! "preserve".write(toFile: sentinel, atomically: true, encoding: .utf8)
   }
   if scenario == 2 {
    // Cancel stops at the first image and leaves what was there.
    peer.run([a, a, b])
    if prompts != 1 || !peer.exportAborted || peer.completed != 0 || !fm.fileExists(atPath: sentinel) { fail("FAIL cancel") }
    continue
   }
   peer.run([a, a, b, a, b])
   let expectedPrompts = scenario != 0 ? 1 : 0
   if prompts != expectedPrompts || peer.completed != 5 || peer.exportAborted {
    fail("FAIL scenario \(scenario): prompts \(prompts) expected \(expectedPrompts), completed \(peer.completed) aborted \(peer.exportAborted)")
   }
   if peer.used != [path, sibling] { fail("FAIL scenario \(scenario) folders handed on") }
   // One person's two folders, asked for under one name: one archive of that name.
   if peer.archive != path + ".zip" { fail("FAIL scenario \(scenario) archive \(peer.archive)") }
   // Both patients keep every file: three of A, two of B.
   let extra = scenario == 1 ? 1 : 0
   if count(path) != 3 + extra || count(sibling) != 2 { fail("FAIL scenario \(scenario) files") }
   if fm.fileExists(atPath: sentinel) != (scenario == 1) { fail("FAIL existing contents after merge/replace") }
  }
  // Merged into a folder that has the portable viewer, with and without a DICOMDIR.
  for addDICOMDIR in [false, true] {
   let path = (root as NSString).appendingPathComponent("viewer-\(addDICOMDIR)")
   let viewer = ["Autorun.inf", "weasis/weasis-launcher.jar"], images = ["DICOMDIR", "DICOM/00001"]
   for file in viewer + images {
    let url = URL(fileURLWithPath: path).appendingPathComponent(file)
    try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! "earlier".write(to: url, atomically: true, encoding: .utf8)
   }
   let peer = DICOMFolderExport()
   answer = .alertFirstButtonReturn
   peer.run([["path": path, "patient": "A", "expected": path]], addDICOMDIR: addDICOMDIR)
   func there(_ files: [String]) -> [Bool] { files.map { fm.fileExists(atPath: (path as NSString).appendingPathComponent($0)) } }
   if peer.exportAborted || there(images + ["0.dcm"]) != [true, true, true] { fail("FAIL merge into a folder with the viewer") }
   if there(viewer) != [!addDICOMDIR, !addDICOMDIR] || peer.viewers != (addDICOMDIR ? ["viewer-true"] : []) { fail("FAIL the viewer in a merge, DICOMDIR \(addDICOMDIR)") }
  }
  // Folders asked for under different names share an archive of a neutral name,
  // which never replaces one already there.
  let claims = ExportFolderClaims()
  let mixed = (root as NSString).appendingPathComponent("mixed")
  let folders = [claims.folder(source: "A", proposed: (mixed as NSString).appendingPathComponent("SMITH"), componentLimit: 0),
                 claims.folder(source: "B", proposed: (mixed as NSString).appendingPathComponent("DOE"), componentLimit: 0)]
  try! fm.createDirectory(atPath: mixed, withIntermediateDirectories: true)
  if claims.archivePath(forFolders: folders) != (mixed as NSString).appendingPathComponent("DICOM Export.zip") { fail("FAIL neutral archive name") }
  try! "earlier export".write(toFile: (mixed as NSString).appendingPathComponent("DICOM Export.zip"), atomically: true, encoding: .utf8)
  if claims.archivePath(forFolders: folders) != (mixed as NSString).appendingPathComponent("DICOM Export 2.zip") { fail("FAIL archive already there") }
  if claims.archivePath(forFolders: [folders[1]]) != folders[1] + ".zip" { fail("FAIL single folder archive") }
  print("PASS: a folder there before the export is asked about once; a second patient under the same name gets a sibling, unasked; cancellation stops the batch; combined archive naming; Return neither replaces the folder nor erases the volume")
 }
}
'''.replace('BODY',s[a:b]).replace('HELPER',helper).replace('VOLUME',volume).replace('PRELUDE',prelude)
with tempfile.TemporaryDirectory(prefix='horos-folder-confirm-') as folder:
 p=Path(folder);(p/'main.swift').write_text(code)
 sources=root/'Horos/Sources'
 subprocess.run(['xcrun','swiftc','-parse-as-library','-swift-version','5',
                 str(p/'main.swift'),*(str(root/'Modules/IsiXDatabase/Sources'/name) for name in ('ExportPublication.swift','VolumeRename.swift')),str(sources/'ExportFolderNaming.swift'),'-framework','Cocoa','-framework','CoreData','-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test'),str(p/'exports')],check=True)
