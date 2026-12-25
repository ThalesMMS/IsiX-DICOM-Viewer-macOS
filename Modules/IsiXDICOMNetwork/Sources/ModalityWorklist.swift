//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// The Modality Worklist window's C-FIND: the nodes it asks, the identifier it
/// sends in the Modality Worklist Information Model - FIND, and the days it
/// asks for.
///
/// The identifier is the plugin API's worklist identifier, so that the window
/// and the plugins ask a node the same thing, with the Scheduled Station Name
/// added for the window's Station column.
public enum ModalityWorklistQuery {
    /// Modality Worklist Information Model - FIND.
    public static let abstractSyntax = PluginQueryKeys.worklistAbstractSyntax

    static let scheduledStationName = DICOMTag(0x0040, 0x0010)

    /// The days of the scheduled procedure steps asked for.
    public enum DateWindow: Equatable, Sendable {
        case today, tomorrow, nextSevenDays, anyDate
        case specific(Date), range(Date, Date)

        /// The first and last day of the window, nil for no date matching.
        public func days(around now: Date, calendar: Calendar = .current) -> (from: Date, to: Date)? {
            switch self {
            case .today: return (now, now)
            case .tomorrow:
                let next = calendar.date(byAdding: .day, value: 1, to: now) ?? now
                return (next, next)
            case .nextSevenDays: return (now, calendar.date(byAdding: .day, value: 6, to: now) ?? now)
            case .anyDate: return nil
            case .specific(let day): return (day, day)
            case .range(let start, let end): return (min(start, end), max(start, end))
            }
        }
    }

    public enum SearchField: Int, Sendable {
        case patientName, patientID, accessionNumber, procedure
    }

    public enum Period: Int, Sendable {
        case all, morning, afternoon

        var timeRange: String {
            switch self {
            case .all: return ""
            case .morning: return "000000-115959.999999"
            case .afternoon: return "120000-"
            }
        }

        func includes(_ time: String) -> Bool {
            guard self != .all else { return true }
            guard let hour = DICOMDateTime.time(time)?.hour else { return false }
            return self == .morning ? hour < 12 : hour >= 12
        }
    }

    /// Arrival is a property of the local database and can change between queries.
    public enum Receipt: Int, Sendable {
        case all, received, outstanding

        public func includes(received: Bool) -> Bool {
            self == .all || (self == .received) == received
        }
    }

    public struct Filter: Equatable, Sendable {
        public var dateWindow: DateWindow
        public var modalities: Set<String>
        public var stationAETitle: String?
        public var field: SearchField = .patientName
        public var text = ""
        public var period: Period = .all

        public init(dateWindow: DateWindow = .today, modality: String? = nil, stationAETitle: String? = nil) {
            self.dateWindow = dateWindow
            self.modalities = Set([nonBlank(modality)].compactMap { $0 })
            self.stationAETitle = stationAETitle
        }

        /// Multiple modalities are alternatives. Check the shift on every
        /// day separately, excluding steps with unknown times from either shift.
        public func includes(_ step: ScheduledProcedure) -> Bool {
            (modalities.isEmpty || modalities.contains(step.modality)) && period.includes(step.startTime)
        }
    }

    /// The keys of the identifier, each with its filter or empty to ask for it
    /// back. Throws for a filter DICOM cannot carry.
    public static func keys(for filter: Filter, now: Date = Date(), calendar: Calendar = .current)
        throws(PluginQueryKeys.Failure) -> [PluginQueryKeys.Key] {
        let days = filter.dateWindow.days(around: now, calendar: calendar)
        let text = nonBlank(filter.text)
        let contains = text.map { "*" + $0 + "*" }
        var keys = try PluginQueryKeys.identifier(level: .worklist, filters: .init(
            patientName: filter.field == .patientName ? contains?.replacingOccurrences(of: " ", with: "*") : nil,
            patientID: filter.field == .patientID ? text : nil,
            accessionNumber: filter.field == .accessionNumber ? text : nil,
            modality: filter.modalities.count == 1 ? filter.modalities.first : nil,
            description: filter.field == .procedure ? contains : nil,
            dateFrom: days?.from, dateTo: days?.to,
            scheduledStationAETitle: nonBlank(filter.stationAETitle)))
        // A combined DA/TM range spanning several dates can mean one
        // continuous interval. Send TM only for a single scheduled day.
        if let days, calendar.isDate(days.from, inSameDayAs: days.to),
           let index = keys.firstIndex(where: { $0.tag == PluginQueryKeys.scheduledStartTime }) {
            keys[index].value = filter.period.timeRange
        }
        keys.append(.init(scheduledStationName, "ScheduledStationName", inScheduledStep: true))
        return keys
    }

