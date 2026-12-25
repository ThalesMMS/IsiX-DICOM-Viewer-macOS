//
// Dcmtag2tablePlugin.swift
// dcmtag2table
//
// IsiX DICOM Viewer plugin (plugin API 1) that exports DICOM tags
// (one row per series) to a CSV file the user chooses.
//
// Thales Matheus Mendonca Santos - January 2026
//

//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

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

    /// Notes what is selected and asks where to save the CSV; the database is
    /// read after that, in the export's task. An error thrown here is shown to
    /// the user by the application.
    private func startExport(_ invocation: IsiXCommandInvocation) throws {
        guard let context else { return }
        if let exportTask, !exportTask.isFinished {
            throw ExportError("An export is already running.")
        }

        let database = try context.database().pinned()
        let source = SeriesFiles(database: database, selection: try database.selection(), log: log)
        let panel = NSSavePanel()
        panel.title = Self.title
        panel.nameFieldStringValue = Exporter.defaultFileName()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        resultWindow = invocation.parentWindow
        if let window = resultWindow, window.isVisible, window.attachedSheet == nil {
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                MainActor.assumeIsolated { self?.export(source, to: url) }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            export(source, to: url)
        }
    }

    /// Finds the files, reads their headers and writes the CSV in a task, then
    /// shows the result.
    private func export(_ source: SeriesFiles, to destination: URL) {
        guard let context else { return }
        if let exportTask, !exportTask.isFinished {
            presentResult("An export is already running.")
            return
        }
        let exporter = Exporter(source: source, destination: destination, log: log)
        do {
            exportTask = try context.startTask(named: "dcmtag2table export") { [weak self] progress in
                let report: Exporter.Report
                do {
                    report = try await exporter.run(progress: progress)
                } catch is CancellationError {
                    return
                } catch {
                    report = Exporter.Report(message: error.localizedDescription, isIncomplete: false)
                }
                await MainActor.run { self?.presentResult(report.message, isIncomplete: report.isIncomplete) }
            }
        } catch {
            presentResult(error.localizedDescription)
        }
    }

    /// Shows the result in a sheet of the database window, or in an alert of its
    /// own when that window is closed, minimized or has a sheet already.
    private func presentResult(_ message: String, isIncomplete: Bool = false) {
        onMainRunLoop { [weak self] in
            let alert = NSAlert()
            alert.messageText = Self.title
            alert.informativeText = message
            alert.alertStyle = isIncomplete ? .warning : .informational
            if let window = self?.resultWindow, window.isVisible, window.attachedSheet == nil {
                alert.beginSheetModal(for: window)
            } else {
                alert.runModal()
            }
        }
    }
}

/// Runs `body` from the main run loop, not from the main queue or a main-actor
/// task: a modal opened inside a block of either serves neither, and what waits
/// for them in the application would stop until someone answers.
private func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
        MainActor.assumeIsolated(body)
    }
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

struct ExportError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
