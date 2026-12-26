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
@testable import IsiXDatabase

@Suite struct StudyListRowRulesTests {
    @Test func selectedThumbnailsKeepTheirRowsWhenOthersArrive() {
        // Series that come before, between and after; the first selected is the one the preview shows.
        #expect(OutlineSelection.positions(of: ["7", "5"], in: ["1", "2", "5", "6", "7", "9"]) == [4, 2])
        #expect(OutlineSelection.positions(of: ["7", "5"], in: ["5", "7", "8"]) == [1, 0])
        // One that is gone, a row without an identifier, and none left.
        #expect(OutlineSelection.positions(of: ["7", "5"], in: [nil, "1", "5"]) == [2])
        #expect(OutlineSelection.positions(of: ["7"], in: ["1", "5"]).isEmpty)
    }

    @Test func thePreviewGoesBackToItsImageWhenOthersArrive() {
        #expect(PreviewAnimation.position(of: "b", frame: 0, among: ["a", "a2", "b", "c"], firstImageFrames: { nil }) == 2)
        #expect(PreviewAnimation.position(of: "b", frame: 0, among: ["a", "c"], firstImageFrames: { nil }) == nil)
        // The only image: its frame, when it has several; with others beside it, its place.
        #expect(PreviewAnimation.position(of: "m", frame: 7, among: ["m"], firstImageFrames: { NSNumber(value: 12) }) == 7)
        #expect(PreviewAnimation.position(of: "m", frame: 12, among: ["m"], firstImageFrames: { NSNumber(value: 12) }) == nil)
        #expect(PreviewAnimation.position(of: "m", frame: 0, among: ["m"], firstImageFrames: { NSNumber(value: 0) }) == 0)
        #expect(PreviewAnimation.position(of: "m", frame: 7, among: ["a", "m"], firstImageFrames: { NSNumber(value: 12) }) == 1)
    }


    private func row(_ values: [String: Any], study: Bool = true, distant: Bool = false) -> StudyListCell.Row {
        StudyListCell.Row(value: { values[$0] }, isDistant: { distant }, isStudyObject: { study },
                          reportPluginDate: { "plugin" }, latestReportDate: { "latest" }, note: { "note" },
                          displayName: { "[\($0 ?? "nil")]" }, numberOfImageSeries: { 4 }, localized: { "<\($0)>" })
    }

    private func value(_ identifier: String, _ values: [String: Any], reportsMode: Int32 = 0, hide: Bool = false, age: Int = 0,
                       study: Bool = true, distant: Bool = false) -> Any? {
        StudyListCell.objectValue(identifier: identifier, reportsMode: reportsMode, hidePatientName: { hide }, ageDisplay: { age },
                                  row: row(values, study: study, distant: distant))
    }

    @Test func cellsOfStudiesAndSeries() {
        #expect(value("reportURL", ["type": "Study"], reportsMode: 3) as? String == "plugin")
        #expect(value("reportURL", ["type": "Study", "reportURL": "/r"]) as? String == "latest")
        #expect(value("reportURL", ["type": "Study"]) == nil)
        #expect(value("stateText", ["stateText": "0"]) == nil)
        #expect(value("stateText", ["stateText": 2]) as? Int == 2)
        #expect(value("name", ["type": "Study", "name": "Doe"]) as? String == "[Doe]")
        #expect(value("name", ["type": "Study", "name": "Doe"], hide: true, distant: true) as? String == "<Name hidden>")
        #expect(value("patientID", ["type": "Series", "patientID": "P"]) as? String == "")
        #expect(value("noSeries", ["type": "Study"]) as? String == "4")
        #expect(value("noSeries", ["type": "Study", "imageSeries": [1, 2] as NSArray], study: false) as? String == "2")
        #expect(value("studyName", ["type": "Series", "seriesDescription": ""]) as? String == "<unknown>")
        #expect(value("studyName", ["type": "Series", "seriesDescription": "Axial"]) as? String == "Axial")
    }

