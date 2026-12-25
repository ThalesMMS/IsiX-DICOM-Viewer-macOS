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

import CoreData
import Foundation

/// Retrieve-and-view on the host viewer, as one session per requested item, and
/// what the viewers say of every other transfer to this computer.
///
/// Double-clicking a query result starts the configured transport and opens the
/// existing 2D viewer as soon as anything viewable has landed. This type keeps
/// the bookkeeping that the query window, the database importer and the viewer
/// need to agree on, and nothing else: which items are pending, what state each
/// transfer is in, how often the open viewer may reload, and which image the
/// operator was looking at. It opens no window, imports no file and holds no
/// pixels; the query controller, the importer and the viewer keep doing those.
///
/// The state is what the overlay says, so an open viewer never passes for a
/// finished retrieve: *receiving* (instances still expected), *interrupted*
/// (cancelled or ended with losses), *complete* (every expected instance
/// imported and the inventory confirmed) or *unverified* (the peer's counters
/// agree but no confirmed inventory exists).
///
/// A retrieve nobody double-clicked (the plain Retrieve command, the history, a
/// link, an automatic one) has a session too, from its transfer: whoever opens
/// the study meanwhile sees that it is arriving, or that it ended short. It
/// waits to open nothing, hurries no import, and is forgotten once it has ended
/// whole, or with nothing to compare what arrived with.

@objc public enum RetrieveViewingPhase: Int {
    case waiting = 0      // transfer started, nothing local yet
    case receiving        // viewer open, more instances expected
    case interrupted      // cancelled or ended with losses
    case complete         // every expected instance imported, inventory confirmed
    case unverified       // ended without losses reported, inventory unconfirmed
}

@objc(HorosRetrieveViewingState)
public final class RetrieveViewingState: NSObject {
    @objc public let studyInstanceUID: String
    @objc public let seriesInstanceUID: String
    @objc public let phase: RetrieveViewingPhase
    @objc public let localCount: Int
    @objc public let expectedCount: Int
    @objc public let failedCount: Int
    @objc public let inventoryConfirmed: Bool
    @objc public let viewerOpened: Bool
    /// Asked for by a double click, which opens it; false for a transfer the
    /// viewers only follow.
    let opensViewer: Bool

    init(studyInstanceUID: String, seriesInstanceUID: String, phase: RetrieveViewingPhase, localCount: Int,
         expectedCount: Int, failedCount: Int, inventoryConfirmed: Bool, viewerOpened: Bool, opensViewer: Bool) {
        self.studyInstanceUID = studyInstanceUID; self.seriesInstanceUID = seriesInstanceUID; self.phase = phase
        self.localCount = localCount; self.expectedCount = expectedCount; self.failedCount = failedCount
        self.inventoryConfirmed = inventoryConfirmed; self.viewerOpened = viewerOpened
        self.opensViewer = opensViewer
        super.init()
    }

    /// What the viewer draws over the image. Empty when nothing is in flight
    /// and the retrieve ended complete, so a finished series looks like any other.
    @objc public var overlayText: String { overlayText(localCount: localCount) }

    /// The same for a viewer that shows `shown` instances: that many are here
    /// before the transfer has counted any.
    func overlayText(showing shown: () -> Int) -> String {
        overlayText(localCount: localCount > 0 ? localCount : shown())
    }

    private func overlayText(localCount: Int) -> String {
        let expected = expectedCount > 0 ? " of \(expectedCount)" : ""
        switch phase {
        case .waiting:
            return NSLocalizedString("Retrieving: waiting for the first image", comment: "retrieve and view overlay")
        case .receiving:
            return String(format: NSLocalizedString("Receiving: %ld%@ instances available, transfer in progress", comment: "retrieve and view overlay"),
                          localCount, expected)
        case .interrupted:
            let losses = failedCount > 0
                ? String(format: NSLocalizedString(", %ld failed", comment: "retrieve and view overlay"), failedCount) : ""
            return String(format: NSLocalizedString("Transfer interrupted: %ld%@ instances available%@", comment: "retrieve and view overlay"),
                          localCount, expected, losses)
        case .complete:
            return ""
        case .unverified:
            return String(format: NSLocalizedString("Transfer ended: %ld instances available, completeness not verified", comment: "retrieve and view overlay"),
                          localCount)
        }
    }

