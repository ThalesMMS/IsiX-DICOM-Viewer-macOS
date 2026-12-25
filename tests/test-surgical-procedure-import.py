#!/usr/bin/env python3
"""CSV/SR surgical-log contract: preview, identity, idempotency, Basic Text SR."""
from pathlib import Path
import os
import struct
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402
source = root / 'Horos/Sources/SurgicalProcedureImport.swift'
if not source.is_file():
    raise SystemExit('FAIL: Horos/Sources/SurgicalProcedureImport.swift is missing')

code = r'''
import Foundation

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    if actual != expected { fail("\(message): \(actual) != \(expected)") }
}

/// What the reader takes from a report of these bytes.
func content(_ data: Data) -> SurgicalReportContent {
    let path = NSTemporaryDirectory() + "surgical-report-" + UUID().uuidString + ".dcm"
    defer { try? FileManager.default.removeItem(atPath: path) }
    do { try data.write(to: URL(fileURLWithPath: path)) } catch { fail("\(error)") }
    guard let content = SurgicalReportReader.content(ofFile: path) else { fail("the report is not read") }
    return content
}
func decode(_ data: Data) throws -> SurgicalProcedureRecord { try SurgicalProcedureImport.decodeBasicTextSR(content(data)) }

/// A report of the application written again, as an editor or another system
/// does: with other values in its header, with another record, with sequences of undefined length,
/// or in Implicit VR.
func rewritten(_ data: Data, header: [UInt32: String] = [:], record: String? = nil, undefined: Bool = false, implicit: Bool = false) -> Data {
    let bytes = [UInt8](data)
    func number(_ at: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
    func little(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(value >> (8 * $0) & 0xFF) } }
    func dataset(_ start: Int, _ end: Int, _ header: [UInt32: String]) -> [UInt8] {
        var made: [UInt8] = []
        var at = start
        while at < end {
            let tag = UInt32(number(at, 2) << 16 | number(at + 2, 2))
            let vr = String(decoding: bytes[at + 4..<at + 6], as: UTF8.self)
            let long = ["OB", "SQ", "UT"].contains(vr)
            let length = long ? number(at + 8, 4) : number(at + 6, 2)
            let from = at + (long ? 12 : 8)
            var value = Array(bytes[from..<from + length])
            if let other = header[tag] { value = Array(other.utf8) + (other.utf8.count % 2 == 1 ? [vr == "UI" ? 0 : 0x20] : []) }
            if let record, tag == 0x0040_A160, String(decoding: value, as: UTF8.self).contains("\"eventID\"") {
                value = Array(record.utf8) + (record.utf8.count % 2 == 1 ? [0x20] : [])
            }
            if implicit, tag == 0x0002_0010 { value = Array("1.2.840.10008.1.2\0".utf8) }
            var stated = value.count
            if vr == "SQ" {
                value = []
                var item = from
                while item < from + length {
                    let size = number(item + 4, 4)
                    let inside = dataset(item + 8, item + 8 + size, [:])
                    value += [0xFE, 0xFF, 0x00, 0xE0] + little(undefined ? 0xFFFF_FFFF : inside.count, 4) + inside
                    if undefined { value += [0xFE, 0xFF, 0x0D, 0xE0, 0, 0, 0, 0] }
                    item += 8 + size
                }
                if undefined { value += [0xFE, 0xFF, 0xDD, 0xE0, 0, 0, 0, 0] }
                stated = undefined ? 0xFFFF_FFFF : value.count
            }
            made += bytes[at..<at + 4]
            if implicit, tag >> 16 != 2 {
                made += little(stated, 4)
            } else {
                made += Array(vr.utf8) + (long ? [0, 0] + little(stated, 4) : little(stated, 2))
            }
            made += value
            at = from + length
        }
        return made
    }
    return Data(bytes[..<132] + dataset(132, bytes.count, header))
}

do {
    _ = try SurgicalProcedureImport.parseCSV("Foo,Bar\n1,2")
    fail("missing columns must throw")
} catch let error as SurgicalProcedureImportError {
    guard case .missingColumns(let columns) = error else { fail("wrong error \(error)") }
    if !columns.contains("Date") || !columns.contains("Operation") {
        fail("missing-column error must name Date and Operation, got \(columns)")
    }
} catch {
    fail("missing columns threw \(error)")
}

let quoted = [
    "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants",
    "21 Mar 2024,\"Test, Patient\",001234,Endoscopic surgery,\"line1\nline2\",\"Result: \"\"benign\"\"\",,Assistant",
].joined(separator: "\n")
let table = try SurgicalProcedureImport.parseCSV(quoted)
expect(table.rows.count, 1, "one data row")
expect(table.rows[0].name, "Test, Patient", "quoted comma in name")
expect(table.rows[0].patientID, "001234", "quoted id")
expect(table.rows[0].operation, "Endoscopic surgery", "operation")
expect(table.rows[0].diagnosis, "line1\nline2", "multiline diagnosis")
expect(table.rows[0].results, "Result: \"benign\"", "escaped quotes")
expect(table.rows[0].assistants, "Assistant", "assistants")
if table.rows[0].procedureDate == nil { fail("21 Mar 2024 must parse") }

let header = "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants"
for ending in ["\r\n", "\r", "\n"] {
    let body = [
        header,
        "2026-01-01,\"Test, One\",A,Alpha,\"line 1\(ending)line 2\",\"Test \"\"one\"\"\",Optic,Assistant A",
        "2026-01-02,Test Two,B,Beta,\"part1\r\npart2\",Other,,Assistant B",
        "",
    ].joined(separator: ending)
    let records = try SurgicalProcedureImport.parseCSV(body).rows
    expect(records.map(\.patientID), ["A", "B"], "two complete records with \(ending.debugDescription)")
    expect(records.map(\.sourceRow), [2, 3], "logical row numbers")
    expect(records.map(\.assistants), ["Assistant A", "Assistant B"], "final column")
    expect(records.map(\.diagnosis), ["line 1\(ending)line 2", "part1\r\npart2"], "literal quoted line endings")
    expect(records[0].name, "Test, One", "comma in quoted name")
    expect(records[0].results, "Test \"one\"", "doubled quotes")
}
for invalid in ["\"never closed", "\"closed\"extra", "unquoted\"value"] {
    do {
        _ = try SurgicalProcedureImport.parseCSV(header + "\r\n2026-01-01," + invalid + ",A,Alpha,,,,\r\n")
        fail("invalid CSV quoting must be rejected")
    } catch SurgicalProcedureImportError.invalidFile { }
}

// Spreadsheets separate the columns with a comma, a semicolon or a tab, and
// some write no Unicode: the same table is the same rows.
let accentedCells = [
    ["Date", "Name", "ID", "Operation", "Diagnosis", "Results", "Optics", "Assistants"],
    ["2024-03-21", "\"Concei\u{E7}\u{E3}o, Jo\u{E3}o\"", "42", "Nefrectomia \u{E0} esquerda", "\"one; two, three\tfour\"", "", "0,5", "Zo\u{EB}"],
]
let plainRows = try SurgicalProcedureImport.parseCSV(
    accentedCells.map { $0.joined(separator: ",") }.joined(separator: "\n").replacingOccurrences(of: ",0,5,", with: ",\"0,5\",")).rows
expect(plainRows.count, 1, "the comma-separated table has its row")
expect(plainRows[0].optics, "0,5", "the decimal comma")
expect(plainRows[0].name, "Concei\u{E7}\u{E3}o, Jo\u{E3}o", "the accented name")
for separator in [",", ";", "\t"] {
    var text = accentedCells.map { $0.joined(separator: separator) }.joined(separator: "\r\n")
    if separator == "," { text = text.replacingOccurrences(of: ",0,5,", with: ",\"0,5\",") }
    for encoding in [String.Encoding.utf8, .windowsCP1252] {
        let read = try SurgicalProcedureImport.logText(of: text.data(using: encoding)!)
        expect(try SurgicalProcedureImport.parseCSV(read).rows, plainRows, "the rows of a table separated by \(separator.debugDescription) in \(encoding)")
    }
}
// The dates with slashes are read in the order the whole column says.
func dated(_ dates: [String], _ order: SurgicalDateOrder? = nil) throws -> SurgicalProcedureTable {
    try SurgicalProcedureImport.parseCSV(([header] + dates.map { "\"\($0)\",Test,A,Alpha,,,," }).joined(separator: "\n"), dateOrder: order)
}
func days(_ dates: [String], _ order: SurgicalDateOrder? = nil) throws -> [Date?] { try dated(dates, order).rows.map(\.procedureDate) }
func iso(_ dates: String...) -> [Date?] { dates.map { SurgicalProcedureImport.date(from: $0) } }
expect(try days(["05/04/2024", "13/04/2024"]), iso("2024-04-05", "2024-04-13"), "a day after the 12th makes the column day/month")
expect(try days(["05/04/2024", "04/13/2024"]), iso("2024-05-04", "2024-04-13"), "or month/day when it comes second")
expect(try dated(["2024-01-02", "05/04/2024", "13/04/2024"]).dateExample?.sourceRow, 3, "the example is a date that could be another day")
do {
    _ = try dated(["05/04/2024", "07/07/2024"])
    fail("a log with only ambiguous dates must ask for their order")
} catch SurgicalProcedureImportError.ambiguousDates(let example) {
    expect(example, "05/04/2024", "the date to ask about")
}
expect(try days(["05/04/2024"], .dayFirst), iso("2024-04-05"), "the answer day/month")
expect(try days(["05/04/2024"], .monthFirst), iso("2024-05-04"), "the answer month/day")
expect(try days(["07/07/2024"]), iso("2024-07-07"), "a date alike both ways asks nothing")
do {
    _ = try dated(["05/04/2024", "13/04/2024", "04/13/2024"], .dayFirst)
    fail("a log that mixes the two orders must be refused")
} catch SurgicalProcedureImportError.mixedDates(let dayFirst, let monthFirst) {
    expect([dayFirst, monthFirst], [[3], [4]], "the rows of each order")
}
expect(try days(["05.04.2024", "2024-04-05", "Apr 5, 2024", "5 Apr 2024", "5-Apr-2024", "99/99/2024"]),
       iso("2024-04-05", "2024-04-05", "2024-04-05", "2024-04-05", "2024-04-05") + [nil], "the forms with one reading")
expect(SurgicalDateOrder.usual(in: Locale(identifier: "pt_BR")), .dayFirst, "the order suggested in Brazil")
expect(SurgicalDateOrder.usual(in: Locale(identifier: "en_US")), .monthFirst, "and in the United States")

// A blank line counts: the number is the row a spreadsheet shows.
expect(try SurgicalProcedureImport.parseCSV(header + "\n\n2026-01-01,Test,A,Alpha,,,,\n").rows.map(\.sourceRow), [3], "the row of the file")

let patients = [
    SurgicalProcedurePatient(name: "Test, Patient", patientID: "001234",
        patientUID: "TEST-001234-19700101", birthDate: SurgicalProcedureImport.date(from: "1970-01-01"),
        studyInstanceUID: "1.2.3.study-a"),
    SurgicalProcedurePatient(name: "Other Person", patientID: "999",
        patientUID: "OTHER-999-", birthDate: nil, studyInstanceUID: "1.2.3.study-b"),
]

var store: [SurgicalProcedureRecord] = []
let preview = SurgicalProcedureImport.preview(table: table, patients: patients, existing: store)
expect(preview.rows.count, 1, "preview one row")
expect(preview.rows[0].action, .add, "new row is add")
expect(store.isEmpty, true, "preview must not write")
expect(preview.changes.count, 1, "add is a change")
expect(store.isEmpty, true, "cancelled preview must not commit")

let first = try SurgicalProcedureImport.commit(preview, into: &store, now: Date(timeIntervalSince1970: 1_700_000_000))
expect(first.inserted, 1, "first commit inserts")
expect(store.count, 1, "store gained a record")
let originalEventID = store[0].eventID
expect(store[0].operation, "Endoscopic surgery", "operation stored")
expect(store[0].anchorStudyInstanceUID, "1.2.3.study-a", "matched study")

let again = SurgicalProcedureImport.preview(table: table, patients: patients, existing: store)
expect(again.rows[0].action, .unchanged, "identical reimport is unchanged")
expect(again.changes.isEmpty, true, "unchanged is not a change")
_ = try SurgicalProcedureImport.commit(again, into: &store, now: Date(timeIntervalSince1970: 1_700_000_100))
expect(store.count, 1, "reimport must not duplicate the SR")
expect(store[0].eventID, originalEventID, "event identity is stable")

let updatedCSV = "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants\n"
    + "2024-03-21,\"Test, Patient\",001234,Endoscopic surgery,Updated diagnosis,\"Result: \"\"benign\"\"\",,Assistant\n"
let updatedTable = try SurgicalProcedureImport.parseCSV(updatedCSV)
expect(updatedTable.rows[0].results, table.rows[0].results, "only the diagnosis changed")
let updatePreview = SurgicalProcedureImport.preview(table: updatedTable, patients: patients, existing: store)
expect(updatePreview.rows[0].action, .update, "material field change is update")
let updated = try SurgicalProcedureImport.commit(updatePreview, into: &store, now: Date(timeIntervalSince1970: 1_700_000_200))
expect(updated.updated, 1, "update count")
expect(store.count, 1, "update does not add a second SR")
expect(store[0].eventID, originalEventID, "update keeps SOP identity")
expect(store[0].diagnosis, "Updated diagnosis", "diagnosis updated")

let moved = try SurgicalProcedureImport.parseCSV(updatedCSV, sourcePath: "/tmp/other.csv")
let provenance = SurgicalProcedureImport.preview(table: moved, patients: patients, existing: store)
expect(provenance.rows[0].action, .unchanged, "source path is provenance, not a material field")

let similar = try SurgicalProcedureImport.parseCSV(
    "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants\n2024-03-21,Test Patient,555555,Craniotomy,,,,\n")
let similarPreview = SurgicalProcedureImport.preview(table: similar, patients: patients, existing: [])
expect(similarPreview.rows[0].action, .skipped, "different ID is not a name-similarity merge")
if !similarPreview.rows[0].details.lowercased().contains("id") {
    fail("skip reason must mention the identifier, got \(similarPreview.rows[0].details)")
}

let twins = [
    SurgicalProcedurePatient(name: "Alpha One", patientID: "SHARED",
        patientUID: "A-SHARED-19800101", birthDate: SurgicalProcedureImport.date(from: "1980-01-01"),
        studyInstanceUID: "1.2.3.a"),
    SurgicalProcedurePatient(name: "Beta Two", patientID: "SHARED",
        patientUID: "B-SHARED-19900101", birthDate: SurgicalProcedureImport.date(from: "1990-01-01"),
        studyInstanceUID: "1.2.3.b"),
]
let ambiguous = try SurgicalProcedureImport.parseCSV(
    "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants\n2024-01-01,Someone,SHARED,Bypass,,,,\n")
let review = SurgicalProcedureImport.preview(table: ambiguous, patients: twins, existing: [])
expect(review.rows[0].action, .review, "ambiguous identity needs confirmation")
expect(review.changes.isEmpty, true, "review is not committed until confirmed")
expect(review.rows[0].candidates.map(\.name), ["Alpha One", "Beta Two"], "the people the row can be about")
let confirmed = review.confirming(row: review.rows[0].row, as: twins[0])
expect(confirmed.rows[0].action, .add, "confirmed ambiguous row becomes add")
expect(confirmed.changes.count, 1, "confirmed review is a change")
expect(confirmed.confirming(row: review.rows[0].row, as: nil), review, "the choice can be taken back")
expect(review.confirming(row: review.rows[0].row, as: patients[0]), review, "nobody else can be chosen")

// Two procedures alike in review, confirmed one at a time, are two records; the
// same file confirmed again finds them, and writes nothing.
let alike = try SurgicalProcedureImport.parseCSV(
    header + "\n2024-01-01,Someone,SHARED,Bypass,First,,,\n2024-01-01,Someone,SHARED,Bypass,Second,,,\n")
func bothConfirmed(_ existing: [SurgicalProcedureRecord]) -> SurgicalProcedurePreview {
    SurgicalProcedureImport.preview(table: alike, patients: twins, existing: existing)
        .confirming(row: 2, as: twins[0]).confirming(row: 3, as: twins[0])
}
var alikeStore: [SurgicalProcedureRecord] = []
expect(try SurgicalProcedureImport.commit(bothConfirmed([]), into: &alikeStore, now: Date(timeIntervalSince1970: 1_700_000_000)).inserted, 2,
       "two procedures confirmed are two records")
expect(bothConfirmed(alikeStore).rows.map(\.action), [.unchanged, .unchanged], "the same file confirmed again is unchanged")
_ = try SurgicalProcedureImport.commit(bothConfirmed(alikeStore), into: &alikeStore, now: Date(timeIntervalSince1970: 1_700_000_100))
expect(alikeStore.count, 2, "and adds no record")

let historical = [
    SurgicalProcedurePatient(name: "Ruth Anderson", patientID: "NEW-ID",
        patientUID: "ANDERSON-1008254730-19500101",
        birthDate: SurgicalProcedureImport.date(from: "1950-01-01"),
        studyInstanceUID: "1.2.3.hist"),
]
let histCSV = try SurgicalProcedureImport.parseCSV(
    "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants\n2007-02-14,\"Anderson, Ruth\",1008254730,RF Crani Planum Meningioma,,,,\n")
let histPreview = SurgicalProcedureImport.preview(table: histCSV, patients: historical, existing: [])
expect(histPreview.rows[0].action, .add, "historical ID inside patientUID must match")

// The ID of a study is mostly the one in its patient UID too, and is still one
// study; another one that had the ID before is found with it.
let kept = SurgicalProcedurePatient(name: "Ruth Anderson", patientID: "1008254730", patientUID: "ANDERSON-1008254730-19500101",
                                    birthDate: SurgicalProcedureImport.date(from: "1950-01-01"), studyInstanceUID: "1.2.3.kept")
let alone = SurgicalProcedureImport.preview(table: histCSV, patients: [kept], existing: []).rows[0]
expect(alone.action, .add, "the same ID, current and historical")
expect(alone.record?.anchorStudyInstanceUID, "1.2.3.kept", "and the study it belongs to")
let homonym = SurgicalProcedurePatient(name: "Ruth Anderson", patientID: "NEW-ID", patientUID: "ANDERSON-1008254730-19610101",
                                       birthDate: SurgicalProcedureImport.date(from: "1961-01-01"), studyInstanceUID: "1.2.3.homonym")
for people in [[kept, homonym], [homonym, kept]] {
    let both = SurgicalProcedureImport.preview(table: histCSV, patients: people, existing: []).rows[0]
    expect(both.action, .review, "two people with one ID, one of them formerly")
    expect(both.candidates, [kept, homonym], "each is offered once")
}

// The log of a year in a large database. The studies are gone through once, not
// for each line, which took most of a minute: the bound leaves room for a slow Mac.
let manyStudies = (0..<20_000).map { index in
    SurgicalProcedurePatient(name: "Família\(index % 9000)^José", patientID: "id-\(index % 9000)", patientUID: "FAMILIA-ID-\(index % 9000)-19500101",
                             birthDate: nil, studyInstanceUID: "1.2.3.\(index)")
}
let yearLog = try SurgicalProcedureImport.parseCSV(header + "\n" + (0..<1000).map { line in
    "2024-03-21,\"Familia\(line * 7), Jose\",\(line % 10 == 0 ? "" : "ID\(line * 7)"),Craniotomy \(line),,,,\n"
}.joined())
let started = Date()
let yearPreview = SurgicalProcedureImport.preview(table: yearLog, patients: manyStudies, existing: [])
let took = Date().timeIntervalSince(started)
expect(yearPreview.rows.filter { $0.action == .add }.count, 1000, "every line finds its patient")
if took > 10 { fail("the preview of 1000 lines in 20,000 studies took \(took) s") }
print(String(format: "the preview of 1000 lines in 20,000 studies took %.2f s", took))

let invalid = try SurgicalProcedureImport.parseCSV(
    "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants\n"
    + "not-a-date,Test Patient,001234,Endoscopic surgery,,,,\n"
    + ",Test Patient,001234,,,,,\n"
    + "2024-03-21,,001234,Endoscopic surgery,,,,\n")
let skipped = SurgicalProcedureImport.preview(table: invalid, patients: patients, existing: [])
expect(skipped.rows.allSatisfy { $0.action == .skipped }, true, "invalid rows are skipped")
expect(skipped.changes.isEmpty, true, "skipped rows are not changes")

let numbers = SurgicalProcedureImport.diagnoseSource(
    at: URL(fileURLWithPath: "/tmp/log.numbers"),
    numbersAvailable: false,
    appleEventsAuthorized: false)
expect(numbers.kind, .numbersMissing, "Numbers absent")
expect(numbers.errorNumber, SurgicalProcedureImport.numbersMissingErrorNumber, "Numbers-missing uses kLSApplicationNotFoundErr")
if !numbers.message.lowercased().contains("csv") { fail("Numbers-missing must offer CSV: \(numbers.message)") }
if !numbers.message.contains("-10814") { fail("Numbers-missing must include error -10814: \(numbers.message)") }

let denied = SurgicalProcedureImport.diagnoseSource(
    at: URL(fileURLWithPath: "/tmp/log.numbers"),
    numbersAvailable: true,
    appleEventsAuthorized: false)
expect(denied.kind, .appleEventsDenied, "Apple Events denied")
expect(denied.errorNumber, -1743, "denied uses errAEEventNotPermitted")
if !denied.message.lowercased().contains("csv") { fail("denied automation must offer CSV: \(denied.message)") }
if !denied.message.contains("-1743") { fail("denied automation must include error -1743: \(denied.message)") }
if !denied.message.contains("Automation") { fail("denied automation must name Automation: \(denied.message)") }

let consent = SurgicalProcedureImport.diagnoseSource(
    at: URL(fileURLWithPath: "/tmp/log.numbers"),
    numbersAvailable: true,
    automationStatus: -1744)
expect(consent.kind, .appleEventsDenied, "consent-required is a denial")
expect(consent.errorNumber, -1744, "consent uses errAEEventWouldRequireUserConsent")
if !consent.message.contains("-1744") { fail("consent-required must include error -1744: \(consent.message)") }

for (name, read) in [("log.csv", true), ("LOG.CSV", true), ("log.txt", true), ("log", true),
                     ("log.numbers", false), ("log.xlsx", false), ("log.csv.numbers", false)] {
    expect(SurgicalProcedureImport.isDelimitedTextLog(at: URL(fileURLWithPath: "/tmp/" + name)), read,
           "delimited text is told by the extension alone: \(name)")
}

do {
    _ = try SurgicalProcedureImport.parseCSV("")
    fail("empty file must throw")
} catch let error as SurgicalProcedureImportError {
    guard case .invalidFile = error else { fail("empty file should be invalid, got \(error)") }
} catch {
    fail("empty file threw \(error)")
}

let srData = try SurgicalProcedureImport.encodeBasicTextSR(store[0])
if srData.count < 256 { fail("SR file is too small") }
let preamble = String(data: srData.subdata(in: 128..<132), encoding: .ascii)
expect(preamble, "DICM", "DICOM preamble")
expect(SurgicalProcedureImport.isSurgicalProcedureSR(content(srData)), true, "surgical SR discriminator")
expect(SurgicalProcedureImport.isStructuredReport(sopClassUID: SurgicalProcedureImport.basicTextSRSOPClassUID), true, "Basic Text SR is an SR")
expect(SurgicalProcedureImport.isStructuredReport(sopClassUID: "1.2.840.10008.5.1.4.1.1.88.33"), true, "third-party Comprehensive SR stays an SR")
expect(SurgicalProcedureImport.isSurgicalProcedureSR(sopClassUID: SurgicalProcedureImport.basicTextSRSOPClassUID,
    seriesDescription: "Some vendor report"), false, "third-party Basic Text SR is not a surgical log")
expect(SurgicalProcedureImport.isSurgicalProcedureSR(sopClassUID: SurgicalProcedureImport.basicTextSRSOPClassUID,
    seriesDescription: SurgicalProcedureImport.surgicalSeriesDescription), true, "our series description")

let decoded = try decode(srData)
expect(decoded.eventID, store[0].eventID, "SR round-trip eventID")
expect(decoded.operation, store[0].operation, "SR round-trip operation")
expect(decoded.diagnosis, store[0].diagnosis, "SR round-trip diagnosis")
expect(decoded.matchedPatientID, store[0].matchedPatientID, "SR round-trip patient ID")
expect(decoded.sopClassUID, SurgicalProcedureImport.basicTextSRSOPClassUID, "Basic Text SR SOP Class")
expect(decoded.modality, "SR", "DICOM modality remains SR")
if decoded.sopInstanceUID.isEmpty { fail("SOP Instance UID missing") }

let foreign = try SurgicalProcedureImport.encodeGenericStructuredReport(
    sopClassUID: "1.2.840.10008.5.1.4.1.1.88.33",
    seriesDescription: "Vendor Comprehensive SR",
    text: "Unrelated findings")
expect(SurgicalProcedureImport.isStructuredReport(sopClassUID: "1.2.840.10008.5.1.4.1.1.88.33"), true, "foreign SR class")
expect(SurgicalProcedureImport.isSurgicalProcedureSR(content(foreign)), false, "foreign SR must stay visible as a normal SR, not a surgical log")

let secondCSV = try SurgicalProcedureImport.parseCSV(
    "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants\n"
    + "2023-01-02,\"Test, Patient\",001234,Earlier shunt,,,,\n")
let secondPreview = SurgicalProcedureImport.preview(table: secondCSV, patients: patients, existing: [])
var secondStore: [SurgicalProcedureRecord] = []
_ = try SurgicalProcedureImport.commit(secondPreview, into: &secondStore, now: Date(timeIntervalSince1970: 1_600_000_000))
let mixed = SurgicalProcedureImport.timeline(surgical: store + secondStore)
expect(mixed.count, 2, "timeline indexes surgical events only")
expect(mixed[0].displayModality, "SURG", "timeline does not present surgery as an image")
expect(mixed[0].dicomModality, "SR", "the backing object remains SR")
expect(mixed[0].operation, "Endoscopic surgery", "newest procedure first")
expect(mixed[1].operation, "Earlier shunt", "older procedure follows")
expect(mixed.contains(where: { $0.operation.contains("Unrelated") }), false, "third-party SR stays off the surgical timeline")
expect(mixed[0].displayValue(forColumn: "modality"), "SURG", "display column is SURG")
expect(mixed[0].displayValue(forColumn: "numberOfImages"), "0", "timeline is not an image series")
if mixed[0].displayTitle.contains("Endoscopic surgery") == false {
    fail("display title must show the operation")
}
if mixed[0].detailsHTML().contains("Endoscopic surgery") == false {
    fail("details HTML must show the operation")
}

// A reimport: the record found again in the file the session wrote, the way the
// browser hands it over, is unchanged, and nothing is written.
let sessionFolder = NSTemporaryDirectory() + "surgical-session-" + UUID().uuidString
try FileManager.default.createDirectory(atPath: sessionFolder, withIntermediateDirectories: true)
let logPath = sessionFolder + "/log.csv"
try quoted.write(toFile: logPath, atomically: true, encoding: .utf8)
let rows: [[AnyHashable: Any]] = [
    ["name": "Test, Patient", "patientID": "001234", "patientUID": "TEST-001234-19700101",
     "studyInstanceUID": "1.2.3.study-a", "dateOfBirth": SurgicalProcedureImport.date(from: "1970-01-01")!],
]
let firstImport = SurgicalProcedureImportSession()
try firstImport.prepareCSV(atPath: logPath, patients: rows, existingPaths: [])
expect(firstImport.changeCount, 1, "the first import writes the record")
let firstFiles = try firstImport.commit(toDirectory: sessionFolder + "/first")
expect(firstFiles.count, 1, "one report for one record")

let found = SurgicalProcedureImportSession()
try found.prepareCSV(atPath: logPath, patients: rows, existingPaths: firstFiles)
expect(found.changeCount, 0, "the same log finds its record and writes nothing")
if found.summary.contains("unchanged 1") == false { fail("the reimport must say unchanged: \(found.summary)") }

// The UIDs come from the event, not from the import: a report that was not found
// again, because its file is out of reach, still has the same instance, which
// the index then updates instead of adding a second one.
let lost = SurgicalProcedureImportSession()
try lost.prepareCSV(atPath: logPath, patients: rows, existingPaths: [sessionFolder + "/gone.dcm"])
expect(lost.changeCount, 1, "a report out of reach is written again")
let secondFiles = try lost.commit(toDirectory: sessionFolder + "/second")
let firstRecord = try decode(Data(contentsOf: URL(fileURLWithPath: firstFiles[0])))
let secondRecord = try decode(Data(contentsOf: URL(fileURLWithPath: secondFiles[0])))
expect(secondRecord.sopInstanceUID, firstRecord.sopInstanceUID, "SOP Instance UID is stable across imports")
expect(secondRecord.seriesInstanceUID, firstRecord.seriesInstanceUID, "Series Instance UID is stable across imports")
expect(secondRecord.studyInstanceUID, firstRecord.studyInstanceUID, "Study Instance UID is stable across imports")

// The studies of the database come in no order: the same person's studies, one
// with a birth date and one without, must give the same identity either way.
let withBirth = SurgicalProcedurePatient(name: "Test, Patient", patientID: "001234",
    patientUID: "TEST-001234-19700101", birthDate: SurgicalProcedureImport.date(from: "1970-01-01"),
    studyInstanceUID: "1.2.3.study-a")
let withoutBirth = SurgicalProcedurePatient(name: "Test, Patient", patientID: "001234",
    patientUID: "TEST-001234-", birthDate: nil, studyInstanceUID: "1.2.3.study-c")
let oneWay = SurgicalProcedureImport.preview(table: table, patients: [withBirth, withoutBirth], existing: [])
let otherWay = SurgicalProcedureImport.preview(table: table, patients: [withoutBirth, withBirth], existing: [])
expect(oneWay.rows[0].record?.eventID, otherWay.rows[0].record?.eventID, "the order of the studies does not change the event")

// Without a birth date the identity holds the ID of the chosen study, so the
// choice among studies alike must not depend on their order either: two IDs
// under one patient UID, and two UIDs reached by the name alone.
let noID = try SurgicalProcedureImport.parseCSV(
    "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants\n"
    + "2024-03-21,\"Test, Patient\",,Endoscopic surgery,,,,\n")
func eventIDs(_ first: SurgicalProcedurePatient, _ second: SurgicalProcedurePatient, _ log: SurgicalProcedureTable) -> (String?, String?) {
    (SurgicalProcedureImport.preview(table: log, patients: [first, second], existing: []).rows[0].record?.eventID,
     SurgicalProcedureImport.preview(table: log, patients: [second, first], existing: []).rows[0].record?.eventID)
}
let sameUID = (SurgicalProcedurePatient(name: "Test, Patient", patientID: "001234", patientUID: "TEST-001234-19700101",
                                        birthDate: nil, studyInstanceUID: "1.2.3.study-b"),
               SurgicalProcedurePatient(name: "Test, Patient", patientID: "NEW-9", patientUID: "TEST-001234-19700101",
                                        birthDate: nil, studyInstanceUID: "1.2.3.study-a"))
let sameUIDEvents = eventIDs(sameUID.0, sameUID.1, table)
expect(sameUIDEvents.0, sameUIDEvents.1, "the Study Instance UID settles a tie of patient UIDs")
let byName = (SurgicalProcedurePatient(name: "Test, Patient", patientID: "001234", patientUID: "TEST PATIENT-001234-",
                                       birthDate: nil, studyInstanceUID: "1.2.3.study-a"),
              SurgicalProcedurePatient(name: "Test, Patient", patientID: "NEW-9", patientUID: "TEST PATIENT-NEW-9-",
                                       birthDate: nil, studyInstanceUID: "1.2.3.study-a"))
for people in [[byName.0, byName.1], [byName.1, byName.0]] {
    let homonyms = SurgicalProcedureImport.preview(table: noID, patients: people, existing: [])
    expect(homonyms.rows[0].action, .review, "a name alone does not choose between two people")
    expect(homonyms.rows[0].candidates, [byName.0, byName.1], "and the row offers both, in one order")
}
let renumbered = (byName.0, SurgicalProcedurePatient(name: "Test, Patient", patientID: "001234", patientUID: "TEST PATIENT-001234-19700101",
                                                     birthDate: nil, studyInstanceUID: "1.2.3.study-c"))
let renumberedEvents = eventIDs(renumbered.0, renumbered.1, noID)
if renumberedEvents.0 == nil { fail("one ID is one person, found by name") }
expect(renumberedEvents.0, renumberedEvents.1, "the patient UID settles the choice among studies found by name")

// An ID with a digit changed is somebody else's: only a name with a word in
// common goes in without asking, and the preview says that it differs.
func named(_ log: String, _ patient: String) throws -> SurgicalProcedurePreview {
    let person = SurgicalProcedurePatient(name: patient, patientID: "10243", patientUID: "P-10243-", birthDate: nil, studyInstanceUID: "1.2.3.person")
    return SurgicalProcedureImport.preview(table: try SurgicalProcedureImport.parseCSV(header + "\n2024-03-21,\"\(log)\",10243,Craniotomia,,,,\n"),
                                           patients: [person], existing: [])
}
for (log, patient) in [("Maria Souza", "PEREIRA^JOAO"), ("Maria da Silva", "Jo\u{E3}o da Costa"), ("Souza M", "Pereira M")] {
    let other = try named(log, patient)
    expect(other.rows[0].action, .review, "\(log) is not \(patient)")
    expect(other.changes.isEmpty, true, "and nothing is written")
    expect(other.rowsToCheck, [2], "the row is named")
    expect(other.confirming(row: 2, as: other.rows[0].candidates.first).rows[0].action, .add, "unless the person says so")
}
for (log, patient, differs) in [("Anderson, Ruth", "Ruth Anderson", false), ("Jo\u{E3}o Pereira", "PEREIRA^JOAO", false),
                                ("Maria Souza", "Maria Souza", false), ("Maria Souza Lima", "Maria Souza", true),
                                ("Ana Lima", "Souza^Ana", true)] {
    let same = try named(log, patient)
    expect(same.rows[0].action, .add, "\(log) is \(patient)")
    expect(same.rowsToCheck, differs ? [2] : [], "whether \(log) differs from \(patient) is said")
    expect(same.rows[0].details.contains(log), differs, "with the name in the log")
}

// The report has the name of the study with its components, and the preview shows it as the study list does.
// The event is the one that a report written without them has.
let components = try named("Maria Souza", "SOUZA^MARIA"), spaced = try named("Maria Souza", "Souza Maria")
let withComponents = components.changes[0].record!
expect(try decode(SurgicalProcedureImport.encodeBasicTextSR(withComponents)).matchedPatientName, "SOUZA^MARIA", "the name in the report")
expect(components.rows[0].patientText, "SOUZA MARIA (10243)", "the name in the preview")
expect(withComponents.eventID, spaced.changes[0].record?.eventID, "the event of a report written before")

// A study that arrives later changes the chosen patient, and with it the event
// made from the same line of the log. The patient ID finds the record filed
// before, with its UIDs, so the same log adds nothing.
let noBirthStudy = SurgicalProcedurePatient(name: "Test, Patient", patientID: "001234",
    patientUID: "TEST-001234-", birthDate: nil, studyInstanceUID: "1.2.3.study-c")
let firstFiled = SurgicalProcedureImport.preview(table: table, patients: [noBirthStudy], existing: [])
var filedStore: [SurgicalProcedureRecord] = []
_ = try SurgicalProcedureImport.commit(firstFiled, into: &filedStore, now: Date(timeIntervalSince1970: 1_700_000_000))
let filed = try decode(SurgicalProcedureImport.encodeBasicTextSR(filedStore[0]))
let grown = SurgicalProcedureImport.preview(table: table, patients: [noBirthStudy, withBirth], existing: [filed])
expect(grown.rows[0].action, .unchanged, "a study with a birth date does not add the procedure again")
expect(grown.changes.count, 0, "nothing is written")
let grownCorrected = SurgicalProcedureImport.preview(table: updatedTable, patients: [noBirthStudy, withBirth], existing: [filed])
expect(grownCorrected.rows[0].action, .update, "a changed line updates the record filed before")
expect(grownCorrected.rows[0].record?.eventID, filed.eventID, "the update keeps the event")
expect(grownCorrected.rows[0].record?.patientKey, filed.patientKey, "the update keeps the patient key")
expect(grownCorrected.rows[0].record?.sopInstanceUID, filed.sopInstanceUID, "the update keeps the SOP Instance UID")
expect(grownCorrected.rows[0].record?.studyInstanceUID, filed.studyInstanceUID, "the update keeps the Study Instance UID")
var grownStore = grownCorrected.existing
_ = try SurgicalProcedureImport.commit(grownCorrected, into: &grownStore, now: Date(timeIntervalSince1970: 1_700_000_200))
expect(grownStore.count, 1, "the update replaces the record filed before")

// The second of two procedures of a day finds the second record, not the first.
let sameDay = try SurgicalProcedureImport.parseCSV(
    "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants\n"
    + "2024-03-21,\"Test, Patient\",001234,Endoscopic surgery,First,,,\n"
    + "2024-03-21,\"Test, Patient\",001234,Endoscopic surgery,Second,,,\n")
var sameDayStore: [SurgicalProcedureRecord] = []
_ = try SurgicalProcedureImport.commit(SurgicalProcedureImport.preview(table: sameDay, patients: [noBirthStudy], existing: []),
                                       into: &sameDayStore, now: Date(timeIntervalSince1970: 1_700_000_000))
expect(sameDayStore.count, 2, "two procedures on one day")
let sameDayAgain = SurgicalProcedureImport.preview(table: sameDay, patients: [noBirthStudy, withBirth], existing: sameDayStore)
expect(sameDayAgain.rows.map(\.action), [.unchanged, .unchanged], "each line finds its own record")

// An ID is what says it is the same person: a name alone, or a birth date that
// disagrees, never takes over another patient's record.
let otherPerson = SurgicalProcedurePatient(name: "Test, Patient", patientID: "777",
    patientUID: "TEST-777-19800202", birthDate: SurgicalProcedureImport.date(from: "1980-02-02"),
    studyInstanceUID: "1.2.3.study-d")
let otherLog = try SurgicalProcedureImport.parseCSV(
    "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants\n"
    + "2024-03-21,\"Test, Patient\",777,Endoscopic surgery,,,,\n")
expect(SurgicalProcedureImport.preview(table: otherLog, patients: [noBirthStudy, otherPerson], existing: [filed]).rows[0].action,
       .add, "the same name under another ID is another person")
var bornElsewhere = filed
bornElsewhere.matchedBirthDate = SurgicalProcedureImport.date(from: "1980-02-02")
expect(SurgicalProcedureImport.preview(table: table, patients: [withBirth], existing: [bornElsewhere]).rows[0].action,
       .add, "birth dates that disagree say it is another person")

// The same report can be indexed twice, under two patients: the latest one
// counts, and the preview must not stop on the repeated event.
var older = store[0]
older.diagnosis = "Older diagnosis"
older.updatedAt = store[0].updatedAt.addingTimeInterval(-100)
let twice = SurgicalProcedureImport.preview(table: updatedTable, patients: patients, existing: [older, store[0]])
expect(twice.existing.count, 1, "one record for each event")
expect(twice.rows[0].action, .unchanged, "the record updated last is the one compared")
expect(SurgicalProcedureImport.preview(table: updatedTable, patients: patients, existing: [store[0], older]).rows[0].action,
       .unchanged, "the record updated last is the one compared, whichever comes first")
var twiceStore = twice.existing
_ = try SurgicalProcedureImport.commit(twice, into: &twiceStore, now: Date(timeIntervalSince1970: 1_700_000_300))
expect(twiceStore.count, 1, "the commit keeps one record")

// The timeline counts the same record: one event, with the text updated last,
// whatever the order of the paths.
var newest = try decode(srData)
newest.diagnosis = "Newest diagnosis"
newest.updatedAt = decoded.updatedAt.addingTimeInterval(100)
let reports = sessionFolder + "/reports"
try FileManager.default.createDirectory(atPath: reports, withIntermediateDirectories: true)
let newestPath = reports + "/newest.dcm", stalePath = reports + "/stale.dcm"
try SurgicalProcedureImport.encodeBasicTextSR(newest).write(to: URL(fileURLWithPath: newestPath))
try srData.write(to: URL(fileURLWithPath: stalePath))
for order in [[stalePath, newestPath], [newestPath, stalePath]] {
    let events = SurgicalProcedureImport.timelineEvents(fromSRPaths: order)
    expect(events.count, 1, "a report indexed twice is one event")
    expect(events.first?["diagnosis"] as? String, "Newest diagnosis", "the timeline shows the text updated last")
}

// A report is read again when its file changes, and gone when its file is.
var rewritten = newest
rewritten.diagnosis = "Rewritten diagnosis"
try SurgicalProcedureImport.encodeBasicTextSR(rewritten).write(to: URL(fileURLWithPath: newestPath))
try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: newestPath)
expect(SurgicalProcedureImport.timelineEvents(fromSRPaths: [newestPath]).first?["diagnosis"] as? String,
       "Rewritten diagnosis", "a changed report is read again")
try FileManager.default.removeItem(atPath: newestPath)
expect(SurgicalProcedureImport.timelineEvents(fromSRPaths: [newestPath]).isEmpty, true, "a report that is gone leaves the timeline")

// Nothing is prepared from a log whose dates have to be asked about.
let ambiguousLog = sessionFolder + "/ambiguous.csv"
try (header + "\n05/04/2024,\"Test, Patient\",001234,Endoscopic surgery,,,,\n").write(toFile: ambiguousLog, atomically: true, encoding: .utf8)
let asking = SurgicalProcedureImportSession()
do {
    try asking.prepareCSV(atPath: ambiguousLog, patients: rows, existingPaths: [])
    fail("the session must ask")
} catch SurgicalProcedureImportError.ambiguousDates { }
expect(asking.changeCount, 0, "nothing to write before the answer")
try asking.prepareCSV(atPath: ambiguousLog, patients: rows, existingPaths: [], dateOrder: .dayFirst)
expect(asking.changeCount, 1, "the answer prepares the import")
expect(asking.dateExample?.procedureDate, SurgicalProcedureImport.date(from: "2024-04-05"), "and the confirmation has the date to show")

// An edited report keeps its record: the same file imported again is unchanged,
// whatever the header became, and the timeline follows the patient there.
let editedPath = sessionFolder + "/edited.dcm"
func afterEditing(_ header: [UInt32: String], people: [[AnyHashable: Any]] = rows, log: String = logPath) throws -> SurgicalProcedureImportSession {
    try rewritten(Data(contentsOf: URL(fileURLWithPath: firstFiles[0])), header: header).write(to: URL(fileURLWithPath: editedPath))
    let session = SurgicalProcedureImportSession()
    try session.prepareCSV(atPath: log, patients: people, existingPaths: [editedPath])
    return session
}
expect(try afterEditing([0x0008_1030: "Edited description"]).rows.map(\.action), [.unchanged], "an edit of the description keeps the procedure")
let correctedPatient: [UInt32: String] = [0x0010_0010: "Correct^Patient", 0x0010_0020: "777", 0x0010_0030: "19700202"]
expect(try afterEditing(correctedPatient).rows.map(\.action), [.unchanged], "a patient corrected in the report alone is the same procedure")
let moved777 = SurgicalProcedureImport.timelineEvents(fromSRPaths: [editedPath])
expect(moved777.map { $0["patientID"] as? String }, ["777"], "the timeline has the ID of the header")
expect(moved777.map { $0["patientName"] as? String }, ["Correct^Patient"], "and the name of the header")
// A merge of studies writes the UID of the study that stays in the report: that
// study is one of images, and is neither hidden nor passed over for its report.
func reportStudy() -> String? { SurgicalProcedureImport.timelineEvents(fromSRPaths: [editedPath]).first?["reportStudyInstanceUID"] as? String }
expect(reportStudy(), firstRecord.studyInstanceUID, "a report in the study made for it names it")
expect(firstRecord.studyInstanceUID.isEmpty, false, "which has a UID")
expect(try afterEditing([0x0020_000D: "1.2.3.study-a"]).rows.map(\.action), [.unchanged], "a merge of the studies keeps the procedure")
expect(reportStudy(), "", "a report in a study of images does not name it as its own")
var zeroed = firstRecord
zeroed.eventID = "event-with-zero"
(zeroed.sopInstanceUID, zeroed.seriesInstanceUID, zeroed.studyInstanceUID) = ("", "", "")
zeroed = try decode(SurgicalProcedureImport.encodeBasicTextSR(zeroed))
zeroed.studyInstanceUID = zeroed.studyInstanceUID.replacingOccurrences(of: "2.25.", with: "2.25.0")
expect(zeroed.reportStudyInstanceUID, zeroed.studyInstanceUID, "nor is the leading zero of the first reports another study")
let correctedLog = sessionFolder + "/corrected.csv"
try quoted.replacingOccurrences(of: "\"Test, Patient\",001234", with: "Correct Patient,777").write(toFile: correctedLog, atomically: true, encoding: .utf8)
let correctedPeople: [[AnyHashable: Any]] = [["name": "Correct^Patient", "patientID": "777", "patientUID": "CORRECT-777-19700202",
                                              "studyInstanceUID": "1.2.3.study-a", "dateOfBirth": SurgicalProcedureImport.date(from: "1970-02-02")!]]
expect(try afterEditing(correctedPatient, people: correctedPeople, log: correctedLog).rows.map(\.action), [.unchanged],
       "a patient corrected in the exams too makes no second report")

// The report says who the patient is in its header alone, and nothing of the
// folder of the log.
func occurrences(of text: String, in data: Data) -> Int {
    var count = 0, from = data.startIndex
    while let found = data.range(of: Data(text.utf8), in: from..<data.endIndex) { count += 1; from = found.upperBound }
    return count
}
let newReport = try Data(contentsOf: URL(fileURLWithPath: firstFiles[0]))
expect(["Test, Patient", "001234", "19700101"].map { occurrences(of: $0, in: newReport) }, [1, 1, 1], "the name, the ID and the birth date, once each")
for absent in [logPath, "log.csv", "TEST-001234", "\"matchedBirthDate\""] {
    expect(occurrences(of: absent, in: newReport), 0, "\(absent) is not in the report")
}
// A report of a former version has them in its record. It is found again, and
// so is a new one, by the ID in the log when the patient got another ID.
var formerRecord = firstRecord
(formerRecord.sourcePatientName, formerRecord.sourcePatientID, formerRecord.sourceIDKey) = ("Test, Patient", "001234", nil)
(formerRecord.matchedPatientUID, formerRecord.sourceFile, formerRecord.sourceFingerprint) = ("TEST-001234-19700101", logPath, "fingerprint")
let formerEncoder = JSONEncoder()
formerEncoder.dateEncodingStrategy = .secondsSince1970
let formerReport = rewritten(newReport, record: String(decoding: try formerEncoder.encode(formerRecord), as: UTF8.self))
expect(occurrences(of: "001234", in: formerReport), 4, "the control: the former record has the ID")
for report in [newReport, formerReport] {
    try report.write(to: URL(fileURLWithPath: editedPath))
    let again = SurgicalProcedureImportSession()
    try again.prepareCSV(atPath: logPath, patients: rows, existingPaths: [editedPath])
    expect(again.rows.map(\.action), [.unchanged], "the same log finds it")
    expect(SurgicalProcedureImport.timelineEvents(fromSRPaths: [editedPath]).count, 1, "and the timeline has it")
    let renumbered = try decode(rewritten(report, header: [0x0010_0020: "777"]))
    expect(SurgicalProcedureImport.preview(table: table, patients: [noBirthStudy], existing: [renumbered]).rows[0].action, .unchanged,
           "the ID of the log finds it under another ID")
}

// What the DCMTK adapter alone reads: the other ways to write the same report.
if CommandLine.arguments.contains("dcmtk") {
    for (undefined, implicit) in [(true, false), (false, true), (true, true)] {
        let other = rewritten(srData, undefined: undefined, implicit: implicit)
        expect(try decode(other), decoded, "undefined lengths: \(undefined), Implicit VR: \(implicit)")
        expect(SurgicalProcedureImport.isSurgicalProcedureSR(content(other)), true, "and it is told as a surgical report")
    }
    let accentedName = "Jo\u{E3}o"
    for characterSet in ["ISO_IR 192", ""] {
        expect(try decode(rewritten(srData, header: [0x0008_0005: characterSet, 0x0010_0010: accentedName])).matchedPatientName, accentedName,
               "an accented name in a report declaring \(characterSet.debugDescription)")
    }
}

// An accented name: the report says what it is written in, and that is what a
// reader goes by. The bytes are checked by the DICOM reader's own rules below.
let accented = "Jo\u{E3}o da Concei\u{E7}\u{E3}o"
var accentedRecord = store[0]
accentedRecord.matchedPatientName = accented
accentedRecord.sopInstanceUID = ""
let accentedReport = sessionFolder + "/accented.dcm"
try SurgicalProcedureImport.encodeBasicTextSR(accentedRecord).write(to: URL(fileURLWithPath: accentedReport))
try FileManager.default.copyItem(atPath: accentedReport, toPath: CommandLine.arguments[1])
expect(try decode(Data(contentsOf: URL(fileURLWithPath: accentedReport))).matchedPatientName,
       accented, "the record keeps the name")

// A report filed before says who the patient was in its own spelling. Its own
// study neither makes the match ambiguous nor sends the line to review.
let realStudy = SurgicalProcedurePatient(name: accented, patientID: "4242", patientUID: "JOAO-4242-19700101",
    birthDate: SurgicalProcedureImport.date(from: "1970-01-01"), studyInstanceUID: "1.2.3.real")
let accentedLog = try SurgicalProcedureImport.parseCSV(
    "Date,Name,ID,Operation,Diagnosis,Results,Optics,Assistants\n"
    + "2024-03-21,\"\(accented)\",4242,Craniotomia,,,,\n")
var accentedStore: [SurgicalProcedureRecord] = []
_ = try SurgicalProcedureImport.commit(SurgicalProcedureImport.preview(table: accentedLog, patients: [realStudy], existing: []),
                                       into: &accentedStore, now: Date(timeIntervalSince1970: 1_700_000_000))
let filedAccented = try decode(SurgicalProcedureImport.encodeBasicTextSR(accentedStore[0]))
let misread = SurgicalProcedurePatient(name: "Jo\u{C3}\u{A3}o da Concei\u{C3}\u{A7}\u{C3}\u{A3}o", patientID: "4242", patientUID: "JOâO-4242-19700101",
    birthDate: SurgicalProcedureImport.date(from: "1970-01-01"), studyInstanceUID: filedAccented.studyInstanceUID)
let withOwnStudy = SurgicalProcedureImport.preview(table: accentedLog, patients: [misread, realStudy], existing: [filedAccented])
expect(withOwnStudy.rows[0].action, .unchanged, "a report's own study does not send the line to review")
// The study of the report is all there is of a patient whose images were deleted.
expect(SurgicalProcedureImport.preview(table: accentedLog, patients: [misread], existing: [filedAccented]).rows[0].action,
       .unchanged, "a report's own study still answers when no other does")

// New UIDs have no leading zero, in any component, whatever the event.
func uidsAreValid(_ uid: String) -> Bool {
    uid.count <= 64 && uid.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { $0 == "0" || ($0.first != "0" && $0.isEmpty == false) }
}
var hadLeadingZero = 0
for number in 0..<300 {
    var fresh = store[0]
    fresh.eventID = "event-\(number)"
    (fresh.sopInstanceUID, fresh.seriesInstanceUID, fresh.studyInstanceUID) = ("", "", "")
    let made = try decode(SurgicalProcedureImport.encodeBasicTextSR(fresh))
    for uid in [made.sopInstanceUID, made.seriesInstanceUID, made.studyInstanceUID] {
        if uidsAreValid(uid) == false { fail("invalid UID \(uid)") }
        if uid.count < 41 { hadLeadingZero += 1 }
    }
}
if hadLeadingZero == 0 { fail("no event gave the case of a leading zero") }

// A report filed with such a UID keeps it: its identity in the database is that UID.
var legacy = store[0]
legacy.sopInstanceUID = "2.25.012034056078090012034056078090123456"
legacy.seriesInstanceUID = "2.25.012034056078090012034056078090123457"
legacy.studyInstanceUID = "2.25.012034056078090012034056078090123458"
let legacyFiled = try decode(SurgicalProcedureImport.encodeBasicTextSR(legacy))
expect(legacyFiled.sopInstanceUID, legacy.sopInstanceUID, "the file keeps the UID it was filed with")
let legacySame = SurgicalProcedureImport.preview(table: updatedTable, patients: patients, existing: [legacyFiled])
expect(legacySame.rows[0].action, .unchanged, "a report with the former UID is found, not added again")
let legacyChanged = SurgicalProcedureImport.preview(table: table, patients: patients, existing: [legacyFiled])
expect(legacyChanged.rows[0].action, .update, "a changed line updates it")
expect(legacyChanged.rows[0].record?.sopInstanceUID, legacy.sopInstanceUID, "the update keeps the former SOP Instance UID")
expect(legacyChanged.rows[0].record?.studyInstanceUID, legacy.studyInstanceUID, "the update keeps the former Study Instance UID")

// An update under another patient makes another study of the database: the
// commit says which files the new ones replace, the only ones and all of them,
// the copy of the same report under the former patient included.
let moving = sessionFolder + "/moving"
try FileManager.default.createDirectory(atPath: moving, withIntermediateDirectories: true)
var keptRecord = filed
keptRecord.eventID = "another-event"
keptRecord.operation = "Another operation"
let reportPath = moving + "/report.dcm", copyPath = moving + "/copy.dcm", keptPath = moving + "/kept.dcm"
try SurgicalProcedureImport.encodeBasicTextSR(filed).write(to: URL(fileURLWithPath: reportPath))
try SurgicalProcedureImport.encodeBasicTextSR(filed).write(to: URL(fileURLWithPath: copyPath))
try SurgicalProcedureImport.encodeBasicTextSR(keptRecord).write(to: URL(fileURLWithPath: keptPath))
let corrected = moving + "/log.csv"
try updatedCSV.write(toFile: corrected, atomically: true, encoding: .utf8)
let bothStudies: [[AnyHashable: Any]] = [
    ["name": "Test, Patient", "patientID": "001234", "patientUID": "TEST-001234-", "studyInstanceUID": "1.2.3.study-c"],
    ["name": "Test, Patient", "patientID": "001234", "patientUID": "TEST-001234-19700101",
     "studyInstanceUID": "1.2.3.study-a", "dateOfBirth": SurgicalProcedureImport.date(from: "1970-01-01")!],
]
let correction = SurgicalProcedureImportSession()
try correction.prepareCSV(atPath: corrected, patients: bothStudies, existingPaths: [reportPath, copyPath, keptPath])
expect(correction.changeCount, 1, "the changed line is one update")
expect(correction.formerReportPaths, [], "nothing is replaced before the commit")
let newFiles = try correction.commit(toDirectory: moving + "/new")
expect(newFiles.count, 1, "one file for the update")
expect(correction.formerReportPaths.sorted(), [copyPath, reportPath].sorted(), "the files of that report, and no other")
let unchangedAgain = SurgicalProcedureImportSession()
try unchangedAgain.prepareCSV(atPath: logPath, patients: rows, existingPaths: firstFiles)
_ = try unchangedAgain.commit(toDirectory: moving + "/none")
expect(unchangedAgain.formerReportPaths, [], "an import that updates nothing replaces nothing")

let numbersJSON = """
{"sheet":"Surgical Log","table":"Table 0","headerRow":1,"rows":[["Date","Name","ID","Operation","Diagnosis","Results","Optics","Assistants"],["2024-03-21","Test, Patient","001234","Endoscopic surgery","","","",""]]}
"""
let numbersTable = try SurgicalProcedureImport.table(fromNumbersJSON: numbersJSON, sourcePath: "/tmp/log.numbers")
expect(numbersTable.rows.count, 1, "Numbers JSON becomes one log row")
expect(numbersTable.rows[0].name, "Test, Patient", "Numbers name")
expect(numbersTable.rows[0].patientID, "001234", "Numbers ID")
if SurgicalProcedureImport.numbersReaderScript.contains("document.close({saving: 'no'})") == false {
    fail("Numbers reader must close the disposable copy without saving")
}

try? FileManager.default.removeItem(atPath: sessionFolder)
print("PASS: surgical CSV preview, identity, idempotency, timeline and Numbers table")
'''

