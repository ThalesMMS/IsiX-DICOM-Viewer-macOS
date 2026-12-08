import Foundation

/// Reads and writes `BackupHistory` as JSON in the plugin's folder.
public struct BackupHistoryStore: Sendable {
    public struct LoadResult: Sendable, Equatable {
        public var history: BackupHistory
        /// The unreadable history file, kept under this name for inspection.
        public var preservedUnreadableFile: URL?
    }

    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// The stored history; an empty one when nothing was stored yet. A file
    /// that cannot be decoded is renamed `history.unreadable-<date>.json` and
    /// an empty history is returned, with where the file went.
    public func load(now: Date = Date(), fileManager: FileManager = .default) throws -> LoadResult {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return LoadResult(history: BackupHistory(), preservedUnreadableFile: nil)
        }
        do {
            return LoadResult(history: try Self.decoder.decode(BackupHistory.self, from: data), preservedUnreadableFile: nil)
        } catch {
            let preserved = UnreadableFile.preservedURL(for: fileURL, now: now)
            try? fileManager.removeItem(at: preserved)
            try fileManager.moveItem(at: fileURL, to: preserved)
            return LoadResult(history: BackupHistory(), preservedUnreadableFile: preserved)
        }
    }

    /// Replaces the stored history in one atomic write.
    public func save(_ history: BackupHistory) throws {
        try PluginStorage.writePrivately(Self.encoder.encode(history), to: fileURL)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Names for files the plugin could not read and keeps aside.
enum UnreadableFile {
    /// `<name>.unreadable-<UTC date and time>.<extension>` beside `url`.
    static func preservedURL(for url: URL, now: Date) -> URL {
        let stamp = now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)
            .dateSeparator(.dash).timeSeparator(.omitted))
        let base = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent().appendingPathComponent("\(base).unreadable-\(stamp).\(url.pathExtension)")
    }
}
