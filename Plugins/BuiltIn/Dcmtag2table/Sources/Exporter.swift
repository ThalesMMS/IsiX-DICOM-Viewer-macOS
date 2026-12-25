//
// Exporter.swift
// dcmtag2table
//
// Runs the export off the main actor: finds one file per series, reads its header,
// writes the CSV to the file the user chose and returns the message to show.
//
// Thales Matheus Mendonca Santos - January 2026
//

import Foundation
import IsiXPluginKit
import os

struct Exporter: Sendable {
    /// The series to export.
    let source: SeriesFiles
    /// The file the user chose in the save panel; nothing else is written.
    let destination: URL
    let log: Logger

    /// The name the save panel proposes: the export's date and time, as the
    /// former pipeline named its files.
    static func defaultFileName(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return "dcmtag2table_\(formatter.string(from: date)).csv"
    }

    /// What the user is told at the end.
    struct Report: Sendable {
        var message: String
        /// Whether a series asked for has no row.
        var isIncomplete: Bool
    }

    /// Runs the export and returns the message for the user. Throws
    /// `CancellationError` when the task was cancelled.
    func run(progress: IsiXTaskProgress) async throws -> Report {
        let found = try await source.collect(progress: progress)
        let files = found.files
        let total = files.count
        let export = try TagTable.export(files: files.map(\.path),
                                         shouldStop: { progress.isCancelled || Task.isCancelled },
                                         progress: { done in
                                             progress.report(0.5 + Double(done) / Double(max(total, 1)) / 2, message: "Reading \(done) of \(total) series…")
                                         })
        for path in export.missing {
            log.notice("Missing file: \(path, privacy: .private)")
        }
        for path in export.unreadable {
            log.notice("Skipping non-DICOM or unreadable: \(path, privacy: .private)")
        }
        do {
            try Data(export.csv.utf8).write(to: destination, options: .atomic)
        } catch {
            throw ExportError("Unable to write \(destination.path): \(error.localizedDescription)")
        }
        log.notice("CSV written with \(export.rowCount) rows.")
        progress.report(1, message: "Done")
        func series(_ paths: [String]) -> [String] {
            let paths = Set(paths)
            return files.filter { paths.contains($0.path) }.map(\.seriesInstanceUID)
        }
        return report(rowCount: export.rowCount, leftOut: [("with no file in the database", found.withoutFile),
                                                           ("with a missing file", series(export.missing)),
                                                           ("with a file that could not be read", series(export.unreadable))])
    }

    /// The message: where the table is and its rows and, when series were left
    /// out, how many for each reason and the first of their Series Instance UIDs.
    func report(rowCount: Int, leftOut: [(reason: String, series: [String])]) -> Report {
        let message = "CSV generated at:\n\(destination.path)\nRows: \(rowCount)"
        let leftOut = leftOut.filter { !$0.series.isEmpty }
        let series = leftOut.flatMap(\.series)
        guard !series.isEmpty else { return Report(message: message, isIncomplete: false) }
        let reasons = leftOut.map { "\($0.series.count) \($0.reason)" }.joined(separator: ", ")
        let shown = series.prefix(5) + (series.count > 5 ? ["and \(series.count - 5) more"] : [])
        return Report(message: message + "\n\n\(series.count) series \(series.count == 1 ? "was" : "were") left out: \(reasons).\n"
                               + shown.joined(separator: "\n"), isIncomplete: true)
    }
}
