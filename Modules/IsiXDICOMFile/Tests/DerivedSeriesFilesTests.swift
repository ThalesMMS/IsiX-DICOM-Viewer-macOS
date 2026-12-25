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
import Testing
@testable import IsiXDICOMFile

/// A derived series written while its caller waits: the main actor works on,
/// and a write that does not end leaves nothing.
@MainActor @Suite struct DerivedSeriesFilesTests {
    private struct Refused: Error {}

    private let parent = FileManager.default.temporaryDirectory.appendingPathComponent("derived-files-\(UUID().uuidString)", isDirectory: true)

    private func left() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? [] }

    private func file(_ index: Int, _ folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("image-\(index).dcm")
        try Data([UInt8(index)]).write(to: url)
        return url
    }

    @Test func theMainActorWorksBetweenTheImages() async throws {
        defer { try? FileManager.default.removeItem(at: parent) }
        var turns = 0, seen: [Int] = []
        let other = Task { @MainActor in
            while !Task.isCancelled { turns += 1; await Task.yield() }
        }
        let files = try await DerivedSeriesFiles.writeInTurns(40, in: parent) { index, folder in
            seen.append(turns)
            return try file(index, folder)
        }
        other.cancel()
        #expect(Set(seen).count > 30, "the other work ran between \(Set(seen).count) of 40 images")
        let same = try DerivedSeriesFiles.write(40, in: parent, image: file)
        #expect(files.map(\.lastPathComponent) == same.map(\.lastPathComponent) && files.count == 40)
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } && left().count == 2)
    }

    @Test func aCancelledWriteLeavesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: parent) }
        for last in [3, 9] {
            var written = 0
            var task: Task<[URL], any Error>?
            task = Task { @MainActor in
                try await DerivedSeriesFiles.writeInTurns(10, in: parent) { index, folder in
                    written += 1
                    if index == last { task?.cancel() }
                    return try file(index, folder)
                }
            }
            await #expect(throws: CancellationError.self) { try await task?.value }
            #expect(written == last + 1 && left().isEmpty)
        }
    }

    @Test func aFailedWriteLeavesNothing() async {
        defer { try? FileManager.default.removeItem(at: parent) }
        func image(_ index: Int, _ folder: URL) throws -> URL {
            guard index < 2 else { throw Refused() }
            return try file(index, folder)
        }
        #expect(throws: Refused.self) { try DerivedSeriesFiles.write(4, in: parent, image: image) }
        await #expect(throws: Refused.self) { try await DerivedSeriesFiles.writeInTurns(4, in: parent, image: image) }
        #expect(left().isEmpty)
    }
}
