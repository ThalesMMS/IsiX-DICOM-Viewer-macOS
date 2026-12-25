//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation
import Synchronization

/// CSV / Basic Text SR surgical-log import.
///
/// Procedures are stored as DICOM Basic Text SR objects, not a sidecar table.
/// Preview never writes. Identity uses patient ID (including a historical ID
/// still carried in `patientUID`); name similarity is not a merge key.
/// Third-party SR objects stay ordinary structured reports.
@objc(HorosSurgicalProcedureImport)
public final class SurgicalProcedureImport: NSObject {

    @objc public static let basicTextSRSOPClassUID = "1.2.840.10008.5.1.4.1.1.88.11"
    @objc public static let comprehensiveSRSOPClassUID = "1.2.840.10008.5.1.4.1.1.88.33"
    @objc public static let surgicalSeriesDescription = "Horos Surgical Procedure SR"
    /// `errAEEventNotPermitted` — same Automation denial Mail and other hosts report.
    @objc public static let appleEventsDeniedErrorNumber = -1743
    /// `errAEEventWouldRequireUserConsent`
    @objc public static let appleEventsConsentRequiredErrorNumber = -1744
    /// `kLSApplicationNotFoundErr` when Numbers is not installed.
    @objc public static let numbersMissingErrorNumber = -10814
    @objc public static let requiredColumns = [
        "Date", "Name", "ID", "Operation", "Diagnosis", "Results", "Optics", "Assistants",
    ]

    @objc public static func date(from text: String) -> Date? { parseDate(text, order: .monthFirst) }

    /// The first rows of these, for a message.
    static func list(ofRows rows: [Int]) -> String {
        rows.prefix(10).map(String.init).joined(separator: ", ") + (rows.count > 10 ? "…" : "")
    }

    static func date(from text: String, order: SurgicalDateOrder) -> Date? { parseDate(text, order: order) }

    /// The rows of a log. `dateOrder` is what the person answered for a log
    /// whose dates with slashes can all be read in two ways; without it, such a
    /// log throws `ambiguousDates`.
    public static func parseCSV(_ text: String, sourcePath: String = "", dateOrder: SurgicalDateOrder? = nil) throws -> SurgicalProcedureTable {
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        let records = try csvRecords(body, separator: csvSeparator(of: body))
        func hasText(_ record: [String]) -> Bool { record.contains { $0.isEmpty == false } }
        guard let headerIndex = records.firstIndex(where: hasText) else {
            throw SurgicalProcedureImportError.invalidFile(NSLocalizedString("The surgical log could not be read.", comment: ""))
        }
        var columns: [String: Int] = [:]
        for (index, name) in records[headerIndex].enumerated() {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = requiredColumns.first { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
            guard let key else { continue }
            if columns[key] != nil {
                throw SurgicalProcedureImportError.invalidFile(NSLocalizedString("The surgical log could not be read.", comment: ""))
            }
            columns[key] = index
        }
        let missing = requiredColumns.filter { columns[$0] == nil }
        if missing.isEmpty == false { throw SurgicalProcedureImportError.missingColumns(missing) }
        var rows: [SurgicalProcedureLogRow] = []
        for (index, record) in records.enumerated().dropFirst(headerIndex + 1) {
            func value(_ name: String) -> String {
                guard let index = columns[name], index < record.count else { return "" }
                // A line ending inside quotes belongs to the field.
                return record[index].trimmingCharacters(in: .whitespaces)
            }
            if requiredColumns.map(value).allSatisfy(\.isEmpty) { continue }
            rows.append(SurgicalProcedureLogRow(
                sourceRow: index + 1, sourcePath: sourcePath, procedureDate: nil,
                dateText: value("Date"), name: value("Name"), patientID: value("ID"),
                operation: value("Operation"), diagnosis: value("Diagnosis"), results: value("Results"),
                optics: value("Optics"), assistants: value("Assistants")))
        }
        return try SurgicalProcedureTable(sourcePath: sourcePath, rows: rows, dateOrder: dateOrder)
    }

    /// The text of a log: UTF-8, or the code page of the spreadsheets that
    /// write no Unicode when it is not valid UTF-8.
    static func logText(of data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
            throw SurgicalProcedureImportError.invalidFile(NSLocalizedString("The surgical log could not be read.", comment: ""))
        }
        return text
    }

    /// Whether a file chosen as a surgical log is delimited text, the one form
    /// that is imported, by its extension alone: nothing is asked of another
    /// application to answer.
    public static func isDelimitedTextLog(at url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "csv" || ext == "txt" || ext.isEmpty
    }

    public static func diagnoseSource(at url: URL, numbersAvailable: Bool, appleEventsAuthorized: Bool) -> SurgicalProcedureSourceDiagnosis {
        diagnoseSource(at: url, numbersAvailable: numbersAvailable,
                       automationStatus: appleEventsAuthorized ? 0 : appleEventsDeniedErrorNumber)
    }

    public static func diagnoseSource(at url: URL, numbersAvailable: Bool, automationStatus: Int) -> SurgicalProcedureSourceDiagnosis {
        let ext = url.pathExtension.lowercased()
        if ext == "numbers" {
            if numbersAvailable == false {
                return SurgicalProcedureSourceDiagnosis(
                    kind: .numbersMissing,
                    message: String(format: NSLocalizedString("Numbers is not installed (error %ld). Export the surgical log as CSV and import that file.", comment: ""), Int(numbersMissingErrorNumber)),
                    errorNumber: numbersMissingErrorNumber)
            }
            if automationStatus != 0 {
                return SurgicalProcedureSourceDiagnosis(
                    kind: .appleEventsDenied,
                    message: String(format: NSLocalizedString("IsiX DICOM Viewer is not allowed to control Numbers (error %ld). Export the log as CSV, or grant Automation access in System Settings > Privacy & Security > Automation and try again.", comment: ""), automationStatus),
                    errorNumber: automationStatus)
            }
            return SurgicalProcedureSourceDiagnosis(
                kind: .numbersReady,
                message: NSLocalizedString("Numbers is available. Export the surgical log as CSV to import it in this IsiX DICOM Viewer build.", comment: ""),
                errorNumber: 0)
        }
        if isDelimitedTextLog(at: url) {
            return SurgicalProcedureSourceDiagnosis(kind: .csv, message: "", errorNumber: 0)
        }
        return SurgicalProcedureSourceDiagnosis(
            kind: .invalidFile,
            message: NSLocalizedString("The surgical log could not be read.", comment: ""),
            errorNumber: 0)
    }

    public static func preview(table: SurgicalProcedureTable, patients: [SurgicalProcedurePatient], existing: [SurgicalProcedureRecord]) -> SurgicalProcedurePreview {
        let existing = latestRecordOfEachEvent(existing)
        let matcher = PatientMatcher(patients: patients, reportStudies: Set(existing.map(\.reportStudyInstanceUID)))
        var matches: [Int: PatientMatch] = [:]
        for row in table.rows where skipReason(row) == nil {
            matches[row.sourceRow] = matcher.match(name: row.name, patientID: row.patientID)
        }
        return SurgicalProcedurePreview(table: table, existing: existing, matches: matches, choices: [:])
    }

    /// Why a line has nothing to import, whoever its patient is.
    private static func skipReason(_ row: SurgicalProcedureLogRow) -> String? {
        if row.procedureDate == nil { return NSLocalizedString("Missing or invalid surgery date.", comment: "") }
        if row.operation.isEmpty || row.name.isEmpty { return NSLocalizedString("Missing Name or Operation.", comment: "") }
        return nil
    }