    /// True while MPR/3D must not assume a complete volume.
    @objc public var isPartial: Bool { phase == .waiting || phase == .receiving || phase == .interrupted }
}

/// A reconstruction consumes a snapshot. Even a confirmed inventory cannot
/// make an older set of pixels current. A study-level count is never compared
/// with the number of frames in a series.
enum ReconstructionSourceStatus: Int, Comparable {
    case local, complete, unverified, receiving, interrupted, stale

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    static func status(_ state: RetrieveViewingState?, changed: Bool, wasTracked: Bool) -> Self {
        if changed { return .stale }
        guard let state else { return wasTracked ? .unverified : .local }
        switch state.phase {
        case .waiting, .receiving: return .receiving
        case .interrupted: return .interrupted
        case .unverified: return .unverified
        case .complete: return state.inventoryConfirmed ? .complete : .unverified
        }
    }

    var permitsWholeVolume: Bool { self == .local || self == .complete }

    var message: String {
        switch self {
        case .local: return ""
        case .complete: return NSLocalizedString("Source inventory confirmed", comment: "")
        case .receiving: return NSLocalizedString("Preview · receiving source images", comment: "")
        case .interrupted: return NSLocalizedString("Preview · transfer interrupted", comment: "")
        case .unverified: return NSLocalizedString("Preview · source inventory unverified", comment: "")
        case .stale: return NSLocalizedString("Source changed · reopen from the updated 2D viewer", comment: "")
        }
    }
}

/// Reloads of an open viewer are coalesced: at most one per `delay`, and never
/// deferred past `maxDeferral` after the first request, so a steady stream of
/// arrivals still reaches the screen. Pure logic with an injectable clock.
@objc(HorosRefreshCoalescer)
public final class RefreshCoalescer: NSObject {
    @objc public let delay: TimeInterval
    @objc public let maxDeferral: TimeInterval
    private var firstPending: TimeInterval?
    private var lastRequest: TimeInterval?
    private var lastApplied: TimeInterval?
    private(set) var appliedCount = 0

    @objc public init(delay: TimeInterval, maxDeferral: TimeInterval) {
        self.delay = max(0.05, delay)
        self.maxDeferral = max(self.delay, maxDeferral)
        super.init()
    }

    /// The source's defaults: half a second between reloads, two seconds at most.
    @objc public static func standard() -> RefreshCoalescer { RefreshCoalescer(delay: 0.5, maxDeferral: 2) }

    /// Records a request at `now` and returns how long to wait before applying:
    /// 0 when it may run now, otherwise the remaining delay.
    @objc public func request(at now: TimeInterval) -> TimeInterval {
        if firstPending == nil { firstPending = now }
        lastRequest = now
        return waitBeforeApplying(at: now)
    }

    @objc public func waitBeforeApplying(at now: TimeInterval) -> TimeInterval {
        guard let first = firstPending else { return 0 }
        if now - first >= maxDeferral { return 0 }
        guard let applied = lastApplied else { return 0 }   // the first reload runs at once
        let remaining = delay - (now - applied)
        return remaining > 0 ? min(remaining, maxDeferral - (now - first)) : 0
    }

    @objc public var hasPendingRequest: Bool { firstPending != nil }

    /// Called when the reload actually ran.
    @objc public func applied(at now: TimeInterval) {
        lastApplied = now; firstPending = nil; lastRequest = nil; appliedCount += 1
    }

    @objc public var appliedReloads: Int { appliedCount }
}

