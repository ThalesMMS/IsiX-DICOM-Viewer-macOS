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

/// Which studies a run backs up.
enum BackupScope {
    case allStudies
    case selectedStudies
}

/// Owns the settings, the window and the run in progress.
///
/// Everything here is on the main actor, as the kit's database and the window
/// are. A run works in a task of the kit (`startTask`), off the main actor; its
/// events come back through the engine's `AsyncStream`, consumed on the main
/// actor, so the window is only touched there.
@MainActor
final class BackupController {
    private struct ActiveRun {
        let engine: BackupEngine
        let task: IsiXTask
        let events: Task<Void, Never>
        let destinationNodeID: String
        let isScheduled: Bool
        let scope: BackupScope
        let fullDatabaseBackup: Bool
        let database: BackupSource
    }

    private let context: IsiXPluginContext
    private let log: Logger
    private let settingsStore: BackupSettingsStore?
    private(set) var settings: BackupSettings
    private let historyWriter: BackupHistoryWriter?
    private var history: BackupHistory
    /// Counts the histories given to the writer: the last one is the one kept.
    private var historyRevision = 0
    private var checkpoint = HistoryCheckpoint()
    private var scheduleTimer: Timer?
    /// Runs while an automatic backup whose time passed may be looked for.
    private var missedBackupTimer: Timer?
    private var clockObservers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    /// The planned time last tried: one that could not start is not tried again
    /// each time the Mac wakes.
    private var lastTriedRun: Date?
    /// The automatic backup started after its time, until the next run.
    private var lateBackup: (planned: Date, started: Date)?
    private var metricsTimer: Timer?
    private var lastCompletion = Date()
    private var destinations: [BackupDestination] = []
    private var destinationsProblem: String?
    private var windowController: BackupWindowController?
    private var activeRun: ActiveRun?
    private var progress: BackupProgress?
    private var status: String
    /// Something the user must know that is not about a run, such as settings
    /// that could not be read.
    private var notice: String?
    /// The last automatic backup that could not start, until it is made.
    private var refusal: ScheduledRefusal?
    /// The studies that failed in the current or the last run, as they finish.
    private var failures: [StudyResult] = []
    private var lastReport: BackupReport?
    private var lastDestinationName = ""

    init(context: IsiXPluginContext) {
        self.context = context
        log = Logger(subsystem: context.info.identifier, category: "backup")
        status = L10n.string("status.idle")

        var store: BackupSettingsStore?
        var loaded = BackupSettings()
        var historyWriter: BackupHistoryWriter?
        var history = BackupHistory()
        do {
            let storage = try PluginStorage.userApplicationSupport()
            let openedHistory = BackupHistoryStore(fileURL: storage.historyURL)
            historyWriter = BackupHistoryWriter(store: openedHistory)
            let historyResult = try openedHistory.load()
            history = historyResult.history
            if let preserved = historyResult.preservedUnreadableFile {
                log.error("The backup history could not be read; kept as \(preserved.path, privacy: .public), starting a new one")
                notice = L10n.format("notice.historyUnreadable", preserved.path)
            }
            let opened = BackupSettingsStore(fileURL: storage.settingsURL)
            store = opened
            let result = try opened.loadRecoveringUnreadableFile()
            loaded = result.settings
            if let preserved = result.preservedUnreadableFile {
                log.error("The backup settings could not be read; kept as \(preserved.path, privacy: .public), using the defaults")
                notice = L10n.format("notice.settingsUnreadable", preserved.path)
            }
        } catch {
            log.error("Could not open the backup settings; using the defaults: \(String(describing: error), privacy: .public)")
            notice = L10n.format("notice.settingsUnavailable", error.localizedDescription)
        }
        settingsStore = store
        settings = loaded
        self.historyWriter = historyWriter
        self.history = history
        // Set by an earlier version, which kept no time: counted from now on.
        if settings.schedule.isEnabled, settings.scheduleCover == nil { coverSchedule(until: Date()) }
        reschedule()
        followClock()
        lookForMissedBackup()
        // Saving the settings takes the notice away, and nobody has read it yet.
        let unread = notice
        tieSchedule(former: settings)
        notice = unread ?? notice
    }

    // MARK: the database

    /// The local database selected in Sources; nil while none is open.
    private func selectedDatabase() -> IsiXDatabaseInfo? {
        try? context.database().info()
    }