    /// What is done with each line. The lines are taken together, in order: which
    /// record a line finds depends on how many procedures alike come before it.
    fileprivate static func rows(table: SurgicalProcedureTable, existing: [SurgicalProcedureRecord], matches: [Int: PatientMatch],
                                 choices: [Int: SurgicalProcedurePatient]) -> [SurgicalProcedurePreviewRow] {
        var eventOccurrences: [String: Int] = [:]
        let filed = FiledProcedures(existing)
        return table.rows.map { row in
            var item = SurgicalProcedurePreviewRow(row: row.sourceRow, action: .skipped, patient: row.name, source: row)
            if let reason = skipReason(row) {
                item.details = reason
                return item
            }
            let patient: SurgicalProcedurePatient
            switch matches[row.sourceRow] {
            case .matched(let match):
                patient = match
            case .review(let reason, let candidates):
                item.candidates = candidates
                guard let choice = choices[row.sourceRow] else {
                    item.action = .review
                    item.details = reason
                    return item
                }
                patient = choice
            case .unmatched(let reason):
                item.details = reason
                return item
            case nil:
                return item
            }
            item.patient = patient.name
            if Set(nameTokens(row.name)) != Set(nameTokens(readable(patient.name))) {
                item.details = String(format: NSLocalizedString("The log gives another name: %@.", comment: "Surgical log preview: the name of the row differs from that of the patient its ID belongs to"), row.name)
            }
            let prepared = prepare(row: row, patient: patient, occurrences: &eventOccurrences)
            let identity = eventIdentity(patientKey: prepared.patientKey, date: prepared.procedureDate, operation: prepared.operation)
            guard let current = filed.record(of: prepared, occurrence: eventOccurrences[identity, default: 1] - 1) else {
                item.action = .add
                item.record = prepared
                return item
            }
            item.action = materialFields(prepared) == materialFields(current) ? .unchanged : .update
            var record = prepared
            record.eventID = current.eventID
            record.patientKey = current.patientKey
            record.sopInstanceUID = current.sopInstanceUID
            record.seriesInstanceUID = current.seriesInstanceUID
            record.studyInstanceUID = current.studyInstanceUID
            record.importedAt = current.importedAt
            item.record = record
            return item
        }
    }

    public static func commit(_ preview: SurgicalProcedurePreview, into store: inout [SurgicalProcedureRecord], now: Date) throws -> SurgicalProcedureCommitResult {
        guard store.count == preview.existing.count else {
            throw SurgicalProcedureImportError.writeFailed(NSLocalizedString("The surgical procedure records could not be written: the database changed after this preview was created.", comment: ""))
        }
        var inserted = 0
        var updated = 0
        var byEvent = Dictionary(uniqueKeysWithValues: store.map { ($0.eventID, $0) })
        for row in preview.changes {
            guard var record = row.record else { continue }
            switch row.action {
            case .add:
                if byEvent[record.eventID] != nil {
                    throw SurgicalProcedureImportError.writeFailed(NSLocalizedString("The surgical procedure records could not be written: the database changed after this preview was created.", comment: ""))
                }
                record.importedAt = now
                record.updatedAt = now
                assignUIDs(&record)
                byEvent[record.eventID] = record
                inserted += 1
            case .update:
                guard let current = byEvent[record.eventID] else {
                    throw SurgicalProcedureImportError.writeFailed(NSLocalizedString("The surgical procedure records could not be written: the database changed after this preview was created.", comment: ""))
                }
                record.sopInstanceUID = current.sopInstanceUID
                record.seriesInstanceUID = current.seriesInstanceUID
                record.studyInstanceUID = current.studyInstanceUID
                record.importedAt = current.importedAt
                record.updatedAt = now
                byEvent[record.eventID] = record
                updated += 1
            default:
                continue
            }
        }
        store = preview.existing.map { byEvent[$0.eventID] ?? $0 }
        for record in byEvent.values where preview.existing.contains(where: { $0.eventID == record.eventID }) == false {
            store.append(record)
        }
        return SurgicalProcedureCommitResult(inserted: inserted, updated: updated, unchanged: preview.rows.filter { $0.action == .unchanged }.count)
    }

    public static func encodeBasicTextSR(_ record: SurgicalProcedureRecord) throws -> Data {
        var working = record
        assignUIDs(&working)
        return try writeStructuredReport(sopClassUID: basicTextSRSOPClassUID, seriesDescription: surgicalSeriesDescription, record: working, json: try encodeJSON(working), extraText: nil)
    }

    /// The record in a report. Who the patient is comes from the header, as the
    /// UIDs do: a correction of the patient, or a merge with another, is there.
    static func decodeBasicTextSR(_ content: SurgicalReportContent) throws -> SurgicalProcedureRecord {
        guard let json = content.recordJSON, let record = decodeJSON(json) else {
            throw SurgicalProcedureImportError.invalidFile(NSLocalizedString("The surgical log could not be read.", comment: ""))
        }
        var decoded = record
        decoded.sopClassUID = content.sopClassUID.isEmpty ? basicTextSRSOPClassUID : content.sopClassUID
        decoded.modality = content.modality.isEmpty ? "SR" : content.modality
        decoded.sopInstanceUID = content.sopInstanceUID
        decoded.seriesInstanceUID = content.seriesInstanceUID
        decoded.studyInstanceUID = content.studyInstanceUID
        decoded.matchedPatientName = content.patientName
        decoded.matchedPatientID = content.patientID
        decoded.matchedBirthDate = date(fromCompact: content.patientBirthDate)
        return decoded
    }

    private static func date(fromCompact text: String) -> Date? {
        guard text.count == 8 else { return nil }
        return date(from: "\(text.prefix(4))-\(text.dropFirst(4).prefix(2))-\(text.suffix(2))")
    }

    static func isSurgicalProcedureSR(_ content: SurgicalReportContent) -> Bool {
        isSurgicalProcedureSR(sopClassUID: content.sopClassUID, seriesDescription: content.seriesDescription)
    }

    public static func isSurgicalProcedureSR(sopClassUID: String, seriesDescription: String) -> Bool {
        isStructuredReport(sopClassUID: sopClassUID) && seriesDescription == surgicalSeriesDescription
    }

    public static func isStructuredReport(sopClassUID: String) -> Bool {
        [basicTextSRSOPClassUID, "1.2.840.10008.5.1.4.1.1.88.22", comprehensiveSRSOPClassUID,
         "1.2.840.10008.5.1.4.1.1.88.34", "1.2.840.10008.5.1.4.1.1.88.67"].contains(sopClassUID)
    }

    public static func encodeGenericStructuredReport(sopClassUID: String, seriesDescription: String, text: String) throws -> Data {
        let stub = SurgicalProcedureRecord(
            eventID: "foreign", patientKey: "foreign", procedureDate: Date(timeIntervalSince1970: 0),
            sourcePatientName: "", sourcePatientID: "", matchedPatientName: "FOREIGN", matchedPatientID: "FOREIGN",
            matchedPatientUID: "", matchedBirthDate: nil, anchorStudyInstanceUID: "", operation: text,
            diagnosis: "", results: "", optics: "", assistants: "", sourceFile: "", sourceRow: 0,
            sourceFingerprint: "", importedAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
        return try writeStructuredReport(sopClassUID: sopClassUID, seriesDescription: seriesDescription, record: stub, json: nil, extraText: text)
    }

    static func prepare(row: SurgicalProcedureLogRow, patient: SurgicalProcedurePatient, occurrences: inout [String: Int]) -> SurgicalProcedureRecord {
        let date = row.procedureDate!
        let stableName = primaryNameKey(patient.name).isEmpty ? primaryNameKey(row.name) : primaryNameKey(patient.name)
        var identity = "\(stableName)|\(patient.birthDate.map(calendarDateString) ?? "")"
        if patient.birthDate == nil { identity += "|\(normalizeID(patient.patientID))" }
        let patientKey = String(sha256(identity).prefix(32))
        let operationKey = normalizedOperation(row.operation)
        let eventKey = eventIdentity(patientKey: patientKey, date: date, operation: row.operation)
        let occurrence = occurrences[eventKey, default: 0]
        occurrences[eventKey] = occurrence + 1
        let eventID = madeEventID(identity: eventKey, occurrence: occurrence)
        let fingerprint = sha256([
            row.name, row.patientID, patient.name, patient.patientID, patient.patientUID,
            patient.birthDate.map(calendarDateString) ?? "", patient.studyInstanceUID,
            row.operation, operationKey, row.diagnosis, row.results, row.optics, row.assistants,
            row.sourcePath, String(row.sourceRow),
        ].joined(separator: "\u{1f}"))
        return SurgicalProcedureRecord(
            eventID: eventID, patientKey: patientKey, procedureDate: date,
            sourcePatientName: row.name, sourcePatientID: row.patientID,
            matchedPatientName: patient.name, matchedPatientID: patient.patientID,
            matchedPatientUID: patient.patientUID, matchedBirthDate: patient.birthDate,
            anchorStudyInstanceUID: patient.studyInstanceUID, operation: row.operation,
            diagnosis: row.diagnosis, results: row.results, optics: row.optics, assistants: row.assistants,
            sourceFile: row.sourcePath, sourceRow: row.sourceRow, sourceFingerprint: fingerprint,
            importedAt: Date.distantPast, updatedAt: Date.distantPast, sourceIDKey: patientIDKey(row.patientID))
    }

    @objc(diagnoseSourceAtPath:numbersAvailable:appleEventsAuthorized:)
    public static func diagnoseSource(atPath path: String, numbersAvailable: Bool, appleEventsAuthorized: Bool) -> [String: String] {
        let diagnosis = diagnoseSource(at: URL(fileURLWithPath: path), numbersAvailable: numbersAvailable, appleEventsAuthorized: appleEventsAuthorized)
        let kind: String
        switch diagnosis.kind {
        case .csv: kind = "csv"
        case .numbersReady: kind = "numbersReady"
        case .numbersMissing: kind = "numbersMissing"
        case .appleEventsDenied: kind = "appleEventsDenied"
        case .invalidFile: kind = "invalidFile"
        }
        return ["kind": kind, "message": diagnosis.message, "errorNumber": String(diagnosis.errorNumber)]
    }

    @objc(diagnoseSourceAtPath:numbersAvailable:automationStatus:)
    public static func diagnoseSource(atPath path: String, numbersAvailable: Bool, automationStatus: Int) -> [String: String] {
        let diagnosis = diagnoseSource(at: URL(fileURLWithPath: path), numbersAvailable: numbersAvailable, automationStatus: automationStatus)
        let kind: String
        switch diagnosis.kind {
        case .csv: kind = "csv"
        case .numbersReady: kind = "numbersReady"
        case .numbersMissing: kind = "numbersMissing"
        case .appleEventsDenied: kind = "appleEventsDenied"
        case .invalidFile: kind = "invalidFile"
        }
        return ["kind": kind, "message": diagnosis.message, "errorNumber": String(diagnosis.errorNumber)]
    }

    public static let numbersReaderScript = SurgicalNumbersReader.script

    public static func timeline(surgical: [SurgicalProcedureRecord]) -> [SurgicalProcedureTimelineEvent] {
        return surgical
            .map { record in
                SurgicalProcedureTimelineEvent(
                    eventID: record.eventID,
                    date: record.procedureDate,
                    operation: record.operation,
                    diagnosis: record.diagnosis,
                    patientName: record.matchedPatientName,
                    patientID: record.matchedPatientID,
                    displayModality: "SURG",
                    dicomModality: record.modality.isEmpty ? "SR" : record.modality,
                    reportStudyInstanceUID: record.reportStudyInstanceUID
                )
            }
            .sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.operation.localizedCaseInsensitiveCompare($1.operation) == .orderedAscending
            }
    }

