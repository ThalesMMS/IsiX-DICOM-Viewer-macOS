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
import os

/// The series an export reads and one file of each: the selected studies and
/// series of the database window, or every series of the database when nothing
/// was selected.
struct SeriesFiles: Sendable {
    /// Held to the database the command ran on: another one selected in Sources
    /// while the export reads makes it fail rather than mix the two.
    let database: IsiXDatabase
    /// What was selected when the command ran.
    let selection: IsiXDatabaseSelection
    let log: Logger

    /// What the database has of the series asked for.
    struct Found: Sendable {
        /// One file per series.
        var files: [(path: String, seriesInstanceUID: String)] = []
        /// The Series Instance UIDs of the series with no file, which no row can show.
        var withoutFile: [String] = []
    }

    /// One file per series, its first image's. The database is read on the main
    /// actor, one study's list of series or one series' images at a time, so the
    /// application answers in between however large the database is. Reports the
    /// first half of the task's progress; throws `CancellationError` when the
    /// task was cancelled.
    func collect(progress: IsiXTaskProgress) async throws -> Found {
        func stopIfCancelled() throws {
            if progress.isCancelled || Task.isCancelled { throw CancellationError() }
        }
        progress.report(0, message: "Listing the series…")
        var seriesList: [IsiXSeries] = []
        if selection.studies.isEmpty && selection.series.isEmpty {
            log.notice("No selection in the database window, exporting the entire database...")
            try stopIfCancelled()
            for study in try await database.studies(matching: IsiXStudyQuery()) {
                try stopIfCancelled()
                seriesList += try await series(of: study)
            }
        } else {
            log.notice("Processing \(selection.studies.count) selected study(ies) and \(selection.series.count) series...")
            for study in selection.studies {
                try stopIfCancelled()
                seriesList += try await series(of: study)
            }
            seriesList += selection.series
        }
        // By record: an exam and its anonymized copy may have the same UIDs,
        // and a row must not show the patient of the other one.
        var processedSeries = Set<AnyHashable>()
        seriesList = seriesList.filter {
            processedSeries.insert($0.databaseID.map(AnyHashable.init) ?? AnyHashable($0.seriesInstanceUID)).inserted
        }

        var found = Found()
        for (index, series) in seriesList.enumerated() {
            try stopIfCancelled()
            progress.report(Double(index) / Double(seriesList.count) / 2,
                            message: "Finding the file of series \(index + 1) of \(seriesList.count)…")
            if let file = try await firstFile(of: series) {
                found.files.append((file, series.seriesInstanceUID))
            } else {
                found.withoutFile.append(series.seriesInstanceUID)
            }
        }
        try stopIfCancelled()

        if !found.withoutFile.isEmpty {
            log.notice("Skipped \(found.withoutFile.count) series with no images or invalid paths.")
        }
        if found.files.isEmpty {
            throw ExportError("No valid series found to export. Please select studies or series in the database window.")
        }
        return found
    }

    /// None for a study deleted since the export began.
    @MainActor private func series(of study: IsiXStudy) throws -> [IsiXSeries] {
        do { return try database.series(of: study) } catch IsiXPluginError.notFound { return [] }
    }

    /// The first available file at the lowest instance number. Equal numbers
    /// retain the database order, including missing numbers. Nil when the series
    /// has none, or was deleted since the export began.
    @MainActor private func firstFile(of series: IsiXSeries) throws -> String? {
        do {
            return try database.images(of: series)
                .lazy.filter { $0.file != nil }.min { ($0.instanceNumber ?? .max) < ($1.instanceNumber ?? .max) }?.file?.path
        } catch IsiXPluginError.notFound {
            return nil
        }
    }
}
