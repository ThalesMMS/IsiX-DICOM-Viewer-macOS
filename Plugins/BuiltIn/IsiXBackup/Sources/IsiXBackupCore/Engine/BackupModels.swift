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

/// A local database of IsiX, by the identifier that stays the same between
/// sessions and the name Sources shows.
public struct BackupSource: Codable, Equatable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// A study of the local database chosen for backup.
public struct BackupStudy: Sendable, Hashable, Identifiable {
    public var studyInstanceUID: String
    public var studyDescription: String?
    public var studyDate: Date?
    /// The number of images the database reports, for display only.
    public var imageCount: Int
    /// When it was added to the database, which tells an exam from the copy of
    /// it that has the same UIDs.
    public var dateAdded: Date?

    public var id: String { studyInstanceUID }

    public init(studyInstanceUID: String, studyDescription: String? = nil, studyDate: Date? = nil, imageCount: Int = 0,
                dateAdded: Date? = nil) {
        self.studyInstanceUID = studyInstanceUID
        self.studyDescription = studyDescription
        self.studyDate = studyDate
        self.imageCount = imageCount
        self.dateAdded = dateAdded
    }
}

/// A series of a local study and how many of its instances can be sent
/// (instances whose file is in the database).
public struct LocalSeries: Sendable, Hashable {
    public var seriesInstanceUID: String
    public var instanceCount: Int

    public init(seriesInstanceUID: String, instanceCount: Int) {
        self.seriesInstanceUID = seriesInstanceUID
        self.instanceCount = instanceCount
    }
}

/// What the local database holds of a study, read when the study is processed.
public struct LocalStudyContents: Sendable, Hashable {
    public var studyInstanceUID: String
    public var series: [LocalSeries]
    public var files: [InstanceFile] = []
    /// The other studies of the run with this UID whose files are not here.
    public var leftOut: [BackupStudy] = []

    public init(studyInstanceUID: String, series: [LocalSeries]) {
        self.studyInstanceUID = studyInstanceUID
        self.series = series
    }

    /// The studies of the run with one UID, as the one study the destination
    /// has for it. The parts of an exam that came with different patient names
    /// have different instances, and go together. The destination keeps one
    /// file per SOP Instance UID: a study with other files for instances of
    /// those before it, as an exam and its anonymized copy with the UIDs kept,
    /// is left out whole. Reads files, to compare them.
    public init(joining studies: [(study: BackupStudy, contents: LocalStudyContents)]) {
        self = studies.first?.contents ?? LocalStudyContents(studyInstanceUID: "", series: [])
        guard studies.count > 1 else { return }
        var taken = Dictionary(files.map { ($0.sop, $0) }) { first, _ in first }
        for (study, contents) in studies.dropFirst() {
            if contents.files.contains(where: { file in taken[file.sop].map { !$0.isSameInstance(as: file) } ?? false }) {
                leftOut.append(study)
                continue
            }
            files += contents.files.filter { taken[$0.sop] == nil }
            let known = Set(series.map(\.seriesInstanceUID))
            series += contents.series.filter { !known.contains($0.seriesInstanceUID) }
            for file in contents.files where taken[file.sop] == nil { taken[file.sop] = file }
        }
        let instances = Dictionary(grouping: files, by: \.series).mapValues { Set($0.map(\.sop)).count }
        series = series.map { LocalSeries(seriesInstanceUID: $0.seriesInstanceUID, instanceCount: instances[$0.seriesInstanceUID] ?? 0) }
    }

    public var instanceCount: Int {
        series.reduce(0) { $0 + $1.instanceCount }
    }
}

private extension InstanceFile {
    /// Whether the destination would keep the same thing for either file.
    func isSameInstance(as other: InstanceFile) -> Bool {
        sop == other.sop && series == other.series
            && (url == other.url || FileManager.default.contentsEqual(atPath: url.path, andPath: other.url.path))
    }
}

/// A DICOM node configured in IsiX's Locations.
public struct BackupDestination: Sendable, Hashable, Identifiable {
    /// The node's identifier, `AETITLE@host:port`.
    public var id: String
    public var name: String
    public var aeTitle: String
    public var host: String
    public var port: Int
    public var acceptsSend: Bool
    public var acceptsQuery: Bool

    public init(id: String, name: String, aeTitle: String, host: String, port: Int, acceptsSend: Bool, acceptsQuery: Bool) {
        self.id = id
        self.name = name
        self.aeTitle = aeTitle
        self.host = host
        self.port = port
        self.acceptsSend = acceptsSend
        self.acceptsQuery = acceptsQuery
    }

    /// `Name (AE@host:port)`, or the identifier alone when the node has no name.
    public var displayName: String {
        name.isEmpty || name == id ? id : "\(name) (\(id))"
    }
}

/// One answer of a C-FIND: the attributes the node returned, by DICOM keyword.
public typealias QueryMatch = [String: String]

/// What to send: whole studies or some of their series.
public struct SendRequest: Sendable, Hashable {
    public var studyInstanceUIDs: [String]
    public var seriesInstanceUIDs: [String]
    public var files: [URL] = []

    public init(studyInstanceUIDs: [String] = [], seriesInstanceUIDs: [String] = []) {
        self.studyInstanceUIDs = studyInstanceUIDs
        self.seriesInstanceUIDs = seriesInstanceUIDs
    }

    public var isEmpty: Bool {
        studyInstanceUIDs.isEmpty && seriesInstanceUIDs.isEmpty && files.isEmpty
    }
}

/// How a send went: files sent, files that failed, and why.
public struct SendOutcome: Sendable, Hashable {
    public var sent: Int
    public var failed: Int
    public var failureReason: String?

    public init(sent: Int, failed: Int, failureReason: String? = nil) {
        self.sent = sent
        self.failed = failed
        self.failureReason = failureReason
    }
}
