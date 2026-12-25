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
import Synchronization
import Testing
@testable import IsiXDICOMNetwork

// MARK: Rules as the preference pane writes them

/// The three shapes a rule has in `AUTOROUTINGDICTIONARY`: the new route the
/// pane adds (numbers as text), the route its sheet saves (numbers, Booleans,
/// the date picker's strings), and a rule of an earlier version without the
/// keys the pane adds when it opens.
private func paneRules() -> [[String: Any]] {
    let added: [String: Any] = [
        "name": "new route", "description": "", "filter": "(series.study.modality contains[c] \"CT\")",
        "server": "PACS", "failureRetry": "20", "filterType": "0", "imagesOnly": false, "scheduleType": "0",
        "delayTime": "2", "fromTime": "21:00", "toTime": "06:00",
    ]
    let saved: [String: Any] = [
        "name": "nightly", "activated": true, "description": "CT at night", "filter": "", "server": "ARCHIVE",
        "previousStudies": NSNumber(value: Int32(2)), "previousModality": true, "previousDescription": false,
        "failureRetry": NSNumber(value: Int32(5)), "cfindTest": true, "filterType": NSNumber(value: Int32(1)),
        "scheduleType": NSNumber(value: Int32(2)), "delayTime": 3,
        "fromTime": "Thursday, January 1, 1970 at 9:00:00 PM Coordinated Universal Time",
        "toTime": "Thursday, January 1, 1970 at 6:00:00 AM Coordinated Universal Time",
        "imagesOnly": NSNumber(value: Int32(1)), "version": NSNumber(value: Int32(1)),
    ]
    let earlier: [String: Any] = [
        "name": "old", "filter": "modality == \"MR\"", "server": "PACS", "filterType": 2,
        "fromTime": Date(timeIntervalSince1970: 75600),
    ]
    return [added, saved, earlier]
}

/// Equal as the preferences store them: the same keys, values and kinds
/// (a Boolean is not the number 1).
private func sameStored(_ left: Any, _ right: Any) -> Bool {
    switch (left, right) {
    case let (l as [String: Any], r as [String: Any]):
        return Set(l.keys) == Set(r.keys) && l.allSatisfy { key, value in sameStored(value, r[key]!) }
    case let (l as [Any], r as [Any]):
        return l.count == r.count && zip(l, r).allSatisfy(sameStored)
    case let (l as NSNumber, r as NSNumber):
        let lb = CFGetTypeID(l) == CFBooleanGetTypeID(), rb = CFGetTypeID(r) == CFBooleanGetTypeID()
        return lb == rb && CFNumberIsFloatType(l) == CFNumberIsFloatType(r) && l == r
    case let (l as String, r as String):
        return l == r
    case let (l as Date, r as Date):
        return l == r
    default:
        return false
    }
}

@Suite struct RoutingRuleTests {
    @Test func everyRuleOfThePaneComesBackAsItWasStored() throws {
        let stored = paneRules()
        let rules = RoutingRule.rules(fromPropertyList: stored)
        #expect(rules.count == 3)
        #expect(sameStored(rules.map(\.propertyList), stored))

        // Encoded, the rules are the property list the preference holds.
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = format
            let data = try encoder.encode(rules)
            let read = try PropertyListSerialization.propertyList(from: data, format: nil)
            #expect(sameStored(read, stored))
            let fromStored = try PropertyListSerialization.data(fromPropertyList: stored, format: format, options: 0)
            #expect(try PropertyListDecoder().decode([RoutingRule].self, from: fromStored) == rules)
        }
    }

    @Test func anEntryThatIsNotARuleIsLeftOut() {
        #expect(RoutingRule.rules(fromPropertyList: ["text", ["name": "kept"], 3]).map(\.name) == ["kept"])
        #expect(RoutingRule.rules(fromPropertyList: nil).isEmpty)
    }

    @Test func theSettingsReadAsTheRoutingReadThem() throws {
        let rules = RoutingRule.rules(fromPropertyList: paneRules())
        let added = rules[0], saved = rules[1], earlier = rules[2]
        #expect(added.failureRetry == 20 && added.filterType == 0 && added.delayTime == 2 && added.scheduleType == 0)
        #expect(added.isActivated && !added.imagesOnly && added.version == 0)
        #expect(added.effectiveFilter == "(series.study.modality contains[c] \"CT\")")
        #expect(saved.imagesOnly && saved.cfindTest && saved.previousModality && !saved.previousDescription)
        #expect(saved.previousStudies == 2 && saved.scheduleType == 2 && saved.destinationName == "ARCHIVE")
        // A rule of an earlier version with a filter type had its filter hidden.
        #expect(earlier.effectiveFilter == "")
        #expect(earlier.filterType == 2)

        func activated(_ value: Any?) -> Bool {
            var entry: [String: Any] = ["name": "r"]
            entry["activated"] = value
            return RoutingRule(propertyList: entry)!.isActivated
        }
        #expect(activated(nil) && activated(true) && activated("1") && activated("yes") && activated(2))
        #expect(!activated(false) && !activated("0") && !activated("") && !activated("no") && !activated(0))
        #expect(RoutingRule(propertyList: ["scheduleType": " 1"])!.scheduleType == 0)
        #expect(RoutingRule(propertyList: ["failureRetry": " 7x"])!.failureRetry == 7)
    }
}

@Suite struct RoutingScheduleTests {
    @Test func eachActivatedRuleIsInExactlyOneList() {
        let rules = RoutingRule.rules(fromPropertyList: [
            ["name": "plain"],
            ["name": "off", "activated": false],
            ["name": "on", "activated": true, "scheduleType": 0],
            ["name": "delayed", "activated": true, "scheduleType": 1, "delayTime": 2],
            ["name": "window", "activated": true, "scheduleType": 2, "fromTime": "08:00", "toTime": "18:00"],
            ["name": "windowless", "activated": true, "scheduleType": 2],
            ["name": "unknown", "activated": true, "scheduleType": 9],
            ["name": "offString", "activated": "0"],
        ] as [Any])
        #expect(RoutingSchedule.immediateRules(in: rules).map(\.name) == ["plain", "on", "unknown"])
        #expect(RoutingSchedule.scheduledRules(in: rules).map(\.name) == ["delayed", "window", "windowless"])
        #expect(RoutingSchedule.delay(for: rules[5], at: Date()).windowIsUnreadable)
    }

    @Test func editedWindowPreservesLocalTimeAndActivation() throws {
        for (locale, zone) in [("en_US", "America/New_York"), ("pt_BR", "America/Sao_Paulo")] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: locale)
            calendar.timeZone = try #require(TimeZone(identifier: zone))
            let formatter = DateFormatter()
            formatter.locale = calendar.locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateStyle = .full
            formatter.timeStyle = .full
            let original = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 21, minute: 5, second: 4)))
            for active in [false, true] {
                let rule = try #require(RoutingRule(propertyList: ["activated": active, "scheduleType": 2,
                    "fromTime": formatter.string(from: original), "toTime": "06:15"]))
                let start = try #require(RoutingSchedule.pickerDate(rule.fromTime, calendar: calendar))
                let end = try #require(RoutingSchedule.pickerDate(rule.toTime, calendar: calendar))
                let saved = try #require(RoutingRule(propertyList: ["activated": rule.isActivated, "scheduleType": 2,
                    "fromTime": RoutingSchedule.storedTime(start, calendar: calendar),
                    "toTime": RoutingSchedule.storedTime(end, calendar: calendar)]))
                #expect(saved.isActivated == active)
                #expect(saved.fromTime == .string("21:05:04"))
                #expect(saved.toTime == .string("06:15:00"))
                #expect(RoutingSchedule.pickerDate(saved.fromTime, calendar: calendar) == start)
            }
            #expect(RoutingSchedule.pickerDate(.string("invalid"), calendar: calendar) == nil)
        }
    }

    @Test func theDelaysOfTheSchedules() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 9, day: 28, hour: hour, minute: minute))!
        }
        func window(_ from: String, _ to: String, _ now: Date) -> RoutingSchedule.Delay {
            RoutingSchedule.delay(for: RoutingRule(propertyList: ["scheduleType": 2, "fromTime": from, "toTime": to])!,
                                  at: now, calendar: calendar)
        }
        #expect(RoutingSchedule.delay(for: RoutingRule(propertyList: ["scheduleType": "1", "delayTime": "2"])!,
                                      at: at(12), calendar: calendar).seconds == 7200)
        #expect(window("08:00", "10:00", at(7)).seconds == 3600)
        #expect(window("08:00", "10:00", at(9)).seconds == 0)
        #expect(window("08:00", "10:00", at(12)).seconds == 72000)
        #expect(window("21:00", "06:00", at(23)).seconds == 0)
        #expect(window("21:00", "06:00", at(1)).seconds == 0)
        #expect(window("21:00", "06:00", at(12)).seconds == 32400)
        let unreadable = window("soon", "later", at(12))
        #expect(unreadable.seconds == 0 && unreadable.windowIsUnreadable)
        let dated = RoutingRule(entry: ["scheduleType": .integer(2), "fromTime": .date(at(21)), "toTime": .date(at(6))])
        #expect(RoutingSchedule.windowDelay(for: dated, at: at(12), calendar: calendar) == 32400)
    }
}

