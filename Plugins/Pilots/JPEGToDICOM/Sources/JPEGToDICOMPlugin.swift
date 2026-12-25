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
import Synchronization

/// JPEG to DICOM on the plugin API version 1: converts images, or folders of
/// images, into DICOM series of the study selected in the database window,
/// and imports them.
///
/// The study is the only one selected when the command is chosen: the panel
/// names it, and the images go to it whatever is selected later. The
/// application writes the DICOM files, copying the patient and study from that
/// study; the plugin imports them and removes its temporary copies. Each folder becomes a
/// series named after it; files chosen directly become one series. A series
/// that is large is written and imported in batches (`BatchedSeries`).
public final class JPEGToDICOMPlugin: NSObject, IsiXPlugin {
    private let log = Logger(subsystem: "org.isix.pilot.jpeg-to-dicom", category: "pilot")
    private let journal = Mutex<[String]>([])
    private var context: IsiXPluginContext?
    private var conversion: IsiXTask?

    public override nonisolated var description: String { journal.withLock { $0.joined(separator: "\n") } }

    public override init() {
        super.init()
    }

    struct Failure: Error, LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    public func activate(with context: IsiXPluginContext) throws {
        self.context = context
        try context.register(IsiXCommand(id: "jpeg-to-dicom", title: "JPEG to DICOM", placement: .database)) { [weak self] invocation in
            try self?.chooseFiles(parent: invocation.parentWindow)
        }
        note("activated \(context.info.identifier) \(context.info.version)")
    }

    public func deactivate() {
        conversion = nil
        context = nil
    }

    private func note(_ line: String) {
        journal.withLock { $0.append(line) }
        log.notice("JPEGToDICOM: \(line, privacy: .private)")
    }

    private func chooseFiles(parent: NSWindow?) throws {
        guard let context else { return }
        guard conversion == nil else { throw Failure(reason: "JPEG to DICOM is already converting.") }
        let database = try context.database().pinned()
        let study = try DestinationStudy.selected(in: database)
        let panel = NSOpenPanel()
        // The types before the folders: a panel given its types of file stops
        // taking folders, whatever it was told before, and its Open button
        // then stays off on every folder.
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.title = "JPEG to DICOM"
        panel.message = DestinationStudy.message(for: study)
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self, weak panel] response in
            guard response == .OK, let panel else { return }
            let urls = panel.urls
            // Gone before the conversion says anything: its alert is for the window behind.
            panel.orderOut(nil)
            self?.convert(urls, into: study, of: database)
        }
        if let parent {
            panel.beginSheetModal(for: parent, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    /// Converts the images at these paths, as if they had been chosen in the
    /// open panel: for scripts and checks that cannot use the panel. The study
    /// is the only one selected, as for the panel.
    @objc(convertFilesAtPaths:)
    public func convertFiles(atPaths paths: [String]) -> Bool {
        guard let context, conversion == nil else { return false }
        do {
            let database = try context.database().pinned()
            return convert(paths.map { URL(fileURLWithPath: $0) }, into: try DestinationStudy.selected(in: database), of: database)
        } catch {
            report(error)
            return false
        }
    }

    /// Converts into `study`, whatever is selected by now. `database` is held to
    /// the one that has it: another one selected in Sources ends the conversion.
    @discardableResult
    private func convert(_ urls: [URL], into study: IsiXStudy, of database: IsiXDatabase) -> Bool {
        guard let context, conversion == nil else { return false }
        let groups = RasterImage.series(for: urls)
        guard !groups.isEmpty else {
            report(Failure(reason: "There are no images among the chosen files."))
            return false
        }
        do {
            conversion = try context.startTask(named: "JPEG to DICOM") { [weak self] progress in
                var lines: [String] = []
                var failure: (any Error)?
                var refused: [IsiXImportResult.Failure] = []
                do {
                    let total = groups.reduce(0) { $0 + $1.files.count }
                    var done = 0
                    for group in groups {
                        var series = BatchedSeries(name: group.name, study: study, database: database)
                        do {
                            for file in group.files {
                                if progress.isCancelled { throw CancellationError() }
                                try await series.add(try RasterImage.pixels(of: file))
                                done += 1
                                progress.report(Double(done) / Double(total))
                            }
                            if progress.isCancelled { throw CancellationError() }
                            try await series.flush()
                        } catch {
                            refused += series.failures
                            // The batches before this one stay in the study: the user is told, unless it was the user who stopped.
                            guard series.imported > 0 else { throw error }
                            let part = "\(series.imported) of the \(group.files.count) images of \"\(group.name)\" were already added to the study."
                            lines.append("series stopped: " + part)
                            throw error is CancellationError ? error : Failure(reason: error.localizedDescription + " " + part)
                        }
                        lines.append("series \"\(group.name)\": \(series.written) images written, \(series.imported) imported "
                                     + "into study \(study.studyInstanceUID) series \(series.seriesInstanceUIDs.joined(separator: ",")) "
                                     + "failures \(series.failures.count)")
                        refused += series.failures
                    }
                } catch {
                    failure = error
                }
                if let first = refused.first {
                    let refusal = "The database did not accept \(refused.count) of the images. The first reason: \(first.reason)"
                    let stop = failure.flatMap { $0 is CancellationError ? nil : $0.localizedDescription + " " }
                    failure = Failure(reason: (stop ?? "") + refusal)
                }
                let report = lines
                let error = failure
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.conversion = nil
                    for line in report { self.note(line) }
                    if let error { self.report(error) }
                }
            }
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func report(_ error: any Error) {
        note("failed: \(error.localizedDescription)")
        guard !(error is CancellationError) else { return }
        // Without a running application (a test host) there is no one to tell.
        guard let application = NSApp, application.isRunning else { return }
        let message = error.localizedDescription
        onMainRunLoop {
            let alert = NSAlert()
            alert.messageText = "JPEG to DICOM"
            alert.informativeText = message
            if let window = application.keyWindow {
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
