#!/usr/bin/env python3
"""Run actual export rename stage with real filesystem collisions.

The DICOM export is Swift (DICOMFolderExport.swift): its rename
stage runs here as it is, alone and after the exporter's own choice of the
names, in exports of one series merged one after another into one folder: none
fails, none loses a file, and a first export names its files as ever.
"""
from pathlib import Path
import subprocess,sys,tempfile
root=Path(__file__).resolve().parents[1]
s=(root/'Horos/Sources/DICOMFolderExport.swift').read_text()
start=s.index('    private func export(')
c=s.index('                let firstName = ExportNaming.imageFile(',start)
listing=s[c:s.index('                if compresses && (image.fileType()',c)]
c=s.index('                var dest = ExportNaming.imageFile(',start)
naming=s[c:s.index('                do {\n',c)]
a=s.index('        for rename in renames',start);b=s.index('        // Close the progress window.',a)
helpers=''.join(s[c:s.index('\n    }\n',c)+len('\n    }\n')] for c in map(s.index,('    private static func pairedImage(','    private static func nameIsTaken('))).replace('private ','')
support=(root/'Horos/Sources/BrowserController+DatabaseSupport.swift').read_text()
c=support.index('    static func literallyEqual(')
literally=support[c:support.index('\n    }\n',c)+len('\n    }\n')]
program=r'''
import Foundation
enum BrowserObjC {
LITERALLY
}
enum DICOMFolderExport {
HELPERS
}
let root = CommandLine.arguments[1]
let files = FileManager.default
for scenario in 0..<5 {
 let folder = (root as NSString).appendingPathComponent(String(scenario))
 try! files.createDirectory(atPath: folder, withIntermediateDirectories: true)
 let oldName = (folder as NSString).appendingPathComponent("old.dcm"), newName = (folder as NSString).appendingPathComponent("new.dcm")
 if scenario != 3 { try! "source bytes".write(toFile: oldName, atomically: true, encoding: .utf8) }
 if scenario == 2 || scenario == 4 { try! "existing bytes".write(toFile: newName, atomically: true, encoding: .utf8) }
 let rename = (oldName: oldName, newName: newName)
 var exportedPaths: Set<String> = [oldName]
 let renames = scenario == 1 ? [rename, rename, rename] : [rename]
 var filesToCompress = [oldName, "another file"]
 let originalError: NSError? = scenario == 4 ? NSError(domain: "prior", code: 1) : nil
 var exportError: NSError? = originalError
 var exportAborted = false
BODY
 func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
 if scenario == 2 || scenario == 4 {
  // An earlier export has the new name: both files stay, under their names.
  if exportAborted || exportError !== originalError || filesToCompress[0] != oldName || exportedPaths != [oldName] { exit(3) }
  if text(newName) != "existing bytes" { exit(6) }
  if text(oldName) != "source bytes" { exit(5) }
 } else if scenario < 2 {
  if exportAborted || exportError != nil || filesToCompress[0] != newName || files.fileExists(atPath: oldName) { exit(1) }
  if exportedPaths != [newName] { exit(7) }
  if text(newName) != "source bytes" { exit(2) }
 } else {
  if !exportAborted || exportError == nil || filesToCompress[0] != oldName || exportedPaths != [oldName] { exit(3) }
 }
}
/// One export of a series into `folder`, which has what the merge copied; its images' numbers.
func export(_ numbers: [Int32], run: Int, into folder: String) -> (aborted: Bool, error: NSError?) {
 var exportAborted = false, exportError: NSError?
 var exportedPaths = Set<String>(), filesToCompress: [String] = []
 var renames: [(oldName: String, newName: String)] = []
 let tempPath = folder, count32: Int32 = 1, pathExtension = "dcm", fileID = false
 for (i, imageNo) in numbers.enumerated() {
NAMING
  try! "\(run)/\(i)".write(toFile: dest, atomically: true, encoding: .utf8)
  exportedPaths.insert(dest)
LISTING
 }
BODY
 if exportedPaths.contains(where: { !files.fileExists(atPath: $0) }) { exit(8) }
 return (exportAborted, exportError)
}
for (name, numbers, first) in [("repeated", [0, 0, 0], ["IM-0001-0000-0001.dcm", "IM-0001-0000-0002.dcm", "IM-0001-0000-0003.dcm"]),
                               ("unique", [1, 2], ["IM-0001-0001.dcm", "IM-0001-0002.dcm"])] as [(String, [Int32], [String])] {
 let folder = (root as NSString).appendingPathComponent(name)
 try! files.createDirectory(atPath: folder, withIntermediateDirectories: true)
 for run in 1...5 {
  let result = export(numbers, run: run, into: folder)
  let names = try! files.contentsOfDirectory(atPath: folder).sorted()
  if result.aborted || result.error != nil { print("FAIL: export \(run), \(name) numbers: \(String(describing: result.error))"); exit(9) }
  if run == 1 && names != first { print("FAIL: first export \(names)"); exit(10) }
  // Every file of every export, each with its own bytes.
  let contents = names.map { try! String(contentsOfFile: (folder as NSString).appendingPathComponent($0), encoding: .utf8) }
  let expected = (1...run).flatMap { run in numbers.indices.map { "\(run)/\($0)" } }
  if contents.sorted() != expected.sorted() { print("FAIL: export \(run), \(name) numbers left \(contents)"); exit(11) }
 }
}
print("PASS: rename updates codec paths, handles duplicate requests, reports failures preserving sources and passes over a name an earlier export has")
'''.replace('BODY',s[a:b]).replace('LITERALLY',literally).replace('NAMING',naming).replace('LISTING',listing).replace('Self.','DICOMFolderExport.').replace('HELPERS',helpers)
with tempfile.TemporaryDirectory(prefix='horos-export-rename-') as folder:
 p=Path(folder);(p/'main.swift').write_text(program)
 subprocess.run(['xcrun','swiftc',str(p/'main.swift'),*(str(root/'Modules/IsiXDatabase/Sources'/f) for f in ('ExportRules.swift','StudyListRules.swift')),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test'),str(p/'files')],check=True)