// MARK: Destinations

private func node(_ name: String, _ port: Any, activated: Any? = nil, aet: String? = nil) -> DICOMNode {
    var entry: [String: Any] = ["Description": name, "AETitle": aet ?? "AE\(port)", "Address": "127.0.0.1", "Port": port]
    entry["Activated"] = activated
    return DICOMNode(propertyList: entry)!
}

@Suite struct RoutingDestinationTests {
    @Test func aRuleResolvesToExactlyOneActivatedNodeOrSaysWhy() {
        let good = RoutingDestination.resolve(named: "PACS", in: [node("PACS", "104"), node("ARCHIVE", "105")], ruleName: "nightly")
        #expect(good.isResolved && good.node?.aeTitle == "AE104" && good.problem == nil)

        let two = RoutingDestination.resolve(named: "PACS", in: [node("PACS", "104"), node("PACS", 11112)], ruleName: "nightly")
        #expect(!two.isResolved && two.isPermanent)
        #expect(two.problem?.contains("2 DICOM nodes are called that: AE104@127.0.0.1:104, AE11112@127.0.0.1:11112") == true)

        let missing = RoutingDestination.resolve(named: "PACS", in: [node("ARCHIVE", "105")], ruleName: "nightly")
        #expect(missing.problem?.contains("there is no DICOM node of that name") == true)
        #expect(missing.problem?.contains("\"nightly\"") == true)

        let off = RoutingDestination.resolve(named: "PACS", in: [node("PACS", "104", activated: false)], ruleName: nil)
        #expect(off.problem?.contains("exists but is not activated") == true)
        #expect(RoutingDestination.resolve(named: "", in: [], ruleName: nil).problem == "A routing rule names no destination.")
        #expect(RoutingDestination.resolve(named: "PACS", in: [node("PACS", "104", activated: "1")], ruleName: nil).isResolved)
    }

    @Test func theCFindNodeIsTheFirstActivatedOneOfThatName() {
        let nodes = [node("PACS", "1"), node("PACS", "2", activated: false), node("PACS", "3", activated: true),
                     node("PACS", "4", activated: true)]
        // A node without the key is not one for the C-FIND, as before.
        #expect(RoutingDestination.firstActivatedNode(named: "PACS", in: nodes)?.aeTitle == "AE3")
        #expect(RoutingDestination.firstActivatedNode(named: nil, in: nodes) == nil)
    }

    @Test func aProblemIsReportedOnceUntilItIsFixed() {
        var gate = RoutingProblemGate()
        var answers: [Bool] = []
        answers.append(gate.suspend(rule: "nightly", because: "gone"))
        answers.append(gate.suspend(rule: "nightly", because: "gone"))
        answers.append(gate.suspend(rule: "nightly", because: "ambiguous"))
        #expect(answers == [true, false, true])
        #expect(gate.problem(forRule: "nightly") == "ambiguous")
        gate.resume(rule: "nightly")
        #expect(gate.problem(forRule: "nightly") == nil)

        let down = "PACSB@127.0.0.1:11182"
        answers = []
        answers.append(gate.shouldReport(problem: "refused", forDestination: down))
        answers.append(gate.shouldReport(problem: "refused", forDestination: down))
        answers.append(gate.shouldReport(problem: "timed out", forDestination: down))
        answers.append(gate.shouldReport(problem: "refused", forDestination: "PACSA@127.0.0.1:11181"))
        gate.clearProblems(forDestination: down)
        answers.append(gate.shouldReport(problem: "refused", forDestination: down))
        #expect(answers == [true, false, true, true, true])
        // A rule's name cannot silence a destination that shares it.
        gate.resumeAll()
        gate.suspend(rule: down, because: "refused")
        let reported = gate.shouldReport(problem: "refused", forDestination: down)
        #expect(reported)
    }
}

// MARK: Earlier studies

@Suite struct PreviousRoutingStudiesTests {
    let now = Date(timeIntervalSince1970: 200_000)

    func study(_ modality: String = "CT", _ name: String = "CURRENT", _ seconds: Double = -1) -> RoutedStudy {
        RoutedStudy(id: "s", studyName: name, modality: modality, date: now.addingTimeInterval(seconds))
    }

    @Test func anEarlierStudyMatchesAsTheRuleAsks() {
        let current = RoutedStudy(id: "c", studyName: "CURRENT", modality: "CT\\MR", date: now)
        func check(_ prior: RoutedStudy, _ modality: Bool, _ description: Bool) -> Bool {
            PreviousRoutingStudies.matches(prior, currentStudy: current, modality: modality, description: description)
        }
        #expect(check(study(), true, true))
        #expect(check(study("US", "OTHER"), false, false))
        #expect(!check(study("US"), true, false))
        #expect(!check(study("CT", "OTHER"), false, true))
        #expect(!check(study("CT", "CURRENT", 0), false, false))
        #expect(!check(RoutedStudy(id: "x"), false, false))
        #expect(!check(study("", ""), true, true))
    }

    @Test func aStudyIsQueuedForANodeOnceInThreeHours() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("routing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = DICOMNode(propertyList: ["Address": "localhost", "Port": 11330, "AETitle": "ONE"])!
        func reserve(_ uid: String, _ time: Date, _ node: DICOMNode) -> Bool {
            PreviousRoutingStudies.reserve(study: uid, node: node, databasePath: folder.path, now: time)
        }
        #expect(reserve("study", now, one))
        #expect(!reserve("study", now, one))
        #expect(!reserve("study", now.addingTimeInterval(10_799), one))
        #expect(reserve("study", now.addingTimeInterval(10_800), one))
        #expect(reserve("study", now, DICOMNode(propertyList: ["Address": "localhost", "Port": "11331", "AETitle": "ONE"])!))
        #expect(!reserve("study", now, DICOMNode(propertyList: ["Address": "LOCALHOST", "Port": 11331, "AETitle": "ONE"])!))
        #expect(!reserve("x", now, DICOMNode(propertyList: ["Address": "localhost", "Port": "0", "AETitle": "ONE"])!))
        #expect(!PreviousRoutingStudies.reserve(study: "x", node: one, databasePath: folder.path + "/absent", now: now))
    }
}

// MARK: Selection, with a stand-in of the database

private func file(_ id: String, study: RoutedStudy, image: Bool = true, generated: Bool = false,
                  imported: Bool = false, path: String? = nil) -> RoutedFile {
    RoutedFile(id: id, path: path ?? "/db/\(id).dcm", study: study, isImageStorage: image,
               isGeneratedByApp: generated, isImported: imported)
}

/// The database: filters are "ALL", "NONE", "BAD" (cannot be read) or a
/// modality that the file's study must have.
final class StandInCatalog: RoutingCatalog {
    var studies: [RoutedStudy] = []
    var filesOfStudy: [String: [RoutedFile]] = [:]
    var counts: [String: Int32] = [:]
    var remote: [String: [Int32]] = [:]
    var asked: [String] = []
    var isStopped = false

    func files(_ files: [RoutedFile], matchingFilter filter: String) throws -> [RoutedFile] {
        switch filter {
        case "", "ALL": return files
        case "NONE": return []
        case "BAD": throw RoutingSelectionError("syntax")
        default: return files.filter { $0.study.modality == filter }
        }
    }

    func studies(ofPatientUID patientUID: String) throws -> [RoutedStudy] {
        studies.filter { $0.patientUID == patientUID }
    }

    func files(of study: RoutedStudy) throws -> [RoutedFile] {
        filesOfStudy[study.id] ?? []
    }

    func fileCount(ofStudyOf file: RoutedFile) throws -> Int32 {
        counts[file.study.id] ?? 0
    }

    func remoteImageCounts(ofStudyInstanceUID studyInstanceUID: String, on node: DICOMNode) throws -> [Int32] {
        asked.append("\(studyInstanceUID)@\(node.aeTitle ?? "")")
        if isStopped { throw RoutingSelectionError("stopped") }
        return remote[studyInstanceUID] ?? []
    }
}

@Suite struct RoutingSelectionTests {
    let ct = RoutedStudy(id: "ct", studyInstanceUID: "1.1", patientID: "P1", patientUID: "U1", patientName: "Alpha",
                         studyName: "CHEST", modality: "CT", date: Date(timeIntervalSince1970: 1_000_000))
    let mr = RoutedStudy(id: "mr", studyInstanceUID: "1.2", patientID: "P2", patientUID: "U2", patientName: "Beta",
                         studyName: "HEAD", modality: "MR", date: Date(timeIntervalSince1970: 1_000_000))
    let nodes = [node("PACS", "11112"), node("ARCHIVE", 104, activated: true)]

    func rule(_ entry: [String: Any]) -> RoutingRule {
        var base: [String: Any] = ["name": "r", "server": "PACS", "version": 1]
        base.merge(entry) { $1 }
        return RoutingRule(propertyList: base)!
    }