    @objc(timelineEventsFromSRPaths:)
    public static func timelineEvents(fromSRPaths paths: [String]) -> [[String: Any]] {
        timeline(surgical: latestRecordOfEachEvent(records(atPaths: paths))).map { event in
            [
                "eventID": event.eventID,
                "operation": event.operation,
                "diagnosis": event.diagnosis,
                "patientName": event.patientName,
                "patientID": event.patientID,
                "displayModality": event.displayModality,
                "dicomModality": event.dicomModality,
                "reportStudyInstanceUID": event.reportStudyInstanceUID,
                "date": event.date,
            ]
        }
    }

    /// The records in the reports at `paths`; what is not one is left out. The
    /// list of studies asks at every refresh, so a file is read again only when
    /// it changed.
    static func records(atPaths paths: [String]) -> [SurgicalProcedureRecord] {
        reports(atPaths: paths).map(\.record)
    }

    /// The same records, each with the file it was read from.
    static func reports(atPaths paths: [String]) -> [(path: String, record: SurgicalProcedureRecord)] {
        let known = readReports.withLock { $0 }
        var current: [String: ReadReport] = [:]
        for path in paths {
            guard let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
            if let report = known[path], report.modified == modified {
                current[path] = report
                continue
            }
            let content = SurgicalReportReader.content(ofFile: path)
            let record = content.flatMap { isSurgicalProcedureSR($0) ? try? decodeBasicTextSR($0) : nil }
            if record == nil {
                NSLog("A report filed as a surgical procedure has no record that can be read, and is left out of the timeline")
            }
            current[path] = ReadReport(modified: modified, record: record)
        }
        readReports.withLock { $0 = current }
        return paths.compactMap { path in current[path]?.record.map { (path, $0) } }
    }

    public static func table(fromNumbersJSON json: String, sourcePath: String, dateOrder: SurgicalDateOrder? = nil) throws -> SurgicalProcedureTable {
        guard let data = json.data(using: .utf8) else {
            throw SurgicalProcedureImportError.invalidFile(NSLocalizedString("The surgical log could not be read.", comment: ""))
        }
        let decoded: NumbersLogJSON
        do {
            decoded = try JSONDecoder().decode(NumbersLogJSON.self, from: data)
        } catch {
            throw SurgicalProcedureImportError.invalidFile(NSLocalizedString("The surgical log could not be read.", comment: ""))
        }
        guard let header = decoded.rows.first, header.isEmpty == false else {
            throw SurgicalProcedureImportError.invalidFile(NSLocalizedString("The surgical log could not be read.", comment: ""))
        }
        var columns: [String: Int] = [:]
        for (index, name) in header.enumerated() {
            let key = requiredColumns.first { $0.caseInsensitiveCompare(clean(name)) == .orderedSame }
            guard let key else { continue }
            if columns[key] != nil {
                throw SurgicalProcedureImportError.invalidFile(NSLocalizedString("The surgical log could not be read.", comment: ""))
            }
            columns[key] = index
        }
        let missing = requiredColumns.filter { columns[$0] == nil }
        if missing.isEmpty == false { throw SurgicalProcedureImportError.missingColumns(missing) }
        var rows: [SurgicalProcedureLogRow] = []
        for (offset, record) in decoded.rows.dropFirst().enumerated() {
            func value(_ name: String) -> String {
                guard let index = columns[name], index < record.count else { return "" }
                return clean(record[index])
            }
            if requiredColumns.map(value).allSatisfy(\.isEmpty) { continue }
            rows.append(SurgicalProcedureLogRow(
                sourceRow: decoded.headerRow + offset + 1, sourcePath: sourcePath, procedureDate: nil,
                dateText: value("Date"), name: value("Name"), patientID: value("ID"),
                operation: value("Operation"), diagnosis: value("Diagnosis"), results: value("Results"),
                optics: value("Optics"), assistants: value("Assistants")))
        }
        return try SurgicalProcedureTable(sourcePath: sourcePath, rows: rows, dateOrder: dateOrder)
    }

    static func patients(from dictionaries: [[AnyHashable: Any]]) -> [SurgicalProcedurePatient] {
        dictionaries.compactMap { row in
            let name = row["name"] as? String ?? ""
            let patientID = row["patientID"] as? String ?? ""
            guard name.isEmpty == false || patientID.isEmpty == false else { return nil }
            return SurgicalProcedurePatient(
                name: name, patientID: patientID,
                patientUID: row["patientUID"] as? String ?? "",
                birthDate: row["dateOfBirth"] as? Date,
                studyInstanceUID: row["studyInstanceUID"] as? String ?? "")
        }
    }
}

public enum SurgicalProcedureImportError: Error, Equatable, LocalizedError {
    case missingColumns([String])
    case invalidFile(String)
    case writeFailed(String)
    /// Every date with slashes can be read in two ways, as this one can.
    case ambiguousDates(example: String)
    /// Some rows can only be day/month, and others only month/day.
    case mixedDates(dayFirst: [Int], monthFirst: [Int])
    public var errorDescription: String? {
        switch self {
        case .missingColumns(let columns):
            return String(format: NSLocalizedString("The table is missing required columns: %@", comment: ""), columns.joined(separator: ", "))
        case .invalidFile(let message), .writeFailed(let message):
            return message
        case .ambiguousDates(let example):
            return String(format: NSLocalizedString("The dates of this log can be read in two ways. Which date is %@?", comment: "Question before importing a surgical log; %@ is a date of the file, such as 05/04/2024"), example)
        case .mixedDates(let dayFirst, let monthFirst):
            return String(format: NSLocalizedString("The log has dates written as day/month (rows: %1$@) and as month/day (rows: %2$@). Nothing was imported. Write all the dates the same way and import the log again.", comment: "Refusal of a surgical log"), SurgicalProcedureImport.list(ofRows: dayFirst), SurgicalProcedureImport.list(ofRows: monthFirst))
        }
    }
}

