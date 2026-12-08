//
// Dcmtag2tablePlugin.swift
// dcmtag2table
//
// IsiX DICOM Viewer plugin (plugin API 1) that exports DICOM tags
// (one row per series) to a CSV file the user chooses.
//
// Thales Matheus Mendonca Santos - January 2026
//

import AppKit
import IsiXPluginKit
import os
import UniformTypeIdentifiers

/// The plugin's entry point. Info.plist names it as `Dcmtag2table.Dcmtag2tablePlugin`.
public final class Dcmtag2tablePlugin: IsiXPlugin {
    private static let title = "dcmtag2table"

    private var context: IsiXPluginContext?
    private var log = Logger(subsystem: "Dcmtag2table", category: "plugin")
    private var exportTask: IsiXTask?
    /// Where to show the result: the database window the command came from, not kept open by the plugin.
    private weak var resultWindow: NSWindow?

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        self.context = context
        log = Logger(subsystem: context.info.identifier, category: "plugin")
        try context.register(IsiXCommand(id: "dcmtag2table", title: Self.title, placement: .database)) { [weak self] invocation in
            try self?.startExport(invocation)
        }
        log.notice("dcmtag2table \(context.info.version, privacy: .public) loaded and ready.")
    }

    public func deactivate() {
        exportTask?.cancel()
        exportTask = nil
        context = nil
    }

    /// Collects the series to export on the main actor and asks where to save
    /// the CSV. An error thrown here is shown to the user by the application.
    private func startExport(_ invocation: IsiXCommandInvocation) throws {
        guard let context else { return }
        if let exportTask, !exportTask.isFinished {
            throw ExportError("An export is already running.")
        }

        let files = try seriesFiles(in: context.database())
        let panel = NSSavePanel()
        panel.title = Self.title
        panel.nameFieldStringValue = Exporter.defaultFileName()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        resultWindow = invocation.parentWindow
        if let window = resultWindow, window.isVisible, window.attachedSheet == nil {
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                MainActor.assumeIsolated { self?.export(files, to: url) }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            export(files, to: url)
        }
    }

    /// Reads the headers and writes the CSV in a task, then shows the result.
    private func export(_ files: [String], to destination: URL) {
        guard let context else { return }
        if let exportTask, !exportTask.isFinished {
            presentResult("An export is already running.")
            return
        }
        let exporter = Exporter(files: files, destination: destination, log: log)
        do {
            exportTask = try context.startTask(named: "dcmtag2table export") { [weak self] progress in
                let message: String
                do {
                    message = try exporter.run(progress: progress)
                } catch is CancellationError {
                    return
                } catch {
                    message = error.localizedDescription
                }
                await MainActor.run { self?.presentResult(message) }
            }
        } catch {
            presentResult(error.localizedDescription)
        }
    }

    /// One file per series (its first image's): the selected studies and series
    /// of the database window, or every series of the database when nothing is selected.
    private func seriesFiles(in database: IsiXDatabase) throws -> [String] {
        let selection = try database.selection()
        var seriesList: [IsiXSeries] = []
        if selection.studies.isEmpty && selection.series.isEmpty {
            log.notice("No selection in the database window, exporting the entire database...")
            for study in try database.studies(matching: IsiXStudyQuery()) {
                seriesList += try database.series(inStudy: study.studyInstanceUID)
            }
        } else {
            log.notice("Processing \(selection.studies.count) selected study(ies) and \(selection.series.count) series...")
            for study in selection.studies {
                seriesList += try database.series(inStudy: study.studyInstanceUID)
            }
            seriesList += selection.series
        }

        var files: [String] = []
        var processedSeriesUIDs = Set<String>()
        var skippedSeries = 0
        for series in seriesList where processedSeriesUIDs.insert(series.seriesInstanceUID).inserted {
            let images = try database.images(inSeries: series.seriesInstanceUID)
                .sorted { ($0.instanceNumber ?? .max) < ($1.instanceNumber ?? .max) }
            guard let file = images.lazy.compactMap(\.file).first else {
                skippedSeries += 1
                continue
            }
            files.append(file.path)
        }

        if skippedSeries > 0 {
            log.notice("Skipped \(skippedSeries) series with no images or invalid paths.")
        }
        if files.isEmpty {
            throw ExportError("No valid series found to export. Please select studies or series in the database window.")
        }
        return files
    }

    private func presentResult(_ message: String) {
        let alert = NSAlert()
        alert.messageText = Self.title
        alert.informativeText = message
        alert.alertStyle = .informational
        if let window = resultWindow, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

struct ExportError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