    /// The Locations entries the window asks: DIMSE nodes that are turned on,
    /// with an address, a port and the Worklist column checked, in the order
    /// of Locations.
    public static func nodes(_ nodes: [DICOMNode]) -> [DICOMNode] {
        nodes.filter { node in
            let address = node.address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return node.isDIMSE && node.isActivated && node.providesModalityWorklist && !address.isEmpty
                && node.port > 0 && node.port < 65536
        }
    }

    /// The name a node is shown by: its description, else its AE title.
    public static func name(of node: DICOMNode) -> String {
        let description = node.nodeDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return description.isEmpty ? (node.aeTitle ?? "") : description
    }

    /// A label can be shared by several locations. Keep selections tied
    /// to the endpoint even when Locations is reordered or edited.
    private static func endpoint(of node: DICOMNode) -> String {
        "\(node.aeTitle ?? "")@\(node.address ?? ""):\(node.port)"
    }

    public struct Source: Sendable, Identifiable {
        public let node: DICOMNode
        public let name: String
        public var id: String { endpoint(of: node) }

        public func isSelected(in selection: Set<String>) -> Bool {
            selection.isEmpty || selection.contains(id)
        }
    }

    public static func sources(_ entries: [DICOMNode]) -> [Source] {
        var seen = Set<String>()
        let unique = nodes(entries).filter { seen.insert(endpoint(of: $0)).inserted }
        let groups = Dictionary(grouping: unique, by: name(of:))
        return unique.map { node in
            let label = name(of: node)
            let title = groups[label]?.count == 1 && !label.isEmpty ? label : "\(label) (\(endpoint(of: node)))"
            return Source(node: node, name: title)
        }
    }