    @Test func ageColumn() {
        #expect(StudyListCell.age(display: 2, yearOld: { "45 y" }, acquisition: { "46 y" }, suffix: " y") as? String == "45/46 y")
        #expect(StudyListCell.age(display: 2, yearOld: { "45 y" }, acquisition: { "45 y" }, suffix: " y") as? String == "45 y")
        #expect(StudyListCell.age(display: 7, yearOld: { "2 y" }, acquisition: { "3 m" }, suffix: " y") as? String == "2 y/3 m")
        // An age missing is not written, and a cell without one is empty: a study without a birth date, a surgical record.
        for missing in [nil, ""] as [String?] {
            #expect(StudyListCell.age(display: 2, yearOld: { missing }, acquisition: { "3 m" }, suffix: " y") as? String == "3 m")
            #expect(StudyListCell.age(display: 2, yearOld: { "45 y" }, acquisition: { missing }, suffix: " y") as? String == "45 y")
            for display in 0...2 {
                let cell = value("yearOld", ["type": "Study", "yearOld": missing, "yearOldAcquisition": missing].compactMapValues { $0 },
                                 age: display, study: false)
                #expect(cell as? String ?? "" == "", "option \(display): \(cell ?? "nothing")")
            }
        }
        #expect(StudyListCell.age(display: 1, yearOld: { "a" }, acquisition: { "b" }, suffix: " y") as? String == "b")
    }

