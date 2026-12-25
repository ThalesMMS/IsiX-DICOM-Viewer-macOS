//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import Testing
@testable import IsiXDatabase

@objc(StudyListRulesTestStudy)
private final class ModalityStudy: NSManagedObject {
    @NSManaged var modality: String
    @NSManaged var name: String?
}

@objc(StudyListRulesTestStudyOfSeries)
private final class SeriesStudy: NSManagedObject {
    @NSManaged var series: Set<NSManagedObject>
}

@Suite struct StudyListRulesTests {

    @Test func entireDatabaseResultShowsTheLargerCount() {
        #expect(EntireDatabaseResult.shownCount(distant: 0, local: 0, displayed: 0) == nil)
        #expect(EntireDatabaseResult.shownCount(distant: 3, local: 9, displayed: 4) == 9)
        #expect(EntireDatabaseResult.shownCount(distant: 4, local: 4, displayed: 4) == nil)
        // A negative count compared with the list's count is a huge unsigned one.
        #expect(EntireDatabaseResult.shownCount(distant: -1, local: 0, displayed: 3) == 0)
    }

    @Test func listPredicateAddsEachFilterInFront() {
        let start = Date(timeIntervalSinceReferenceDate: 10), end = Date(timeIntervalSinceReferenceDate: 20)
        let made = StudyListPredicate.make(start: start, end: end, modality: "CT", filter: NSPredicate(format: "name == 'a'"), test: nil)
        #expect(made.filtered)
        #expect(made.predicate.predicateFormat.hasPrefix("name == \"a\" AND "))
        #expect(made.predicate.evaluate(with: ["name": "a", "date": start, "modality": "CT\\PT"]))
        #expect(!made.predicate.evaluate(with: ["name": "a", "date": end, "modality": "OCT"]))
        #expect(!made.predicate.evaluate(with: ["name": "b", "date": end, "modality": "CT"]))
        #expect(!made.predicate.evaluate(with: ["name": "a", "date": start.addingTimeInterval(-1), "modality": "CT"]))
        let none = StudyListPredicate.make(start: nil, end: nil, modality: nil, filter: nil, test: nil)
        #expect(none.predicate.predicateFormat == "TRUEPREDICATE" && !none.filtered)
    }

