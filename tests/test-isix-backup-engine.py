#!/usr/bin/env python3
"""What IsiX Backup sends, and what it records as backed up.

The core of the plugin the store package carries (Plugins/BuiltIn/IsiXBackup)
is compiled as it is and run against files in a temporary folder and a node in
memory, which keeps what it accepts and answers C-FIND with counts:

- with the default settings, and with the comparison by study, a series made on
  this Mac is sent though the node has more images of the study than the Mac;
  what a run records is on the node;
- a ROI file written again, with the same count, is sent, in the full and in
  the incremental mode, also when the history is an earlier version's;
- localizers the database keeps as one series and the node counts as two are
  accepted once and then skipped;
- on a node that lists a study without counting its images, a send that stopped
  halfway is sent again, by the next attempt and by the next run, also when the
  run ended before the next attempt, and is never recorded as complete; a study accepted in full counts as sent, with a note
  that its count was not checked, and is trusted on presence from then on;
- a file edited here is still sent after the run that should have sent it failed,
  and a failure that sent nothing leaves the history as it was;
- another local database selected during a run stops it with one reason: the
  studies it did not reach are not failures and keep their history;
- a destination that answers nothing ends the run after five studies in a row,
  with the reason; the others are neither failures nor changed in the history,
  and studies the destination was not asked about do not hide its silence;
  failures between answers, files it refuses, and a local database that is
  not read, do not end the run; sending
  turned off in IsiX ends it at the first study;
- the automatic backup runs on the database it was turned on with, and names both
  when another one is selected; the report names the one a run was of;
- the notice of an automatic backup that could not start goes when that backup is
  made without a failure, not with another run, and comes back when refused again;
- a destination changed or deleted in Locations is shown as missing, not as the
  first node of the list, and no control but the menu of destinations saves
  another one;
- an automatic backup whose time passed with IsiX closed or the Mac asleep is
  missed once, whatever the frequency, and one that started is not made again that
  day, also in another time zone;
- the history is saved during a run: after 50 studies or 30 seconds, one write at
  a time, and never an older history over a newer one; a run that ends with the
  application leaves the studies it finished and its summary, as cancelled, and
  a whole run leaves the history it always did;
- the settings of the earlier default take the present one, and a choice stays;
- a study left out for another one with its UIDs is in the summary and in the
  reports, with the dates both were added to the database, in each language, and
  one whose files are the same as the other's is not left out;
- neither the window nor the reports call a study with as many images there
  "already on the destination".
"""
from pathlib import Path
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

root = Path(__file__).resolve().parents[1]
plugin = root / 'Plugins/BuiltIn/IsiXBackup/Sources'

# The window: a refusal is kept apart from the other notices, shown with them,
# and let go by the run that makes the backup.
controller = (plugin / 'IsiXBackupPlugin/BackupController.swift').read_text(encoding='utf-8')
for line in ('refusal = ScheduledRefusal(of: settings, reason: error.localizedDescription)', 'notice: shownNotice,',
             'refusal?.isMadeUp(by: report, of: run.database, everyStudy: run.scope == .allStudies) == true { refusal = nil }'):
    if controller.count(line) != 1:
        sys.exit(f'FAIL: BackupController.swift no longer has "{line}"')

# A refusal for want of a database names none that a run could make up for: every
# run ties the automatic backup to the application's own database when it is that one.
if 'tieSchedule(former: settings)\n        if scheduled {' not in controller:
    sys.exit('FAIL: a run the user starts no longer ties an automatic backup without a database')

# The automatic backup is looked for when IsiX opens and when the Mac wakes or its
# clock changes, which also set the timer again; it counts as made once started,
# and a late one says so in the window.
for line in ('        followClock()\n        lookForMissedBackup()\n', 'NSWorkspace.didWakeNotification', '.NSSystemClockDidChange',
             'private func clockChanged() {\n        reschedule()\n        render()\n        lookForMissedBackup()\n',
             'guard let planned = settings.missedRun(at: Date()), planned != lastTriedRun else { return }',
             'try start(scope: .allStudies, scheduled: true)\n            coverSchedule(until: max(Date(), planned))\n',
             'L10n.format("notice.lateBackup"', 'let notices = [notice, refused, late]',
             '                showWindow(asKey: false)\n', '            showWindow(asKey: !isLate)\n'):
    if controller.count(line) != 1:
        sys.exit(f'FAIL: BackupController.swift no longer has "{line.strip()}"')

# A run that ends with the application: the studies are recorded as they finish, the
# metrics timer saves them when no other finishes, and quitting records the rest.
for line, count in (('if history.record(result, to: run.destinationNodeID) { checkpoint.studyRecorded() }', 1), ('saveHistoryIfDue()\n', 2),
                    ('if let report = run.engine.reportSoFar {', 1), ('.write(history, revision: nextHistoryRevision())', 2)):
    if controller.count(line) != count:
        sys.exit(f'FAIL: BackupController.swift does not have "{line.strip()}" {count} times')

# The rule of the destinations is asked with the control that changed, and Back Up
# stays off while the saved one is missing.
window = (plugin / 'IsiXBackupPlugin/BackupWindowController.swift').read_text(encoding='utf-8')
for line, count in (('inDestinationMenu: sender as AnyObject? === destinationPopUp)', 1), ('settings.destinationNodeID = ', 1),
                    ('L10n.format("window.destinationMissing", id)', 1), ('Button.isEnabled = editable && canStart', 2)):
    if window.count(line) != count:
        sys.exit(f'FAIL: BackupWindowController.swift does not have "{line}" {count} times')