public enum SurgicalProcedurePreviewAction: String, Equatable { case add, update, unchanged, skipped, review }
public enum SurgicalProcedureSourceKind: Equatable { case csv, numbersReady, numbersMissing, appleEventsDenied, invalidFile }
public struct SurgicalProcedureSourceDiagnosis: Equatable {
    public var kind: SurgicalProcedureSourceKind
    public var message: String
    public var errorNumber: Int
    public init(kind: SurgicalProcedureSourceKind, message: String, errorNumber: Int = 0) {
        self.kind = kind
        self.message = message
        self.errorNumber = errorNumber
    }
}

public struct SurgicalProcedurePatient: Equatable {
    public var name: String
    public var patientID: String
    public var patientUID: String
    public var birthDate: Date?
    public var studyInstanceUID: String
    public init(name: String, patientID: String, patientUID: String, birthDate: Date?, studyInstanceUID: String) {
        self.name = name; self.patientID = patientID; self.patientUID = patientUID
        self.birthDate = birthDate; self.studyInstanceUID = studyInstanceUID
    }
    var nameAndID: String { personText(name: name, patientID: patientID) }
}

public struct SurgicalProcedureLogRow: Equatable {
    public var sourceRow: Int
    public var sourcePath: String
    public var procedureDate: Date?
    public var dateText: String
    public var name: String
    public var patientID: String
    public var operation: String
    public var diagnosis: String
    public var results: String
    public var optics: String
    public var assistants: String
}

/// How the dates with slashes of a log are written.
public enum SurgicalDateOrder: Sendable {
    case dayFirst, monthFirst

    /// The order in which people of `locale` write a date.
    static func usual(in locale: Locale) -> SurgicalDateOrder {
        let format = DateFormatter.dateFormat(fromTemplate: "dMyyyy", options: 0, locale: locale) ?? ""
        guard let day = format.firstIndex(of: "d"), let month = format.firstIndex(of: "M") else { return .monthFirst }
        return day < month ? .dayFirst : .monthFirst
    }

    /// The order of the whole column, as one date alone may not say it: the rows
    /// that can only be read one way decide. Nil when none does, with the first
    /// date that would be another day in the other order, if there is one.
    static func of(_ column: [(row: Int, text: String)]) throws -> (order: SurgicalDateOrder?, example: String?) {
        var dayFirst: [Int] = [], monthFirst: [Int] = []
        var example: String?
        for (row, text) in column where isSlashDate(text) {
            switch (parseDate(text, order: .dayFirst), parseDate(text, order: .monthFirst)) {
            case (.some, nil): dayFirst.append(row)
            case (nil, .some): monthFirst.append(row)
            case (let day?, let month?) where day != month: example = example ?? text
            default: break
            }
        }
        guard dayFirst.isEmpty || monthFirst.isEmpty else {
            throw SurgicalProcedureImportError.mixedDates(dayFirst: dayFirst, monthFirst: monthFirst)
        }
        return (dayFirst.isEmpty ? (monthFirst.isEmpty ? nil : .monthFirst) : .dayFirst, example)
    }
}

public struct SurgicalProcedureTable: Equatable {
    public var sourcePath: String
    public var rows: [SurgicalProcedureLogRow]
    /// A row whose date shows the order they are read in, when any has slashes.
    public private(set) var dateExample: SurgicalProcedureLogRow?

    /// Reads the dates of the rows, in the order the column says, or in
    /// `dateOrder` when it says none.
    init(sourcePath: String, rows: [SurgicalProcedureLogRow], dateOrder: SurgicalDateOrder?) throws {
        let found = try SurgicalDateOrder.of(rows.map { ($0.sourceRow, $0.dateText) })
        if let example = found.example, found.order == nil, dateOrder == nil {
            throw SurgicalProcedureImportError.ambiguousDates(example: example)
        }
        let order = found.order ?? dateOrder ?? .monthFirst
        self.sourcePath = sourcePath
        self.rows = rows.map { row in
            var row = row
            row.procedureDate = parseDate(row.dateText, order: order)
            return row
        }
        dateExample = self.rows.first { $0.dateText == found.example } ?? self.rows.first { isSlashDate($0.dateText) && $0.procedureDate != nil }
    }
}

public struct SurgicalProcedureRecord: Equatable, Codable, Sendable {
    public var eventID: String
    public var patientKey: String
    public var procedureDate: Date
    public var sourcePatientName: String
    public var sourcePatientID: String
    public var matchedPatientName: String
    public var matchedPatientID: String
    public var matchedPatientUID: String
    public var matchedBirthDate: Date?
    public var anchorStudyInstanceUID: String
    public var operation: String
    public var diagnosis: String
    public var results: String
    public var optics: String
    public var assistants: String
    public var sourceFile: String
    public var sourceRow: Int
    public var sourceFingerprint: String
    public var importedAt: Date
    public var updatedAt: Date
    public var sopClassUID: String = SurgicalProcedureImport.basicTextSRSOPClassUID
    public var modality: String = "SR"
    public var sopInstanceUID: String = ""
    public var seriesInstanceUID: String = ""
    public var studyInstanceUID: String = ""
    /// `patientIDKey` of `sourcePatientID`, which a report has in its place.
    public var sourceIDKey: String? = nil

    /// The study made to hold this report alone. Empty when the report is in
    /// another one: a merge of studies writes the UID of the study that stays in
    /// the file, and that study has its images to show.
    var reportStudyInstanceUID: String {
        // The first reports have UIDs with the leading zero that is dropped now.
        let made = studyInstanceUID.hasPrefix("2.25.") ? "2.25." + studyInstanceUID.dropFirst(5).drop { $0 == "0" } : ""
        return made == dicomUID(for: eventID, component: "study") ? studyInstanceUID : ""
    }
}

public struct SurgicalProcedurePreviewRow: Equatable {
    /// The row of the log, as a spreadsheet numbers it.
    public var row: Int
    public var action: SurgicalProcedurePreviewAction
    public var patient: String
    /// Why the line is left out, asks for its patient, or is to be checked: the
    /// log names the patient in part, or otherwise.
    public var details = ""
    public var record: SurgicalProcedureRecord? = nil
    /// The people a line in review can be about.
    public var candidates: [SurgicalProcedurePatient] = []
    public var source: SurgicalProcedureLogRow

    /// The patient the record is made for, or what the log says.
    public var patientText: String {
        guard let record else { return personText(name: patient, patientID: source.patientID) }
        return personText(name: record.matchedPatientName, patientID: record.matchedPatientID)
    }
}

public struct SurgicalProcedurePreview: Equatable {
    public let table: SurgicalProcedureTable
    public let existing: [SurgicalProcedureRecord]
    /// The patients chosen for the lines in review.
    public private(set) var choices: [Int: SurgicalProcedurePatient]
    public private(set) var rows: [SurgicalProcedurePreviewRow]
    private let matches: [Int: PatientMatch]

    fileprivate init(table: SurgicalProcedureTable, existing: [SurgicalProcedureRecord], matches: [Int: PatientMatch],
                     choices: [Int: SurgicalProcedurePatient]) {
        self.table = table
        self.existing = existing
        self.matches = matches
        self.choices = choices
        rows = SurgicalProcedureImport.rows(table: table, existing: existing, matches: matches, choices: choices)
    }

    public var changes: [SurgicalProcedurePreviewRow] { rows.filter { $0.action == .add || $0.action == .update } }

    /// The rows to look at before importing: those in review, and those whose
    /// name is not the patient's.
    public var rowsToCheck: [Int] {
        rows.filter { $0.action == .review || $0.record != nil && $0.details.isEmpty == false }.map(\.row)
    }

    /// The totals, in one line.
    public var summary: String {
        func count(_ action: SurgicalProcedurePreviewAction) -> Int { rows.filter { $0.action == action }.count }
        return String(format: NSLocalizedString("Add %1$ld, update %2$ld, unchanged %3$ld, skipped %4$ld, review %5$ld.", comment: "Totals of the preview of a surgical log"),
                      count(.add), count(.update), count(.unchanged), count(.skipped), count(.review))
    }