    /// Ties the automatic backup to the database selected now, when
    /// `BackupSettings.tieSchedule` says so.
    private func tieSchedule(former: BackupSettings) {
        guard let selected = selectedDatabase() else { return }
        update { $0.tieSchedule(to: BackupSource(selected), isDefault: selected.isDefault, former: former) }
    }

    /// The database the window names: that of the run, or the selected one.
    private var shownDatabase: String {
        activeRun?.database.name ?? selectedDatabase()?.name ?? L10n.string("window.noDatabase")
    }

    // MARK: window

    /// `asKey` false leaves the keyboard with the window the user works in.
    func showWindow(asKey isKey: Bool = true) {
        refreshDestinations()
        tieSchedule(former: settings)
        if windowController == nil {
            windowController = BackupWindowController(delegate: self)
        }
        render()
        updateMetrics()
        if isKey {
            windowController?.showWindow(nil)
            windowController?.window?.makeKeyAndOrderFront(nil)
        } else {
            windowController?.window?.orderFront(nil)
        }
    }

    private func render() {
        windowController?.render(BackupWindowState(
            database: shownDatabase,
            destinations: destinations,
            destinationsProblem: destinationsProblem,
            settings: settings,
            isRunning: activeRun != nil,
            isPaused: progress?.isPaused ?? false,
            fractionCompleted: progress?.fractionCompleted ?? 0,
            status: status,
            notice: shownNotice,
            failures: failures,
            canCopyReport: lastReport != nil,
            lastRun: settings.destinationNodeID.flatMap { history.lastRun(to: $0) },
            nextScheduledRun: scheduleTimer?.fireDate
        ))
    }

    /// The notice, and that of the automatic backup that could not start.
    private var shownNotice: String? {
        let refused = refusal.map { L10n.format("notice.scheduledNotStarted", $0.reason) }
        let late = lateBackup.map {
            L10n.format("notice.lateBackup", $0.planned.formatted(date: .abbreviated, time: .shortened),
                        $0.started.formatted(date: .abbreviated, time: .shortened))
        }
        let notices = [notice, refused, late].compactMap { $0 }
        return notices.isEmpty ? nil : notices.joined(separator: "\n")
    }

    private func refreshDestinations() {
        do {
            destinations = try context.network().nodes().filter(\.acceptsSend).map(BackupDestination.init)
            destinationsProblem = destinations.isEmpty ? L10n.string("window.noDestinations") : nil
        } catch {
            destinations = []
            destinationsProblem = error.localizedDescription
            log.error("Could not list the DICOM nodes: \(error.localizedDescription, privacy: .public)")
        }
        if settings.destinationNodeID == nil, let first = destinations.first {
            update { $0.destinationNodeID = first.id }
        }
    }

    private func update(_ change: (inout BackupSettings) -> Void) {
        var changed = settings
        change(&changed)
        guard changed != settings else { return }
        let scheduleChanged = changed.schedule != settings.schedule
        // A time that passed today, chosen now, was not missed.
        if scheduleChanged { changed.coverSchedule(until: Date()) }
        settings = changed
        if scheduleChanged { reschedule() }
        do {
            try settingsStore?.save(changed)
            if settingsStore != nil { (notice, refusal) = (nil, nil) }
        } catch {
            log.error("Could not save the backup settings: \(error.localizedDescription, privacy: .public)")
            notice = L10n.format("notice.settingsNotSaved", error.localizedDescription)
        }
    }

    // MARK: running

    /// Starts a run from a menu command; the window shows its progress.
    func startFromMenu(scope: BackupScope) throws {
        showWindow()
        try start(scope: scope)
    }

