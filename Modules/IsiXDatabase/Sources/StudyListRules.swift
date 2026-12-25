/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import CoreData
import Foundation

// The rules of the browser's study list that need neither AppKit nor the
// app's classes: the predicate of the list, which distant studies of the PACS
// On-Demand nodes join it and which local studies they replace, the order of
// the list and of a patient's other studies, the files a selection gives, the
// filters sent to the nodes and the nodes asked. The app reads the database,
// the defaults and the views, and gives these rules plain values.
//
// Strings are compared as NSString compares them, code unit by code unit, as
// -isEqualToString:, -containsObject: and NSSet did.

/// NSString's -isEqualToString:, with nil never equal.
@inline(__always)
private func same(_ a: String?, _ b: String?) -> Bool {
    guard let a, let b else { return false }
    return (a as NSString).isEqual(to: b)
}

/// -[NSArray containsObject:] of a string: nil is never found.
private func contains(_ values: [String?], _ value: String?) -> Bool {
    guard let value else { return false }
    return values.contains { same($0, value) }
}

/// -[NSArray indexOfObject:] of a string.
private func firstIndex(_ values: [String?], _ value: String?) -> Int? {
    guard let value else { return nil }
    return values.firstIndex { same($0, value) }
}

// MARK: - The result in the entire database

/// The "results in entire DB" button under a filtered album.
public enum EntireDatabaseResult {
    /// The count the button shows, or nil when it is hidden: shown when the
    /// nodes or the whole local database found more studies than the list
    /// shows. The counts are compared as the int and the NSUInteger were.
    public static func shownCount(distant: Int32, local: Int32, displayed: Int) -> Int32? {
        let list = UInt(bitPattern: displayed)
        if UInt(bitPattern: Int(distant)) > list || UInt(bitPattern: Int(local)) > list {
            return distant > local ? distant : local
        }
        return nil
    }
}

// MARK: - The predicate of the list

/// The predicate the studies of the list are filtered with.
public enum StudyListPredicate {
    /// A comparison against a stored attribute may use SQL. A display name
    /// can differ from its persisted value (spacing, delimiters, case), so
    /// compare it on the managed object. Leave custom predicates on the queue
    /// which supplied them.
    public enum Evaluation: Comparable, Sendable {
        case store, managedObjects, originalContext
    }

    public static func evaluation(of predicate: NSPredicate) -> Evaluation {
        if let compound = predicate as? NSCompoundPredicate,
           let parts = compound.subpredicates as? [NSPredicate],
           compound.compoundPredicateType == .and || compound.compoundPredicateType == .or {
            return parts.map(evaluation).max() ?? .originalContext
        }
        guard let comparison = predicate as? NSComparisonPredicate,
              comparison.comparisonPredicateModifier == .direct,
              comparison.leftExpression.expressionType == .keyPath,
              comparison.rightExpression.expressionType == .constantValue else { return .originalContext }
        let key = comparison.leftExpression.keyPath
        let value = comparison.rightExpression.constantValue
        let operation = comparison.predicateOperatorType
        if key == "date", value is Date, operation == .greaterThanOrEqualTo || operation == .lessThanOrEqualTo {
            return .store
        }
        guard let text = value as? String, !text.isEmpty,
              [.equalTo, .contains, .beginsWith, .endsWith].contains(operation),
              comparison.options.isSubset(of: [.caseInsensitive, .diacriticInsensitive]) else { return .originalContext }
        switch key {
        case "patientID", "id", "comment", "comment2", "comment3", "comment4", "modality", "accessionNumber",
             "studyInstanceUID", "note":
            return .store
        case "name", "studyName", "performingPhysician", "referringPhysician", "institutionName":
            return .managedObjects
        default:
            return .originalContext
        }
    }

    /// The studies of the time interval: from the start to the end, or from
    /// the start on. An interval with an end and no start starts at the
    /// reference date.
    public static func timeInterval(start: Date?, end: Date?) -> NSPredicate? {
        if start == nil && end == nil { return nil }
        if let start, let end {
            return NSPredicate(format: "date >= CAST(%lf, \"NSDate\") AND date <= CAST(%lf, \"NSDate\")",
                               start.timeIntervalSinceReferenceDate, end.timeIntervalSinceReferenceDate)
        }
        return NSPredicate(format: "date >= CAST(%lf, \"NSDate\")", start?.timeIntervalSinceReferenceDate ?? 0)
    }

    /// Match a whole code in the backslash-separated list. The same predicate
    /// runs on in-memory album rows and in a federated Core Data fetch.
    public static func modality(_ modality: String, insensitive: Bool = false) -> NSPredicate {
        let options = insensitive ? "[cd]" : ""
        return NSPredicate(format: "modality ==\(options) %@ OR modality BEGINSWITH\(options) %@ OR " +
                            "modality ENDSWITH\(options) %@ OR modality CONTAINS\(options) %@",
                           modality, modality + "\\", "\\" + modality, "\\" + modality + "\\")
    }