// @unchecked Sendable: `shared` is used by the transfer, import and viewer
// threads. Every stored property but the constants is read and written only
// between `lock.lock()` and `lock.unlock()`.
@objc(HorosRetrieveViewing)
public final class RetrieveViewing: NSObject, @unchecked Sendable {
    @objc public static let shared = RetrieveViewing()
    @objc public static let stateDidChangeNotification = Notification.Name("HorosRetrieveViewingStateDidChange")
    /// The transfer of a whole study has ended, and nobody calls
    /// `transferEnded` for what was asked of it later. The object is the study's
    /// UID; posted on the thread of the transfer.
    static let studyTransferDidFinishNotification = Notification.Name("HorosStudyTransferDidFinish")

    private struct Entry {
        var seriesInstanceUID: String
        var phase: RetrieveViewingPhase
        var localCount = 0
        var expectedCount = 0
        var failedCount = 0
        var inventoryConfirmed = false
        var viewerOpened = false
        /// Double-clicked: a viewer opens on its first image.
        var opensViewer = true
        /// The transfers of the item to this computer under way.
        var transfers = 0
        var cancelled = false
        var startedAt: TimeInterval
        var firstImageAt: TimeInterval?
        var finishedAt: TimeInterval?
        var reloads = 0

        /// The transfer runs (or just ended) and the viewer it opens is not yet open.
        var isPending: Bool { opensViewer && !viewerOpened && finishedAt == nil }
    }

    /// Guards `entries`, `lastImportNudge` and `lastShownStudyChecks`.
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var lastImportNudge: TimeInterval = 0
    /// When the main thread was last asked whether a viewer shows each study.
    private var lastShownStudyChecks: [String: TimeInterval] = [:]

    private static func key(_ study: String, _ series: String) -> String { study + "|" + series }

    // MARK: pending items

    /// The item was double-clicked. Idempotent for the same study/series. A
    /// transfer the viewers only followed becomes one that opens a viewer.
    @objc(beginStudyUID:seriesUID:at:)
    @discardableResult
    public func begin(studyUID: String, seriesUID: String, at now: TimeInterval) -> Bool {
        guard !studyUID.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        let key = Self.key(studyUID, seriesUID)
        if var existing = entries[key], existing.finishedAt == nil {
            if existing.opensViewer { return false }
            existing.opensViewer = true
            existing.viewerOpened = false
            existing.startedAt = now
            existing.firstImageAt = nil
            entries[key] = existing
            return true
        }
        entries[key] = Entry(seriesInstanceUID: seriesUID, phase: .waiting, startedAt: now)
        return true
    }

    /// Pending: transfer running (or just ended) and the viewer is not yet open.
    @objc public var pendingStudyUIDs: [String] {
        lock.lock(); defer { lock.unlock() }
        return entries.filter { $0.value.isPending }.map { $0.key.components(separatedBy: "|")[0] }
    }

    @objc(isPendingStudyUID:seriesUID:)
    public func isPending(studyUID: String, seriesUID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return entries[Self.key(studyUID, seriesUID)]?.isPending ?? false
    }

    /// Whether a database batch carrying these studies concerns a pending item.
    @objc(concernsPendingStudyUIDs:)
    public func concernsPending(studyUIDs: [String]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let wanted = Set(studyUIDs)
        return entries.contains { entry in
            entry.value.isPending && wanted.contains(entry.key.components(separatedBy: "|")[0])
        }
    }

    // MARK: transfers

    /// Images of the item begin to arrive at this computer, whoever asked for
    /// them. The session of a double click is the item's; without one, it has a
    /// session that opens nothing.
    func transferBegan(studyUID: String, seriesUID: String, at now: TimeInterval) {
        guard !studyUID.isEmpty else { return }
        let key = Self.key(studyUID, seriesUID)
        lock.lock()
        if seriesUID.isEmpty {
            // The study brings its series again: what an earlier retrieve of
            // one of them left out no longer answers for it.
            entries = entries.filter { !($0.key.hasPrefix(key) && $0.key != key && $0.value.finishedAt != nil && $0.value.phase != .complete) }
        }
        if let existing = entries[key], existing.finishedAt == nil {
            entries[key]?.transfers += 1
        } else {
            entries[key] = Entry(seriesInstanceUID: seriesUID, phase: .receiving, opensViewer: false, transfers: 1, startedAt: now)
        }
        lock.unlock()
        notify(studyUID)
    }

