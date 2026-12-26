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

import Foundation

// The rules of the rows of the browser's study list that need neither AppKit
// nor the app's classes: what a column shows for a study, a series or a study
// of a DICOM node, how a row is drawn (font, same-patient background, recency
// icon, report icon, grey "unknown"), what an edit writes, which columns the
// header menu shows, a patient's history when the selection or the database
// changes, merging and deleting. The app reads the rows, the defaults and the
// views, and gives these rules plain values or closures that read them, in the
// order the former Objective-C read them.
//
// Values follow Objective-C's messages: -intValue of anything else than a
// number or a string is 0, a message to nil answers 0, NO or nil, and strings
// compare code unit by code unit, as -isEqualToString: did.

private func same(_ a: String?, _ b: String?) -> Bool {
    guard let a, let b else { return false }
    return (a as NSString).isEqual(to: b)
}

private func sameText(_ a: Any?, _ b: String) -> Bool {
    guard let a = a as? NSString else { return false }
    return a.isEqual(to: b)
}

/// The Objective-C reading of the values the rows answer.
public enum RowValues {
    /// [value intValue]: 0 for nil and for what is neither a number nor a string.
    public static func int(_ value: Any?) -> Int32 {
        if let number = value as? NSNumber { return number.int32Value }
        if let string = value as? NSString { return string.intValue }
        return 0
    }

    /// An int given where a BOOL is expected: a bool on arm64, a signed char
    /// that keeps the low byte on x86_64.
    public static func bool(fromInt value: Int32) -> Bool {
        #if arch(x86_64)
        return Int8(truncatingIfNeeded: value) != 0
        #else
        return value != 0
        #endif
    }

    /// No value, or an empty string.
    public static func isBlank(_ value: Any?) -> Bool {
        guard let value else { return true }
        if let string = value as? NSString { return string.length == 0 }
        return false
    }

    /// [collection count], 0 for nil.
    public static func count(_ collection: Any?) -> Int {
        switch collection {
        case let set as NSSet: return set.count
        case let array as NSArray: return array.count
        case let ordered as NSOrderedSet: return ordered.count
        case let dictionary as NSDictionary: return dictionary.count
        default: return 0
        }
    }

    /// [receiver timeIntervalSinceDate: other]: 0 when the receiver is nil, NaN
    /// when the other date is.
    public static func interval(_ receiver: Double?, since other: Double?) -> Double {
        guard let receiver else { return 0 }
        guard let other else { return .nan }
        return receiver - other
    }
}

// MARK: - The value of a cell

/// What a row of the study list answers, read when a rule needs it. The app
/// answers it from the row's object without building anything per cell.
public protocol StudyListRowSource {
    /// [item valueForKey:].
    func rowValue(_ key: String) -> Any?
    /// [item isDistant].
    func rowIsDistant() -> Bool
    /// [item isKindOfClass: [DicomStudy class]].
    func rowIsStudyObject() -> Bool
    /// The date the report plugin gives a study; nil without the plugin.
    func rowReportPluginDate() -> Any?
    /// The date of the latest report image of a study.
    func rowLatestReportDate() -> Any?
    /// The study's note, on one line.
    func rowNote() -> Any?
    /// A local study's name, with the database it comes from when that is
    /// not the one shown.
    func rowDisplayName(_ name: Any?) -> Any?
    /// [study numberOfImageSeries].
    func rowNumberOfImageSeries() -> Int
    /// NSLocalizedString of a key.
    func rowLocalized(_ key: String) -> String
}

/// What a column of the study list shows for a row.
public enum StudyListCell {
    /// The columns a series or a study of a node leaves empty.
    public static let blankUnlessStudy = ["dateOfBirth", "referringPhysician", "performingPhysician", "institutionName",
                                          "patientID", "yearOld", "accessionNumber", "noSeries"]
    /// The columns of a series that say "unknown" when empty.
    public static let unknownWhenEmpty = ["name", "studyName", "modality"]

    /// What a row answers, given as closures.
    public struct Row: StudyListRowSource {
        /// [item valueForKey:].
        public var value: (String) -> Any?
        /// [item isDistant].
        public var isDistant: () -> Bool
        /// [item isKindOfClass: [DicomStudy class]].
        public var isStudyObject: () -> Bool
        /// The date the report plugin gives a study; nil without the plugin.
        public var reportPluginDate: () -> Any?
        /// The date of the latest report image of a study.
        public var latestReportDate: () -> Any?
        /// The study's note, on one line.
        public var note: () -> Any?
        /// A local study's name, with the database it comes from when that is
        /// not the one shown.
        public var displayName: (Any?) -> Any?
        /// [study numberOfImageSeries].
        public var numberOfImageSeries: () -> Int
        /// NSLocalizedString of a key.
        public var localized: (String) -> String

        public init(value: @escaping (String) -> Any?, isDistant: @escaping () -> Bool, isStudyObject: @escaping () -> Bool,
                    reportPluginDate: @escaping () -> Any?, latestReportDate: @escaping () -> Any?, note: @escaping () -> Any?,
                    displayName: @escaping (Any?) -> Any?, numberOfImageSeries: @escaping () -> Int,
                    localized: @escaping (String) -> String) {
            self.value = value
            self.isDistant = isDistant
            self.isStudyObject = isStudyObject
            self.reportPluginDate = reportPluginDate
            self.latestReportDate = latestReportDate
            self.note = note
            self.displayName = displayName
            self.numberOfImageSeries = numberOfImageSeries
            self.localized = localized
        }