    /// `predicate` with each comparison `change` answers another for; the same
    /// object when it answers none.
    private static func rewritten(_ predicate: NSPredicate, _ change: (NSComparisonPredicate) -> NSPredicate) -> NSPredicate {
        if let compound = predicate as? NSCompoundPredicate, let parts = compound.subpredicates as? [NSPredicate] {
            let changed = parts.map { rewritten($0, change) }
            return zip(changed, parts).allSatisfy { $0 === $1 } ? predicate : NSCompoundPredicate(type: compound.compoundPredicateType, subpredicates: changed)
        }
        return (predicate as? NSComparisonPredicate).map(change) ?? predicate
    }

    /// The end of the day that starts at `start`, for a BETWEEN, which takes
    /// its end too: a millisecond before the next midnight, the date of a
    /// study of the next day that has no time. A day that starts at 1 o'clock,
    /// where the summer time comes at midnight, ends at midnight all the same.
    public static func endOfDay(startingAt start: Date, calendar: Calendar = .current) -> Date {
        (calendar.dateInterval(of: .day, for: start)?.end ?? start.addingTimeInterval(86400)).addingTimeInterval(-0.001)
    }

    /// An album's filter with the end of each day that ends before it starts
    /// put right. The smart album editor wrote the last day of a month as
    /// `date BETWEEN {the day, the first of the same month}`, which no study meets.
    public static func rightingReversedDays(_ predicate: NSPredicate, calendar: Calendar = .current) -> NSPredicate {
        rewritten(predicate) { comparison in
            guard comparison.predicateOperatorType == .between, comparison.rightExpression.expressionType == .aggregate,
                  let ends = comparison.rightExpression.collection as? [NSExpression], ends.count == 2,
                  ends.allSatisfy({ $0.expressionType == .constantValue }),
                  let start = ends[0].constantValue as? Date, let end = ends[1].constantValue as? Date, end < start else { return comparison }
            let day = NSExpression(forAggregate: [ends[0], NSExpression(forConstantValue: endOfDay(startingAt: start, calendar: calendar))])
            return NSComparisonPredicate(leftExpression: comparison.leftExpression, rightExpression: day,
                                         modifier: comparison.comparisonPredicateModifier, type: .between, options: comparison.options)
        }
    }

    /// The code a `modality(_:insensitive:)` predicate looks for; nil for any
    /// other predicate.
    public static func modalityCode(of predicate: NSPredicate) -> String? {
        guard let compound = predicate as? NSCompoundPredicate, compound.compoundPredicateType == .or,
              let first = compound.subpredicates.first as? NSComparisonPredicate, first.rightExpression.expressionType == .constantValue,
              let code = first.rightExpression.constantValue as? String else { return nil }
        let format = predicate.predicateFormat
        return [true, false].contains { modality(code, insensitive: $0).predicateFormat == format } ? code : nil
    }

    /// The studies with nothing written under `key`: no text, or an empty one.
    public static func blank(_ key: String) -> NSPredicate {
        NSPredicate(format: "%K == '' OR %K == nil", key, key)
    }

    /// The key a `blank(_:)` predicate looks at; nil for any other predicate.
    public static func blankKey(of predicate: NSPredicate) -> String? {
        guard let compound = predicate as? NSCompoundPredicate, compound.compoundPredicateType == .or,
              let first = compound.subpredicates.first as? NSComparisonPredicate, first.leftExpression.expressionType == .keyPath
        else { return nil }
        let key = first.leftExpression.keyPath
        return blank(key).predicateFormat == predicate.predicateFormat ? key : nil
    }

