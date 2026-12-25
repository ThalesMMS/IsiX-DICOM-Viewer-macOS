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
import IsiXDICOMNetwork
import IsiXPreferences
import Synchronization

/// The autorouting of the local databases.
///
/// The rules (`RoutingRule`), the choice of what each sends
/// (`RoutingSelection`), their schedule and the queue (`RoutingQueue`, an
/// actor the process graph holds) are IsiXDICOMNetwork's. This type hands the
/// module what it decides on: the images of an import read into values on
/// the thread of their database (`DatabaseRoutingCatalog`), the rules of the
/// preferences, and, every ten seconds, the rules whose hour has come and a
/// drain of the queue through `DatabaseRoutingDelivery`, which sends through
/// the process's send queue.
final class DatabaseRouting: Sendable {

    /// The routing of this process.
    static let process = DatabaseRouting(processGraph: ProcessGraph.process)

    private let processGraph: ProcessGraph
    /// Whether the timer of the drains was made: databases open on several
    /// threads, and each asks for it.
    private let drainsStarted = Atomic<Bool>(false)
    /// The timer of the drains, once made, for the database window, which
    /// copies it into an instance variable an older header of the former
    /// plugin SDK declared; written once, by the call that makes it.
    nonisolated(unsafe) private(set) var drainsTimer: Timer?

    init(processGraph: ProcessGraph) {
        self.processGraph = processGraph
    }