        public func rowValue(_ key: String) -> Any? { value(key) }
        public func rowIsDistant() -> Bool { isDistant() }
        public func rowIsStudyObject() -> Bool { isStudyObject() }
        public func rowReportPluginDate() -> Any? { reportPluginDate() }
        public func rowLatestReportDate() -> Any? { latestReportDate() }
        public func rowNote() -> Any? { note() }
        public func rowDisplayName(_ name: Any?) -> Any? { displayName(name) }
        public func rowNumberOfImageSeries() -> Int { numberOfImageSeries() }
        public func rowLocalized(_ key: String) -> String { localized(key) }
    }

    /// One of blankUnlessStudy, without searching the array per cell.
    static func isBlankUnlessStudy(_ identifier: String) -> Bool {
        switch identifier {
        case "dateOfBirth", "referringPhysician", "performingPhysician", "institutionName",
             "patientID", "yearOld", "accessionNumber", "noSeries": return true
        default: return false
        }
    }

    /// One of unknownWhenEmpty, without searching the array per cell.
    static func isUnknownWhenEmpty(_ identifier: String) -> Bool {
        switch identifier {
        case "name", "studyName", "modality": return true
        default: return false
        }
    }

    /// The key a column reads: a series shows its description as the study
    /// description.
    public static func valueKey(type: Any?, identifier: String) -> String {
        sameText(type, "Series") && identifier == "studyName" ? "seriesDescription" : identifier
    }

    /// A series' name, description or modality that is empty: drawn grey.
    public static func showsUnknown(type: Any?, identifier: String, value: () -> Any?) -> Bool {
        sameText(type, "Series") && isUnknownWhenEmpty(identifier) && RowValues.isBlank(value())
    }

    /// The age column: at the study (0), at the acquisition (1), or both when
    /// they differ ("45/46 y"). A row may have one of the two alone, or none:
    /// a study without a birth date, a surgical record.
    public static func age(display: Int, yearOld: () -> Any?, acquisition: () -> Any?, suffix: String) -> Any? {
        switch display {
        case 0: return yearOld()
        case 1: return acquisition()
        default:
            let old = yearOld(), atAcquisition = acquisition()
            if RowValues.isBlank(old) { return atAcquisition }
            if RowValues.isBlank(atAcquisition) { return old }
            let a = old as? NSString, b = atAcquisition as? NSString
            if let a, let b, a.isEqual(to: b as String) { return old }
            if let a, let b, a.hasSuffix(suffix), b.hasSuffix(suffix) {
                let length = (suffix as NSString).length
                return "\(a.substring(to: a.length - length))/\(b.substring(to: b.length - length))\(suffix)"
            }
            return "\(describe(old))/\(describe(atAcquisition))"
        }
    }

    private static func describe(_ value: Any?) -> String {
        guard let value else { return "(null)" }
        return (value as AnyObject).description ?? "(null)"
    }

    /// -intOutlineView:objectValueForTableColumn:byItem:.
    public static func objectValue<Source: StudyListRowSource>(identifier: String, reportsMode: Int32, hidePatientName: () -> Bool,
                                                               ageDisplay: () -> Int, row: Source) -> Any? {
        if reportsMode == 3 && identifier == "reportURL" {
            return sameText(row.rowValue("type"), "Study") ? row.rowReportPluginDate() : nil
        } else if identifier == "reportURL" {
            guard sameText(row.rowValue("type"), "Study") else { return nil }
            return row.rowValue("reportURL") != nil ? row.rowLatestReportDate() : nil
        }

        if identifier == "stateText" {
            return RowValues.int(row.rowValue("stateText")) == 0 ? nil : row.rowValue("stateText")
        }
        if identifier == "lockedStudy" && !sameText(row.rowValue("type"), "Study") {
            return nil
        }
        if identifier == "note" {
            return row.rowIsStudyObject() ? row.rowNote() : nil
        }
        if identifier == "modality" {
            return row.rowValue("modality")
        }
        if identifier == "name" && sameText(row.rowValue("type"), "Study") {
            let name: Any? = hidePatientName() ? row.rowLocalized("Name hidden") : row.rowValue("name")
            if row.rowIsDistant() { return name }
            return row.rowDisplayName(name)
        }
        if !sameText(row.rowValue("type"), "Study") && isBlankUnlessStudy(identifier) {
            return ""
        }
        if identifier == "yearOld" {
            return age(display: ageDisplay(), yearOld: { row.rowValue("yearOld") }, acquisition: { row.rowValue("yearOldAcquisition") },
                       suffix: row.rowLocalized(" y"))
        }
        if identifier == "noSeries" {
            if row.rowIsStudyObject() { return String(Int32(truncatingIfNeeded: row.rowNumberOfImageSeries())) }
            if let series = row.rowValue("imageSeries") { return String(Int32(truncatingIfNeeded: RowValues.count(series))) }
            return ""
        }

        let value = row.rowValue(valueKey(type: row.rowValue("type"), identifier: identifier))
        if showsUnknown(type: row.rowValue("type"), identifier: identifier, value: { value }) {
            return row.rowLocalized("unknown")
        }
        return value
    }