    /// The number of a study state in a filter, where the smart album editor
    /// also wrote the digits the user typed; nil when it is no number.
    public static func studyState(_ constant: Any?) -> Int? {
        if let number = constant as? NSNumber { return number.intValue }
        return (constant as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// An album's filter with `stateText CONTAINS n`, which the smart album
    /// editor wrote for a study state, as `stateText == n`. The state is a
    /// number: the store looked for n among its digits, so that state 1 also
    /// found 10 to 19, and a study in memory raised.
    public static func comparingWholeStates(_ predicate: NSPredicate) -> NSPredicate {
        rewritten(predicate) { comparison in
            guard comparison.predicateOperatorType == .contains,
                  comparison.leftExpression.expressionType == .keyPath, comparison.leftExpression.keyPath == "stateText",
                  comparison.rightExpression.expressionType == .constantValue,
                  let state = studyState(comparison.rightExpression.constantValue) else { return comparison }
            return NSPredicate(format: "stateText == %ld", state)
        }
    }

    /// `predicate` and `previous`, or `predicate` alone.
    public static func adding(_ predicate: NSPredicate, to previous: NSPredicate?) -> NSPredicate {
        return NSCompoundPredicate(andPredicateWithSubpredicates: previous.map { [predicate, $0] } ?? [predicate])
    }

    /// The predicate of the list and whether it filters: the time interval,
    /// then the modality (when one is chosen), then the search field's
    /// predicate; a test predicate replaces them all, and without any the
    /// list has every study.
    public static func make(start: Date?, end: Date?, modality: String?, filter: NSPredicate?,
                            test: NSPredicate?) -> (predicate: NSPredicate, filtered: Bool) {
        var predicate: NSPredicate?
        var filtered = false
        if let interval = timeInterval(start: start, end: end) {
            predicate = adding(interval, to: predicate)
            filtered = true
        }
        if let modality {
            predicate = adding(self.modality(modality), to: predicate)
            filtered = true
        }
        if let filter {
            predicate = adding(filter, to: predicate)
            filtered = true
        }
        if let test { predicate = test }
        return (predicate ?? NSPredicate(value: true), filtered)
    }
}

/// An immutable request evaluated only on its own private Core Data queue.
/// Only predicates built from known keys, simple operators and literals can
/// leave the browser's context. The reader never passes a managed object back.
public final class StudyListCount: @unchecked Sendable {
    private let reader = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    private let predicate: NSPredicate
    private let useStore: Bool

    public init?(predicate: NSPredicate, context: NSManagedObjectContext) {
        let evaluation = StudyListPredicate.evaluation(of: predicate)
        guard evaluation != .originalContext, !context.hasChanges,
              let coordinator = context.persistentStoreCoordinator else { return nil }
        reader.persistentStoreCoordinator = coordinator
        self.predicate = predicate
        useStore = evaluation == .store
    }

    public func count() async throws -> Int {
        try await reader.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Study")
            if self.useStore {
                request.predicate = self.predicate
                let result = try self.reader.count(for: request)
                if result != NSNotFound { return result }
                request.predicate = nil
            }
            request.fetchBatchSize = 256
            return try self.reader.fetch(request).reduce(into: 0) { count, study in
                if self.predicate.evaluate(with: study) { count += 1 }
            }
        }
    }
}

// MARK: - Distant studies in the list

/// Whether the distant studies last found join the list.
public enum DistantStudiesInList {
    /// They do for the smart album they were found for, or, with no smart
    /// album, for the time interval or the search they were found for.
    public static func apply(hasDistantStudies: Bool, smartAlbum: String?, distantAlbum: String?,
                             start: Date?, end: Date?, distantStart: Date?, distantEnd: Date?, hasFilter: Bool,
                             searchType: Int32, distantSearchType: Int32,
                             searchString: String?, distantSearchString: String?) -> Bool {
        if hasDistantStudies && smartAlbum != nil && same(distantAlbum, smartAlbum) {
            return true
        }
        guard start != nil || end != nil || hasFilter else { return false }
        var apply = false
        if start != nil || end != nil {
            let sameStart = distantStart != nil && start != nil && distantStart == start
            if sameStart && (end == nil || (distantEnd != nil && distantEnd == end)) {
                apply = true
            }
        }
        if distantSearchType == searchType && same(distantSearchString, searchString) {
            apply = true
        }
        return apply
    }
}

/// How the distant studies of the PACS On-Demand nodes join local studies.
/// The studies are given by their UIDs; their numbers of images are asked
/// only when compared, as [[study rawNoFiles] intValue] and
/// [[study noFiles] intValue] were.
public enum DistantStudyMerge {
    /// The list's merge: which distant studies are added at its end, which
    /// replace a local study, and which are retrieved.
    public struct ListMerge: Equatable, Sendable {
        /// Distant studies added at the end of the list, in order.
        public var added: [Int] = []
        /// The rows replaced, in order.
        public var replaced: [Replacement] = []
        /// Distant studies to retrieve, in order.
        public var retrieved: [Int] = []
    }

    public struct Replacement: Equatable, Sendable {
        public var row: Int
        public var distant: Int
    }

    /// The merge of the list. A distant study the list does not have is
    /// added (and retrieved for an album that retrieves automatically). With
    /// `preferMoreImages`, a distant study with more images than the local
    /// one of the same UID, which is not being retrieved already, is
    /// retrieved when the album or the defaults retrieve automatically, and
    /// otherwise takes its row. The UIDs of the list are those before the
    /// merge; a row already replaced compares with the distant study in it.
    public static func list(localUIDs: [String?], distantUIDs: [String?], preferMoreImages: Bool,
                            autoretrieve: Bool, retrievePartial: Bool,
                            inRetrieveQueue: (Int) -> Bool, localRawFiles: (Int) -> Int32,
                            distantRawFiles: (Int) -> Int32, distantFiles: (Int) -> Int32) -> ListMerge {
        var merge = ListMerge()
        var replacedBy: [Int: Int] = [:]
        for (d, uid) in distantUIDs.enumerated() {
            if !contains(localUIDs, uid) {
                merge.added.append(d)
                if autoretrieve { merge.retrieved.append(d) }
            } else if preferMoreImages {
                if !inRetrieveQueue(d), let row = firstIndex(localUIDs, uid) {
                    let raw = replacedBy[row].map(distantRawFiles) ?? localRawFiles(row)
                    if raw < distantFiles(d) {
                        if autoretrieve || retrievePartial {
                            merge.retrieved.append(d)
                        } else {
                            merge.replaced.append(Replacement(row: row, distant: d))
                            replacedBy[row] = d
                        }
                    }
                }
            }
        }
        return merge
    }

