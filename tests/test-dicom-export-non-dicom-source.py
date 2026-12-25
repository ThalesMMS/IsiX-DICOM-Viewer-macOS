#!/usr/bin/env python3
"""An image that is not DICOM is exported under the patient the database shows.

A JPEG, a TIFF or a NIfTI says nothing of a patient: the import names one after
the file. Copied into the database the file has a number for a name, and an
export that read it again took that number for the patient. The header comes
from the study the database has the file in, and from the file alone when no
database has it. Its texts are in UTF-8, declared, and composed.

The images one exporter writes of a study are of one study in their files too:
those of a volume, those of a folder of numbered pictures, and those a plugin
gives without a source. They have the date of that study, whatever else is not
known.

DICOMExport.swift and DICOMExport+Dataset.swift are compiled as they are written
(tests/dicom_export_harness.py; exit 2 without the DCMTK of the Debug build),
with what is read of the files and the study of the index given by the driver.
FiledStudyTests, of IsiXDatabase, checks how a file finds its study. The files
are read again by the adapter and, where it is installed, by pydicom.
"""
import tempfile
from pathlib import Path

from dicom_export_harness import ROOT, build, driver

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
@MainActor func filed(_ values: [String: Any]) -> FiledStudy {
    let row = NSManagedObject(entity: entity, insertInto: context)
    row.setValuesForKeys(values)
    return FiledStudy(row)
}
let day = DICOMCalendarDate.date(with: "20010203 040506", calendarFormat: "%Y%m%d %H%M%S")! as Date

/// A file that is not DICOM, and what the readers of such files make of its name.
@MainActor func image(_ name: String) throws -> String {
    let path = folder + name
    try Data([1]).write(to: URL(fileURLWithPath: path))
    DicomFile.others[path] = ["patientName": name, "patientID": name, "studyID": name, "studyDate": day]
    return path
}

let exporter = DICOMExport()
exporter.setSeriesDescription("Série pós")
var pixels = [UInt8](repeating: 7, count: 12)
/// The texts of the file the exporter writes at `name`, read as they are declared.
@MainActor func written(_ name: String) throws -> [UInt32: String] {
    _ = pixels.withUnsafeMutableBufferPointer { exporter.setPixelData($0.baseAddress, samplesPerPixel: 1, bitsPerSample: 8, width: 4, height: 3) }
    guard exporter.writeDCMFile(folder + name) != nil else { check(false, name + " is not written"); return [:] }
    let file = try IsiXDCMTKFile.file(atPath: folder + name)
    let declared = file.dataset.string(forTag: 0x0008_0005).map { String(cString: $0) }
    var texts: [UInt32: String] = [:]
    for tag: UInt32 in [0x0008_0005, 0x0008_0018, 0x0008_0020, 0x0008_0022, 0x0008_1030, 0x0008_103e, 0x0010_0010, 0x0010_0020, 0x0010_0030, 0x0010_0040,
                        0x0020_000d, 0x0020_000e] {
        texts[tag] = file.dataset.string(forTag: tag).map { DICOMCharacterSet.decoded([UInt8](Data(bytes: $0, count: strlen($0))), declaring: declared) }
    }
    return texts
}
/// Equal in their characters as written, not as Swift compares them.
func same(_ one: String?, _ other: String) -> Bool { one.map { Array($0.unicodeScalars) } == Array(other.unicodeScalars) }

let composed = "Jo\u{e3}o ombro.jpg", apart = "Joa\u{303}o ombro.jpg"

// Copied into the database, under a number.
let stored = try image("2173.jpg")
IndexedFileStudy.filed = filed(["name": apart, "patientID": apart, "patientUID": "JOAO OMBRO.JPG-JOAO OMBRO.JPG-", "studyInstanceUID": "2024.12.24"])
exporter.setSourceFile(stored)
var texts = try written("copied.dcm")
check(same(texts[0x0010_0010], composed) && same(texts[0x0010_0020], composed), "a copied image is of \(texts)")
check(texts[0x0008_0005] == "ISO_IR 192" && same(texts[0x0008_103e], "Série pós"), "a copied image declares \(texts)")
check(texts[0x0020_000d] != "2024.12.24", "the date in a name is taken for the UID of a study")

// The same, unified with a patient the database knows more of, in a study with a UID.
IndexedFileStudy.filed = filed(["name": "SILVA^ANA", "patientID": "77", "patientSex": "F", "dateOfBirth": day, "patientUID": "SILVA ANA-77-19600102",
                                "studyInstanceUID": "1.2.3"])
exporter.setSourceFile(stored)
texts = try written("unified.dcm")
check(texts[0x0010_0010] == "SILVA^ANA" && texts[0x0010_0020] == "77" && texts[0x0010_0030] == "19600102" && texts[0x0010_0040] == "F"
      && texts[0x0020_000d] == "1.2.3", "an image of a patient of the database is of \(texts)")

// The study of the image a viewer shows, when its file cannot tell the index.
let shown = IndexedFileStudy.filed
IndexedFileStudy.filed = nil
exporter.setSourceFile(stored)
exporter.indexedStudy = shown
check(try written("shown.dcm")[0x0010_0010] == "SILVA^ANA", "the study of the image shown is not used")