    @Test func filtersFilterTypesAndImagesOnly() {
        let files = [file("a", study: ct), file("b", study: ct, image: false, generated: true),
                     file("c", study: mr, imported: true), file("d", study: mr, generated: true, imported: true)]
        let catalog = StandInCatalog()
        func ids(_ entry: [String: Any]) -> [String] {
            guard let picked = try? RoutingSelection.files(for: rule(entry), of: files, nodes: nodes, databasePath: "",
                                                           catalog: catalog) else { return ["failed"] }
            return picked.map(\.id)
        }
        #expect(ids(["filter": "ALL"]) == ["a", "b", "c", "d"])
        #expect(ids(["filter": "CT"]) == ["a", "b"])
        #expect(ids(["filter": "ALL", "imagesOnly": true]) == ["a", "c", "d"])
        #expect(ids(["filter": "ALL", "filterType": 1]) == ["b", "d"])
        #expect(ids(["filter": "MR", "filterType": "2"]) == ["c", "d"])
        // Before version 1, a filter type hid the filter.
        #expect(ids(["filter": "NONE", "filterType": 2, "version": 0]) == ["c", "d"])
        #expect(ids(["filter": "BAD"]) == ["failed"])
        #expect(ids(["filter": "NONE", "previousStudies": 2, "cfindTest": true]).isEmpty)
    }

    @Test func eachRuleAppliedOnceAndOnlyWhatMatchedIsPicked() {
        let files = [file("a", study: ct), file("c", study: mr)]
        let rules = [rule(["name": "ct", "filter": "CT"]), rule(["name": "off", "filter": "ALL", "activated": false]),
                     rule(["name": "none", "filter": "NONE"]), rule(["name": "bad", "filter": "BAD"]),
                     rule(["name": "all", "filter": "ALL", "server": "ARCHIVE"])]
        let picks = RoutingSelection.apply(rules, to: files, nodes: nodes, databasePath: "", catalog: StandInCatalog())
        #expect(picks.map(\.rule.name) == ["ct", "all"])
        #expect(picks.map { $0.files.map(\.id) } == [["a"], ["a", "c"]])
    }

    @Test func aFilterThatCannotBeAppliedIsToldAndTheNextRuleGoesOn() {
        let rules = [rule(["name": "bad", "filter": "BAD"]), rule(["name": "none", "filter": "NONE"]), rule(["name": "good", "filter": "CT"])]
        let outcomes = RoutingSelection.outcomes(of: rules, for: [file("a", study: ct), file("c", study: mr)], nodes: nodes,
                                                 databasePath: "", catalog: StandInCatalog())
        #expect(outcomes.map(\.refusal) == [.filterError("syntax"), .noMatch, nil])
        #expect(outcomes.map(\.taken) == [[], [], ["a"]])
        // It is told once for a rule and a reason, which must not name one image.
        let raised = "[<DicomImage 0x600003c5C0f0> valueForUndefinedKey:]: the entity Image is not key value coding-compliant for the key \"modalty\"."
        #expect(RoutingSelectionError(raised: raised).reason
            == "[<DicomImage> valueForUndefinedKey:]: the entity Image is not key value coding-compliant for the key \"modalty\".")
    }

    @Test func theOutcomeSaysWhatBecameOfTheFiles() {
        let catalog = StandInCatalog()
        catalog.counts = ["ct": 1, "mr": 1]
        catalog.remote = ["1.1": [1]]
        func outcome(_ entry: [String: Any], _ files: [RoutedFile]) -> RoutingSelection.Outcome? {
            RoutingSelection.outcomes(of: [rule(entry)], for: files, nodes: nodes, databasePath: "", catalog: catalog).first
        }
        let a = file("a", study: ct), c = file("c", study: mr)
        // All of them.
        let all = outcome(["filter": "ALL"], [a, c])
        #expect(all?.taken == ["a", "c"] && all?.refusal == nil && all?.pick?.files.count == 2)
        // Some.
        let some = outcome(["filter": "CT"], [a, c])
        #expect(some?.taken == ["a"] && some?.refusal == nil && some?.pick?.files.map(\.id) == ["a"])
        // None, with the reason.
        let refused: [([String: Any], [RoutedFile], RoutingSelection.Outcome.Refusal)] = [
            (["filter": "CT"], [c], .noMatch),
            (["filter": "ALL", "filterType": 1], [a, c], .noMatch),
            (["filter": "BAD"], [a, c], .filterError("syntax")),
            (["filter": "ALL", "cfindTest": true, "server": "ARCHIVE"], [a], .alreadyThere),
            (["filter": "ALL", "cfindTest": true], [file("x", study: RoutedStudy(id: "x"))],
             .failed("an image has no Study Instance UID to ask the destination for")),
        ]
        for (entry, files, refusal) in refused {
            let none = outcome(entry, files)
            #expect(none?.refusal == refusal && none?.taken.isEmpty == true && none?.pick == nil)
        }
        // One study is there and the other goes.
        let other = outcome(["filter": "ALL", "cfindTest": true, "server": "ARCHIVE"], [a, c])
        #expect(other?.taken == ["c"] && other?.refusal == nil)
        // A rule that is off has none; the files two rules take count once.
        #expect(outcome(["filter": "ALL", "activated": false], [a, c]) == nil)
        #expect(RoutingSelection.Outcome.takenCount([all, some, other].compactMap(\.self)) == 2)
    }

    @Test func earlierStudiesOfThePatientGoWithTheirOwnBudget() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("routing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func prior(_ id: String, days: Double, _ modality: String = "CT") -> RoutedStudy {
            RoutedStudy(id: id, studyInstanceUID: "9.\(id)", patientID: "P1", patientUID: "U1", studyName: "CHEST",
                        modality: modality, date: ct.date!.addingTimeInterval(-days * 86_400))
        }
        let catalog = StandInCatalog()
        let older = prior("older", days: 30), recent = prior("recent", days: 2), mri = prior("mri", days: 1, "MR"),
            sameDay = RoutedStudy(id: "same", studyInstanceUID: "9.same", patientUID: "U1", modality: "CT", date: ct.date)
        catalog.studies = [older, ct, recent, mri, sameDay]
        for study in catalog.studies {
            catalog.filesOfStudy[study.id] = [file("\(study.id)-1", study: study), file("\(study.id)-2", study: study, image: false)]
        }
        let current = [file("a", study: ct)]
        func ids(_ entry: [String: Any]) throws -> [String] {
            try RoutingSelection.files(for: rule(entry), of: current, nodes: nodes, databasePath: folder.path,
                                       catalog: catalog).map(\.id)
        }
        // The most recent earlier CT, with all its files; then not again within three hours.
        #expect(try ids(["filter": "ALL", "previousStudies": 1, "previousModality": true]) == ["a", "recent-1", "recent-2"])
        #expect(try ids(["filter": "ALL", "previousStudies": 1, "previousModality": true]) == ["a"])
        // Images only; two of any modality, the reserved one counting against the budget.
        #expect(try ids(["filter": "ALL", "previousStudies": 3, "imagesOnly": true]) == ["a", "mri-1", "older-1"])
        // An unresolved destination takes no earlier study.
        #expect(try ids(["filter": "ALL", "previousStudies": 3, "server": "NOWHERE"]) == ["a"])
        // A rule stopped as it asks the destination queues nothing: the next time, its earlier study goes too.
        let stopped: [String: Any] = ["filter": "ALL", "previousStudies": 1, "previousModality": true, "cfindTest": true, "server": "ARCHIVE"]
        catalog.isStopped = true
        #expect(throws: RoutingSelectionError.self) { try ids(stopped) }
        catalog.isStopped = false
        #expect(try ids(stopped) == ["a", "recent-1", "recent-2"])
    }

    @Test func aStudyTheDestinationHasIsNotSentAgain() throws {
        let catalog = StandInCatalog()
        catalog.counts = ["ct": 2, "mr": 3]
        catalog.remote = ["1.1": [5, 2], "1.2": [2]]
        let files = [file("a", study: ct), file("b", study: ct), file("c", study: mr)]
        let picked = try RoutingSelection.files(for: rule(["filter": "ALL", "cfindTest": true, "server": "ARCHIVE"]),
                                                of: files, nodes: nodes, databasePath: "", catalog: catalog)
        #expect(picked.map(\.id) == ["c"])
        #expect(Set(catalog.asked) == ["1.1@AE104", "1.2@AE104"])
        // The C-FIND node needs Activated set: none, nothing asked, nothing removed.
        let unasked = StandInCatalog()
        #expect(try RoutingSelection.files(for: rule(["filter": "ALL", "cfindTest": true]), of: files, nodes: nodes,
                                           databasePath: "", catalog: unasked).count == 3)
        #expect(unasked.asked.isEmpty)
        // A file without a Study Instance UID fails the rule.
        let anonymous = file("x", study: RoutedStudy(id: "x"))
        #expect(throws: RoutingSelectionError.self) {
            try RoutingSelection.files(for: rule(["filter": "ALL", "cfindTest": true]), of: [anonymous], nodes: nodes,
                                       databasePath: "", catalog: unasked)
        }
    }
}

// MARK: The queue, with a stand-in of the app

