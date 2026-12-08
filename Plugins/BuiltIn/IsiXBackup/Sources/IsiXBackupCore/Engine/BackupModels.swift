import Foundation

/// A study of the local database chosen for backup.
public struct BackupStudy: Sendable, Hashable, Identifiable {
    public var studyInstanceUID: String
    public var studyDescription: String?
    public var studyDate: Date?
    /// The number of images the database reports, for display only.
    public var imageCount: Int

    public var id: String { studyInstanceUID }

    public init(studyInstanceUID: String, studyDescription: String? = nil, studyDate: Date? = nil, imageCount: Int = 0) {
        self.studyInstanceUID = studyInstanceUID
        self.studyDescription = studyDescription
        self.studyDate = studyDate
        self.imageCount = imageCount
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

    public init(studyInstanceUID: String, series: [LocalSeries]) {
        self.studyInstanceUID = studyInstanceUID
        self.series = series
    }

    public var instanceCount: Int {
        series.reduce(0) { $0 + $1.instanceCount }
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

    public init(studyInstanceUIDs: [String] = [], seriesInstanceUIDs: [String] = []) {
        self.studyInstanceUIDs = studyInstanceUIDs
        self.seriesInstanceUIDs = seriesInstanceUIDs
    }

    public var isEmpty: Bool {
        studyInstanceUIDs.isEmpty && seriesInstanceUIDs.isEmpty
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
