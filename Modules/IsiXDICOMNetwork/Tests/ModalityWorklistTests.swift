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
import Testing
@testable import IsiXDICOMNetwork

/// The Modality Worklist window's query, the reading of its answers and the
/// matching of the scheduled steps with the received studies.
struct ModalityWorklistTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }()

    func procedure(_ values: [String: String], node: String = "RIS") -> ScheduledProcedure {
        ScheduledProcedure(values: values, node: node)
    }

    @Test func onlyActivatedDIMSENodesWithTheWorklistColumnAreAsked() {
        let entries: [[String: Any]] = [
            ["AETitle": "RIS", "Address": "ris.local", "Port": "104", "Description": "Scheduling", "MWL": true],
            ["AETitle": "PACS", "Address": "pacs.local", "Port": "104"],
            ["AETitle": "OFF", "Address": "ris.local", "Port": "105", "MWL": true, "Activated": false],
            ["AETitle": "WEB", "Address": "web.local", "Port": "80", "MWL": true, "retrieveMode": 3],
            ["AETitle": "NOPORT", "Address": "ris.local", "MWL": "1"],
            ["AETitle": "TEXT", "Address": "127.0.0.1", "Port": 11112, "MWL": "1"],
        ]
        let nodes = ModalityWorklistQuery.nodes(entries.compactMap { DICOMNode(propertyList: $0) })
        #expect(nodes.map(\.aeTitle) == ["RIS", "TEXT"])
        #expect(nodes.map(ModalityWorklistQuery.name(of:)) == ["Scheduling", "TEXT"])
        #expect(DICOMNode(propertyList: entries[1])?.providesModalityWorklist == false)
        let available = entries.compactMap { DICOMNode(propertyList: $0) } + nodes
        let sources = ModalityWorklistQuery.sources(available)
        #expect(sources.count == 2)
        #expect(sources.filter { $0.isSelected(in: [sources[1].id]) }.map(\.name) == ["TEXT"])
        #expect(sources.allSatisfy { !$0.isSelected(in: ["removed"]) })
        #expect(sources.allSatisfy { $0.isSelected(in: []) })
    }

    @Test func explicitDaysAndShiftsAreInclusive() throws {
        let now = DateComponents(calendar: calendar, year: 2026, month: 12, day: 31, hour: 9).date!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        var filter = ModalityWorklistQuery.Filter(dateWindow: .tomorrow)
        filter.period = .morning
        func key(_ keyword: String) throws -> String? {
            try ModalityWorklistQuery.keys(for: filter, now: now, calendar: calendar).first { $0.keyword == keyword }?.value
        }
        #expect(try key("ScheduledProcedureStepStartDate") == "20270101")
        #expect(try key("ScheduledProcedureStepStartTime") == "000000-115959.999999")
        filter.dateWindow = .specific(now)
        #expect(try key("ScheduledProcedureStepStartDate") == "20261231")
        filter.dateWindow = .range(tomorrow, now)
        #expect(try key("ScheduledProcedureStepStartDate") == "20261231-20270101")
        #expect(try key("ScheduledProcedureStepStartTime") == "")
        filter.modalities = ["US", "MR"]
        #expect(try key("Modality") == "")
        func step(_ time: String, _ code: String = "US") -> ScheduledProcedure {
            procedure(["ScheduledProcedureStepStartTime": time, "Modality": code])
        }
        #expect(filter.includes(step("00")))
        #expect(filter.includes(step("115959.999999", "MR")))
        #expect(!filter.includes(step("1200")))
        #expect(!filter.includes(step("")))
        #expect(!filter.includes(step("2500")))
        filter.period = .afternoon
        #expect(filter.includes(step("12")))
        #expect(filter.includes(step("235959")))
        #expect(!filter.includes(step("1400", "CT")))
        #expect(!filter.includes(step("")))
        filter.period = .all
        #expect(filter.includes(step("")))
    }

    @Test func localArrivalMovesAStepBetweenViews() {
        let step = procedure(["StudyInstanceUID": "2.25.1"])
        let study = ReceivedStudy(studyInstanceUID: "2.25.1", accessionNumber: "", patientID: "", date: Date())
        for studies in [[], [study]] {
            let arrived = ModalityWorklistMatching.match(step, among: studies) != nil
            #expect(ModalityWorklistQuery.Receipt.all.includes(received: arrived))
            #expect(ModalityWorklistQuery.Receipt.outstanding.includes(received: arrived) == studies.isEmpty)
            #expect(ModalityWorklistQuery.Receipt.received.includes(received: arrived) == !studies.isEmpty)
        }
    }

    @Test func theIdentifierAsksForTheScheduledStepsOfTheDays() throws {
        let now = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: 2026, month: 11, day: 8, hour: 9).date!
        let today = try ModalityWorklistQuery.keys(for: .init(dateWindow: .today, modality: " CT ", stationAETitle: ""), now: now,
                                                   calendar: calendar)
        let date = today.first { $0.keyword == "ScheduledProcedureStepStartDate" }
        #expect(date?.inScheduledStep == true)
        #expect(date?.value == PluginQueryKeys.dateRange(from: now, to: now))
        #expect(today.first { $0.keyword == "Modality" }?.value == "CT")
        #expect(today.first { $0.keyword == "ScheduledStationAETitle" }?.value == "")
        #expect(today.contains { $0.keyword == "ScheduledStationName" && $0.inScheduledStep && $0.value.isEmpty })
        for keyword in ["PatientName", "PatientID", "AccessionNumber", "StudyInstanceUID", "RequestedProcedureDescription",
                        "ScheduledProcedureStepStartTime", "ScheduledProcedureStepDescription", "ScheduledProcedureStepID"] {
            #expect(today.contains { $0.keyword == keyword && $0.value.isEmpty }, "\(keyword)")
        }
        #expect(!today.contains { $0.keyword == "QueryRetrieveLevel" })

        let week = ModalityWorklistQuery.DateWindow.nextSevenDays.days(around: now, calendar: calendar)
        #expect(week.map { calendar.dateComponents([.day], from: $0.from, to: $0.to).day } == 6)
        let any = try ModalityWorklistQuery.keys(for: .init(dateWindow: .anyDate), now: now, calendar: calendar)
        #expect(any.first { $0.keyword == "ScheduledProcedureStepStartDate" }?.value == "")
        #expect(throws: PluginQueryKeys.Failure.invalidFilter("C\\T")) {
            try ModalityWorklistQuery.keys(for: .init(modality: "C\\T"))
        }
    }

    @Test func anAnswerIsReadByKeyword() {
        let step = procedure(["PatientName": "DOE^JANE^^^ ", "PatientID": "P1 ", "AccessionNumber": "A100",
                              "ScheduledProcedureStepStartDate": "20261108", "ScheduledProcedureStepStartTime": "093015.250",
                              "RequestedProcedureDescription": "CT HEAD", "Modality": "CT", "ScheduledStationAETitle": "CT1"])
        #expect(step.displayPatientName == "DOE JANE")
        #expect(step.patientID == "P1" && step.accessionNumber == "A100" && step.modality == "CT" && step.stationAETitle == "CT1")
        #expect(step.procedureDescription == "CT HEAD")
        #expect(step.studyInstanceUID.isEmpty && step.stepID.isEmpty)
        let start = step.scheduledStart(calendar: calendar)
        #expect(start.map { calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: $0) }
                == DateComponents(year: 2026, month: 11, day: 8, hour: 9, minute: 30, second: 15))
        #expect(procedure(["ScheduledProcedureStepDescription": "Step", "RequestedProcedureDescription": "Requested"])
            .procedureDescription == "Step")
        #expect(procedure(["PatientName": "YAMADA^TARO=山田^太郎"]).displayPatientName == "YAMADA TARO")
    }

    @Test func datesAndTimesTheWorklistCannotMeanAreNotRead() {
        #expect(procedure(["ScheduledProcedureStepStartDate": "20261131"]).scheduledDay(calendar: calendar) == nil)
        #expect(procedure(["ScheduledProcedureStepStartDate": "2026-11-08"]).scheduledDay(calendar: calendar) == nil)
        let noTime = procedure(["ScheduledProcedureStepStartDate": "20261108", "ScheduledProcedureStepStartTime": "2575"])
        #expect(noTime.scheduledStart(calendar: calendar) == noTime.scheduledDay(calendar: calendar))
        #expect(DICOMDateTime.time("14") ?? (0, 0, 0) == (14, 0, 0))
        #expect(DICOMDateTime.time("14:05") ?? (0, 0, 0) == (14, 5, 0))
        #expect(DICOMDateTime.time("1405x") == nil)
    }

    /// DICOM dates are Gregorian on a Mac that counts days otherwise.
    @Test(arguments: [Calendar.Identifier.buddhist, .islamicUmmAlQura, .persian])
    func theScheduledDayIsGregorianInEveryCalendar(_ identifier: Calendar.Identifier) throws {
        var other = Calendar(identifier: identifier)
        other.timeZone = calendar.timeZone
        for (text, day) in [("20261223", 23), ("20261231", 31)] {
            let step = procedure(["PatientID": "P1", "ScheduledProcedureStepStartDate": text, "ScheduledProcedureStepStartTime": "0930"])
            let midnight = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day)))
            #expect(step.scheduledDay(calendar: other) == midnight)
            #expect(step.scheduledStart(calendar: other) == midnight.addingTimeInterval(9.5 * 3600))

            func received(_ date: Date) -> WorklistReceivedStudy? {
                ModalityWorklistMatching.received(step, among: [ReceivedStudy(studyInstanceUID: "1.2", accessionNumber: nil, patientID: "P1", date: date)],
                                                  calendar: other)
            }
            #expect(received(midnight.addingTimeInterval(11 * 3600)) == .init(match: .patientIDOnScheduledDay, studyInstanceUID: "1.2"))
            #expect(received(midnight.addingTimeInterval(-3600)) == nil)
        }
        #expect(procedure(["ScheduledProcedureStepStartDate": "20260230"]).scheduledDay(calendar: other) == nil)
    }

    @Test func theAnswersOfEveryNodeAreOneListInStartOrder() {
        let late = procedure(["PatientID": "P1", "ScheduledProcedureStepStartDate": "20261108", "ScheduledProcedureStepStartTime": "1500"])
        let early = procedure(["PatientID": "P2", "ScheduledProcedureStepStartDate": "20261108", "ScheduledProcedureStepStartTime": "0800"])
        let undated = procedure(["PatientID": "P3"])
        let other = procedure(["PatientID": "P2", "ScheduledProcedureStepStartDate": "20261108", "ScheduledProcedureStepStartTime": "0800"],
                              node: "Other RIS")
        let merged = ScheduledProcedure.merged([[late, undated, early], [early, other]], calendar: calendar)
        #expect(merged.map(\.patientID) == ["P2", "P2", "P1", "P3"])
        #expect(merged.map(\.node) == ["RIS", "Other RIS", "RIS", "RIS"])
    }

    @Test func aStepMatchesTheStudyItsWorklistNamed() {
        let day = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: 2026, month: 11, day: 8, hour: 10).date!
        let nextDay = calendar.date(byAdding: .day, value: 1, to: day)!
        let step = procedure(["PatientID": "P1", "AccessionNumber": "A100", "StudyInstanceUID": "1.2.3",
                              "ScheduledProcedureStepStartDate": "20261108"])
        let byUID = ReceivedStudy(studyInstanceUID: "1.2.3", accessionNumber: "OTHER", patientID: "P9", date: nextDay)
        let byAccession = ReceivedStudy(studyInstanceUID: "9.9", accessionNumber: "A100 ", patientID: "P1", date: nextDay)
        let otherPatientsOrder = ReceivedStudy(studyInstanceUID: "9.8", accessionNumber: "A100", patientID: "P2", date: day)
        let sameDay = ReceivedStudy(studyInstanceUID: "9.7", accessionNumber: "", patientID: "P1", date: day)
        let otherDay = ReceivedStudy(studyInstanceUID: "9.6", accessionNumber: "", patientID: "P1", date: nextDay)

        #expect(ModalityWorklistMatching.match(step, among: [sameDay, byAccession, byUID], calendar: calendar) == .studyInstanceUID)
        #expect(ModalityWorklistMatching.match(step, among: [sameDay, byAccession], calendar: calendar) == .accessionNumber)
        #expect(ModalityWorklistMatching.match(step, among: [otherPatientsOrder], calendar: calendar) == nil)
        #expect(ModalityWorklistMatching.match(step, among: [otherDay, sameDay], calendar: calendar) == .patientIDOnScheduledDay)
        #expect(ModalityWorklistMatching.match(step, among: [otherDay], calendar: calendar) == nil)
        #expect(ModalityWorklistMatching.match(step, among: [], calendar: calendar) == nil)

        // Blank values match nothing, and a step without a date matches no
        // study by its Patient ID.
        let blank = procedure([:])
        #expect(ModalityWorklistMatching.match(blank, among: [ReceivedStudy(studyInstanceUID: "", accessionNumber: "", patientID: "",
                                                                            date: day)], calendar: calendar) == nil)
        let undated = procedure(["PatientID": "P1"])
        #expect(ModalityWorklistMatching.match(undated, among: [sameDay], calendar: calendar) == nil)
        let noPatient = procedure(["AccessionNumber": "A100"])
        #expect(ModalityWorklistMatching.match(noPatient, among: [otherPatientsOrder], calendar: calendar) == .accessionNumber)
    }

    @Test func ordersOnTheSameDayStaySeparate() {
        let day = DateComponents(calendar: calendar, year: 2026, month: 11, day: 8, hour: 10).date!
        func order(_ number: String) -> ScheduledProcedure {
            procedure(["PatientID": "P1", "AccessionNumber": "A" + number, "StudyInstanceUID": "1.2." + number,
                       "ScheduledProcedureStepStartDate": "20261108", "ScheduledProcedureStepStartTime": "1000"])
        }
        let first = ReceivedStudy(studyInstanceUID: "1.2.100", accessionNumber: "A100", patientID: "P1", date: day)
        let second = ReceivedStudy(studyInstanceUID: "1.2.101", accessionNumber: "A101", patientID: "P1", date: day)
        let unnumbered = ReceivedStudy(studyInstanceUID: "1.2.102", accessionNumber: nil, patientID: "P1",
                                       date: day.addingTimeInterval(600))
        func received(_ step: ScheduledProcedure, _ studies: [ReceivedStudy]) -> String? {
            ModalityWorklistMatching.received(step, among: studies, calendar: calendar)?.studyInstanceUID
        }
        #expect(received(order("101"), [first]) == nil)
        #expect(received(order("100"), [second]) == nil)
        for studies in [[first, second], [second, first]] {
            #expect(received(order("100"), studies) == "1.2.100")
            #expect(received(order("101"), studies) == "1.2.101")
        }
        #expect(received(order("101"), [first, unnumbered]) == "1.2.102")
        let noAccession = procedure(["PatientID": "P1", "ScheduledProcedureStepStartDate": "20261108"])
        #expect(received(noAccession, [first]) == "1.2.100")
    }

    @Test func aStepNamesTheStudyItArrivedAs() {
        func at(_ hour: Int, day: Int = 8) -> Date {
            DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: 2026, month: 11, day: day, hour: hour).date!
        }
        let step = procedure(["PatientID": "P1", "AccessionNumber": "A100", "StudyInstanceUID": "1.2.3",
                              "ScheduledProcedureStepStartDate": "20261108", "ScheduledProcedureStepStartTime": "1000"])
        let byUID = ReceivedStudy(studyInstanceUID: "1.2.3", accessionNumber: "OTHER", patientID: "P9", date: at(9, day: 9))
        let byAccession = ReceivedStudy(studyInstanceUID: "9.9", accessionNumber: "A100", patientID: "P1", date: at(9, day: 9))
        let morning = ReceivedStudy(studyInstanceUID: "9.7", accessionNumber: "", patientID: "P1", date: at(7))
        let noon = ReceivedStudy(studyInstanceUID: "9.6", accessionNumber: "", patientID: "P1", date: at(11))
        let evening = ReceivedStudy(studyInstanceUID: "9.5", accessionNumber: "", patientID: "P1", date: at(19))
        func received(_ step: ScheduledProcedure, _ studies: [ReceivedStudy]) -> WorklistReceivedStudy? {
            ModalityWorklistMatching.received(step, among: studies, calendar: calendar)
        }

        // The surest match names the study, wherever it stands among the candidates.
        #expect(received(step, [noon, byAccession, byUID]) == WorklistReceivedStudy(match: .studyInstanceUID, studyInstanceUID: "1.2.3"))
        #expect(received(step, [byUID, byAccession, noon]) == WorklistReceivedStudy(match: .studyInstanceUID, studyInstanceUID: "1.2.3"))
        #expect(received(step, [noon, byAccession]) == WorklistReceivedStudy(match: .accessionNumber, studyInstanceUID: "9.9"))
        #expect(received(step, [byAccession, noon]) == WorklistReceivedStudy(match: .accessionNumber, studyInstanceUID: "9.9"))
        #expect(received(step, [evening]) == WorklistReceivedStudy(match: .patientIDOnScheduledDay, studyInstanceUID: "9.5"))
        #expect(received(step, []) == nil)

        // Found the same way, the study made nearest to the step's start.
        #expect(received(step, [evening, morning, noon])?.studyInstanceUID == "9.6")
        #expect(received(step, [noon, morning, evening])?.studyInstanceUID == "9.6")
        let secondOfTheOrder = ReceivedStudy(studyInstanceUID: "9.4", accessionNumber: "A100", patientID: "P1", date: at(10))
        #expect(received(step, [byAccession, secondOfTheOrder]) == WorklistReceivedStudy(match: .accessionNumber, studyInstanceUID: "9.4"))
        // A study without a date comes after a dated one, and the first stays when nothing tells two apart.
        let undatedOfTheOrder = ReceivedStudy(studyInstanceUID: "9.3", accessionNumber: "A100", patientID: "P1", date: nil)
        #expect(received(step, [undatedOfTheOrder, byAccession])?.studyInstanceUID == "9.9")
        #expect(received(step, [undatedOfTheOrder, ReceivedStudy(studyInstanceUID: "9.2", accessionNumber: "A100", patientID: "",
                                                                 date: nil)])?.studyInstanceUID == "9.3")
        // A step without a time is measured from the start of its day.
        let untimed = procedure(["PatientID": "P1", "ScheduledProcedureStepStartDate": "20261108"])
        #expect(received(untimed, [evening, noon, morning])?.studyInstanceUID == "9.7")
    }

    @Test func theDatabaseIsSearchedByTheStepsIdentifiers() {
        let values = ModalityWorklistMatching.lookupValues(of: [
            procedure(["PatientID": "P1", "AccessionNumber": "A1", "StudyInstanceUID": "1.2"]),
            procedure(["PatientID": "P1", "AccessionNumber": "A2"]),
            procedure([:]),
        ])
        #expect(values.studyInstanceUIDs == ["1.2"])
        #expect(values.accessionNumbers == ["A1", "A2"])
        #expect(values.patientIDs == ["P1"])
    }

    @Test func theRefreshIntervalIsKeptWithinADay() {
        #expect(ModalityWorklistRefresh.interval(fromStored: 0) == nil)
        #expect(ModalityWorklistRefresh.interval(fromStored: -5) == nil)
        #expect(ModalityWorklistRefresh.interval(fromStored: 5) == 300)
        #expect(ModalityWorklistRefresh.interval(fromStored: Int.max) == 86_400)
        #expect(ModalityWorklistRefresh.choice(forStored: 5) == 5)
        #expect(ModalityWorklistRefresh.choice(forStored: 7) == 10)
        #expect(ModalityWorklistRefresh.choice(forStored: 600) == 60)
        #expect(ModalityWorklistRefresh.choice(forStored: -1) == 0)
    }
}