    /// A series of a study that holds its report: series 5003 named
    /// "OsiriX Report SR", of a structured report class.
    public static func isReportSeries(id: Any?, name: Any?, isStructuredReport: () -> Bool) -> Bool {
        RowValues.int(id) == 5003 && sameText(name, "OsiriX Report SR") && isStructuredReport()
    }

    /// A report image's date that is later than the latest found so far.
    public static func isLater(_ date: Date?, than latest: Date?) -> Bool {
        guard let date else { return false }
        guard let latest else { return true }
        return date.compare(latest) == .orderedDescending
    }
}

// MARK: - Drawing a row

public enum StudyListRowStyle {
    public enum Font: Equatable, Sendable {
        /// A study of a DICOM node.
        case distant
        /// A study of the list itself, or any study when the list shows no
        /// patient's other studies.
        case bold
        /// A patient's other study, listed after the one the list found.
        case regular
        /// A series.
        case series
    }

    /// The font of a row. `listed` is nil when the list shows no patient's
    /// other studies, and otherwise whether the study is one the list found.
    public static func font(isStudy: Bool, isDistant: () -> Bool, listed: () -> Bool?) -> Font {
        guard isStudy else { return .series }
        if isDistant() { return .distant }
        guard let found = listed() else { return .bold }
        return found ? .bold : .regular
    }

    /// The name of a study drawn on a background, as the other studies of the
    /// patient of the selected study are.
    public static func samePatientBackground(enabled: Bool, selectionIsStudy: () -> Bool, isSelection: Bool,
                                             patientUID: () -> Any?, selectedPatientUID: () -> Any?) -> Bool {
        guard enabled, selectionIsStudy() else { return false }
        let patientUID = patientUID()
        guard !isSelection, let uid = patientUID as? NSString, uid.length > 1 else { return false }
        guard let other = selectedPatientUID() as? String else { return false }
        return uid.compare(other, options: samePatientOptions) == .orderedSame
    }

    /// Made once: building the option set is dearer than the comparison.
    private static let samePatientOptions: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    public enum Recency: Equatable, Sendable {
        case tenMinutes, hour, fourHours, today, received
    }

    /// The icon before a study's name: acquired within 10 minutes, the hour,
    /// 4 hours or today, or received within the minute. A study without a date
    /// reads as acquired now, as the messages to nil answered 0.
    /// `added` gives whether the study has a date added and, if so, how long
    /// ago from now (negative); it is read only without another icon.
    public static func recency(dateSinceNow: Double?, date: Double?, todayStart: () -> Double,
                               added: () -> (exists: Bool, sinceNow: Double?)) -> Recency? {
        let sinceNow = dateSinceNow ?? 0
        if sinceNow > -24 * 60 * 60 {
            let today = todayStart()
            if sinceNow > -60 * 10 { return .tenMinutes }
            if sinceNow > -60 * 60 { return .hour }
            if sinceNow > -4 * 60 * 60 { return .fourHours }
            if (date ?? 0) > today { return .today }
        }
        let dateAdded = added()
        if dateAdded.exists && (dateAdded.sinceNow ?? 0) > -60 { return .received }
        return nil
    }

    /// What the icon before a study's name shows, as Settings › Database
    /// chooses it. The numbers are those the preference keeps.
    public enum IconMode: Int, Sendable, CaseIterable {
        /// How recently the study was acquired or received (`recency`), as the
        /// list always showed it.
        case recency = 0
        /// A dot before a study not opened yet (StudyOpening).
        case notOpened = 1
        /// Nothing.
        case none = 2

        /// The mode a stored number names; any other number is the recency.
        public init(stored: Int) {
            self = IconMode(rawValue: stored) ?? .recency
        }
    }

    public enum ReportIcon: Equatable, Sendable {
        case file, web
    }

    /// The icon of the report column: a link to a web page of a local
    /// database, or a file.
    public static func reportIcon(url: Any?, databaseIsLocal: Bool) -> ReportIcon? {
        guard let url = url as? NSString, url.length > 0 else { return nil }
        return databaseIsLocal && (url.hasPrefix("http://") || url.hasPrefix("https://")) ? .web : .file
    }

    public enum ToolTip: Equatable, Sendable {
        case tenMinutes, hour, fourHours, today, addedMinute
    }

    /// The tool tip of the icon before a study's name. `now`, `acquired` and
    /// `added` are seconds since the reference date, and so is `todayStart`,
    /// the local midnight the icon goes by (`recency`).
    public static func toolTip(now: Double, acquired: Double?, added: Double?, todayStart: Double) -> ToolTip? {
        let acquiredAgo = RowValues.interval(now, since: acquired)
        let addedAgo = RowValues.interval(now, since: added)
        if acquiredAgo <= 60 * 10 { return .tenMinutes }
        if acquiredAgo <= 60 * 60 { return .hour }
        if acquiredAgo <= 4 * 60 * 60 { return .fourHours }
        if RowValues.interval(acquired, since: todayStart) >= 0 { return .today }
        if addedAgo <= 60 { return .addedMinute }
        return nil
    }
}

// MARK: - Editing a row

public enum StudyListEdit {
    public enum Write: Equatable, Sendable {
        case skip
        case value
        /// lockedStudy, written as a boolean.
        case locked(Bool)
    }