    /// A member of a patient's history: a local study or a distant one.
    public enum Member: Equatable, Sendable {
        case local(Int)
        case distant(Int)
    }

    /// The merge of a patient's history: a distant study the history does
    /// not have yet is added to it at once; with `preferMoreImages`, one with
    /// more images than the study of the same UID, which is not being
    /// retrieved already, takes its place, and is retrieved when the defaults
    /// retrieve partial studies.
    public static func history(localUIDs: [String?], distantUIDs: [String?], preferMoreImages: Bool,
                               retrievePartial: Bool, inRetrieveQueue: (Int) -> Bool,
                               localRawFiles: (Int) -> Int32, distantRawFiles: (Int) -> Int32,
                               distantFiles: (Int) -> Int32) -> (members: [Member], retrieved: [Int]) {
        var members = localUIDs.indices.map { Member.local($0) }
        var uids = localUIDs
        var retrieved: [Int] = []
        for (d, uid) in distantUIDs.enumerated() {
            if !contains(uids, uid) {
                members.append(.distant(d))
                uids.append(uid)
            } else if preferMoreImages {
                if !inRetrieveQueue(d), let row = firstIndex(uids, uid) {
                    let raw: Int32
                    switch members[row] {
                    case .local(let i): raw = localRawFiles(i)
                    case .distant(let j): raw = distantRawFiles(j)
                    }
                    if raw < distantFiles(d) {
                        members[row] = .distant(d)
                        uids[row] = uid
                        if retrievePartial { retrieved.append(d) }
                    }
                }
            }
        }
        return (members, retrieved)
    }

    /// The studies of other databases a search adds to the list: those whose
    /// identity is neither in the list nor added before.
    public static func federated(localKeys: [String?], federatedKeys: [String?]) -> [Int] {
        let seen = NSMutableSet()
        for key in localKeys {
            if let key { seen.add(key as NSString) }
        }
        var added: [Int] = []
        for (index, key) in federatedKeys.enumerated() {
            if let key, !seen.contains(key as NSString) {
                added.append(index)
                seen.add(key as NSString)
            }
        }
        return added
    }

    /// The studies a second patient-name query adds: those whose UID the
    /// first query did not find.
    public static func missing(from found: [String?], in more: [String?]) -> [Int] {
        return more.indices.filter { !contains(found, more[$0]) }
    }
}

// MARK: - The order of the list

/// The order of the list.
public enum StudyListOrder {
    /// The outline's sort descriptors: by name then the latest date first
    /// without any, the name's then the latest date first when the name
    /// comes first, the outline's otherwise.
    public static func descriptors(_ current: [NSSortDescriptor]?) -> [NSSortDescriptor] {
        let byDate = NSSortDescriptor(key: "date", ascending: false)
        guard let current, let first = current.first else {
            let byName = NSSortDescriptor(key: "name", ascending: true, selector: #selector(NSString.caseInsensitiveCompare(_:)))
            return [byName, byDate]
        }
        if same(first.key, "name") {
            return [first, byDate]
        }
        return current
    }

    /// The value a descriptor compares a row by: what it reads of this row is
    /// the value read of the other.
    private final class SortKey: NSObject {
        private let stored: Any?

        init(_ row: NSObject, _ path: String) {
            stored = row.value(forKeyPath: path)
        }

        override func value(forKey key: String) -> Any? { stored }
        override func value(forKeyPath keyPath: String) -> Any? { stored }
    }

    /// The rows sorted by `descriptors`, the first that tells two rows apart
    /// deciding, the order of equal rows kept.
    ///
    /// A descriptor reads the values of both rows at each comparison, dozens of
    /// times for each row, and some are not stored: the name shown is formatted
    /// after the preferences, the number of series is counted. Each value is
    /// read once per row here, and only if a comparison needs it. The descriptor
    /// stays in charge of collation and of missing values. One of a subclass,
    /// and one without a key, compare the rows themselves.
    public static func sorted(_ rows: [Any], by descriptors: [NSSortDescriptor]) -> [Any] {
        guard rows.count > 1, !descriptors.isEmpty else { return rows }
        let paths = descriptors.map { type(of: $0) == NSSortDescriptor.self ? $0.key : nil }
        var keys = [[SortKey?]](repeating: Array(repeating: nil, count: rows.count), count: descriptors.count)
        func compared(_ row: Int, by descriptor: Int) -> Any {
            if let key = keys[descriptor][row] { return key }
            guard let path = paths[descriptor], let object = rows[row] as? NSObject else { return rows[row] }
            let key = SortKey(object, path)
            keys[descriptor][row] = key
            return key
        }
        return rows.indices.sorted { a, b in
            for (index, descriptor) in descriptors.enumerated() {
                switch descriptor.compare(compared(a, by: index), to: compared(b, by: index)) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: continue
                }
            }
            return a < b
        }.map { rows[$0] }
    }

