import Foundation

/// The folder where the plugin keeps its own files: settings and history.
///
/// `~/Library/Application Support/IsiXBackup/`. The plugin never writes into
/// the application's preferences, and never falls back to a temporary folder:
/// if its folder cannot be made private, it keeps nothing on disk and says so.
///
/// The history holds Study Instance UIDs and dates, which identify patients'
/// studies, so the folder is private to the user (`0700`) and its files are
/// readable by the user only (`0600`), also on shared workstations.
public struct PluginStorage: Sendable {
    public static let folderName = "IsiXBackup"
    public static let directoryPermissions: Int16 = 0o700
    public static let filePermissions: Int16 = 0o600

    public enum StorageError: Error, Equatable, LocalizedError {
        /// The folder's path is a symbolic link or not a folder.
        case notAPrivateFolder(String)

        public var errorDescription: String? {
            switch self {
            case .notAPrivateFolder(let path): L10n.format("storage.notAPrivateFolder", path)
            }
        }
    }

    public let directory: URL

    /// The storage in `directory`, which `prepare` has made private.
    public init(directory: URL) {
        self.directory = directory
    }

    /// The plugin's folder in the user's Application Support, created or made private.
    public static func userApplicationSupport(fileManager: FileManager = .default) throws -> PluginStorage {
        let base = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return try prepare(directory: base.appendingPathComponent(folderName, isDirectory: true), fileManager: fileManager)
    }

    /// Creates `directory` with permissions `0700`, or brings an existing one
    /// (and the files in it) back to `0700`/`0600`. Refuses a symbolic link or
    /// a file in its place.
    public static func prepare(directory: URL, fileManager: FileManager = .default, repairFiles: Bool = true) throws -> PluginStorage {
        let path = directory.path
        if let attributes = try? fileManager.attributesOfItem(atPath: path) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw StorageError.notAPrivateFolder(path)
            }
        } else {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: directoryPermissions])
        }
        try fileManager.setAttributes([.posixPermissions: directoryPermissions], ofItemAtPath: path)
        // The compressed store can have millions of files. Its writer already sets 0600.
        guard repairFiles else { return PluginStorage(directory: directory) }
        for name in try fileManager.contentsOfDirectory(atPath: path) {
            let file = (path as NSString).appendingPathComponent(name)
            if (try? fileManager.attributesOfItem(atPath: file))?[.type] as? FileAttributeType == .typeRegular {
                try fileManager.setAttributes([.posixPermissions: filePermissions], ofItemAtPath: file)
            }
        }
        return PluginStorage(directory: directory)
    }

    public var settingsURL: URL {
        directory.appendingPathComponent("settings.json", isDirectory: false)
    }

    public var historyURL: URL {
        directory.appendingPathComponent("history.json", isDirectory: false)
    }

    /// Writes `data` to `url` in one atomic replacement, readable by the user only.
    public static func writePrivately(_ data: Data, to url: URL, fileManager: FileManager = .default) throws {
        try data.write(to: url, options: [.atomic])
        try fileManager.setAttributes([.posixPermissions: filePermissions], ofItemAtPath: url.path)
    }
}
