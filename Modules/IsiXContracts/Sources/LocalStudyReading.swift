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

/// A record of the local database, as a module may hold it: opaque.
///
/// The app makes it from the URI of the record's Core Data object ID, which
/// stays valid across contexts and threads; a module only compares and keeps
/// it, and hands it back to the app, which resolves it in its own context.
public struct LocalRecordIdentifier: Hashable, Sendable, Codable {
    /// The URI the app made the identifier from.
    public let uri: URL

    public init(uri: URL) {
        self.uri = uri
    }
}

/// The files of a local study, and how many of them were made on this
/// computer: its ROIs, annotations and reports, and images exported to it. The
/// node the study came from has none of those, unless they were sent to it.
public struct LocalFileCount: Hashable, Sendable {
    public var files: Int
    public var madeHere: Int

    public init(files: Int = 0, madeHere: Int = 0) {
        self.files = files
        self.madeHere = madeHere
    }

    /// The files to hold against the count of a node: those that came here. A
    /// ROI saved here otherwise stands for an image that did not come. Of a
    /// study made here whole, as from imported pictures, all of them: what a
    /// node has of it went from here.
    public var received: Int { madeHere < files ? files - madeHere : files }

    public static func + (a: LocalFileCount, b: LocalFileCount) -> LocalFileCount {
        LocalFileCount(files: a.files + b.files, madeHere: a.madeHere + b.madeHere)
    }

    /// How many of the `reported` files of a node are here. The node may count
    /// what was made here and sent to it, which the numbers do not tell from an
    /// image that did not come: `nothingMissing`, asked then alone, is whether
    /// the last retrieve of the study left nothing to ask for.
    public func here(reported: Int, nothingMissing: () -> Bool) -> Int {
        received < reported && files >= reported && nothingMissing() ? reported : received
    }
}

/// One study of the local database, read once: what a module may know of it
/// without reaching the database.
public struct LocalStudySnapshot: Hashable, Sendable {
    /// The study's record, for the app to find it again.
    public let identifier: LocalRecordIdentifier
    /// Its Study Instance UID.
    public let studyInstanceUID: String
    /// How many of its files came here, summed over its series
    /// (LocalFileCount.received): what a node counts is held against it.
    public let fileCount: Int
    /// Its State, the reading status the database column shows; nil when unset.
    public let state: Int?
    /// Its Comment; nil when unset.
    public let comment: String?
    /// The patient it is here under; nil when the reader does not say.
    public let patient: StudyPatientIdentity?

    public init(identifier: LocalRecordIdentifier, studyInstanceUID: String, fileCount: Int, state: Int?, comment: String?,
                patient: StudyPatientIdentity? = nil) {
        self.identifier = identifier
        self.studyInstanceUID = studyInstanceUID
        self.fileCount = fileCount
        self.state = state
        self.comment = comment
        self.patient = patient
    }
}

/// Which studies are here, by Study Instance UID.
///
/// A port over the local database: the module that needs to know what is here
/// declares what it reads through it, and the app implements it with a read on
/// the database's private-queue context. Each call reads what is committed at
/// that moment; nothing is kept between calls.
public protocol LocalStudyReading: Sendable {
    /// The local studies whose Study Instance UID is one of `studyInstanceUIDs`.
    /// A UID that is not here has no snapshot; two local studies with the same
    /// UID have one each. Throws when the database cannot be read.
    func studies(withInstanceUIDs studyInstanceUIDs: Set<String>) async throws -> [LocalStudySnapshot]
}

public extension LocalStudyReading {
    /// The local studies of each of these UIDs, by UID: more than one when
    /// copies of a study are here under different patients, and no entry for a
    /// UID with nothing here.
    func copies(ofStudyInstanceUIDs studyInstanceUIDs: Set<String>) async throws -> [String: [LocalStudySnapshot]] {
        let wanted = studyInstanceUIDs.filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return [:] }
        return Dictionary(grouping: try await studies(withInstanceUIDs: wanted), by: \.studyInstanceUID)
    }
}
