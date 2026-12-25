#!/usr/bin/env python3
"""A capture is of the study its image is in, whatever the file of the image says.

A unification or a merge with "Database only" leaves the files as they were:
they name the patient, or the study, they were of. DICOMExport writes a capture
over the attributes of the file of the image, so the capture said that too, and
the import filed it in a study of its own, the one the merge had taken away
back in the list.

DICOMExport.swift and DICOMExport+Dataset.swift are compiled as they are written
(tests/dicom_export_harness.py; exit 2 without the DCMTK of the Debug build),
with the study of the index given by the driver. FiledStudyTests, of
IsiXDatabase, checks how a file finds it. For each study the capture has the
patient identifier and the Study Instance UID it is filed by, what the import
reads of the file's other texts stays, and the file of the image does not
change:

- the same patient: the bytes of the name are those of the file;
- another Patient ID alone, another name, another date of birth, or none;
- a capture whose texts are all ASCII, of a file that declares no character set:
  it declares none either;
- a name in the character set of the file, in one the file did not declare, and
  in none of its: the capture is in UTF-8, its other texts and those in its
  sequences converted;
- an image merged from another study: the study's UID, ID and description.
"""
import tempfile
from pathlib import Path

from dicom_export_harness import build, driver

DRIVER = r'''
import CoreData
import Foundation
import IsiXDatabase
import IsiXDICOMFile

UserDefaults.standard.set(true, forKey: "useDCMTKForDicomExport")
let folder = CommandLine.arguments[1] + "/"
var failed = false
@MainActor func check(_ value: Bool, _ what: String) { if !value { print("FAIL: " + what); failed = true } }

// The study of the index.
let entity = NSEntityDescription()
entity.name = "Study"
entity.properties = ["studyInstanceUID", "id", "studyName", "name", "patientID", "patientUID", "patientSex", "dateOfBirth", "date"].map {
    let attribute = NSAttributeDescription()
    attribute.name = $0
    attribute.attributeType = $0.hasPrefix("date") ? .dateAttributeType : .stringAttributeType
    attribute.isOptional = true
    return attribute
}
let model = NSManagedObjectModel()
model.entities = [entity]
let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
context.persistentStoreCoordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
let settings = ImportSettings()
@MainActor func filed(name: String, id: String, birth: String?, study: String = "1.2.3") -> FiledStudy {
    let row = NSManagedObject(entity: entity, insertInto: context)
    row.setValuesForKeys(["studyInstanceUID": study, "id": "S7", "studyName": "Merged", "name": name, "patientID": id,
                          "patientUID": PatientUIDRule.uid(name: name as NSString, patientID: id, birthDate: birth, settings: settings)])
    return FiledStudy(row)
}

struct Read {
    var characterSet: String?
    var bytes: Data?
    var texts: [UInt32: String] = [:]
    var region = ""
    var uid: String { PatientUIDRule.uid(name: (texts[0x0010_0010] ?? "No name") as NSString, patientID: texts[0x0010_0020],
                                         birthDate: texts[0x0010_0030], settings: ImportSettings()) }
}
@MainActor func read(_ path: String) throws -> Read {
    let file = try IsiXDCMTKFile.file(atPath: path)
    var read = Read()
    read.characterSet = file.dataset.string(forTag: 0x0008_0005).map { String(cString: $0) }
    func text(_ item: IsiXDCMTKItem, _ tag: UInt32) -> String? {
        item.string(forTag: tag).map { DICOMCharacterSet.decoded([UInt8](Data(bytes: $0, count: strlen($0))), declaring: read.characterSet) }
    }
    for tag: UInt32 in [0x0010_0010, 0x0010_0020, 0x0010_0030, 0x0020_000d, 0x0020_0010, 0x0008_1030, 0x0008_103e, 0x0008_0080] { read.texts[tag] = text(file.dataset, tag) }
    read.bytes = file.dataset.string(forTag: 0x0010_0010).map { Data(bytes: $0, count: strlen($0)) }
    read.region = file.dataset.item(at: 0, ofSequence: 0x0008_2218).flatMap { text($0, 0x0008_0104) } ?? ""
    return read
}

let latin1 = String.Encoding.isoLatin1
let cases: [(what: String, declared: String?, name: String, description: String, study: FiledStudy, expected: String?, keepsName: Bool)] = [
    ("the same patient", "ISO_IR 100", "João^da Silva", "Crânio", filed(name: "JOÃO DA SILVA", id: "123", birth: "19600101"), "ISO_IR 100", true),
    ("another Patient ID", "ISO_IR 100", "João^da Silva", "Crânio", filed(name: "João^da Silva", id: "124", birth: "19600101"), "ISO_IR 100", false),
    ("another name", "ISO_IR 100", "João^da Silva", "Crânio", filed(name: "José^da Silva", id: "123", birth: "19600101"), "ISO_IR 100", false),
    ("another date of birth", "ISO_IR 100", "João^da Silva", "Crânio", filed(name: "João^da Silva", id: "123", birth: "19700101"), "ISO_IR 100", false),
    ("no date of birth", "ISO_IR 100", "João^da Silva", "Crânio", filed(name: "João^da Silva", id: "123", birth: nil), "ISO_IR 100", false),
    ("an accent the file does not declare", nil, "SILVA^JOAO", "HEAD", filed(name: "José^da Silva", id: "123", birth: "19600101"), "ISO_IR 100", false),
    ("ASCII without a character set", nil, "SILVA^JOAO", "HEAD", filed(name: "SILVA^JOAO C", id: "123", birth: "19600101"), nil, false),
    ("a name the file cannot hold", "ISO_IR 100", "João^da Silva", "Crânio", filed(name: "Иванов^Иван", id: "123", birth: "19600101"), "ISO_IR 192", false),
    ("the same, without a character set", nil, "João^da Silva", "Crânio", filed(name: "Иванов^Иван", id: "123", birth: "19600101"), "ISO_IR 192", false),
    ("an image of a merged study", "ISO_IR 100", "João^da Silva", "Crânio", filed(name: "João^da Silva", id: "123", birth: "19600101", study: "1.2.9"), "ISO_IR 100", true),
    ("an image of a merged study of another patient", "ISO_IR 100", "João^da Silva", "Crânio", filed(name: "Иванов^Иван", id: "9", birth: nil, study: "1.2.9"), "ISO_IR 192", false),
]
let exporter = DICOMExport()
var pixels = [UInt8](repeating: 7, count: 12)
for (index, item) in cases.enumerated() {
    let source = folder + "source\(index).dcm", target = folder + "capture\(index).dcm"
    let file = IsiXDCMTKFile()
    func put(_ text: String, _ tag: UInt32, in item: IsiXDCMTKItem) throws { try (text.data(using: latin1)! + [0]).withUnsafeBytes { try item.putString($0.bindMemory(to: CChar.self).baseAddress!, forTag: tag) } }
    if let declared = item.declared { try put(declared, 0x0008_0005, in: file.dataset) }
    for (tag, text) in [(0x0008_0016, "1.2.840.10008.5.1.4.1.1.2"), (0x0008_0018, "1.2.3.\(index + 1)"), (0x0008_0060, "CT"), (0x0008_0080, item.description),
                        (0x0008_1030, item.description), (0x0010_0010, item.name), (0x0010_0020, "123"), (0x0010_0030, "19600101"),
                        (0x0020_000d, "1.2.3"), (0x0020_0010, "S1"), (0x0020_000e, "1.2.3.4")] as [(UInt32, String)] { try put(text, tag, in: file.dataset) }
    let region = try file.dataset.findOrCreateItem(at: 0, ofSequence: 0x0008_2218)
    try put(item.description, 0x0008_0104, in: region)
    try file.write(toPath: source, transferSyntax: "1.2.840.10008.1.2.1", removingPadding: true)
    let before = try Data(contentsOf: URL(fileURLWithPath: source)), original = try read(source)

    IndexedFileStudy.filed = item.study
    exporter.setSourceFile(source)
    // The description is one of the texts of the capture: with an accent, it has a character set to declare.
    let title = item.expected == nil ? "Capture" : "Captura à mão"
    exporter.setSeriesDescription(title)
    let written = pixels.withUnsafeMutableBufferPointer { buffer -> Bool in
        _ = exporter.setPixelData(buffer.baseAddress, samplesPerPixel: 1, bitsPerSample: 8, width: 4, height: 3)
        return exporter.writeDCMFile(target) != nil
    }
    guard written, let capture = try? read(target) else { check(false, "\(item.what): not written"); continue }
    check(capture.uid == item.study.patientUID && capture.texts[0x0020_000d] == item.study.studyInstanceUID,
          "\(item.what): filed as '\(capture.uid)' in \(capture.texts[0x0020_000d] ?? "-"), not '\(item.study.patientUID!)' in \(item.study.studyInstanceUID!)")
    check(item.keepsName ? capture.bytes == original.bytes : capture.texts[0x0010_0010] == item.study.patientName, "\(item.what): the name is '\(capture.texts[0x0010_0010] ?? "-")'")
    let merged = item.study.studyInstanceUID != "1.2.3"
    check(capture.texts[0x0020_0010] == (merged ? "S7" : "S1") && capture.texts[0x0008_1030] == (merged ? "Merged" : item.description),
          "\(item.what): the study is \(capture.texts)")
    check(capture.texts[0x0008_0080] == item.description && capture.region == item.description, "\(item.what): the other texts are \(capture.texts), \(capture.region)")
    check(capture.texts[0x0008_103e] == title, "\(item.what): the series is '\(capture.texts[0x0008_103e] ?? "-")'")
    check(capture.characterSet == item.expected, "\(item.what): declares \(capture.characterSet ?? "nothing")")
    check(try Data(contentsOf: URL(fileURLWithPath: source)) == before, "\(item.what): the file of the image changed")
}
// A file of no database is what it says.
IndexedFileStudy.filed = nil
exporter.setSourceFile(folder + "source1.dcm")
_ = pixels.withUnsafeMutableBufferPointer { exporter.setPixelData($0.baseAddress, samplesPerPixel: 1, bitsPerSample: 8, width: 4, height: 3) }
check(exporter.writeDCMFile(folder + "alone.dcm") != nil, "not written")
check(try read(folder + "alone.dcm").uid == read(folder + "source1.dcm").uid, "a file of no database changed its patient")
exit(failed ? 1 : 0)
'''

with tempfile.TemporaryDirectory(prefix='isix-export-unified-study-') as folder:
    driver(build(Path(folder), DRIVER), folder)
    print('PASS: a capture has the patient and the study its image is filed under, and the file of the image stays as it was')