    /// A transfer that `transferBegan` announced has ended; the item's session
    /// ends with the last one under way. When who asked for it calls
    /// `transferEnded` later, that ends instead the session of a double click
    /// (`settles`), whose last images may still have to open the viewer, and
    /// that of a transfer that may go on (`resumes`).
    func transferFinished(studyUID: String, seriesUID: String, settles: Bool, resumes: Bool, cancelled: Bool, expected: Int, failed: Int,
                          inventoryConfirmed: Bool, localCount: Int, at now: TimeInterval) {
        update(studyUID, seriesUID, direct: true) { entry in
            entry.transfers = max(entry.transfers - 1, 0)
            guard entry.transfers == 0, !resumes, !(settles && entry.opensViewer) else { return }
            Self.end(&entry, cancelled: cancelled, expected: expected, failed: failed, inventoryConfirmed: inventoryConfirmed,
                     localCount: localCount, at: now)
        }
        if !settles && seriesUID.isEmpty { NotificationCenter.default.post(name: Self.studyTransferDidFinishNotification, object: studyUID) }
    }

    // MARK: transitions

    @objc(viewerOpenedForStudyUID:seriesUID:localCount:at:)
    public func viewerOpened(studyUID: String, seriesUID: String, localCount: Int, at now: TimeInterval) {
        update(studyUID, seriesUID) { entry in
            entry.viewerOpened = true
            entry.localCount = max(entry.localCount, localCount)
            if entry.firstImageAt == nil { entry.firstImageAt = now }
            if entry.finishedAt == nil { entry.phase = .receiving }
        }
    }

    /// The viewer reloaded with `localCount` images of the series it shows.
    /// That is the item's count only when the item is that series: a study
    /// item holds every series, and keeps its own count.
    @objc(localCountChangedForStudyUID:seriesUID:localCount:)
    public func localCountChanged(studyUID: String, seriesUID: String, localCount: Int) {
        lock.lock(); let direct = entries[Self.key(studyUID, seriesUID)] != nil; lock.unlock()
        update(studyUID, seriesUID) { entry in
            if direct { entry.localCount = localCount }
            entry.reloads += 1
            if entry.finishedAt != nil { entry.phase = Self.finalPhase(entry) }
        }
    }

    /// The index holds `localCount` of what the item's retrieve asked for: an
    /// import that ended after the transfer did is counted, and the item's
    /// state follows it.
    @objc(importedCountChangedForStudyUID:seriesUID:localCount:)
    public func importedCountChanged(studyUID: String, seriesUID: String, localCount: Int) {
        update(studyUID, seriesUID, direct: true) { entry in
            guard localCount > entry.localCount else { return }
            entry.localCount = localCount
            if entry.finishedAt != nil { entry.phase = Self.finalPhase(entry) }
        }
    }

    /// The transfer thread ended. `failed` counts sub-operations the peer or the
    /// receiver reported as failed; `expected` the peer's announced total.
    /// Nothing ends while another transfer of the item is under way: that one
    /// ends it. One that has ended is changed only by a confirmed listing: a
    /// retrieve refused later interrupted nothing.
    @objc(transferEndedForStudyUID:seriesUID:cancelled:received:expected:failed:inventoryConfirmed:localCount:at:)
    public func transferEnded(studyUID: String, seriesUID: String, cancelled: Bool, received: Int, expected: Int,
                              failed: Int, inventoryConfirmed: Bool, localCount: Int, at now: TimeInterval) {
        update(studyUID, seriesUID, direct: true) { entry in
            guard entry.transfers == 0, entry.finishedAt == nil || (inventoryConfirmed && !cancelled) else { return }
            Self.end(&entry, cancelled: cancelled, expected: expected, failed: failed, inventoryConfirmed: inventoryConfirmed,
                     localCount: localCount, at: now)
        }
    }