// In no database: what the file says, its accents composed.
exporter.setSourceFile(try image(apart))
texts = try written("linked.dcm")
check(same(texts[0x0010_0010], composed) && same(texts[0x0010_0020], composed) && texts[0x0008_0005] == "ISO_IR 192", "a linked image is of \(texts)")

// Without a source, what a plugin gives, in any script.
let given = DICOMExport()
given.metaDataDict?.addEntries(from: ["patientsName": "山田^太郎", "patientID": "Ж-1", "studyDescription": "Голова"])
given.setSeriesDescription("Série pós")
_ = pixels.withUnsafeMutableBufferPointer { given.setPixelData($0.baseAddress, samplesPerPixel: 1, bitsPerSample: 8, width: 4, height: 3) }
check(given.writeDCMFile(folder + "given.dcm") != nil, "an export without a source is not written")
let file = try IsiXDCMTKFile.file(atPath: folder + "given.dcm")
for (tag, text) in [(0x0010_0010, "山田^太郎"), (0x0010_0020, "Ж-1"), (0x0008_1030, "Голова"), (0x0008_103e, "Série pós"), (0x0008_0005, "ISO_IR 192")] as [(UInt32, String)] {
    let read = file.dataset.string(forTag: tag).map { String(cString: $0) }
    check(same(read, text), "a plugin's \(text) is written \(read ?? "-")")
}

// The images of one file, in no database.
let volume = try image("volume.nii"), day1 = "20010203"
exporter.setSourceFile(volume)
let first = try written("volume1.dcm")
exporter.setSourceFile(volume)
let second = try written("volume2.dcm")
check(first[0x0020_000d] == second[0x0020_000d] && first[0x0020_000e] == second[0x0020_000e] && first[0x0008_0018] != second[0x0008_0018],
      "two images of a volume are \(first) and \(second)")
check(first[0x0008_0020] == day1 && first[0x0008_0022] == day1 && first[0x0010_0030] == nil, "a volume without a birth date is dated \(first)")
exporter.setSourceFile(try image("another.nii"))
check(try written("another.dcm")[0x0020_000d] != first[0x0020_000d], "two files are of one study")

// The pictures of a folder, one study of the database.
IndexedFileStudy.filed = filed(["name": "scan001.jpg", "patientID": "scan001.jpg", "patientUID": "SCAN001.JPG-SCAN001.JPG-", "studyInstanceUID": "scan", "date": day])
var studies = Set<[String?]>()
for number in 1...3 {
    exporter.setSourceFile(try image("scan00\(number).jpg"))
    let texts = try written("scan\(number).dcm")
    studies.insert([texts[0x0020_000d], texts[0x0010_0010], texts[0x0010_0020], texts[0x0008_0020], texts[0x0020_000e]])
}
check(studies.count == 1 && studies.first?[0] != first[0x0020_000d], "the pictures of a folder are of \(studies)")

// Without a source: one study for one patient, and the UID a plugin gives.
@MainActor func study(_ name: String) throws -> String? {
    _ = pixels.withUnsafeMutableBufferPointer { given.setPixelData($0.baseAddress, samplesPerPixel: 1, bitsPerSample: 8, width: 4, height: 3) }
    guard given.writeDCMFile(folder + name) != nil else { return nil }
    let file = try IsiXDCMTKFile.file(atPath: folder + name)
    return file.dataset.string(forTag: 0x0020_000d).map { String(cString: $0) }
}
let made = try study("given2.dcm")
check(try made != nil && made == study("given3.dcm"), "two images without a source are of two studies")
given.metaDataDict?["patientID"] = "Ж-2"
check(try study("given4.dcm") != made, "the images of two patients are of one study")
given.metaDataDict?["studyUID"] = "1.2.840.99"
check(try study("given5.dcm") == "1.2.840.99", "the study a plugin gives is not kept")
exit(failed ? 1 : 0)
'''

assert 'indexedStudy = image?.series?.study.map { FiledStudy($0) }' in (ROOT / 'Horos/Sources/IndexedFileStudy.swift').read_text(), \
    'the viewers do not say the study of their image'
with tempfile.TemporaryDirectory(prefix='isix-export-non-dicom-') as folder:
    driver(build(Path(folder), DRIVER), folder)
    try:
        import pydicom
    except ImportError:
        pydicom = None
    if pydicom:
        for name, patient in [('copied', 'Jo\u00e3o ombro.jpg'), ('linked', 'Jo\u00e3o ombro.jpg'), ('given', '山田^太郎')]:
            read = pydicom.dcmread(Path(folder) / (name + '.dcm'))
            assert read.PatientName == patient and read.SeriesDescription == 'Série pós', '%s: %s, %s' % (name, read.PatientName, read.SeriesDescription)
    print('PASS: an image that is not DICOM is exported under the patient of its study, with texts in any script'
          + ('' if pydicom else ' (pydicom is not installed: read by the adapter alone)'))
