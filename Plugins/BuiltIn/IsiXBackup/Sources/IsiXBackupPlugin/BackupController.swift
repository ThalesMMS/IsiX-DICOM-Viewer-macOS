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
        let isScheduled: Bool
    }

    private let context: IsiXPluginContext
    private let log: Logger
    private let settingsStore: BackupSettingsStore?
    private(set) var settings: BackupSettings
    private let historyStore: BackupHistoryStore?
    private var history: BackupHistory
    private var scheduleTimer: Timer?
    private var destinations: [BackupDestination] = []
    private var destinationsProblem: String?
    private var windowController: BackupWindowController?
    private var activeRun: ActiveRun?
    private var progress: BackupProgress?
    private var status: String
    /// Something the user must know that is not about a run, such as settings
    /// that could not be read.
    private var notice: String?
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
        var historyStore: BackupHistoryStore?
        var history = BackupHistory()
        do {
            let storage = try PluginStorage.userApplicationSupport()
            let openedHistory = BackupHistoryStore(fileURL: storage.historyURL)
            historyStore = openedHistory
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
        self.historyStore = historyStore
        self.history = history
        reschedule()
    }

    // MARK: window

    func showWindow() {
        refreshDestinations()
        if windowController == nil {
            windowController = BackupWindowController(delegate: self)
        }
        render()
        windowController?.showWindow(nil)
        windowController?.window?.makeKeyAndOrderFront(nil)
    }

    private func render() {
        windowController?.render(BackupWindowState(
            destinations: destinations,
            destinationsProblem: destinationsProblem,
            settings: settings,
            isRunning: activeRun != nil,
            isPaused: progress?.isPaused ?? false,
            fractionCompleted: progress?.fractionCompleted ?? 0,
            status: status,
            notice: notice,
            failures: failures,
            canCopyReport: lastReport != nil,
            lastRun: settings.destinationNodeID.flatMap { history.lastRun(to: $0) },
            nextScheduledRun: scheduleTimer?.fireDate
        ))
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
        settings = changed
        if scheduleChanged { reschedule() }
        do {
            try settingsStore?.save(changed)
            if notice != nil, settingsStore != nil { notice = nil }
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

        let database = try context.database()
        let network = try context.network()
        let found: [IsiXStudy] = switch scope {
        case .allStudies: try database.studies(matching: IsiXStudyQuery())
        case .selectedStudies: try database.selectedStudies()
        }
        let studies = found.map(BackupStudy.init)
        guard !studies.isEmpty else { throw BackupSetupError.noStudies }

        let engine = BackupEngine(
            catalog: KitBackupCatalog(database: database),
            transport: KitBackupTransport(network: network),
            configuration: BackupConfiguration(
                destinationNodeID: destination.id, settings: settings,
                knownInstanceCounts: settings.skipUnchangedStudies ? history.knownInstanceCounts(for: destination.id) : [:]
            )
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
        activeRun = ActiveRun(engine: engine, task: task, events: events, isScheduled: scheduled)
        failures = []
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

    /// Sets the timer of the daily backup from the settings.
    private func reschedule() {
        scheduleTimer?.invalidate()
        scheduleTimer = nil
        guard let next = settings.schedule.nextRun(after: Date()) else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.runScheduledBackup() }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        scheduleTimer = timer
        log.info("Next scheduled backup at \(next, privacy: .public)")
    }

    private func runScheduledBackup() {
        defer { reschedule(); render() }
        guard activeRun == nil else {
            log.info("Scheduled backup skipped: a backup is already running")
            return
        }
        do {
            try start(scope: .allStudies, scheduled: true)
        } catch {
            log.error("The scheduled backup could not start: \(error.localizedDescription, privacy: .public)")
            notice = L10n.format("notice.scheduledNotStarted", error.localizedDescription)
            showWindow()
        }
    }

    /// Called when the plugin is deactivated: IsiX has cancelled the run's task already.
    func shutdown() {
        scheduleTimer?.invalidate()
        scheduleTimer = nil
        activeRun?.task.cancel()
        activeRun?.events.cancel()
        windowController?.close()
        windowController = nil
    }

    private func handle(_ event: BackupEvent, taskProgress: IsiXTaskProgress) {
        guard activeRun != nil else { return }
        switch event {
        case .progress(let current):
            progress = current
            status = statusText(for: current)
            taskProgress.report(current.fractionCompleted, message: status)
        case .studyFinished(let result):
            if let failure = result.failure {
                failures.append(result)
                log.error("Study \(result.study.studyInstanceUID) failed after \(result.attempts) attempts (\(failure.stage.rawValue, privacy: .public)): \(failure.message, privacy: .public)")
            }
        }
        render()
    }

    private func finish(_ report: BackupReport) async {
        await activeRun?.events.value
        let wasScheduled = activeRun?.isScheduled ?? false
        activeRun = nil
        history.record(report, scheduled: wasScheduled)
        do {
            try historyStore?.save(history)
        } catch {
            log.error("Could not save the backup history: \(error.localizedDescription, privacy: .public)")
            notice = L10n.format("notice.historyNotSaved", error.localizedDescription)
        }
        progress = nil
        failures = report.failures
        lastReport = report
        status = BackupReportFormatter.summary(of: report)
        log.info("Backup finished: \(report.status.rawValue, privacy: .public), \(report.sentCount) sent, \(report.skippedCount) skipped, \(report.failures.count) failed")
        render()
        // A backup that did not back everything up says so, even when the window is closed.
        if report.status == .finishedWithFailures || report.status == .stopped {
            showWindow()
            windowController?.showRunProblem(summary: status, details: L10n.string("alert.failuresDetail"))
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
        update { $0 = settings }
        render()
    }

    func backupWindowRequestsStart(_ scope: BackupScope) {
        do {
            try start(scope: scope)
        } catch {
            windowController?.showStartError(error)
        }
    }

    func backupWindowRequestsPauseToggle() {
        togglePause()
    }

    func backupWindowRequestsStop() {
        stop()
    }

    func backupWindowRequestsRefresh() {
        refreshDestinations()
        render()
    }

    func backupWindowRequestsForgetHistory() {
        guard let id = settings.destinationNodeID else { return }
        history.forget(destinationNodeID: id)
        do {
            try historyStore?.save(history)
            status = L10n.string("status.historyForgotten")
        } catch {
            log.error("Could not save the backup history: \(error.localizedDescription, privacy: .public)")
            notice = L10n.format("notice.historyNotSaved", error.localizedDescription)
        }
        render()
    }

    func backupWindowRequestsCopyReport() {
        guard let text = reportText() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
