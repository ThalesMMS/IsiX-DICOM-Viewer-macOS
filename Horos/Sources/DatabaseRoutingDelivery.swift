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

/// What the routing queue needs of the app when it drains: the stored nodes,
/// the queued images read again from their database, the send through the
/// process's send queue, and the alerts.
struct DatabaseRoutingDelivery: RoutingDelivery {
    let processGraph: ProcessGraph

    /// Which database an order's images are in: the base folder of the main
    /// database of a local one; nil for a database that is not local, whose
    /// images are not routed.
    static func key(of database: DicomDatabase) -> String? {
        guard database.isLocal() else { return nil }
        let main = database.isMainDatabase() ? database : (database.mainDatabase as? DicomDatabase)
        return main?.baseDirPath
    }

    func nodes() async -> [DICOMNode] {
        DICOMNodeService.store.dicomNodes()
    }

    func state() async -> RoutingState {
        RoutingState(rules: RoutingRule.rules(fromPropertyList: processGraph.preferences.array(forKey: RoutingRule.preferenceKey)),
                     isOn: processGraph.preferences[NetworkPreferences.autoroutingActivated], isProtected: ProtectedMode.isActive)
    }

    /// On a thread the Activity window lists with its Cancel button, as those
    /// of the sends, since the destination may take long to answer. Quitting
    /// cancels it and waits for it; the images are then for the next run.
    func apply(_ rule: RoutingRule, toImages images: [String], database: String) async -> RoutingApplicationResult {
        guard !IncomingImportGate.shared.isStopped else { return .interrupted }
        let status = String(format: NSLocalizedString("Choosing the images to send to %@",
                                                      comment: "Activity, while a routing rule is applied: the destination, which may be asked which studies it has"),
                            rule.destinationName ?? "")
        let result = await ActivityThread.run(name: NSLocalizedString("Routing...", comment: ""), configure: { $0.status = status }) {
            DatabaseRouting.apply(rule, toImages: images, ofDatabase: database)
        }
        return result == .cancelled && IncomingImportGate.shared.isStopped ? .interrupted : result
    }

    /// Two destinations may ask at once for a database that has to be opened.
    private static let opening = NSLock()

    /// The local database whose key is `key`: the one that is open, or else
    /// that database opened again, since one the browser no longer shows is
    /// closed. Nil when its index is not there, as on a disk that is not
    /// connected, or when another copy of the application has it.
    static func database(_ key: String) -> DicomDatabase? {
        func open() -> DicomDatabase? {
            (DicomDatabase.allDatabases() ?? []).lazy.compactMap { $0 as? DicomDatabase }.first { $0.isLocal() && $0.baseDirPath == key }
        }
        if let open = open() { return open }
        opening.lock()
        defer { opening.unlock() }
        if let open = open() { return open }
        // One that another copy of the application has is left out unsaid:
        // opening it would show an alert at each try.
        guard let index = DicomDatabase.sqlFilePath(forBasePath: key), FileManager.default.fileExists(atPath: index),
              !DatabaseHold.isInUseElsewhere(key) else { return nil }
        return DicomDatabase(atPath: key)
    }

    /// Read on a thread of its own, on a private-queue context of the local
    /// database that queued them; nil when that database cannot be opened.
    func currentFiles(of order: RoutingOrder) async -> [RoutedFile]? {
        await withCheckedContinuation { continuation in
            Thread {
                continuation.resume(returning: Self.read(order))
            }.start()
        }
    }

    private static func read(_ order: RoutingOrder) -> [RoutedFile]? {
        guard let reader = database(order.database)?.privateQueueIndependentDatabase() as? DicomDatabase else { return nil }
        var files: [RoutedFile] = []
        reader.performBlockAndWait {
            if let exception = HorosObjCException.caught({
                let images = (reader.objects(withIDs: order.files.map(\.id)) ?? []).compactMap { $0 as? DicomImage }
                files = DatabaseRoutingCatalog(database: reader).snapshots(of: images)
            }) {
                LogText.log(exception, stack: true, in: "-[DicomDatabase(Routing) routing]")
            }
        }
        return files
    }

    func fileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    func sendOptions() async -> DICOMSendOptions {
        DICOMSendOptions(callingAETitle: UserDefaults.defaultAETitle(), associationsPerBatch: 1,
                         mostConcurrentSends: processGraph.preferences[NetworkPreferences.maximumSendGlobalControllerConcurrentThreads])
    }