actor StandInDelivery: RoutingDelivery {
    var nodeList: [DICOMNode]
    var gone: Set<String> = []
    nonisolated let missing: Set<String>
    let onSend: (@Sendable (DICOMSendRequest) async -> Void)?
    var failing: Set<String> = []
    /// Files the node refuses for good; the others of their send arrive.
    var refusing: Set<String> = []
    /// Whether the files of a send that do not fail arrive.
    var deliversTheOthers = false
    /// The AE titles of the nodes that open no association.
    var unreachable: Set<String> = []
    var cancelling: Set<String> = []
    /// The files that have yet to arrive when the application quits during a send.
    var leftByQuitting: [String]?
    var sent: [DICOMSendRequest] = []
    var unresolved: [String] = []
    var failures: [String] = []
    var promises: [RoutingNextTry] = []
    var givenUp: [RoutingGivenUp] = []

    init(nodes: [DICOMNode], missing: Set<String> = [], onSend: (@Sendable (DICOMSendRequest) async -> Void)? = nil) {
        nodeList = nodes
        self.missing = missing
        self.onSend = onSend
    }

    func set(failing: Set<String> = [], cancelling: Set<String> = [], gone: Set<String> = []) {
        self.failing = failing
        self.cancelling = cancelling
        self.gone = gone
    }

    func nodes() async -> [DICOMNode] { nodeList }

    /// The files of each database, by their IDs, where a test keeps them; a
    /// database that is not among them cannot be opened.
    var databases: [String: [String: RoutedFile]]?
    var routing = RoutingState(rules: [], isOn: true, isProtected: false)
    var applied: [(rule: String?, images: [String], database: String)] = []

    func set(databases: [String: [RoutedFile]]) {
        self.databases = databases.mapValues { files in Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) }) }
    }

    func set(rules: [RoutingRule], isOn: Bool = true, isProtected: Bool = false) {
        routing = RoutingState(rules: rules, isOn: isOn, isProtected: isProtected)
    }

    func currentFiles(of order: RoutingOrder) async -> [RoutedFile]? {
        let there = order.files.filter { !gone.contains($0.id) }
        guard let databases else { return there }
        return databases[order.database].map { files in there.compactMap { files[$0.id] } }
    }

    func state() async -> RoutingState { routing }

    func apply(_ rule: RoutingRule, toImages images: [String], database: String) async -> RoutingApplicationResult {
        applied.append((rule.name, images, database))
        await onApply?(rule)
        if let stop { return stop }
        guard let files = databases?[database] else { return .unavailable }
        let found = images.compactMap { files[$0] }
        return .applied(RoutingApplication(found: found.count, files: found))
    }

    /// What a rule waits for as it is applied, and how it is stopped.
    var onApply: (@Sendable (RoutingRule) async -> Void)?
    var stop: RoutingApplicationResult?

    func set(stop: RoutingApplicationResult?, onApply: (@Sendable (RoutingRule) async -> Void)? = nil) {
        (self.stop, self.onApply) = (stop, onApply)
    }

    nonisolated func fileExists(atPath path: String) -> Bool { !missing.contains(path) }

    func sendOptions() async -> DICOMSendOptions { DICOMSendOptions(callingAETitle: "HERE", mostConcurrentSends: 3) }

    func send(_ request: DICOMSendRequest) async -> RoutingSendResult {
        sent.append(request)
        await onSend?(request)
        let files = request.allFiles
        if unreachable.contains(request.destination.aeTitle ?? "") {
            return .failed(RoutingSendFailure(name: "Network", reason: "unreachable", reachedDestination: false))
        }
        if files.contains(where: cancelling.contains) { return .cancelled }
        if let leftByQuitting { return .interrupted(unsent: leftByQuitting) }
        let lost = files.filter(failing.contains)
        if !lost.isEmpty || files.contains(where: refusing.contains) {
            return .failed(RoutingSendFailure(name: "Network", reason: "refused", unsent: deliversTheOthers ? lost : files))
        }
        return .sent
    }

    func set(unreachable: Set<String>) { self.unreachable = unreachable }

    func set(leftByQuitting: [String]?) { self.leftByQuitting = leftByQuitting }

    func deliverTheOthers(failing: Set<String> = [], refusing: Set<String> = []) {
        deliversTheOthers = true
        self.failing = failing
        self.refusing = refusing
    }

    func reportUnresolvedDestination(_ problem: String) async { unresolved.append(problem) }

    func reportFailedSend(_ failure: RoutingSendFailure, to node: DICOMNode, nextTry: RoutingNextTry) async {
        failures.append("\(failure.reason) \(node.aeTitle ?? "")")
        promises.append(nextTry)
    }

    func reportGivenUp(_ givenUp: RoutingGivenUp) async { self.givenUp.append(givenUp) }
}