DRIVER = r'''
import Foundation

struct LocalFile: Sendable { let series, sop: String; let url: URL }

/// The studies of this Mac: series and files as the local database lists them.
final class Mac: BackupCatalog, @unchecked Sendable {
    let folder: URL
    var studies: [String: [LocalFile]] = [:]
    init(_ folder: URL) { self.folder = folder }

    func add(_ study: String, _ series: String, _ count: Int) {
        for n in 1...count {
            let sop = "\(series).\(studies[study, default: []].filter { $0.series == series }.count + 1)"
            let url = folder.appendingPathComponent(sop + "-\(n)")
            try! Data("\(sop) as made".utf8).write(to: url)
            studies[study, default: []].append(LocalFile(series: series, sop: sop, url: url))
        }
    }
    func rewrite(_ study: String, _ sop: String, _ text: String) {
        try! Data(text.utf8).write(to: studies[study]!.first { $0.sop == sop }!.url)
    }
    func contents(ofStudy uid: String) async throws -> LocalStudyContents {
        guard let files = studies[uid] else { throw BackupServiceError.notFound(uid) }
        var order: [String] = []
        for file in files where !order.contains(file.series) { order.append(file.series) }
        var contents = LocalStudyContents(studyInstanceUID: uid, series: order.map { series in
            LocalSeries(seriesInstanceUID: series, instanceCount: files.filter { $0.series == series }.count)
        })
        contents.files = files.map { InstanceFile(series: $0.series, sop: $0.sop, url: $0.url) }
        return contents
    }
}

/// The Mac, until the user selects another database after some reads.
final class SwitchedMac: BackupCatalog, @unchecked Sendable {
    let mac: Mac
    private let lock = NSLock()
    private var reads: Int
    init(_ mac: Mac, after reads: Int) { self.mac = mac; self.reads = reads }

    private func isSelected() -> Bool { lock.withLock { reads -= 1; return reads >= 0 } }
    func contents(ofStudy uid: String) async throws -> LocalStudyContents {
        guard isSelected() else { throw BackupServiceError.databaseChanged("another database") }
        return try await mac.contents(ofStudy: uid)
    }
}

/// A Mac whose database cannot be read, as IsiX tells it: with no error of its own.
struct UnreadableMac: BackupCatalog {
    func contents(ofStudy uid: String) async throws -> LocalStudyContents { throw BackupServiceError.network("not read") }
}

/// A node: SOP Instance UID to content, per study and series.
actor Node: BackupTransport {
    let mac: Mac
    /// The series a file really belongs to, where the local database says another.
    var seriesOf: [String: String] = [:]
    var held: [String: [String: [String: String]]] = [:]
    var countsImages = true
    /// How many files each of the next sends accepts; all of them after these.
    var limits: [Int] = []
    var sends: [Int] = []
    /// The studies it does not answer for, and whether IsiX sends at all.
    var silentFor: Set<String> = []
    var sendingIsOff = false

    func silence(_ studies: Set<String>) { silentFor = studies }
    func turnSending(off: Bool) { sendingIsOff = off }
    private func answer(_ study: String?) throws {
        if let study, silentFor.contains(study) { throw BackupServiceError.network("no answer") }
    }

    init(_ mac: Mac) { self.mac = mac }

    func set(counts: Bool = true, limits: [Int] = [], seriesOf: [String: String] = [:]) {
        countsImages = counts; self.limits = limits; self.seriesOf = seriesOf
    }
    func fill(_ study: String, _ series: String, _ count: Int) {
        for n in 1...count { held[study, default: [:]][series, default: [:]]["\(series).\(n)"] = "\(series).\(n) as made" }
    }
    func empty() { held = [:] }
    func images(_ study: String) -> [String: String] {
        (held[study] ?? [:]).values.reduce(into: [:]) { $0.merge($1) { a, _ in a } }
    }

    func send(_ request: SendRequest, to nodeID: String) async throws -> SendOutcome {
        if sendingIsOff { throw BackupServiceError.notPermitted("sending is off") }
        try answer(request.files.first.flatMap { url in mac.studies.first { $0.value.contains { $0.url == url } }?.key })
        let limit = limits.isEmpty ? Int.max : limits.removeFirst()
        var sent = 0
        for url in request.files where sent < limit {
            let (study, file) = mac.studies.lazy.flatMap { study in study.value.map { (study.key, $0) } }.first { $0.1.url == url }!
            held[study, default: [:]][seriesOf[file.sop] ?? file.series, default: [:]][file.sop] = try String(contentsOf: url, encoding: .utf8)
            sent += 1
        }
        sends.append(sent)
        return SendOutcome(sent: sent, failed: request.files.count - sent)
    }
    func findStudies(studyInstanceUID uid: String, on nodeID: String) async throws -> [QueryMatch] {
        try answer(uid)
        guard held[uid] != nil else { return [] }
        var match = ["StudyInstanceUID": uid]
        if countsImages { match["NumberOfStudyRelatedInstances"] = String(images(uid).count) }
        return [match]
    }
    func findSeries(studyInstanceUID uid: String, on nodeID: String) async throws -> [QueryMatch] {
        try answer(uid)
        return (held[uid] ?? [:]).map { series, images in
            var match = ["StudyInstanceUID": uid, "SeriesInstanceUID": series]
            if countsImages { match["NumberOfSeriesRelatedInstances"] = String(images.count) }
            return match
        }
    }
}

let nodeID = "PACS@pacs:104"

/// A Mac, a node and the history between them, run after run.
final class Bench {
    let mac: Mac, node: Node
    var history = BackupHistory()
    var report: BackupReport!

    init() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        mac = Mac(folder)
        node = Node(mac)
    }
    @discardableResult
    func run(_ settings: BackupSettings = BackupSettings(), _ mode: BackupMode = .full, catalog: (any BackupCatalog)? = nil,
             stopsBeforeRetry: Bool = false) async -> BackupReport {
        var configuration = BackupConfiguration(destinationNodeID: nodeID, settings: settings, retryDelay: { _ in
            if stopsBeforeRetry { withUnsafeCurrentTask { $0?.cancel() } }
            return .zero
        })
        configuration.databaseName = "Main database"
        configuration.mode = mode
        configuration.latest = history.studies[nodeID] ?? [:]
        configuration.baseline = history.fullBackups[nodeID] ?? [:]
        let engine = BackupEngine(catalog: catalog ?? mac, transport: node, configuration: configuration)
        report = await engine.run(studies: mac.studies.keys.sorted().map { BackupStudy(studyInstanceUID: $0) })
        history.record(report, scheduled: false, fullDatabaseBackup: mode == .full)
        // As the plugin keeps it between launches.
        history = try! JSONDecoder().decode(BackupHistory.self, from: JSONEncoder().encode(history))
        return report
    }
    func outcome(_ study: String = "1") -> StudyOutcome? { report.results.first { $0.study.studyInstanceUID == study }?.outcome }
    func record(_ study: String = "1") -> BackupHistory.StudyRecord? { history.studies[nodeID]?[study] }
    /// The node has every file of the study as it is on this Mac.
    func complete(_ study: String = "1") async -> Bool {
        let images = await node.images(study)
        return mac.studies[study]!.allSatisfy { images[$0.sop] == (try? String(contentsOf: $0.url, encoding: .utf8)) }
    }
    /// What the history gives as backed up and the node does not have.
    func unfounded(_ study: String = "1") async -> [String] {
        let images = await node.images(study)
        return (record(study)?.manifest ?? [:]).keys.filter { images[$0] == nil }.sorted()
    }
}

@main struct Driver {
    nonisolated(unsafe) static var failed = false
    static func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); failed = true } }

    /// 2 of the 10 series of an exam retrieved from the node, and a ROI series made here.
    static func partOfAnExam() async -> Bench {
        let bench = Bench()
        for series in 1...10 { await bench.node.fill("1", "1.\(series)", 20) }
        bench.mac.add("1", "1.1", 20)
        bench.mac.add("1", "1.2", 20)
        bench.mac.add("1", "1.99", 1)
        return bench
    }

    static func madeHere() async {
        for (name, settings) in [("the default settings", BackupSettings()), ("the comparison by study", BackupSettings(verification: .studyLevel))] {
            var bench = await partOfAnExam()
            await bench.run(settings)
            check(bench.outcome() == .sent(instances: 1), "\(name): the ROI series alone was not sent: \(bench.outcome()!)")
            check(await bench.complete(), "\(name): the ROI series is not on the node")
            await bench.run(settings)
            check(bench.outcome() == .skipped(.alreadyOnDestination), "\(name): the second run did not skip the study: \(bench.outcome()!)")
            check(await bench.unfounded().isEmpty, "\(name): recorded but not on the node: \(await bench.unfounded())")
            // A second series made later, and the ROI file written again.
            bench.mac.add("1", "1.98", 2)
            await bench.run(settings)
            check(bench.outcome() == .sent(instances: 2), "\(name): a later series: \(bench.outcome()!)")
            for mode in [BackupMode.full, .incremental] {
                bench.mac.rewrite("1", "1.99.1", "ROI edited, \(mode)")
                await bench.run(settings, mode)
                check(bench.outcome() == .sent(instances: 1), "\(name), \(mode): the edited ROI: \(bench.outcome()!)")
                check(await bench.complete(), "\(name), \(mode): the node keeps the former ROI")
            }
            await bench.run(settings, .incremental)
            check(bench.outcome() == .skipped(.unchangedSinceLastBackup), "\(name): an unchanged study: \(bench.outcome()!)")

            // Histories of earlier versions: the count alone, or a manifest
            // recorded because the node had as many images.
            for former in ["count", "manifest"] {
                for mode in [BackupMode.full, .incremental, .differential] {
                    bench = await partOfAnExam()
                    var record = BackupHistory.StudyRecord(date: .now, instanceCount: 41)
                    if former == "manifest" { record.manifest = try! Inventory(await bench.mac.contents(ofStudy: "1").files).manifest }
                    bench.history.studies = [nodeID: ["1": record]]
                    bench.history.fullBackups = bench.history.studies
                    await bench.run(settings, mode)
                    check(await bench.complete(), "\(name), \(mode), a former \(former): the ROI series is not on the node, \(bench.outcome()!)")
                    check(await bench.unfounded().isEmpty, "\(name), \(mode), a former \(former): recorded but not on the node")
                }
            }
        }
    }

    static func localizers() async {
        for settings in [BackupSettings(), BackupSettings(verification: .studyLevel)] {
            let bench = Bench()
            bench.mac.add("1", "1.1", 2)
            bench.mac.add("1", "1.3", 5)
            await bench.node.set(seriesOf: ["1.1.2": "1.2"])
            await bench.run(settings)
            check(bench.outcome() == .sent(instances: 7), "localizers of two series, first run: \(bench.outcome()!)")
            await bench.run(settings)
            check(bench.outcome() == .skipped(.alreadyOnDestination), "localizers of two series, second run: \(bench.outcome()!)")
        }
        // A series the node accepts and does not keep is a failure still.
        let bench = Bench()
        bench.mac.add("1", "1.1", 2)
        await bench.node.fill("1", "1.5", 50)
        await bench.node.set(seriesOf: ["1.1.1": "1.5", "1.1.2": "1.5"])
        await bench.run(BackupSettings(maxAttempts: 1))
        check(bench.outcome().map { if case .failed(let f) = $0 { f.stage == .verifying } else { false } } == true,
              "a series absent after the send: \(bench.outcome()!)")
    }

    /// The study is sent whole in the end, and the last run says so.
    static func sentWhole(_ bench: Bench, _ count: Int, _ message: String) async {
        check(bench.outcome() == .sent(instances: count), "\(message): \(bench.outcome()!)")
        check(await bench.complete(), "\(message): the node does not have the whole study")
        check(bench.record()?.isConfirmed == true, "\(message): the study is not recorded as backed up")
    }

    static func nodesThatDoNotCount() async {
        for verification in [VerificationMode.seriesLevel, .studyLevel] {
            for mode in [BackupMode.full, .incremental] {
                let name = "\(verification), \(mode)"
                let settings = BackupSettings(verification: verification, maxAttempts: 2)
                let once = BackupSettings(verification: verification, maxAttempts: 1)

                // The second attempt of the same run.
                let attempts = Bench()
                attempts.mac.add("1", "1.1", 30)
                await attempts.node.set(counts: false, limits: [3])
                await attempts.run(settings, mode)
                await sentWhole(attempts, 30, "\(name), second attempt")
                check(BackupReportFormatter.summary(of: attempts.report).contains("status.uncounted"), "\(name): the report does not say the count was not checked")
                await attempts.run(settings, mode)
                check(attempts.outcome().map { if case .skipped = $0 { true } else { false } } == true, "\(name): accepted whole, then \(attempts.outcome()!)")

                // The next run, when every attempt stopped halfway.
                let runs = Bench()
                runs.mac.add("1", "1.1", 30)
                await runs.node.set(counts: false, limits: [3, 4])
                await runs.run(settings, mode)
                check(runs.report.status == .finishedWithFailures && runs.record() == nil, "\(name): 4 of 30 files: \(runs.outcome()!), recorded \(runs.record() != nil)")
                await runs.run(once, mode)
                await sentWhole(runs, 30, "\(name), next run")

                // A study recorded as complete that the node lost since.
                await runs.node.empty()
                await runs.node.set(counts: false, limits: [5])
                runs.mac.add("1", "1.2", 1)
                await runs.run(once, mode)
                check(runs.record()?.isConfirmed == false && runs.history.knownInstanceCounts(for: nodeID).isEmpty, "\(name): 5 of 31 files recorded as complete")
                await runs.run(once, mode)
                await sentWhole(runs, 31, "\(name), a study the node lost")

                // The run ended after a send that stopped halfway: by Stop, or
                // because another database was selected.
                for stops in [true, false] {
                    let ended = Bench(), message = "\(name), \(stops ? "stopped" : "another database") after 5 of 31 files"
                    ended.mac.add("1", "1.1", 30)
                    await ended.node.set(counts: false)
                    await ended.run(once, mode)
                    await ended.node.empty()
                    await ended.node.set(counts: false, limits: [5])
                    ended.mac.add("1", "1.2", 1)
                    await ended.run(settings, mode, catalog: stops ? nil : SwitchedMac(ended.mac, after: 1), stopsBeforeRetry: stops)
                    check(ended.report.failures.count == 1 && ended.record()?.isConfirmed == false, "\(message): still recorded as complete")
                    check(stops || ended.report.stopReason == "another database", "\(message): \(ended.report.stopReason ?? "no reason")")
                    await ended.run(once, mode)
                    await sentWhole(ended, 31, message)
                }
            }
        }
        // Present without a count and with nothing recorded, the study is sent once.
        let present = Bench()
        present.mac.add("1", "1.1", 4)
        await present.node.set(counts: false)
        await present.node.fill("1", "1.1", 4)
        await present.run()
        await sentWhole(present, 4, "present without a count")
    }

    static func failures() async {
        for mode in [BackupMode.full, .incremental] {
            // The edited file has the count of the one the node keeps.
            let edited = Bench(), once = BackupSettings(maxAttempts: 1)
            edited.mac.add("1", "1.1", 4)
            await edited.run(once, mode)
            edited.mac.rewrite("1", "1.1.1", "first edit")
            edited.mac.rewrite("1", "1.1.2", "second edit")
            await edited.node.set(limits: [1])
            await edited.run(once, mode)
            check(edited.report.failures.count == 1, "\(mode): 1 of 2 edited files: \(edited.outcome()!)")
            await edited.run(once, mode)
            check(edited.outcome().map { if case .sent = $0 { true } else { false } } == true, "\(mode): after the failure: \(edited.outcome()!)")
            check(await edited.complete(), "\(mode): an edited file stayed behind after a failure")

            let recorded = edited.record()
            edited.mac.rewrite("1", "1.1.1", "third edit")
            await edited.node.set(limits: [0])
            await edited.run(once, mode)
            check(edited.report.failures.count == 1 && edited.record() == recorded, "\(mode): a failure that sent nothing changed the history")
        }
    }

    static func silentDestination() async {
        let one = BackupSettings(maxAttempts: 2, maxConcurrentStudies: 1), all = Set((10...29).map(String.init))
        for (settings, mode) in [(one, BackupMode.full), (one, .incremental), (BackupSettings(maxAttempts: 2, maxConcurrentStudies: 3), .full)] {
            let bench = Bench(), name = "\(mode), \(settings.maxConcurrentStudies) at a time"
            for study in all { bench.mac.add(study, "\(study).1", 2) }
            await bench.run(settings, mode)
            check(bench.report.sentCount == 20, "\(name): the first run: \(bench.report.sentCount) of 20")
            let before = bench.history.studies[nodeID]!
            // In the incremental mode the odd studies are skipped without asking.
            for study in all.sorted() where Int(study)! % 2 == 0 { bench.mac.rewrite(study, "\(study).1.1", "edited") }
            await bench.node.silence(all)
            await bench.run(settings, mode)
            let report = bench.report!, failed = report.failures.count
            check(report.status == .stopped && report.stopReason?.contains("destinationSilent") == true, "\(name): the run went on: \(report.status), \(report.stopReason ?? "no reason")")
            check(failed >= 5 && failed < 5 + settings.maxConcurrentStudies && report.notProcessedCount == 20 - report.results.count && report.notProcessedCount >= 10,
                  "\(name): \(failed) failures, \(report.notProcessedCount) not processed")
            check(bench.history.studies[nodeID] == before, "\(name): the history changed")
            await bench.node.silence([])
            await bench.run(settings, mode)
            check(bench.report.status == .succeeded && bench.report.sentCount == 10, "\(name): once it answers: \(bench.report.status), \(bench.report.sentCount) sent")
        }

        // Four in a row, an answer, and four again; then files refused by a node that answers.
        let bench = Bench()
        for study in all { bench.mac.add(study, "\(study).1", 2) }
        await bench.node.silence(all.subtracting(["14", "19", "24"]))
        await bench.run(one)
        check(bench.report.status == .stopped && bench.report.results.count == 20, "the last five in a row are not told: \(bench.report.status), \(bench.report.results.count)")
        await bench.node.silence(all.subtracting(["14", "19", "24", "29"]))
        await bench.run(one)
        check(bench.report.status == .finishedWithFailures && bench.report.results.count == 20 && bench.report.failures.count == 16,
              "failures between answers: \(bench.report.status), \(bench.report.failures.count) of \(bench.report.results.count)")
        let refusing = Bench(), off = Bench()
        for study in all {
            refusing.mac.add(study, "\(study).1", 2)
            off.mac.add(study, "\(study).1", 2)
        }
        await refusing.node.set(limits: Array(repeating: 0, count: 7))
        await refusing.run(BackupSettings(maxAttempts: 1, maxConcurrentStudies: 1))
        check(refusing.report.status == .finishedWithFailures && refusing.report.failures.count == 7 && refusing.report.results.count == 20,
              "files refused: \(refusing.report.status), \(refusing.report.failures.count) of \(refusing.report.results.count)")

        // What fails on this Mac says nothing of the destination.
        await refusing.run(one, catalog: UnreadableMac())
        check(refusing.report.stopReason == nil && refusing.report.failures.count == 20, "the database not read: \(refusing.report.stopReason ?? "no reason"), \(refusing.report.failures.count)")

        await off.node.turnSending(off: true)
        await off.run(one)
        check(off.report.status == .stopped && off.report.stopReason == "sending is off" && off.report.results.count == 1,
              "sending off: \(off.report.status), \(off.report.results.count) studies")
    }

    static func databases() async throws {
        let bench = Bench()
        for study in 1...10 { bench.mac.add("\(study)", "\(study).1", 2) }
        await bench.run()
        check(bench.report.sentCount == 10 && bench.history.studies[nodeID]?.count == 10, "the first run: \(bench.report.sentCount) of 10")
        let before = bench.history.studies[nodeID]!.mapValues(\.manifest)
        for study in 1...10 { bench.mac.rewrite("\(study)", "\(study).1.1", "edited") }
        await bench.run(catalog: SwitchedMac(bench.mac, after: 4))
        let report = bench.report!
        check(report.status == .stopped && report.stopReason == "another database", "the run went on: \(report.status), \(report.stopReason ?? "no reason")")
        check(report.failures.isEmpty && report.results.count <= 4 && report.notProcessedCount == 10 - report.results.count,
              "\(report.failures.count) failures, \(report.results.count) results, \(report.notProcessedCount) not processed")
        let reached = Set(report.results.map(\.study.studyInstanceUID))
        for (study, manifest) in before where !reached.contains(study) {
            check(bench.record(study)?.manifest == manifest && bench.record(study)?.isConfirmed == true, "study \(study) lost its record")
        }
        check(bench.history.lastRun(to: nodeID)?.databaseName == "Main database", "the last run does not name its database")
        let texts = [BackupReportFormatter.text(for: report, destinationName: "N")]
            + (try ReportExport.allCases.map { String(decoding: try $0.data(for: report), as: UTF8.self) })
        // The strings are the keys here; the exports carry the name itself.
        check(texts[0].contains("report.database") && texts[1].contains("Main database") && texts[2].contains("Main database"), "a report does not name the database")
        await bench.run()
        check(bench.report.status == .succeeded && bench.report.sentCount == 10 - reached.count, "after the database was selected again: \(bench.report.sentCount)")

        // The automatic backup.
        let main = BackupSource(id: "/Main", name: "Main"), teaching = BackupSource(id: "/Teaching", name: "Teaching")
        func refusal(_ settings: BackupSettings, _ selected: BackupSource) -> BackupSetupError? {
            do { try BackupSetupError.validateSchedule(of: settings, selected: selected); return nil } catch { return error as? BackupSetupError }
        }
        let off = BackupSettings()
        var on = off
        on.schedule.isEnabled = true
        on.tieSchedule(to: main, isDefault: true, former: off)
        on = try JSONDecoder().decode(BackupSettings.self, from: JSONEncoder().encode(on))
        check(on.scheduledDatabase == main && refusal(on, main) == nil, "turned on with the main database")
        on.tieSchedule(to: teaching, isDefault: false, former: on)
        check(refusal(on, teaching) == .scheduledForAnotherDatabase(scheduled: "Main", selected: "Teaching"), "it runs on the database selected next")
        on.tieSchedule(to: teaching, isDefault: false, former: off)
        check(refusal(on, teaching) == nil, "turned off and on with another database")
        // Set by an earlier version: of the main database, once that is selected.
        var former = try JSONDecoder().decode(BackupSettings.self, from: Data(#"{"schedule":{"isEnabled":true,"hour":3}}"#.utf8))
        former.tieSchedule(to: teaching, isDefault: false, former: former)
        check(refusal(former, teaching) == .scheduleHasNoDatabase(selected: "Teaching"), "an earlier schedule ran on another database")
        former.tieSchedule(to: main, isDefault: true, former: former)
        check(refusal(former, main) == nil && former.schedule.hour == 3, "an earlier schedule on the main database")

        // The notice of one that could not start, until it is made.
        var tied = off
        tied.destinationNodeID = nodeID
        tied.schedule.isEnabled = true
        tied.tieSchedule(to: main, isDefault: true, former: off)
        func refused() -> ScheduledRefusal? {
            refusal(tied, teaching).map { ScheduledRefusal(of: tied, reason: $0.errorDescription ?? "") }
        }
        guard let notice = refused() else { return check(false, "the automatic backup was not refused") }
        let whole = bench.report!
        var failing = whole, stopped = whole, elsewhere = whole
        failing.results[0].outcome = .failed(BackupFailure(stage: .sending, message: "refused"))
        stopped.stopReason = "another database"
        elsewhere.destinationNodeID = "OTHER@host:104"
        check(whole.status == .succeeded && whole.destinationNodeID == nodeID, "the run to compare with: \(whole.status)")
        check(notice.isMadeUp(by: whole, of: main, everyStudy: true), "the notice stays after the backup was made")
        for (report, database, everyStudy, what) in [(failing, main, true, "a run with a failure"), (stopped, main, true, "a run that stopped"),
                                                     (whole, teaching, true, "a run of another database"), (whole, main, false, "a run of some studies"),
                                                     (elsewhere, main, true, "a run to another destination")] {
            check(!notice.isMadeUp(by: report, of: database, everyStudy: everyStudy), "\(what) takes the notice away")
        }
        check(refused() == notice, "refused again, it does not say so")
    }

    static func settings() throws {
        func read(_ json: String) throws -> BackupSettings { try JSONDecoder().decode(BackupSettings.self, from: Data(json.utf8)) }
        check(BackupSettings().verification == .seriesLevel, "the default does not compare series")
        check(try read(#"{"verification":"studyLevel","maxAttempts":4}"#).verification == .seriesLevel, "the former default was kept")
        check(try read(#"{"verification":"studyLevel","maxAttempts":4}"#).maxAttempts == 4, "another setting was lost")
        check(try read(#"{"verification":"none"}"#).verification == .none, "the choice to send all was lost")
        var chosen = try read(#"{"verification":"studyLevel"}"#)
        chosen.verification = .studyLevel
        check(try read(String(decoding: JSONEncoder().encode(chosen), as: UTF8.self)) == chosen, "a choice made since is not kept")
    }

    static func missedBackups() throws {
        func calendar(_ zone: String) -> Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            return calendar
        }
        let here = calendar("America/Sao_Paulo")
        func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, _ calendar: Calendar? = nil) -> Date {
            (calendar ?? here).date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
        }
        func settings(_ schedule: BackupSchedule, made: Date) throws -> BackupSettings {
            var settings = BackupSettings(schedule: schedule)
            settings.coverSchedule(until: made, timeZone: here.timeZone)
            // As the plugin keeps it between launches.
            return try JSONDecoder().decode(BackupSettings.self, from: JSONEncoder().encode(settings))
        }
        func missed(_ schedule: BackupSchedule = BackupSchedule(isEnabled: true), made: Date, now: Date, _ calendar: Calendar? = nil) throws -> Date? {
            try settings(schedule, made: made).missedRun(at: now, calendar: calendar ?? here)
        }
        // Opened in the morning, closed since the evening, or for a week.
        check(try missed(made: at(3, 10, 2), now: at(3, 11, 9)) == at(3, 11, 2), "closed at the time of the backup")
        check(try missed(made: at(3, 10, 2), now: at(3, 18, 9)) == at(3, 18, 2), "closed for a week: one backup, the last")
        check(try missed(made: at(3, 10, 2), now: at(3, 18, 1)) == at(3, 17, 2), "closed for a week, before the time of the day")
        // Asleep from 1:00 to 9:30, with the backup of the day before made.
        check(try missed(made: at(3, 10, 2), now: at(3, 11, 9, 30)) == at(3, 11, 2), "asleep at the time of the backup")
        // Made, or started late: not again that day.
        check(try missed(made: at(3, 11, 2), now: at(3, 11, 9)) == nil, "made at its time and missed")
        check(try missed(made: at(3, 11, 9), now: at(3, 11, 18)) == nil, "made late and missed again")
        check(try missed(made: at(3, 11, 9), now: at(3, 12, 1, 59)) == nil, "missed before its time")
        // Another time zone, west and east, the same day and the next.
        for zone in ["America/Manaus", "America/Los_Angeles", "Europe/Lisbon", "Asia/Tokyo"] {
            let there = calendar(zone)
            check(try missed(made: at(3, 11, 2), now: at(3, 11, 23, 0, there), there) == nil, "made at home and missed the same day in \(zone)")
            check(try missed(made: at(3, 11, 2), now: at(3, 12, 9, 0, there), there) == at(3, 12, 2, 0, there), "the next day in \(zone)")
        }
        // Off, never counted, and the other frequencies.
        check(try missed(BackupSchedule(isEnabled: false), made: at(3, 10, 2), now: at(3, 18, 9)) == nil, "missed with the schedule off")
        check(BackupSettings(schedule: BackupSchedule(isEnabled: true)).missedRun(at: at(3, 18, 9)) == nil, "missed before it was counted")
        let monday = BackupSchedule(isEnabled: true, frequency: .weekly, day: 2), first = BackupSchedule(isEnabled: true, frequency: .monthly, day: 1)
        check(try missed(monday, made: at(3, 2, 2), now: at(3, 10, 9)) == at(3, 9, 2) && missed(monday, made: at(3, 9, 2), now: at(3, 15, 9)) == nil, "weekly")
        check(try missed(first, made: at(3, 1, 2), now: at(4, 20, 9)) == at(4, 1, 2) && missed(first, made: at(4, 1, 2), now: at(4, 30, 9)) == nil, "monthly")
        let often = BackupSchedule(isEnabled: true, frequency: .cron, expression: "* * * * *"), yearly = BackupSchedule(isEnabled: true, frequency: .cron, expression: "0 2 1 1 *")
        check(try missed(often, made: at(1, 1, 2), now: at(12, 1, 9)) == at(12, 1, 9), "cron, each minute of a year")
        check(try missed(yearly, made: at(1, 1, 1), now: at(12, 1, 9)) == at(1, 1, 2) && missed(yearly, made: at(1, 1, 2), now: at(12, 1, 9)) == nil, "cron, once a year")
        check(try missed(BackupSchedule(isEnabled: true, frequency: .cron, expression: "wrong"), made: at(1, 1, 2), now: at(12, 1, 9)) == nil, "an invalid cron")
        // The next one, set again after the Mac woke.
        check(BackupSchedule(isEnabled: true).nextRun(after: at(3, 11, 9), calendar: here) == at(3, 12, 2), "the next backup")
    }

    static func interrupted() async throws {
        // When the history is written.
        let start = ContinuousClock.now
        func at(_ seconds: Double) -> ContinuousClock.Instant { start.advanced(by: .seconds(seconds)) }
        var checkpoint = HistoryCheckpoint(now: start)
        check(!checkpoint.begin(now: at(40)), "a write with nothing to save")
        checkpoint = HistoryCheckpoint(now: start)
        for _ in 1...49 { checkpoint.studyRecorded() }
        check(!checkpoint.begin(now: at(29)), "a write after 49 studies in 29 seconds")
        checkpoint.studyRecorded()
        check(checkpoint.begin(now: at(29)), "no write after 50 studies")
        for _ in 1...60 { checkpoint.studyRecorded() }
        check(!checkpoint.begin(now: at(100)), "a write over another")
        checkpoint.end(saved: true, now: at(33))
        check(!checkpoint.begin(now: at(70)) && checkpoint.begin(now: at(73)), "a write of 4 seconds is not followed by 40 without one")
        checkpoint.end(saved: false, now: at(73))
        check(!checkpoint.begin(now: at(80)) && checkpoint.begin(now: at(103)), "a write that failed is not made again after the interval")
        checkpoint.end(saved: true, now: at(103))
        checkpoint.studyRecorded()
        check(!checkpoint.begin(now: at(132)) && checkpoint.begin(now: at(133)), "one study is not saved after 30 seconds")

        // A run of 120 studies, saved as the plugin saves it, and left at the 75th.
        let bench = Bench()
        for study in 1...120 { bench.mac.add("\(study)", "\(study).1", 1) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let store = BackupHistoryStore(fileURL: file), writer = BackupHistoryWriter(store: store)
        func saved() throws -> [String: BackupHistory.StudyRecord] { try store.load().history.studies[nodeID] ?? [:] }
        let engine = BackupEngine(catalog: bench.mac, transport: bench.node,
                                  configuration: BackupConfiguration(destinationNodeID: nodeID, settings: BackupSettings()))
        check(engine.reportSoFar == nil, "a report of a run that did not start")
        let studies = bench.mac.studies.keys.sorted().map { BackupStudy(studyInstanceUID: $0) }
        let run = Task { await engine.run(studies: studies) }
        var history = BackupHistory(), revision = 0, finished = 0
        checkpoint = HistoryCheckpoint()
        for await event in engine.events {
            guard case .studyFinished(let result) = event else { continue }
            finished += 1
            if history.record(result, to: nodeID) { checkpoint.studyRecorded() }
            if checkpoint.begin() {
                revision += 1
                try writer.write(history, revision: revision)
                checkpoint.end(saved: true)
            }
            guard finished == 75 else { continue }
            await engine.pause()
            let left = try saved().count
            check(left >= 75 - HistoryCheckpoint.studies && left <= 75, "a run that crashed after 75 studies left \(left) in the history")
            // Quitting.
            var closing = history
            let report = engine.reportSoFar!
            closing.record(report, scheduled: true)
            try writer.write(closing, revision: 1000)
            try writer.write(history, revision: 999)
            check(report.status == .cancelled && report.results.count >= 75 && report.totalStudies == 120, "the report on quitting: \(report.status), \(report.results.count) studies")
            let kept = try store.load().history
            check(Set(kept.studies[nodeID]!.keys) == Set(report.results.map(\.study.studyInstanceUID)), "quitting left \(kept.studies[nodeID]!.count) of \(report.results.count) studies")
            check(kept.runs.count == 1 && kept.runs[0].status == "cancelled" && kept.runs[0].sent == report.sentCount && kept.runs[0].wasScheduled, "the summary on quitting: \(kept.runs)")
            await engine.resume()
        }
        let report = await run.value
        check(finished == 120 && report.status == .succeeded && engine.reportSoFar == report, "the whole run: \(finished) studies, \(report.status)")
        var whole = BackupHistory()
        whole.record(report, scheduled: false, fullDatabaseBackup: true)
        history.record(report, scheduled: false, fullDatabaseBackup: true)
        check(history == whole && whole.runs.count == 1 && whole.studies[nodeID]?.count == 120, "a run recorded study by study leaves another history")
        // An incremental run that finds nothing new has nothing to save.
        await bench.run()
        await bench.run(BackupSettings(), .incremental)
        check(!history.record(bench.report.results[0], to: nodeID), "an unchanged study counts as something to save: \(bench.report.results[0].outcome)")
    }

    static func destinations(_ strings: URL) {
        func node(_ id: String) -> BackupDestination {
            BackupDestination(id: id, name: "", aeTitle: "", host: "", port: 0, acceptsSend: true, acceptsQuery: true)
        }
        // The port of B was corrected in Locations.
        let listed = [node("A@h:1"), node("B@h:3")], saved = "B@h:2"
        check(DestinationSelection(saved: saved, among: listed) == .missing(saved), "another node is shown for the one that is gone")
        check(DestinationSelection(saved: "B@h:3", among: listed) == .listed(1), "the saved node is not shown")
        check(DestinationSelection(saved: nil, among: listed) == .nothing && DestinationSelection(saved: saved, among: []) == .missing(saved), "no node saved, or none listed")
        // The time, the attempts or a box changes, whatever node the menu shows.
        for chosen in [nil, "A@h:1"] {
            check(DestinationSelection.saved(saved, chosen: chosen, inDestinationMenu: false) == saved, "another control changed the destination")
        }
        check(DestinationSelection.saved(saved, chosen: "B@h:3", inDestinationMenu: true) == "B@h:3", "the node chosen was not saved")
        check(DestinationSelection.saved(saved, chosen: nil, inDestinationMenu: true) == saved, "the missing node was forgotten")
        for language in ["en", "pt-BR"] {
            L10n.configure(bundle: Bundle(url: strings.appendingPathComponent("\(language).lproj"))!)
            for key in ["window.destinationMissing", "window.destinationMissingNote"] {
                check(L10n.format(key, saved).contains(saved), "\(language): \(key) does not name the node")
            }
        }
    }

    static func texts(_ strings: URL) async throws {
        for (language, former) in [("en", "already"), ("pt-BR", "já no destino")] {
            L10n.configure(bundle: Bundle(url: strings.appendingPathComponent("\(language).lproj"))!)
            let bench = Bench()
            bench.mac.add("1", "1.1", 2)
            await bench.node.fill("1", "1.1", 2)
            await bench.run()
            check(bench.outcome() == .skipped(.alreadyOnDestination), "as many images: \(bench.outcome()!)")
            check(L10n.format("notice.lateBackup", "2:00", "9:00").contains("2:00") && L10n.format("notice.lateBackup", "2:00", "9:00").contains("9:00"), "\(language): the notice of a late backup")
            let both = BackupSetupError.scheduledForAnotherDatabase(scheduled: "Main", selected: "Teaching").errorDescription ?? ""
            check(both.contains("Main") && both.contains("Teaching"), "\(language): the notice does not name both databases: \(both)")
            let silent = L10n.format("failure.destinationSilent", 5, "refused")
            check(silent.contains("5") && silent.contains("refused"), "\(language): the reason of a silent destination: \(silent)")
            check(BackupReportFormatter.text(for: bench.report, destinationName: "N").contains("Main database"), "\(language): the copied report does not name the database")
            let window = [BackupReportFormatter.summary(of: bench.report), L10n.string("verification.studyLevel"), L10n.string("verification.seriesLevel")]
            let exports = try ReportExport.allCases.map { String(decoding: try $0.data(for: bench.report), as: UTF8.self) }
            for text in window + exports + [BackupReportFormatter.text(for: bench.report, destinationName: "N")] {
                check(!text.localizedCaseInsensitiveContains(former), "\(language) still says the study is there: \(text.prefix(300))")
            }
        }
    }

    static func leftOut(_ strings: URL) async throws {
        let bench = Bench()
        bench.mac.add("1", "1.1", 2)
        let contents = try await bench.mac.contents(ofStudy: "1")
        let added = [1.7e9, 1.8e9].map(Date.init(timeIntervalSince1970:))
        let studies = added.map { BackupStudy(studyInstanceUID: "1", imageCount: 2, dateAdded: $0) }
        var other = contents
        other.files = contents.files.map { file in
            let url = file.url.appendingPathExtension("copy")
            try! FileManager.default.copyItem(at: file.url, to: url)
            return InstanceFile(series: file.series, sop: file.sop, url: url)
        }
        let same = LocalStudyContents(joining: [(studies[0], contents), (studies[1], other)])
        check(same.leftOut.isEmpty && same.series == contents.series && same.files == contents.files, "the same files twice: \(same)")
        try Data("anonymized".utf8).write(to: other.files[1].url)
        let joined = LocalStudyContents(joining: [(studies[0], contents), (studies[1], other)])
        check(joined.leftOut == [studies[1]] && joined.files == contents.files, "another file for an instance: \(joined)")

        var result = StudyResult(study: studies[0], outcome: .sent(instances: 2), attempts: 1)
        result.leftOut = joined.leftOut
        let report = BackupReport(destinationNodeID: nodeID, startedAt: .now, finishedAt: .now, totalStudies: 1, results: [result], wasCancelled: false)
        for language in ["en", "pt-BR"] {
            L10n.configure(bundle: Bundle(url: strings.appendingPathComponent("\(language).lproj"))!)
            check(BackupReportFormatter.summary(of: report).contains(L10n.format("status.leftOut", 1)), "\(language): the summary")
            let text = BackupReportFormatter.text(for: report, destinationName: "N")
            check(text.contains(L10n.string("report.leftOut")) && !text.contains("report.leftOut") && !text.contains("status.leftOut")
                  && added.allSatisfy { text.contains($0.formatted(date: .abbreviated, time: .standard)) }, "\(language): the report: \(text)")
        }
    }

    static func main() async throws {
        await madeHere()
        await localizers()
        await nodesThatDoNotCount()
        await failures()
        await silentDestination()
        try await databases()
        try settings()
        try await interrupted()
        try missedBackups()
        destinations(URL(fileURLWithPath: CommandLine.arguments[1]))
        try await texts(URL(fileURLWithPath: CommandLine.arguments[1]))
        try await leftOut(URL(fileURLWithPath: CommandLine.arguments[1]))
        if !failed { print("ok") }
    }
}
'''

with tempfile.TemporaryDirectory(prefix='isix-backup-') as directory:
    folder = Path(directory)
    (folder / 'driver.swift').write_text(DRIVER, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-module-name', 'IsiXBackup', '-parse-as-library', '-suppress-warnings', '-swift-version', '6',
                            '-target', 'arm64-apple-macos15.0', '-module-cache-path', str(folder / 'cache'),
                            *map(str, sorted((plugin / 'IsiXBackupCore').rglob('*.swift'))), str(folder / 'driver.swift'),
                            '-o', str(folder / 'tool')], capture_output=True, text=True)
    if built.returncode != 0:
        print('FAIL: the core does not compile with the test\'s Mac and node\n' + built.stderr[-3500:])
        sys.exit(1)
    ran = subprocess.run([str(folder / 'tool'), str(plugin / 'IsiXBackupPlugin/Resources')], capture_output=True, text=True, timeout=120)
    if ran.stdout.strip() != 'ok':
        print((ran.stdout + ran.stderr)[-4000:])
        sys.exit(1)
print('PASS: IsiX Backup sends what the destination lacks and what changed here, and records only what is there')