    @Test func aReversedDayGetsItsOwnEnd() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        func date(_ month: Int, _ day: Int, _ hour: Int = 0) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)))
        }
        let start = try date(1, 31)
        let stored = NSPredicate(format: "modality == 'CT' AND date BETWEEN {%@, %@}", start as NSDate, try date(1, 1) as NSDate)
        let filter = StudyListPredicate.rightingReversedDays(stored, calendar: calendar)
        func keeps(_ date: Date) -> Bool { filter.evaluate(with: ["modality": "CT", "date": date]) }
        #expect(keeps(start))
        #expect(try keeps(date(1, 31, 23)))
        #expect(try !keeps(date(2, 1)))
        #expect(try !keeps(date(1, 30, 23)))
        // Any other filter is the same object.
        let day = NSPredicate(format: "date BETWEEN {%@, %@}", start as NSDate, try date(2, 1) as NSDate)
        #expect(StudyListPredicate.rightingReversedDays(day, calendar: calendar) === day)
        // The first day of the summer time started at 1 o'clock.
        let summer = calendar.startOfDay(for: try #require(calendar.date(from: DateComponents(year: 2018, month: 11, day: 4, hour: 12))))
        let next = try #require(calendar.date(from: DateComponents(year: 2018, month: 11, day: 5)))
        #expect(calendar.component(.hour, from: summer) == 1)
        #expect(StudyListPredicate.endOfDay(startingAt: summer, calendar: calendar) == next.addingTimeInterval(-0.001))
    }

    @Test func theCodeOfAModalityPredicate() {
        #expect(StudyListPredicate.modalityCode(of: StudyListPredicate.modality("CT")) == "CT")
        #expect(StudyListPredicate.modalityCode(of: StudyListPredicate.modality("CT", insensitive: true)) == "CT")
        for other in ["modality CONTAINS 'CT'", "modality == 'CT' OR modality == 'MR'", "modality == 'CT' OR modality BEGINSWITH 'MR\\\\'",
                      "name == 'CT' OR name BEGINSWITH 'CT\\\\' OR name ENDSWITH '\\\\CT' OR name CONTAINS '\\\\CT\\\\'"] {
            #expect(StudyListPredicate.modalityCode(of: NSPredicate(format: other)) == nil)
        }
    }

    @Test func aStoredStateIsComparedWhole() {
        let now = Date(timeIntervalSinceReferenceDate: 86400)
        for stored in ["stateText CONTAINS 1", "stateText CONTAINS \"1\"", "stateText == 1"] {
            for format in [stored, "(\(stored) OR modality == 'none') AND date >= $NSDATE_YEAR"] {
                // The filter of an album in the list and its count, and in the portal.
                for filter in [SmartAlbumDateVariables(now: now, timeZone: .gmt).predicate(ofFormat: format),
                               AlbumCatalog<Int>.predicate(forSmartAlbumFilter: format, now: now as NSDate, start: now as NSDate, timeZone: .gmt)] {
                    let kept = (0..<24).filter { filter.evaluate(with: ["stateText": $0, "modality": "CT", "date": now] as [String: Any]) }
                    #expect(kept == [1])
                }
            }
        }
        let other = NSPredicate(format: "modality CONTAINS 'CT' AND stateText != 1")
        #expect(StudyListPredicate.comparingWholeStates(other) === other)
    }

    @Test func fetchesOnlyComparisonsWithTheStoredValue() {
        let filter = NSPredicate(format: "patientID CONTAINS[cd] 'AB'")
        let search = StudyListPredicate.make(start: Date(), end: nil, modality: "CT", filter: filter, test: nil)
        #expect(StudyListPredicate.evaluation(of: search.predicate) == .store)
        let display = NSPredicate(format: "name CONTAINS[cd] 'A B' OR id == '7'")
        #expect(StudyListPredicate.evaluation(of: display) == .managedObjects)
        #expect(StudyListPredicate.evaluation(of: NSPredicate(format: "ANY series.name == 'T2'")) == .originalContext)
        #expect(StudyListPredicate.evaluation(of: NSPredicate { _, _ in true }) == .originalContext)
    }

    @Test @MainActor func modalityMatchesWholeCodesInAlbumsAndFederatedFetches() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let study = NSEntityDescription()
        study.name = "Study"
        study.managedObjectClassName = NSStringFromClass(ModalityStudy.self)
        let modality = NSAttributeDescription()
        modality.name = "modality"
        modality.attributeType = .stringAttributeType
        let name = NSAttributeDescription()
        name.name = "name"
        name.attributeType = .stringAttributeType
        name.isOptional = true
        study.properties = [modality, name]
        let model = NSManagedObjectModel()
        model.entities = [study]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: folder.appendingPathComponent("test.sqlite"))
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let codes = ["CT", "CT\\PT", "MR\\CT\\PT", "MR\\PT\\CT", "OCT", "IVOCT", "OPT\\OCT", "OPT", "PT", "US", "IVUS"]
        for value in codes {
            let entry = ModalityStudy(entity: study, insertInto: context)
            entry.modality = value
            entry.name = value
        }
        #expect(StudyListCount(predicate: StudyListPredicate.modality("CT"), context: context) == nil)
        try context.save()
        let names = try #require(StudyListCount(predicate: NSPredicate(format: "name BEGINSWITH 'CT'"), context: context))
        let matchingNames = try await names.count()
        #expect(matchingNames == 2)
        for selection in ["CT", "PT", "US"] {
            let expected = codes.filter { $0.components(separatedBy: "\\").contains(selection) }
            let predicate = StudyListPredicate.modality(selection)
            #expect(codes.filter { predicate.evaluate(with: ["modality": $0]) } == expected)
            let request = NSFetchRequest<ModalityStudy>(entityName: "Study")
            request.predicate = predicate
            let found = try context.fetch(request).map(\.modality)
            #expect(found.sorted() == expected.sorted())
            let count = try #require(StudyListCount(predicate: predicate, context: context))
            let total = try await count.count()
            #expect(total == expected.count)
        }
    }

    @Test func listMergeAddsReplacesAndRetrieves() {
        let merge = DistantStudyMerge.list(localUIDs: ["1", "2"], distantUIDs: ["3", "2", nil], preferMoreImages: true,
                                           autoretrieve: false, retrievePartial: false, inRetrieveQueue: { _ in false },
                                           localRawFiles: { _ in 1 }, distantRawFiles: { _ in 5 }, distantFiles: { _ in 5 })
        #expect(merge.added == [0, 2])
        #expect(merge.replaced == [DistantStudyMerge.Replacement(row: 1, distant: 1)])
        #expect(merge.retrieved.isEmpty)
    }

    @Test func historyMergeKeepsTheStudyBeingRetrieved() {
        let merge = DistantStudyMerge.history(localUIDs: ["1"], distantUIDs: ["1", "2", "2"], preferMoreImages: true,
                                              retrievePartial: true, inRetrieveQueue: { $0 == 0 },
                                              localRawFiles: { _ in 0 }, distantRawFiles: { _ in 3 }, distantFiles: { _ in 3 })
        #expect(merge.members == [.local(0), .distant(1)])
        #expect(merge.retrieved.isEmpty)
    }

    @Test func groupingInsertsOtherStudiesWithinTheLimit() {
        let rows = StudyListOrder.groupedByPatient(uids: ["a", "b"], limit: 1) { index in
            index == 0 ? ["c", "d"] : ["a"]
        }
        #expect(rows == [.study(0), .related(of: 0, 0), .study(1)])
    }

    @Test func sortDescriptorsDefaultToNameThenDate() {
        let defaults = StudyListOrder.descriptors(nil)
        #expect(defaults.map(\.key) == ["name", "date"])
        let byDate = NSSortDescriptor(key: "date", ascending: true)
        #expect(StudyListOrder.descriptors([byDate]) == [byDate])
    }

    private final class Study: NSObject {
        var displayed: String?
        var series: NSNumber?
        var reads = 0
        @objc var noSeries: NSNumber? {
            reads += 1
            return series
        }
        @objc var name: String? {
            reads += 1
            return displayed
        }
        @objc let date: Date?

        init(_ name: String?, _ seconds: Int?) {
            displayed = name
            date = seconds.map { Date(timeIntervalSinceReferenceDate: Double($0)) }
        }
    }

    @Test func studyNameIsReadOncePerRefreshWithTheSameOrderAndStableTies() throws {
        let rows = [Study("Zulu", 1), Study(nil, 2), Study("Água", 2), Study("água", 3),
                    Study("Água", 2), Study("海", nil), Study(nil, nil), Study("A\u{301}gua", 2)]
        let descending = NSSortDescriptor(key: "name", ascending: false, selector: #selector(NSString.localizedStandardCompare(_:)))
        let orders = [StudyListOrder.descriptors(nil), StudyListOrder.descriptors([descending])]
        for order in orders {
            let expected = rows.sorted { left, right in
                for descriptor in order {
                    let result = descriptor.compare(left, to: right)
                    if result != .orderedSame { return result == .orderedAscending }
                }
                return false
            }
            for row in rows { row.reads = 0 }
            let sorted = try #require(StudyListOrder.sorted(rows, by: order) as? [Study])
            #expect(sorted.map(ObjectIdentifier.init) == expected.map(ObjectIdentifier.init))
            #expect(rows.allSatisfy { $0.reads == 1 })
            rows[0].displayed = "A"
        }
    }

    /// A descriptor of its own, which reads the rows as it likes.
    private final class LastFirst: NSSortDescriptor, @unchecked Sendable {
        override func compare(_ object1: Any, to object2: Any) -> ComparisonResult {
            guard let first = object1 as? Study, let second = object2 as? Study else { return .orderedSame }
            return (second.series?.intValue ?? 0) < (first.series?.intValue ?? 0) ? .orderedAscending : .orderedSame
        }
    }

    @Test func theNumberOfSeriesIsReadOncePerRowInTheSameOrder() throws {
        // Counts that repeat, some missing, and dates that repeat.
        let rows = (0..<500).map { index -> Study in
            let study = Study(nil, index % 7 == 0 ? nil : index % 5)
            study.series = index % 11 == 0 ? nil : NSNumber(value: (index * 37) % 13)
            return study
        }
        for ascending in [true, false] {
            let bySeries = NSSortDescriptor(key: "noSeries", ascending: ascending), byDate = NSSortDescriptor(key: "date", ascending: false)
            for order in [[bySeries], [bySeries, byDate], [byDate, bySeries]] {
                // The descriptors asked at each comparison, the order of equal rows kept.
                let expected = rows.enumerated().sorted { left, right in
                    for descriptor in order {
                        let result = descriptor.compare(left.element, to: right.element)
                        if result != .orderedSame { return result == .orderedAscending }
                    }
                    return left.offset < right.offset
                }.map(\.element)
                #expect(rows.contains { $0.reads > 1 })
                for row in rows { row.reads = 0 }
                let sorted = try #require(StudyListOrder.sorted(rows, by: order) as? [Study])
                #expect(sorted.map(ObjectIdentifier.init) == expected.map(ObjectIdentifier.init))
                #expect(rows.allSatisfy { $0.reads == 1 })
            }
        }
        // A subclass compares the rows, not the values read.
        let own = try #require(StudyListOrder.sorted(rows, by: [LastFirst(key: "noSeries", ascending: true)]) as? [Study])
        #expect(own.first?.series == 12 && own.last?.series?.intValue ?? 0 == 0)
        // Nothing to sort, or to sort by: the rows as they are.
        #expect(StudyListOrder.sorted(rows, by: []).count == rows.count)
        #expect(StudyListOrder.sorted([], by: [LastFirst(key: nil, ascending: true)]).isEmpty)
    }

    @Test @MainActor func theSeriesAreReadAtOnceForTheOrderByTheirNumber() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let study = NSEntityDescription(), series = NSEntityDescription()
        (study.name, series.name) = ("Study", "Series")
        study.managedObjectClassName = NSStringFromClass(SeriesStudy.self)
        let down = NSRelationshipDescription(), up = NSRelationshipDescription()
        (down.name, down.destinationEntity, down.maxCount, down.isOptional) = ("series", series, 0, true)
        (up.name, up.destinationEntity, up.maxCount, up.isOptional) = ("study", study, 1, true)
        (down.inverseRelationship, up.inverseRelationship) = (up, down)
        study.properties = [down]
        series.properties = [up]
        let model = NSManagedObjectModel()
        model.entities = [study, series]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: folder.appendingPathComponent("studies.sql"))
        defer { for store in coordinator.persistentStores { try? coordinator.remove(store) } }
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        for count in 1...5 {
            let made = SeriesStudy(entity: study, insertInto: context)
            made.series = Set((0..<count).map { _ in NSManagedObject(entity: series, insertInto: context) })
        }
        try context.save()
        context.reset()

        let rows = try context.fetch(NSFetchRequest<SeriesStudy>(entityName: "Study"))
        func unread() -> Int { rows.filter { $0.hasFault(forRelationshipNamed: "series") }.count }
        StudyListOrder.readSeries(of: rows, sortedBy: [NSSortDescriptor(key: "date", ascending: true)], in: context)
        #expect(unread() == 5)
        StudyListOrder.readSeries(of: rows + [Study("of a node", 1)], sortedBy: [NSSortDescriptor(key: "noSeries", ascending: true)], in: context)
        #expect(unread() == 0)
        #expect(rows.map(\.series.count).sorted() == [1, 2, 3, 4, 5])
    }

    @Test func studyImagesWalk() {
        var walk = SelectionImages.Walk(preferred: SelectionImages.firstForFirst)
        #expect(walk.next(hasThumbnail: { true }) == SelectionImages.firstForFirst)
        #expect(walk.next(hasThumbnail: { true }) == SelectionImages.firstForFirst)
        #expect(walk.next(hasThumbnail: { true }) == SelectionImages.any)
        #expect(walk.next(hasThumbnail: { false }) == SelectionImages.middle)
        #expect(SelectionImages.middleIndex(count: 6) == 2 && SelectionImages.middleIndex(count: 1) == 0)
        #expect(SelectionImages.middleIndex(count: 0) == nil)
    }

    @Test func comparativeServersMatchTheDescriptionAndAddressInSelectionOrder() {
        let matching = DistantSearch.comparativeServers(
            chosen: [["server": ["Description": "Second", "Address": "B"]],
                     ["server": ["Description": "First", "Address": "A"]]],
            candidates: [["Description": "First", "Address": "A"],
                         ["Description": "First", "Address": "B"],
                         ["Description": "Second", "Address": "B"]])
        #expect(matching.servers == [2, 0])
        #expect(!matching.incomplete)
        let incomplete = DistantSearch.comparativeServers(chosen: [["server": ["Address": "A"]]], candidates: [])
        #expect(incomplete.servers.isEmpty && incomplete.incomplete)
    }

    @Test func searchFiltersAndSecondNameQuery() {
        let search = DistantSearch.searchFilters("smith, john", type: 0, modality: "MR")
        #expect(search.filters["PatientsName"] as? String == "smith john*")
        #expect(search.filters["modality"] as? [String] == ["MR"])
        #expect(DistantSearch.alternatePatientName(search.name, type: 0) == "smith^john*")
        #expect(DistantSearch.alternatePatientName("smith", type: 0) == nil)
        #expect(DistantSearch.intervalFilters(from: nil, to: Date(), modality: nil) == nil)
    }

    @Test func processLocks() {
        #expect(ProcessLocks.pid(forFileName: "lock_process-42") == 42)
        #expect(ProcessLocks.pid(forFileName: "other") == nil)
        #expect(ProcessLocks.isStale(sinceNow: -3700) && !ProcessLocks.isStale(sinceNow: -3500))
    }
}