    /// The preview with the patient of a line in review chosen among its
    /// candidates, or left to choose. Every line is compared again with the
    /// records there are, so a line confirmed in a former import is unchanged.
    public func confirming(row: Int, as patient: SurgicalProcedurePatient?) -> SurgicalProcedurePreview {
        guard let item = rows.first(where: { $0.row == row }), patient.map({ item.candidates.contains($0) }) ?? true else { return self }
        var choices = choices
        choices[row] = patient
        return SurgicalProcedurePreview(table: table, existing: existing, matches: matches, choices: choices)
    }
}

public struct SurgicalProcedureCommitResult: Equatable {
    public var inserted: Int
    public var updated: Int
    public var unchanged: Int
}

public struct SurgicalProcedureTimelineEvent: Equatable {
    public var eventID: String
    public var date: Date
    public var operation: String
    public var diagnosis: String
    public var patientName: String
    public var patientID: String
    public var displayModality: String
    public var dicomModality: String
    /// The study made for the report, which holds nothing else; empty for a
    /// report that was merged into another study.
    public var reportStudyInstanceUID: String
    public var displayTitle: String { operation.isEmpty ? "Surgery" : "Surgery: \(operation)" }

    public func displayValue(forColumn identifier: String) -> String {
        switch identifier {
        case "name": return displayTitle
        case "patientID": return patientID
        case "modality": return displayModality
        case "studyName", "seriesDescription": return diagnosis
        case "noFiles", "numberOfImages": return "0"
        default: return ""
        }
    }

    public func detailsHTML() -> String {
        let body = [
            ("Operation", operation),
            ("Diagnosis", diagnosis),
        ].compactMap { title, value -> String? in
            guard value.isEmpty == false else { return nil }
            let escaped = value
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            return "<section><h2>\(title)</h2><p>\(escaped)</p></section>"
        }.joined()
        return "<!doctype html><html><body><header><h1>Surgical Procedure</h1></header>\(body)</body></html>"
    }
}

@objc(HorosSurgicalProcedureImportSession)
public final class SurgicalProcedureImportSession: NSObject {
    private var preview: SurgicalProcedurePreview?
    private var filed: [(path: String, record: SurgicalProcedureRecord)] = []
    var rows: [SurgicalProcedurePreviewRow] { preview?.rows ?? [] }
    var rowsToCheck: [Int] { preview?.rowsToCheck ?? [] }
    @objc public var summary: String { preview?.summary ?? "" }
    @objc public var changeCount: Int { preview?.changes.count ?? 0 }
    /// The files of the reports the last commit updated, which the new files
    /// replace once they are in the database.
    @objc public private(set) var formerReportPaths: [String] = []

    @objc(prepareCSVAtPath:patients:existingPaths:error:)
    public func prepareCSV(atPath path: String, patients: [[AnyHashable: Any]], existingPaths: [String]) throws {
        try prepareCSV(atPath: path, patients: patients, existingPaths: existingPaths, dateOrder: nil)
    }

    func prepareCSV(atPath path: String, patients: [[AnyHashable: Any]], existingPaths: [String], dateOrder: SurgicalDateOrder?) throws {
        let text = try SurgicalProcedureImport.logText(of: Data(contentsOf: URL(fileURLWithPath: path)))
        let table = try SurgicalProcedureImport.parseCSV(text, sourcePath: path, dateOrder: dateOrder)
        let people = SurgicalProcedureImport.patients(from: patients)
        filed = SurgicalProcedureImport.reports(atPaths: existingPaths)
        preview = SurgicalProcedureImport.preview(table: table, patients: people, existing: filed.map(\.record))
    }

    /// A row of the log whose date shows the order they are read in.
    var dateExample: SurgicalProcedureLogRow? { preview?.table.dateExample }

    /// Chooses the patient of a line in review, or leaves it in review.
    func choose(_ patient: SurgicalProcedurePatient?, forRow row: Int) {
        preview = preview?.confirming(row: row, as: patient)
    }

    /// The patient chosen for a line in review.
    func choice(forRow row: Int) -> SurgicalProcedurePatient? { preview?.choices[row] }

    @objc(commitToDirectory:error:)
    public func commit(toDirectory directory: String) throws -> [String] {
        guard let preview else {
            throw SurgicalProcedureImportError.writeFailed(NSLocalizedString("The surgical log could not be read.", comment: ""))
        }
        var store = preview.existing
        _ = try SurgicalProcedureImport.commit(preview, into: &store, now: Date())
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let changed = Set(preview.changes.compactMap(\.record?.eventID))
        var paths: [String] = []
        for record in store where changed.contains(record.eventID) {
            let data = try SurgicalProcedureImport.encodeBasicTextSR(record)
            let file = record.sopInstanceUID.replacingOccurrences(of: ".", with: "-") + ".dcm"
            let path = (directory as NSString).appendingPathComponent(file)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            paths.append(path)
        }
        let updated = Set(preview.rows.filter { $0.action == .update }.compactMap(\.record?.eventID))
        formerReportPaths = filed.filter { updated.contains($0.record.eventID) }.map(\.path)
        return paths
    }
}

/// What a report says, as SurgicalReportReader reads it.
struct SurgicalReportContent: Sendable {
    /// The code of the item that holds the record.
    static let recordCode = "RECORDJSON"

    var sopClassUID = ""
    var sopInstanceUID = ""
    var seriesInstanceUID = ""
    var studyInstanceUID = ""
    var seriesDescription = ""
    var modality = ""
    var patientName = ""
    var patientID = ""
    var patientBirthDate = ""
    var recordJSON: String?
}

private struct ReadReport: Sendable {
    var modified: Date
    var record: SurgicalProcedureRecord?
}

/// The reports read last, by path.
private let readReports = Mutex<[String: ReadReport]>([:])

/// The records a preview compares with. The identity of an event is made from
/// the patient chosen when it was imported, so a study that arrives later can
/// give the same line of a log another one. The patient ID says it is the same
/// person; a name does not, and birth dates that disagree say it is not.
private struct FiledProcedures {
    private let byEvent: [String: SurgicalProcedureRecord]
    private var byProcedure: [String: [SurgicalProcedureRecord]] = [:]

    init(_ records: [SurgicalProcedureRecord]) {
        byEvent = Dictionary(uniqueKeysWithValues: records.map { ($0.eventID, $0) })
        for record in records {
            for key in Self.procedureKeys(of: record) { byProcedure[key, default: []].append(record) }
        }
    }

    /// The record of this event, under its identity or under the one a former
    /// choice of patient gave it.
    func record(of prepared: SurgicalProcedureRecord, occurrence: Int) -> SurgicalProcedureRecord? {
        if let same = byEvent[prepared.eventID] { return same }
        let former = Self.procedureKeys(of: prepared).flatMap { byProcedure[$0] ?? [] }.compactMap { other -> SurgicalProcedureRecord? in
            let identity = eventIdentity(patientKey: other.patientKey, date: other.procedureDate, operation: other.operation)
            guard let record = byEvent[madeEventID(identity: identity, occurrence: occurrence)] else { return nil }
            return Self.birthDatesDisagree(prepared, record) ? nil : record
        }
        return former.max { $0.updatedAt < $1.updatedAt }
    }

    private static func procedureKeys(of record: SurgicalProcedureRecord) -> [String] {
        let day = calendarDateString(record.procedureDate)
        let operation = normalizedOperation(record.operation)
        return Set([record.sourceIDKey ?? patientIDKey(record.sourcePatientID), patientIDKey(record.matchedPatientID)]).filter { $0.isEmpty == false }
            .map { "\($0)|\(day)|\(operation)" }
    }

    private static func birthDatesDisagree(_ lhs: SurgicalProcedureRecord, _ rhs: SurgicalProcedureRecord) -> Bool {
        guard let left = lhs.matchedBirthDate, let right = rhs.matchedBirthDate else { return false }
        return calendarDateString(left) != calendarDateString(right)
    }
}

private func eventIdentity(patientKey: String, date: Date, operation: String) -> String {
    "\(patientKey)|\(calendarDateString(date))|\(normalizedOperation(operation))"
}

private func madeEventID(identity: String, occurrence: Int) -> String {
    sha256(occurrence == 0 ? identity : "\(identity)|occurrence:\(occurrence + 1)")
}

private struct MaterialFields: Equatable {
    var procedureDate: String
    var operation: String
    var diagnosis: String
    var results: String
    var optics: String
    var assistants: String
}