    func start(scope: BackupScope, scheduled: Bool = false) throws {
        guard activeRun == nil else { throw BackupSetupError.alreadyRunning }
        refreshDestinations()
        let destination = try BackupSetupError.validatedDestination(for: settings, among: destinations)

        // Held to the database selected now: selecting another one ends the run.
        let database = try context.database().pinned()
        let source = BackupSource(try database.info())
        // Also a run the user starts: an automatic backup of no database yet is
        // that of the application's own, and its refusal goes when it is tied.
        tieSchedule(former: settings)
        if scheduled {
            try BackupSetupError.validateSchedule(of: settings, selected: source)
        }
        let network = try context.network()
        let found: [IsiXStudy] = switch scope {
        case .allStudies: try database.studies(matching: IsiXStudyQuery())
        case .selectedStudies: try database.selectedStudies()
        }
        let catalog = KitBackupCatalog(database: database, studies: found)
        let studies = catalog.studies
        guard !studies.isEmpty else { throw BackupSetupError.noStudies }

        var configuration = BackupConfiguration(destinationNodeID: destination.id, settings: settings)
        configuration.databaseName = source.name
        configuration.latest = history.studies[destination.id] ?? [:]
        configuration.baseline = history.fullBackups[destination.id] ?? [:]
        if settings.compressedCopies {
            let storage = try PluginStorage.userApplicationSupport()
            let folder = storage.directory.appendingPathComponent("Compressed", isDirectory: true)
            configuration.archiveDirectory = try PluginStorage.prepare(directory: folder, repairFiles: false).directory
        }
        let engine = BackupEngine(
            catalog: catalog,
            transport: KitBackupTransport(network: network),
            configuration: configuration
        )
        let task = try context.startTask(named: L10n.string("task.name")) { [weak self] _ in
            let report = await engine.run(studies: studies)
            await self?.finish(report)
        }
        let taskProgress = task.progress
        let events = Task { @MainActor [weak self] in
            for await event in engine.events {
                self?.handle(event, taskProgress: taskProgress)
            }
        }
        checkpoint = HistoryCheckpoint()
        activeRun = ActiveRun(engine: engine, task: task, events: events, destinationNodeID: destination.id, isScheduled: scheduled, scope: scope,
                              fullDatabaseBackup: scope == .allStudies && settings.mode == .full,
                              database: source)
        lastCompletion = Date()
        windowController?.showMetrics("")
        metricsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateMetrics()
                self?.saveHistoryIfDue()
            }
        }
        failures = []
        lateBackup = nil
        lastReport = nil
        lastDestinationName = destination.displayName
        progress = BackupProgress(total: studies.count)
        status = L10n.format("status.starting", studies.count, destination.displayName)
        log.info("Backup of \(studies.count) studies to \(destination.id, privacy: .public) started")
        render()
    }

    func togglePause() {
        guard let run = activeRun else { return }
        let pausing = !(progress?.isPaused ?? false)
        Task {
            if pausing { await run.engine.pause() } else { await run.engine.resume() }
        }
    }

    func stop() {
        guard let run = activeRun else { return }
        status = L10n.string("status.stopping")
        run.task.cancel()
        Task { await run.engine.resume() }
        render()
    }

    // MARK: schedule

    /// Sets the timer of the automatic backup from the settings.
    private func reschedule() {
        scheduleTimer?.invalidate()
        scheduleTimer = nil
        guard let next = settings.schedule.nextRun(after: Date()) else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduledTimeCame(next) }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        scheduleTimer = timer
        log.info("Next scheduled backup at \(next, privacy: .public)")
    }

    /// A timer does not count the time the Mac sleeps, and may fire hours after
    /// `planned`: that backup is a missed one.
    private func scheduledTimeCame(_ planned: Date) {
        if Date().timeIntervalSince(planned) > 120 {
            clockChanged()
        } else {
            runScheduledBackup(of: planned, isLate: false)
        }
    }

    /// Follows the Mac waking and its clock or time zone changing.
    private func followClock() {
        for (center, name) in [(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
                               (NotificationCenter.default, .NSSystemClockDidChange),
                               (NotificationCenter.default, .NSSystemTimeZoneDidChange)] {
            clockObservers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clockChanged() }
            }))
        }
    }

    private func clockChanged() {
        reschedule()
        render()
        lookForMissedBackup()
    }

    /// Makes the automatic backup whose time passed with IsiX closed or the Mac
    /// asleep, in half a minute: IsiX is then open with its database, and the
    /// Mac that woke is on the network again.
    private func lookForMissedBackup() {
        missedBackupTimer?.invalidate()
        let timer = Timer(timeInterval: 30, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.makeUpMissedBackup() }
        }
        RunLoop.main.add(timer, forMode: .common)
        missedBackupTimer = timer
    }

    private func makeUpMissedBackup() {
        guard let planned = settings.missedRun(at: Date()), planned != lastTriedRun else { return }
        log.info("The scheduled backup of \(planned, privacy: .public) was missed")
        runScheduledBackup(of: planned, isLate: true)
    }

    /// The automatic backup is made until `date`. Not `update`, which takes the
    /// notices away.
    private func coverSchedule(until date: Date) {
        settings.coverSchedule(until: date)
        do {
            try settingsStore?.save(settings)
        } catch {
            log.error("Could not save the backup settings: \(error.localizedDescription, privacy: .public)")
            notice = L10n.format("notice.settingsNotSaved", error.localizedDescription)
        }
    }

    private func runScheduledBackup(of planned: Date, isLate: Bool) {
        defer { reschedule(); render() }
        if let run = activeRun {
            log.info("Scheduled backup skipped: a backup is already running")
            // One of every study is that backup. After one of a selection it
            // is still missing, and made when IsiX opens or the Mac wakes next.
            if run.scope == .allStudies { coverSchedule(until: max(Date(), planned)) }
            return
        }
        lastTriedRun = planned
        do {
            try start(scope: .allStudies, scheduled: true)
            coverSchedule(until: max(Date(), planned))
            if isLate {
                lateBackup = (planned, Date())
                showWindow(asKey: false)
            }
        } catch {
            log.error("The scheduled backup could not start: \(error.localizedDescription, privacy: .public)")
            refusal = ScheduledRefusal(of: settings, reason: error.localizedDescription)
            // A missed one is tried each time IsiX opens, while the user works.
            showWindow(asKey: !isLate)
        }
    }

    /// Called when the plugin is deactivated: IsiX has cancelled the run's task
    /// already, and quits without waiting for it. What the run finished is
    /// recorded here, as a cancelled run.
    func shutdown() {
        scheduleTimer?.invalidate()
        scheduleTimer = nil
        missedBackupTimer?.invalidate()
        for observer in clockObservers { observer.center.removeObserver(observer.token) }
        clockObservers = []
        metricsTimer?.invalidate()
        if let run = activeRun {
            run.task.cancel()
            run.events.cancel()
            activeRun = nil
            if let report = run.engine.reportSoFar {
                history.record(report, scheduled: run.isScheduled, fullDatabaseBackup: run.fullDatabaseBackup)
                do {
                    try historyWriter?.write(history, revision: nextHistoryRevision())
                } catch {
                    log.error("Could not save the backup history: \(error.localizedDescription, privacy: .private)")
                }
            }
        }
        windowController?.close()
        windowController = nil
    }

    private func handle(_ event: BackupEvent, taskProgress: IsiXTaskProgress) {
        guard let run = activeRun else { return }
        switch event {
        case .progress(let current):
            progress = current
            status = statusText(for: current)
            taskProgress.report(current.fractionCompleted, message: status)
        case .studyFinished(let result):
            lastCompletion = Date()
            if history.record(result, to: run.destinationNodeID) { checkpoint.studyRecorded() }
            saveHistoryIfDue()
            if let failure = result.failure {
                failures.append(result)
                log.error("Study \(result.study.studyInstanceUID) failed after \(result.attempts) attempts (\(failure.stage.rawValue, privacy: .public)): \(failure.message, privacy: .private)")
            }
        }
        render()
    }

    private func nextHistoryRevision() -> Int {
        historyRevision += 1
        return historyRevision
    }

    /// Saves what the run recorded so far, off the main actor, when it is time.
    private func saveHistoryIfDue() {
        guard activeRun != nil, let historyWriter, checkpoint.begin() else { return }
        let snapshot = history, revision = nextHistoryRevision()
        Task { [weak self] in
            let problem = await Task.detached(priority: .utility) {
                do {
                    try historyWriter.write(snapshot, revision: revision)
                    return nil as String?
                } catch {
                    return error.localizedDescription
                }
            }.value
            guard let self else { return }
            checkpoint.end(saved: problem == nil)
            if let problem {
                log.error("Could not save the backup history: \(problem, privacy: .private)")
                notice = L10n.format("notice.historyNotSaved", problem)
            }
        }
    }

    private func finish(_ report: BackupReport) async {
        await activeRun?.events.value
        // The application is quitting: `shutdown` recorded the run.
        guard activeRun != nil else { return }
        let wasScheduled = activeRun?.isScheduled ?? false
        metricsTimer?.invalidate()
        let full = activeRun?.fullDatabaseBackup ?? false
        let writer = historyWriter
        let previous = history
        let revision = nextHistoryRevision()
        let update = await Task.detached {
            var next = previous
            next.record(report, scheduled: wasScheduled, fullDatabaseBackup: full)
            do {
                try writer?.write(next, revision: revision)
                return (next, nil as String?)
            } catch {
                return (next, error.localizedDescription)
            }
        }.value
        guard activeRun != nil else { return }
        history = update.0
        if let run = activeRun, refusal?.isMadeUp(by: report, of: run.database, everyStudy: run.scope == .allStudies) == true { refusal = nil }
        activeRun = nil
        if let problem = update.1 {
            log.error("Could not save the backup history: \(problem, privacy: .private)")
            notice = L10n.format("notice.historyNotSaved", problem)
        }
        progress = nil
        failures = report.failures
        lastReport = report
        status = BackupReportFormatter.summary(of: report)
        updateMetrics(end: report.finishedAt)
        log.info("Backup finished: \(report.status.rawValue, privacy: .public), \(report.sentCount) sent, \(report.skippedCount) skipped, \(report.failures.count) failed")
        render()
        // A backup that did not back everything up says so, even when the window is closed.
        if report.status == .finishedWithFailures || report.status == .stopped {
            showWindow()
            windowController?.showRunProblem(summary: status, details: failures.isEmpty ? "" : L10n.string("alert.failuresDetail"))
        }
    }

    private func updateMetrics(end: Date = Date()) {
        guard let windowController else { return }
        if let progress {
            var text = Throughput.summary(bytes: progress.sentBytes, instances: progress.sentInstances,
                                          elapsed: end.timeIntervalSince(progress.startedAt))
            if progress.isPaused { lastCompletion = end }
            if !progress.isPaused, end.timeIntervalSince(lastCompletion) >= 120 {
                text += " · " + L10n.string("status.slow")
            }
            windowController.showMetrics(text)
        } else if let report = lastReport {
            let bytes = report.results.reduce(Int64(0)) { $0 + $1.sentBytes }
            let instances = report.results.reduce(0) { total, row in
                if case .sent(let n) = row.outcome { return total + n }
                return total
            }
            windowController.showMetrics(Throughput.summary(bytes: bytes, instances: instances,
                                                           elapsed: report.finishedAt.timeIntervalSince(report.startedAt)))
        }
    }

    /// The last run's report, as text.
    func reportText() -> String? {
        lastReport.map { BackupReportFormatter.text(for: $0, destinationName: lastDestinationName) }
    }

    private func statusText(for progress: BackupProgress) -> String {
        let counts = L10n.format("status.progress", progress.finished, progress.total,
                                 progress.sent, progress.skipped, progress.failed)
        return progress.isPaused ? L10n.format("status.paused", counts) : counts
    }
}

