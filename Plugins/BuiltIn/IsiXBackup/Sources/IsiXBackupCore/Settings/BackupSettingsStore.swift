import Foundation

/// Reads and writes `BackupSettings` as a JSON file of the plugin's own.
public struct BackupSettingsStore: Sendable {
    public enum StoreError: Error, Equatable {
        /// The file exists but is not settings this plugin can read.
        case unreadable(String)
    }

    /// The settings read, and where an unreadable file was moved, if one was.
    public struct LoadResult: Sendable, Equatable {
        public var settings: BackupSettings
        /// The unreadable settings file, kept under this name for inspection.
        public var preservedUnreadableFile: URL?
    }

    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// The stored settings; the defaults when nothing was stored yet.
    public func load() throws -> BackupSettings {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return BackupSettings()
        }
        do {
            return try JSONDecoder().decode(BackupSettings.self, from: data)
        } catch {
            throw StoreError.unreadable(String(describing: error))
        }
    }

    /// The stored settings. A file that cannot be read is not lost or silently
    /// replaced: it is renamed `settings.unreadable-<date>.json`, the defaults
    /// are returned, and the result says where the file went so the user can
    /// be told.
    public func loadRecoveringUnreadableFile(now: Date = Date(), fileManager: FileManager = .default) throws -> LoadResult {
        do {
            return LoadResult(settings: try load(), preservedUnreadableFile: nil)
        } catch StoreError.unreadable {
            let preserved = UnreadableFile.preservedURL(for: fileURL, now: now)
            try? fileManager.removeItem(at: preserved)
            try fileManager.moveItem(at: fileURL, to: preserved)
            return LoadResult(settings: BackupSettings(), preservedUnreadableFile: preserved)
        }
    }

    /// Replaces the stored settings in one atomic write.
    public func save(_ settings: BackupSettings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try PluginStorage.writePrivately(encoder.encode(settings), to: fileURL)
    }
}
