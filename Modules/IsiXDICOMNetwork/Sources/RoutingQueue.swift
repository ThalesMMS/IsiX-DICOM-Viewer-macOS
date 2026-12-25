//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// Files queued for one rule's destination.
public struct RoutingOrder: Sendable, Hashable {
    public var files: [RoutedFile]
    /// The `Description` of the node they go to; nil when the rule names none.
    public var destinationName: String?
    /// The rule that queued them; nil when it names no destination.
    public var rule: RoutingRule?
    /// The same rule, as another run finds it again; nil without one.
    public var reference: RoutingRuleReference?
    /// How many more times a batch that fails is tried again.
    public var failureRetry: Int32
    /// Which of the app's databases the files are in; opaque here.
    public var database: String
    /// When files that failed are tried again; nil for files to send with the
    /// next drain.
    public var nextTry: Date?

    public init(files: [RoutedFile], destinationName: String?, rule: RoutingRule?, failureRetry: Int32, database: String,
                nextTry: Date? = nil, reference: RoutingRuleReference? = nil) {
        self.files = files
        self.destinationName = destinationName
        self.rule = rule
        self.failureRetry = failureRetry
        self.database = database
        self.nextTry = nextTry
        self.reference = reference ?? rule.map { RoutingRuleReference($0) }
    }

    /// Whether the files wait for the hour of their next try.
    func isWaiting(at date: Date) -> Bool {
        nextTry.map { $0 > date } ?? false
    }
}

/// The files of one rule that one drain left without a try: they are not sent
/// to the destination unless someone sends them again.
public struct RoutingGivenUp: Sendable, Hashable {
    /// The name of the rule that sent them.
    public var ruleName: String?
    /// The `Description` of the node they did not reach.
    public var destinationName: String?
    public var images: Int
    public var studies: Int

    public init(ruleName: String?, destinationName: String?, images: Int, studies: Int) {
        self.ruleName = ruleName
        self.destinationName = destinationName
        self.images = images
        self.studies = studies
    }

    /// Adds what a later drain gave up to `list`, which keeps one entry for
    /// each rule and destination.
    public func add(to list: inout [RoutingGivenUp]) {
        if let index = list.firstIndex(where: { $0.ruleName == ruleName && $0.destinationName == destinationName }) {
            list[index].images += images
            list[index].studies += studies
        } else {
            list.append(self)
        }
    }
}

/// Why the files of a send did not all arrive.
public struct RoutingSendFailure: Sendable, Hashable {
    /// What failed, as the alert titles it.
    public var name: String
    /// What the alert says of it; it may name the files that did not arrive.
    public var reason: String
    /// What the log writes of it: `reason` without the names of the files,
    /// which may be those of patients. `reason` itself when not given.
    public var logReason: String
    /// The files that did not arrive and may arrive on another try, by path:
    /// neither those the node took nor those it would refuse again. Nil when
    /// the send cannot tell: every file is then tried again.
    public var unsent: [String]?
    /// Whether the destination opened an association. When it did not, the
    /// other files for it would meet the same failure.
    public var reachedDestination: Bool

    public init(name: String, reason: String, logReason: String? = nil, unsent: [String]? = nil, reachedDestination: Bool = true) {
        self.name = name
        self.reason = reason
        self.logReason = logReason ?? reason
        self.unsent = unsent
        self.reachedDestination = reachedDestination
    }

    /// The files of `batch` to try again.
    func filesToTryAgain(of batch: [RoutedFile]) -> [RoutedFile] {
        Self.files(of: batch, among: unsent)
    }

    /// The files of `batch` at `paths`; all of them for nil.
    static func files(of batch: [RoutedFile], among paths: [String]?) -> [RoutedFile] {
        guard let paths = paths.map(Set.init) else { return batch }
        return batch.filter { file in file.path.map(paths.contains) ?? false }
    }
}

/// What the autorouting may do now, as the preferences and the launch say.
public struct RoutingState: Sendable, Hashable {
    /// The rules of the preferences.
    public var rules: [RoutingRule]
    /// Whether what arrives is routed.
    public var isOn: Bool
    /// Whether the application runs in Protected Mode, which routes nothing by itself.
    public var isProtected: Bool

    public init(rules: [RoutingRule], isOn: Bool, isProtected: Bool) {
        self.rules = rules
        self.isOn = isOn
        self.isProtected = isProtected
    }
}

/// What a rule chose among images whose hour came.
public struct RoutingApplication: Sendable, Hashable {
    /// How many of the images are still in the database.
    public var found: Int
    /// The files the rule sends.
    public var files: [RoutedFile]

    public init(found: Int, files: [RoutedFile]) {
        self.found = found
        self.files = files
    }
}