    /// Quitting cancels the threads of the sends as their Cancel button does,
    /// after it has closed the gate of the imports: what it stops, or finds yet
    /// to start, is for the next run to send.
    func send(_ request: DICOMSendRequest) async -> RoutingSendResult {
        guard !IncomingImportGate.shared.isStopped else { return .interrupted(unsent: nil) }
        let failures = RoutingStoreFailures()
        switch await processGraph.dicomSendQueue.send(request, through: RoutingStoreTransport(failures: failures)) {
        case .sent: return .sent
        case .cancelled: return IncomingImportGate.shared.isStopped ? .interrupted(unsent: failures.first?.unsent) : .cancelled
        case .failed: return .failed(failures.first ?? RoutingSendFailure(name: "", reason: ""))
        }
    }

    // MARK: Alerts

    /// Whether autorouting problems are shown, and not only logged.
    private var showsErrors: Bool {
        processGraph.preferences[NetworkPreferences.showErrorMessagesForAutorouting]
            && !processGraph.preferences[NetworkPreferences.hidesListenerErrors]
    }

    func reportUnresolvedDestination(_ problem: String) async {
        NSLog("**** Autorouting suspended: %@", problem)
        guard showsErrors else { return }
        showAlert(problem)
    }

    func reportFailedSend(_ failure: RoutingSendFailure, to node: DICOMNode, nextTry: RoutingNextTry) async {
        let aet = node[DICOMNode.Key.aeTitle]?.text ?? "(null)"
        let address = node[DICOMNode.Key.address]?.text ?? "(null)"
        let port = node[DICOMNode.Key.port]?.text ?? "(null)"
        // Logged whether or not it is shown, so how many alerts a run would
        // raise can be counted without a screen. The log takes the reason that
        // tells the files by their place in the send; the alert names them.
        NSLog("**** Autorouting error reported for %@@%@:%@ - %@", aet, address, port, failure.logReason)
        guard showsErrors else { return }
        let server = String(format: NSLocalizedString("Server: %@ at %@, port %@",
                                                      comment: "autorouting alert: the node a send failed to, by its AE title, address and port"),
                            aet, address, port)
        let failed = switch nextTry {
        case .afterInterval:
            NSLocalizedString("Autorouting DICOM StoreSCU operation failed.\rI will try again in 30 secs.", comment: "")
        case .whenWindowOpens(let date):
            String(format: NSLocalizedString("Autorouting DICOM StoreSCU operation failed.\rThe time window of the rule is closed. I will try again when it opens: %@",
                                             comment: "autorouting alert: the send failed and is tried again at this date and time"),
                   DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short))
        case .none:
            NSLocalizedString("Autorouting DICOM StoreSCU operation failed.",
                              comment: "autorouting alert: the send failed and is not tried again")
        }
        showAlert(String(format: "%@\r\r%@\r%@\r\r%@", failed, failure.name, failure.reason, server))
    }

    func reportGivenUp(_ givenUp: RoutingGivenUp) async {
        guard showsErrors else { return }
        showAlert(nil, givenUp: givenUp)
    }

    /// The rules told to have a filter that cannot be applied, each with the
    /// filter and the reason.
    private static let toldFilters = Mutex<Set<[String]>>([])

    /// Tells of the rules of `outcomes` whose filter cannot be applied, once in
    /// this run for each rule and reason: they send nothing at every import.
    /// Any thread.
    func reportFilterProblems(in outcomes: [RoutingSelection.Outcome]) {
        guard showsErrors else { return }
        let problems = outcomes.compactMap { outcome -> String? in
            guard case .filterError(let reason)? = outcome.refusal else { return nil }
            let name = outcome.rule[RoutingRule.Key.name]?.text ?? ""
            let isNew = Self.toldFilters.withLock { $0.insert([name, outcome.rule.effectiveFilter ?? "", reason]).inserted }
            return isNew ? String(format: NSLocalizedString("Rule \"%@\": nothing was sent, because the filter of the rule has an error: %@", comment: "Routing by hand: name of the rule, and the error"), name, reason) : nil
        }
        guard !problems.isEmpty else { return }
        showAlert(nil, filterProblems: problems)
    }

    /// Whether an autorouting alert is open.
    @MainActor private static var alertOpen = false
    /// What the user has yet to be told was given up, one entry for each rule
    /// and destination however long nobody answers the open alert.
    @MainActor private static var givenUp: [RoutingGivenUp] = []
    /// The rules whose filter cannot be applied that the user has yet to be told of.
    @MainActor private static var filterProblems: [String] = []

    /// The alert, on the main thread, without waiting for it: the drain goes
    /// on. It opens from the main run loop, so that the main queue and the main
    /// actor go on while it is open. One at a time: a problem met meanwhile is
    /// only logged, which leaves a single alert whose suppression button stops
    /// the alerts. What was given up meanwhile, and the filters that cannot be
    /// applied, follow it in one alert: nothing else will tell of them again.
    private func showAlert(_ problem: String?, givenUp: RoutingGivenUp? = nil, filterProblems: [String] = []) {
        let graph = processGraph
        onMainRunLoop {
            givenUp?.add(to: &Self.givenUp)
            Self.filterProblems += filterProblems
            guard !Self.alertOpen else { return }
            Self.alertOpen = true
            defer { Self.alertOpen = false }
            var next = problem ?? Self.takeUntold()
            while let text = next, graph.preferences[NetworkPreferences.showErrorMessagesForAutorouting] {
                let alert = NSAlert()
                alert.messageText = NSLocalizedString("Autorouting Error", comment: "")
                alert.informativeText = text
                alert.showsSuppressionButton = true
                alert.runModal()
                if alert.suppressionButton?.state == .on {
                    graph.preferences.set(false, for: NetworkPreferences.showErrorMessagesForAutorouting)
                }
                next = Self.takeUntold()
            }
        }
    }

    /// The filters that cannot be applied and what was given up since it was
    /// last asked for, as the alert says it; nil for nothing.
    @MainActor private static func takeUntold() -> String? {
        defer { (givenUp, filterProblems) = ([], []) }
        guard !givenUp.isEmpty || !filterProblems.isEmpty else { return nil }
        return (filterProblems + givenUp.map { route in
            String(format: NSLocalizedString("The routing rule \"%@\" could not send these to \"%@\" and will not try again. Images: %@. Studies: %@.",
                                             comment: "autorouting alert, once the tries of a rule are over: rule, destination, number of images, number of studies"),
                   route.ruleName ?? "", route.destinationName ?? "",
                   NumberFormatter.localizedString(from: NSNumber(value: route.images), number: .decimal),
                   NumberFormatter.localizedString(from: NSNumber(value: route.studies), number: .decimal))
        }).joined(separator: "\r\r")
    }
}