private func materialFields(_ record: SurgicalProcedureRecord) -> MaterialFields {
    MaterialFields(procedureDate: calendarDateString(record.procedureDate), operation: record.operation,
                   diagnosis: record.diagnosis, results: record.results, optics: record.optics, assistants: record.assistants)
}

private struct PatientMatcher {
    let patients: [SurgicalProcedurePatient]
    /// The studies that exist only to hold a report: they say who the patient
    /// was when it was written, in the spelling of that file, so they neither
    /// compete with a study of the patient nor make a match ambiguous.
    let reportStudies: Set<String>
    /// The places in `patients` of the studies of an ID, the current one or a
    /// historical one, and of an exact name: a log is matched line by line, and
    /// making the keys of every study for each line took seconds.
    private let byID: [String: [Int]]
    private let byName: [String: [Int]]

    init(patients: [SurgicalProcedurePatient], reportStudies: Set<String>) {
        self.patients = patients
        self.reportStudies = reportStudies
        var byID: [String: [Int]] = [:], byName: [String: [Int]] = [:]
        for (index, patient) in patients.enumerated() {
            for id in Set([normalizeID(patient.patientID)] + historicalIDs(patient)) where id.isEmpty == false {
                byID[id, default: []].append(index)
            }
            let name = exactNameKey(patient.name)
            if name.isEmpty == false { byName[name, default: []].append(index) }
        }
        self.byID = byID
        self.byName = byName
    }

    func match(name: String, patientID: String) -> PatientMatch {
        let id = normalizeID(patientID)
        if id.isEmpty == false {
            let candidates = (byID[id] ?? []).map { patients[$0] }
            if candidates.isEmpty {
                return .unmatched(NSLocalizedString("No patient identifier matched this row.", comment: ""))
            }
            let compatible = candidates.filter { namesAreCompatible(name, $0.name) }
            if compatible.isEmpty == false { return choose(compatible) }
            // Another order of the names, or a married one, leaves a word in
            // common. Without one the ID may be mistyped, and be somebody else's.
            guard candidates.contains(where: { namesShareAWord(name, $0.name) }) else {
                return .review(NSLocalizedString("This ID belongs to a patient with another name.", comment: "Reason a row of a surgical log is in review"), people(ofImages(candidates)))
            }
            return choose(candidates)
        }
        let exact = (byName[exactNameKey(name)] ?? []).map { patients[$0] }
        // A name alone does not tell two people apart: another ID under another
        // patient UID is another person.
        let found = ofImages(exact)
        if Set(found.map { normalizeID($0.patientID) }).count > 1, Set(found.map(\.patientUID)).count > 1 {
            return .review(NSLocalizedString("The patient match is ambiguous and needs confirmation.", comment: ""), people(found))
        }
        if exact.isEmpty == false { return choose(exact) }
        return .unmatched(NSLocalizedString("No patient identifier matched this row.", comment: ""))
    }
    private func choose(_ found: [SurgicalProcedurePatient]) -> PatientMatch {
        guard found.isEmpty == false else {
            return .unmatched(NSLocalizedString("No patient identifier matched this row.", comment: ""))
        }
        let candidates = ofImages(found)
        let births = Set(candidates.compactMap(\.birthDate).map(calendarDateString))
        let names = Set(candidates.map { primaryNameKey($0.name) }.filter { $0.isEmpty == false })
        if births.count > 1 || names.count > 1 {
            return .review(NSLocalizedString("The patient match is ambiguous and needs confirmation.", comment: ""), people(candidates))
        }
        // The studies come in no order, and the identity of the event and its
        // UIDs are made from the patient chosen here: an import that chose another
        // of the same person's studies would add the same procedures again.
        return .matched(candidates.min { identityOrder($0) < identityOrder($1) } ?? candidates[0])
    }
    /// These studies less the ones that only hold a report, unless there are no others.
    private func ofImages(_ found: [SurgicalProcedurePatient]) -> [SurgicalProcedurePatient] {
        let ofImages = found.filter { reportStudies.contains($0.studyInstanceUID) == false }
        return ofImages.isEmpty ? found : ofImages
    }
    /// One of the studies of each person among these, by name.
    private func people(_ found: [SurgicalProcedurePatient]) -> [SurgicalProcedurePatient] {
        let byPerson = Dictionary(grouping: found) {
            "\(exactNameKey($0.name))|\(normalizeID($0.patientID))|\($0.birthDate.map(calendarDateString) ?? "")"
        }
        return byPerson.sorted { $0.key < $1.key }.compactMap { $0.value.min { identityOrder($0) < identityOrder($1) } }
    }
    private func identityOrder(_ patient: SurgicalProcedurePatient) -> (Int, String, String) {
        (patient.birthDate == nil ? 1 : 0, patient.patientUID, patient.studyInstanceUID)
    }
}

private enum PatientMatch: Equatable {
    case matched(SurgicalProcedurePatient)
    case unmatched(String)
    case review(String, [SurgicalProcedurePatient])
}

/// A person as the preview names one.
private func personText(name: String, patientID: String) -> String {
    let name = shownPatientName(name)
    return patientID.isEmpty ? name : "\(name) (\(patientID))"
}

/// A patient's name as the study list shows it: its components apart by spaces.
func shownPatientName(_ name: String) -> String {
    name.replacingOccurrences(of: "^", with: " ").trimmingCharacters(in: .whitespaces)
}

private func historicalIDs(_ patient: SurgicalProcedurePatient) -> [String] {
    let pieces = patient.patientUID.split(separator: "-").map(String.init)
    guard pieces.count >= 3 else { return [] }
    let id = normalizeID(pieces[1..<(pieces.count - 1)].joined(separator: "-"))
    return id.isEmpty ? [] : [id]
}

/// One record for each event, the one updated last: the same report can be
/// indexed twice when two studies of the database keep its Study Instance UID
/// under different patients.
private func latestRecordOfEachEvent(_ records: [SurgicalProcedureRecord]) -> [SurgicalProcedureRecord] {
    // Not `>=`: between two dates it is a Foundation symbol only macOS 27.2 has.
    let latest = Dictionary(records.map { ($0.eventID, $0) }, uniquingKeysWith: { $0.updatedAt < $1.updatedAt ? $1 : $0 })
    var seen = Set<String>()
    return records.compactMap { seen.insert($0.eventID).inserted ? latest[$0.eventID] : nil }
}

private func assignUIDs(_ record: inout SurgicalProcedureRecord) {
    if record.sopInstanceUID.isEmpty { record.sopInstanceUID = dicomUID(for: record.eventID, component: "sop") }
    if record.seriesInstanceUID.isEmpty { record.seriesInstanceUID = dicomUID(for: record.eventID, component: "series") }
    if record.studyInstanceUID.isEmpty { record.studyInstanceUID = dicomUID(for: record.eventID, component: "study") }
}

/// DICOM forbids a leading zero in a UID component. A report keeps the UIDs it
/// was filed with, even one written with that zero, as they are its identity in
/// the database; this makes the UIDs of new ones, the same for an event whose
/// digits start with no zero.
private func dicomUID(for eventID: String, component: String) -> String {
    let digest = SHA256.hash(data: Data("horos-surgical|\(eventID)|\(component)".utf8))
    return "2.25." + digest.prefix(12).map { String(format: "%03d", $0) }.joined().drop { $0 == "0" }
}

/// What the record of a report has for a patient ID: it says that two are the
/// same without being one.
private func patientIDKey(_ patientID: String) -> String {
    let id = normalizeID(patientID)
    return id.isEmpty ? "" : sha256("horos-surgical|patient-id|\(id)")
}

/// The record as a report holds it. Who the patient is is in the header alone,
/// where an anonymization or a correction reaches it, and the log's path is
/// nowhere. The fields stay, empty: former versions do not read a record
/// without them.
private func encodeJSON(_ filed: SurgicalProcedureRecord) throws -> String {
    var record = filed
    record.sourceIDKey = filed.sourceIDKey ?? patientIDKey(filed.sourcePatientID)
    record.sourcePatientName = ""
    record.sourcePatientID = ""
    record.matchedPatientName = ""
    record.matchedPatientID = ""
    record.matchedPatientUID = ""
    record.matchedBirthDate = nil
    record.sourceFile = ""
    record.sourceFingerprint = ""
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(record)
    guard let json = String(data: data, encoding: .utf8) else {
        throw SurgicalProcedureImportError.writeFailed(NSLocalizedString("The surgical procedure records could not be written: the database changed after this preview was created.", comment: ""))
    }
    return json
}

