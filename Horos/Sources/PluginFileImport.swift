//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import IsiXContracts

/// The files a plugin imports: copied into the data folder of `database` under
/// new names, then indexed there. The plugin's files are only read.
///
/// `@unchecked Sendable`, as `MediaImportJob`: only the reference to the
/// database goes to the thread that runs it.
struct PluginFileImport: @unchecked Sendable {
    struct Failure: Sendable {
        let file: URL
        let reason: String
    }

    struct Outcome: Sendable {
        var imported: [URL] = []
        var failures: [Failure] = []
        var images: [NSManagedObjectID] = []
    }

    private struct Copies {
        var paths: [String] = []
        var sources: [String: URL] = [:]
        var failures: [Failure] = []
    }

    let database: DicomDatabase
    let ingest: DatabaseIngest

    /// On the calling thread, in the context of `database`.
    func runNow(_ urls: [URL]) -> Outcome {
        guard let copies = copy(urls) else { return Outcome() }
        let images = copies.paths.isEmpty ? [] : ingest.index(copies.paths, preset: .plugin, in: database) ?? []
        return outcome(of: copies, images: images, indexed: Self.paths(of: images, in: database))
    }

    /// The same on a thread of its own, in a context of its own, so that the
    /// caller waits and holds nothing up. Cancelling the task, or quitting,
    /// throws CancellationError and leaves no copy that is not indexed.
    func run(_ urls: [URL]) async throws -> Outcome {
        try await ActivityThread.runUnlisted(name: "Import of a plugin") { Result { try admitted(urls) } }.get()
    }

    private func admitted(_ urls: [URL]) throws -> Outcome {
        var outcome: Outcome?
        if let exception = HorosObjCException.caught({ outcome = ingest.whileAdmitted { copyAndIndex(urls) } ?? nil }) {
            // What the index has of the copies is not known: they stay, for Find Unindexed Files.
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                          userInfo: [NSLocalizedDescriptionKey: exception.reason ?? exception.name.rawValue])
        }
        guard let outcome else { throw CancellationError() }
        return outcome
    }

    /// Nil once the thread is cancelled. The images indexed before that stay.
    private func copyAndIndex(_ urls: [URL]) -> Outcome? {
        guard let copies = copy(urls) else { return nil }
        // Read where they were indexed: the context of `database` may not have
        // the changes yet, and would give an image the file it had before.
        var indexed = Set<String>()
        let images = copies.paths.isEmpty ? [] : ingest.indexOnOwnContext(copies.paths, preset: .plugin, of: database) { worker, images in
            indexed = Self.paths(of: images ?? [], in: worker)
        } ?? []
        let outcome = outcome(of: copies, images: images, indexed: indexed)
        return Thread.current.isCancelled ? nil : outcome
    }

    /// Nil, with the copies removed, once the thread is cancelled.
    private func copy(_ urls: [URL]) -> Copies? {
        var copies = Copies()
        for url in urls where !Thread.current.isCancelled {
            guard let destination = database.uniquePathForNewDataFile(withExtension: "dcm") else {
                copies.failures.append(Failure(file: url, reason: "The database has no room for a new file."))
                continue
            }
            do {
                try FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: destination))
                copies.paths.append(destination)
                copies.sources[destination] = url
            } catch {
                copies.failures.append(Failure(file: url, reason: error.localizedDescription))
            }
        }
        guard !Thread.current.isCancelled else {
            for path in copies.paths { try? FileManager.default.removeItem(atPath: path) }
            return nil
        }
        return copies
    }

    /// The files of the images, in the context of `database`, whose queue the caller is on.
    private static func paths(of images: [Any], in database: DicomDatabase) -> Set<String> {
        Set(images.compactMap { ($0 as? NSManagedObjectID).flatMap { database.object(withID: $0) as? DicomImage }?.completePath() })
    }

    /// What became of each file, with the copies that no image has removed.
    private func outcome(of copies: Copies, images: [Any], indexed: Set<String>) -> Outcome {
        var outcome = Outcome(failures: copies.failures, images: images.compactMap { $0 as? NSManagedObjectID })
        for path in copies.paths {
            guard let source = copies.sources[path] else { continue }
            if indexed.contains(path) {
                outcome.imported.append(source)
            } else {
                outcome.failures.append(Failure(file: source, reason: "The file was not indexed: it is not a DICOM file the database accepts."))
                try? FileManager.default.removeItem(atPath: path)
            }
        }
        return outcome
    }
}
