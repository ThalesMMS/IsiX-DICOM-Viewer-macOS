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

/// What a described file writes of its study: the patient's and the study's
/// fields. The app's own structured reports (ROIs, annotations, report, window
/// layout) repeat them from the moment they were written, and are not written
/// again when the study is corrected: the images say what the study is.
public enum StudyFilling: Equatable, Sendable {
    /// Every field, empty where the file has nothing.
    case replaces
    /// The fields the file has.
    case corrects
    /// The fields the file has and the study does not.
    case completes
    /// None but the description, when the study has none.
    case leaves

    /// The series of a study: some that are not of the app's own reports, those
    /// alone, or none.
    public enum Known: Sendable {
        case images, ownReports, nothing

        /// From the key of each series, without the marker of an albums file.
        public init(seriesKeys: some Sequence<String?>) {
            self = .nothing
            for key in seriesKeys {
                guard StudyFilling.isOwnReport(key) else { self = .images; return }
                self = .ownReports
            }
        }
    }

    /// `isNew`: the study is made for the file. `rereads`: the file is read for
    /// its fields, and `empties` those it does not have (rereadEmpties).
    /// `isOwnReport`: it is one of the app's own reports. `known`: what the
    /// study has already.
    public static func of(isNew: Bool, rereads: Bool, empties: Bool, isOwnReport: Bool, known: Known) -> StudyFilling {
        if isNew { return .replaces }
        if isOwnReport { return known == .images ? .completes : .corrects }
        if rereads { return empties ? .replaces : .corrects }
        // The first image of a study known so far by the app's reports.
        return known == .ownReports ? .corrects : .leaves
    }

    /// Whether the file's `value` is written over `stored`, the study's.
    public func takes(_ value: String?, over stored: String?, _ kind: ImportMatching.StudyText = .plain) -> Bool {
        switch self {
        case .replaces: true
        case .corrects: ImportMatching.studyTakes(value, kind)
        case .completes: ImportMatching.studyTakes(value, kind) && !ImportMatching.studyTakes(stored, kind)
        case .leaves: false
        }
    }

    /// The same of a date.
    public func takes(_ value: Date?, over stored: Date?) -> Bool {
        switch self {
        case .replaces: true
        case .corrects: value != nil
        case .completes: value != nil && stored == nil
        case .leaves: false
        }
    }

    /// Whether a series key, or the name a study took from its first file, is
    /// that of the app's own reports.
    public static func isOwnReport(_ name: String?) -> Bool {
        name == "OsiriX Annotations SR" || OwnReportKind(seriesDescription: name) != nil
    }

    /// The date of a study whose files were read again, from those of its images
    /// now: the earliest real one, nil when there is none and the study keeps
    /// the date it has. The import keeps the earliest date of the files it meets
    /// (takesStudyDate); the one a correction replaced is in no file any more.
    public static func date(ofImages dates: some Sequence<Date?>, undefined: Date) -> Date? {
        dates.lazy.compactMap { $0 }.filter { $0 != undefined }.min()
    }
}