    private static func end(_ entry: inout Entry, cancelled: Bool, expected: Int, failed: Int, inventoryConfirmed: Bool,
                            localCount: Int, at now: TimeInterval) {
        entry.finishedAt = now
        // While it arrived, the count was of all the node listed: a confirmed
        // end leaves out what the node cannot send, which is no loss.
        entry.expectedCount = inventoryConfirmed ? expected : max(entry.expectedCount, expected)
        entry.failedCount = failed
        entry.inventoryConfirmed = inventoryConfirmed
        entry.localCount = max(entry.localCount, localCount)
        entry.cancelled = cancelled
        entry.phase = finalPhase(entry)
    }

    private static func finalPhase(_ entry: Entry) -> RetrieveViewingPhase {
        if entry.cancelled { return .interrupted }
        if entry.failedCount > 0 { return .interrupted }
        if entry.expectedCount > 0 && entry.localCount < entry.expectedCount { return .interrupted }
        if entry.inventoryConfirmed && entry.expectedCount > 0 && entry.localCount >= entry.expectedCount { return .complete }
        return .unverified
    }

    @objc(expectedCountForStudyUID:seriesUID:expected:)
    public func expectedCount(studyUID: String, seriesUID: String, expected: Int) {
        update(studyUID, seriesUID, direct: true) { entry in
            if entry.finishedAt == nil { entry.expectedCount = max(entry.expectedCount, expected) }
        }
    }

    /// The viewer that showed this item closed, or the item was dropped: the
    /// transfer itself is shared and keeps running; only the viewing stops.
    @objc(forgetStudyUID:seriesUID:)
    public func forget(studyUID: String, seriesUID: String) {
        lock.lock(); entries.removeValue(forKey: Self.key(studyUID, seriesUID)); lock.unlock()
        notify(studyUID)
    }

    @objc public func forgetAll() {
        lock.lock(); entries.removeAll(); lock.unlock()
    }

    /// Changes the session of the item; `direct`, of that item alone, and not
    /// of the study its series is of.
    private func update(_ study: String, _ series: String, direct: Bool = false, _ change: (inout Entry) -> Void) {
        lock.lock()
        var found = false
        if var entry = entries[Self.key(study, series)] {
            change(&entry)
            entries[Self.key(study, series)] = isForgotten(entry, of: study) ? nil : entry
            found = true
        } else if !direct, series.isEmpty == false, var entry = entries[Self.key(study, "")] {
            // A study item covers every series that lands under it.
            change(&entry)
            entries[Self.key(study, "")] = isForgotten(entry, of: study) ? nil : entry
            found = true
        }
        lock.unlock()
        if found { notify(study) }
    }

    /// A transfer the viewers only followed leaves nothing once it has ended
    /// without a loss known: the series looks like any other. One of a series
    /// stays while its study is said to have ended short, which it did not.
    private func isForgotten(_ entry: Entry, of study: String) -> Bool {
        guard !entry.opensViewer, entry.finishedAt != nil, entry.phase != .interrupted else { return false }
        return entry.seriesInstanceUID.isEmpty || entries[Self.key(study, "")] == nil
    }

