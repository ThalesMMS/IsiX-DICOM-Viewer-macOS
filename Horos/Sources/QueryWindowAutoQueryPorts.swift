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
import IsiXDICOMNetwork

/// The query nodes of the studies the automatic query decides on, by the
/// handle the scheduler knows each one by.
///
/// The nodes are Objective-C objects that the query, the outline and the
/// retrieve already share across threads, each guarding its own state; this
/// only keeps them, under its lock, between the query that found them and the
/// retrieve that asks for them. A run forgets the nodes of the run before it.
final class AutoQueryAnswerNodes: @unchecked Sendable {
    private let lock = NSLock()
    private var nodes: [Int: DCMTKQueryNode] = [:]
    private var next = 0
    /// Where this run sends what it chose, nil for this computer; no value
    /// until it is asked for.
    private var destination: DICOMNode??

    func forgetAll() {
        lock.withLock {
            nodes.removeAll()
            destination = nil
        }
    }

    /// Where this run sends what it chose: where the window's `menu` said when
    /// it was first asked, though the menu changes before the retrieve starts.
    /// A study claimed for one place and retrieved to another stayed in
    /// transfer to the first.
    func destination(ofMenu menu: DICOMNode?) -> DICOMNode? {
        lock.withLock {
            if case .some(let chosen) = destination { return chosen }
            destination = .some(menu)
            return menu
        }
    }

    /// The node as a value the scheduler can decide on.
    func study(of node: DCMTKQueryNode) -> AutoQueryStudy {
        let handle = lock.withLock { () -> Int in
            next += 1
            nodes[next] = node
            return next
        }
        return AutoQueryStudy(handle: handle, studyInstanceUID: node.uid() ?? "", patientID: node.patientID(), patient: node.patientOfCopies,
                              accessionNumber: node.accessionNumber(), modality: node.modality(),
                              studyDescription: node.theDescription(),
                              numberOfImages: node.numberImages().map { Int($0.int32Value) },
                              date: node.date() as Date?, time: node.time() as Date?)
    }

    func node(of study: AutoQueryStudy) -> DCMTKQueryNode? {
        lock.withLock { nodes[study.handle] }
    }
}

/// Answers of a query, handed from the thread that ran it to the window.
/// They are the nodes of `AutoQueryAnswerNodes`, shared the same way.
struct QueryAnswers: @unchecked Sendable {
    /// The studies of every node, merged and sorted.
    let items: [Any]
    /// The same by node, with whether it answered.
    var replies: [QueryNodeAnswers<AnyObject>.Reply] = []
}

/// The C-FIND of an instance of the automatic query, and of a patient, over
/// the Query window's nodes and the DCMTK adapter.
///
/// The window keeps it, and the scheduler's countdown keeps the window, as
/// the one-second timer of the window used to: the window lives as long as
/// its automatic query.
final class QueryWindowAutoQueryRunner: AutoQueryRunning {
    private let controller: QueryController
    private let answers: AutoQueryAnswerNodes

    init(controller: QueryController, answers: AutoQueryAnswerNodes) {
        self.controller = controller
        self.answers = answers
    }

    func runQuery(of instance: AutoQueryInstance) async throws -> [AutoQueryStudy] {
        let controller = self.controller
        guard let prepared = await controller.prepareAutoQueryRun(of: instance) else { return [] }

        let found = await ActivityThread.run(name: prepared.activityName, keepsAwake: false) {
            controller.queryAnswers(false, run: prepared.run, showing: !prepared.autoQuery)
        }
        try Task.checkCancellation()

        guard prepared.autoQuery else { return [] }
        await controller.keepAutoQueryAnswers(found, to: prepared.run.filters, of: instance.id)
        answers.forgetAll()
        // Only what this cycle found: what the window still lists of a node
        // that did not answer is not decided on again.
        return found.items.compactMap { $0 as? DCMTKQueryNode }.map(answers.study(of:))
    }

    func studies(ofPatientID patientID: String, for instance: AutoQueryInstance) async -> [AutoQueryStudy] {
        // The nodes saved in the instance, as its own query asks them: those
        // checked in the window are of the instance shown, which was saved
        // with them before it ran. Their entries are read on the main thread.
        let nodes = QueryWindowFilters(propertyList: instance.propertyList).nodeReferences
        let servers = await controller.currentWindowState().servers(for: nodes)
        let found = await ActivityThread.run(name: NSLocalizedString("Retrieving images...", comment: "")) {
            QueryAnswers(items: QueryController.queryPatientID(patientID, servers: servers))
        }
        return found.items.compactMap { $0 as? DCMTKQueryNode }.map(answers.study(of:))
    }
}