/// How applying a rule to images whose hour came went.
public enum RoutingApplicationResult: Sendable, Hashable {
    case applied(RoutingApplication)
    /// Their database cannot be opened now.
    case unavailable
    /// Stopped from the activity that showed it: they are not sent, as with a
    /// send stopped there.
    case cancelled
    /// Stopped by the application, which is quitting: they go on waiting.
    case interrupted
}

/// Whether the files of a send that failed are tried again.
public enum RoutingNextTry: Sendable, Hashable {
    case none
    /// After the interval between two tries.
    case afterInterval
    /// Later than that, when the time window of their rule opens.
    case whenWindowOpens(Date)
}

/// How a routed send went.
public enum RoutingSendResult: Sendable, Hashable {
    case sent
    case failed(RoutingSendFailure)
    /// Stopped from the activity that showed it.
    case cancelled
    /// Stopped by the application, which is quitting: the files that have yet
    /// to arrive, by path, or nil for all of them.
    case interrupted(unsent: [String]?)
}

/// What the routing queue needs of the app to send what it holds. Declared
/// here so that the queue does not reach the app; the app implements it over
/// its databases, the send queue and its alerts. A stand-in records.
public protocol RoutingDelivery: Sendable {
    /// The DIMSE nodes of Locations, as stored now.
    func nodes() async -> [DICOMNode]
    /// The files of `order` that are still in its database, read again now,
    /// in their order; nil when that database cannot be opened now.
    func currentFiles(of order: RoutingOrder) async -> [RoutedFile]?
    /// What the autorouting may do now.
    func state() async -> RoutingState
    /// Applies `rule` to the images of `database` with these IDs, whichever
    /// database the application shows, and never on the main thread: it reads
    /// them all and may ask the destination about each study. Asked for one
    /// rule at a time of each destination, and for several destinations at once.
    func apply(_ rule: RoutingRule, toImages images: [String], database: String) async -> RoutingApplicationResult
    /// Whether there is a file at `path`.
    func fileExists(atPath path: String) -> Bool
    /// The settings a routed send is made with: the AE title of this end and
    /// the sends allowed at once in the process.
    func sendOptions() async -> DICOMSendOptions
    /// Sends one patient's files, through the process's send queue.
    func send(_ request: DICOMSendRequest) async -> RoutingSendResult
    /// Tells the user that a rule cannot say where its studies go; asked
    /// once per rule and problem.
    func reportUnresolvedDestination(_ problem: String) async
    /// Tells the user that a send to `node` failed, and when its files will be
    /// tried again; asked once per destination and problem, until it answers
    /// again.
    func reportFailedSend(_ failure: RoutingSendFailure, to node: DICOMNode, nextTry: RoutingNextTry) async
    /// Tells the user what will not be tried again; asked once per rule and
    /// destination in each drain.
    func reportGivenUp(_ givenUp: RoutingGivenUp) async
}