/// The failures a routed send met, for the alert that names them.
final class RoutingStoreFailures: Sendable {
    private let recorded = Mutex<[RoutingSendFailure]>([])

    func record(_ failure: RoutingSendFailure) {
        recorded.withLock { $0.append(failure) }
    }

    var first: RoutingSendFailure? {
        recorded.withLock { $0.first }
    }
}

/// The C-STORE of a routed send, through `DCMTKStoreSCU`, on a thread the
/// Activity window lists as "Routing..." with its Cancel button. A failure
/// shows no alert of its own: the routing queue reports the first of a
/// destination and logs the rest.
struct RoutingStoreTransport: DICOMSendTransport {
    let failures: RoutingStoreFailures

    func store(_ part: DICOMStorePart) async -> DICOMSendOutcome {
        await tryStore(part).outcome
    }

    func tryStore(_ part: DICOMStorePart) async -> DICOMSendTry {
        let count = String(format: "%@ %@", NumberFormatter.localizedString(from: NSNumber(value: part.files.count), number: .decimal),
                           part.files.count == 1 ? NSLocalizedString("file", comment: "") : NSLocalizedString("files", comment: ""))
        let status = String(format: NSLocalizedString("Forwarding %@ to %@", comment: ""), count,
                            part.destination.nodeDescription ?? "(null)")
        let failures = self.failures
        return await ActivityThread.run(name: NSLocalizedString("Routing...", comment: "")) {
            let thread = Thread.current
            thread.status = status
            let destination = part.destination
            let storeSCU = DCMTKStoreSCU(callingAET: part.callingAETitle, calledAET: destination.aeTitle,
                                         hostname: destination.address, port: part.port, filesToSend: part.files,
                                         transferSyntax: Int32(truncatingIfNeeded: part.transferSyntax),
                                         compression: part.compression, extraParameters: destination.propertyList)
            let failure = storeSCU.sendReportingFailure()
            if thread.isCancelled {
                failures.record(RoutingSendFailure(name: "", reason: "", unsent: storeSCU.report.filesToTryAgain(of: part.files)))
                return DICOMSendTry(outcome: .cancelled)
            }
            guard let failure else { return DICOMSendTry(outcome: .sent) }
            // The name is the alert's: what failed, in the user's language.
            var routed = RoutingSendFailure(name: failure.category.localizedTitle, reason: failure.reason, logReason: failure.logReason)
            let unsent = storeSCU.report.filesToTryAgain(of: part.files)
            routed.unsent = unsent
            routed.reachedDestination = storeSCU.openedAssociation
            failures.record(routed)
            thread.status = NSLocalizedString("Sending failed. Will re-try later...", comment: "")
            return DICOMSendTry(outcome: .failed, unsent: unsent)
        }
    }

    /// A routed send is a C-STORE; it never takes these routes.
    func sendByDICOMweb(_ request: DICOMSendRequest) async -> DICOMSendOutcome {
        .failed
    }

    func sendByDirectTransfer(_ request: DICOMSendRequest) async -> DICOMSendOutcome {
        .failed
    }
}