    /// Before a sort by the number of series: reads from the store, at once,
    /// the series of the studies whose series were not read yet. The count of
    /// each would read them study by study. A fetch that fails leaves them so.
    public static func readSeries(of rows: [Any], sortedBy descriptors: [NSSortDescriptor], in context: NSManagedObjectContext) {
        guard descriptors.first?.key == "noSeries" else { return }
        let unread = rows.compactMap { $0 as? NSManagedObject }.filter {
            $0.managedObjectContext === context && $0.entity.name == "Study" && $0.hasFault(forRelationshipNamed: "series")
        }
        guard unread.count > 1 else { return }
        let request = NSFetchRequest<NSManagedObject>(entityName: "Study")
        request.predicate = NSPredicate(format: "SELF IN %@", unread)
        request.relationshipKeyPathsForPrefetching = ["series"]
        _ = try? context.fetch(request)
    }

    /// A row of a list grouped by patient.
    public enum Row: Equatable, Sendable {
        /// A study of the list.
        case study(Int)
        /// The `related` study of the patient of the list's study `of`.
        case related(of: Int, Int)
    }

    /// The list with each study followed by the other studies of its patient
    /// it does not have yet, the latest first, at most `limit` per study (no
    /// limit at 0 or less). `related` gives the UIDs of a study's other
    /// studies, already sorted, or nil when asking for them failed. A
    /// related study without a UID still takes its place, and ends the
    /// study's turn, as the exception it raised did.
    public static func groupedByPatient(uids: [String?], limit: Int,
                                        related: (Int) -> [String?]?) -> [Row] {
        var rows = uids.indices.map { Row.study($0) }
        var rowUIDs = uids
        var studyIndex = 0
        for study in uids.indices {
            if let others = related(study) {
                var listed = rowUIDs
                var expanded = 0
                for (r, uid) in others.enumerated() {
                    if limit > 0 && expanded >= limit { break }
                    if !contains(listed, uid) {
                        studyIndex += 1
                        expanded += 1
                        rows.insert(.related(of: study, r), at: studyIndex)
                        rowUIDs.insert(uid, at: studyIndex)
                        guard uid != nil else { break }
                        listed.insert(uid, at: studyIndex)
                    }
                }
            }
            studyIndex += 1
        }
        return rows
    }
}

// MARK: - A patient's other studies under an album

/// The beginnings a patient UID is looked for under, ignoring case and
/// diacritics: those of the patient UIDs of a list.
private struct PatientUIDBeginnings {
    /// Folded and in order. None begins with another: what begins with the
    /// longer one begins with the shorter one. The beginning of a UID is then
    /// the last one that does not follow it, if any.
    private var beginnings: [String] = []

    init(_ patientUIDs: [String?]) {
        for uid in Set(patientUIDs.compactMap { $0 }).map(Self.folded).sorted() where !uid.isEmpty {
            if let last = beginnings.last, uid.hasPrefix(last) { continue }
            beginnings.append(uid)
        }
    }

    var isEmpty: Bool { beginnings.isEmpty }

    static func folded(_ uid: String) -> String {
        var folded = uid.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        folded.makeContiguousUTF8()
        return folded
    }