/// The retrieve of what the automatic query chose, over the retrieve of the
/// Query window.
final class QueryWindowAutoRetrieveStarter: AutoRetrieveStarting {
    /// A retrieve waits while more than this many run.
    static let mostRunningRetrieves = 5

    private let controller: QueryController
    private let answers: AutoQueryAnswerNodes
    private let processGraph: ProcessGraph

    init(controller: QueryController, answers: AutoQueryAnswerNodes, processGraph: ProcessGraph) {
        self.controller = controller
        self.answers = answers
        self.processGraph = processGraph
    }

    func mayStartRetrieve() async -> Bool {
        let controller = self.controller, graph = processGraph
        let local = await MainActor.run {
            controller.autoQueryValue && graph.currentBrowser?.database === DicomDatabase.activeLocal()
        }
        guard local else { return false }
        if await controller.retrieves.runningCount > Self.mostRunningRetrieves {
            NSLog("**** numberOfRunningRetrieve > 5... wait for next autoretrieve.")
            return false
        }
        return true
    }

    func retrieveInventory(of study: AutoQueryStudy) async -> AutoQueryRetrieveInventory? {
        guard let node = answers.node(of: study), let inventory = node.retrieveInventory else { return nil }
        let reported = study.numberOfImages ?? 0
        // A node that lists no series or instances: its counters judged the
        // last retrieve complete. While it reports the same count and what
        // arrived is still here, the study is here, whatever the files count:
        // decided on the count alone, a study the node counts more instances
        // in than it sends was retrieved again on every cycle.
        if inventory.judgedByPeerCounters {
            _ = node.refreshRetrieveInventory()
            if let here = AutoQueryRetrieveInventory.judgedByPeerCounters(inventory, reported: reported) { return here }
        }
        guard inventory.matchesReportedCount(reported) else { return nil }
        _ = node.refreshRetrieveInventory()
        return AutoQueryRetrieveInventory(expected: inventory.expectedCount, imported: inventory.importedCount,
                                          isSatisfied: node.leavesNothingToAsk(inventory))
    }

    /// In transfer by -stringIDForStudy: and where it goes, shared with the
    /// retrieves of the window: a study is not asked for again while its
    /// number stays the same.
    func claimTransfer(of study: AutoQueryStudy, expectedFiles: Int) async -> Bool {
        guard let node = answers.node(of: study) else { return false }
        let transfer = QueryController.transfer(of: node, to: answers.destination(ofMenu: controller.windowState.sendToNode))
        let files = Int32(truncatingIfNeeded: expectedFiles)
        return RetrieveInTransfer.withLock { inTransfer in
            guard (inTransfer[transfer] ?? 0) != files else { return false }
            inTransfer[transfer] = files
            return true
        }
    }

    func startRetrieve(of studies: [AutoQueryStudy], for instance: AutoQueryInstance) async {
        let destination = answers.destination(ofMenu: controller.windowState.sendToNode)
        let items = studies.compactMap(answers.node(of:)).map { $0.nodeToAsk(for: QueryController.transfer(of: $0, to: destination)) }
        guard !items.isEmpty else { return }
        for item in items {
            item.setShowErrorMessage(false)
        }

        let controller = self.controller
        let retrieving = QueryAnswers(items: items)
        let status = QueryController.singularPluralCount(items.count, NSLocalizedString("study", comment: ""),
                                                         NSLocalizedString("studies", comment: ""))
        let several = items.count > 1
        // Started now and not awaited: the scheduler goes on while it runs.
        Task.detached {
            await controller.retrieves.run {
                await ActivityThread.run(name: NSLocalizedString("Retrieving images...", comment: ""), configure: { thread in
                    thread.status = status
                    if several { thread.progress = 0 }
                }) {
                    controller.performRetrieve(retrieving.items, to: destination)
                }
            }
        }

        NSLog("______________________________________________")
        NSLog("Will auto-retrieve these items:")
        for item in items {
            NSLog("%@ - %d images", item.uid() ?? "", item.numberImages()?.int32Value ?? 0)
        }
        NSLog("______________________________________________")

        let description = items.count == 1
            ? String(format: NSLocalizedString("Will auto-retrieve %d study", comment: ""), Int32(items.count))
            : String(format: NSLocalizedString("Will auto-retrieve %d studies", comment: ""), Int32(items.count))
        let graph = processGraph
        await MainActor.run {
            graph.appController?.notificationTitle(NSLocalizedString("Q&R Auto-Retrieve", comment: ""), description: description,
                                                   name: "autoquery")
        }
    }
}
