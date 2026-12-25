//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXContracts

/// The ROIs of a series the viewer has left for other slices, saved a few
/// images at a time on the main thread.
///
/// A plane change or another series in the same viewer saved every changed
/// image's ROIs as DICOM SR, then added the files to the database, before the
/// new slices showed: with the thousands of brushes of a segmentation, more
/// than a second with the main thread held. The job keeps its own copy of the
/// lists, writes the SR files of `imagesPerTurn` images per turn of the main
/// run loop, then adds them to the database `imagesPerTurn` at a time, the last
/// group with the notification that refreshes the database window. Core Data
/// stays on the main thread, as for the synchronous save. A job still running
/// when the application quits is finished then.
///
/// The viewer let its lists go: a job that ends with ROIs that could not be
/// written holds the only copy. It stays in `unsaved`, and the user is asked
/// about it (ViewerUnsavedROIs), until its ROIs are written or given up.
///
/// An automatic save (ViewerROIAutosave) is a job of a viewer that goes on
/// showing the series, its `Watcher`: it takes fewer images per turn and none
/// while the user drags, posts no notification, and asks nothing, since the
/// viewer has the ROIs and saves them again.
@MainActor
final class ROISaveJob {
    static let imagesPerTurn = 25

    /// The viewer an automatic save works for.
    struct Watcher {
        static let imagesPerTurn = 5
        /// How long the job waits for a drag to end.
        static let pause: TimeInterval = 0.25
        /// Whether the user is dragging.
        let isBusy: () -> Bool
        /// The ROIs of a slice are stored, as this archive has them.
        let saved: (Int, Data) -> Void
        /// The job ended, with the last file it added to the database.
        let ended: (String?) -> Void
    }

    private static var running: [ObjectIdentifier: ROISaveJob] = [:]
    /// The jobs that ended with ROIs not saved, in the order they ended.
    private(set) static var unsaved: [ROISaveJob] = []

    private let snapshot: ViewerController.ROISaveSnapshot
    private var next = 0
    private var written: [(path: String, image: ROIImageReference, slice: Int, archive: Data)] = []
    private let watcher: Watcher?
    private var added = 0
    /// The images whose ROIs could not be saved, and why.
    private(set) var failures: [ROIImageReference: ROIArchiveFailure] = [:]
    private var hasEnded = false

    init(snapshot: ViewerController.ROISaveSnapshot, for watcher: Watcher? = nil) {
        self.snapshot = snapshot
        self.watcher = watcher
    }

    private var imagesPerTurn: Int { watcher == nil ? Self.imagesPerTurn : Watcher.imagesPerTurn }

    var isFinished: Bool { next >= snapshot.fileList.count && added >= written.count }

    func start() {
        Self.running[ObjectIdentifier(self)] = self
        schedule()
    }

    /// Keeps the ROIs of `snapshot`, which a save at once could not write, for
    /// the question put to the user; nothing without `failures`.
    static func keep(_ snapshot: ViewerController.ROISaveSnapshot, failures: [ROIImageReference: ROIArchiveFailure]) {
        let job = ROISaveJob(snapshot: snapshot)
        job.failures = failures
        job.next = snapshot.fileList.count
        job.ended()
    }

    /// The job wrote and indexed what it could. Indexing can load the same
    /// images in a viewer, which finishes the job from inside its last turn:
    /// it ends once.
    private func ended() {
        Self.running[ObjectIdentifier(self)] = nil
        guard !hasEnded else { return }
        hasEnded = true
        if let watcher {
            if !failures.isEmpty { NSLog("saveROI: %ld images not saved for now", failures.count) }
            return watcher.ended(written.last { failures[$0.image] == nil }?.path)
        }
        if !failures.isEmpty { Self.unsaved.append(self) }
        // The last to end asks for all: a 4D series left has a job for each time point.
        guard Self.running.isEmpty, !Self.unsaved.isEmpty else { return }
        // Not from here: the main queue, or a viewer reading its ROIs, is waiting.
        onMainRunLoop { ViewerUnsavedROIs.askAboutLeftSeries() }
    }

    /// Writes again the ROIs that could not be.
    func retry() {
        let images = Set(failures.keys)
        N2ManagedObjectContextPerformAndWait(snapshot.database.managedObjectContext) {
            self.failures = ViewerROIArchives.write(self.snapshot, only: images).failures
        }
        if failures.isEmpty { Self.giveUp([self]) }
    }

    /// Lets go of `jobs`, saved or not.
    static func giveUp(_ jobs: [ROISaveJob]) {
        unsaved.removeAll { job in jobs.contains { $0 === job } }
    }