    /// The beginning `uid` has; nil for none, and for no UID.
    func beginning(of uid: String?) -> String? {
        guard let uid else { return nil }
        let folded = Self.folded(uid)
        var low = 0, high = beginnings.count
        while low < high {
            let middle = (low + high) / 2
            if beginnings[middle] <= folded { low = middle + 1 } else { high = middle }
        }
        guard low > 0, folded.hasPrefix(beginnings[low - 1]) else { return nil }
        return beginnings[low - 1]
    }
}

/// The other studies of the patients an album or a search lists, shown with
/// the studies it found.
public enum SamePatientStudies {
    /// Every study of the patients of the list: those whose patient UID begins
    /// with one of `patientUIDs`, ignoring case and diacritics. A row without a
    /// patient UID asks for nothing, and nothing is fetched when no row has one.
    ///
    /// The store compares each study with each beginning when the fetch asks
    /// for them, an index being no help to a comparison without case, and took
    /// seconds in a large database. The patient UIDs are read once instead, and
    /// compared here. Those of the changes `context` has not saved are the ones
    /// it has now. Called on the queue of `context`.
    public static func studies(ofPatients patientUIDs: [String?], in context: NSManagedObjectContext) throws -> [NSManagedObject] {
        let patients = PatientUIDBeginnings(patientUIDs)
        guard !patients.isEmpty else { return [] }

        let identifier = NSExpressionDescription()
        identifier.name = "identifier"
        identifier.expression = .expressionForEvaluatedObject()
        identifier.expressionResultType = .objectIDAttributeType
        let reading = NSFetchRequest<NSDictionary>(entityName: "Study")
        reading.resultType = .dictionaryResultType
        reading.includesPendingChanges = false
        reading.propertiesToFetch = [identifier, "patientUID"]
        reading.predicate = NSPredicate(format: "patientUID != nil")

        let unsaved = context.insertedObjects.union(context.updatedObjects).filter { $0.entity.name == "Study" }
        let unsavedIDs = Set(unsaved.map(\.objectID))
        var found: [NSManagedObjectID] = try context.fetch(reading).compactMap { row in
            guard let study = row["identifier"] as? NSManagedObjectID, let uid = row["patientUID"] as? String,
                  patients.beginning(of: uid) != nil, !unsavedIDs.contains(study) else { return nil }
            return study
        }
        found += unsaved.filter { patients.beginning(of: $0.value(forKey: "patientUID") as? String) != nil }.map(\.objectID)
        guard !found.isEmpty else { return [] }

        let request = NSFetchRequest<NSManagedObject>(entityName: "Study")
        request.predicate = NSPredicate(format: "SELF IN %@", found)
        return try context.fetch(request)
    }

    /// What a row of the list grouped by patient asks its patient's other
    /// studies by: its patient UID, as in the list that is not grouped, two
    /// services giving two patients the same ID. Nil, and nothing asked, for a
    /// row without a patient ID, missing or blank: its UID says too little to
    /// tell its patient from another.
    public static func groupedPatientUID(_ patientUID: String?, patientID: String?) -> String? {
        guard let patientID, patientID.contains(where: { !$0.isWhitespace }) else { return nil }
        return patientUID
    }

    /// For each patient UID of the list, the studies among those `found` by
    /// `studies(ofPatients:in:)` for the list, given by their own patient UIDs,
    /// that are of that patient: in the order found, none for a row that asks
    /// for nothing.
    public static func related(to patientUIDs: [String?], among found: [String?]) -> [[Int]] {
        let patients = PatientUIDBeginnings(patientUIDs)
        var byBeginning: [String: [(index: Int, uid: String)]] = [:]
        for (index, uid) in found.enumerated() {
            guard let uid, let beginning = patients.beginning(of: uid) else { continue }
            byBeginning[beginning, default: []].append((index, PatientUIDBeginnings.folded(uid)))
        }
        return patientUIDs.map { uid in
            guard let uid, let beginning = patients.beginning(of: uid) else { return [] }
            let folded = PatientUIDBeginnings.folded(uid)
            return (byBeginning[beginning] ?? []).filter { $0.uid.hasPrefix(folded) }.map(\.index)
        }
    }

    /// The rows shown, before they are sorted: the studies `fetched` for the
    /// patients, then, in their order, the `listed` rows the fetch does not
    /// answer: those without a patient UID, which it did not ask for, the
    /// `distant` ones, studies a node found that were merged into the list
    /// and that the database does not hold, and the `federated` ones, studies
    /// of another database a search added, which the fetch on the database
    /// shown never returns. A distant row stands for its study, as in the
    /// list grouped by patient: the fetched study of the same study UID is
    /// left out, the merge having shown the node's instead of it. A federated
    /// row stands for no other: the database a study comes from is part of
    /// what it is, so the fetched study of the same study UID is another row
    /// and stays beside it, as in the list the search made. A fetch that
    /// failed (nil) leaves the `listed` rows as they are: the album keeps its
    /// content.
    public static func rows<Row>(listed: [Row], fetched: [Row]?, patientUID: (Row) -> String?,
                                 distant: (Row) -> Bool, federated: (Row) -> Bool,
                                 studyUID: (Row) -> String?) -> [Row] {
        guard let fetched else { return listed }
        let kept = listed.filter { distant($0) || federated($0) || (patientUID($0) ?? "").isEmpty }
        // A row without a study UID, or with an empty one, stands for no other.
        let distantUIDs = Set(kept.filter(distant).compactMap(studyUID).filter { !$0.isEmpty })
        guard !distantUIDs.isEmpty else { return fetched + kept }
        return fetched.filter { row in studyUID(row).map { !distantUIDs.contains($0) } ?? true } + kept
    }
}

// MARK: - A refresh whose fetch failed

/// The second try of a refresh of the list whose fetch failed: the store may
/// refuse a fetch while another thread writes, and nothing else rebuilds the
/// list before the periodic refresh.
public struct FailedRefreshRetry: Sendable {
    /// The seconds between the refresh that failed and its second try.
    public static let delay: TimeInterval = 2

