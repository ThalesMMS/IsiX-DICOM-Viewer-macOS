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

private let paris = TimeZone(identifier: "Europe/Paris")!
/// 2026-03-30 10:30:00 in Paris, the day after the change to summer time.
private let afterChange = Date(timeIntervalSinceReferenceDate: 796_552_200)

@Suite struct SmartAlbumDateVariablesTests {

    @Test func todayIsMidnightInTheTimeZone() {
        let variables = SmartAlbumDateVariables(now: afterChange, timeZone: paris)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: variables.today)
        #expect(parts.year == 2026 && parts.month == 3 && parts.day == 30)
        #expect(parts.hour == 0 && parts.minute == 0 && parts.second == 0)
    }

    @Test func calendarDaysFollowDaylightSavingAndMonthsCountSeconds() {
        let variables = SmartAlbumDateVariables(now: afterChange, timeZone: paris)
        let dates = Dictionary(uniqueKeysWithValues: variables.dates.map { ($0.name, $0.date) })
        // Across the change, yesterday's midnight is 23 hours back, not 24.
        #expect(variables.today.timeIntervalSince(dates["YESTERDAY"]!) == 23 * 3600)
        #expect(variables.today.timeIntervalSince(dates["MONTH"]!) == 31 * 86400)
        #expect(variables.today.timeIntervalSince(dates["YEAR"]!) == 365 * 86400)
        #expect(afterChange.timeIntervalSince(dates["LAST6HOURS"]!) == 6 * 3600)
        #expect(dates.count == 11)
    }

    @Test func placeholdersAreReplacedWithoutRegardToCase() {
        let variables = SmartAlbumDateVariables(now: afterChange, timeZone: paris)
        let expanded = variables.expandedFormat("date >= CAST($today, \"NSDate\") AND dateAdded >= CAST($2Months, \"NSDate\")")
        let today = String(format: "%lf", variables.today.timeIntervalSinceReferenceDate)
        #expect(expanded.contains("CAST(\(today), \"NSDate\")"))
        #expect(expanded.contains("$") == false)
        #expect(variables.substitutionVariables["NSDATE_TODAY"] as? Date == variables.today)
        #expect(variables.substitutionVariables.count == 11)
    }
}

@Suite struct AlbumNamingTests {

    @Test func takenNamesGetTheFirstFreeNumber() {
        #expect(AlbumNaming.uniqueName(for: "CT", existing: ["MR"]) == "CT")
        #expect(AlbumNaming.uniqueName(for: "CT", existing: ["CT", "CT #2", "CT #4"]) == "CT #3")
        #expect(AlbumNaming.uniqueName(for: "ct", existing: ["CT"]) == "ct")
    }

    @Test func composedAndDecomposedNamesDiffer() {
        #expect(AlbumNaming.uniqueName(for: "Caf\u{E9}", existing: ["Cafe\u{301}"]) == "Caf\u{E9}")
    }
}

@Suite struct StudyDateIntervalTests {

    @Test func presetsCountBackFromNow() {
        #expect(StudyDateInterval.change(forTag: 0, now: afterChange, timeZone: paris) == .clear)
        #expect(StudyDateInterval.change(forTag: 7, now: afterChange, timeZone: paris) == .since(afterChange.addingTimeInterval(-86400)))
        #expect(StudyDateInterval.change(forTag: 100, now: afterChange, timeZone: paris) == .custom)
        #expect(StudyDateInterval.change(forTag: 9, now: afterChange, timeZone: paris) == .unchanged)
    }

    @Test func todayAndAWeekAreCalendarSteps() {
        guard case .since(let midnight) = StudyDateInterval.change(forTag: 4, now: afterChange, timeZone: paris),
              case .since(let week) = StudyDateInterval.change(forTag: 5, now: afterChange, timeZone: paris) else {
            Issue.record("expected starts"); return
        }
        #expect(afterChange.timeIntervalSince(midnight) == 10.5 * 3600)
        // Seven calendar days back across the change: one hour less.
        #expect(afterChange.timeIntervalSince(week) == 7 * 86400 - 3600)
    }

    /// A moment of a time zone, by the Gregorian calendar.
    private func moment(_ zone: String, _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)))
    }

    @Test(arguments: [Calendar.Identifier.gregorian, .japanese, .buddhist])
    func aCustomIntervalKeepsTheDaysChosen(_ identifier: Calendar.Identifier) throws {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        // Of the Heisei era, its last day, and of the Reiwa era.
        for (year, month, day) in [(2015, 5, 5), (2018, 12, 31), (2019, 4, 30), (2019, 5, 1), (2026, 12, 23)] {
            let chosen = try moment("Asia/Tokyo", year, month, day, 14, 30)
            #expect(try StudyDateInterval.startOfDay(of: chosen, calendar: calendar) == moment("Asia/Tokyo", year, month, day))
            #expect(try StudyDateInterval.endOfDay(of: chosen, calendar: calendar) == moment("Asia/Tokyo", year, month, day, 23, 59, 59))
        }
    }

    @Test func aCustomIntervalOnTheDaysTheClockChanges() throws {
        // Paris's days of 23 and 25 hours; São Paulo's that started at 1:00, the one before it, and the one whose last hour came twice.
        for (zone, year, month, day) in [("Europe/Paris", 2026, 3, 29), ("Europe/Paris", 2026, 10, 25), ("America/Sao_Paulo", 2018, 11, 4),
                                         ("America/Sao_Paulo", 2018, 11, 3), ("America/Sao_Paulo", 2019, 2, 16)] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: zone))
            let chosen = try moment(zone, year, month, day, 12)
            // As composed from the year, the month and the day.
            var parts = calendar.dateComponents([.year, .month, .day], from: chosen)
            #expect(StudyDateInterval.startOfDay(of: chosen, calendar: calendar) == calendar.date(from: parts))
            (parts.hour, parts.minute, parts.second) = (23, 59, 59)
            #expect(StudyDateInterval.endOfDay(of: chosen, calendar: calendar) == calendar.date(from: parts))
        }
    }

    @Test func distantQueryOnlyForANewInterval() {
        let a = Date(timeIntervalSinceReferenceDate: 1), b = Date(timeIntervalSinceReferenceDate: 2)
        #expect(StudyDateInterval.needsDistantQuery(start: a, end: nil, askedStart: a, askedEnd: nil) == false)
        #expect(StudyDateInterval.needsDistantQuery(start: a, end: nil, askedStart: b, askedEnd: nil))
        #expect(StudyDateInterval.needsDistantQuery(start: nil, end: b, askedStart: nil, askedEnd: b))
        #expect(StudyDateInterval.needsDistantQuery(start: a, end: b, askedStart: a, askedEnd: nil))
        #expect(StudyDateInterval.needsDistantQuery(start: a, end: b, askedStart: a, askedEnd: b) == false)
    }

    @Test func searchesAskTheNodesFromThreeCharactersOrTwoOfAName() {
        for name in ["abc", "张伟", "佐藤", "김민", "李小明"] {
            #expect(StudySearchRules.queriesDistantNodes(searchText: name, searchType: 0), "\(name)")
        }
        for text in [nil, "", "ab", "ab*", "王", "あ", "김"] {
            #expect(StudySearchRules.queriesDistantNodes(searchText: text, searchType: 0) == false, "\(text ?? "nil")")
        }
        #expect(StudySearchRules.queriesDistantNodes(searchText: "CT", searchType: 5))
        #expect(StudySearchRules.queriesDistantNodes(searchText: "C", searchType: 5) == false)
    }
}