/// The status line of the Modality Worklist window gives the first sentence
/// of why a node did not answer: the fact, in every language of the app.
struct ModalityWorklistStatusTests {
    private static let address = "127.0.0.1", port = 11998

    @Test func theFirstSentenceEndsAtItsOwnMarkInEveryScript() {
        let cases: [(String, String)] = [
            ("Nothing is listening on port 11998 at 127.0.0.1. The host answered - it refused the connection.",
             "Nothing is listening on port 11998 at 127.0.0.1."),
            ("Nada está escutando na porta 11998 de 127.0.0.1. O host respondeu - recusou a conexão.",
             "Nada está escutando na porta 11998 de 127.0.0.1."),
            ("127.0.0.1 のポート 11998 では何も待ち受けていません。ホストは応答し、接続を拒否しました。",
             "127.0.0.1 のポート 11998 では何も待ち受けていません。"),
            ("127.0.0.1 的端口 11998 上没有任何服务在监听。主机已应答并拒绝了连接，因此问题在于端口。",
             "127.0.0.1 的端口 11998 上没有任何服务在监听。"),
            ("127.0.0.1 पर पोर्ट 11998 पर कुछ भी नहीं सुन रहा है। होस्ट ने जवाब दिया।",
             "127.0.0.1 पर पोर्ट 11998 पर कुछ भी नहीं सुन रहा है।"),
            ("لا شيء يستمع على المنفذ 11998 في 127.0.0.1. ردّ المضيف - ورفض الاتصال.",
             "لا شيء يستمع على المنفذ 11998 في 127.0.0.1."),
            ("¿Nada escucha en pacs.example.org? El equipo respondió.", "¿Nada escucha en pacs.example.org?"),
            // A closing parenthesis or quotation mark goes with the sentence it closes.
            ("The peer said \"no.\" The rest follows.", "The peer said \"no.\""),
            ("There is no route to 10.0.0.9. (0006:031b Association Request Failed)", "There is no route to 10.0.0.9."),
            // One sentence, or none closed: the whole text, without the spaces around it.
            ("  A filter holds a backslash or a control character.  ", "A filter holds a backslash or a control character."),
            ("SCU Failed 0006:0317 Peer aborted Association (or never connected)", "SCU Failed 0006:0317 Peer aborted Association (or never connected)"),
            ("Version 1.2 of 3.4.5... and then more.", "Version 1.2 of 3.4.5..."),
            ("", ""),
        ]
        for (text, first) in cases {
            #expect(ModalityWorklistStatus.firstSentence(of: text) == first, "\(text)")
        }
    }