    @Test func drawingARow() {
        #expect(StudyListRowStyle.font(isStudy: false, isDistant: { true }, listed: { nil }) == .series)
        #expect(StudyListRowStyle.font(isStudy: true, isDistant: { true }, listed: { false }) == .distant)
        #expect(StudyListRowStyle.font(isStudy: true, isDistant: { false }, listed: { false }) == .regular)
        #expect(StudyListRowStyle.font(isStudy: true, isDistant: { false }, listed: { nil }) == .bold)
        #expect(StudyListRowStyle.samePatientBackground(enabled: true, selectionIsStudy: { true }, isSelection: false,
                                                        patientUID: { "AB" }, selectedPatientUID: { "ab" }))
        #expect(!StudyListRowStyle.samePatientBackground(enabled: true, selectionIsStudy: { true }, isSelection: false,
                                                         patientUID: { "A" }, selectedPatientUID: { "a" }))
        #expect(StudyListRowStyle.recency(dateSinceNow: nil, date: nil, todayStart: { 0 }, added: { (false, nil) }) == .tenMinutes)
        #expect(StudyListRowStyle.recency(dateSinceNow: -2 * 86400, date: 0, todayStart: { 0 }, added: { (true, -30) }) == .received)
        #expect(StudyListRowStyle.reportIcon(url: "https://x", databaseIsLocal: true) == .web)
        #expect(StudyListRowStyle.reportIcon(url: "https://x", databaseIsLocal: false) == .file)
        #expect(StudyListRowStyle.reportIcon(url: "", databaseIsLocal: true) == nil)
        // Without a date the tool tip says today, as the message to nil answered 0.
        #expect(StudyListRowStyle.toolTip(now: 1_000_000, acquired: nil, added: nil, todayStart: 0) == .today)
        let (now, midnight) = (1_000_000.0, 1_000_000.0 - 10 * 3600)
        func tip(acquired: Double, added: Double? = nil) -> StudyListRowStyle.ToolTip? {
            StudyListRowStyle.toolTip(now: now, acquired: now - acquired, added: added.map { now - $0 }, todayStart: midnight)
        }
        #expect(tip(acquired: 30) == .tenMinutes && tip(acquired: 1800) == .hour && tip(acquired: 3 * 3600) == .fourHours)
        #expect(tip(acquired: 9 * 3600, added: 30) == .today && tip(acquired: 11 * 3600, added: 30) == .addedMinute)
        #expect(tip(acquired: 11 * 3600, added: 90) == nil)
    }

    /// The icon before the name and its tool tip have one today, the local one.
    @Test(arguments: [("America/Sao_Paulo", 22, 22.5, 22, 8.0, true), ("America/Sao_Paulo", 22, 10, 21, 22, false),
                      ("Asia/Tokyo", 22, 14, 22, 8, true), ("Asia/Tokyo", 22, 10, 21, 22, false)])
    func iconAndToolTipOfToday(zone: String, day: Int, hour: Double, acquiredDay: Int, acquiredHour: Double, isToday: Bool) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        func midnight(_ day: Int) throws -> Double {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day))).timeIntervalSinceReferenceDate
        }
        let today = try midnight(day), now = today + hour * 3600, acquired = try midnight(acquiredDay) + acquiredHour * 3600
        #expect(StudyListRowStyle.recency(dateSinceNow: acquired - now, date: acquired, todayStart: { today }, added: { (false, nil) })
                == (isToday ? .today : nil))
        #expect(StudyListRowStyle.toolTip(now: now, acquired: acquired, added: nil, todayStart: today) == (isToday ? .today : nil))
    }

    @Test func editsColumnsAndTree() {
        #expect(StudyListEdit.write(key: "stateText", value: -1, rowType: { "Study" }) == .skip)
        #expect(StudyListEdit.write(key: "lockedStudy", value: "1", rowType: { "Series" }) == .skip)
        #expect(StudyListEdit.write(key: "lockedStudy", value: 1, rowType: { "Study" }) == .locked(true))
        #expect(StudyListColumns.menuOrder(titles: ["b", "a", "c"]) == [1, 0, 2])
        // Equal titles keep the order of the columns.
        #expect(StudyListColumns.menuOrder(titles: ["b", "", "a", "", "b"]) == [1, 3, 2, 0, 4])
        #expect(StudyListColumns.savedIsReadable(nil) && StudyListColumns.savedIsReadable(["Name": 1]))
        #expect(StudyListColumns.savedIsReadable("Name") == false && StudyListColumns.savedIsReadable([1, 2]) == false)
        #expect(StudyListColumns.change(visible: true, saved: 1, isSelectedColumn: { true }) == nil)
        #expect(StudyListColumns.change(visible: true, saved: 0, isSelectedColumn: { true })
                == StudyListColumns.Change(visible: false, selectFirstColumn: true, scrollToColumn: false))
        #expect(StudyListTree.isExpandable(surgicalRow: false, isDistant: { true }, isStudyNode: { false }, type: { "Study" }) == false)
        #expect(StudyListTree.childCount(type: "Study", noFiles: { 9 }, imageSeries: { [1, 2, 3] as NSArray }) == 3)
    }

    @Test func historyOfTheSelectedRowsDatabase() {
        // The same database: only another patient changes the history.
        #expect(ComparativeHistory.historyChanged(selected: "ABC", shown: "abc", sameDatabase: true) == false)
        #expect(ComparativeHistory.historyChanged(selected: "ABC", shown: "XYZ", sameDatabase: true) == true)
        #expect(ComparativeHistory.historyChanged(selected: "ABC", shown: nil, sameDatabase: true) == true)
        // The same patient in another database has another history.
        #expect(ComparativeHistory.historyChanged(selected: "ABC", shown: "ABC", sameDatabase: false) == true)
        #expect(ComparativeHistory.historyChanged(selected: "ABC" as NSString, shown: "XYZ", sameDatabase: false) == true)
        // A row without a patient UID keeps the history shown.
        #expect(ComparativeHistory.historyChanged(selected: nil, shown: "ABC", sameDatabase: false) == false)
        #expect(ComparativeHistory.historyChanged(selected: nil, shown: nil, sameDatabase: true) == false)
        #expect(ComparativeHistory.historyChanged(selected: 3, shown: "ABC", sameDatabase: false) == false)
    }

    @Test func historyMergeAndDeletion() {
        #expect(ComparativeHistory.patientChanged(selected: nil, shown: "x") == false)
        #expect(ComparativeHistory.patientChanged(selected: "ABC", shown: nil) == true)
        #expect(ComparativeHistory.row(of: "1", in: nil) == 0)
        #expect(ComparativeHistory.row(of: nil, in: ["1"]) == nil)
        #expect(ComparativeHistory.newStudy("1", uids: ["1", "2", "1"], isQueryNode: { $0 == 2 }) == (true, [2]))
        #expect(StudyMerge.destinationSeries(count: 3, isSeries: { _ in true }, imageExtension: { $0 == 2 ? "jpg" : "dcm" }) == 1)
        #expect(StudyMerge.formerIdentity(otherNames: "Old", otherIDs: "", name: "New", patientID: nil) == ("Old - New", ""))
        #expect(StudyDeletion.locked(2, of: 2) == .all && StudyDeletion.locked(0, of: 0) == .none)
        #expect(StudyDeletion.companionFile(of: "/a/b.hdr") == "/a/b.img")
        #expect(!StudyDeletion.removesFolder(contents: [".DS_Store"]))
        #expect(!StudyDeletion.removesFolder(contents: nil))
        #expect(StudyDeletion.removesFolder(contents: []))
        #expect(StudyDeletion.question(albumRow: 1, thumbnails: false, smartAlbum: { false }) == .deleteOrRemove)
    }

    /// The files of a merged study are filed by the date of birth too, and a
    /// study without a name or an ID is not another patient for that.
    @Test func aMergeComparesTheWholePatient() throws {
        let saoPaulo = try #require(TimeZone(identifier: "America/Sao_Paulo")), paris = try #require(TimeZone(identifier: "Europe/Paris"))
        func patient(_ day: String?, name: String? = "SILVA JOAO", id: String? = "123", uid: String? = nil, importedIn zone: TimeZone? = nil) -> StudyMerge.PatientIdentity {
            .init(name: name, patientID: id, patientUID: uid ?? "SILVA JOAO-123-\(day ?? "")",
                  birthDate: day.flatMap { StoredBirthDate.midnight(of: $0, in: zone ?? saoPaulo) }, identifierDay: day, timeZone: saoPaulo)
        }
        let dated = patient("19600101"), undated = patient(nil)
        #expect(!StudyMerge.changesPatient(from: dated, to: dated))
        #expect(StudyMerge.changesPatient(from: dated, to: undated) && StudyMerge.changesPatient(from: undated, to: dated))
        #expect(StudyMerge.changesPatient(from: dated, to: patient("19610101")))
        // The preferences leave the date out of the identifier: the dates tell.
        #expect(StudyMerge.changesPatient(from: patient("19600101", uid: "X"), to: patient("19610101", uid: "X")))
        #expect(StudyMerge.changesPatient(from: patient("19600101", uid: "X"), to: patient("19600101", uid: "Y")))
        #expect(StudyMerge.changesPatient(from: patient("19600101", id: "124"), to: dated) && StudyMerge.changesPatient(from: patient("19600101", name: "SILVA"), to: dated))
        // One day, imported in two time zones.
        let abroad = patient("19600101", importedIn: paris)
        #expect(abroad.birthDay == "19600101" && !StudyMerge.changesPatient(from: abroad, to: dated))
        #expect(!StudyMerge.changesPatient(from: patient(nil, name: nil, id: nil, uid: ""), to: patient(nil, name: "", id: "", uid: "")))

        let a = NSObject(), b = NSObject(), c = NSObject()
        #expect(StudyMerge.studiesForMerge([a, a]) { _ in dated } == nil)
        #expect(StudyMerge.studiesForUnification([a, a]) { _ in dated } == nil)
        #expect(StudyMerge.studiesForMerge([a, b, a]) { $0 === b ? abroad : dated } == [a, b])
        #expect(StudyMerge.studiesForUnification([a, b, a]) { $0 === b ? abroad : dated } == nil)
        for other in [undated, patient("19600101", id: "124"), patient("19600101", name: "SILVA"),
                      patient("19600101", uid: "Y"), patient("19610101", uid: dated.patientUID)] {
            #expect(StudyMerge.studiesForMerge([a, b, c]) { $0 === c ? other : dated } == nil)
            #expect(StudyMerge.studiesForUnification([a, b, a, c]) { $0 === c ? other : dated } == [a, b, c])
        }
    }

    @Test func aStudyIsDescribedByAFileOfItsOwn() {
        let files: [String: (studyUID: String?, isDocument: Bool)] = ["other": ("1.9", false), "own": ("1.2 ", false), "own pdf": ("1.2", true), "other pdf": ("1.9", true), "silent": (nil, false)]
        func own(_ paths: String...) -> String? { StudyMerge.ownFile(among: paths, ofStudy: "1.2") { files[$0] } }
        #expect(own("other", "own pdf", "unreadable", "own", "silent") == "own")
        #expect(own("other", "own pdf", "other pdf") == "own pdf")
        #expect(own("other", "unreadable", "other pdf") == nil && own() == nil)
        #expect(own("silent", "own") == "silent")
        // The files after it are not read.
        var read: [String] = []
        _ = StudyMerge.ownFile(among: ["own", "other"], ofStudy: "1.2") { read.append($0); return files[$0] }
        #expect(read == ["own"])
    }

    @Test func aMergeKeepsTheFormerNameAndIDOnlyWhenTheyChange() {
        func patient(_ name: String, _ id: String) -> StudyMerge.PatientIdentity {
            .init(name: name, patientID: id, patientUID: nil, birthDate: nil, identifierDay: nil)
        }
        func edits(_ name: String, _ id: String) -> [String: String] {
            let edits = StudyMerge.patientEdits(from: patient(name, id), to: patient("SILVA JOAO", "123"), values: ["123", "SILVA^JOAO", nil],
                                                former: (names: "OLDER - " + name, ids: "OLDER ID - " + id))
            return Dictionary(uniqueKeysWithValues: edits.map { ($0.tag, $0.value as? String ?? "?") })
        }
        let patient = ["(0010,0020)": "123", "(0010,0010)": "SILVA^JOAO", "(0010,0030)": ""]
        #expect(edits("SILVA JOAO", "123") == patient)
        #expect(edits("SILVA", "123") == patient.merging(["(0010,1001)": "OLDER - SILVA"]) { $1 })
        #expect(edits("SILVA JOAO", "124") == patient.merging(["(0010,1000)": "OLDER ID - 124"]) { $1 })
        #expect(edits("SILVA", "124").count == 5)
    }

    @Test func linkedOriginalsFollowTheDatabaseCommit() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(atPath: folder) }
        let header = folder + "/original.hdr", image = folder + "/original.img"
        for file in [header, image] { try Data([1]).write(to: URL(fileURLWithPath: file)) }
        StudyDeletion.removeLinkedFiles([header], deletionSaved: false) { _ in [] }
        for file in [header, image] { #expect(fm.fileExists(atPath: file)) }
        StudyDeletion.removeLinkedFiles([header], deletionSaved: true) { _ in [] }
        #expect(!fm.fileExists(atPath: folder))
    }

    @Test func aViewerClosesWithAnySeriesItHoldsAndListsTheOthersAgain() {
        func outcome(_ series: Set<String>, _ studies: Set<String>) -> StudyDeletion.OpenViewer {
            StudyDeletion.openViewer(series: series, studies: studies, losingSeries: ["phase 1"], losingStudies: ["A"])
        }
        #expect(outcome(["phase 1"], ["A"]) == .closes)
        #expect(outcome(["phase 1", "phase 2", "phase 3"], ["A"]) == .closes)
        #expect(outcome(["phase 2"], ["A"]) == .listsSeriesAgain)
        #expect(outcome(["other"], ["B", "A"]) == .listsSeriesAgain)
        #expect(outcome(["other"], ["B"]) == .stays)
        #expect(outcome([], []) == .stays)
    }

    @Test func aLinkedOriginalStaysWhileImagesOfTheDatabaseUseIt() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try fm.createDirectory(atPath: folder + "/folder", withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: folder) }
        let shared = folder + "/shared.hdr", companion = folder + "/shared.img", alone = folder + "/alone.dcm"
        for file in [shared, companion, alone] { try Data([1]).write(to: URL(fileURLWithPath: file)) }
        // Nobody can say which are in use: all stay.
        var left = StudyDeletion.removeLinkedFiles([shared, alone], deletionSaved: true) { _ in nil }
        #expect(left.unanswered == [shared, alone] && left.inUse.isEmpty && left.failed.isEmpty)
        #expect(fm.fileExists(atPath: shared) && fm.fileExists(atPath: alone))
        // The file of two deleted frames is asked about once; a file already gone is no
        // failure, and one that unlink refuses, here a folder, is.
        var asked: [[String]] = []
        left = StudyDeletion.removeLinkedFiles([shared, alone, shared, nil, folder + "/gone.dcm", folder + "/folder"], deletionSaved: true) {
            asked.append($0)
            return [shared]
        }
        #expect(asked == [[shared, alone, folder + "/gone.dcm", folder + "/folder"]])
        #expect(left.inUse == [shared] && left.unanswered.isEmpty)
        #expect(left.failed.map(\.path) == [folder + "/folder"] && left.failed.allSatisfy { $0.code != 0 })
        #expect(fm.fileExists(atPath: shared) && fm.fileExists(atPath: companion) && !fm.fileExists(atPath: alone))
    }

    @Test func queueLeavesHiddenEntriesIntact() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent(".hidden")
        try Data([1]).write(to: file)
        let later = Date(timeIntervalSinceNow: 600)
        #expect(DeleteQueueRules.removeEmptyFolders([folder.path], now: later).isEmpty)
        #expect(fm.fileExists(atPath: file.path))
        try fm.removeItem(at: file)
        #expect(DeleteQueueRules.removeEmptyFolders([folder.path], now: later) == [folder.path])
    }

    @Test func whatADeletionLeaves() {
        #expect(StudyDeletion.series(remainingImages: 0) == .remove)
        #expect(StudyDeletion.series(remainingImages: 3) == .recount)
        #expect(StudyDeletion.study(imagesOfImageSeries: []) == .remove)
        #expect(StudyDeletion.study(imagesOfImageSeries: [0, 0]) == .remove)
        #expect(StudyDeletion.study(imagesOfImageSeries: [0, 3]) == .recount)
        #expect(StudyDeletion.study(imagesOfImageSeries: [0, nil]) == .recount)
    }

    @Test func aDeletionNamesItsStudyOrSaysHowMany() {
        #expect(StudyDeletion.subject([("Silva^Maria", "12/03/2026")]) == .study("Silva^Maria \u{2014} 12/03/2026"))
        #expect(StudyDeletion.subject([("Silva^Maria", nil)]) == .study("Silva^Maria"))
        #expect(StudyDeletion.subject([("", "12/03/2026")]) == .study("12/03/2026"))
        #expect(StudyDeletion.subject([("Alves^Ana", "12/03/2026"), ("Silva^Maria", nil)]) == .studies(2))
    }

    @Test func onlyStudiesOfNodesAreNotDeleted() {
        #expect(StudyDeletion.onlyDistant([true, true]))
        #expect(!StudyDeletion.onlyDistant([true, false, true]))
        // No row read: nothing local was found, as the former loop answered.
        #expect(StudyDeletion.onlyDistant([Bool]()))
        var read = 0
        #expect(!StudyDeletion.onlyDistant([false, true, true].lazy.map { (distant: Bool) -> Bool in read += 1; return distant }))
        #expect(read == 1)
    }

    @Test func theStudiesOfTheSelection() {
        final class Study {}
        let a = Study(), b = Study()
        let distinct = StudyMerge.distinctStudies([a, nil, b, a, b, nil])
        #expect(distinct.count == 2 && distinct[0] === a && distinct[1] === b)
        let none = StudyMerge.distinctStudies([Study?]())
        #expect(none.isEmpty)
        #expect(StudyMerge.mergesSeriesOnly([true, true]))
        #expect(!StudyMerge.mergesSeriesOnly([true, false]))
        #expect(StudyMerge.mergesSeriesOnly([Bool]()))
    }

    // The study that stays is the first of each list.

    @Test func oneReportStaysAndTheOthersGetASeries() {
        #expect(StudyMerge.keptReport([.missing, .attached]) == 1 && StudyMerge.reportsInSeries([.missing, .attached]).isEmpty)
        #expect(StudyMerge.keptReport([.attached, .missing]) == 0 && StudyMerge.reportsInSeries([.attached, .missing]).isEmpty)
        #expect(StudyMerge.keptReport([.attached, .attached]) == 0 && StudyMerge.reportsInSeries([.attached, .attached]) == [1])
        #expect(StudyMerge.keptReport([.missing, .attached, .attached]) == 1 && StudyMerge.reportsInSeries([.missing, .attached, .attached]) == [2])
        // One the study cannot open gives way to one it can, and is not lost.
        #expect(StudyMerge.keptReport([.archived, .attached]) == 1 && StudyMerge.reportsInSeries([.archived, .attached]) == [0])
        #expect(StudyMerge.keptReport([.missing, .archived, .archived]) == 1 && StudyMerge.reportsInSeries([.missing, .archived, .archived]) == [2])
        #expect(StudyMerge.keptReport([.missing, .missing]) == nil && StudyMerge.reportsInSeries([.missing, .missing]).isEmpty)
    }

    @Test func aFileSaysWhatItsStudyIsUntilAMergeOfTheIndexAlone() {
        #expect(StudyMerge.isFile(ofStudy: "1.2.3", inStudy: "1.2.3"))
        #expect(StudyMerge.isFile(ofStudy: "1.2.3\0", inStudy: "1.2.3 "))
        #expect(!StudyMerge.isFile(ofStudy: "1.2.3", inStudy: "1.2.30"))
        #expect(StudyMerge.isFile(ofStudy: nil, inStudy: "1.2.3"))
        #expect(StudyMerge.isFile(ofStudy: "1.2.3", inStudy: ""))
    }

    @Test func aLockedStudyLocksTheMergedOne() throws {
        let locked = StudyMerge.Annotations(isLocked: true), unlocked = StudyMerge.Annotations()
        let old = Date(timeIntervalSinceNow: -100 * 86400)
        for (studies, stays) in [([locked, unlocked], true), ([unlocked, locked], true), ([unlocked, unlocked, locked], true), ([unlocked, unlocked], false)] {
            let merged = StudyMerge.annotations(merging: studies)
            #expect(merged.isLocked == stays)
            // The cleanup for space passes it by, and Delete refuses its images.
            let row = CleanupStudyRow(id: 0, patientUID: "A", date: old, dateOpened: old, dateAdded: old, isLocked: merged.isLocked, isInAlbum: false)
            #expect(try AutoCleanupPolicy.spaceCandidates(in: [row], preferences: AutoCleanupPreferences(), now: Date()).isEmpty == stays)
            #expect(StudyDeletion.locked(merged.isLocked ? 3 : 0, of: 3) == (stays ? .all : .none))
        }
    }

    @Test func theMergedStudyKeepsWhatWasWrittenInTheOthers() {
        let empty = StudyMerge.Annotations()
        let written = StudyMerge.Annotations(state: 2, note: "call back", comments: ["left", nil, "", "contrast"])
        #expect(StudyMerge.annotations(merging: [empty, written]) == StudyMerge.Annotations(state: 2, note: "call back", comments: ["left", nil, nil, "contrast"]))
        #expect(StudyMerge.annotations(merging: [written, empty]) == written)
        #expect(StudyMerge.annotations(merging: [written, written]) == written)

        // Both have their own: the study that stays keeps its state, and the texts follow each other.
        let own = StudyMerge.Annotations(state: 4, note: "urgent", comments: ["right", " ", nil, "contrast"])
        #expect(StudyMerge.annotations(merging: [own, written, written])
            == StudyMerge.Annotations(state: 4, note: "urgent\ncall back", comments: ["right - left", " ", nil, "contrast"]))
    }
}