@Suite struct ImportRulesTests {

    private let archive: (String) -> Bool = { $0.hasSuffix(".zip") }

    @Test func droppedPaths() {
        #expect(DroppedPathRule.item(forDroppedPath: "/a/.hidden", exists: true, isDirectory: false, isArchive: archive) == .ignore)
        #expect(DroppedPathRule.item(forDroppedPath: "/a/b", exists: false, isDirectory: false, isArchive: archive) == .ignore)
        #expect(DroppedPathRule.item(forDroppedPath: "/a/b", exists: true, isDirectory: true, isArchive: archive) == .folder)
        #expect(DroppedPathRule.item(forDroppedPath: "/a/b.pages", exists: true, isDirectory: true, isArchive: archive) == .file)
        #expect(DroppedPathRule.item(forDroppedPath: "/a/b.app", exists: true, isDirectory: true, isArchive: archive) == .ignore)
        #expect(DroppedPathRule.item(forDroppedPath: "/a/w.xml", exists: true, isDirectory: false, isArchive: archive) == .wadoManifest)
        #expect(DroppedPathRule.item(forDroppedPath: "/a/l.dcmURLs", exists: true, isDirectory: false, isArchive: archive) == .wadoURLList)
        #expect(DroppedPathRule.item(forDroppedPath: "/a/s.zip", exists: true, isDirectory: false, isArchive: archive) == .archive)
        #expect(DroppedPathRule.item(forDroppedPath: "/a/dicomdir.", exists: true, isDirectory: false, isArchive: archive) == .dicomdir)
        #expect(DroppedPathRule.item(forDroppedPath: "/a/i.dcm", exists: true, isDirectory: false, isArchive: archive) == .file)
    }

    @Test func folderWalkSkipsApplicationBundles() {
        var walk = DroppedFolderWalk()
        #expect(walk.item(forRelativePath: "X.app", path: "/f/X.app", isRegularFile: false, isArchive: archive) == .ignore)
        #expect(walk.item(forRelativePath: "X.app/Contents/i", path: "/f/X.app/Contents/i", isRegularFile: true, isArchive: archive) == .ignore)
        #expect(walk.item(forRelativePath: "X.appendix", path: "/f/X.appendix", isRegularFile: true, isArchive: archive) == .ignore)
        #expect(walk.item(forRelativePath: "y.dcm", path: "/f/y.dcm", isRegularFile: true, isArchive: archive) == .file)
        #expect(walk.item(forRelativePath: "X.app/z", path: "/f/X.app/z", isRegularFile: true, isArchive: archive) == .file)
        #expect(walk.item(forRelativePath: "d/.DS_Store", path: "/f/d/.DS_Store", isRegularFile: true, isArchive: archive) == .ignore)
        #expect(walk.item(forRelativePath: "l.dcmURLs", path: "/f/l.dcmURLs", isRegularFile: true, isArchive: archive) == .wadoURLList)
        #expect(walk.item(forRelativePath: "DICOMDIR", path: "/f/DICOMDIR", isRegularFile: true, isArchive: archive) == .dicomdir)
    }