/// A clock the test sets.
final class StandInClock: Sendable {
    private let time = Mutex(Date(timeIntervalSince1970: 1_000_000))
    var now: Date { time.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
    func set(_ date: Date) { time.withLock { $0 = date } }
}

/// What the queue keeps for each database, in memory.
final class StandInStore: RoutingPendingStore, Sendable {
    private let kept = Mutex<[String: RoutingPending]>([:])
    var databases: Set<String> { Set(kept.withLock { $0.keys }) }
    func load(database: String) throws -> RoutingPending? { kept.withLock { $0[database] } }
    func save(_ pending: RoutingPending?, database: String) throws { kept.withLock { $0[database] = pending } }
}

/// A door a send waits at until the test opens it.
actor StandInGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        guard !isOpen else { return }
        await withCheckedContinuation { send in
            waiting.append(send)
            arrivals.forEach { $0.resume() }
            arrivals = []
        }
    }

    /// Returns once a send waits.
    func arrived() async {
        guard waiting.isEmpty else { return }
        await withCheckedContinuation { arrivals.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

@Suite struct RoutingQueueTests {
    func study(_ patientID: String?, _ name: String) -> RoutedStudy {
        RoutedStudy(id: name, studyInstanceUID: "1.\(name)", patientID: patientID, patientName: name, studyName: name)
    }

    func rule(_ name: String, _ server: String?, retry: Any = 2) -> RoutingRule {
        var entry: [String: Any] = ["name": name, "failureRetry": retry]
        entry["server"] = server
        return RoutingRule(propertyList: entry)!
    }

    @Test func filesAlreadyQueuedForTheRuleAreNotQueuedAgain() async {
        let queue = RoutingQueue(retryPause: .zero, retryInterval: 0)
        let s = study("P1", "a")
        await queue.add([file("1", study: s), file("2", study: s)], for: rule("r", "PACS"), database: "db")
        await queue.add([file("2", study: s), file("3", study: s), file("3", study: s)], for: rule("r", "PACS"), database: "db")
        await queue.add([file("1", study: s)], for: rule("other", "PACS"), database: "db")
        await queue.add([file("4", study: s)], for: rule("nameless", nil), database: "db")
        let queued = await queue.queued
        #expect(queued.map { $0.files.map(\.id) } == [["1", "2", "3", "3"], ["1"], ["4"]])
        #expect(queued.map(\.failureRetry) == [2, 2, 0])
        #expect(queued[2].rule == nil && queued[2].destinationName == nil)
    }

    @Test func aRuleKeepsEachDatabaseSeparate() async {
        let queue = RoutingQueue(retryPause: .zero, retryInterval: 0)
        let route = rule("r", "PACS")
        let s = study("P1", "a")
        let x = file("x", study: s), y = file("y", study: s, path: x.path)
        // Two databases can index the same file with different object IDs.
        await queue.add([x], for: route, database: "dbX")
        await queue.add([y, file("y2", study: s)], for: route, database: "dbY")
        await queue.add([x, file("x2", study: s)], for: route, database: "dbX")
        await queue.add([y], for: route, database: "dbY")
        let queued = await queue.queued
        #expect(queued.map(\.database) == ["dbX", "dbY"])
        #expect(queued.map { $0.files.map(\.id) } == [["x", "x2"], ["y", "y2"]])
    }

    @Test func newFilesGetTheirOwnRetries() async {
        let queue = RoutingQueue(retryPause: .zero, retryInterval: 0)
        let delivery = StandInDelivery(nodes: [node("PACS", "4242")])
        let route = rule("r", "PACS", retry: 1)
        let a = file("a", study: study("P1", "a")), b = file("b", study: study("P2", "b"))
        let c = file("c", study: study("P3", "c"))
        await delivery.set(failing: ["/db/a.dcm", "/db/b.dcm", "/db/c.dcm"])
        await queue.add([a, c], for: route, database: "db")
        await queue.drain(through: delivery)

        // Both failed patients have a separate order. Only B is new.
        await queue.add([a, b, c], for: route, database: "db")
        await queue.add([c, b, a], for: route, database: "db")
        let pending = await queue.queued
        #expect(pending.map(\.files) == [[a], [c], [b]])
        #expect(pending.map(\.failureRetry) == [0, 0, 1])

        await queue.drain(through: delivery)
        let last = await queue.queued
        #expect(last.map(\.files) == [[b]])
        #expect(last.map(\.failureRetry) == [0])
        await queue.drain(through: delivery)
        #expect(await queue.queued.isEmpty)
        let sent = await delivery.sent
        #expect(sent.map(\.allFiles) == [a, c, a, c, b, b].map { [$0.path!] })
    }

    @Test func filesInFlightStayPending() async {
        let queue = RoutingQueue(retryPause: .zero, retryInterval: 0)
        let route = rule("r", "PACS", retry: 1)
        let a = file("a", study: study("P1", "a")), b = file("b", study: study("P2", "b"))
        let delivery = StandInDelivery(nodes: [node("PACS", "4242")]) { _ in
            await queue.add([a, b], for: route, database: "db")
        }
        await delivery.set(failing: ["/db/a.dcm"])
        await queue.add([a], for: route, database: "db")
        await queue.drain(through: delivery)
        let pending = await queue.queued
        #expect(pending.map(\.files) == [[b], [a]])
        #expect(pending.map(\.failureRetry) == [1, 0])
    }

    @Test func aDrainSendsEachPatientInTurnAndSaysWhatItLeft() async {
        let delivery = StandInDelivery(nodes: [node("PACS", "4242", aet: "STORE")], missing: ["/db/m.dcm"])
        let queue = RoutingQueue(retryPause: .zero, retryInterval: 0)
        let p2 = study("P2", "b"), p1 = study("P1", "a"), anonymous = study(nil, "n")
        await queue.add([file("b1", study: p2), file("a1", study: p1), file("n1", study: anonymous), file("m", study: p1),
                         file("n2", study: anonymous), file("b2", study: p2), file("a2", study: p1), file("g", study: p1)],
                        for: rule("r", "PACS"), database: "db")
        await delivery.set(gone: ["g"])
        #expect(await queue.drain(through: delivery))
        let sent = await delivery.sent
        #expect(sent.map { $0.batches.map(\.files) } == [[["/db/n1.dcm"]], [["/db/n2.dcm"]],
                                                          [["/db/a1.dcm", "/db/a2.dcm"]], [["/db/b1.dcm", "/db/b2.dcm"]]])
        #expect(sent.map { $0.batches[0].patientName } == ["n", "n", "a", "b"])
        #expect(sent.allSatisfy { $0.destination.aeTitle == "STORE" && $0.route == .cStore && $0.compression == 1 })
        #expect(sent.allSatisfy { $0.options.callingAETitle == "HERE" && $0.options.mostConcurrentSends == 3 })
        #expect(await queue.queued.isEmpty)
    }

    @Test func aFailedBatchIsTriedAgainWhileItsRuleAllows() async {
        let delivery = StandInDelivery(nodes: [node("PACS", "4242", activated: 1)])
        let queue = RoutingQueue(retryPause: .zero, retryInterval: 0)
        let p1 = study("P1", "a"), p2 = study("P2", "b")
        await queue.add([file("a1", study: p1), file("b1", study: p2)], for: rule("r", "PACS", retry: "1"), database: "db")
        await delivery.set(failing: ["/db/a1.dcm", "/db/b1.dcm"])
        await queue.drain(through: delivery)
        // Reported once for the destination, both batches back with one try left.
        #expect(await delivery.failures == ["refused AE4242"])
        var queued = await queue.queued
        #expect(queued.map { $0.files.map(\.id) } == [["a1"], ["b1"]])
        #expect(queued.map(\.failureRetry) == [0, 0])
        #expect(queued.allSatisfy { $0.destinationName == "PACS" && $0.rule?.name == "r" })

        await queue.drain(through: delivery)
        #expect(await delivery.failures == ["refused AE4242"])
        #expect(await queue.queued.isEmpty)

        // Answered: the next failure is news again.
        await delivery.set()
        await queue.add([file("a1", study: p1)], for: rule("r", "PACS"), database: "db")
        await queue.drain(through: delivery)
        await delivery.set(failing: ["/db/a1.dcm"])
        await queue.add([file("a1", study: p1)], for: rule("r", "PACS", retry: 0), database: "db")
        await queue.drain(through: delivery)
        #expect(await delivery.failures == ["refused AE4242", "refused AE4242"])
        queued = await queue.queued
        #expect(queued.isEmpty)
    }

    @Test func aFailedBatchWaitsForItsNextTryAndTheOthersDoNot() async {
        let clock = StandInClock()
        let queue = RoutingQueue(retryPause: .zero, now: { clock.now })
        let delivery = StandInDelivery(nodes: [node("PACS", "4242")])
        let a = file("a", study: study("P1", "a")), b = file("b", study: study("P2", "b"))
        let route = rule("r", "PACS", retry: 5)
        await delivery.set(failing: ["/db/a.dcm"])
        await queue.add([a], for: route, database: "db")
        await queue.drain(through: delivery)
        #expect(await delivery.sent.map(\.allFiles) == [["/db/a.dcm"]])

        // Twenty seconds of drains: nothing to do for A, and B goes at once.
        clock.advance(10)
        #expect(await queue.drain(through: delivery))
        await queue.add([b], for: route, database: "db")
        clock.advance(10)
        await queue.drain(through: delivery)
        #expect(await delivery.sent.map(\.allFiles) == [["/db/a.dcm"], ["/db/b.dcm"]])
        clock.advance(9.9)
        await queue.drain(through: delivery)
        #expect(await delivery.sent.count == 2)
        #expect(await queue.queued.map(\.failureRetry) == [4])

        clock.advance(0.1)
        await queue.drain(through: delivery)
        #expect(await delivery.sent.map(\.allFiles) == [["/db/a.dcm"], ["/db/b.dcm"], ["/db/a.dcm"]])
    }

    @Test func whatHasNoTryLeftIsSaidOncePerRuleAndDestination() async {
        let clock = StandInClock()
        let queue = RoutingQueue(retryPause: .zero, now: { clock.now })
        let delivery = StandInDelivery(nodes: [node("PACS", "4242"), node("ARCHIVE", "104")])
        let p1 = study("P1", "a"), p2 = study("P2", "b")
        await delivery.set(failing: ["/db/a1.dcm", "/db/b1.dcm"])
        await queue.add([file("a1", study: p1), file("a2", study: p1), file("b1", study: p2)], for: rule("r", "PACS", retry: 1), database: "db")
        await queue.add([file("a1", study: p1)], for: rule("once", "ARCHIVE", retry: 0), database: "db")
        await queue.drain(through: delivery)
        // The rule without another try says so at once, and does not promise one.
        #expect(await Set(delivery.promises) == [.none, .afterInterval])
        #expect(await delivery.givenUp == [RoutingGivenUp(ruleName: "once", destinationName: "ARCHIVE", images: 1, studies: 1)])

        clock.advance(30)
        await queue.drain(through: delivery)
        #expect(await delivery.givenUp.dropFirst() == [RoutingGivenUp(ruleName: "r", destinationName: "PACS", images: 3, studies: 2)])
        #expect(await queue.queued.isEmpty)
        clock.advance(30)
        await queue.drain(through: delivery)
        #expect(await delivery.givenUp.count == 2)
    }

    @Test func onlyTheFilesThatDidNotArriveAreTriedAgain() async {
        let queue = RoutingQueue(retryPause: .zero, retryInterval: 0)
        let delivery = StandInDelivery(nodes: [node("PACS", "4242")])
        let s = study("P1", "a")
        let files = ["ct1", "ct2", "sr", "ct3"].map { file($0, study: s) }
        // The connection drops before ct3, and the node takes no SR.
        await delivery.deliverTheOthers(failing: ["/db/ct3.dcm"], refusing: ["/db/sr.dcm"])
        await queue.add(files, for: rule("r", "PACS", retry: 2), database: "db")
        await queue.drain(through: delivery)
        let queued = await queue.queued
        #expect(queued.map { $0.files.map(\.id) } == [["ct3"]])
        #expect(queued.map(\.failureRetry) == [1])
        #expect(await delivery.promises == [.afterInterval])

        await delivery.deliverTheOthers()
        await queue.drain(through: delivery)
        #expect(await delivery.sent.map(\.allFiles.count) == [4, 1])
        #expect(await queue.queued.isEmpty)
        #expect(await delivery.givenUp.isEmpty)
    }

    @Test func whatTheNodeRefusesForGoodIsSaidOnceAndNotTriedAgain() async {
        let queue = RoutingQueue(retryPause: .zero, retryInterval: 0)
        let delivery = StandInDelivery(nodes: [node("PACS", "4242")])
        let s = study("P1", "a")
        await delivery.deliverTheOthers(refusing: ["/db/sr.dcm"])
        await queue.add([file("ct", study: s), file("sr", study: s)], for: rule("r", "PACS", retry: 20), database: "db")
        for _ in 0..<3 { await queue.drain(through: delivery) }
        #expect(await delivery.sent.count == 1)
        #expect(await queue.queued.isEmpty)
        #expect(await delivery.promises == [RoutingNextTry.none])
        #expect(await delivery.givenUp.isEmpty)
    }

    @Test func aBatchThatNeverLeftIsTriedAgainWholeUntilTheLimit() async {
        let queue = RoutingQueue(retryPause: .zero, retryInterval: 0)
        let delivery = StandInDelivery(nodes: [node("PACS", "4242")])
        let s = study("P1", "a")
        await delivery.set(failing: ["/db/a.dcm"])
        await queue.add([file("a", study: s), file("b", study: s)], for: rule("r", "PACS", retry: 2), database: "db")
        for _ in 0..<5 { await queue.drain(through: delivery) }
        #expect(await delivery.sent.map(\.allFiles.count) == [2, 2, 2])
        #expect(await delivery.givenUp == [RoutingGivenUp(ruleName: "r", destinationName: "PACS", images: 2, studies: 1)])
    }

    @Test func aSlowDestinationDoesNotHoldTheOthers() async {
        let slow = StandInGate()
        let queue = RoutingQueue(retryPause: .zero)
        let delivery = StandInDelivery(nodes: [node("REMOTE", "1", aet: "REMOTE"), node("PACS", "2", aet: "PACS")]) { request in
            if request.destination.aeTitle == "REMOTE" { await slow.pass() }
        }
        let remote = rule("remote", "REMOTE"), local = rule("local", "PACS")
        let a = file("a", study: study("P1", "a")), b = file("b", study: study("P2", "b"))
        await queue.add([a, b], for: remote, database: "db")
        let first = Task { await queue.drain(through: delivery) }
        await slow.arrived()

        // A study for the other node arrives meanwhile, and goes.
        await queue.add([a], for: local, database: "db")
        #expect(await queue.drain(through: delivery))
        #expect(await delivery.sent.map { $0.destination.aeTitle } == ["REMOTE", "PACS"])
        // The slow one still sends one patient at a time, and what it holds is not queued again.
        await queue.add([a, b], for: remote, database: "db")
        #expect(await queue.queued.isEmpty)
        #expect(await queue.drain(through: delivery) == false)
        #expect(await delivery.sent.count == 2)

        await slow.open()
        #expect(await first.value)
        #expect(await delivery.sent.map(\.allFiles) == [["/db/a.dcm"], ["/db/a.dcm"], ["/db/b.dcm"]])
        #expect(await !queue.isDraining)
    }

    @Test func aDestinationThatCannotBeReachedIsTriedOncePerDrain() async {
        let clock = StandInClock()
        let queue = RoutingQueue(retryPause: .seconds(60), now: { clock.now })
        let delivery = StandInDelivery(nodes: [node("PACS", "1", aet: "PACS")])
        await delivery.set(unreachable: ["PACS"])
        let files = (1...4).map { file("\($0)", study: study("P\($0)", "s\($0)")) }
        await queue.add(Array(files[0...2]), for: rule("r", "PACS", retry: 5), database: "db")
        await queue.add([files[3]], for: rule("s", "PACS", retry: 3), database: "db")
        await queue.drain(through: delivery)
        #expect(await delivery.sent.map(\.allFiles) == [["/db/1.dcm"]])
        // Only the patient tried lost a try, and waits for the next.
        let queued = await queue.queued
        #expect(queued.map { $0.files.map(\.id) } == [["2", "3"], ["4"], ["1"]])
        #expect(queued.map(\.failureRetry) == [5, 3, 4])

        // It answers again: everything goes, in the order it had.
        await delivery.set(unreachable: [])
        clock.advance(30)
        await queue.drain(through: delivery)
        #expect(await delivery.sent.dropFirst().map(\.allFiles) == [["/db/2.dcm"], ["/db/3.dcm"], ["/db/4.dcm"], ["/db/1.dcm"]])
        #expect(await queue.queued.isEmpty)
    }

    @Test func cancellingOneDestinationLeavesTheOthers() async {
        let queue = RoutingQueue(retryPause: .zero)
        let delivery = StandInDelivery(nodes: [node("REMOTE", "1", aet: "REMOTE"), node("PACS", "2", aet: "PACS")])
        await queue.add([file("a", study: study("P1", "a")), file("b", study: study("P2", "b"))], for: rule("r", "REMOTE"), database: "db")
        await queue.add([file("c", study: study("P1", "a")), file("d", study: study("P2", "b"))], for: rule("s", "PACS"), database: "db")
        await delivery.set(cancelling: ["/db/a.dcm"])
        await queue.drain(through: delivery)
        #expect(await Set(delivery.sent.flatMap(\.allFiles)) == ["/db/a.dcm", "/db/c.dcm", "/db/d.dcm"])
        #expect(await queue.queued.isEmpty)
    }

    @Test func whatIsGivenUpMeanwhileIsCountedByRuleAndDestination() {
        var list: [RoutingGivenUp] = []
        RoutingGivenUp(ruleName: "r", destinationName: "PACS", images: 3, studies: 2).add(to: &list)
        RoutingGivenUp(ruleName: "r", destinationName: "ARCHIVE", images: 1, studies: 1).add(to: &list)
        RoutingGivenUp(ruleName: "r", destinationName: "PACS", images: 10, studies: 1).add(to: &list)
        #expect(list.map(\.images) == [13, 1])
        #expect(list.map(\.studies) == [3, 1])
    }

    @Test func anUnresolvedDestinationIsSaidOnceAndSendsNothing() async {
        let delivery = StandInDelivery(nodes: [node("PACS", "1"), node("PACS", "2")])
        let queue = RoutingQueue(retryPause: .zero, retryInterval: 0)
        for _ in 0..<2 {
            await queue.add([file("a", study: study("P1", "a"))], for: rule("r", "PACS"), database: "db")
            await queue.drain(through: delivery)
        }
        #expect(await delivery.sent.isEmpty)
        #expect(await delivery.unresolved.count == 1)
        #expect(await queue.problems.problem(forRule: "r")?.contains("2 DICOM nodes") == true)
    }

    @Test func cancellingStopsTheDrain() async {
        let delivery = StandInDelivery(nodes: [node("PACS", "1")])
        let queue = RoutingQueue(retryPause: .zero, retryInterval: 0)
        await queue.add([file("a", study: study("P1", "a")), file("b", study: study("P2", "b"))],
                        for: rule("r", "PACS"), database: "db")
        await queue.add([file("c", study: study("P3", "c"))], for: rule("s", "PACS"), database: "db")
        await delivery.set(cancelling: ["/db/a.dcm"])
        await queue.drain(through: delivery)
        #expect(await delivery.sent.count == 1)
        #expect(await queue.queued.isEmpty)
        #expect(await !queue.isDraining)
        await queue.add([file("c", study: study("P3", "c"))], for: rule("s", "PACS"), database: "db")
        #expect(await queue.queued.count == 1)
    }
}