private func decodeJSON(_ json: String) -> SurgicalProcedureRecord? {
    guard let data = json.data(using: .utf8) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    return try? decoder.decode(SurgicalProcedureRecord.self, from: data)
}

private func writeStructuredReport(sopClassUID: String, seriesDescription: String, record: SurgicalProcedureRecord, json: String?, extraText: String?) throws -> Data {
    var working = record
    assignUIDs(&working)
    let da = calendarDateCompact(working.procedureDate)
    var dataset = DicomBuffer()
    // The text below is UTF-8. Without this a reader takes it for Latin-1, and
    // an accented name becomes another patient.
    dataset.cs(0x0008, 0x0005, "ISO_IR 192")
    dataset.ui(0x0008, 0x0016, sopClassUID)
    dataset.ui(0x0008, 0x0018, working.sopInstanceUID)
    dataset.da(0x0008, 0x0020, da)
    dataset.da(0x0008, 0x0023, da)
    dataset.tm(0x0008, 0x0030, "120000")
    dataset.tm(0x0008, 0x0033, "120000")
    dataset.cs(0x0008, 0x0060, "SR")
    dataset.lo(0x0008, 0x0070, "IsiX DICOM Viewer")
    dataset.lo(0x0008, 0x1030, "Surgical Procedure")
    dataset.lo(0x0008, 0x103E, seriesDescription)
    dataset.pn(0x0010, 0x0010, working.matchedPatientName)
    dataset.lo(0x0010, 0x0020, working.matchedPatientID)
    if let birth = working.matchedBirthDate { dataset.da(0x0010, 0x0030, calendarDateCompact(birth)) }
    dataset.ui(0x0020, 0x000D, working.studyInstanceUID)
    dataset.ui(0x0020, 0x000E, working.seriesInstanceUID)
    dataset.integerString(0x0020, 0x0011, "1")
    dataset.integerString(0x0020, 0x0013, "1")
    dataset.cs(0x0040, 0xA040, "CONTAINER")
    dataset.sq(0x0040, 0xA043, [codeItem("18748-4", "LN", "Diagnostic Imaging Report")])
    dataset.cs(0x0040, 0xA050, "SEPARATE")
    dataset.cs(0x0040, 0xA491, "COMPLETE")
    dataset.cs(0x0040, 0xA493, "UNVERIFIED")
    var items: [Data] = []
    if let extraText {
        items.append(textItem("FINDINGS", "99HOROS", "Findings", extraText))
    } else {
        items.append(textItem("OPERATION", "99HOROS", "Operation", working.operation))
        items.append(textItem("DIAGNOSIS", "99HOROS", "Diagnosis", working.diagnosis))
        items.append(textItem("RESULTS", "99HOROS", "Results", working.results))
        items.append(textItem("OPTICS", "99HOROS", "Optics", working.optics))
        items.append(textItem("ASSISTANTS", "99HOROS", "Assistants", working.assistants))
        if let json { items.append(textItem(SurgicalReportContent.recordCode, "99HOROS", "Horos Surgical Procedure Record", json)) }
    }
    dataset.sq(0x0040, 0xA730, items)
    var meta = DicomBuffer()
    meta.ob(0x0002, 0x0001, Data([0x00, 0x01]))
    meta.ui(0x0002, 0x0002, sopClassUID)
    meta.ui(0x0002, 0x0003, working.sopInstanceUID)
    meta.ui(0x0002, 0x0010, "1.2.840.10008.1.2.1")
    meta.ui(0x0002, 0x0012, "2.25.383000000000")
    meta.sh(0x0002, 0x0013, "HOROS383")
    var file = Data(count: 128)
    file.append(contentsOf: [0x44, 0x49, 0x43, 0x4D])
    file.append(meta.bytes)
    file.append(dataset.bytes)
    return file
}

private func textItem(_ value: String, _ scheme: String, _ meaning: String, _ text: String) -> Data {
    var item = DicomBuffer()
    item.cs(0x0040, 0xA040, "TEXT")
    item.sq(0x0040, 0xA043, [codeItem(value, scheme, meaning)])
    item.ut(0x0040, 0xA160, text)
    return item.bytes
}

private func codeItem(_ value: String, _ scheme: String, _ meaning: String) -> Data {
    var item = DicomBuffer()
    item.sh(0x0008, 0x0100, value)
    item.sh(0x0008, 0x0102, scheme)
    item.lo(0x0008, 0x0104, meaning)
    return item.bytes
}

private struct DicomBuffer {
    var bytes = Data()
    private let longVR: Set<String> = ["OB", "OD", "OF", "OL", "OW", "SQ", "UC", "UN", "UR", "UT"]
    mutating func cs(_ g: UInt16, _ e: UInt16, _ value: String) { put(g, e, vr: "CS", data: Data(value.utf8), pad: 0x20) }
    mutating func sh(_ g: UInt16, _ e: UInt16, _ value: String) { put(g, e, vr: "SH", string: value, pad: 0x20) }
    mutating func lo(_ g: UInt16, _ e: UInt16, _ value: String) { put(g, e, vr: "LO", string: value, pad: 0x20) }
    mutating func pn(_ g: UInt16, _ e: UInt16, _ value: String) { put(g, e, vr: "PN", string: value, pad: 0x20) }
    mutating func da(_ g: UInt16, _ e: UInt16, _ value: String) { put(g, e, vr: "DA", string: value, pad: 0x20) }
    mutating func tm(_ g: UInt16, _ e: UInt16, _ value: String) { put(g, e, vr: "TM", string: value, pad: 0x20) }
    mutating func integerString(_ g: UInt16, _ e: UInt16, _ value: String) { put(g, e, vr: "IS", string: value, pad: 0x20) }
    mutating func ui(_ g: UInt16, _ e: UInt16, _ value: String) { put(g, e, vr: "UI", string: value, pad: 0x00) }
    mutating func ut(_ g: UInt16, _ e: UInt16, _ value: String) { put(g, e, vr: "UT", data: Data(value.utf8), pad: 0x20) }
    mutating func ob(_ g: UInt16, _ e: UInt16, _ value: Data) { put(g, e, vr: "OB", data: value, pad: 0x00) }
    mutating func sq(_ g: UInt16, _ e: UInt16, _ items: [Data]) {
        var payload = Data()
        for item in items {
            payload.append(contentsOf: tagBytes(0xFFFE, 0xE000))
            var length = UInt32(item.count).littleEndian
            payload.append(Data(bytes: &length, count: 4))
            payload.append(item)
        }
        put(g, e, vr: "SQ", data: payload, pad: 0x00)
    }
    private mutating func put(_ g: UInt16, _ e: UInt16, vr: String, string: String, pad: UInt8) {
        put(g, e, vr: vr, data: Data(string.utf8), pad: pad)
    }
    private mutating func put(_ g: UInt16, _ e: UInt16, vr: String, data: Data, pad: UInt8) {
        bytes.append(contentsOf: tagBytes(g, e))
        bytes.append(contentsOf: vr.utf8)
        var value = data
        if value.count % 2 == 1 { value.append(pad) }
        if longVR.contains(vr) {
            bytes.append(contentsOf: [0, 0])
            var length = UInt32(value.count).littleEndian
            bytes.append(Data(bytes: &length, count: 4))
        } else {
            var length = UInt16(value.count).littleEndian
            bytes.append(Data(bytes: &length, count: 2))
        }
        bytes.append(value)
    }
}

private func tagBytes(_ g: UInt16, _ e: UInt16) -> Data {
    var group = g.littleEndian
    var element = e.littleEndian
    var data = Data()
    data.append(Data(bytes: &group, count: 2))
    data.append(Data(bytes: &element, count: 2))
    return data
}

private struct NumbersLogJSON: Decodable {
    var headerRow: Int
    var rows: [[String]]

    enum CodingKeys: String, CodingKey { case headerRow, rows }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        headerRow = try container.decodeIfPresent(Int.self, forKey: .headerRow) ?? 1
        rows = try container.decode([[String]].self, forKey: .rows)
    }
}