    // The state changes on transfer, import and viewer threads; its observers are
    // viewers, which Swift stops when they are called off the main thread.
    private func notify(_ study: String) {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: study)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: study)
            }
        }
    }

    // MARK: state

    @objc(stateForStudyUID:seriesUID:)
    public func state(studyUID: String, seriesUID: String) -> RetrieveViewingState? {
        lock.lock(); defer { lock.unlock() }
        let entry = entries[Self.key(studyUID, seriesUID)] ?? entries[Self.key(studyUID, "")]
        guard let entry else { return nil }
        return RetrieveViewingState(studyInstanceUID: studyUID, seriesInstanceUID: entry.seriesInstanceUID, phase: entry.phase,
                                    localCount: entry.localCount, expectedCount: entry.expectedCount, failedCount: entry.failedCount,
                                    inventoryConfirmed: entry.inventoryConfirmed, viewerOpened: entry.viewerOpened,
                                    opensViewer: entry.opensViewer)
    }

    /// Seconds from the double-click to the first usable image, or -1.
    @objc(secondsToFirstImageForStudyUID:seriesUID:)
    public func secondsToFirstImage(studyUID: String, seriesUID: String) -> Double {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries[Self.key(studyUID, seriesUID)], let first = entry.firstImageAt else { return -1 }
        return first - entry.startedAt
    }

    @objc(reloadsForStudyUID:seriesUID:)
    public func reloads(studyUID: String, seriesUID: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return entries[Self.key(studyUID, seriesUID)]?.reloads ?? 0
    }

    // MARK: import nudging

    /// A C-STORE for a pending study just completed. The importer runs on a
    /// timer; nudging it makes the instance visible sooner. Throttled so a burst
    /// of stores asks once, and only while a double-clicked item is pending or
    /// receiving: a study nobody looks at waits for the timer.
    @objc(importNudgeWantedForStudyUID:at:)
    public func importNudgeWanted(studyUID: String, at now: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let live = entries.contains { $0.key.hasPrefix(studyUID + "|") && $0.value.opensViewer && $0.value.finishedAt == nil }
        guard live, now - lastImportNudge >= 0.5 else { return false }
        lastImportNudge = now
        return true
    }

    /// An instance arrived for a study no item waits for: a retrieve asked by a
    /// link or by the plain Retrieve command, or a peer sending on its own. A
    /// viewer may show that study all the same, which only the main thread can
    /// tell. True when it is time to ask there: at most twice a second for each
    /// study, so a burst of arrivals asks once, and a study arriving in the
    /// background does not take the turn of the one on screen.
    @objc(shownStudyCheckWantedForStudyUID:at:)
    public func shownStudyCheckWanted(studyUID: String, at now: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let last = lastShownStudyChecks[studyUID], now - last < 0.5 { return false }
        // Studies that stopped arriving are forgotten, so the list stays short.
        lastShownStudyChecks = lastShownStudyChecks.filter { now - $0.value < 60 }
        lastShownStudyChecks[studyUID] = now
        return true
    }

    // MARK: selection

    /// Instances, not frames. The index holds one image per frame of a
    /// multiframe object, while the item's expected count is of SOP instances,
    /// as the inventory's is: counting frames would let them stand in for a
    /// missing instance and call a partial study complete.
    @objc(uniqueInstanceCountOfImages:)
    public static func uniqueInstanceCount(ofImages images: [NSObject]) -> Int {
        Set(images.compactMap { image -> String? in
            guard let uid = image.value(forKey: "sopInstanceUID") as? String, !uid.isEmpty else { return nil }
            return uid
        }).count
    }

    /// The instances indexed for a local study (all its series) or series.
    @objc(uniqueInstanceCountOfStudyOrSeries:)
    public static func uniqueInstanceCount(ofStudyOrSeries object: NSManagedObject) -> Int {
        let series = object.entity.name == "Study" ? ((object.value(forKey: "series") as? NSSet)?.allObjects ?? []) : [object]
        let images = series.flatMap { (($0 as AnyObject).value(forKey: "images") as? NSSet)?.allObjects ?? [] }
        return uniqueInstanceCount(ofImages: images.compactMap { $0 as? NSObject })
    }

    /// Where the operator's image is in the reloaded list, so a reload does not
    /// move the selection. Identity is the SOP instance plus the frame; the index
    /// alone is meaningless when instances arrive out of order.
    @objc(indexOfSOPInstanceUID:frame:inSOPInstanceUIDs:frames:fallback:)
    public static func index(ofSOPInstanceUID sop: String, frame: Int, inSOPInstanceUIDs sops: [String], frames: [NSNumber],
                             fallback: Int) -> Int {
        guard !sop.isEmpty else { return min(max(fallback, 0), max(sops.count - 1, 0)) }
        for (index, candidate) in sops.enumerated() where candidate == sop {
            if frames.count > index, frames[index].intValue == frame { return index }
        }
        if let first = sops.firstIndex(of: sop) { return first }
        return min(max(fallback, 0), max(sops.count - 1, 0))
    }
}