    @Test func aFileOfAFolderAndOfItsDICOMDIRIsImportedOnce() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try files.createDirectory(atPath: folder + "/DICOM", withIntermediateDirectories: true)
        defer { try? files.removeItem(atPath: folder) }
        let images = ["/DICOM/IM1", "/DICOM/IM2"].map { folder + $0 }
        for path in images + [folder + "/DICOMDIR"] { try Data().write(to: URL(fileURLWithPath: path)) }
        /// The files of a drop, a DICOMDIR giving those it names.
        func dropped(_ path: String) -> [String] {
            DroppedItemsPlan.withoutRepeats(DroppedItemsPlan.actions(forDroppedPaths: [path], isArchive: archive).flatMap {
                $0.item == .dicomdir ? images : [$0.path]
            })
        }
        #expect(dropped(folder).sorted() == images)
        #expect(dropped(folder + "/DICOMDIR") == images)
        #expect(DroppedItemsPlan.withoutRepeats(["/f/b", "/f/a", "/f//b", "/f/x/../a", "/f/B"]) == ["/f/b", "/f/a", "/f/B"])
    }

    @Test func downloadListsSplitOnEveryLineEnd() {
        #expect(DownloadURLList.lines(of: nil).isEmpty)
        for text in ["a\nb\n\nc", "a\rb\rc\r", "a\r\nb\r\nc\r\n", "a\rb\nc\r\n", " a \r\n\t\r\nb\t\n c"] {
            #expect(DownloadURLList.lines(of: text) == ["a", "b", "c"])
        }
    }

    @Test func aLineThatIsNoURLKeepsTheListAndNotTheOthers() {
        let whole = DownloadURLList(text: "http://h/1\r\nhttp://h/2?a=1&b=2\r\nhttp://h/3\r\n")
        #expect(whole.urls.map(\.absoluteString) == ["http://h/1", "http://h/2?a=1&b=2", "http://h/3"] && whole.refused.isEmpty)
        #expect(whole.isSpent(arrived: true) && !whole.isSpent(arrived: false))
        let damaged = DownloadURLList(text: "http://h/1\nhttp://[::1\nno address\nhttp://h/3")
        #expect(damaged.urls.map(\.absoluteString) == ["http://h/1", "http://h/3"] && damaged.refused == ["http://[::1", "no address"])
        #expect(!damaged.isSpent(arrived: true) && !damaged.isEmpty)
        for unread in [DownloadURLList(text: nil), DownloadURLList(text: "\r\n ")] {
            #expect(unread.isEmpty && !unread.isSpent(arrived: true))
        }
    }

    @Test func onlyWhatHoldsALinkedFileIsReadAgain() {
        let given = ["/in/CT/", "/in/one.dcm", "/in/study.zip", "/in/two.dcm", "/in/CT2"]
        #expect(DatabaseCopyRule.origins(given, ofLinked: ["/in/CT/SE1/IM1", "/in/CT/SE1/IM2", "/in/two.dcm"]) == ["/in/CT/", "/in/two.dcm"])
        #expect(DatabaseCopyRule.origins(given, ofLinked: []).isEmpty && DatabaseCopyRule.origins([], ofLinked: ["/in/one.dcm", "one.dcm", ""]).isEmpty)
        #expect(DatabaseCopyRule.origins(["/"], ofLinked: ["/Volumes/CD/IM1"]) == ["/"])
    }

    @Test func archivePasswords() {
        #expect(ArchivePasswordRule.needsPassword(afterStatus: 82))
        #expect(ArchivePasswordRule.needsPassword(afterStatus: 2) == false)
        #expect(ArchivePasswordRule.needsPasswordAgain(afterStatus: 2))
        #expect(ArchivePasswordRule.needsPasswordAgain(afterStatus: 9) == false)
        #expect([2, 3, 9, 51].allSatisfy { ArchiveExpansionFailure(unzipStatus: $0) == .damaged })
        #expect(ArchiveExpansionFailure(unzipStatus: 50) == .diskFull && ArchiveExpansionFailure(unzipStatus: 81) == .unsupportedMethod)
        #expect([0, 1, 11].allSatisfy { ArchiveExpansionFailure(unzipStatus: $0) == .incomplete })
        #expect(ArchiveExpansionFailure(unzipStatus: -1) == .other && ArchiveExpansionFailure(unzipStatus: 4) == .other)
    }

    @Test func copyOrLink() {
        let outside = DatabaseCopyRule.filesOutside(dataDirectory: "/db/DATABASE.noindex", in: ["/db/DATABASE.noindex/1/a.dcm", "/x/b.dcm"])
        #expect(outside == ["/x/b.dcm"])
        let never: (String) -> Bool = { _ in Issue.record("asked for a CD"); return false }
        #expect(DatabaseCopyRule.decision(copyEnabled: false, mode: 0, hasFilesOutside: true, firstPath: "/x", isOnCD: never) == .link)
        #expect(DatabaseCopyRule.decision(copyEnabled: true, mode: 0, hasFilesOutside: false, firstPath: "/x", isOnCD: never) == .link)
        #expect(DatabaseCopyRule.decision(copyEnabled: true, mode: 0, hasFilesOutside: true, firstPath: "/x", isOnCD: never) == .copy)
        #expect(DatabaseCopyRule.decision(copyEnabled: true, mode: 2, hasFilesOutside: true, firstPath: "/volumes/S/x", isOnCD: never) == .copy)
        #expect(DatabaseCopyRule.decision(copyEnabled: true, mode: 2, hasFilesOutside: true, firstPath: "/Users/x", isOnCD: never) == .link)
        #expect(DatabaseCopyRule.decision(copyEnabled: true, mode: 2, hasFilesOutside: true, firstPath: "/", isOnCD: never) == .link)
        #expect(DatabaseCopyRule.decision(copyEnabled: true, mode: 1, hasFilesOutside: true, firstPath: "/x", isOnCD: { _ in true }) == .copy)
        #expect(DatabaseCopyRule.decision(copyEnabled: true, mode: 3, hasFilesOutside: true, firstPath: "/x", isOnCD: never) == .askUser)
        // What goes to the server of a shared database is a copy, and nothing is asked.
        for (enabled, mode) in [(false, 0), (true, 0), (true, 1), (true, 2), (true, 3)] {
            #expect(DatabaseCopyRule.decision(copyEnabled: enabled, mode: mode, hasFilesOutside: true, firstPath: "/x", isShared: true, isOnCD: never) == .copy)
        }
        #expect(DatabaseCopyRule.decision(copyEnabled: true, mode: 0, hasFilesOutside: false, firstPath: "/x", isShared: true, isOnCD: never) == .link)
    }

    @Test func extensions() {
        #expect(DataFileExtension.forImportedFile(pathExtension: "jpeg", isDICOM: false) == "jpeg")
        #expect(DataFileExtension.forImportedFile(pathExtension: "tiff2", isDICOM: false) == "dcm")
        #expect(DataFileExtension.forImportedFile(pathExtension: "gz", isDICOM: false) == "dcm")
        #expect(DataFileExtension.forImportedFile(pathExtension: "hdr", isDICOM: true) == "dcm")
        #expect(DataFileExtension.forLinkedFile(pathExtension: "gz", isDICOM: false) == "gz")
        #expect(DataFileExtension.forLinkedFile(pathExtension: "", isDICOM: false) == "dcm")
    }

    @Test func maintenance() {
        #expect(ImportRefreshSchedule.wait(lastRefresh: 100, interval: ImportRefreshSchedule.listInterval, now: 103) == 2)
        #expect(RebuildEstimate.seconds(forFileCount: 1999) == 17)
        #expect(AutoCommentRule.studyComment(read: "abc", current: nil) == "abc")
        #expect(AutoCommentRule.studyComment(read: "", current: nil) == nil)
        #expect(PatientListLookup.identifier("  12 \n") == "12")
        #expect(PatientListLookup.identifier(" \n") == nil)
        #expect(PatientListLookup.nameQuery(words: ["DOE", "JOHN"]) == "*DOE JOHN")
        #expect(PatientListLookup.nameQuery(words: []) == nil)
    }

    @Test func aRebuildCountsTheFilesAndNotTheLinksOfTheirFolders() throws {
        let files = FileManager.default
        let data = files.temporaryDirectory.appendingPathComponent("rebuild-count-" + UUID().uuidString)
        defer { try? files.removeItem(at: data) }
        for path in ["10000/1.dcm", "10000/2.dcm", "20000/10001.dcm", "20000/.DS_Store", "loose.dcm", ".DS_Store"] {
            let file = data.appendingPathComponent(path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        try files.createDirectory(at: data.appendingPathComponent("30000"), withIntermediateDirectories: true)
        #expect(RebuildEstimate.fileCount(dataFolder: data.path) == 4)
        #expect(RebuildEstimate.fileCount(dataFolder: data.path + "-missing") == 0)
        // What the sheet added up before: the links of a folder have two of its own.
        let links = try files.attributesOfItem(atPath: data.appendingPathComponent("10000").path)[.referenceCount] as? Int
        #expect(links == 4)
    }

    @Test func surgicalTimelineSeries() {
        let predicate = SurgicalTimelineQuery.seriesPredicate(description: "Horos Surgical Procedure SR")
        let study = NSObject()
        func series(_ description: String?, _ study: Any?, protocolName: String? = nil) -> NSDictionary {
            ["name": description ?? NSNull(), "seriesDescription": protocolName ?? NSNull(), "study": study ?? NSNull()]
        }
        #expect(predicate.evaluate(with: series("Horos Surgical Procedure SR", study)))
        #expect(!predicate.evaluate(with: series("horos surgical procedure sr", study)))
        #expect(!predicate.evaluate(with: series("Horos Surgical Procedure SR ", study)))
        #expect(!predicate.evaluate(with: series(nil, study)))
        #expect(!predicate.evaluate(with: series("Horos Surgical Procedure SR", nil)))
        // The Protocol Name, kept in the attribute of that name, is not the description.
        #expect(!predicate.evaluate(with: series("Other", study, protocolName: "Horos Surgical Procedure SR")))
    }
}

@Suite struct FileRulesTests {
    @Test func compressionFollowsTheFirstMatchingRow() {
        let rows: [Any] = [["modality": "CT", "compression": 3, "quality": 2] as NSDictionary,
                           ["modality": "MR", "compression": 0, "quality": 5] as NSDictionary,
                           ["modality": "US", "compression": 2, "quality": 9] as NSDictionary]
        func choice(_ modality: String?, _ settings: [Any] = rows) -> (Int, Int32?) {
            let c = CompressionChoice.choice(forModality: modality, resolution: 512, resolutionLimit: 0,
                                             settings: settings, lowResolutionSettings: nil)
            return (c.compression, c.quality)
        }
        #expect(choice("CT") == (3, 2))
        #expect(choice("MR") == (3, 2))      // same as default: the first row
        #expect(choice("US") == (2, 0))      // JPEG: no quality
        #expect(choice("SR") == (CompressionKind.none, nil))
        #expect(choice("XA") == (3, 2))      // none matching: the first row
        #expect(choice(nil) == (3, 2))
        #expect(choice("CT", []) == (CompressionKind.none, nil))
    }

    @Test func rawDataBigEndianSlicesAreSwapped() {
        let layout = RawDataLayout(pixelType: 4)
        #expect(layout.bitsAllocated == 16 && !layout.isSigned && !layout.isLittleEndian && layout.pixelDataVR == "OW")
        let data = Data([0, 0, 1, 2, 3, 4, 5, 6, 7, 8])
        #expect(layout.fileHoldsSlices(length: UInt(data.count), rows: 1, columns: 2, slices: 2, offset: 2))
        #expect(!layout.fileHoldsSlices(length: UInt(data.count), rows: 1, columns: 2, slices: 3, offset: 2))
        #expect(layout.slice(1, of: data, rows: 1, columns: 2, offset: 2) == Data([6, 5, 8, 7]))
        #expect(RawDataLayout(pixelType: 0).photometricInterpretation == "RGB")
    }

    /// The sign each row of the pixel type matrix promises; the two of 8 bits
    /// name none, and raw samples of 8 bits go from 0 to 255.
    @Test func rawDataSignFollowsThePixelType() {
        #expect((0...5).map { RawDataLayout(pixelType: $0).isSigned } == [false, false, false, true, false, true])
    }

    @Test func deleteQueueFoldersInOrder() {
        #expect(DeleteQueueRules.parentFolders(of: ["/a/1", "/a/2", "/b/1", "/a/3"]) == ["/a", "/b"])
    }

    @Test func webPortalLinks() {
        #expect(WebPortalStudyLink.needsLink(studyUID: "1", patientUID: "SILVA", linkedStudyUIDs: [], linkedPatientUIDs: []))
        #expect(!WebPortalStudyLink.needsLink(studyUID: "1", patientUID: "SILVA", linkedStudyUIDs: ["1"], linkedPatientUIDs: ["silvá"]))
        #expect(WebPortalStudyLink.needsLink(studyUID: "1", patientUID: "SILVA", linkedStudyUIDs: ["1"], linkedPatientUIDs: [NSNull()]))
    }
}

@Suite struct ExportRulesTests {
    @Test func aDocumentTitleIsOneFileNameNeverAPath() {
        #expect(ExportNaming.pdfFile(title: "Report") == "Report.pdf")
        #expect(ExportNaming.pdfFile(title: "Report.PDF") == "Report.PDF")
        #expect(ExportNaming.pdfFile(title: "Laudo 10/12/2026") == "Laudo 10-12-2026.pdf")
        #expect(ExportNaming.pdfFile(title: "Seen 10:30\r\nby\u{0}phone ") == "Seen 10-30  by phone.pdf")
        #expect(ExportNaming.pdfFile(title: "../../../Desktop/Contract") == "Desktop-Contract.pdf")
        #expect(ExportNaming.pdfFile(title: "/etc/x.pdf") == "etc-x.pdf")
        #expect(ExportNaming.pdfFile(title: "...hidden") == "hidden.pdf")
        for nothing in [nil, "", " ", ".", "..", "../..", "/", "\n", ".pdf", "..pdf"] as [String?] {
            let name = ExportNaming.pdfFile(title: nothing)
            #expect(name == "PDFFile.pdf" || name == "pdf.pdf", "\(nothing ?? "nil") gives \(name)")
        }
        for long in [String(repeating: "a", count: 300), String(repeating: "\u{E9}", count: 200), String(repeating: "\u{D55C}", count: 120)] {
            let name = ExportNaming.pdfFile(title: long + ".pdf")
            #expect(name.hasSuffix(".pdf") && name.hasPrefix(String(long.prefix(20))))
            #expect(name.decomposedStringWithCanonicalMapping.utf8.count <= 255)
        }
    }

    @Test func mediaNamesKeepTheWritingASCIILacks() {
        #expect(ExportNaming.mediaName("Иванов Иван") == "Иванов_Иван")
        #expect(ExportNaming.mediaName("Петров Пётр") == "Петров_Пётр")
        #expect(ExportNaming.mediaName("محمد علي") == "محمد_علي")
        #expect(ExportNaming.mediaName("张伟") == "张伟")
        #expect(ExportNaming.mediaName("김민준") == "김민준")
        #expect(ExportNaming.mediaName("山田 太郎") == "山田_太郎")
        #expect(ExportNaming.mediaName("КТ грудной клетки - 1234") == "КТ_грудной_клетки__1234")
        // What ASCII can write stays as it was.
        #expect(ExportNaming.mediaName("João Conceição", patientID: "12") == "Joao_Conceicao")
        #expect(ExportNaming.mediaName("CT Chest? - 7") == "CT_Chest__7")
        #expect(ExportNaming.mediaName("   ") == "___")
        // Nothing to read in the name.
        for empty in [nil, "", "^^", "???", " ", "../"] as [String?] {
            #expect(ExportNaming.mediaName(empty, patientID: "P-12/3") == "P123", "\(empty ?? "nil")")
        }
        #expect(ExportNaming.mediaName("^^", patientID: "№/7") == "№7")
        #expect(ExportNaming.mediaName(nil) == "AAA")
        #expect(ExportNaming.mediaName("", patientID: "...") == "AAA")
        // One component, whole characters, with room for what the export adds.
        #expect(ExportNaming.mediaName("Ж/\u{301}..\n/\u{0}Ы") == "Ж\u{301}Ы")
        for letter in ["ж", "한", "\u{1F600}"] {
            let name = ExportNaming.mediaName(String(repeating: letter, count: 300))
            #expect(name.utf8.count <= 200 && name.utf8.count > 190 && name.allSatisfy { String($0) == letter })
        }
        // Patients exported one after the other get folders of their own.
        var first = MediaPatientFolders(), second = MediaPatientFolders()
        #expect(first.folder(key: "1", sanitizedName: ExportNaming.mediaName("Иванов Иван"))
                != second.folder(key: "2", sanitizedName: ExportNaming.mediaName("Петров Пётр")))
    }

    @Test func namesLoseWhatFileSystemsAndDICOMDIRRefuse() {
        #expect(ExportNaming.replacingNotAdmitted("Silva, Ana^B. 1/2 a:b*c?<d>|e#f%g\\h", preserveHyphens: false) == "Silva_AnaB_12_abcdefgh")
        #expect(ExportNaming.replacingNotAdmitted("CT-Chest - 2", preserveHyphens: true) == "CT-Chest_-_2")
        #expect(ExportNaming.replacingNotAdmitted("CT-Chest - 2", preserveHyphens: false) == "CTChest__2")
        #expect(ExportNaming.patientFolder(name: nil, addDICOMDIR: false) == "unnamed")
        #expect(ExportNaming.patientFolder(name: "...", addDICOMDIR: false) == "unnamed")
        #expect(ExportNaming.patientFolder(name: "Müller^José", addDICOMDIR: true) == "MULLER")
        #expect(ExportNaming.patientFolder(name: "ABCDEFGH", addDICOMDIR: true) == "ABCDEFGH")
        #expect(ExportNaming.patientFolder(name: "....", addDICOMDIR: true) == "UNNAMED")
        #expect(ExportNaming.studyFolder(name: "Chest CT", id: "A-12", addDICOMDIR: false) == "Chest_CT - A-12")
        #expect(ExportNaming.studyFolder(name: "", id: nil, addDICOMDIR: false) == "unnamed - 0")
        #expect(ExportNaming.studyFolder(name: "x", id: "acc123456789", addDICOMDIR: true) == "ACC1234")
        #expect(ExportNaming.seriesFolder(name: nil, number: "3", addDICOMDIR: false) == "series_3")
        #expect(ExportNaming.seriesFolder(name: "T1 axial", number: "12345678901", addDICOMDIR: true) == "12345678")
        #expect(ExportNaming.imageFile(folder: "/x", seriesCount: 2, imageNumber: 7, pathExtension: "dcm", addDICOMDIR: false) == "/x/IM-0002-0007.dcm")
        #expect(ExportNaming.imageFile(folder: "/x", seriesCount: 2, imageNumber: 7, pathExtension: "dcm", addDICOMDIR: true) == "/x/00020007")
        #expect(ExportNaming.imageFile(folder: "/x", seriesCount: 2, imageNumber: 7, pathExtension: "dcm", addDICOMDIR: false, attempt: 3) == "/x/IM-0002-0007-0003.dcm")
        #expect(ExportNaming.imageFile(folder: "/x", seriesCount: 2, imageNumber: 7, pathExtension: "dcm", addDICOMDIR: true, attempt: 3) == "/x/00073")
    }

    @Test func dicomdirFileIDsStayValidAcrossCollisions() {
        #expect(ExportNaming.studyFolder(name: nil, id: "A+B", addDICOMDIR: true) == "AB")
        #expect(ExportNaming.studyFolder(name: nil, id: "dicomdir", addDICOMDIR: true) == "0")
        #expect(ExportNaming.studyFolder(name: nil, id: "+++", addDICOMDIR: true) == "0")
        #expect(ExportNaming.studyFolder(name: nil, id: "ßßßßß", addDICOMDIR: true) == "SSSSSSSS")
        #expect(ExportNaming.seriesFolder(name: nil, number: "-", addDICOMDIR: true) == "0")
        for number: Int32 in [.min, -1, 0, 9999, 10000, .max] {
            var names = [ExportNaming.imageFile(folder: "/x", seriesCount: 1, imageNumber: number,
                                                 pathExtension: "dcm", addDICOMDIR: true)]
            for attempt: Int32 in [2, 3, 9999, 10000, 10001, .max] {
                names.append(ExportNaming.imageFile(folder: "/x", seriesCount: 1, imageNumber: number,
                                                    pathExtension: "dcm", addDICOMDIR: true, attempt: attempt))
            }
            #expect(Set(names).count == names.count)
            #expect(names.allSatisfy { $0.range(of: "^/x/[A-Z0-9_]{1,8}$", options: .regularExpression) != nil })
        }
        let over = ExportNaming.imageFile(folder: "/x", seriesCount: 10000, imageNumber: 1, pathExtension: "dcm", addDICOMDIR: true)
        #expect(over.range(of: "^/x/[A-Z0-9_]{1,8}$", options: .regularExpression) != nil)
    }

    @Test func moviePathsAndZipArguments() {
        let paths = NSMutableDictionary()
        MovieExportPaths.record("/out/A/B_1.mp4", relativeTo: "/out", seriesID: 4, kind: "mp4", in: paths)
        MovieExportPaths.record("/out/A/B_1_thumb.jpg", relativeTo: "/out", seriesID: 4, kind: "thumb", in: paths)
        #expect((paths[NSNumber(value: 4)] as? NSDictionary) == ["mp4": "A/B_1.mp4", "thumb": "A/B_1_thumb.jpg"] as NSDictionary)
        #expect(ZipCommand.flatArguments(archive: "a.zip", files: ["1", "2"]) == ["-q", "-j", "a.zip", "1", "2"])
        #expect(ZipCommand.recursiveArguments(archive: "a.zip", names: ["P", "-DOE"]) == ["-q", "-r", "a.zip", "./P", "./-DOE"])
        #expect(ZipCommand.encrypts("secret") && !ZipCommand.encrypts("") && !ZipCommand.encrypts(nil))
        #expect(ZipCommand.chunks(count: 2001) == [0..<1000, 1000..<2000, 2000..<2001])
        #expect(ZipCommand.entryNames(["/a/x", "/a/y"], exists: { _ in true }) == ["x", "y"])
        #expect(ZipCommand.entryNames(["/a/x", "/b/y"], exists: { _ in true }) == nil)
        #expect(ZipCommand.entryNames(["/a/x"], exists: { _ in false }) == nil)
    }

    @Test func seriesFilterAndEmailSheets() {
        let images: NSArray = [["series": ["name": "OsiriX ROI SR", "id": "1"]], ["series": ["name": "CT", "id": "5003"]],
                               ["series": ["name": "CT", "id": "2"]]]
        var kept = images
        for predicate in ExportSeriesFilter.predicates() { kept = kept.filtered(using: predicate) as NSArray }
        #expect(kept.count == 1)
        // An anonymized medium: the app's reports only, never the pictures that have one of the numbers.
        let basicText = "1.2.840.10008.5.1.4.1.1.88.11", ct = "1.2.840.10008.5.1.4.1.1.2"
        let own = ExportSeriesFilter.ownReports(reportClasses: [basicText])
        func isOwn(_ name: String?, _ id: Int, _ sopClass: String?) -> Bool {
            var series: [String: Any] = ["id": id]
            series["name"] = name
            series["seriesSOPClassUID"] = sopClass
            return own.evaluate(with: ["series": series])
        }
        for (name, number) in ExportSeriesFilter.privateSeries {
            #expect(isOwn(name, Int(number)!, basicText))
            #expect(isOwn(name, 7, basicText)) // renumbered
            #expect(isOwn("Renamed", Int(number)!, basicText))
            #expect(isOwn(name, Int(number)!, nil))
            #expect(!isOwn("CT", Int(number)!, ct))
            #expect(!isOwn(nil, Int(number)!, nil))
        }
        #expect(!isOwn("Dose report", 999, basicText))
        #expect(!EmailSheetRules.acceptsPassword("1234567"))
        #expect(EmailSheetRules.acceptsPassword("12345678"))
        #expect(EmailSheetRules.notificationRecipients(selectedUsers: 0, typedAddress: "a@b") == .noneSelected)
        #expect(EmailSheetRules.notificationRecipients(selectedUsers: 1, typedAddress: "") == .accepted(newUserEmail: nil))
        #expect(EmailSheetRules.notificationRecipients(selectedUsers: 0, typedAddress: "abcd") == .missingAt)
        #expect(EmailSheetRules.notificationRecipients(selectedUsers: 0, typedAddress: "a@bcd") == .nameTooShort)
        #expect(EmailSheetRules.notificationRecipients(selectedUsers: 0, typedAddress: "ab@cd") == .accepted(newUserEmail: "ab@cd"))
        // A pasted address comes with the spaces and the line end around it.
        for typed in ["ana@clinica.com.br ", " ana@clinica.com.br", "\tana@clinica.com.br\n"] {
            #expect(EmailSheetRules.notificationRecipients(selectedUsers: 1, typedAddress: typed) == .accepted(newUserEmail: "ana@clinica.com.br"))
        }
        #expect(EmailSheetRules.notificationRecipients(selectedUsers: 1, typedAddress: "     ") == .accepted(newUserEmail: nil))
        #expect(EmailSheetRules.notificationRecipients(selectedUsers: 0, typedAddress: "     ") == .noneSelected)
    }
}