    /// What an edit of a column writes in each selected row: a status that is
    /// not negative, the lock of studies only, any other value as it is.
    public static func write(key: String, value: Any?, rowType: () -> Any?) -> Write {
        switch key {
        case "stateText": return RowValues.int(value) >= 0 ? .value : .skip
        case "lockedStudy": return sameText(rowType(), "Study") ? .locked(RowValues.bool(fromInt: RowValues.int(value))) : .skip
        default: return .value
        }
    }
}

// MARK: - The tree

public enum StudyListTree {
    /// Whether a row has children: not a surgical procedure row, a study of a
    /// node but not its series, a local study but not a series.
    public static func isExpandable(surgicalRow: Bool, isDistant: () -> Bool, isStudyNode: () -> Bool, type: () -> Any?) -> Bool {
        if surgicalRow { return false }
        if isDistant() { return isStudyNode() }
        return !sameText(type(), "Series")
    }

    /// The children of a local row: the images of a series, the image series
    /// of a study.
    public static func childCount(type: Any?, noFiles: () -> Any?, imageSeries: () -> Any?) -> Int {
        if sameText(type, "Image") { return 0 }
        if sameText(type, "Series") { return Int(RowValues.int(noFiles())) }
        if sameText(type, "Study") { return Int(Int32(truncatingIfNeeded: RowValues.count(imageSeries()))) }
        return 0
    }

    /// A study of a node whose children are not its series any more is asked
    /// again.
    public static func nodeChildrenAreStale(count: Int, lastIsQueryNode: () -> Bool) -> Bool {
        count > 0 && !lastIsQueryNode()
    }
}

// MARK: - The columns menu

public enum StudyListColumns {
    /// The order of the columns in the header's menu: by title, as
    /// -sortUsingComparator: with -compare: put them (code unit by code unit;
    /// equal titles keep the order of the columns, as that sort is stable).
    public static func menuOrder(titles: [String]) -> [Int] {
        titles.indices.sorted { a, b in
            switch (titles[a] as NSString).compare(titles[b]) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return a < b
            }
        }
    }

    /// The column a key of the COLUMNSDATABASE preference names, among the
    /// list's columns, given by their identifiers and by the titles of their
    /// headers, in the list's order. The preference is saved by identifier; it
    /// was saved by the title of the header in the language of the day, and
    /// one saved so is still read. A key names, in this order:
    ///
    /// - the column that has it as its identifier;
    /// - the first column whose header has it as its title now, compared code
    ///   unit by code unit, as -indexOfObject: found it among the titles;
    /// - the first column whose header had it as its title in some language
    ///   (`titled`, StudyListColumnTitles unless another is given).
    public static func column(named key: String, identifiers: [String], titles: [String],
                              titled: (_ title: String, _ identifier: String) -> Bool = StudyListColumnTitles.names) -> Int? {
        identifiers.firstIndex { same($0, key) } ?? titles.firstIndex { same($0, key) }
            ?? identifiers.firstIndex { titled(key, $0) }
    }

    /// Whether `key` is the identifier of one of the list's columns, which is
    /// how the preference names a column now.
    private static func isIdentifier(_ key: String, among identifiers: [String]) -> Bool {
        identifiers.contains { same($0, key) }
    }

    /// Whether the COLUMNSDATABASE preference can be read: absent, or a
    /// dictionary of the state of each column. Anything else made the former
    /// code raise, which it logged without changing a column.
    public static func savedIsReadable(_ saved: Any?) -> Bool {
        saved == nil || saved is [String: Any]
    }

    /// Whether a column's menu item is checked: the patient's name unless it
    /// is hidden, any other column when it is shown.
    public static func isChecked(identifier: Any?, hidePatientName: Bool, identifiers: [Any?], hidden: (Int) -> Bool) -> Bool {
        if sameText(identifier, "name") { return !hidePatientName }
        guard let identifier = identifier as? NSObject,
              let index = identifiers.firstIndex(where: { ($0 as? NSObject)?.isEqual(identifier) ?? false }) else { return false }
        return !hidden(index)
    }

    /// The COLUMNSDATABASE preference: the state of each column by its
    /// identifier, which is the same in every language, leaving out the
    /// columns without one. Two columns whose headers have the same title
    /// keep a state each.
    public static func saved(identifiers: [String], states: [Int]) -> [String: Int32] {
        var saved: [String: Int32] = [:]
        for (identifier, state) in zip(identifiers, states) where (identifier as NSString).length > 0 {
            saved[identifier] = Int32(truncatingIfNeeded: state)
        }
        return saved
    }

    /// What a saved COLUMNSDATABASE preference says of the list's columns.
    public struct Reading {
        /// The state it gives each column it names, by identifier, in the
        /// order of its keys.
        public var states: [(identifier: String, state: Any)]
        /// The same preference with every column named by its identifier,
        /// when it named one by a title: what is stored in its place, so that
        /// it reads the same in every language. Nil when it names none so.
        public var byIdentifier: [String: Any]?
    }

    /// Reads a saved preference, given as its keys and values in the order the
    /// preferences have them, for a list whose columns have `identifiers`
    /// and whose headers have `titles`.
    ///
    /// A key that names no column of the list is kept as it is and changes
    /// nothing, as before. A column named both by its identifier and by a
    /// title has the state its identifier gives it, and one named by two
    /// titles the state of the first: the other key is dropped.
    public static func read(_ saved: [(key: String, state: Any)], identifiers: [String], titles: [String],
                            titled: (_ title: String, _ identifier: String) -> Bool = StudyListColumnTitles.names) -> Reading {
        let byIdentifier = Set(saved.map(\.key).filter { isIdentifier($0, among: identifiers) })
        var reading = Reading(states: [], byIdentifier: nil)
        var stored: [String: Any] = [:]
        var named = Set<String>()
        var namedByTitle = false
        for (key, state) in saved {
            guard let index = column(named: key, identifiers: identifiers, titles: titles, titled: titled) else {
                stored[key] = state
                continue
            }
            let identifier = identifiers[index]
            let isTitle = !same(identifier, key)
            namedByTitle = namedByTitle || isTitle
            if isTitle && byIdentifier.contains(identifier) { continue }
            guard named.insert(identifier).inserted else { continue }
            reading.states.append((identifier, state))
            stored[identifier] = state
        }
        if namedByTitle { reading.byIdentifier = stored }
        return reading
    }

    public struct Change: Equatable, Sendable {
        public var visible: Bool
        /// The column hidden is the selected one: select the first.
        public var selectFirstColumn: Bool
        public var scrollToColumn: Bool
    }

    /// What the saved state of a column changes: nothing when it matches.
    public static func change(visible: Bool, saved: Any?, isSelectedColumn: () -> Bool) -> Change? {
        let state = RowValues.int(saved)
        guard Int32(visible ? 1 : 0) != state else { return nil }
        return Change(visible: RowValues.bool(fromInt: state), selectFirstColumn: state == 0 && isSelectedColumn(),
                      scrollToColumn: state == 1)
    }
}

