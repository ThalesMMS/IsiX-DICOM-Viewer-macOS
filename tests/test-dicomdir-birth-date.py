#!/usr/bin/env python3
"""A study whose DICOMDIR states no date of birth has the one of its files.

The date is optional in a DICOMDIR. The index of a disc being browsed took its
studies without one, under a patient identifier that ends with no date. The
ROIs and the key images made on the disc are written as reports of that
patient; copied into the database, the images were filed under the date their
files state and the reports as another study with the same name and no image.

It compiles DicomdirReader.swift as it is written, with the IsiXDICOMFile and
IsiXDatabase modules, over stand-ins for the DCMTK adapters that hand it the
records of a DICOMDIR and the date each file states, so it needs no build. The
identifier of each entry must be that of its file, and the date a report of the
study takes from it that of the file too. One file is read for each study, a
damaged one is passed over, and none is read when the DICOMDIR has the date.

`<git revision>` as an optional argument reads the reader from that revision,
the negative control.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402
import process_graph_stand_in  # noqa: E402  - the scan reads the preferences through the process graph

ROOT = Path(__file__).resolve().parents[1]
READER = 'Horos/Sources/DicomdirReader.swift'

PROGRAM = r'''
import AppKit
import IsiXDICOMFile

// MARK: What the reader consults

enum Disc {
    nonisolated(unsafe) static var records: [IsiXDCMTKDirectoryRecord] = []
    /// The date of birth in each file; nil in one that cannot be read.
    nonisolated(unsafe) static var dates: [String: String?] = [:]
    nonisolated(unsafe) static var opened: [String] = []
}

struct IsiXDCMTKDirectoryIcon {
    let bitsAllocated: UInt16, bitsStored: UInt16, rows: UInt16, columns: UInt16
    let photometricInterpretation: String?, pixels: Data
}
struct IsiXDCMTKDirectoryRecord {
    let values: [NSNumber: Any]
    let icon: IsiXDCMTKDirectoryIcon? = nil
}
enum IsiXDCMTKDicomDir {
    static func fileRecords(ofDicomDirAtPath path: String, tags: [NSNumber]) throws -> [IsiXDCMTKDirectoryRecord] {
        Disc.records.map { record in IsiXDCMTKDirectoryRecord(values: record.values.filter { tags.contains($0.key) }) }
    }
}
final class IsiXDCMTKFile {
    struct Item {
        let date: NSString
        func string(forTag tag: UInt32) -> UnsafePointer<CChar>? { tag == 0x0010_0030 && date.length > 0 ? date.utf8String : nil }
    }
    let dataset: Item
    init(_ date: String) { dataset = Item(date: date as NSString) }
    static func file(atPath path: String?) throws -> IsiXDCMTKFile {
        let name = (path! as NSString).lastPathComponent
        Disc.opened.append(name)
        guard let date = Disc.dates[name] ?? nil else { throw CocoaError(.fileReadCorruptFile) }
        return IsiXDCMTKFile(date)
    }
}
final class DicomDirParser {
    init(_ path: String) {}
    func parseArray(_ files: NSMutableArray) {}
}
let OsirixDicomImageSizeUnknown = Int32.max
func N2LogStackTraceMessage(_ message: String) { print(message) }
enum DicomFile {
    static func string(withBytes bytes: UnsafeMutablePointer<CChar>?, encodings: UnsafeMutablePointer<UInt>, replaceBadCharacters: Bool) -> NSMutableString? {
        bytes.map { NSMutableString(string: String(cString: $0)) }
    }
    static func patientUID(_ record: NSMutableDictionary) -> String {
        uid(record["patientName"] as? String, record["patientID"] as? String,
            (record["patientBirthDate"] as? NSDate).flatMap { DICOMCalendarDate.string(from: $0, calendarFormat: "%Y%m%d") })
    }
    static func uid(_ name: String?, _ patientID: String?, _ day: String?) -> String {
        PatientUIDRule.uid(name: name as NSString?, patientID: patientID, birthDate: day, settings: ImportSettings())
    }
}

// MARK: The disc

let folder = CommandLine.arguments[1]
/// file, study, patient, the date in the DICOMDIR, the date in the file (nil: damaged)
let files: [(name: String, study: String, patient: String, listed: String?, stated: String?)] = [
    ("A1", "1.1", "DISC A", nil, nil), ("A2", "1.1", "DISC A", nil, "19500102"), ("A3", "1.1", "DISC A", nil, "19500102"),
    ("B1", "1.2", "DISC B", "19610304", "19610304"),
    ("C1", "1.3", "DISC C", nil, ""), ("C2", "1.3", "DISC C", nil, ""),
    ("D1", "1.4", "DISC D", "", "19720506"),
    // Two patients under one study UID, as some equipment writes.
    ("E1", "1.5", "DISC E", nil, "19830708"), ("F1", "1.5", "DISC F", nil, "19940910"),
]
for file in files {
    try! Data("synthetic".utf8).write(to: URL(fileURLWithPath: folder + "/" + file.name))
    Disc.dates.updateValue(file.stated, forKey: file.name)
    var values: [UInt32: String] = [0x0004_1500: file.name, 0x0020_000D: file.study, 0x0020_000E: file.study + ".1", 0x0010_0010: file.patient,
                                    0x0010_0020: "ID " + file.patient, 0x0008_0018: file.study + "." + file.name, 0x0008_0020: "20260101", 0x0008_0060: "CT"]
    if let listed = file.listed { values[0x0010_0030] = listed }
    Disc.records.append(IsiXDCMTKDirectoryRecord(values: Dictionary(uniqueKeysWithValues: values.map { (NSNumber(value: $0.key), Data($0.value.utf8)) })))
}
try! Data("synthetic".utf8).write(to: URL(fileURLWithPath: folder + "/DICOMDIR"))
let entries = DicomdirReader().read(at: folder + "/DICOMDIR", withPaths: (files.map(\.name) + ["DICOMDIR"]).map { folder + "/" + $0 }).entries

var failed = false
@MainActor func check(_ got: String, _ wanted: String, _ what: String) {
    if got != wanted { print("FAIL: \(what): \(got), not \(wanted)"); failed = true }
}
check("\(entries.count)", "\(files.count)", "entries of the index")
for case let entry as NSMutableDictionary in entries {
    let name = ((entry["filePath"] as? String ?? "") as NSString).lastPathComponent
    guard let file = files.first(where: { $0.name == name }) else { check(name, "a file of the disc", "entry"); continue }
    // The damaged file is of the patient the others of its study are of.
    let day = file.stated ?? "19500102", uid = entry["patientUID"] as? String ?? ""
    check(uid, DicomFile.uid(file.patient, "ID " + file.patient, day.isEmpty ? nil : day), name + ", the patient, as its copy in the database has it")
    check(PatientUIDRule.documentBirthDate(inFile: nil, studyUID: uid) { nil } ?? "", day, name + ", the date a report of the study has")
    check(entry["patientBirthDate"] == nil ? "none" : "a date", day.isEmpty ? "none" : "a date", name + ", the date of birth")
}
let opened = Disc.opened.sorted().joined(separator: " ")
check(opened, "A1 A2 C1 D1 E1 F1", "the files read: one of each study, and another for the damaged one")
if failed { exit(1) }
print("PASS: a DICOMDIR without dates of birth gives its studies those of their files, one file read for each study")
'''

with tempfile.TemporaryDirectory(prefix='isix-dicomdir-birth-') as directory:
    work = Path(directory)
    (work / 'disc').mkdir()
    (work / 'main.swift').write_text(PROGRAM, encoding='utf-8')
    source = (subprocess.run(['git', '-C', str(ROOT), 'show', f'{sys.argv[1]}:{READER}'], check=True, capture_output=True).stdout
              if len(sys.argv) > 1 else (ROOT / READER).read_bytes())
    (work / 'reader.swift').write_bytes(source)
    modules = work / 'modules'
    flags = isix_modules.module_flags('IsiXDICOMFile', modules) + isix_modules.module_flags('IsiXDatabase', modules)[4:]
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'Horos', *flags,
                    str(work / 'reader.swift'), str(ROOT / 'Nitrogen/Sources/NSDate+N2.swift'), str(work / 'main.swift'), str(process_graph_stand_in.source(work)),
                    '-o', str(work / 'check')], check=True, timeout=600)
    # The path is written without the link of the temporary folder, as a volume's is.
    raise SystemExit(subprocess.run([str(work / 'check'), str((work / 'disc').resolve())], timeout=60).returncode)