    private static func nonBlank(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

/// One scheduled procedure step of a worklist answer, as the window lists it.
public struct ScheduledProcedure: Equatable, Hashable, Sendable, Identifiable {
    /// The name of the node that answered it.
    public var node: String
    public var patientName: String
    public var patientID: String
    public var patientBirthDate: String
    public var patientSex: String
    public var accessionNumber: String
    public var studyInstanceUID: String
    public var referringPhysicianName: String
    public var requestedProcedureID: String
    public var requestedProcedureDescription: String
    public var stationAETitle: String
    public var stationName: String
    /// The DICOM date (DA) and time (TM) of the step's start, as answered.
    public var startDate: String
    public var startTime: String
    public var modality: String
    public var performingPhysicianName: String
    public var stepDescription: String
    public var stepID: String

    /// A match read as the values of its keys, by keyword; a missing key is
    /// empty. The values are trimmed of the spaces DICOM pads them with.
    public init(values: [String: String], node: String) {
        func value(_ keyword: String) -> String {
            values[keyword]?.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))) ?? ""
        }
        self.node = node
        patientName = value("PatientName")
        patientID = value("PatientID")
        patientBirthDate = value("PatientBirthDate")
        patientSex = value("PatientSex")
        accessionNumber = value("AccessionNumber")
        studyInstanceUID = value("StudyInstanceUID")
        referringPhysicianName = value("ReferringPhysicianName")
        requestedProcedureID = value("RequestedProcedureID")
        requestedProcedureDescription = value("RequestedProcedureDescription")
        stationAETitle = value("ScheduledStationAETitle")
        stationName = value("ScheduledStationName")
        startDate = value("ScheduledProcedureStepStartDate")
        startTime = value("ScheduledProcedureStepStartTime")
        modality = value("Modality")
        performingPhysicianName = value("ScheduledPerformingPhysicianName")
        stepDescription = value("ScheduledProcedureStepDescription")
        stepID = value("ScheduledProcedureStepID")
    }

    /// The same step answered twice by one node, or by a node listed twice,
    /// has one identity.
    public var id: String {
        [node, patientID, accessionNumber, requestedProcedureID, stepID, studyInstanceUID, startDate, startTime]
            .joined(separator: "\u{1F}")
    }

    /// The patient's name with the separators of its components as spaces.
    public var displayPatientName: String {
        patientName.split(separator: "=", omittingEmptySubsequences: false).first.map { alphabetic in
            alphabetic.split(separator: "^").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .joined(separator: " ")
        } ?? ""
    }

    /// What is done: the step's description, else the requested procedure's.
    public var procedureDescription: String {
        stepDescription.isEmpty ? requestedProcedureDescription : stepDescription
    }

    /// The day the step is scheduled for, at midnight in `calendar`'s time zone.
    public func scheduledDay(calendar: Calendar = .current) -> Date? {
        DICOMDateTime.day(startDate, calendar: calendar)
    }

    /// The start of the step in `calendar`'s time zone: its day, at its time
    /// when it has one.
    public func scheduledStart(calendar: Calendar = .current) -> Date? {
        guard let day = scheduledDay(calendar: calendar) else { return nil }
        guard let time = DICOMDateTime.time(startTime) else { return day }
        return calendar.date(bySettingHour: time.hour, minute: time.minute, second: time.second, of: day) ?? day
    }

    /// The answers of every node in one list: a step answered twice once, in
    /// the order they start, those without a date last.
    public static func merged(_ answers: [[ScheduledProcedure]], calendar: Calendar = .current) -> [ScheduledProcedure] {
        var seen = Set<String>()
        let unique = answers.joined().filter { seen.insert($0.id).inserted }
        let starts = Dictionary(unique.map { ($0.id, $0.scheduledStart(calendar: calendar)) }, uniquingKeysWith: { first, _ in first })
        return unique.enumerated().sorted { left, right in
            switch (starts[left.element.id] ?? nil, starts[right.element.id] ?? nil) {
            case let (a?, b?) where a != b: return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return left.offset < right.offset
            }
        }.map(\.element)
    }
}

/// The reading of DICOM dates (DA, YYYYMMDD) and times (TM, HH, HHMM or HHMMSS
/// with an optional fraction) of a worklist answer.
enum DICOMDateTime {
    /// The midnight `text` starts at in `calendar`'s time zone. A DICOM date is
    /// Gregorian whatever calendar the user has, whose years, months and days
    /// are others.
    static func day(_ text: String, calendar: Calendar) -> Date? {
        let digits = text.trimmingCharacters(in: .whitespaces)
        guard digits.count == 8, digits.allSatisfy(\.isASCII), let year = Int(digits.prefix(4)),
              let month = Int(digits.dropFirst(4).prefix(2)), let day = Int(digits.suffix(2)),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = gregorian.date(from: components),
              gregorian.component(.day, from: date) == day, gregorian.component(.month, from: date) == month else { return nil }
        return date
    }

    static func time(_ text: String) -> (hour: Int, minute: Int, second: Int)? {
        let whole = text.trimmingCharacters(in: .whitespaces).split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
        let digits = whole.replacingOccurrences(of: ":", with: "")
        guard [2, 4, 6].contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let parts = stride(from: 0, to: digits.count, by: 2).map { offset -> Int in
            let start = digits.index(digits.startIndex, offsetBy: offset)
            return Int(digits[start..<digits.index(start, offsetBy: 2)]) ?? 0
        }
        let hour = parts[0], minute = parts.count > 1 ? parts[1] : 0, second = parts.count > 2 ? parts[2] : 0
        guard hour < 24, minute < 60, second < 61 else { return nil }
        return (hour, minute, min(second, 59))
    }
}