extension BackupController: BackupWindowDelegate {
    func backupWindow(didChange settings: BackupSettings) {
        let former = self.settings
        update { $0 = settings }
        tieSchedule(former: former)
        render()
    }

    func backupWindowRequestsStart(_ scope: BackupScope) {
        do {
            try start(scope: scope)
        } catch {
            // The nodes were listed again: the destination may be gone.
            render()
            windowController?.showStartError(error)
        }
    }

    func backupWindowRequestsPauseToggle() {
        togglePause()
    }

    func backupWindowRequestsStop() {
        stop()
    }

    func backupWindowDidBecomeKey() {
        windowController?.showDatabase(shownDatabase)
    }

    func backupWindowRequestsRefresh() {
        refreshDestinations()
        render()
    }

    func backupWindowRequestsForgetHistory() {
        guard activeRun == nil, let id = settings.destinationNodeID else { return }
        history.forget(destinationNodeID: id)
        do {
            try historyWriter?.write(history, revision: nextHistoryRevision())
            status = L10n.string("status.historyForgotten")
        } catch {
            log.error("Could not save the backup history: \(error.localizedDescription, privacy: .public)")
            notice = L10n.format("notice.historyNotSaved", error.localizedDescription)
        }
        render()
    }

    func backupWindowRequestsExport(_ format: ReportExport) {
        guard let report = lastReport, let window = windowController?.window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "IsiXBackup." + format.rawValue
        panel.message = L10n.string("export.warning")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    try await Task.detached {
                        try PluginStorage.writePrivately(format.data(for: report), to: url)
                    }.value
                } catch {
                    _ = await NSAlert(error: error).beginSheetModal(for: window)
                }
            }
        }
    }

    func backupWindowRequestsCopyReport() {
        guard let text = reportText() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