// MARK: What outlives a run, and the hour of a rule

@Suite struct RoutingPendingTests {
    let clock = StandInClock()
    let store = StandInStore()
    let delivery = StandInDelivery(nodes: [node("PACS", "4242")])
    let a = file("a", study: RoutedStudy(id: "s1", studyInstanceUID: "1.1", patientID: "P1", patientName: "Alpha^Ann"), path: "/db/Ann.dcm")
    let b = file("b", study: RoutedStudy(id: "s2", studyInstanceUID: "1.2", patientID: "P2", patientName: "Beta^Bob"), path: "/db/Bob.dcm")

    func rule(_ name: String, _ entry: [String: Any] = [:]) -> RoutingRule {
        var base: [String: Any] = ["name": name, "server": "PACS", "failureRetry": 2]
        base.merge(entry) { $1 }
        return RoutingRule(propertyList: base)!
    }

    /// The queue of one run of the application, which knows the database "db".
    func run(resuming databases: [String] = ["db"]) async -> RoutingQueue {
        let queue = RoutingQueue(retryPause: .zero, store: store, now: { clock.now })
        for database in databases { await queue.resume(database: database, through: delivery) }
        return queue
    }

    func request(_ rule: RoutingRule, _ files: [RoutedFile], in seconds: TimeInterval) -> RoutingRequest {
        RoutingRequest(rule: RoutingRuleReference(rule), images: files.map(\.id), arrival: clock.now, due: clock.now.addingTimeInterval(seconds))
    }

    @Test func scheduledImagesOutliveTheRunAndAreSentOnce() async {
        let later = rule("later", ["scheduleType": 1, "delayTime": 2])
        await delivery.set(databases: ["db": [a, b]])
        await delivery.set(rules: [later])
        let first = await run()
        await first.schedule(request(later, [a, b], in: 7200), database: "db")
        await first.applyDue(through: delivery)
        #expect(await first.queued.isEmpty)

        // The hour passes while the application is closed.
        clock.advance(3600)
        #expect(await run().scheduled(database: "db").count == 1)
        clock.advance(7200)
        let second = await run()
        await second.resume(database: "db", through: delivery)
        await second.applyDue(through: delivery)
        await second.applyDue(through: delivery)
        #expect(await second.queued.map { $0.files } == [[a, b]])
        #expect(await second.scheduled(database: "db").isEmpty)
        await second.drain(through: delivery)
        #expect(await delivery.sent.map(\.allFiles) == [["/db/Ann.dcm"], ["/db/Bob.dcm"]])

        #expect(store.databases.isEmpty)
        let third = await run()
        await third.applyDue(through: delivery)
        await third.drain(through: delivery)
        #expect(await delivery.sent.count == 2)
    }