/// The autorouting queue of the process: the images that wait for the hour of a
/// rule with a schedule, the files the rules chose, waiting for their
/// destination, and the batches that failed, waiting to be tried again.
///
/// What waits is kept in the folder of its database (`RoutingPendingStore`) at
/// each change, and resumed when that database is known to the next run. The
/// hours are those of the clock, which goes on while the Mac sleeps, and a rule
/// is read again when its hour comes: one that was removed or turned off sends
/// nothing, and one whose window has closed waits for the next.
///
/// The files are queued as the rules choose them, grouped by rule, source
/// database and remaining retries. A drain, which the app starts every ten
/// seconds, takes everything queued, resolves each destination, and sends the
/// files of each patient in turn through the process's send queue; a batch
/// that fails goes back in the queue while its rule allows more tries, without
/// the files that arrived and those the node would refuse again, for the
/// first drain after the interval between two tries that the rule's menu and
/// the alert promise. The others do not wait for it. A rule with a time window
/// tries again only inside it: a try that would come after it closed waits for
/// it to open, costs none of those the rule allows, and is not made if the rule
/// was removed or turned off meanwhile.
///
/// Each destination has a drain of its own, one at a time, so that one that is
/// slow or down does not hold what goes to another, and its rules with a
/// schedule are applied apart from those of the others, since applying one may
/// ask the destination about every study; how many sends run at once
/// is for the process's send queue to say. When a destination opens no
/// association, the rest of what its drain took goes back untried, with the
/// tries it had.
public actor RoutingQueue {
    private var orders: [RoutingOrder] = []
    /// What the drain of each destination, by its name, has yet to finish: it
    /// stays visible to duplicate checks while the drain awaits the database,
    /// the destination or a retry pause.
    private var draining: [String?: ArraySlice<RoutingOrder>] = [:]
    /// The files that the first order of each drain has yet to send, once the
    /// drain has read them.
    private var unsent: [String?: ArraySlice<RoutedFile>] = [:]
    /// The images that wait for the hour of a rule, by their database.
    private var requests: [String: [RoutingRequest]] = [:]
    /// The destinations a rule is being applied for, by their names, and the
    /// requests it is applied to.
    private var applying: Set<String?> = []
    private var beingApplied: Set<UUID> = []
    private var saidProtected = false
    private let store: (any RoutingPendingStore)?
    /// The databases whose store was read: before that, writing to it would
    /// lose what it holds.
    private var resumed: Set<String> = []
    /// The databases whose store could not be written, said once.
    private var unsaved: Set<String> = []
    /// How long what is in a database that cannot be opened, as on a disk that
    /// is not connected, waits before it is asked for again.
    private static let unavailableInterval: TimeInterval = 600
    private var gate = RoutingProblemGate()
    private let retryPause: Duration
    private let retryInterval: TimeInterval
    private let now: @Sendable () -> Date

    /// `retryPause` is how long a drain waits after a failed batch before the
    /// next one, and `retryInterval` the seconds between two tries of the same
    /// batch, by the clock `now`. Without a `store`, what waits ends with the
    /// process.
    public init(retryPause: Duration = .seconds(4), retryInterval: TimeInterval = 30, store: (any RoutingPendingStore)? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.retryPause = retryPause
        self.retryInterval = retryInterval
        self.store = store
        self.now = now
    }

    /// What is queued, in order.
    public var queued: [RoutingOrder] {
        orders
    }

    /// The images of `database` that wait for the hour of a rule.
    public func scheduled(database: String) -> [RoutingRequest] {
        requests[database] ?? []
    }

    /// Whether a drain is running.
    public var isDraining: Bool {
        !draining.isEmpty
    }

    /// The problems that keep rules and destinations quiet.
    public var problems: RoutingProblemGate {
        gate
    }

    // MARK: Rules with a schedule

    /// Keeps images until the hour of their rule.
    public func schedule(_ request: RoutingRequest, database: String) {
        requests[database, default: []].append(request)
        save(database)
    }

    /// Images of one database whose rule is to be applied to them now.
    private struct DueImages {
        var database: String
        var rule: RoutingRule
        var reference: RoutingRuleReference
        var ids: Set<UUID>
        var images: [String]
    }

    /// Applies the rules whose hour has come and queues what they choose. The
    /// images of one rule and database that are due together are applied in
    /// one go, so that the destination is asked once about each study. One
    /// call at a time applies those of a destination, those that come due
    /// meanwhile included; the other destinations do not wait for it.
    public func applyDue(through delivery: some RoutingDelivery) async {
        guard holdsDue(at: now()), let state = await stateToApply(through: delivery) else { return }
        let destinations = Set(due(at: now(), in: state).map(\.rule.destinationName)).subtracting(applying)
        applying.formUnion(destinations)
        await withTaskGroup(of: Void.self) { group in
            for destination in destinations {
                group.addTask { await self.applyDue(to: destination, through: delivery) }
            }
        }
    }

    /// Applies the rules of one destination whose hour has come, one at a time.
    private func applyDue(to destination: String?, through delivery: some RoutingDelivery) async {
        defer { applying.remove(destination) }
        while holdsDue(at: now()), let state = await stateToApply(through: delivery) {
            guard let next = due(at: now(), in: state).first(where: { $0.rule.destinationName == destination }),
                  await apply(next, through: delivery) else { return }
        }
    }

    /// Whether the hour of images that no rule is being applied to has come.
    private func holdsDue(at date: Date) -> Bool {
        requests.values.contains { $0.contains { !($0.due > date) && !beingApplied.contains($0.id) } }
    }

    /// What the autorouting may do now; nil when it applies no rule.
    private func stateToApply(through delivery: some RoutingDelivery) async -> RoutingState? {
        let state = await delivery.state()
        guard state.isProtected else { return state }
        if !saidProtected { NSLog(" Autorouting: scheduled images are not sent in Protected Mode") }
        saidProtected = true
        return nil
    }

    /// The images due at `start` whose rule may be applied to them. Those of a
    /// rule that sends nothing any more are left out, and those of a rule whose
    /// hour it is not are put off.
    private func due(at start: Date, in state: RoutingState) -> [DueImages] {
        var groups: [DueImages] = []
        for (database, waiting) in requests {
            var left = Set<UUID>(), hasChanged = false
            for request in waiting where !(request.due > start) && !beingApplied.contains(request.id) {
                guard let rule = runnable(request.rule, images: request.images.count, in: state) else {
                    left.insert(request.id)
                    continue
                }
                guard let date = RoutingSchedule.date(for: rule, arrival: request.arrival, now: start) else {
                    NSLog(" Autorouting rule \"%@\": its time window cannot be read; %d scheduled image(s) not sent",
                          rule.loggedName, Int32(truncatingIfNeeded: request.images.count))
                    left.insert(request.id)
                    continue
                }
                if date > start {
                    NSLog(" Autorouting rule \"%@\": it is not its hour; %d scheduled image(s) wait for it",
                          rule.loggedName, Int32(truncatingIfNeeded: request.images.count))
                    postpone([request.id], until: date, database: database)
                    hasChanged = true
                } else if let index = groups.firstIndex(where: { $0.database == database && $0.rule == rule }) {
                    groups[index].ids.insert(request.id)
                    groups[index].images += request.images
                } else {
                    groups.append(DueImages(database: database, rule: rule, reference: request.rule, ids: [request.id], images: request.images))
                }
            }
            requests[database]?.removeAll { left.contains($0.id) }
            if hasChanged || !left.isEmpty { save(database) }
        }
        return groups
    }

    /// Applies a rule to images, which wait where they are until it answers;
    /// false when the application is quitting.
    private func apply(_ due: DueImages, through delivery: some RoutingDelivery) async -> Bool {
        beingApplied.formUnion(due.ids)
        defer { beingApplied.subtract(due.ids) }
        let database = due.database
        var seen = Set<String>()
        let images = due.images.filter { seen.insert($0).inserted }
        switch await delivery.apply(due.rule, toImages: images, database: database) {
        case .applied(let applied):
            if applied.found < images.count {
                NSLog(" Autorouting rule \"%@\": %d of %d scheduled image(s) are no longer in the database",
                      due.rule.loggedName, Int32(truncatingIfNeeded: images.count - applied.found),
                      Int32(truncatingIfNeeded: images.count))
            }
            // In one step, for the store never to hold both or neither.
            requests[database]?.removeAll { due.ids.contains($0.id) }
            enqueue(applied.files, for: due.rule, as: due.reference.updated(to: due.rule), database: database)
        case .unavailable:
            NSLog(" Autorouting rule \"%@\": the database of %d scheduled image(s) cannot be opened now; they wait for it",
                  due.rule.loggedName, Int32(truncatingIfNeeded: images.count))
            postpone(due.ids, until: now().addingTimeInterval(Self.unavailableInterval), database: database)
        case .cancelled:
            NSLog(" Autorouting rule \"%@\": stopped from its activity; %d scheduled image(s) not sent",
                  due.rule.loggedName, Int32(truncatingIfNeeded: images.count))
            requests[database]?.removeAll { due.ids.contains($0.id) }
        case .interrupted:
            NSLog(" Autorouting rule \"%@\": stopped by quitting; %d scheduled image(s) wait for the next run",
                  due.rule.loggedName, Int32(truncatingIfNeeded: images.count))
            return false
        }
        save(database)
        return true
    }

    private func postpone(_ ids: Set<UUID>, until date: Date, database: String) {
        for index in (requests[database] ?? []).indices where ids.contains(requests[database]![index].id) {
            requests[database]![index].due = date
        }
    }

    /// The rule of `reference` as it is now, when it may still send; the log
    /// says why not.
    private func runnable(_ reference: RoutingRuleReference, images: Int, in state: RoutingState) -> RoutingRule? {
        let why: String
        if reference.isAutomatic && !state.isOn {
            why = "the autorouting was turned off"
        } else if let rule = reference.rule(in: state.rules) {
            if rule.isActivated { return rule }
            why = "the rule was deactivated"
        } else {
            why = "the rule is no longer in the preferences"
        }
        NSLog(" Autorouting rule \"%@\": %d waiting image(s) not sent, because %@", reference.loggedName,
              Int32(truncatingIfNeeded: images), why)
        return nil
    }

    // MARK: Between two runs

    /// Goes on with what waited in `database` when the last run ended, once in
    /// this one. In Protected Mode it stays as it is for the next launch.
    public func resume(database: String, through delivery: some RoutingDelivery) async {
        guard let store, !resumed.contains(database) else { return }
        let state = await delivery.state()
        guard !state.isProtected, resumed.insert(database).inserted else { return }
        let kept: RoutingPending
        do {
            kept = try store.load(database: database) ?? RoutingPending()
        } catch {
            NSLog(" Autorouting: what waited in a database when the last run ended cannot be read, and is ignored")
            kept = RoutingPending()
        }
        requests[database, default: []].insert(contentsOf: kept.requests, at: 0)
        let date = now()
        let restored = kept.orders.compactMap { order -> RoutingOrder? in
            guard let rule = runnable(order.rule, images: order.images.count, in: state) else { return nil }
            // A run that begins outside the window of the rule waits for it.
            let opening = Self.opening(of: rule, from: date)
            return RoutingOrder(files: order.images.map { RoutedFile(id: $0, path: nil, study: RoutedStudy(id: "")) },
                                destinationName: rule.destinationName, rule: rule, failureRetry: order.failureRetry,
                                database: database, nextTry: opening > date ? opening : order.nextTry, reference: order.rule.updated(to: rule))
        }
        orders.insert(contentsOf: restored, at: 0)
        if !kept.isEmpty {
            NSLog(" Autorouting: resumed from the last run: %@ waiting for their hour, %@ to send",
                  Self.count(kept.requests.reduce(0) { $0 + $1.images.count }, "image", "images"),
                  Self.count(restored.reduce(0) { $0 + $1.files.count }, "image", "images"))
        }
        save(database)
    }

    /// Keeps what waits in `database` as it is now.
    private func save(_ database: String) {
        guard let store, resumed.contains(database) else { return }
        var waiting = orders
        for (destination, drain) in draining {
            guard var first = drain.first else { continue }
            if let left = unsent[destination] { first.files = Array(left) }
            waiting += [first] + drain.dropFirst()
        }
        let pending = RoutingPending(requests: requests[database] ?? [], orders: waiting.compactMap { order in
            guard order.database == database, !order.files.isEmpty, let rule = order.reference else { return nil }
            return RoutingPending.Order(rule: rule, images: order.files.map(\.id), failureRetry: order.failureRetry, nextTry: order.nextTry)
        })
        do {
            try store.save(pending.isEmpty ? nil : pending, database: database)
            unsaved.remove(database)
        } catch {
            guard unsaved.insert(database).inserted else { return }
            NSLog(" Autorouting: what waits to be sent cannot be written to the folder of its database, and would be lost on quitting")
        }
    }

    // MARK: Files to send

    /// Queues what the rules chose, in their order, each known as `reference`
    /// says; by default, as a rule of the preferences.
    public func add(_ picks: [RoutingSelection.Pick], database: String,
                    reference: @Sendable (RoutingRule) -> RoutingRuleReference = { RoutingRuleReference($0) }) {
        for pick in picks {
            enqueue(pick.files, for: pick.rule, as: reference(pick.rule), database: database)
        }
        save(database)
    }

    /// Queues files for one rule.
    public func add(_ files: [RoutedFile], for rule: RoutingRule, as reference: RoutingRuleReference? = nil, database: String) {
        enqueue(files, for: rule, as: reference ?? RoutingRuleReference(rule), database: database)
        save(database)
    }

    /// A file already pending for this rule and database keeps its retries.
    /// New files get the full allowance, even when a retry is queued first.
    private func enqueue(_ files: [RoutedFile], for rule: RoutingRule, as reference: RoutingRuleReference, database: String) {
        guard !files.isEmpty else { return }
        var queuedPaths = Set<[UInt16]>()
        // What another run left has no path until its drain reads it again.
        var queuedIDs = Set<String>()
        for order in [Array(draining.values.joined()), orders].joined() where order.database == database && order.rule == rule {
            for file in order.files {
                if let path = file.path { queuedPaths.insert(Array(path.utf16)) } else { queuedIDs.insert(file.id) }
            }
        }
        let remaining = queuedPaths.isEmpty && queuedIDs.isEmpty ? files : files.filter { file in
            if queuedIDs.contains(file.id) { return false }
            guard let path = file.path else { return true }
            return !queuedPaths.contains(Array(path.utf16))
        }
        if remaining.count < files.count {
            NSLog(" Autorouting rule \"%@\": %d image(s) already queued for it, not queued again",
                  rule.loggedName, Int32(truncatingIfNeeded: files.count - remaining.count))
        }
        guard !remaining.isEmpty else { return }
        let retries = rule.failureRetry
        if let index = orders.firstIndex(where: {
            $0.database == database && $0.failureRetry == retries && $0.rule == rule && $0.nextTry == nil
        }) {
            orders[index].files += remaining
        } else {
            let destination = rule.destinationName
            orders.append(RoutingOrder(files: remaining, destinationName: destination,
                                       rule: destination == nil ? nil : rule,
                                       failureRetry: destination == nil ? 0 : retries,
                                       database: database, reference: destination == nil ? nil : reference))
        }
    }

    /// Sends everything queued but what waits for its next try and what goes to
    /// a destination whose drain is already running, and returns once it is
    /// done; false when this call left everything to the drains running.
    @discardableResult
    public func drain(through delivery: some RoutingDelivery) async -> Bool {
        let start = now()
        await readRulesAgain(at: start, through: delivery)
        waitForWindows(at: start)
        let busy = Set(draining.keys)
        let taken = orders.filter { !$0.isWaiting(at: start) && !busy.contains($0.destinationName) }
        guard !taken.isEmpty else { return !isDraining }
        orders.removeAll { !$0.isWaiting(at: start) && !busy.contains($0.destinationName) }
        for order in taken { draining[order.destinationName, default: []].append(order) }

        let nodes = await delivery.nodes()
        var total = 0
        for order in taken where destination(of: order, in: nodes).isResolved {
            total += order.files.count
        }

        NSLog("______________________________________________")
        NSLog(" Autorouting Queue START: %@, %@", Self.count(taken.count, "list", "lists"), Self.count(total, "item", "items"))
        for order in taken {
            NSLog("   list: rule \"%@\" -> %@, %d item(s)", order.rule?.loggedName ?? "(null)",
                  order.destinationName ?? "(null)", Int32(truncatingIfNeeded: order.files.count))
        }

        await withTaskGroup(of: Void.self) { group in
            for destination in Set(taken.map(\.destinationName)) {
                group.addTask { await self.drain(destination, nodes: nodes, through: delivery) }
            }
        }
        NSLog("______________________________________________")
        return true
    }

    /// The first date from `date` on when the time window of `rule` is open:
    /// `date` itself for a rule without one, or whose window cannot be read.
    private static func opening(of rule: RoutingRule?, from date: Date) -> Date {
        guard let rule, rule.scheduleType == 2 else { return date }
        return RoutingSchedule.date(for: rule, arrival: date, now: date) ?? date
    }

    /// Reads again the rules with a time window whose files are about to be
    /// tried again, which may be hours after the send that failed: one that was
    /// removed or turned off meanwhile sends nothing, and one that was edited
    /// sends as it says now.
    private func readRulesAgain(at date: Date, through delivery: some RoutingDelivery) async {
        func isDue(_ order: RoutingOrder) -> Bool {
            order.nextTry != nil && !order.isWaiting(at: date) && order.rule?.scheduleType == 2 && order.rule?.isActivated == true
        }
        guard orders.contains(where: isDue) else { return }
        let state = await delivery.state()
        var databases = Set<String>()
        orders = orders.compactMap { order in
            guard isDue(order), let reference = order.reference else { return order }
            let rule = runnable(reference, images: order.files.count, in: state)
            if rule != order.rule { databases.insert(order.database) }
            guard let rule else { return nil }
            var order = order
            (order.rule, order.reference, order.destinationName) = (rule, reference.updated(to: rule), rule.destinationName)
            return order
        }
        for database in databases { save(database) }
    }

    /// Puts off the files to try again whose time came with the window of their
    /// rule closed, as when the Mac slept or the last drain ended after it.
    /// What a rule has just chosen, inside its window, goes as it is.
    private func waitForWindows(at date: Date) {
        var databases = Set<String>()
        for index in orders.indices {
            guard let nextTry = orders[index].nextTry, !(nextTry > date) else { continue }
            let opening = Self.opening(of: orders[index].rule, from: date)
            guard opening > date else { continue }
            NSLog(" Autorouting rule \"%@\": its time window is closed; %d image(s) wait for it to be tried again",
                  orders[index].rule?.loggedName ?? "(null)", Int32(truncatingIfNeeded: orders[index].files.count))
            orders[index].nextTry = opening
            databases.insert(orders[index].database)
        }
        for database in databases { save(database) }
    }

    /// Sends what `draining` holds for one destination, in its order.
    private func drain(_ destination: String?, nodes: [DICOMNode], through delivery: some RoutingDelivery) async {
        let databases = Set((draining[destination] ?? []).map(\.database))
        var spent: [(order: RoutingOrder, files: [RoutedFile])] = []
        orders: while let order = draining[destination]?.first {
            defer {
                draining[destination]?.removeFirst()
                unsent[destination] = nil
            }
            guard let files = await delivery.currentFiles(of: order) else {
                NSLog(" Autorouting: the database of %d queued image(s) cannot be opened now; they wait for it",
                      Int32(truncatingIfNeeded: order.files.count))
                var waiting = order
                waiting.nextTry = now().addingTimeInterval(Self.unavailableInterval)
                orders.append(waiting)
                continue
            }
            // A row that has gone from the database between queueing and
            // sending: sending fewer images than were queued, unsaid, is how
            // "only part of the study reached the PACS" looks.
            if files.count != order.files.count {
                NSLog(" Autorouting: %d of %d queued image(s) are no longer in the database",
                      Int32(truncatingIfNeeded: order.files.count - files.count), Int32(truncatingIfNeeded: order.files.count))
            }

            let ruleName = order.rule?.name
            let resolved = self.destination(of: order, in: nodes)
            guard let node = resolved.node else {
                // Said once: the same question comes back on every import
                // until the nodes are fixed.
                if gate.suspend(rule: ruleName, because: resolved.problem ?? "") {
                    await delivery.reportUnresolvedDestination(resolved.problem ?? "")
                }
                NSLog(" Autorouting destination unresolved: %@", resolved.problem ?? "(null)")
                continue
            }
            NSLog(" Autorouting destination: %@ - %@", node[DICOMNode.Key.description]?.text ?? "(null)",
                  node[DICOMNode.Key.address]?.text ?? "(null)")
            gate.resume(rule: ruleName)

            let (batches, missing) = Self.batches(of: files, fileExists: delivery.fileExists(atPath:))
            if missing != 0 {
                NSLog(" Autorouting: %d of %d image(s) were not sent because their files are not there",
                      Int32(truncatingIfNeeded: missing), Int32(truncatingIfNeeded: files.count))
            }
            unsent[destination] = batches.flatMap { $0 }[...]
            for batch in batches {
                switch await send(batch, to: node, for: order, spent: &spent, through: delivery) {
                case .cancelled:
                    NSLog(" Autorouting: stopped from its activity")
                    break orders
                case .interrupted:
                    // What waits stays in the store, for the next run.
                    NSLog(" Autorouting: stopped by quitting")
                    putBack(Array(unsent[destination] ?? []), of: order)
                    break orders
                case .failed(let failure) where !failure.reachedDestination:
                    NSLog(" Autorouting: %@ cannot be reached", destination ?? "(null)")
                    putBack(Array(unsent[destination] ?? []), of: order)
                    break orders
                case .sent, .failed:
                    break
                }
            }
        }
        draining[destination] = nil
        for database in databases { save(database) }

        for givenUp in Self.givenUp(spent) {
            NSLog(" Autorouting rule \"%@\" -> %@: gave up on %d image(s) of %d study(ies), which had no try left",
                  givenUp.ruleName ?? "(null)", givenUp.destinationName ?? "(null)",
                  Int32(truncatingIfNeeded: givenUp.images), Int32(truncatingIfNeeded: givenUp.studies))
            await delivery.reportGivenUp(givenUp)
        }
    }

    /// Queues again, before what was queued since, what the drain of a
    /// destination that cannot be reached, or one that quitting stopped, did
    /// not try: `files` of `order`, the one it was at, and the orders after it.
    /// None of them loses a try.
    private func putBack(_ files: [RoutedFile], of order: RoutingOrder) {
        var untried = Array(draining[order.destinationName]?.dropFirst() ?? [])
        if !files.isEmpty {
            var rest = order
            rest.files = files
            untried.insert(rest, at: 0)
        }
        guard !untried.isEmpty else { return }
        NSLog(" Autorouting: %@ left for the next drain",
              Self.count(untried.reduce(0) { $0 + $1.files.count }, "item", "items"))
        // Those of a rule with a time window go now only if it is still open.
        for index in untried.indices { untried[index].nextTry = untried[index].rule?.scheduleType == 2 ? now() : nil }
        orders.insert(contentsOf: untried, at: 0)
    }

    /// The batches a drain left without a try, counted by rule and destination.
    private static func givenUp(_ spent: [(order: RoutingOrder, files: [RoutedFile])]) -> [RoutingGivenUp] {
        struct Route: Hashable { let rule: String?, destination: String? }
        var routes: [Route] = [], files: [Route: [RoutedFile]] = [:]
        for (order, batch) in spent {
            let route = Route(rule: order.rule?.name, destination: order.destinationName)
            if files[route] == nil { routes.append(route) }
            files[route, default: []] += batch
        }
        return routes.map { route in
            let files = files[route] ?? []
            return RoutingGivenUp(ruleName: route.rule, destinationName: route.destination, images: files.count,
                                  studies: Set(files.map(\.study.id)).count)
        }
    }

    private func destination(of order: RoutingOrder, in nodes: [DICOMNode]) -> RoutingDestination {
        RoutingDestination.resolve(named: order.destinationName, in: nodes, ruleName: order.rule?.name)
    }

    /// The files of each patient, in the order of their Patient ID (a
    /// `-compare:` of the texts, those without one first, keeping their order
    /// otherwise), consecutive files of the same Patient ID in one batch; a
    /// file without a Patient ID makes a batch of its own. A file that is not
    /// on disk is left out and counted; the first ten are logged, each by the
    /// Study Instance UID of its study. The log names no file, study
    /// description or patient: a file indexed where it lies has the name and
    /// the folders its owner gave it.
    static func batches(of files: [RoutedFile], fileExists: (String) -> Bool) -> (batches: [[RoutedFile]], missing: Int) {
        let sorted = files.enumerated().sorted { left, right in
            switch comparePatientIDs(left.element.study.patientID, right.element.study.patientID) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return left.offset < right.offset
            }
        }.map(\.element)

        var batches: [[RoutedFile]] = []
        var current: [RoutedFile] = []
        var previousPatientID: String?
        var missing = 0
        for file in sorted {
            guard let path = file.path, fileExists(path) else {
                missing += 1
                if missing <= 10 {
                    NSLog(" Autorouting: not sending an image of study %@ - the file is not there",
                          file.study.studyInstanceUID ?? "(null)")
                }
                continue
            }
            if let previous = previousPatientID, let patientID = file.study.patientID,
               (previous as NSString).isEqual(to: patientID) {
                current.append(file)
            } else {
                if !current.isEmpty { batches.append(current) }
                current = [file]
                previousPatientID = file.study.patientID
            }
        }
        if !current.isEmpty { batches.append(current) }
        return (batches, missing)
    }

    private static func comparePatientIDs(_ left: String?, _ right: String?) -> ComparisonResult {
        switch (left, right) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedAscending
        case (_, nil): return .orderedDescending
        case let (left?, right?): return (left as NSString).compare(right)
        }
    }

    /// Sends one batch; a failure is reported once per destination and
    /// problem, and the files it left queued again while the rule allows more
    /// tries, or else added to `spent`.
    private func send(_ batch: [RoutedFile], to node: DICOMNode, for order: RoutingOrder,
                      spent: inout [(order: RoutingOrder, files: [RoutedFile])],
                      through delivery: some RoutingDelivery) async -> RoutingSendResult {
        guard let first = batch.first else { return .sent }
        // The study by its UID: its description and its patient's name stay
        // out of the log, which every process of the user can read.
        let study = first.study.studyInstanceUID ?? "(null)"
        NSLog(" Autorouting: study %@ - %@", study, Self.count(batch.count, "object", "objects"))

        let request = DICOMSendRequest(destination: node,
                                       batches: [DICOMSendRequest.Batch(patientName: first.study.patientName,
                                                                        files: batch.compactMap(\.path))],
                                       transferSyntax: Int(RoutingRule.intValue(node[DICOMNode.Key.transferSyntax])),
                                       compression: 1, route: .cStore, options: await delivery.sendOptions())
        let destination = "\(node[DICOMNode.Key.aeTitle]?.text ?? "(null)")@\(node[DICOMNode.Key.address]?.text ?? "(null)"):"
            + (node[DICOMNode.Key.port]?.text ?? "(null)")

        let result = await delivery.send(request)
        unsent[order.destinationName]?.removeFirst(batch.count)
        switch result {
        case .sent:
            save(order.database)
            gate.clearProblems(forDestination: destination)
        case .cancelled:
            break
        case .interrupted(let paths):
            let left = RoutingSendFailure.files(of: batch, among: paths)
            unsent[order.destinationName] = (left + (unsent[order.destinationName] ?? []))[...]
        case .failed(let failure):
            NSLog("Autorouting FAILED : %@ - %@ of study %@", failure.logReason, Self.count(batch.count, "file", "files"), study)
            let left = failure.filesToTryAgain(of: batch)
            let willRetry = order.failureRetry > 0 && !left.isEmpty
            var nextTry = RoutingNextTry.none
            if left.isEmpty {
                // The node took the others: what it refused, it would refuse again.
                NSLog("Autorouting for study %@ : no file to try again", study)
            } else if willRetry {
                NSLog("Autorouting for study %@ : %@ to try again, failure count: %d", study,
                      Self.count(left.count, "file", "files"), order.failureRetry)
                let next = now().addingTimeInterval(retryInterval), opening = Self.opening(of: order.rule, from: next)
                nextTry = opening > next ? .whenWindowOpens(opening) : .afterInterval
                orders.append(RoutingOrder(files: left, destinationName: node[DICOMNode.Key.description]?.stringValue,
                                           rule: order.rule, failureRetry: order.rule == nil ? 0 : order.failureRetry &- 1,
                                           database: order.database, nextTry: opening,
                                           reference: order.reference))
            } else {
                spent.append((order, left))
            }
            save(order.database)
            // A destination that is down fails every batch; the first failure
            // is shown, the repeats are in the log above.
            if gate.shouldReport(problem: failure.reason, forDestination: destination) {
                await delivery.reportFailedSend(failure, to: node, nextTry: nextTry)
            }
            if failure.reachedDestination { try? await Task.sleep(for: retryPause) }
        }
        return result
    }

    /// N2SingularPluralCount.
    static func count(_ count: Int, _ singular: String, _ plural: String) -> String {
        "\(Int32(truncatingIfNeeded: count)) \(count == 1 ? singular : plural)"
    }
}