# Stands in for SurgicalReportReader, which needs the DCMTK of a build, in the
# checks of the rules: it reads only what the application itself writes. The
# same checks run again at the end with the reader of the application.
stub = r'''
import Foundation
enum SurgicalReportReader {
    static func content(ofFile path: String) -> SurgicalReportContent? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        let bytes = [UInt8](data)
        func number(_ at: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        func elements(_ start: Int, _ end: Int) -> [Int: Range<Int>] {
            var found: [Int: Range<Int>] = [:]
            var at = start
            while at < end {
                let long = ["OB", "SQ", "UT"].contains(String(decoding: bytes[at + 4..<at + 6], as: UTF8.self))
                let from = at + (long ? 12 : 8), length = long ? number(at + 8, 4) : number(at + 6, 2)
                found[number(at, 2) << 16 | number(at + 2, 2)] = from..<from + length
                at = from + length
            }
            return found
        }
        func text(_ range: Range<Int>?) -> String {
            String(decoding: bytes[range ?? 0..<0], as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
        }
        let root = elements(132, bytes.count)
        var content = SurgicalReportContent()
        content.sopClassUID = text(root[0x0008_0016])
        content.sopInstanceUID = text(root[0x0008_0018])
        content.modality = text(root[0x0008_0060])
        content.seriesDescription = text(root[0x0008_103E])
        content.patientName = text(root[0x0010_0010])
        content.patientID = text(root[0x0010_0020])
        content.patientBirthDate = text(root[0x0010_0030])
        content.studyInstanceUID = text(root[0x0020_000D])
        content.seriesInstanceUID = text(root[0x0020_000E])
        var item = root[0x0040_A730]?.lowerBound ?? 0
        while item < root[0x0040_A730]?.upperBound ?? 0 {
            let end = item + 8 + number(item + 4, 4)
            let inside = elements(item + 8, end)
            let concept = inside[0x0040_A043].map { elements($0.lowerBound + 8, $0.upperBound) } ?? [:]
            if text(concept[0x0008_0100]) == SurgicalReportContent.recordCode { content.recordJSON = text(inside[0x0040_A160]) }
            item = end
        }
        return content
    }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-surgical-sr-') as directory:
    path = Path(directory)
    (path / 'main.swift').write_text(code)
    (path / 'stub.swift').write_text(stub)
    compiled = subprocess.run(
        ['xcrun', 'swiftc', '-O', str(source), str(path / 'stub.swift'), str(path / 'main.swift'), '-o', str(path / 'test')],
        capture_output=True, text=True)
    if compiled.returncode:
        print(compiled.stderr)
        raise SystemExit('FAIL: SurgicalProcedureImport.swift did not compile')
    accented_file = path / 'accented.dcm'
    ran = subprocess.run([str(path / 'test'), str(accented_file)], capture_output=True, text=True)
    if ran.returncode:
        print(ran.stderr or ran.stdout)
        raise SystemExit(ran.returncode)
    print(ran.stdout.strip())

    # The file as the database reads it: the DICOM reader's own rules, from the
    # bytes of the two elements, in the order the standard wants them.
    report = accented_file.read_bytes()

    def element(group, number):
        at = report.index(struct.pack('<HH', group, number), report.index(b'1.2.840.10008.1.2.1'))
        length = struct.unpack('<H', report[at + 6:at + 8])[0]
        return at, report[at + 8:at + 8 + length]

    charset_at, charset = element(0x0008, 0x0005)
    if charset_at + 8 + len(charset) != element(0x0008, 0x0016)[0]:
        raise SystemExit('FAIL: Specific Character Set does not come right before the SOP Class UID')
    if charset.strip() != b'ISO_IR 192':
        raise SystemExit('FAIL: the report does not say it is UTF-8: %r' % charset)
    name = element(0x0010, 0x0010)[1]
    (path / 'read.swift').write_text(r'''