    /// The diagnoses of a node that could not be reached, as the catalogs of
    /// the app translate them: the first sentence is shorter than the whole
    /// and still names the address and the port.
    @Test func theDiagnosesOfTheCatalogsKeepTheFactInTheirFirstSentence() throws {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../Horos/Resources").standardizedFileURL
        let folders = try FileManager.default.contentsOfDirectory(atPath: resources.path).filter { $0.hasSuffix(".lproj") }
        try #require(folders.count >= 12, "\(resources.path)")
        let refused = "Nothing is listening on port %ld at %@. The host answered - it refused the connection - so this is "
            + "the port or the node being down, not a network permission."
        let silent = "No answer from %@ within the time allowed. Something is dropping the packets - a firewall, or a host that is not there."
        var read = 0
        for folder in folders.sorted() {
            let catalog = resources.appendingPathComponent(folder).appendingPathComponent("Localizable.strings")
            guard let data = try? Data(contentsOf: catalog),
                  let strings = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String] else { continue }
            for (key, arguments) in [(refused, [Self.port, Self.address] as [any CVarArg]), (silent, [Self.address])] {
                guard let translation = strings[key] else { continue }
                let whole = String(format: translation, arguments: arguments)
                let first = ModalityWorklistStatus.firstSentence(of: whole)
                #expect(first.count < whole.count && first.contains(Self.address), "\(folder): \(first)")
                if key == refused { #expect(first.contains(String(Self.port)), "\(folder): \(first)") }
                read += 1
            }
        }
        #expect(read >= 24, "\(read) translations read")
    }
}