    private var tried = false
    /// Whether a second try was asked for and has not started yet: the list
    /// that was shown stays meanwhile, whatever other refresh fails.
    public private(set) var isAwaited = false

    public init() {}

    /// A refresh ended. Whether it is tried again: once after a refresh that
    /// failed, and not again until a refresh succeeds, so that a fetch that
    /// keeps failing is asked twice and not forever.
    public mutating func triesAgain(afterFailure failed: Bool) -> Bool {
        guard failed else {
            tried = false
            return false
        }
        if tried { return false }
        tried = true
        isAwaited = true
        return true
    }

    /// The second try starts: what it finds is shown, even nothing.
    public mutating func secondTryStarts() {
        isAwaited = false
    }
}

// MARK: - The images of a selection

/// Which image of each series a study's selection takes.
public enum SelectionImages {
    /// enum dbObjectSelection of BrowserController.h.
    public static let any: Int32 = 0, middle: Int32 = 1, firstForFirst: Int32 = 2

    /// The image taken from each series of a study, series after series:
    /// `preferred` for the first; with `firstForFirst`, the second also takes
    /// the first image and the others any. A series without a thumbnail
    /// takes its middle image, unless the middle is preferred already (its
    /// thumbnail is then not asked).
    public struct Walk: Sendable {
        private var preferred: Int32
        private var first = true

        public init(preferred: Int32) {
            self.preferred = preferred
        }

        public mutating func next(hasThumbnail: () -> Bool) -> Int32 {
            var which = preferred
            if preferred == SelectionImages.firstForFirst && !first { preferred = SelectionImages.any }
            first = false
            if preferred != SelectionImages.middle && !hasThumbnail() { which = SelectionImages.middle }
            return which
        }
    }

    /// The middle image of `count`, the one before the middle for an even
    /// count; nil without images.
    public static func middleIndex(count: Int) -> Int? {
        if count <= 0 { return nil }
        return count > 1 ? count / 2 - 1 : count / 2
    }

    /// The name and number of the series that keeps an empty study from
    /// being deleted.
    public static let noAutodeletionName = "OsiriX No Autodeletion", noAutodeletionID: Int32 = 5005

    public static func isNoAutodeletionSeries(name: String?, id: Int32) -> Bool {
        return same(name, noAutodeletionName) && id == noAutodeletionID
    }

    /// Whether a selected study loses its "No Autodeletion" series: once it
    /// has images. The study itself is never deleted for being selected.
    public static func losesNoAutodeletionSeries(imageCount: Int, hasNoAutodeletionSeries: Bool) -> Bool {
        return imageCount != 0 && hasNoAutodeletionSeries
    }
}

// MARK: - The PACS On-Demand nodes

/// The nodes asked for distant studies and what they are asked.
public enum DistantSearch {
    /// The search type of "Series Description", which a study query cannot ask.
    public static let seriesDescriptionType: Int32 = 11

    /// The nodes of `candidates` the comparative search uses, in the order of
    /// `chosen` (the "comparativeSearchDICOMNodes" default, each with a
    /// "server" holding its "Description" and "Address"); none when a chosen
    /// node lacks one of them.
    public static func comparativeServers(chosen: [NSDictionary], candidates: [NSDictionary]) -> (servers: [Int], incomplete: Bool) {
        var descriptions: [Any] = [], addresses: [Any] = []
        for node in chosen {
            let server = node.object(forKey: "server") as AnyObject?
            if let description = server?.value(forKey: "Description") { descriptions.append(description) }
            if let address = server?.value(forKey: "Address") { addresses.append(address) }
        }
        if descriptions.count != addresses.count { return ([], true) }
        var servers: [Int] = []
        for x in descriptions.indices {
            for (index, candidate) in candidates.enumerated() {
                if equalStrings(descriptions[x], candidate.object(forKey: "Description"))
                    && equalStrings(addresses[x], candidate.object(forKey: "Address")) {
                    servers.append(index)
                }
            }
        }
        return (servers, false)
    }

    private static func equalStrings(_ a: Any, _ b: Any?) -> Bool {
        guard let a = a as? NSString, let b = b as? NSString else { return false }
        return a.isEqual(to: b as String)
    }

    /// The name of a search type, to localize; nil for a type without one.
    public static func searchTypeName(_ type: Int32) -> String? {
        switch type {
        case 7, 0: return "Patient Name"
        case 1: return "Patient ID"
        case 2: return "Study ID"
        case 3: return "Comments"
        case 4: return "Study Description"
        case 11: return "Series Description"
        case 5: return "Modality"
        case 6: return "AccessionNumber"
        default: return nil
        }
    }