    private func schedule() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard Self.running[ObjectIdentifier(self)] != nil else { return }
                if self.watcher?.isBusy() == true {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Watcher.pause) { MainActor.assumeIsolated { self.schedule() } }
                    return
                }
                self.step()
                if self.isFinished { self.ended() } else { self.schedule() }
            }
        }
    }

    /// One turn: the SR files of the next images, or, once all are written,
    /// the next files added to the database. That of an automatic save is
    /// silent: told of the ROIs it reads, the viewers would save again.
    func step() {
        if watcher == nil { takeTurn() } else { Self.readingSilently { takeTurn() } }
    }

    /// Runs `body`, which reads stored ROIs to compare or write them. They are
    /// in no list: nobody hears of them as they are read, nor as they go.
    static func readingSilently(_ body: () -> Void) {
        ROI.decodingQuietly { ROI.releasingAnnounced { autoreleasepool(invoking: body) } }
    }

    private func takeTurn() {
        let database = snapshot.database
        N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
            if self.next < self.snapshot.fileList.count {
                let end = min(self.next + self.imagesPerTurn, self.snapshot.fileList.count)
                for i in self.next..<end {
                    guard let reference = self.snapshot.fileList[i].map(ViewerROIArchiveStore.reference(of:)) else { continue }
                    switch ViewerController.archiveROIs(of: i, in: self.snapshot) {
                    case .unchanged: break
                    case let .written(path, archive):
                        // Without a path the stored ROIs already are what the viewer has.
                        if let path { self.written.append((path, reference, i, archive)) } else { self.watcher?.saved(i, archive) }
                    case let .failed(failure): self.failures[reference] = failure
                    }
                }
                self.next = end
            } else if self.added < self.written.count {
                let end = min(self.added + self.imagesPerTurn, self.written.count)
                let files = self.written[self.added..<end]
                // Posting the index notification can synchronously reload a viewer.
                self.added = end
                let indexed = ViewerROIArchives.completes {
                    let isAnnounced = self.watcher == nil && end == self.written.count
                    DatabaseIngest.process.index(files.map(\.path), preset: isAnnounced ? .generated : .generatedQuiet, in: database)
                }
                if indexed { for file in files { self.watcher?.saved(file.slice, file.archive) } }
                // Files the database did not take leave their images without ROIs.
                if !indexed { for file in files { self.failures[file.image] = .notWritten } }
            }
        }
    }

    /// Finish writing and indexing before opening the same archives again.
    /// Saves on unrelated images keep their normal run-loop schedule.
    static func finishPending(in store: ViewerROIArchiveStore) {
        for (key, job) in running where job.snapshot.store.overlaps(store) {
            running[key] = nil
            while !job.isFinished { job.step() }
            job.ended()
        }
    }

    /// Finishes the jobs still running of a series with an image `isLeaving`
    /// takes: its files are about to be listed.
    static func finishRunning(where isLeaving: (DicomImage) -> Bool) {
        for (key, job) in running where job.snapshot.fileList.contains(where: { $0.map(isLeaving) ?? false }) {
            running[key] = nil
            while !job.isFinished { job.step() }
            job.ended()
        }
    }

    /// Finishes every job still running, those `unsaved` left to ask about.
    static func finishRunning() {
        let jobs = running.values
        running.removeAll()
        for job in jobs {
            while !job.isFinished { job.step() }
            job.ended()
        }
    }

    /// Finishes every job still running: the application quits, and asks now
    /// about what could not be saved, no run loop being left to ask later.
    @objc static func finishAll() {
        finishRunning()
        ViewerUnsavedROIs.askBeforeQuitting()
    }

    static var runningCount: Int { running.count }
}

/// For the Objective-C side.
@objc(HorosROISaveJobs)
public final class ROISaveJobs: NSObject {
    @MainActor @objc public static func finishAll() { ROISaveJob.finishAll() }
    /// Jobs not finished yet.
    @MainActor @objc public static var runningCount: Int { ROISaveJob.runningCount }
}

// MARK: - ROIs that could not be saved

/// The ROIs that could not be written: a full disk, a data folder unmounted or
/// without permission, a study without its UID. The viewer that closes, or the
/// save of a series it left (ROISaveJob), holds the only copy, so the user is
/// asked before it goes: one question for all of them, with how many images
/// and why, that a save that failed again puts again.
@MainActor enum ViewerUnsavedROIs {
    typealias Failures = [ROIImageReference: ROIArchiveFailure]

    enum Answer {
        case tryAgain
        case discard
    }

    /// The question is on screen: what fails meanwhile waits for its answer.
    private static var isAsking = false
    /// The viewers whose ROIs were given up in the question put for every
    /// viewer closing at once: they are not asked about again as they close.
    private static var givenUp: Set<ObjectIdentifier> = []

    /// Saves the ROIs of `viewer`, whose window closes, and asks about those
    /// that could not be, before the viewer lets them go. `others` is nil when
    /// only this one closes. When every viewer does (Close All, a quit) it is
    /// those that close after it: once one fails they are saved too, with the
    /// series left for other slices, so that one question is put for all.
    static func save(closing viewer: ViewerController, before others: [ViewerController]?) {
        let failures = save(viewer)
        let wasGivenUp = givenUp.remove(ObjectIdentifier(viewer)) != nil
        if others == nil { givenUp.removeAll() }
        guard !failures.isEmpty, !wasGivenUp else { return }

        var failing = [(viewer: viewer, failures: failures)]
        if let others {
            for other in others { other.horos_imageView?.stopROIEditingForce(true) }
            failing += others.map { ($0, save($0)) }
            ROISaveJob.finishRunning()
        }
        while true {
            failing.removeAll { $0.failures.isEmpty }
            let jobs = others == nil ? [] : ROISaveJob.unsaved
            let all = merged(failing.map(\.failures) + jobs.map(\.failures))
            if all.isEmpty { return }
            if answer(all, failing.map(\.viewer)) == .discard {
                givenUp.formUnion(failing.map { ObjectIdentifier($0.viewer) }.filter { $0 != ObjectIdentifier(viewer) })
                ROISaveJob.giveUp(jobs)
                // What failed while the question was on screen has one of its own.
                if !ROISaveJob.unsaved.isEmpty { onMainRunLoop { askAboutLeftSeries() } }
                return
            }
            failing = failing.map { ($0.viewer, save($0.viewer)) }
            for job in jobs { job.retry() }
        }
    }

