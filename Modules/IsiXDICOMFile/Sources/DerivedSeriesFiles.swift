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

/// The files of a derived series, in a private folder of their own that stays
/// only when all of them are written.
public enum DerivedSeriesFiles {
    /// Writes `count` images one after the other, in order: `image` writes the
    /// one at an index in the folder it is given, and returns its file.
    public static func write(_ count: Int, in parent: URL = folder, image: (Int, URL) throws -> URL) throws -> [URL] {
        let folder = try newFolder(in: parent)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: folder) } }
        let files = try (0..<count).map { try image($0, folder) }
        completed = !files.isEmpty
        return files
    }

    /// `write` for a caller that waits without holding the main actor: other
    /// work of the main actor runs between two images, and cancelling the task
    /// throws CancellationError and leaves no file.
    @MainActor
    public static func writeInTurns(_ count: Int, in parent: URL = folder, image: @MainActor (Int, URL) throws -> URL) async throws -> [URL] {
        try Task.checkCancellation()
        let folder = try newFolder(in: parent)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: folder) } }
        var files: [URL] = []
        for index in 0..<count {
            files.append(try image(index, folder))
            await Task.yield()
            try Task.checkCancellation()
        }
        completed = !files.isEmpty
        return files
    }

    /// Where the folders of the series that plugins write are.
    public static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("IsiX Plugin Files", isDirectory: true)
    }

    private static func newFolder(in parent: URL) throws -> URL {
        let folder = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }
}
