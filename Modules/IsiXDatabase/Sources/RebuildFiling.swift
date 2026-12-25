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

extension ImportMatching {
    /// A row the database has of a file: the instance and the frame it shows,
    /// and where the list has it, by the UID and the patient of its study and
    /// the key of its series.
    public struct FiledRow: Equatable, Sendable {
        public let sopInstanceUID: String
        public let frame: Int
        public let studyUID: String?
        public let patientUID: String?
        public let seriesKey: String?

        public init(sopInstanceUID: String, frame: Int, studyUID: String?, patientUID: String?, seriesKey: String?) {
            self.sopInstanceUID = sopInstanceUID
            self.frame = frame
            self.studyUID = studyUID
            self.patientUID = patientUID
            self.seriesKey = seriesKey
        }
    }

    /// An instance a file holds, one for each of its series, and the keys of the
    /// series an import looks for it in.
    public struct FiledInstance: Equatable, Sendable {
        public let sopInstanceUID: String
        public let seriesKeys: [String]

        public init(sopInstanceUID: String, seriesKeys: [String]) {
            self.sopInstanceUID = sopInstanceUID
            self.seriesKeys = seriesKeys
        }
    }

    /// Whether a rebuild that keeps the index leaves a file as the index has it.
    ///
    /// Merging series or studies, splitting a series in 4D and correcting the
    /// patient in the database alone move the rows and leave the file as it was.
    /// Filed again by what the file says, it would get a second row of each
    /// frame, in the series or the study the user had undone. `rows` are those of
    /// the file, wherever they are, and `studyUID` and `patientUID` the file's.
    /// A file with a frame that has no row is filed by what it says, and so is
    /// one whose rows are all where it says: reading it again adds nothing.
    public static func isFiledElsewhere(_ rows: [FiledRow], instances: [FiledInstance], frames: Int, studyUID: String?, patientUID: String?) -> Bool {
        func haveEveryFrame(_ rows: [FiledRow], where counts: (FiledRow, FiledInstance) -> Bool = { _, _ in true }) -> Bool {
            instances.allSatisfy { instance in
                let held = Set(rows.filter { $0.sopInstanceUID == instance.sopInstanceUID && counts($0, instance) }.map(\.frame))
                return (0..<max(frames, 1)).allSatisfy(held.contains)
            }
        }
        guard !rows.isEmpty, !instances.isEmpty, haveEveryFrame(rows) else { return false }
        return !haveEveryFrame(rows) { row, instance in
            row.studyUID == studyUID && (row.patientUID == nil || isSamePatient(file: patientUID, study: row.patientUID))
                && row.seriesKey.map(instance.seriesKeys.contains) ?? false
        }
    }
}