@Suite struct IndexMaintenanceRulesTests {

    @Test func keptIndexTakesOutTheSeriesWithoutImagesButNotTheMarker() {
        #expect(KeptIndexCleanup.removesSeries(name: "CT", id: 2, imageCount: 0))
        #expect(!KeptIndexCleanup.removesSeries(name: "CT", id: 2, imageCount: 1))
        #expect(!KeptIndexCleanup.removesSeries(name: SelectionImages.noAutodeletionName, id: SelectionImages.noAutodeletionID, imageCount: 0))
        // The name alone, or the number alone, is any other series.
        #expect(KeptIndexCleanup.removesSeries(name: SelectionImages.noAutodeletionName, id: 2, imageCount: 0))
        #expect(KeptIndexCleanup.removesSeries(name: "CT", id: SelectionImages.noAutodeletionID, imageCount: 0))
    }

    @Test func keptIndexTakesOutTheStudyOnlyWithNothingLeft() {
        #expect(KeptIndexCleanup.removesStudy(imagesLeft: 0, hasNoAutodeletionSeries: false, hasReport: false, isLocked: false))
        // Any image keeps it, hidden ones too: the study would take their files.
        #expect(!KeptIndexCleanup.removesStudy(imagesLeft: 1, hasNoAutodeletionSeries: false, hasReport: false, isLocked: false))
        #expect(!KeptIndexCleanup.removesStudy(imagesLeft: 0, hasNoAutodeletionSeries: true, hasReport: false, isLocked: false))
        #expect(!KeptIndexCleanup.removesStudy(imagesLeft: 0, hasNoAutodeletionSeries: false, hasReport: true, isLocked: false))
        #expect(!KeptIndexCleanup.removesStudy(imagesLeft: 0, hasNoAutodeletionSeries: false, hasReport: false, isLocked: true))
    }