import Foundation
import IsiXDICOMFile

let settings = ImportSettings()
let charset = String(decoding: Data(hex: CommandLine.arguments[1]), as: UTF8.self).trimmingCharacters(in: .whitespaces)
let bytes = [UInt8](Data(hex: CommandLine.arguments[2])).map { CChar(bitPattern: $0) } + [0]
let encodings = DICOMCharacterSet.encodings(forSpecificCharacterSet: charset)
let decoded = DICOMTextDecoding.decode(bytes, encodings: encodings) { DICOMCharacterSet.encoding(forDICOMCharacterSet: $0) }
let expected = "Jo\u{E3}o da Concei\u{E7}\u{E3}o"
let read = (decoded as String).trimmingCharacters(in: .whitespaces)
guard read == expected else { fatalError("the name reads \\(read)") }
let uid = { (name: String) in PatientUIDRule.uid(name: name as NSString, patientID: "001234", birthDate: "19700101", settings: settings) }
guard uid(read) == uid(expected) else { fatalError("the name makes another patient") }
print("PASS: an accented name reads back the same, in the same patient")

extension Data {
    init(hex: String) {
        self.init(stride(from: 0, to: hex.count, by: 2).map {
            UInt8(hex.dropFirst($0).prefix(2), radix: 16)!
        })
    }
}
''')
    modules = path / 'modules'
    flags = isix_modules.module_flags('IsiXDICOMFile', modules, ['-target', 'arm64-apple-macos15.0'])
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-target', 'arm64-apple-macos15.0', *flags,
                            str(path / 'read.swift'), '-o', str(path / 'read')], capture_output=True, text=True)
    if built.returncode:
        print(built.stderr[-3000:])
        raise SystemExit('FAIL: the reader of the accented name did not compile')
    ran = subprocess.run([str(path / 'read'), charset.hex(), name.hex()], capture_output=True, text=True)
    if ran.returncode:
        print(ran.stderr or ran.stdout)
        raise SystemExit('FAIL: an accented name does not read back the same')
    print(ran.stdout.strip())

# Numbers JXA is exercised against a mock table. No Numbers.app, no database.
import json
text = source.read_text()
script = text.split('static let script = #"""', 1)[1].split('"""#', 1)[0]
headers = ["Date", "Name", "ID", "Operation", "Diagnosis", "Results", "Optics", "Assistants"]


def read_tables(tables):
    mock = r"""
    var fixture = __FIXTURE__;
    var closed = false;
    function MockPath(path) { return path; }
    function cells(values) {
        return {
            value: function () { return values.map(function (v) {
                return v && v.date ? new Date(Date.UTC(v.date[0], v.date[1] - 1, v.date[2], 0, 0, 0))
                    : (v && typeof v === 'object' ? v.value : v);
            }); },
            formattedValue: function () { return values.map(function (v) {
                return v && typeof v === 'object' ? v.formatted : v;
            }); }
        };
    }
    function MockApplication(path) {
        return {open: function (file) { return {
            sheets: function () { return [{
                name: function () { return 'Surgical Log'; },
                tables: function () { return fixture.map(function (f, index) {
                    return {
                        name: function () { return 'Table ' + index; },
                        rowCount: function () { return f.rows.length; },
                        footerRowCount: function () { return f.footers || 0; },
                        rows: f.rows.map(function (row) { return {cells: cells(row)}; }),
                        columns: f.rows[0].map(function (_, c) {
                            return {cells: cells(f.rows.map(function (row) { return row[c]; }))};
                        })
                    };
                }); }
            }]; },
            close: function (options) {
                if (options.saving !== 'no') throw new Error('Reader tried to save');
                closed = true;
            }
        }; }};
    }
    """.replace("__FIXTURE__", json.dumps(tables))
    wrapper = r"""
    function run() {
        var result;
        try { result = {table: JSON.parse(readDocument(['Numbers', 'copy.numbers']))}; }
        catch (error) { result = {error: String(error)}; }
        result.closed = closed;
        return JSON.stringify(result);
    }
    """
    reader = script.replace("function run(argv)", "function readDocument(argv)", 1)
    reader = reader.replace("Application(argv[0])", "MockApplication(argv[0])")
    reader = reader.replace("Path(argv[1])", "MockPath(argv[1])")
    result = subprocess.run(
        ["/usr/bin/osascript", "-l", "JavaScript", "-e", mock + reader + wrapper],
        check=False, capture_output=True, text=True, timeout=20,
    )
    if result.returncode:
        raise SystemExit('FAIL: Numbers JXA: ' + result.stderr)
    return json.loads(result.stdout)


row = [
    {"date": [2024, 3, 21], "formatted": "21 Mar 2024"},
    "Test Patient",
    {"value": 1234, "formatted": "001234"},
    "Endoscopic surgery", "First line\nSecond line", 'Result: "benign"', "", "Assistant",
]
result = read_tables([{"rows": [headers, row]}])
if not result["closed"]:
    raise SystemExit('FAIL: Numbers reader must close without saving')
if result["table"]["rows"][1] != ["2024-03-21", "Test Patient", "001234", *row[3:]]:
    raise SystemExit('FAIL: typed Numbers dates and zero-padded IDs were lost: %r' % (result,))

shifted = read_tables([{"rows": [headers, [
    {"date": [2007, 2, 14], "formatted": "Feb 14, 2007"},
    "Anderson, Ruth", "1008254730", "RF Crani Planum Meningioma", "", "", "", "",
]]}])
if shifted["table"]["rows"][1][0] != "2007-02-14":
    raise SystemExit('FAIL: date-only Numbers cells shifted off the calendar day')

missing = read_tables([{"rows": [["Unrelated", "Table"]]}])
if "No surgical log table" not in missing.get("error", "") or missing["closed"] is not True:
    raise SystemExit('FAIL: missing surgical table is not diagnosed')

print('PASS: Numbers JXA reader on mock tables')

# The same checks with the reader of the application, over the DCMTK of a
# build (exit 2 without one): the reports of an editor and in Implicit VR too.
from dcmtk_build import BUILD, dcmtk_flags  # noqa: E402
adapters = root / 'Horos/Sources/Adapters/DCMTK'
# IsiXDCMTKError.mm names the network conditions of dcmnet.
dcmtk = dcmtk_flags('dcmnet', 'dcmjpls', 'dcmtkcharls', 'dcmjpeg', 'ijg8', 'ijg12', 'ijg16', 'dcmimage', 'dcmimgle')
openjpeg = BUILD / 'OpenJPEG.build/Install'
if not (openjpeg / 'lib/libopenjp2.a').is_file():
    print('skipped: needs a current build from script/build_and_run.sh --verify: %s' % (openjpeg / 'lib/libopenjp2.a'))
    raise SystemExit(2)
includes = ['-I' + str(adapters), '-I' + str(openjpeg / 'include'), *['-I' + str(each) for each in sorted((openjpeg / 'include').glob('openjpeg-*'))]]
with tempfile.TemporaryDirectory(prefix='horos-surgical-dcmtk-') as directory:
    path = Path(directory)
    (path / 'main.swift').write_text(code)
    (path / 'bridge.h').write_text('#import "IsiXDCMTKFile.h"\n')
    objects = []
    for name, language in (('IsiXDCMTKError.mm', 'objective-c++'), ('IsiXDCMTKFile.mm', 'objective-c++'), ('HorosJPEG2000Codec.cpp', 'c++')):
        objects.append(str(path / (name + '.o')))
        built = subprocess.run(['xcrun', 'clang++', '-std=gnu++17', '-w', '-mmacosx-version-min=15.0', *includes, *dcmtk[:2],
                                *(['-fobjc-arc'] if language != 'c++' else []), '-x', language, '-c', str(adapters / name), '-o', objects[-1]],
                               capture_output=True, text=True, timeout=300)
        if built.returncode:
            print(built.stderr[-3000:])
            raise SystemExit('FAIL: %s does not compile against the DCMTK of the build' % name)
    flags = isix_modules.module_flags('IsiXDICOMFile', path / 'modules', ['-target', 'arm64-apple-macos15.0'])
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-target', 'arm64-apple-macos15.0', *flags,
                            '-import-objc-header', str(path / 'bridge.h'), '-Xcc', '-I' + str(adapters),
                            str(source), str(root / 'Horos/Sources/SurgicalReportReader.swift'), str(path / 'main.swift'),
                            *objects, *dcmtk[2:], str(openjpeg / 'lib/libopenjp2.a'), '-lxml2', '-lc++', '-o', str(path / 'test')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        print(built.stderr[-3000:])
        raise SystemExit('FAIL: SurgicalReportReader.swift did not compile')
    dictionary = next(iter(sorted((BUILD / 'DCMTK.build/Install/share').glob('dcmtk*/dicom.dic'))), '')
    ran = subprocess.run([str(path / 'test'), str(path / 'accented.dcm'), 'dcmtk'], capture_output=True, text=True, timeout=300,
                         env=dict(os.environ, DCMDICTPATH=str(dictionary)))
    if ran.returncode:
        print(ran.stderr[-3000:] or ran.stdout)
        raise SystemExit(ran.returncode)
print('PASS: the same reports read through DCMTK, with undefined lengths and in Implicit VR too')
