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
import IsiXPluginKit

/// One series of colour images, written and imported a batch at a time: the
/// pixels of a folder of photographs do not fit in memory together. The files
/// of every batch have the same series and the images are numbered through.
struct BatchedSeries {
    /// The most pixels one batch holds; a larger image is a batch by itself.
    private static let batchBytes = 256 << 20

    let study: IsiXStudy
    let name: String
    let database: IsiXDatabase
    private(set) var written = 0
    private(set) var imported = 0
    private(set) var failures: [IsiXImportResult.Failure] = []
    /// Of the series the database imported the files into.
    private(set) var seriesInstanceUIDs: [String] = []
    private let seriesInstanceUID: String
    private let seriesNumber: Int
    private var batch: [IsiXPixelData] = []
    private var bytes = 0

    init(name: String, study: IsiXStudy, database: IsiXDatabase) {
        self.name = name
        self.study = study
        self.database = database
        // A UUID as a UID (ISO/IEC 9834-8).
        let value = withUnsafeBytes(of: UUID().uuid) { UInt128(bigEndian: $0.loadUnaligned(as: UInt128.self)) }
        seriesInstanceUID = "2.25.\(value)"
        // The number the application gives a series that asks for none: it is
        // of the time of each request, and the database splits by number.
        let now = Calendar.current.dateComponents([.minute, .second], from: Date())
        seriesNumber = 86532 + (now.minute ?? 0) + (now.second ?? 0)
    }

    /// Adds an image, once the batch it does not fit in is in the database.
    mutating func add(_ pixels: IsiXPixelBuffer<UInt8>) async throws {
        if bytes + pixels.samples.count > Self.batchBytes { try await flush() }
        batch.append(.rgba8(pixels))
        bytes += pixels.samples.count
    }

    /// Writes and imports the images added since the last time.
    mutating func flush() async throws {
        guard !batch.isEmpty else { return }
        var request = IsiXDerivedSeriesRequest(studyInstanceUID: study.studyInstanceUID, seriesDescription: name, images: batch)
        request.seriesInstanceUID = seriesInstanceUID
        request.seriesNumber = seriesNumber
        request.firstInstanceNumber = written + 1
        batch = []
        bytes = 0
        let files = try await database.writeDerivedSeries(request)
        // The written files are the plugin's; the database keeps its own copies.
        defer {
            if let folder = files.first?.deletingLastPathComponent() { try? FileManager.default.removeItem(at: folder) }
        }
        let result = try await database.importFiles(at: files)
        written += files.count
        imported += result.importedFiles.count
        failures += result.failures
        seriesInstanceUIDs += result.seriesInstanceUIDs.filter { !seriesInstanceUIDs.contains($0) }
    }
}
