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

/// Whether the destination holds a study or a series, and how many instances.
public enum RemotePresence: Sendable, Equatable {
    case absent
    /// Present; `instances` is nil when the node did not report a count.
    case present(instances: Int?)
}

/// Reads the answers of a C-FIND into what the destination holds.
///
/// IsiX returns each match's attributes by DICOM keyword. A study-level match
/// carries `NumberOfStudyRelatedInstances`, a series-level one
/// `NumberOfSeriesRelatedInstances`; nodes that do not compute them leave them
/// out or empty.
public enum RemoteInventory {
    public static let studyInstanceUIDKey = "StudyInstanceUID"
    public static let seriesInstanceUIDKey = "SeriesInstanceUID"
    public static let studyInstancesKey = "NumberOfStudyRelatedInstances"
    public static let seriesInstancesKey = "NumberOfSeriesRelatedInstances"

    /// The presence of `studyInstanceUID` in the answers of a study-level C-FIND.
    ///
    /// Matches of another study are ignored (a node may ignore the filter). When
    /// several matches name the study, the largest count wins.
    public static func studyPresence(of studyInstanceUID: String, in matches: [QueryMatch]) -> RemotePresence {
        let relevant = matches.filter { match in
            guard let uid = cleaned(match[studyInstanceUIDKey]) else { return true }
            return uid == studyInstanceUID
        }
        guard !relevant.isEmpty else { return .absent }
        let counts = relevant.compactMap { instanceCount(from: $0[studyInstancesKey]) }
        return .present(instances: counts.max())
    }

    /// The presence of each series in the answers of a series-level C-FIND of
    /// `studyInstanceUID`, by Series Instance UID. Matches without a Series
    /// Instance UID, or of another study, are ignored.
    public static func seriesPresence(ofStudy studyInstanceUID: String, in matches: [QueryMatch]) -> [String: RemotePresence] {
        var result: [String: RemotePresence] = [:]
        for match in matches {
            if let study = cleaned(match[studyInstanceUIDKey]), study != studyInstanceUID { continue }
            guard let series = cleaned(match[seriesInstanceUIDKey]) else { continue }
            let count = instanceCount(from: match[seriesInstancesKey])
            switch result[series] {
            case .present(let known?):
                result[series] = .present(instances: max(known, count ?? known))
            case .present(nil), .absent, nil:
                result[series] = .present(instances: count)
            }
        }
        return result
    }

    /// The value of an Integer String (IS) attribute: leading and trailing
    /// spaces and a `+` sign are allowed; of a multi-valued one, the first
    /// value. Nil when empty, negative or not a number.
    public static func instanceCount(from value: String?) -> Int? {
        guard var text = cleaned(value) else { return nil }
        if let separator = text.firstIndex(of: "\\") {
            text = String(text[..<separator]).trimmingCharacters(in: .whitespaces)
        }
        if text.hasPrefix("+") { text.removeFirst() }
        guard let number = Int(text), number >= 0 else { return nil }
        return number
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension RemotePresence {
    /// `trustingPresence`: see `BackupPlanner`.
    func covers(_ expected: Int, trustingPresence: Bool) -> Bool {
        switch self {
        case .absent: false
        case .present(nil): trustingPresence
        case .present(let count?): count >= expected
        }
    }
}