    /// The filters of a search of the search field: a patient name (the
    /// field's "All fields" asks the name too) without its commas and ending
    /// in a wildcard, comments and descriptions ending in one, the other
    /// fields as typed. The modality filter replaces a modality searched.
    /// Also the patient name as searched, which a second query asks with its
    /// last space made the component separator.
    public static func searchFilters(_ search: String, type: Int32, modality: String?) -> (filters: NSMutableDictionary, name: String) {
        let filters = NSMutableDictionary()
        var search = search as NSString
        switch type {
        case 7, 0:
            search = search.replacingOccurrences(of: ", ", with: " ") as NSString
            search = search.replacingOccurrences(of: ",", with: " ") as NSString
            filters["PatientsName"] = search.appending("*")
        case 1:
            filters["PatientID"] = search
        case 2:
            filters["StudyID"] = search
        case 3:
            filters["Comments"] = search.appending("*")
        case 4:
            filters["StudyDescription"] = search.appending("*")
        case 5:
            filters["modality"] = [search]
        case 6:
            filters["AccessionNumber"] = search
        default:
            break
        }
        if let modality { filters["modality"] = [modality] }
        return (filters, search as String)
    }

    /// The patient name of the second query: for a name search of several
    /// words, the last space becomes "^"; nil otherwise.
    public static func alternatePatientName(_ name: String, type: Int32) -> String? {
        guard type == 0 || type == 7, (name as NSString).components(separatedBy: " ").count > 1 else { return nil }
        let wildcard = (name as NSString).appending("*") as NSString
        let last = wildcard.range(of: " ", options: .backwards)
        return wildcard.replacingCharacters(in: last, with: "^")
    }

    /// The date codes of the Query window (QueryDateFilter of IsiXDICOMNetwork).
    public static let dateBetween: Int32 = 5, dateAfter: Int32 = 12

    /// The filters of a time interval: between both dates, or after the
    /// start. Nil without a start, which the filters cannot hold.
    public static func intervalFilters(from: Date?, to: Date?, modality: String?) -> NSMutableDictionary? {
        let filters = NSMutableDictionary()
        if from != nil && to != nil {
            filters["date"] = NSNumber(value: dateBetween)
        } else if from != nil {
            filters["date"] = NSNumber(value: dateAfter)
        }
        guard let from else { return nil }
        filters["fromDate"] = from
        if let to { filters["toDate"] = to }
        if let modality { filters["modality"] = [modality] }
        return filters
    }

    /// The filters of the "smartAlbumStudiesDICOMNodes" entry of a smart
    /// album: the first activated one with its name.
    public static func smartAlbumFilters(_ entries: [NSDictionary], album: String?) -> NSDictionary? {
        for entry in entries {
            let activated = (entry.value(forKey: "activated") as AnyObject?)?.boolValue ?? false
            if activated && same(album, entry.value(forKey: "name") as? String) {
                return entry
            }
        }
        return nil
    }

    /// Whether a smart album retrieves its distant studies automatically.
    public static func albumRetrievesAutomatically(_ entries: [NSDictionary], album: String?) -> Bool {
        var retrieves = false
        for entry in entries {
            if ((entry.value(forKey: "autoretrieve") as AnyObject?)?.boolValue ?? false) && same(album, entry.value(forKey: "name") as? String) {
                retrieves = true
            }
        }
        return retrieves
    }

    /// Whether the history shown is still the patient's: the same patient UID,
    /// ignoring case, diacritics and width.
    public static func samePatient(_ shown: String?, _ patientUID: String?) -> Bool {
        guard let shown, let patientUID else { return false }
        return (shown as NSString).compare(patientUID, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }
}

// MARK: - Locks of dead processes

/// The lock files the DICOM processes leave in their folder, named
/// "lock_process-" and the process number.
public enum ProcessLocks {
    public static let prefix = "lock_process-"

    /// The process of a lock file, or nil for another file (0 for a name
    /// without a number).
    public static func pid(forFileName name: String) -> Int32? {
        let name = name as NSString
        guard name.hasPrefix(prefix) else { return nil }
        return (name.replacingOccurrences(of: prefix, with: "") as NSString).intValue
    }

    /// The seconds from now of a lock's creation (negative for the past),
    /// counted as an int: -timeIntervalSinceNow assigned to an int.
    public static func seconds(sinceNow: TimeInterval) -> Int32 {
        if sinceNow.isNaN { return 0 }
        if sinceNow >= Double(Int32.max) { return Int32.max }
        if sinceNow <= Double(Int32.min) { return Int32.min }
        return Int32(sinceNow)
    }

    /// Whether a lock created `sinceNow` seconds ago is older than an hour.
    public static func isStale(sinceNow: TimeInterval) -> Bool {
        return seconds(sinceNow: sinceNow) < -60 * 60 * 1
    }
}
