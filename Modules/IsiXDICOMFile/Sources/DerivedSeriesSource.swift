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

/// The image of a study whose file gives a derived series its patient and
/// study, when who writes the series names none: the same one each time,
/// whatever the order the database lists the study in, and a picture rather
/// than a report, a PDF or the saved ROIs.
public enum DerivedSeriesSource {
    public struct Candidate: Equatable, Sendable {
        /// The place of the image among those given.
        public var index: Int
        /// Whether its series holds pictures, and not documents.
        public var isPicture: Bool
        public var seriesNumber: Int
        public var seriesUID: String
        public var instanceNumber: Int
        public var sopInstanceUID: String

        public init(index: Int, isPicture: Bool, seriesNumber: Int, seriesUID: String, instanceNumber: Int, sopInstanceUID: String) {
            self.index = index
            self.isPicture = isPicture
            self.seriesNumber = seriesNumber
            self.seriesUID = seriesUID
            self.instanceNumber = instanceNumber
            self.sopInstanceUID = sopInstanceUID
        }
    }

    /// The first image that has a file, by series and instance number, the
    /// pictures before the documents. With `isPlaced`, which reads the file, the
    /// first picture that lies somewhere in the patient, when there is one:
    /// what the study says of that place (its frame of reference) is right for
    /// a series that has a geometry. The first file of each series tells.
    public static func choose(from candidates: [Candidate], hasFile: (Candidate) -> Bool,
                              isPlaced: ((Candidate) -> Bool)? = nil) -> Candidate? {
        func key(_ one: Candidate) -> (Int, Int, String, Int, String) {
            (one.isPicture ? 0 : 1, one.seriesNumber, one.seriesUID, one.instanceNumber, one.sopInstanceUID)
        }
        let ordered = candidates.sorted { key($0) < key($1) }
        guard let first = ordered.first(where: hasFile) else { return nil }
        guard let isPlaced else { return first }
        var read = Set<String>()
        return ordered.first { one in
            guard one.isPicture, !read.contains(one.seriesUID), hasFile(one) else { return false }
            read.insert(one.seriesUID)
            return isPlaced(one)
        } ?? first
    }
}