    @Test func aBatchThatWaitsForItsNextTryOutlivesTheRun() async {
        let route = rule("r")
        await delivery.set(databases: ["db": [a, b]])
        await delivery.set(rules: [route])
        await delivery.set(failing: ["/db/Ann.dcm"])
        let first = await run()
        await first.add([a, b], for: route, database: "db")
        await first.drain(through: delivery)
        #expect(await delivery.sent.count == 2)

        await delivery.set()
        let second = await run()
        let queued = await second.queued
        #expect(queued.map { $0.files.map(\.id) } == [["a"]])
        #expect(queued.map(\.failureRetry) == [1])
        // Imported again before it goes: it is not queued twice.
        await second.add([a], for: route, database: "db")
        #expect(await second.queued.count == 1)
        await second.drain(through: delivery)
        #expect(await delivery.sent.count == 2)
        clock.advance(30)
        await second.drain(through: delivery)
        #expect(await delivery.sent.map(\.allFiles).last == ["/db/Ann.dcm"])
        #expect(await delivery.sent.count == 3)
        #expect(await run().queued.isEmpty)
    }

    @Test func aRunThatEndsDuringADrainLeavesOnlyWhatDidNotArrive() async {
        let slow = StandInGate()
        let delivery = StandInDelivery(nodes: [node("PACS", "4242")]) { request in
            if request.allFiles == ["/db/Bob.dcm"] { await slow.pass() }
        }
        let route = rule("r")
        await delivery.set(databases: ["db": [a, b]])
        await self.delivery.set(rules: [route])
        let first = await run()
        await first.add([a, b], for: route, database: "db")
        let drain = Task { await first.drain(through: delivery) }
        await slow.arrived()
        #expect(await run().queued.map { $0.files.map(\.id) } == [["b"]])
        await slow.open()
        _ = await drain.value
        #expect(store.databases.isEmpty)
    }

    /// Quitting cancels the send under way, and the process goes on for a while.
    @Test func quittingLosesNothingOfTheSendItStops() async {
        let a2 = file("a2", study: a.study, path: "/db/Ann2.dcm"), c = file("c", study: b.study, path: "/db/Bob2.dcm")
        let route = rule("r"), other = rule("s")
        await delivery.set(databases: ["db": [a, a2, b, c]])
        await delivery.set(rules: [route, other])
        await delivery.set(leftByQuitting: ["/db/Ann2.dcm"])
        let first = await run()
        await first.add([a, a2, b], for: route, database: "db")
        await first.add([c], for: other, database: "db")
        await first.drain(through: delivery)
        #expect(await delivery.sent.count == 1)

        await delivery.set(leftByQuitting: nil)
        let next = await run()
        #expect(await next.queued.map { $0.files.map(\.id) } == [["a2", "b"], ["c"]])
        #expect(await next.queued.map(\.failureRetry) == [2, 2])
        await next.drain(through: delivery)
        #expect(await delivery.sent.dropFirst().map(\.allFiles) == [["/db/Ann2.dcm"], ["/db/Bob.dcm"], ["/db/Bob2.dcm"]])
        #expect(store.databases.isEmpty)
    }

    @Test func eachDatabaseKeepsItsOwnImages() async {
        let later = rule("later", ["scheduleType": 1])
        let other = file("a", study: b.study, path: "/other/1.dcm")
        await delivery.set(databases: ["db": [a], "other": [other]])
        await delivery.set(rules: [later])
        let queue = await run(resuming: ["db", "other"])
        await queue.schedule(request(later, [a], in: 0), database: "db")
        await queue.schedule(request(later, [other], in: 0), database: "other")
        await queue.applyDue(through: delivery)
        #expect(await Set(queue.queued.map { $0.database + $0.files[0].path! }) == ["db/db/Ann.dcm", "other/other/1.dcm"])
    }

    @Test func imagesOfADatabaseThatCannotBeOpenedWait() async {
        let later = rule("later", ["scheduleType": 1])
        await delivery.set(databases: [:])
        await delivery.set(rules: [later])
        let queue = await run()
        await queue.schedule(request(later, [a], in: 0), database: "db")
        await queue.add([b], for: later, database: "db")
        await queue.applyDue(through: delivery)
        await queue.drain(through: delivery)
        #expect(await queue.scheduled(database: "db").count == 1)
        #expect(await queue.queued.map(\.failureRetry) == [2])

        await delivery.set(databases: ["db": [a, b]])
        clock.advance(600)
        await queue.applyDue(through: delivery)
        await queue.drain(through: delivery)
        #expect(await delivery.sent.count == 2)
    }

