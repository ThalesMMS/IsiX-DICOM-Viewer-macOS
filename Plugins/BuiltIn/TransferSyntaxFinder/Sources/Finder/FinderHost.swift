import Foundation

// What the finder needs from the application it runs in. The window and the engine in this
// folder talk only to these types; Sources/IsiX implements them with IsiXPluginKit (the
// .isixplugin, the build that matters), Sources/Plugin with the legacy Horos plugin interface.

/// The local database as one search sees it: the studies in scope when it started.
protocol FinderSession: AnyObject {
    /// The folder of the database's files: replacement refuses files outside it. Empty when the
    /// host does not let a plugin replace files.
    var dataDirectory: String { get }
    var databaseIdentifier: String { get }
    var readOnly: Bool { get }
    /// Whether the session still names the database the host shows.
    func isCurrent() -> Bool
    /// The same database, limited to these StudyInstanceUIDs (to complete a sampled search).
    func restrictedSession(toStudies studyUIDs: [String]) -> FinderSession
    /// Main thread only. Adds the studies still in the database to a new regular album, with a
    /// name made unique. Returns `["name": String, "studies": NSNumber]`, the count actually added.
    func createAlbum(named name: String, studyUIDs: [String]) throws -> [String: Any]
    /// Off the main thread. Calls `visitor` for each image file in scope with `path`, `studyUID`,
    /// `patient`, `patientID`, `description`, `modality`, `date` and `owned` (whether the file lies
    /// in the database's own folder); `sampled` visits only the first image of each series.
    func enumerateImages(sampled: Bool, visitor: @escaping ([String: Any]) -> Void,
                         cancelled: @escaping () -> Bool) throws
}

/// The host's compression, for hosts that give a plugin one.
protocol FinderCodec {
    func isAvailable() -> Bool
    /// `["codec": n, "quality": n]` from the host's compression settings.
    func policy(modality: String, resolution: Int32) throws -> [String: NSNumber]
    /// Converts the files in place, as one batch.
    func convert(paths: [String], compress: Bool) throws
}

struct FinderHost {
    /// The application's name, for the window and its messages.
    let name: String
    /// Main thread only: the session for the whole local database, or for the studies selected
    /// in the database window.
    let capture: (_ selectedStudies: Bool) throws -> FinderSession
    /// Nil when the host gives plugins no compression: the window offers search, albums, CSV and
    /// the Finder, and hides compression.
    let codec: FinderCodec?
}