private enum SurgicalNumbersReader {
    static let script = #"""
    function run(argv) {
        var numbers = Application(argv[0]);
        var document = numbers.open(Path(argv[1]));
        try {
            var required = ['Date', 'Name', 'ID', 'Operation', 'Diagnosis', 'Results', 'Optics', 'Assistants'];
            var matches = [];
            var sheets = document.sheets();
            function normalized(value) { return String(value == null ? '' : value).trim().toLowerCase(); }
            function cellText(value, formatted) {
                if (value instanceof Date) {
                    function pad(n) { return ('0' + n).slice(-2); }
                    return value.getUTCFullYear() + '-' + pad(value.getUTCMonth() + 1) + '-' + pad(value.getUTCDate());
                }
                if (value == null) return formatted == null ? '' : String(formatted);
                if (typeof value === 'number' && /^0\d+$/.test(String(formatted))) return String(formatted);
                return String(value);
            }
            for (var s = 0; s < sheets.length; s++) {
                var tables = sheets[s].tables();
                for (var t = 0; t < tables.length; t++) {
                    var table = tables[t];
                    var count = table.rowCount();
                    for (var h = 0; h < Math.min(20, count); h++) {
                        var header = table.rows[h].cells.value().map(normalized);
                        if (!required.every(function (name) { return header.indexOf(name.toLowerCase()) >= 0; })) continue;
                        required.forEach(function (name) {
                            if (header.indexOf(name.toLowerCase()) !== header.lastIndexOf(name.toLowerCase()))
                                throw new Error('Duplicate column: ' + name);
                        });
                        var columns = required.map(function (name) {
                            var cells = table.columns[header.indexOf(name.toLowerCase())].cells;
                            var values = cells.value();
                            var formatted = cells.formattedValue();
                            return values.map(function (value, i) { return cellText(value, formatted[i]); });
                        });
                        var rows = [required];
                        var lastRow = count - table.footerRowCount();
                        if (columns.some(function (column) { return column.length !== count; }))
                            throw new Error('Numbers returned an incomplete column.');
                        for (var r = h + 1; r < lastRow; r++) {
                            rows.push(columns.map(function (column) { return column[r]; }));
                        }
                        matches.push({sheet: sheets[s].name(), table: table.name(), headerRow: h + 1, rows: rows});
                        break;
                    }
                }
            }
            if (matches.length !== 1) {
                throw new Error(matches.length === 0
                    ? 'No surgical log table found. Required columns: ' + required.join(', ')
                    : 'More than one surgical log table found: ' + matches.map(function (m) { return m.sheet + ' / ' + m.table; }).join(', '));
            }
            return JSON.stringify(matches[0]);
        } finally {
            document.close({saving: 'no'});
        }
    }
    """#
}

/// The separator of the columns: the one the line of titles has most of, out of
/// quotes. Spreadsheets write a semicolon where the comma is the decimal mark.
private func csvSeparator(of text: String) -> Character {
    let separators: [Character] = [",", ";", "\t"]
    var counts: [Character: Int] = [:]
    var quoted = false
    var hasText = false
    for ch in text {
        if ch == "\"" {
            quoted.toggle()
        } else if quoted {
            hasText = true
        } else if ch == "\n" || ch == "\r" || ch == "\r\n" {
            if hasText { break }
            counts = [:]
        } else if separators.contains(ch) {
            counts[ch, default: 0] += 1
        } else {
            hasText = true
        }
    }
    return separators.reduce(separators[0]) { counts[$1, default: 0] > counts[$0, default: 0] ? $1 : $0 }
}

/// The records of the text, the blank ones included, so that the place of one
/// is its row in a spreadsheet.
private func csvRecords(_ text: String, separator: Character) throws -> [[String]] {
    let invalid = SurgicalProcedureImportError.invalidFile(NSLocalizedString("The surgical log could not be read.", comment: ""))
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var quoted = false
    var closedQuote = false
    var i = text.startIndex
    while i < text.endIndex {
        let ch = text[i]
        if quoted {
            if ch == "\"" {
                let next = text.index(after: i)
                if next < text.endIndex, text[next] == "\"" {
                    field.append("\"")
                    i = next
                } else {
                    quoted = false
                    closedQuote = true
                }
            } else {
                field.append(ch)
            }
        } else if ch == "\"" {
            guard !closedQuote, field.trimmingCharacters(in: .whitespaces).isEmpty else { throw invalid }
            quoted = true
        } else if ch == separator {
            row.append(field)
            field = ""
            closedQuote = false
        } else if ch == "\n" || ch == "\r" || ch == "\r\n" {
            // Swift represents the two scalars of CRLF as a single Character.
            row.append(field)
            rows.append(row)
            row = []
            field = ""
            closedQuote = false
        } else {
            guard !closedQuote || ch.isWhitespace else { throw invalid }
            field.append(ch)
        }
        i = text.index(after: i)
    }
    if quoted { throw invalid }
    row.append(field)
    rows.append(row)
    return rows
}

private func clean(_ value: String) -> String {
    value.trimmingCharacters(in: CharacterSet.whitespaces).trimmingCharacters(in: CharacterSet.newlines)
}

private func folded(_ value: String) -> String {
    clean(value).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).uppercased()
}

private func normalizeID(_ value: String) -> String {
    folded(value).unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(String.init).joined()
}

private func nameTokens(_ value: String) -> [String] {
    folded(value).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.isEmpty == false }
}

private func exactNameKey(_ value: String) -> String { nameTokens(value).joined(separator: " ") }
private func primaryNameKey(_ value: String) -> String { nameTokens(value).prefix(2).joined(separator: " ") }
private func normalizedOperation(_ value: String) -> String { nameTokens(value).joined(separator: " ") }

private func namesAreCompatible(_ lhs: String, _ rhs: String) -> Bool {
    let exact = exactNameKey(lhs)
    if exact.isEmpty == false, exact == exactNameKey(rhs) { return true }
    let primary = primaryNameKey(lhs)
    return primary.isEmpty == false && primary == primaryNameKey(rhs)
}

/// The words that join two names, which many people have, and single letters.
private let nameParticles: Set<String> = ["DA", "DAS", "DE", "DEL", "DELLA", "DEN", "DER", "DI", "DO", "DOS", "DU", "LA", "VAN", "VON"]

/// A name of UTF-8 bytes read as Latin-1, as it is in the database for a report
/// that did not say its character set, the way it was written; any other as it is.
private func readable(_ name: String) -> String {
    name.data(using: .isoLatin1).flatMap { String(data: $0, encoding: .utf8) } ?? name
}

private func namesShareAWord(_ lhs: String, _ rhs: String) -> Bool {
    func words(_ name: String) -> Set<String> {
        Set(nameTokens(readable(name)).filter { nameParticles.contains($0) == false && ($0.utf8.count > 1) })
    }
    return words(lhs).isDisjoint(with: words(rhs)) == false
}

private func sha256(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// The day as yyyy-MM-dd. It is asked several times for each line of a log and
/// each report, too often to set up a formatter for it.
private func calendarDateString(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let day = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04ld-%02ld-%02ld", day.year ?? 0, day.month ?? 0, day.day ?? 0)
}

private func calendarDateCompact(_ date: Date) -> String {
    calendarDateString(date).replacingOccurrences(of: "-", with: "")
}

private let slashDate = #"^\d{1,2}/\d{1,2}/\d{4}$"#

private func isSlashDate(_ value: String) -> Bool {
    clean(value).range(of: slashDate, options: .regularExpression) != nil
}

private func parseDate(_ value: String, order: SurgicalDateOrder) -> Date? {
    let input = clean(value)
    let choices: [(pattern: String, format: String)] = [
        (#"^[A-Za-z]{3,9}\s+\d{1,2},\s+\d{4}$"#, "MMM d, yyyy"),
        (#"^\d{1,2}\s+[A-Za-z]{3,9}\s+\d{4}$"#, "d MMM yyyy"),
        (#"^\d{4}-\d{1,2}-\d{1,2}$"#, "yyyy-MM-dd"),
        (slashDate, order == .dayFirst ? "d/M/yyyy" : "M/d/yyyy"),
        (#"^\d{1,2}\.\d{1,2}\.\d{4}$"#, "d.M.yyyy"),
        (#"^\d{1,2}-[A-Za-z]{3,9}-\d{4}$"#, "d-MMM-yyyy"),
    ]
    guard let choice = choices.first(where: { input.range(of: $0.pattern, options: .regularExpression) != nil }) else { return nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .current
    formatter.isLenient = false
    formatter.dateFormat = choice.format
    guard let date = formatter.date(from: input) else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date)
}