    @Test func keptIndexTellsAFileThatIsGoneFromOneOutOfReach() {
        func gone(_ error: Int32, volume: Bool = true, inFolder: Bool = true, dataFolder: Bool = true) -> Bool {
            return KeptIndexCleanup.fileIsGone(openError: error, volumeIsThere: volume, inDatabaseFolder: inFolder, dataFolderIsThere: dataFolder)
        }
        #expect(gone(ENOENT))
        #expect(gone(ENOTDIR))
        #expect(gone(ENOENT, inFolder: false, dataFolder: false))
        #expect(!gone(ENOENT, volume: false))
        #expect(!gone(ENOENT, volume: false, inFolder: false))
        #expect(!gone(ENOENT, dataFolder: false))
        for error in [EACCES, EMFILE, EIO] { #expect(!gone(error)) }
    }

    @Test func aRichTextReportIsFollowedWhereItsEditorMovedIt() {
        func document(_ attached: String?, _ there: Set<String>) -> String? { ReportAttachment.document(of: attached, fileExists: there.contains) }
        #expect(document("/r/X.rtf", ["/r/X.rtf"]) == "/r/X.rtf")
        #expect(document("/r/X.rtf", ["/r/X.rtfd"]) == "/r/X.rtfd")
        #expect(document("/r/X.rtfd", ["/r/X.rtf"]) == "/r/X.rtf")
        // With both, the one attached.
        #expect(document("/r/X.rtf", ["/r/X.rtf", "/r/X.rtfd"]) == "/r/X.rtf")
        #expect(document("/r/X.rtfd", ["/r/X.rtf", "/r/X.rtfd"]) == "/r/X.rtfd")
        #expect(document("/r/X.rtf", []) == "/r/X.rtf")
        #expect(document("/r/X.v1.rtf", ["/r/X.rtfd", "/r/X.v1.rtfd"]) == "/r/X.v1.rtfd")
        #expect(document("/r/X.pages", ["/r/X.rtfd", "/r/X.rtf"]) == "/r/X.pages")
        #expect(document("https://host/X.rtf", []) == "https://host/X.rtf")
        #expect(document(nil, ["/r/X.rtf"]) == nil)
        #expect(ReportAttachment.fileExtensions.contains("rtfd"))
    }

    @Test func aStoredReportIsLookedForInsideTheDatabase() {
        let exists: (String) -> Bool = { $0 == "/base/REPORTS/a.pages" || $0 == "/elsewhere/b.pages" }
        #expect(ReportAttachment.isReachable(stored: "REPORTS/a.pages", inDatabaseAt: "/base", fileExists: exists))
        #expect(ReportAttachment.isReachable(stored: "/elsewhere/b.pages", inDatabaseAt: "/base", fileExists: exists))
        #expect(ReportAttachment.isReachable(stored: "https://host/c.pdf", inDatabaseAt: "/base", fileExists: exists))
        #expect(!ReportAttachment.isReachable(stored: "REPORTS/gone.pages", inDatabaseAt: "/base", fileExists: exists))
        #expect(!ReportAttachment.isReachable(stored: "", inDatabaseAt: "/base", fileExists: exists))
        #expect(!ReportAttachment.isReachable(stored: nil, inDatabaseAt: "/base", fileExists: exists))
    }

    @Test func aReportAnSRReplacedIsToldFromOneTheUserReplaced() {
        func taken(_ former: String, _ current: String?, _ there: Set<String>) -> Bool {
            ReportAttachment.wasTaken(from: former, now: current, reportsFolder: "/base/REPORTS/", fileExists: there.contains)
        }
        let mine = "/base/REPORTS/a.rtf", theirs = "/base/REPORTS/b.rtf"
        #expect(taken(mine, theirs, [theirs]))
        // Another the user attached meanwhile leaves the former one there.
        #expect(!taken(mine, theirs, [mine, theirs]))
        // The same document, edited or moved by its editor.
        #expect(!taken(mine, mine, [mine]))
        #expect(!taken(mine, "/base/REPORTS/a.rtfd", ["/base/REPORTS/a.rtfd"]))
        // An SR without a report, and a report the user deleted.
        #expect(taken(mine, nil, [mine]))
        #expect(taken(mine, "", [mine]))
        #expect(!taken(mine, nil, []))
        // A file of the user and a web address stay where they are.
        #expect(taken("/elsewhere/a.rtf", theirs, ["/elsewhere/a.rtf", theirs]))
        #expect(!taken("/elsewhere/a.rtf", "/elsewhere/a.rtf", ["/elsewhere/a.rtf"]))
        #expect(taken("https://host/a", theirs, [theirs]))
        #expect(!taken("https://host/a", "https://host/a", []))
    }

    @Test func aReportOnAVolumeThatIsOutIsNotLost() {
        let mounted: (String) -> Bool = { $0 == "/Volumes/Here" }
        #expect(ReportAttachment.isReachable(stored: "/Volumes/Out/a.pages", inDatabaseAt: "/base", fileExists: mounted))
        #expect(!ReportAttachment.isReachable(stored: "/Volumes/Here/gone.pages", inDatabaseAt: "/base", fileExists: mounted))
        #expect(!ReportAttachment.isReachable(stored: "/Users/gone.pages", inDatabaseAt: "/base", fileExists: mounted))
        #expect(!ReportAttachment.isReachable(stored: "/Volumes", inDatabaseAt: "/base", fileExists: mounted))
        #expect(!ReportAttachment.isReachable("/Volumes/Out/a.pages", fileExists: mounted))
        #expect(ReportAttachment.isOnVolumeThatIsOut("/Volumes/Out/a.pages", fileExists: mounted))
        #expect(!ReportAttachment.isOnVolumeThatIsOut("/Volumes/Here/gone.pages", fileExists: mounted))
        #expect(!ReportAttachment.isOnVolumeThatIsOut("REPORTS/a.pages", fileExists: mounted))
    }

    @Test func aReportThatIsAbsentWasDeletedIsOnAVolumeThatIsOutOrIsInItsSR() {
        let mounted: (String) -> Bool = { $0 == "/Volumes/Here" }
        func absence(_ attached: String?, archived: Bool) -> ReportAttachment.Absence {
            ReportAttachment.absence(of: attached, isArchived: { archived }, fileExists: mounted)
        }
        // The user deleted it: the SR it had is emptied.
        #expect(absence(nil, archived: true) == .deleted)
        #expect(absence("", archived: true) == .deleted)
        #expect(absence("/base/REPORTS/a.pages", archived: true) == .archived)
        #expect(absence("/Volumes/Here/a.pages", archived: true) == .archived)
        #expect(absence("/base/REPORTS/a.pages", archived: false) == .deleted)
        #expect(ReportAttachment.absence(of: "/Volumes/Out/a.pages", isArchived: { Issue.record("the SR was read"); return true },
                                         fileExists: mounted) == .onVolumeThatIsOut)
    }

    @Test func aReportInsideTheDatabaseIsStoredRelativeToIt() {
        #expect(ReportAttachment.storedPath("/base/REPORTS/a.pages", inDatabaseAt: "/base") == "REPORTS/a.pages")
        #expect(ReportAttachment.storedPath("/base/REPORTS/a.pages", inDatabaseAt: "/base/") == "REPORTS/a.pages")
        #expect(ReportAttachment.storedPath("/base2/REPORTS/a.pages", inDatabaseAt: "/base") == "/base2/REPORTS/a.pages")
        #expect(ReportAttachment.storedPath("/elsewhere/a.pages", inDatabaseAt: "/base") == "/elsewhere/a.pages")
        #expect(ReportAttachment.storedPath("/base/REPORTS/a.pages", inDatabaseAt: nil) == "/base/REPORTS/a.pages")
    }

    @Test func onlyAFileThatComesInCountsAsAnArrival() {
        func arrival(stored: String? = "12.dcm", file: String? = "/db/DATABASE.noindex/0/12.dcm", inside: Bool = true, rereading: Bool = false) -> Bool {
            return ImportArrival.isArrival(storedPath: stored, file: file, insideDataFolder: inside, rereading: rereading)
        }
        // What a rebuild that keeps the index reads.
        #expect(!arrival())
        // A new image, a study sent again under a new name, one added from outside
        // the data folder, and a reread asked for.
        #expect(arrival(stored: nil))
        #expect(arrival(file: "/db/DATABASE.noindex/0/99.dcm"))
        #expect(arrival(stored: "/Volumes/Disc/12.dcm", file: "/Volumes/Disc/12.dcm", inside: false))
        #expect(arrival(inside: false))
        #expect(arrival(rereading: true))
        #expect(arrival(file: nil))
    }

    private func listing(_ folders: [String: [String]]) -> (String) -> [String]? {
        return { folders[$0] }
    }

    @Test func hiddenNamesStayOutOfARebuild() {
        #expect(RebuildScan.includes("1000.dcm"))
        #expect(RebuildScan.includes("a.b"))
        #expect(!RebuildScan.includes(".DS_Store"))
        #expect(!RebuildScan.includes("."))
    }

    @Test func aRebuildReadsTheFoldersOfTheDataFolderThenTheROIs() {
        let folders = ["/data": ["1000", "2000", "unreadable"], "/data/1000": ["1.dcm", ".hidden", "2.dcm"],
                       "/data/2000": ["3.dcm"], "/rois": [".DS_Store", "x.dcm"]]
        #expect(RebuildScan.files(dataFolder: "/data", roisFolder: "/rois", contents: listing(folders))
                == ["/data/1000/1.dcm", "/data/1000/2.dcm", "/data/2000/3.dcm", "/rois/x.dcm"])
    }

    @Test func aRebuildReadsNothingOfAFolderItCannotList() {
        #expect(RebuildScan.files(dataFolder: "/data", roisFolder: nil, contents: listing([:])).isEmpty)
        #expect(RebuildScan.files(dataFolder: "/data", roisFolder: "/rois", contents: listing(["/rois": ["x"]])) == ["/rois/x"])
    }

    @Test func aRebuildSaysWhatItHasLeft() {
        #expect(RebuildStop(recoveryFolder: "/kept", complete: true) == .recoveryFilesIn("/kept"))
        #expect(RebuildStop(recoveryFolder: "/kept", complete: false) == .recoveryFilesIn("/kept"))
        #expect(RebuildStop(recoveryFolder: nil, complete: true) == .beforeTheIndexWasCopied)
        #expect(RebuildStop(recoveryFolder: nil, complete: false) == .maintenance)
    }

    @Test func theModelOfAnIndexIsFoundByItsVersion() {
        #expect(ModelUpgradeRules.modelFileName(forVersion: "2.4", current: "2.6") == "OsiriXDB_Previous_DataModel2.4.mom")
        #expect(ModelUpgradeRules.modelFileName(forVersion: "2.6", current: "2.6") == "OsiriXDB_DataModel.mom")
        #expect(ModelUpgradeRules.modelFileName(forVersion: nil, current: "2.6") == "OsiriXDB_Previous_DataModel(null).mom")
    }

    @Test func theVersionFileComesBeforeThePreference() {
        #expect(ModelUpgradeRules.recordedVersion(file: "2.4", preference: "9.9") == "2.4")
        #expect(ModelUpgradeRules.recordedVersion(file: nil, preference: "9.9") == "9.9")
        #expect(ModelUpgradeRules.recordedVersion(file: nil, preference: nil) == nil)
    }

    @Test func anEmptyRecordNamesNoModel() {
        #expect(ModelUpgradeRules.namesAnotherModel("2.4", current: "2.6"))
        #expect(!ModelUpgradeRules.namesAnotherModel("2.6", current: "2.6"))
        #expect(!ModelUpgradeRules.namesAnotherModel("", current: "2.6"))
        #expect(!ModelUpgradeRules.namesAnotherModel(nil, current: "2.6"))
    }

    @Test func anIndexOfAnotherModelIsUpgradedFromWhatTheRecordSays() {
        #expect(ModelUpgradeRules.versionToUpgrade(file: "2.4", preference: "2.6", current: "2.6", indexExists: true) == "2.4")
        #expect(ModelUpgradeRules.versionToUpgrade(file: nil, preference: "9.9", current: "2.6", indexExists: true) == "9.9")
        #expect(ModelUpgradeRules.versionToUpgrade(file: "2.6", preference: "9.9", current: "2.6", indexExists: true) == nil)
        #expect(ModelUpgradeRules.versionToUpgrade(file: "", preference: "9.9", current: "2.6", indexExists: true) == nil)
        #expect(ModelUpgradeRules.versionToUpgrade(file: nil, preference: nil, current: "2.6", indexExists: true) == nil)
    }

    @Test func withNoIndexThereIsNoUpgradeWhateverTheRecordSays() {
        #expect(ModelUpgradeRules.versionToUpgrade(file: "9.9", preference: "9.9", current: "2.6", indexExists: false) == nil)
        #expect(ModelUpgradeRules.versionToUpgrade(file: nil, preference: "9.9", current: "2.6", indexExists: false) == nil)
        #expect(ModelUpgradeRules.versionToUpgrade(file: "2.4", preference: "2.6", current: "2.6", indexExists: false) == nil)
    }

    @Test func anIndexWaitsForItsUpgradeWhileTheRecordNamesAnotherModel() {
        #expect(ModelUpgradeRules.indexAwaitsUpgrade(file: "2.4", preference: "2.6", current: "2.6"))
        #expect(ModelUpgradeRules.indexAwaitsUpgrade(file: nil, preference: "9.9", current: "2.6"))
        #expect(!ModelUpgradeRules.indexAwaitsUpgrade(file: "2.6", preference: "9.9", current: "2.6"))
        #expect(!ModelUpgradeRules.indexAwaitsUpgrade(file: nil, preference: nil, current: "2.6"))
    }

    @Test func theDisplayStateIsLeftOutOfAnUpgrade() {
        #expect(ModelUpgradeRules.seriesKeysLeftOut.subtracting(ModelUpgradeRules.imageKeysLeftOut) == ["displayStyle"])
        #expect(ModelUpgradeRules.imageKeysLeftOut.subtracting(ModelUpgradeRules.seriesKeysLeftOut) == ["wl", "ww"])
        #expect(ModelUpgradeRules.primitiveKeys.isDisjoint(with: ModelUpgradeRules.seriesKeysLeftOut))
        #expect(ModelUpgradeRules.primitiveKeys.contains("comment"))
    }

    @Test func anAttributeOfAFormerModelGoesUnderItsCurrentName() {
        #expect(ModelUpgradeRules.currentKey("locked", ofEntity: "Study") == "lockedStudy")
        #expect(ModelUpgradeRules.currentKey("frameNo", ofEntity: "Image") == "frameID")
        #expect(ModelUpgradeRules.currentKey("isKeyImage", ofEntity: "Image") == "storedIsKeyImage")
        #expect(ModelUpgradeRules.currentKey("mountedVolume", ofEntity: "Image") == "storedMountedVolume")
        #expect(ModelUpgradeRules.currentKey("name", ofEntity: "Study") == "name")
        // A name is renamed only in its own entity: a series keeps its mountedVolume.
        #expect(ModelUpgradeRules.currentKey("mountedVolume", ofEntity: "Series") == "mountedVolume")
        #expect(ModelUpgradeRules.currentKey("locked", ofEntity: "Image") == "locked")
    }

    @Test func whatTheCurrentModelDoesNotKeepIsNotCopied() {
        for entity in ["Study", "Series", "Image"] {
            #expect(ModelUpgradeRules.isRetired("dicomTime", ofEntity: entity))
            #expect(ModelUpgradeRules.isRetired("type", ofEntity: entity))
        }
        #expect(ModelUpgradeRules.isRetired("name", ofEntity: "Image"))
        #expect(!ModelUpgradeRules.isRetired("name", ofEntity: "Study"))
        #expect(!ModelUpgradeRules.isRetired("name", ofEntity: "Series"))
        #expect(!ModelUpgradeRules.isRetired("type", ofEntity: "Album"))
        #expect(ModelUpgradeRules.imageKeysLeftOut.isSuperset(of: ["wl", "ww"]))
    }

    @Test func aSavedLayoutBecomesTheDataItsReadersExpect() {
        let text = "<plist><array/></plist>\u{e9}"
        #expect(ModelUpgradeRules.upgradedValue(text, ofKey: "windowsState", entity: "Study") as? Data == Data(text.utf8))
        let stored = Data([1, 2, 3])
        #expect(ModelUpgradeRules.upgradedValue(stored, ofKey: "windowsState", entity: "Study") as? Data == stored)
        #expect(ModelUpgradeRules.upgradedValue(nil, ofKey: "windowsState", entity: "Study") == nil)
        #expect(ModelUpgradeRules.upgradedValue(text, ofKey: "windowsState", entity: "Series") as? String == text)
        #expect(ModelUpgradeRules.upgradedValue(text, ofKey: "comment", entity: "Study") as? String == text)
    }

    @Test func onlyAKeyImageKeepsAStoredValue() {
        #expect(ModelUpgradeRules.upgradedValue(NSNumber(value: true), ofKey: "isKeyImage", entity: "Image") as? NSNumber == NSNumber(value: true))
        #expect(ModelUpgradeRules.upgradedValue(NSNumber(value: false), ofKey: "isKeyImage", entity: "Image") == nil)
        #expect(ModelUpgradeRules.upgradedValue(nil, ofKey: "isKeyImage", entity: "Image") == nil)
        #expect(ModelUpgradeRules.upgradedValue(NSNumber(value: false), ofKey: "locked", entity: "Study") as? NSNumber == NSNumber(value: false))
    }

    @Test func aReportThatCanBeReachedIsKept() {
        let exists: (String) -> Bool = { $0 == "/reports/a.rtf" }
        #expect(ReportAttachment.isReachable("/reports/a.rtf", fileExists: exists))
        #expect(ReportAttachment.isReachable("http://example.invalid/report", fileExists: exists))
        #expect(ReportAttachment.isReachable("https://example.invalid/report", fileExists: exists))
        #expect(!ReportAttachment.isReachable("/reports/missing.rtf", fileExists: exists))
        #expect(!ReportAttachment.isReachable("", fileExists: { _ in true }))
        #expect(!ReportAttachment.isReachable(nil, fileExists: exists))
    }
}