// MARK: - A patient's history

public enum ComparativeHistory {
    /// The history and the studies of a smart album are asked to the nodes
    /// again after 3 minutes.
    public static let refreshInterval: TimeInterval = 3 * 60

    public static func refreshDue(now: TimeInterval, last: TimeInterval) -> Bool {
        now - last > refreshInterval
    }

    /// A study retrieved from a node is waited for 10 seconds from `since`, the
    /// moment its retrieve was seen to have ended (RetrievedStudyWait).
    public static func stillWaiting(now: TimeInterval, since: TimeInterval) -> Bool {
        now - since < 10
    }

    /// Whether the selected study is another patient's than the history's:
    /// [selected compare: shown options:] != NSOrderedSame, where a nil
    /// selected UID answered the same and a nil shown one did not.
    public static func patientChanged(selected: Any?, shown: Any?) -> Bool {
        guard let selected = selected as? NSString else { return false }
        guard let shown = shown as? String else { return true }
        return selected.compare(shown, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != .orderedSame
    }

    /// Whether the history shown is not the selected study's: it is another
    /// patient's, or the same patient's in another database. A search across
    /// the local databases lists a patient's studies of each, and each
    /// database has its own history of the patient. A study without a
    /// patient UID changes nothing, whichever its database.
    public static func historyChanged(selected: Any?, shown: Any?, sameDatabase: Bool) -> Bool {
        guard (selected as? NSString) != nil else { return false }
        return !sameDatabase || patientChanged(selected: selected, shown: shown)
    }

    /// Whether a study is of the patient the history shows:
    /// [shown compare: patientUID options:] == NSOrderedSame.
    public static func isShownPatient(shown: Any?, patientUID: Any?) -> Bool {
        guard let shown = shown as? NSString, let uid = patientUID as? String else { return false }
        return shown.compare(uid, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }

    /// The row of a study in the history, by UID; nil when it is not there.
    /// Without a history the row is 0, as the message to nil answered.
    public static func row(of uid: Any?, in uids: [Any?]?) -> Int? {
        guard let uids else { return 0 }
        guard let uid = uid as? NSObject else { return nil }
        return uids.firstIndex { ($0 as? NSObject)?.isEqual(uid) ?? false }
    }

    /// The studies of the history a new local study stands for, by UID, and
    /// those of them that are studies of a node, which it replaces.
    public static func newStudy(_ uid: Any?, uids: [Any?], isQueryNode: (Int) -> Bool) -> (found: Bool, replaced: [Int]) {
        var found = false, replaced: [Int] = []
        for (index, other) in uids.enumerated() where same(other as? String, uid as? String) {
            found = true
            if isQueryNode(index) { replaced.append(index) }
        }
        return (found, replaced)
    }
}

// MARK: - The matrix of the selection

public enum OutlineSelection {
    /// The thumbnails are built again unless the same row is selected with
    /// as many files.
    public static func matrixNeedsRefresh(sameItem: Bool, files: Int, previousFiles: Int) -> Bool {
        !(sameItem && files == previousFiles)
    }

    /// A series of one multi-frame image shows its frames.
    public static func showsFrames(type: Any?, imageCount: () -> Int, frames: () -> Any?) -> Bool {
        sameText(type, "Series") && imageCount() == 1 && RowValues.int(frames()) > 1
    }

    /// The positions among `rows` of the thumbnails that were selected, by
    /// their identifiers and in their order, without those that are gone: a
    /// row takes another place when others come before it.
    public static func positions<ID: Hashable>(of selected: [ID], in rows: [ID?]) -> [Int] {
        var places: [ID: Int] = [:]
        for (place, id) in rows.enumerated() {
            if let id, places[id] == nil { places[id] = place }
        }
        return selected.compactMap { places[$0] }
    }

    /// The thumbnails of the series of a study are made on the main thread
    /// when fewer than 5 are missing: faster, and no blinking. The missing
    /// ones are counted only for a study.
    public static func iconsOnSeparateThread(imageLevel: Bool, missingThumbnails: () -> Int) -> Bool {
        imageLevel || missingThumbnails() >= 5
    }
}

// MARK: - Merging and unifying

public enum StudyMerge {
    /// The series the others merge into: the last one whose image is a DICOM
    /// file, or nil to keep the first.
    public static func destinationSeries(count: Int, isSeries: (Int) -> Bool, imageExtension: (Int) -> Any?) -> Int? {
        var destination: Int?
        for index in 0..<count where isSeries(index) && sameText(imageExtension(index), "dcm") {
            destination = index
        }
        return destination
    }

    /// The names and IDs a study's files held besides their own, with the
    /// study's present name and ID added.
    public static func formerIdentity(otherNames: Any?, otherIDs: Any?, name: Any?, patientID: Any?) -> (names: String, ids: String) {
        func prefix(_ value: Any?) -> String {
            guard let value = value as? NSString, value.length > 0 else { return "" }
            return (value as String) + " - "
        }
        return (prefix(otherNames) + ((name as? String) ?? ""), prefix(otherIDs) + ((patientID as? String) ?? ""))
    }

    /// The patient of a study in the index: what the files of a study are filed
    /// by besides its Study Instance UID, and what a merge and a unification
    /// compare. A missing text is an empty one, and the date of birth is a day.
    public struct PatientIdentity: Equatable, Sendable {
        public let name: String, patientID: String, patientUID: String
        /// YYYYMMDD; nil without one.
        public let birthDay: String?

        /// - Parameters:
        ///   - birthDate: the instant the study stores, midnight of the day of
        ///     birth where the computer was at the import.
        ///   - identifierDay: the day of birth its patient identifier ends with.
        public init(name: Any?, patientID: Any?, patientUID: Any?, birthDate: Any?, identifierDay: String?, timeZone: TimeZone = .current) {
            self.name = name as? String ?? ""
            self.patientID = patientID as? String ?? ""
            self.patientUID = patientUID as? String ?? ""
            birthDay = (birthDate as? Date).map { StoredBirthDate.day(of: $0, identifierDay: identifierDay, readIn: timeZone) }
        }
    }

    /// Whether merging a study changes its patient. The name and the ID alone
    /// do not tell: a file is filed by the date of birth too.
    public static func changesPatient(from study: PatientIdentity, to destination: PatientIdentity) -> Bool {
        study != destination
    }

    /// The edits that give the files of a study the patient of another: `values`
    /// are the patient ID, the name and the date of birth (empty when the other
    /// has none), and `former` what the files keep of the study's own, each only
    /// when it is another.
    public static func patientEdits(from study: PatientIdentity, to destination: PatientIdentity, values: [Any?],
                                    former: (names: String, ids: String)) -> [(tag: String, value: Any)] {
        var edits = edits(tags: patientTags, values: values)
        if study.patientID != destination.patientID { edits.append((patientTags[3], former.ids)) }
        if study.name != destination.name { edits.append((patientTags[4], former.names)) }
        return edits
    }

    /// Patient ID, name, birth date, other IDs and other names.
    public static let patientTags = ["(0010,0020)", "(0010,0010)", "(0010,0030)", "(0010,1000)", "(0010,1001)"]
    /// Study ID, study instance UID and study description.
    public static let studyTags = ["(0020,0010)", "(0020,000D)", "(0008,1030)"]
    /// The character set a file declares before it takes text it cannot hold.
    public static let characterSetTag = "(0008,0005)"
    public static let unicodeCharacterSet = "ISO_IR 192"

    /// The edits of the files: each tag with its value, empty for none.
    public static func edits(tags: [String], values: [Any?]) -> [(tag: String, value: Any)] {
        zip(tags, values).map { ($0, $1 ?? "") }
    }

    /// The studies the selected rows stand for, each once, in row order: a
    /// study selected twice, or with one of its series, is listed once. A row
    /// that stands for no study is left out.
    public static func distinctStudies<Study: AnyObject>(_ rows: [Study?]) -> [Study] {
        var seen = Set<ObjectIdentifier>()
        var studies: [Study] = []
        for case let study? in rows where seen.insert(ObjectIdentifier(study)).inserted {
            studies.append(study)
        }
        return studies
    }

    /// A study and its selected series count once. Different identities must
    /// first be unified in the database, even when the files keep their old values.
    public static func studiesForMerge<Study: AnyObject>(_ rows: [Study], identity: (Study) -> PatientIdentity) -> [Study]? {
        let studies = distinctStudies(rows)
        guard studies.count > 1, sharePatient(studies, identity: identity) else { return nil }
        return studies
    }

    /// Multiple rows can name the same study or different studies of one patient.
    /// Only a selection with different identities has anything to unify.
    public static func studiesForUnification<Study: AnyObject>(_ rows: [Study], identity: (Study) -> PatientIdentity) -> [Study]? {
        let studies = distinctStudies(rows)
        guard studies.count > 1, !sharePatient(studies, identity: identity) else { return nil }
        return studies
    }

    /// A merge of series can involve just one study.
    static func sharePatient<Study: AnyObject>(_ studies: [Study], identity: (Study) -> PatientIdentity) -> Bool {
        guard let first = studies.first else { return false }
        if studies.count == 1 { return true }
        let patient = identity(first)
        return studies.dropFirst().allSatisfy { identity($0) == patient }
    }

    /// Whether merging the selection merges series rather than studies: every
    /// selected row is a series. The rows are read until one is not.
    public static func mergesSeriesOnly<Rows: Sequence>(_ rowIsSeries: Rows) -> Bool where Rows.Element == Bool {
        rowIsSeries.allSatisfy { $0 }
    }

    /// Whether a file whose Study Instance UID is `fileUID` says what the study
    /// `studyUID` is, in which the index has it. A merge that changes the index
    /// alone leaves the files with the study they came from. Without both there
    /// is nothing to tell them apart by.
    public static func isFile(ofStudy fileUID: String?, inStudy studyUID: String?) -> Bool {
        let ignored = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\0"))
        guard let fileUID = fileUID?.trimmingCharacters(in: ignored), !fileUID.isEmpty,
              let studyUID = studyUID?.trimmingCharacters(in: ignored), !studyUID.isEmpty else { return true }
        return fileUID == studyUID
    }

    /// The file, among those of the study `studyUID`, that says what the study
    /// is: the first that says it is of that study. A document, a PDF or a
    /// structured report, only when there is nothing else: a report the
    /// application writes has no study date, and its PDF has a Study ID of its
    /// own and repeats the file it was made from, which was once that of another
    /// study. `reading` answers nil for a file that cannot be read, which is
    /// passed by.
    public static func ownFile(among paths: some Sequence<String>, ofStudy studyUID: String?,
                               reading: (String) -> (studyUID: String?, isDocument: Bool)?) -> String? {
        var document: String?
        for path in paths {
            guard let file = reading(path), isFile(ofStudy: file.studyUID, inStudy: studyUID) else { continue }
            if !file.isDocument { return path }
            document = document ?? path
        }
        return document
    }

    /// Where the report of a study is.
    public enum Report: Equatable, Sendable {
        /// The study has none.
        case missing
        /// Only in the structured report made from it: the study has no link to
        /// a document, as one whose link an earlier merge dropped.
        case archived
        /// In the document or at the web address the study has a link to.
        case attached
    }

    /// The study whose report stays the report of the merged one, the study
    /// that stays being the first of `reports`: the first with a report it can
    /// open, or else with an archived one. Nil when no study has a report.
    public static func keptReport(_ reports: [Report]) -> Int? {
        reports.firstIndex(of: .attached) ?? reports.firstIndex(of: .archived)
    }

    /// The studies whose report the merged one keeps in a series: a study has
    /// one report, and theirs is not the one that stays.
    public static func reportsInSeries(_ reports: [Report]) -> [Int] {
        let kept = keptReport(reports)
        return reports.indices.filter { $0 != kept && reports[$0] != .missing }
    }

    /// What the user gave a study besides its report and its albums.
    public struct Annotations: Equatable, Sendable {
        public var isLocked: Bool
        /// The number of its state, 0 for none.
        public var state: Int32
        public var note: String?
        /// The four comments, in order.
        public var comments: [String?]

        public init(isLocked: Bool = false, state: Int32 = 0, note: String? = nil, comments: [String?] = [nil, nil, nil, nil]) {
            self.isLocked = isLocked
            self.state = state
            self.note = note
            self.comments = comments
        }
    }

    /// The annotations of the study that stays, `studies[0]`, once the others
    /// are merged into it. It is locked when any of them was: the lock keeps the
    /// images from the cleanup and from Delete, and those images are now its
    /// own. Its state stays, and is otherwise the first one found. A note or a
    /// comment follows the one it has, unless it says the same.
    public static func annotations(merging studies: [Annotations]) -> Annotations {
        var merged = studies.first ?? Annotations()
        merged.isLocked = studies.contains { $0.isLocked }
        merged.state = studies.first { $0.state != 0 }?.state ?? 0
        merged.note = joined(studies.map(\.note), by: "\n")
        for index in merged.comments.indices {
            merged.comments[index] = joined(studies.map { $0.comments[index] }, by: " - ")
        }
        return merged
    }

    /// The texts that say something, each once; the first as it is when no
    /// other adds to it.
    private static func joined(_ texts: [String?], by separator: String) -> String? {
        var said: [String] = []
        for case let text? in texts where !text.allSatisfy(\.isWhitespace) && !said.contains(text) { said.append(text) }
        return said.isEmpty ? texts.first ?? nil : said.joined(separator: separator)
    }
}

// MARK: - Deleting

public enum StudyDeletion {
    public enum Locked: Equatable, Sendable {
        case none, some, all
    }

    /// Whether the images to delete are in locked studies: all of them, some
    /// or none.
    public static func locked(_ count: Int, of total: Int) -> Locked {
        if count == total && count > 0 { return .all }
        return count > 0 ? .some : .none
    }

    /// Whether the thumbnails are deleted rather than the selected rows: not
    /// without a sender, always from a thumbnail's menu, whatever is focused,
    /// and otherwise not from the list's menu or with the list or the history
    /// focused. The thumbnails focused or any other sender delete the
    /// thumbnails.
    public static func deletesThumbnails(hasSender: Bool, thumbnailsAsked: () -> Bool, listAsked: () -> Bool) -> Bool {
        hasSender && (thumbnailsAsked() || !listAsked())
    }

    public enum Question: Equatable, Sendable {
        /// Delete, or only remove from the album.
        case deleteOrRemove
        case delete
    }

    /// The question asked: a selection of rows in an album that is not smart
    /// can also only leave the album.
    public static func question(albumRow: Int, thumbnails: Bool, smartAlbum: () -> Bool) -> Question {
        guard albumRow > 0 && !thumbnails else { return .delete }
        return smartAlbum() ? .delete : .deleteOrRemove
    }

    /// What a question that names what it deletes says.
    public enum Subject: Equatable, Sendable {
        /// The only study: its patient's name and its date, those it has.
        case study(String)
        case studies(Int)
    }

    /// The subject of the question about these studies, each with the name of
    /// its patient and its date as shown.
    public static func subject(_ studies: [(patientName: String?, date: String?)]) -> Subject {
        guard studies.count == 1 else { return .studies(studies.count) }
        let known = [studies[0].patientName, studies[0].date].compactMap { $0 }.filter { !$0.isEmpty }
        return .study(known.joined(separator: " \u{2014} "))
    }

    /// The file that goes with a deleted one: the .img of an ANALYZE .hdr.
    public static func companionFile(of path: String) -> String? {
        let path = path as NSString
        guard (path.pathExtension as NSString).isEqual(to: "hdr") else { return nil }
        return (path.deletingPathExtension as NSString).appendingPathExtension("img")
    }

    /// A failed listing or a hidden entry must keep the folder.
    public static func removesFolder(contents: [String]?) -> Bool {
        contents?.isEmpty == true
    }

    /// The originals of deleted linked images that stay on the disk.
    public struct OriginalsLeft: Sendable {
        /// Images that stay in the database use them, as the other frames of a
        /// multiframe file.
        public var inUse: [String] = []
        /// The index could not be asked about them.
        public var unanswered: [String] = []
        /// They could not be deleted, with the error number of each.
        public var failed: [(path: String, code: Int32)] = []

        /// None left.
        public init() {}
    }

    /// Only discard linked originals once the store has committed the deletion,
    /// and only those that no image left in the database uses: `stillNamed`
    /// says which ones records name, or nil when it cannot be known.
    /// unlink and rmdir refuse to recursively remove a directory.
    @discardableResult
    public static func removeLinkedFiles(_ paths: [String?], deletionSaved: Bool, stillNamed: ([String]) -> Set<String>?) -> OriginalsLeft {
        var left = OriginalsLeft(), seen = Set<String>()
        // The frames of a file all give its path.
        let files = paths.compactMap { $0 }.filter { $0.hasPrefix("/") && !$0.utf8.contains(0) && seen.insert($0).inserted }
        guard deletionSaved, !files.isEmpty else { return left }
        guard let named = stillNamed(files) else {
            left.unanswered = files
            return left
        }
        /// False when the file is not deleted now; one already gone is no failure.
        func delete(_ path: String) -> Bool {
            if unlink(path) == 0 { return true }
            let code = errno
            if code != ENOENT { left.failed.append((path, code)) }
            return false
        }
        for path in files {
            if named.contains(path) {
                left.inUse.append(path)
                continue
            }
            guard delete(path) else { continue }
            if let companion = companionFile(of: path) { _ = delete(companion) }
            let folder = (path as NSString).deletingLastPathComponent
            if removesFolder(contents: try? FileManager.default.contentsOfDirectory(atPath: folder)) {
                _ = rmdir(folder)
            }
        }
        return left
    }

    /// What a deletion does to an open viewer.
    public enum OpenViewer: Equatable, Sendable {
        /// It holds images that go.
        case closes
        /// It stays, and its list has series of a study that loses some.
        case listsSeriesAgain
        case stays
    }

    /// What becomes of a viewer when series lose images, given the series of
    /// all the images it holds, in every phase, and their studies. One image
    /// of such a series is enough to close it, on screen or not: a viewer may
    /// have a series for each phase, or combine several in one.
    public static func openViewer<Row: Hashable>(series: Set<Row>, studies: Set<Row>,
                                                 losingSeries: Set<Row>, losingStudies: Set<Row>) -> OpenViewer {
        if !series.isDisjoint(with: losingSeries) { return .closes }
        return studies.isDisjoint(with: losingStudies) ? .stays : .listsSeriesAgain
    }

    /// Whether every selected row is a study of a node, which cannot be
    /// deleted here. The rows are read until one is local.
    public static func onlyDistant<Rows: Sequence>(_ rowIsDistant: Rows) -> Bool where Rows.Element == Bool {
        rowIsDistant.allSatisfy { $0 }
    }

    /// What becomes of a series or a study some of whose images were deleted.
    public enum Leftover: Equatable, Sendable {
        /// Nothing is left in it: it goes too.
        case remove
        /// It keeps images: its counts are taken again.
        case recount
    }

    /// A series goes with its last image.
    public static func series(remainingImages: Int) -> Leftover {
        remainingImages == 0 ? .remove : .recount
    }

    /// A study goes with the last image of its image series, given the number
    /// of images each of them still has: neither an image series without any
    /// nor the series the list does not show, such as the ROIs, keep it. One
    /// whose images could not be read, nil, does.
    public static func study(imagesOfImageSeries: some Sequence<Int?>) -> Leftover {
        imagesOfImageSeries.allSatisfy { $0 == 0 } ? .remove : .recount
    }
}