    @Test func aWindowThatClosedWaitsForTheNext() async throws {
        let calendar = Calendar.current
        func at(_ day: Int, _ hour: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour)))
        }
        let night = rule("night", ["scheduleType": 2, "fromTime": "21:00", "toTime": "06:00"])
        await delivery.set(databases: ["db": [a, b]])
        await delivery.set(rules: [night])
        clock.set(try at(28, 14))
        let queue = await run()
        await queue.schedule(request(night, [a], in: 7 * 3600), database: "db")
        // The Mac slept through the night and wakes in office hours.
        clock.set(try at(29, 10))
        await queue.applyDue(through: delivery)
        #expect(await delivery.applied.isEmpty)
        #expect(await queue.scheduled(database: "db").map(\.due) == [try at(29, 21)])

        // A batch left to be sent waits for the window too in a run that begins outside it.
        await queue.add([b], for: night, database: "db")
        let next = await run()
        await next.drain(through: delivery)
        #expect(await delivery.sent.isEmpty)
        clock.set(try at(29, 21))
        await next.applyDue(through: delivery)
        await next.drain(through: delivery)
        #expect(await delivery.sent.count == 2)
    }

    /// From 21:00 to 6:00, with a send that fails just before 6:00.
    @Test func aTryAgainWaitsForTheWindowOfItsRule() async throws {
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) throws -> Date {
            try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute, second: second)))
        }
        let night = rule("night", ["scheduleType": 2, "fromTime": "21:00", "toTime": "06:00"]), always = rule("always")
        await delivery.set(databases: ["db": [a, b]])
        await delivery.set(rules: [night, always])
        await delivery.set(failing: ["/db/Ann.dcm"])
        let queue = RoutingQueue(retryPause: .zero, now: { clock.now })
        clock.set(try at(29, 5, 59, 50))
        await queue.add([a], for: night, database: "db")
        await queue.add([a], for: always, database: "db")
        await queue.drain(through: delivery)
        #expect(await delivery.sent.count == 2)
        #expect(await delivery.promises == [.whenWindowOpens(try at(29, 21))])
        // The rule without a window tries at its interval.
        #expect(await queue.queued.map(\.nextTry) == [try at(29, 21), try at(29, 6, 0, 20)])
        clock.set(try at(29, 6, 0, 20))
        await queue.drain(through: delivery)
        #expect(await delivery.sent.count == 3)
        #expect(await queue.queued.map { $0.rule?.name } == ["night", "always"])

        // The Mac sleeps from before the next try until after the window closed again.
        clock.set(try at(30, 5, 59))
        await queue.drain(through: delivery)
        #expect(await delivery.sent.count == 5)
        clock.set(try at(30, 10))
        await queue.drain(through: delivery)
        #expect(await delivery.sent.count == 5)
        #expect(await queue.queued.map(\.nextTry) == [try at(30, 21)])
        #expect(await queue.queued.map(\.failureRetry) == [0])
        await delivery.set()
        clock.set(try at(30, 21))
        await queue.drain(through: delivery)
        #expect(await delivery.sent.count == 6)
        #expect(await queue.queued.isEmpty)
    }

    /// What a drain did not try, as its destination cannot be reached, waits too.
    @Test func whatWasNotTriedWaitsForTheWindowOfItsRule() async throws {
        func at(_ hour: Int, _ minute: Int = 0) throws -> Date {
            try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 29, hour: hour, minute: minute)))
        }
        let night = rule("night", ["scheduleType": 2, "fromTime": "21:00", "toTime": "06:00"])
        await delivery.set(rules: [night])
        await delivery.set(unreachable: ["AE4242"])
        let queue = RoutingQueue(retryPause: .zero, now: { clock.now })
        clock.set(try at(5, 59))
        await queue.add([a, b], for: night, database: "db")
        await queue.drain(through: delivery)
        clock.set(try at(6, 1))
        await queue.drain(through: delivery)
        #expect(await delivery.sent.map(\.allFiles) == [["/db/Ann.dcm"]])
        #expect(await queue.queued.map(\.failureRetry) == [2, 1])
        await delivery.set(unreachable: [])
        clock.set(try at(21))
        await queue.drain(through: delivery)
        #expect(await delivery.sent.dropFirst().map(\.allFiles) == [["/db/Bob.dcm"], ["/db/Ann.dcm"]])
    }

    /// What waits for the window is sent as the rule says when it opens.
    @Test func aTryLeftForTheWindowReadsItsRuleAgain() async throws {
        func at(_ hour: Int, _ minute: Int = 0) throws -> Date {
            try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 29, hour: hour, minute: minute)))
        }
        func night(_ changes: [String: Any] = [:]) -> RoutingRule {
            rule("night", ["scheduleType": 2, "fromTime": "21:00", "toTime": "06:00"].merging(changes) { $1 })
        }
        let later = night(["fromTime": "22:00"])
        for (rules, isOn, waits) in [([night()], true, false), ([night(["activated": false])], true, false), ([rule("renamed")], true, false),
                                     ([night()], false, false), ([later], true, true)] {
            await delivery.set(rules: [night()])
            await delivery.set(failing: ["/db/Ann.dcm"])
            let queue = RoutingQueue(retryPause: .zero, now: { clock.now })
            clock.set(try at(5, 59).addingTimeInterval(50))
            await queue.add([a], for: night(), database: "db")
            await queue.drain(through: delivery)
            #expect(await queue.queued.map(\.nextTry) == [try at(21)])

            await delivery.set()
            await delivery.set(rules: rules, isOn: isOn)
            let sent = await delivery.sent.count
            clock.set(try at(21))
            await queue.drain(through: delivery)
            let isSent = isOn && rules == [night()]
            #expect(await delivery.sent.count == sent + (isSent ? 1 : 0))
            #expect(await queue.queued.map(\.nextTry) == (waits ? [try at(22)] : []))
        }
    }

    @Test func aRuleRemovedOrTurnedOffSendsNothing() async {
        let later = rule("later", ["scheduleType": 1])
        await delivery.set(databases: ["db": [a]])
        let off = rule("later", ["scheduleType": 1, "activated": false])
        for (rules, isOn) in [([off], true), ([rule("renamed", ["scheduleType": 1])], true), ([later], false)] {
            await delivery.set(rules: rules, isOn: isOn)
            let queue = await run()
            await queue.schedule(request(later, [a], in: 0), database: "db")
            await queue.applyDue(through: delivery)
            #expect(await queue.scheduled(database: "db").isEmpty)
            #expect(await queue.queued.isEmpty)

            // Nor does what another run left to be sent.
            await queue.add([a], for: later, database: "db")
            #expect(await run().queued.isEmpty)
        }
        #expect(await delivery.applied.isEmpty)

        // Protected Mode sends nothing, and leaves what waits for the next launch.
        await delivery.set(rules: [later])
        await run().schedule(request(later, [a], in: 0), database: "db")
        await delivery.set(rules: [later], isProtected: true)
        let protected = await run()
        await protected.schedule(request(later, [a], in: 0), database: "db")
        await protected.applyDue(through: delivery)
        #expect(await delivery.applied.isEmpty)
        await delivery.set(rules: [later])
        #expect(await run().scheduled(database: "db").count == 1)
    }

    @Test func theRuleIsReadAgainWhenItsHourComes() async {
        let later = rule("later", ["scheduleType": 1, "delayTime": 1])
        await delivery.set(databases: ["db": [a]])
        // The delay is longer now, and the retries fewer.
        let edited = rule("later", ["scheduleType": 1, "delayTime": 3, "failureRetry": 1])
        await delivery.set(rules: [rule("another"), edited])
        let queue = await run()
        await queue.schedule(request(later, [a], in: 3600), database: "db")
        clock.advance(3600)
        await queue.applyDue(through: delivery)
        #expect(await delivery.applied.isEmpty)
        clock.advance(7200)
        await queue.applyDue(through: delivery)
        #expect(await queue.queued.map(\.failureRetry) == [1])

        // A rule a plugin gave, which the preferences never held, is as it was given.
        let given = RoutingRuleReference(rule("given"), isStored: false)
        await delivery.set(rules: [], isOn: false)
        await queue.schedule(RoutingRequest(rule: given, images: ["a"], arrival: clock.now, due: clock.now), database: "db")
        await queue.applyDue(through: delivery)
        #expect(await delivery.applied.map(\.rule) == ["later", "given"])
    }

    @Test func aRuleIsFoundAgainAmongOthersOfItsName() {
        let ct = rule("new route", ["filter": "CT"]), mr = rule("new route", ["filter": "MR"])
        let elsewhere = rule("new route", ["server": "ARCHIVE"])
        let reference = RoutingRuleReference(mr)
        #expect(reference.rule(in: [ct, mr, elsewhere]) == mr)
        let edited = rule("new route", ["filter": "MR", "failureRetry": 9])
        #expect(reference.rule(in: [edited, elsewhere]) == edited)
        #expect(reference.rule(in: [elsewhere]) == elsewhere)
        // Which of the two it was cannot be told.
        #expect(reference.rule(in: [ct, edited]) == nil)
    }

    @Test func whatIsDueTogetherIsAppliedOnce() async {
        let later = rule("later", ["scheduleType": 1]), other = rule("other", ["scheduleType": 1])
        await delivery.set(databases: ["db": [a, b]])
        await delivery.set(rules: [later, other])
        let queue = await run()
        await queue.schedule(request(later, [a], in: 10), database: "db")
        await queue.schedule(request(other, [a], in: 15), database: "db")
        await queue.schedule(request(later, [b, a], in: 20), database: "db")
        await queue.schedule(request(later, [b], in: 60), database: "db")
        clock.advance(20)
        await queue.applyDue(through: delivery)
        #expect(await delivery.applied.map(\.rule) == ["later", "other"])
        #expect(await delivery.applied.map(\.images) == [["a", "b"], ["a"]])
        #expect(await queue.scheduled(database: "db").count == 1)
    }

    /// The query to a destination that does not answer holds only its own rules.
    @Test func aSlowDestinationDoesNotHoldTheRulesOfTheOthers() async {
        let slow = StandInGate()
        let remote = rule("remote", ["scheduleType": 1, "server": "REMOTE"]), local = rule("local", ["scheduleType": 1])
        await delivery.set(databases: ["db": [a, b]])
        await delivery.set(rules: [remote, local])
        await delivery.set(stop: nil) { if $0.destinationName == "REMOTE" { await slow.pass() } }
        let queue = await run()
        await queue.schedule(request(remote, [a], in: 0), database: "db")
        let first = Task { await queue.applyDue(through: delivery) }
        await slow.arrived()

        await queue.schedule(request(local, [a], in: 0), database: "db")
        await queue.schedule(request(remote, [b], in: 0), database: "db")
        await queue.applyDue(through: delivery)
        #expect(await queue.queued.map { $0.rule?.name } == ["local"])
        // The slow one is asked about one rule at a time, and what it holds is kept.
        #expect(await delivery.applied.map(\.images) == [["a"], ["a"]])
        #expect(await run().scheduled(database: "db").map(\.images) == [["a"], ["b"]])

        await slow.open()
        await first.value
        #expect(await delivery.applied.map(\.rule) == ["remote", "local", "remote"])
        #expect(await queue.queued.map { $0.files.map(\.id) } == [["a"], ["a", "b"]])
        #expect(await queue.scheduled(database: "db").isEmpty)
    }

    @Test func quittingWhileARuleIsAppliedKeepsItsImages() async {
        let later = rule("later", ["scheduleType": 1])
        await delivery.set(databases: ["db": [a, b]])
        await delivery.set(rules: [later])
        await delivery.set(stop: .interrupted)
        let queue = await run()
        await queue.schedule(request(later, [a], in: 0), database: "db")
        await queue.applyDue(through: delivery)
        #expect(await delivery.applied.count == 1)

        await delivery.set(stop: nil)
        let next = await run()
        await next.applyDue(through: delivery)
        #expect(await next.queued.map(\.files) == [[a]])

        // Stopped from its activity, its images are not sent, and those of the next one are.
        await delivery.set(stop: .cancelled)
        await next.schedule(request(later, [b], in: 0), database: "db")
        await next.applyDue(through: delivery)
        #expect(await next.scheduled(database: "db").isEmpty)
        #expect(await next.queued.map(\.files) == [[a]])
    }

    @Test func theFileNamesNoPatientAndAnUnreadableOneIsIgnored() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("routing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = folder.path, kept = folder.appendingPathComponent(RoutingPendingFolder.fileName)
        let later = rule("later", ["scheduleType": 1, "filter": "name contains 'Alpha'"])
        await delivery.set(rules: [later])
        func run() async -> RoutingQueue {
            let queue = RoutingQueue(store: RoutingPendingFolder(), now: { clock.now })
            await queue.resume(database: database, through: delivery)
            return queue
        }
        let first = await run()
        await first.schedule(request(later, [a], in: 60), database: database)
        await first.add([b], for: later, database: database)
        let text = String(describing: try PropertyListSerialization.propertyList(from: Data(contentsOf: kept), format: nil))
        for identity in ["Alpha", "Ann", "Beta", "Bob", "P1", "P2", ".dcm"] { #expect(!text.contains(identity)) }
        let second = await run()
        #expect(await second.scheduled(database: database) == first.scheduled(database: database))
        #expect(await second.queued.map { $0.files.map(\.id) } == [["b"]])

        try Data("not a list".utf8).write(to: kept)
        let third = await run()
        #expect(await third.queued.isEmpty)
        await third.add([b], for: later, database: database)
        #expect(await run().queued.count == 1)
    }
}