    /// Drains the queue every ten seconds from now on; the first call makes
    /// the timer, kept by the main run loop and never invalidated.
    func startDrains() {
        guard drainsStarted.compareExchange(expected: false, desired: true, ordering: .relaxed).exchanged else {
            return
        }
        let timer = Timer(timeInterval: 10, repeats: true) { [self] _ in
            applyDue()
            drain()
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        RunLoop.main.add(timer, forMode: .default)
        drainsTimer = timer
        resumeListedDatabases()
    }

    /// Goes on with what the last run left to route from `database`, a local
    /// one; done once for each in this run.
    func resume(_ database: DicomDatabase) {
        guard let key = DatabaseRoutingDelivery.key(of: database) else { return }
        resume(key)
    }

    private func resume(_ key: String) {
        let queue = processGraph.routingQueue
        let delivery = DatabaseRoutingDelivery(processGraph: processGraph)
        Task { await queue.resume(database: key, through: delivery) }
    }

    /// The same for the local databases of the Sources list, which nobody may
    /// show in this run. Only their folders are looked at, on a thread of its
    /// own, as one may be on a slow disk.
    private func resumeListedDatabases() {
        let paths = processGraph.preferences[DatabasePreferences.localDatabaseSources]?.paths ?? []
        guard !paths.isEmpty else { return }
        ActivityThread.startUnlisted(name: "Autorouting", keepsAwake: false) { [self] _ in
            for path in paths {
                guard let key = (DicomDatabase.baseDirPath(forPath: path) as NSString?)?.resolvingSymlinksAndAliases(),
                      RoutingPendingFolder().holdsAny(database: key),
                      // Another copy of the application goes on with it.
                      !DatabaseHold.isInUseElsewhere(key) else { continue }
                resume(key)
            }
        }
    }

    /// Applies the rules whose hour has come to the images that waited for it.
    private func applyDue() {
        let queue = processGraph.routingQueue
        let delivery = DatabaseRoutingDelivery(processGraph: processGraph)
        Task { await queue.applyDue(through: delivery) }
    }

    /// Sends what is queued, unless a drain is running already.
    @discardableResult
    func drain() -> Task<Bool, Never> {
        let queue = processGraph.routingQueue
        let delivery = DatabaseRoutingDelivery(processGraph: processGraph)
        return Task { await queue.drain(through: delivery) }
    }

    /// Applies the rules to images of `database`, on its thread: those given
    /// (the database window's menu, a plugin), or else those of the
    /// preferences. A rule with a schedule is applied by itself when its time
    /// comes; the others now, together.
    func apply(_ propertyLists: [Any]?, to images: [DicomImage], in database: DicomDatabase) {
        let stored = RoutingRule.rules(fromPropertyList: processGraph.preferences.array(forKey: RoutingRule.preferenceKey))
        let rules = propertyLists.map { RoutingRule.rules(fromPropertyList: $0) } ?? stored

        for rule in RoutingSchedule.scheduledRules(in: rules) {
            let delay = RoutingSchedule.delay(for: rule, at: Date())
            if delay.windowIsUnreadable {
                NSLog(" Autorouting rule \"%@\": its time window (%@ - %@) cannot be read; skipped",
                      rule.loggedName, rule.fromTime?.text ?? "(null)", rule.toTime?.text ?? "(null)")
                continue
            }
            schedule(rule, as: reference(to: rule, among: stored), for: images, in: database, after: delay.seconds)
        }

        let immediate = RoutingSchedule.immediateRules(in: rules)
        if !immediate.isEmpty {
            let outcomes = applyNow(immediate, to: images, in: database, stored: stored)
            DatabaseRoutingDelivery(processGraph: processGraph).reportFilterProblems(in: outcomes)
        }
    }

    /// Applies to images of `database`, on its thread, what someone chose by
    /// hand, and says what became of the images under each rule: one rule,
    /// although it is off, or every activated rule of the preferences when nil.
    /// A rule with a schedule is applied by itself when its time comes, unless
    /// that is now.
    func applyByHand(_ chosen: RoutingRule?, to images: [DicomImage], in database: DicomDatabase) -> [RoutingSelection.Outcome] {
        let stored = RoutingRule.rules(fromPropertyList: processGraph.preferences.array(forKey: RoutingRule.preferenceKey))
        var rules = stored.filter(\.isActivated)
        if var chosen {
            if !chosen.isActivated { chosen[RoutingRule.Key.activated] = .boolean(true) }
            rules = [chosen]
        }
        guard DatabaseRoutingDelivery.key(of: database) != nil else {
            return rules.map { RoutingSelection.Outcome(rule: $0, refusal: .notLocal) }
        }

        let now = Date()
        var outcomes: [RoutingSelection.Outcome] = []
        var immediate: [RoutingRule] = []
        for rule in rules {
            switch RoutingSchedule.date(for: rule, arrival: now, now: now) {
            case nil:
                outcomes.append(RoutingSelection.Outcome(rule: rule, refusal: .unreadableWindow))
            case let date? where date > now:
                schedule(rule, as: reference(to: rule, among: stored), for: images, in: database, after: Int64(date.timeIntervalSince(now).rounded()))
                outcomes.append(RoutingSelection.Outcome(rule: rule, refusal: .waits(until: date)))
            default:
                immediate.append(rule)
            }
        }
        guard !immediate.isEmpty else { return outcomes }
        return applyNow(immediate, to: images, in: database, stored: stored) + outcomes
    }

    /// How the queue finds `rule` again: in the preferences, when it is one of
    /// theirs. What someone asks for by hand while the autorouting is off is
    /// not for that preference to stop.
    private func reference(to rule: RoutingRule, among stored: [RoutingRule]) -> RoutingRuleReference {
        RoutingRuleReference(rule, isStored: stored.contains(rule),
                             isAutomatic: processGraph.preferences[NetworkPreferences.autoroutingActivated])
    }

    /// Queues images of `database` for one rule, as it is given, without
    /// applying its filter: the selectors plugins call.
    func queue(_ images: [DicomImage], for propertyList: Any?, in database: DicomDatabase) {
        guard let rule = propertyList.flatMap(RoutingRule.init(propertyList:)),
              let key = DatabaseRoutingDelivery.key(of: database) else { return }
        var files: [RoutedFile] = []
        if let exception = HorosObjCException.caught({ files = DatabaseRoutingCatalog(database: database).snapshots(of: images) }) {
            LogText.log(exception, stack: true, in: "-[DicomDatabase(Routing) addImages:toSendQueueForRoutingRule:]")
            return
        }
        let queue = processGraph.routingQueue
        let stored = RoutingRule.rules(fromPropertyList: processGraph.preferences.array(forKey: RoutingRule.preferenceKey))
        let reference = reference(to: rule, among: stored)
        Task { await queue.add(files, for: rule, as: reference, database: key) }
    }

    /// What `rules` choose among `images` of `database`, on its thread; a
    /// filter that cannot be applied is told of.
    private static func picks(_ rules: [RoutingRule], among images: [DicomImage], in database: DicomDatabase,
                              catalog: DatabaseRoutingCatalog) -> [RoutingSelection.Pick] {
        let outcomes = outcomes(of: rules, for: images, in: database, catalog: catalog)
        DatabaseRoutingDelivery(processGraph: process.processGraph).reportFilterProblems(in: outcomes)
        return outcomes.compactMap(\.pick)
    }

    /// The same, with what became of the images under each rule.
    private static func outcomes(of rules: [RoutingRule], for images: [DicomImage], in database: DicomDatabase,
                                 catalog: DatabaseRoutingCatalog) -> [RoutingSelection.Outcome] {
        var files: [RoutedFile] = []
        if let exception = HorosObjCException.caught({ files = catalog.snapshots(of: images) }) {
            LogText.log(exception, stack: true, in: "-[DicomDatabase(Routing) __applyRoutingRules:toImages:]")
            return rules.map { RoutingSelection.Outcome(rule: $0, refusal: .failed(exception.reason ?? exception.name.rawValue)) }
        }
        return RoutingSelection.outcomes(of: rules, for: files, nodes: DICOMNodeService.store.dicomNodes(),
                                         databasePath: database.dataBaseDirPath ?? "", catalog: catalog)
    }

    /// Applies `rules` now and queues what they chose.
    private func applyNow(_ rules: [RoutingRule], to images: [DicomImage], in database: DicomDatabase,
                          stored: [RoutingRule]) -> [RoutingSelection.Outcome] {
        let outcomes = Self.outcomes(of: rules, for: images, in: database, catalog: DatabaseRoutingCatalog(database: database))
        let picks = outcomes.compactMap(\.pick)
        guard !picks.isEmpty else { return outcomes }
        guard let key = DatabaseRoutingDelivery.key(of: database) else {
            NSLog(" Autorouting: the images are not in a local database; nothing queued")
            return outcomes
        }
        let queue = processGraph.routingQueue
        let references = Dictionary(picks.map { ($0.rule, reference(to: $0.rule, among: stored)) }) { first, _ in first }
        Task { await queue.add(picks, database: key) { references[$0] ?? RoutingRuleReference($0) } }
        return outcomes
    }

    /// Keeps images for a rule with a schedule until its time comes: by their
    /// IDs, as they are objects of the context that imported them, which is
    /// gone or busy by then. One whose time is now is applied at once.
    private func schedule(_ rule: RoutingRule, as reference: RoutingRuleReference, for images: [DicomImage],
                          in database: DicomDatabase, after seconds: Int64) {
        guard !images.isEmpty else { return }
        guard let key = DatabaseRoutingDelivery.key(of: database) else {
            NSLog(" Autorouting rule \"%@\": the images are not in a local database; nothing scheduled", rule.loggedName)
            return
        }
        let now = Date()
        let request = RoutingRequest(rule: reference, images: images.map { $0.objectID.uriRepresentation().absoluteString },
                                     arrival: now, due: now.addingTimeInterval(TimeInterval(seconds)))
        let queue = processGraph.routingQueue
        let delivery = DatabaseRoutingDelivery(processGraph: processGraph)
        Task {
            await queue.schedule(request, database: key)
            await queue.applyDue(through: delivery)
        }
    }

    /// Applies a rule whose time has come to the images of the local database
    /// `key` with these IDs, on a private-queue context of that database,
    /// whichever the browser shows. Not on the main thread: it reads every
    /// image, and asks the destination about each study when the rule says so.
    /// Cancelling the thread stops it, and it then chooses nothing.
    static func apply(_ rule: RoutingRule, toImages imageIDs: [String], ofDatabase key: String) -> RoutingApplicationResult {
        guard let database = DatabaseRoutingDelivery.database(key)?.privateQueueIndependentDatabase() as? DicomDatabase else { return .unavailable }
        var result = RoutingApplicationResult.unavailable
        database.performBlockAndWait {
            let images = (database.objects(withIDs: imageIDs) ?? []).compactMap { $0 as? DicomImage }
            let catalog = DatabaseRoutingCatalog(database: database, stopsWithThread: true)
            let files = Self.picks([rule], among: images, in: database, catalog: catalog).flatMap(\.files)
            result = catalog.wasStopped ? .cancelled : .applied(RoutingApplication(found: images.count, files: files))
        }
        return result
    }
}