/// A study of the database, as the worklist's matching sees it.
public struct ReceivedStudy: Hashable, Sendable {
    public var studyInstanceUID: String
    public var accessionNumber: String
    public var patientID: String
    /// The study's date and time, nil when the study has none.
    public var date: Date?

    public init(studyInstanceUID: String?, accessionNumber: String?, patientID: String?, date: Date?) {
        self.studyInstanceUID = studyInstanceUID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.accessionNumber = accessionNumber?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.patientID = patientID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.date = date
    }
}

/// How a scheduled procedure step was found among the received studies, from
/// the surest to the weakest. Nothing is written to the database: the window
/// only shows it.
public enum WorklistStudyMatch: Int, Comparable, Sendable {
    /// A study of the step's Patient ID was made on the day it is scheduled for.
    case patientIDOnScheduledDay = 1
    /// A study has the step's Accession Number, and no other Patient ID.
    case accessionNumber = 2
    /// A study has the Study Instance UID the worklist assigned to the step.
    case studyInstanceUID = 3

    public static func < (left: WorklistStudyMatch, right: WorklistStudyMatch) -> Bool { left.rawValue < right.rawValue }
}

/// The study a scheduled procedure step arrived as: how it was found, and
/// which study it is, so that the window can open it.
public struct WorklistReceivedStudy: Equatable, Sendable {
    public var match: WorklistStudyMatch
    public var studyInstanceUID: String

    public init(match: WorklistStudyMatch, studyInstanceUID: String) {
        self.match = match
        self.studyInstanceUID = studyInstanceUID
    }
}

/// The rules that say whether a scheduled procedure step has arrived.
public enum ModalityWorklistMatching {
    /// The surest match of `procedure` among `studies`, nil when none matches.
    public static func match(_ procedure: ScheduledProcedure, among studies: [ReceivedStudy],
                             calendar: Calendar = .current) -> WorklistStudyMatch? {
        received(procedure, among: studies, calendar: calendar)?.match
    }

    /// The study `procedure` arrived as, nil when none of `studies` matches.
    ///
    /// - The Study Instance UID, when the worklist assigned one, identifies
    ///   the study the modality was asked to make.
    /// - The Accession Number identifies the order; a study with the same
    ///   number but another patient's ID is a different order of another
    ///   information system, not this one.
    /// - The Patient ID alone can match a study on the scheduled day when
    ///   either side lacks an Accession Number. Two distinct orders can be
    ///   scheduled for the same patient that day.
    ///
    /// The surest match wins. Among studies found the same way (an order
    /// filled by two studies, a patient with two studies on the day), it is
    /// the one made nearest to the step's start, a study without a date last,
    /// and the first of `studies` when that does not tell them apart.
    public static func received(_ procedure: ScheduledProcedure, among studies: [ReceivedStudy],
                                calendar: Calendar = .current) -> WorklistReceivedStudy? {
        let day = procedure.scheduledDay(calendar: calendar)
        let start = procedure.scheduledStart(calendar: calendar)
        func distance(_ study: ReceivedStudy) -> TimeInterval {
            guard let start, let date = study.date else { return .infinity }
            return abs(date.timeIntervalSince(start))
        }
        var best: (match: WorklistStudyMatch, study: ReceivedStudy)?
        for study in studies {
            var found: WorklistStudyMatch?
            if !procedure.studyInstanceUID.isEmpty && study.studyInstanceUID == procedure.studyInstanceUID {
                found = .studyInstanceUID
            } else if !procedure.accessionNumber.isEmpty && study.accessionNumber == procedure.accessionNumber
                        && (procedure.patientID.isEmpty || study.patientID.isEmpty || study.patientID == procedure.patientID) {
                found = .accessionNumber
            } else if (procedure.accessionNumber.isEmpty || study.accessionNumber.isEmpty),
                      !procedure.patientID.isEmpty && study.patientID == procedure.patientID,
                      let day, let date = study.date, calendar.isDate(date, inSameDayAs: day) {
                found = .patientIDOnScheduledDay
            }
            guard let found else { continue }
            if let current = best, found < current.match || (found == current.match && distance(study) >= distance(current.study)) {
                continue
            }
            best = (found, study)
            // A Study Instance UID names one study of the database.
            if found == .studyInstanceUID { break }
        }
        return best.map { WorklistReceivedStudy(match: $0.match, studyInstanceUID: $0.study.studyInstanceUID) }
    }