    /// Asks about the ROIs of the series the viewers left for other slices.
    /// Never from a block of the main queue: the question is modal.
    static func askAboutLeftSeries() {
        while !isAsking, !ROISaveJob.unsaved.isEmpty {
            let jobs = ROISaveJob.unsaved
            if answer(merged(jobs.map(\.failures)), []) == .discard {
                ROISaveJob.giveUp(jobs)
            } else {
                for job in jobs { job.retry() }
            }
        }
    }

    /// Asks now: no pass of the run loop is left to ask later.
    static func askBeforeQuitting() {
        askAboutLeftSeries()
    }

    private static func answer(_ failures: Failures, _ viewers: [ViewerController]) -> Answer {
        isAsking = true
        defer { isAsking = false }
        return ViewerUnsavedROIsAlert(failures: failures, viewers: viewers).run()
    }

    private static func merged(_ all: [Failures]) -> Failures {
        all.reduce(into: [:]) { $0.merge($1) { first, _ in first } }
    }

    /// Saves every time point of `viewer`; answers what could not be.
    private static func save(_ viewer: ViewerController) -> Failures {
        var failures: Failures = [:]
        for movieIndex in 0..<max(Int(viewer.horos_maxMovieIndex), 0) {
            failures.merge(ViewerROIArchives.save(viewer, movieIndex: movieIndex, later: false)) { first, _ in first }
        }
        return failures
    }
}

// MARK: - Alert

/// The question about ROIs that could not be saved, on screen.
@MainActor struct ViewerUnsavedROIsAlert {
    let failures: ViewerUnsavedROIs.Failures
    let viewers: [ViewerController]

    /// Exporting keeps the question on screen: the ROIs are still not in the database.
    func run() -> ViewerUnsavedROIs.Answer {
        while true {
            switch alert().runModal() {
            case .alertFirstButtonReturn: return .tryAgain
            case .alertThirdButtonReturn: export()
            default: return .discard
            }
        }
    }

    private func alert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = String(format: NSLocalizedString("The ROIs of %ld image(s) could not be saved.", comment: "Alert when the ROIs of a viewer that closes, or of the series it left, cannot be written in the database"), failures.count)
        let lost = NSLocalizedString("What was drawn or changed on them since the last save is lost if you do not save.", comment: "Alert about ROIs that could not be saved")
        alert.informativeText = (reasons + [lost]).joined(separator: "\n\n")
        alert.addButton(withTitle: NSLocalizedString("Try Again", comment: "Alert about ROIs that could not be saved: saves them again"))
        alert.addButton(withTitle: viewers.isEmpty ? NSLocalizedString("Discard ROI Changes", comment: "Alert about ROIs that could not be saved: gives them up")
                                                   : NSLocalizedString("Close Without Saving", comment: "Alert about ROIs that could not be saved: closes the viewer and gives them up"))
        if !viewers.isEmpty { alert.addButton(withTitle: NSLocalizedString("Export ROIs as JSON...", comment: "")) }
        return alert
    }

    /// Why, each reason once, in an order that does not change.
    private var reasons: [String] {
        Set(failures.values.map(Self.reason)).sorted()
    }

    private static func reason(_ failure: ROIArchiveFailure) -> String {
        switch failure {
        case .studyWithoutUID:
            return NSLocalizedString("The study has no Study Instance UID, which the file of its ROIs needs.", comment: "Why ROIs could not be saved")
        case .unreadableArchive:
            return NSLocalizedString("The file with the ROIs saved before cannot be read, and is not written over.", comment: "Why ROIs could not be saved")
        case let .folderNotWritable(folder):
            return String(format: NSLocalizedString("The folder %@ is not available or cannot be written to.", comment: "Why ROIs could not be saved"), folder)
        case let .volumeFull(folder):
            return String(format: NSLocalizedString("There is no space left on the disk of the folder %@.", comment: "Why ROIs could not be saved"), folder)
        case .notWritten:
            return NSLocalizedString("The file with the ROIs could not be written.", comment: "Why ROIs could not be saved")
        }
    }

    /// A file for each viewer, in the interchange format of ROI > Export.
    private func export() {
        for viewer in viewers {
            let panel = ViewerROIInterchange.exportPanel(for: viewer)
            guard panel.runModal() == .OK, let url = panel.url else { return }
            ViewerROIInterchange.exportTelling(viewer, to: url)
        }
    }
}
