//
// Exporter.swift
// dcmtag2table
//
// Runs the export off the main actor: reads the header of one file per series,
// writes the CSV to the file the user chose and returns the message to show.
//
// Thales Matheus Mendonca Santos - January 2026
//

import Foundation
import IsiXPluginKit
import os

struct Exporter: Sendable {
    /// One file per series.
    let files: [String]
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

    /// Runs the export and returns the message for the user. Throws
    /// `CancellationError` when the task was cancelled.
    func run(progress: IsiXTaskProgress) throws -> String {
        let total = files.count
        let export = try TagTable.export(files: files,
                                         shouldStop: { progress.isCancelled || Task.isCancelled },
                                         progress: { done in
                                             progress.report(Double(done) / Double(max(total, 1)), message: "Reading \(done) of \(total) series…")
                                         })
        for path in export.missing {
            log.notice("Missing file: \(path, privacy: .private)")
        }
        for path in export.unreadable {
            log.notice("Skipping non-DICOM or unreadable: \(path, privacy: .private)")
        }
        do {
            try Data(export.csv.utf8).write(to: destination)
        } catch {
            throw ExportError("Unable to write \(destination.path): \(error.localizedDescription)")
        }
        log.notice("CSV written with \(export.rowCount) rows.")
        progress.report(1, message: "Done")
        return "CSV generated at:\n\(destination.path)\nRows: \(export.rowCount)"
    }
}