    /// The values the database is searched by for `procedures`: their Study
    /// Instance UIDs, Accession Numbers and Patient IDs, blanks left out. A
    /// study that has none of them cannot match.
    public static func lookupValues(of procedures: [ScheduledProcedure])
        -> (studyInstanceUIDs: [String], accessionNumbers: [String], patientIDs: [String]) {
        func distinct(_ path: KeyPath<ScheduledProcedure, String>) -> [String] {
            var seen = Set<String>()
            return procedures.map { $0[keyPath: path] }.filter { !$0.isEmpty && seen.insert($0).inserted }
        }
        return (distinct(\.studyInstanceUID), distinct(\.accessionNumber), distinct(\.patientID))
    }
}

/// How often the Modality Worklist window asks its nodes again, as Settings ›
/// Locations offers it: minutes, 0 for only when asked.
public enum ModalityWorklistRefresh {
    /// The intervals offered, in minutes; 0 is Manually.
    public static let choices = [0, 1, 5, 10, 15, 30, 60]

    /// The stored value within what a timer can count: negative is off, and
    /// at most one day.
    public static func minutes(fromStored stored: Int) -> Int {
        min(max(stored, 0), 24 * 60)
    }

    /// The timer's interval, nil when the window refreshes only when asked.
    public static func interval(fromStored stored: Int) -> TimeInterval? {
        let minutes = minutes(fromStored: stored)
        return minutes > 0 ? TimeInterval(minutes * 60) : nil
    }

    /// The choice the popup shows for a stored value: the value itself when
    /// offered, else the nearest choice above it, else the last.
    public static func choice(forStored stored: Int) -> Int {
        let minutes = minutes(fromStored: stored)
        return choices.first { $0 >= minutes } ?? choices[choices.count - 1]
    }
}

/// What the status line of the Modality Worklist window says of a node that
/// did not answer. The line is one row of the window's width: the reason of
/// a node that could not be reached is a diagnosis of several sentences,
/// whose first says what was found and the others what it means, and the
/// whole of it ran past the window's edge. The line keeps the first sentence;
/// the tooltip and the log keep the whole reason.
public enum ModalityWorklistStatus {
    /// Marks that end a sentence where they stand: the full stops and the
    /// question and exclamation marks of Chinese and Japanese, the danda of
    /// Hindi, and the full stop of Urdu.
    private static let closingMarks: Set<Character> = ["。", "！", "？", "।", "॥", "۔"]
    /// Marks that end a sentence when a space or the end of the text follows
    /// them, so that the dots of an address (127.0.0.1), a name or a number
    /// do not: the Latin full stop, question and exclamation marks, the
    /// ellipsis, and the Arabic question mark.
    private static let closingBeforeSpace: Set<Character> = [".", "?", "!", "…", "؟"]
    /// What may close a quotation or a parenthesis right after the mark.
    private static let closers: Set<Character> = [")", "\"", "'", "”", "’", "»", "」", "』", "）"]

    /// The first sentence of `text`, its closing mark included, without the
    /// spaces around it; the whole text when it is one sentence.
    public static func firstSentence(of text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var index = text.startIndex
        while index < text.endIndex {
            let mark = text[index]
            var end = text.index(after: index)
            if closingMarks.contains(mark) || closingBeforeSpace.contains(mark) {
                while end < text.endIndex, closers.contains(text[end]) { end = text.index(after: end) }
                if closingMarks.contains(mark) || end == text.endIndex || text[end].isWhitespace {
                    return String(text[..<end])
                }
            }
            index = text.index(after: index)
        }
        return text
    }
}
