/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit
import CoreData
import IsiXContracts
import IsiXDICOMNetwork
import IsiXPreferences

/// The retrieves of the window: what of the selection to ask for, the thread
/// that asks each node, the queue of Settings > Locations, and Retrieve &
/// View, which opens a viewer as soon as the first image of a study is here.
extension QueryController {
    // MARK: Asking for the selection

    @IBAction @objc(retrieve:)
    public func retrieve(_ sender: Any?) {
        retrieve(sender, onlyIfNotAvailable: false)
    }

    @objc(retrieve:onlyIfNotAvailable:)
    public func retrieve(_ sender: Any?, onlyIfNotAvailable: Bool) {
        retrieve(sender, onlyIfNotAvailable: onlyIfNotAvailable, forViewing: false)
    }

    @objc(retrieve:onlyIfNotAvailable:forViewing:)
    func retrieve(_ sender: Any?, onlyIfNotAvailable: Bool, forViewing: Bool) {
        let selectedRowIndexes = outlineView.selectedRowIndexes
        guard !selectedRowIndexes.isEmpty else { return }

        let selectedItems = selectedRowIndexes.compactMap { outlineView.item(atRow: $0) }
        retrieve(sender, onlyIfNotAvailable: onlyIfNotAvailable, forViewing: forViewing, items: selectedItems, showGUI: true)
    }

    /// Retrieves `items`: with `onlyIfNotAvailable`, only what is not complete
    /// here; with `forViewing`, to open them; with `showGUI`, telling the user.
    /// A study already being retrieved to the same place with the same number
    /// of images is not asked for again, and the user is told.
    @objc(retrieve:onlyIfNotAvailable:forViewing:items:showGUI:)
    func retrieve(_ sender: Any?, onlyIfNotAvailable: Bool, forViewing: Bool, items: [Any]!, showGUI: Bool) {
        let items = items ?? []
        let selectedItems = NSMutableArray()
        var takenItems: [Any] = []
        // In transfer already, or waiting in the queue: that retrieve brings them.
        var arrivingItems: [Any] = []

        // Retrieve with Option held asks for everything again, including what
        // the node declared it cannot send; otherwise a retrieve asks only for
        // what it can.
        let retryEverything = showGUI && !onlyIfNotAvailable && NSApp.currentEvent?.modifierFlags.contains(.option) == true

        // Command as the click held it: a question asked below has clicks of its own.
        let explicitlyQueued = NSApp.currentEvent?.modifierFlags.contains(.command) == true

        guard !items.isEmpty else { return }

        // Where the menu says now, for as long as the retrieve waits or runs.
        captureWindowState()
        let destination = windowState.sendToNode

        // The browser shows no database while one is rebuilt: a retrieve
        // would end without having asked for anything.
        guard processGraph.browserDatabase != nil else {
            if showGUI {
                _ = HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Query & Retrieve", comment: ""),
                                                message: Self.databaseBeingRebuilt,
                                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            }
            return
        }

        for item in items {
            let node = item as? DCMTKQueryNode
            node?.setShowErrorMessage(showGUI)
            node?.noSmartMode = retryEverything

            // A series of a study this node is retrieving now goes first in
            // that retrieve; what it already received is not asked for again.
            // Only here: what it brings does not go to another node.
            if destination == nil && !retryEverything && QueryController.giveSeriesToRunningRetrieve(item) {
                takenItems.append(item)
                continue
            }

            let reported = QueryController.int32((item as AnyObject).value(forKey: "numberImages"))
            if onlyIfNotAvailable {
                let localNumber = Int32(truncatingIfNeeded: localFileCount(forItem: item))

                let inventory = node?.retrieveInventory
                if let inventory {
                    // Read again also when nothing changed here: a row of the
                    // same study under another patient shares the inventory,
                    // and may have counted what is of that one.
                    inventory.invalidateImportRefresh()
                    _ = node?.refreshRetrieveInventory()
                }
                // Complete but for what the peer counts without listing or
                // cannot send, or its rules leave out: nothing to fetch while its count stays the same;
                // a new count queries the inventory again. A DICOMweb node does
                // list everything it has: what it counts without listing, while
                // fewer are here, its listing left out, as one with pages
                // shorter than asked does. With nothing of the study here, all
                // of it left out by the rules, the retrieve is what says so.
                let listingShort = inventory != nil && DICOMwebSources.isDICOMwebServer(node?.extraParameters()) &&
                    (inventory?.unlistedCount ?? 0) > 0 && localNumber < reported
                let wanted: Bool
                if let inventory, inventory.standsByPeerCounters(reported: Int(reported)) {
                    // A node that lists no series or instances leaves the
                    // inventory unconfirmed for good: its counters judged the
                    // last retrieve complete, and while it reports the same
                    // count and what arrived is still here there is nothing to
                    // fetch. Held to a confirmed inventory, each retrieve of
                    // what is missing brought the whole study again.
                    wanted = false
                } else if let inventory {
                    wanted = !inventory.matchesReportedCount(Int(reported)) || node?.leavesNothingToAsk(inventory) != true || listingShort
                        || (localNumber == 0 && !inventory.isSatisfied)
                } else {
                    wanted = localNumber < reported || reported == 0
                }
                if wanted {
                    if !markInTransfer(item, to: destination, reported: reported, into: selectedItems) { arrivingItems.append(item) }
                } else {
                    NSLog("Already here! We don't need to download it...")
                }
            } else if !markInTransfer(item, to: destination, reported: reported, into: selectedItems) {
                arrivingItems.append(item)
            }
        }

        // One asked for to be seen here opens as it arrives.
        if showGUI && !(forViewing && destination == nil) { tellInTransfer(arrivingItems, to: destination) }

        var startedTransfer = false
        var sendsTo = destination

        if let destination, !forViewing, selectedItems.count > 0 {
            // What does not go there is told before anything starts.
            let asked = selectedItems.map { $0 }
            let sent = itemsToRetrieve(of: asked, to: destination, telling: showGUI)
            let dropped = asked.filter { item in !sent.contains { ($0 as AnyObject) === (item as AnyObject) } }
            forgetRetrieveInTransfer(dropped, to: destination)
            selectedItems.setArray(sent)
            if sent.allSatisfy(Self.comesOnlyHere) { sendsTo = nil }
        }

        if selectedItems.count > 0 {
            if destination != nil && forViewing {
                // Nothing starts: left in transfer, they could not be asked
                // for again once the destination is this computer.
                forgetRetrieveInTransfer(selectedItems as? [Any], to: destination)
                if showGUI {
                    _ = HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Query & Retrieve", comment: ""),
                                                    message: NSLocalizedString("If you want to retrieve & view these images, change the destination to this computer ('retrieve to' menu).", comment: ""),
                                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                }
            } else {
                var wait: WaitRendering?

                if showGUI {
                    wait = WaitRendering(NSLocalizedString("Starting Retrieving...", comment: ""))
                    wait?.showWindow(self)
                }

                checkAndViewTry = -1

                let asking = selectedItems.map { item -> Any in
                    guard let node = item as? DCMTKQueryNode else { return item }
                    return node.nodeToAsk(for: Self.transfer(of: node, to: destination))
                }

                // The study each series was listed under, for the worker.
                for (item, asked) in zip(selectedItems, asking) where item is DCMTKSeriesQueryNode {
                    if let study = outlineView.parent(forItem: item) {
                        workers.recordStudy(study as AnyObject, ofSeries: asked as AnyObject)
                    }
                }

                // A retrieve the user asks for here waits its turn in the queue
                // of Settings > Locations; Command queues it behind the ones
                // under way. Retrieve & View and auto-retrieves do not wait.
                // What is retrieved, for its line in Activity: series as
                // series, and whose they are, which the study a series was
                // listed under knows.
                let summary = RetrieveRequestSummary(items: selectedItems.compactMap { item -> RetrieveRequestSummary.Item? in
                    guard let node = item as? DCMTKQueryNode else { return nil }
                    guard node is DCMTKSeriesQueryNode else { return .init(isSeries: false, patientName: node.name()) }
                    let description = node.theDescription() ?? ""
                    return .init(isSeries: true, patientName: (outlineView.parent(forItem: node) as? DCMTKQueryNode)?.name(),
                                 seriesLabel: description.isEmpty ? node.name() : description)
                })
                let status = Self.status(summary.text(
                    studyCount: { QueryController.singularPluralCount($0, NSLocalizedString("study", comment: ""), NSLocalizedString("studies", comment: "")) },
                    seriesCount: { String(format: NSLocalizedString("%d series", comment: ""), Int32($0)) }), to: sendsTo)
                var ticket: RetrieveQueue.Ticket?
                var shown = status
                if showGUI && !forViewing && !onlyIfNotAvailable {
                    // What it brings here, which a double click puts ahead.
                    let brings = Self.comingHere(asking, to: destination).map { QueryController.stringID(forStudy: $0) }
                    let queued = RetrieveQueue.shared.ticket(explicitlyQueued: explicitlyQueued, contents: Set(brings))
                    ticket = queued
                    shown = status
                    let position = RetrieveQueue.shared.position(of: queued)
                    if position > 0 {
                        shown = RetrieveQueueActivity.waitingStatus(status, position: position)
                    }
                }
                startRetrieveThread(of: QueryAnswers(items: asking), to: sendsTo, ticket: ticket, status: status, shown: shown)
                startedTransfer = true

                if showGUI {
                    Thread.sleep(forTimeInterval: 0.2)

                    wait?.close()
                }
            }
        }

        // Asked for to be seen: not after the retrieves ahead of it in line.
        if forViewing && destination == nil {
            for item in arrivingItems { RetrieveQueue.shared.startAhead(whatBrings: QueryController.stringID(forStudy: item)) }
        }

        // A study that is already complete here, and a selection refused
        // because the destination is another node, leave this method without a
        // transfer. A viewing session begun for them has nobody left to end
        // it, so settle them from what is on disk. One already in transfer has:
        // the retrieve that brings it ends it, and opens it until then.
        let unstarted = NSMutableArray(array: items)
        if startedTransfer {
            unstarted.removeObjects(in: selectedItems as? [Any] ?? [])
        }
        unstarted.removeObjects(in: takenItems)
        if !forViewing || destination == nil { unstarted.removeObjects(in: arrivingItems) }
        settleRetrieveViewing(forItems: unstarted as? [Any], cancelled: false)
    }

    // MARK: A retrieve to another node

    /// Whether the node of `item` sends to nobody else: DICOMweb answers the
    /// one who asks.
    nonisolated static func comesOnlyHere(_ item: Any) -> Bool {
        DICOMwebSources.isDICOMwebServer((item as? DCMTKQueryNode)?.extraParameters())
    }

    /// What `item` is in transfer as when it is retrieved to `destination`,
    /// nil for this computer.
    nonisolated static func transfer(of item: Any, to destination: DICOMNode?) -> StudyTransfer {
        StudyTransfer(item: stringID(forStudy: item), destination: comesOnlyHere(item) ? nil : destination?.aeTitle,
                      thisComputer: UserDefaults.defaultAETitle())
    }

    /// Those of `items` that a retrieve to `destination` brings here: only
    /// they have a viewing that ends with it. The same study may be coming here
    /// by another retrieve, which ends its own.
    nonisolated static func comingHere(_ items: [Any], to destination: DICOMNode?) -> [Any] {
        items.filter { transfer(of: $0, to: destination).destination == nil }
    }

    /// Whether `destination` is the node that has `item`.
    nonisolated static func isSource(_ destination: DICOMNode, of item: DCMTKQueryNode) -> Bool {
        !comesOnlyHere(item) && destination.address != nil && destination.address == item._hostname
            && Int32(truncatingIfNeeded: destination.port) == item._port
    }

    /// Whether two entries are of one node, whatever else was changed in them.
    nonisolated static func isSameNode(_ one: DICOMNode, _ other: DICOMNode) -> Bool {
        one.aeTitle == other.aeTitle && one.address == other.address && one.associationPort == other.associationPort
    }

    /// Whether `destination` is still among the nodes of Locations and turned on.
    nonisolated static func isAvailable(_ destination: DICOMNode) -> Bool {
        DICOMNodeService.dicomNodes(sendOnly: false, queryRetrieveOnly: false).contains { isSameNode($0, destination) }
    }

    nonisolated static func tellUnavailable(_ destination: DICOMNode) {
        DCMTKQueryNode.postNotice(NSLocalizedString("Retrieve Failed", comment: ""), String(format: NSLocalizedString(
            "The destination %@ is no longer available, and nothing was retrieved. Choose another destination in the 'Retrieve to' menu.",
            comment: "Query & Retrieve, notice: the node chosen in the Retrieve to menu was removed or turned off in Locations"),
            name(ofDestination: destination)))
    }

    /// What of `items` is asked for when the menu names another node, in their
    /// order. With `telling`, the user chooses what becomes of the studies of a
    /// DICOMweb node, which can only come here, and is told of those that are
    /// on the destination already or when it left Locations: each once.
    private func itemsToRetrieve(of items: [Any], to destination: DICOMNode, telling: Bool) -> [Any] {
        let name = Self.name(ofDestination: destination)
        guard Self.isAvailable(destination) else {
            NSLog("Retrieve: the destination is no longer a node, nothing asked for")
            if telling { Self.tellUnavailable(destination) }
            return []
        }

        var sent = items.filter { item in !((item as? DCMTKQueryNode).map { Self.isSource(destination, of: $0) } ?? false) }
        let onSource = items.count - sent.count
        let onlyHere = sent.filter(Self.comesOnlyHere).count
        if onlyHere > 0 && telling {
            var message = String(format: NSLocalizedString("DICOMweb nodes can only be retrieved to this computer, not sent to %@. Selected from DICOMweb nodes: %ld of %ld.",
                                                           comment: "Query & Retrieve, another node chosen in the Retrieve to menu: its name, how many of the selected come from DICOMweb nodes, and how many are selected"),
                                 name, onlyHere, items.count)
            if sent.count > onlyHere {
                message += "\n\n" + String(format: NSLocalizedString("The others are sent to %@ in either case.",
                                                                     comment: "Query & Retrieve, after the question about the studies of DICOMweb nodes: the rest of the selection goes to the node chosen, whatever the answer"), name)
            }
            if HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Query & Retrieve", comment: ""), message: message,
                                           defaultButton: NSLocalizedString("Retrieve to This Computer", comment: "Query & Retrieve, button: retrieve here the studies that cannot be sent to another node"),
                                           alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil) != HorosAlertPanel.defaultResponse {
                sent.removeAll(where: Self.comesOnlyHere)
            }
        }
        if onSource > 0 {
            NSLog("Retrieve: the source is the destination, %ld not asked for", onSource)
            if telling {
                DCMTKQueryNode.postNotice(NSLocalizedString("DICOM Query & Retrieve", comment: ""), String(format: NSLocalizedString(
                    "%@ is both the source and the destination: nothing from this node was sent. Choose another destination in the 'Retrieve to' menu.",
                    comment: "Query & Retrieve, notice: the node chosen in the Retrieve to menu is the one the studies are on"), name))
            }
        }
        return sent
    }

    /// What Activity says of a retrieve, with the node it sends to when that is
    /// not this computer.
    nonisolated static func status(_ status: String, to destination: DICOMNode?) -> String {
        guard let destination else { return status }
        return "\(status) \u{2192} \(name(ofDestination: destination))"
    }

    /// What the user calls the node: its description, or its AE title.
    nonisolated static func name(ofDestination node: DICOMNode) -> String {
        [node.nodeDescription, node.aeTitle, node.address].compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }

    /// Runs the retrieve of `items` to `destination`, nil for this computer, on
    /// a thread of its own that Activity lists with `shown` and can cancel,
    /// counted among this window's retrieves until it ends. With a `ticket`, it waits for its turn in the queue
    /// first, and Activity finds the ticket from the row to move or rename it.
    private func startRetrieveThread(of items: QueryAnswers, to destination: DICOMNode?, ticket: RetrieveQueue.Ticket?, status: String, shown: String) {
        let several = items.items.count > 1
        let retrieves = self.retrieves
        Task.detached { [self] in
            await retrieves.run {
                await ActivityThread.run(name: NSLocalizedString("Retrieving images...", comment: ""), configure: { thread in
                    if let ticket { thread.threadDictionary[RetrieveQueue.threadKey] = ticket }
                    thread.status = shown
                    if several { thread.progress = 0 }
                }) {
                    if let ticket {
                        self.performQueuedRetrieve(items.items, to: destination, ticket: ticket, status: status)
                    } else {
                        self.performRetrieve(items.items, to: destination)
                    }
                }
            }
        }
    }

    /// Adds `item` to `selectedItems` and records it as in transfer to
    /// `destination`, unless it is so with the same number of images, or its
    /// node reports none: returns whether it was added.
    private func markInTransfer(_ item: Any, to destination: DICOMNode?, reported: Int32, into selectedItems: NSMutableArray) -> Bool {
        let transfer = Self.transfer(of: item, to: destination)

        return RetrieveInTransfer.withLock { inTransfer in
            // We only want to re-retrieve the study if they are new files
            // compared to last time... we are maybe currently in the middle of
            // a retrieve...
            if AutoretrieveInTransfer.asks(count: reported, inTransfer: inTransfer[transfer]) {
                selectedItems.add(item)
                inTransfer[transfer] = reported
                return true
            }
            NSLog("Already in transfer.... We don't need to download it...")
            return false
        }
    }

    /// Tells the user that `items` were not asked for: a retrieve under way, or
    /// in line, takes them to the same place.
    private func tellInTransfer(_ items: [Any], to destination: DICOMNode?) {
        let here = Self.comingHere(items, to: destination)
        let elsewhere = items.filter { Self.transfer(of: $0, to: destination).destination != nil }
        let title = NSLocalizedString("DICOM Query & Retrieve", comment: "")
        if !here.isEmpty {
            DCMTKQueryNode.postNotice(title, ([NSLocalizedString(
                "Already being retrieved to this computer, or waiting in the queue, and not asked for again:",
                comment: "Query & Retrieve, notice: a retrieve asked for twice; the names of the studies follow")] + Self.listed(here)).joined(separator: "\n"))
        }
        if let destination, !elsewhere.isEmpty {
            DCMTKQueryNode.postNotice(title, ([String(format: NSLocalizedString(
                "Already being retrieved to %@, or waiting in the queue, and not asked for again:",
                comment: "Query & Retrieve, notice: a retrieve to another node asked for twice: the name of the node; the names of the studies follow"),
                Self.name(ofDestination: destination))] + Self.listed(elsewhere)).joined(separator: "\n"))
        }
    }

    /// The lines of a notice that name `items`.
    private nonisolated static func listed(_ items: [Any]) -> [String] {
        items.compactMap { $0 as? DCMTKQueryNode }.map { node in
            "\u{2022} " + [node.name()?.replacingOccurrences(of: "^", with: " "), node.theDescription()]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    @IBAction @objc(retrieveAndView:)
    public func retrieveAndView(_ sender: Any?) {
        // Refused during a rebuild, with no database to look in: a viewing
        // begun for it said "interrupted" over a study that is whole here.
        let hasDatabase = processGraph.browserDatabase != nil
        if hasDatabase && QueryController.progressiveRetrieveViewingEnabled() {
            let now = Date.timeIntervalSinceReferenceDate
            for row in outlineView.selectedRowIndexes {
                let item = outlineView.item(atRow: row)
                if RetrieveViewing.shared.begin(studyUID: QueryController.viewingStudyUID(item), seriesUID: QueryController.viewingSeriesUID(item), at: now) {
                    addPendingRetrieveAndViewItem(item)
                }
            }
        }
        retrieve(self, onlyIfNotAvailable: true, forViewing: true)
        if hasDatabase { view(self) }
    }

    @IBAction @objc(retrieveAndViewClick:)
    public func retrieveAndViewClick(_ sender: Any?) {
        let clicked = outlineView.clickedColumn
        if clicked >= 0 && clicked < outlineView.tableColumns.count &&
            outlineView.tableColumns[clicked].identifier.rawValue == "comment" {
            return
        }

        if outlineView.clickedRow >= 0 {
            retrieveAndView(sender)
        }
    }

    @objc(retrieveClick:)
    func retrieveClick(_ sender: Any?) {
        if outlineView.clickedRow >= 0 {
            retrieve(sender)
        }
    }

    /// Command on a row's download arrow (QueryOutlineView): that row only,
    /// queued behind the retrieves under way, as the event still holds Command.
    @objc(queueRetrieveOfItem:)
    func queueRetrieveOfItem(_ item: Any?) {
        if let item {
            retrieve(self, onlyIfNotAvailable: false, forViewing: false, items: [item], showGUI: true)
        }
    }

    // MARK: Series given to the retrieve of their study

    /// Series chosen while their study was being retrieved from the same node:
    /// that retrieve takes them first instead of a second one asking for the
    /// same instances, and their viewing ends with it. By node and study.
    private nonisolated static let seriesTakenByRunningRetrieve = SeriesTakenByRunningRetrieve()

    private final class SeriesTakenByRunningRetrieve: @unchecked Sendable {
        let lock = NSLock()
        var series: [String: [AnyObject]] = [:]
    }

    private nonisolated static func runningRetrieveKey(_ endpoint: String?, _ studyUID: String?) -> String {
        return String(format: "%@\n%@", endpoint ?? "", studyUID ?? "")
    }

    nonisolated static func giveSeriesToRunningRetrieve(_ item: Any) -> Bool {
        guard let series = item as? DCMTKSeriesQueryNode else { return false }
        let study = series.studyInstanceUID() ?? "", endpoint = series.inventoryEndpoint()
        guard !study.isEmpty, !(series.uid() ?? "").isEmpty else { return false }
        guard RetrievePlan.prioritize(series: series.uid() ?? "", study: study, endpoint: endpoint) else { return false }
        // Kept to end its viewing: without progressive viewing it has none.
        guard progressiveRetrieveViewingEnabled() else { return true }
        let taken = seriesTakenByRunningRetrieve
        taken.lock.lock()
        defer { taken.lock.unlock() }
        let key = runningRetrieveKey(endpoint, study)
        var list = taken.series[key] ?? []
        if !list.contains(where: { $0 === series }) { list.append(series) }
        taken.series[key] = list
        return true
    }

    nonisolated static func seriesTakenByRetrieve(of item: Any) -> [Any] {
        guard let study = item as? DCMTKStudyQueryNode else { return [] }
        let taken = seriesTakenByRunningRetrieve
        taken.lock.lock()
        defer { taken.lock.unlock() }
        let key = runningRetrieveKey(study.inventoryEndpoint(), study.uid())
        let series = taken.series[key] ?? []
        taken.series[key] = nil
        return series
    }

    /// The series given to a retrieve of `study` that has ended.
    private nonisolated static func seriesTakenByEndedRetrieve(ofStudy study: String) -> [Any] {
        let taken = seriesTakenByRunningRetrieve
        taken.lock.lock()
        defer { taken.lock.unlock() }
        // Another retrieve of the study may go on: its series end with it.
        let ended = taken.series.filter { key, series in
            guard let endpoint = (series.first as? DCMTKSeriesQueryNode)?.inventoryEndpoint() else { return false }
            return key == runningRetrieveKey(endpoint, study) && !RetrievePlan.isRunning(study: study, endpoint: endpoint)
        }
        for key in ended.keys { taken.series[key] = nil }
        // Not flatMap: to an array of Any it would give the lists, not the series.
        let series: [AnyObject] = Array(ended.values.joined())
        return series
    }

    /// A retrieve that no window asked for (PACS On-Demand, a link, XML-RPC,
    /// the web portal, a plug-in) has ended, and what it received was judged:
    /// the viewings of the series given to it end with it, as they do with a
    /// retrieve of the window. Posted on the thread of that retrieve.
    @objc(studyTransferDidFinish:)
    nonisolated func studyTransferDidFinish(_ notification: Notification) {
        guard let study = notification.object as? String else { return }
        let ended = QueryController.seriesTakenByEndedRetrieve(ofStudy: study)
        if !ended.isEmpty { settleRetrieveViewing(forItems: ended, cancelled: Thread.current.isCancelled) }
    }

    // MARK: The retrieve threads

    /// A retrieve that ends, however it ends, is no longer in transfer: an
    /// entry left in transfer made every later retrieve of the study stop at
    /// "Already in transfer", without a word.
    nonisolated func forgetRetrieveInTransfer(_ items: [Any]!, to destination: DICOMNode?) {
        RetrieveInTransfer.withLock { inTransfer in
            for item in items ?? [] {
                inTransfer[Self.transfer(of: item, to: destination)] = nil
            }
        }
    }

    /// A retrieve of the queue: waits for its turn, retrieves, and makes room
    /// for the next. Stopped in Activity while it waits, it ends as a cancelled
    /// retrieve, without having asked the node for anything.
    ///
    /// Its transfer runs on a thread of its own in each turn. When another
    /// retrieve is moved to the top in Activity and this one must yield, that
    /// thread is cancelled, as Stop cancels a retrieve, and this one waits in
    /// line again on the same Activity line. In its next turn it asks again
    /// for what had not ended: each node then asks only for the instances
    /// that are not in the database, when it lists them (the missing ones
    /// with DICOMweb and WADO; with C-MOVE and C-GET at the IMAGE level, one
    /// request per series, none for a series that is complete). A node that
    /// does not list its instances is asked for the study again. Every turn
    /// sends to `destination`, the one the menu showed when it was asked for.
    nonisolated func performQueuedRetrieve(_ items: [Any], to destination: DICOMNode?, ticket: RetrieveQueue.Ticket, status: String) {
        autoreleasepool {
            let queue = RetrieveQueue.shared
            let turns = RetrieveQueue.Turns(items)
            // What the batch knows of a node that refused a C-GET in every
            // form, for all its turns: one made in each turn forgot, when the
            // retrieve yielded, the notice it was holding and which items the
            // node had not sent.
            let getRefusals = GetBatchRefusal()
            let handed = QueryAnswers(items: items)
            // What the items are in transfer with, to stay so while they wait
            // to resume: the end of a transfer forgets it.
            let inTransfer = RetrieveInTransfer.withLock { counts in
                items.map { counts[Self.transfer(of: $0, to: destination)] }
            }
            let retrieve = Thread.current
            while true {
                // The line shows the retrieve's place, which moves as the ones
                // ahead end or the user reorders the queue in Activity.
                let interrupted = queue.isInterrupted(ticket)
                guard queue.waitForTurn(ticket, whileWaiting: { position in
                    Thread.current.status = interrupted ? RetrieveQueueActivity.resumingStatus(status, position: position)
                        : RetrieveQueueActivity.waitingStatus(status, position: position)
                }) else {
                    forgetRetrieveInTransfer(turns.remaining, to: destination)
                    break
                }
                Thread.current.status = status
                // A transfer cancelled to yield is no cancellation by the
                // user: its nodes raise no notice of one.
                var shown: [Bool] = []
                let back = queue.runTurn(ticket, start: { configure, transfer in
                    // Not a second line in Activity: the transfer's thread
                    // reports on itself, beginning with what the line shows.
                    ActivityThread.startUnlisted(name: retrieve.name ?? "", configure: { thread in
                        configure(thread)
                        thread.status = retrieve.status
                        thread.progress = retrieve.progress
                    }) { _ in transfer() }
                }, willYield: {
                    for item in items {
                        let node = item as? DCMTKQueryNode
                        shown.append(node?.showErrorMessage() ?? false)
                        node?.setShowErrorMessage(false)
                    }
                }, whileRunning: { transfer in
                    // The line is this thread: it shows what the transfer's reports.
                    retrieve.status = transfer.status
                    retrieve.progress = transfer.progress
                    retrieve.progressDetails = transfer.progressDetails
                }, resumes: { !turns.remaining.isEmpty }) {
                    self.performRetrieve(handed.items, to: destination, turns: turns, getRefusals: getRefusals)
                }
                for (item, value) in zip(items, shown) { (item as? DCMTKQueryNode)?.setShowErrorMessage(value) }
                guard back else { break }
                RetrieveInTransfer.withLock { counts in
                    for (item, count) in zip(items, inTransfer) where !turns.hasEnded(item as AnyObject) {
                        counts[Self.transfer(of: item, to: destination)] = count
                    }
                }
            }
            // The viewings end here, once, and not with each turn: one that
            // yielded is still to bring what they wait for, and the series
            // given to it end with their study. What had ended was not
            // interrupted by the stop of the rest.
            settleRetrieveViewing(forItems: Self.comingHere(items, to: destination).filter { turns.hasEnded($0 as AnyObject) }, cancelled: false)
            settleRetrieveViewing(forItems: Self.comingHere(turns.remaining, to: destination), cancelled: true)
            queue.finish(ticket)
        }
    }

    /// One turn of a queued retrieve, on the thread of its transfer: `turns`
    /// knows what the turns before it ended, which is not asked for again,
    /// and `getRefusals` which nodes refused a C-GET in every form in them.
    nonisolated func performRetrieve(_ array: [Any], to destination: DICOMNode?, turns: RetrieveQueue.Turns, getRefusals: GetBatchRefusal) {
        autoreleasepool {
            performRetrieveOnThisThread(array, to: destination, turns: turns, getRefusals: getRefusals)
        }
    }

    /// Retrieves `array` on the calling worker thread, in the order of the
    /// window's nodes, to this computer or to the node chosen now in the
    /// retrieve menu.
    @objc(performRetrieve:)
    public nonisolated func performRetrieve(_ array: [Any]!) {
        performRetrieve(array ?? [], to: windowState.sendToNode)
    }

    /// The same to `destination`, nil for this computer, whatever the menu
    /// shows meanwhile.
    nonisolated func performRetrieve(_ array: [Any], to destination: DICOMNode?) {
        autoreleasepool {
            performRetrieveOnThisThread(array, to: destination, turns: nil, getRefusals: nil)
        }
    }

    /// The one way out of a retrieve, whether or not it asked a node for
    /// anything: its items leave the transfer, and what was opened to view
    /// them learns how it ended. A refusal that returned by itself left them
    /// in transfer, and a viewing that waited for ever. The viewings of a
    /// queued retrieve (`turns`) end once its last turn has.
    private nonisolated func performRetrieveOnThisThread(_ given: [Any], to destination: DICOMNode?, turns: RetrieveQueue.Turns?, getRefusals: GetBatchRefusal?) {
        // What an earlier turn ended is not refused, nor told as lost.
        // The destination of a retrieve of the queue was there when it was
        // asked for, and stays the one it goes to.
        let refused = turns == nil && isGone(destination, for: given) || refusesRetrieve(turns?.remaining ?? given, to: destination)
        if !refused {
            askNodes(for: given, to: destination, turns: turns, getRefusals: getRefusals)
        }

        forgetRetrieveInTransfer(given, to: destination)
        guard turns == nil else { return }

        // Whatever was opened for viewing now learns how the transfer ended.
        // Opening the viewer never meant success; the peer's counters and the
        // confirmed inventory decide, on the main thread where the state is
        // read.
        settleRetrieveViewing(forItems: Self.comingHere(given, to: destination), cancelled: refused || Thread.current.isCancelled)
        if refused { stopLookingForImages(of: given) }
    }

    /// What a retrieve asked for, or whose turn comes, during a rebuild says.
    private nonisolated static var databaseBeingRebuilt: String {
        NSLocalizedString("The database is being rebuilt, and nothing was retrieved. Retrieve again once the rebuild has ended.",
                          comment: "Query & Retrieve, a retrieve asked for while the database is rebuilt")
    }

    /// Whether the node to send to left Locations. The user is told, but of a
    /// retrieve that tells no failure, as an automatic one.
    private nonisolated func isGone(_ destination: DICOMNode?, for given: [Any]) -> Bool {
        guard let destination, !Self.isAvailable(destination) else { return false }
        NSLog("Retrieve: the destination is no longer a node, nothing asked for")
        if given.contains(where: { ($0 as? DCMTKQueryNode)?.showErrorMessage() == true }) { Self.tellUnavailable(destination) }
        return true
    }

    /// Whether nothing can be asked for: the database is being rebuilt, or
    /// every node of the retrieve needs the listener, which is off. One that
    /// sends to another node does not: that one receives. The user is told, but
    /// of a retrieve that tells no failure.
    private nonisolated func refusesRetrieve(_ given: [Any], to destination: DICOMNode?) -> Bool {
        guard workerGraph?.browserDatabase != nil else { // During DB rebuild
            NSLog("----- retrieve: nothing asked for, the database is being rebuilt")
            let lost = given.compactMap { $0 as? DCMTKQueryNode }.filter { $0.showErrorMessage() }
            if !lost.isEmpty {
                DCMTKQueryNode.performSelector(onMainThread: #selector(DCMTKQueryNode.errorMessage(_:)), with:
                    [NSLocalizedString("Retrieve Failed", comment: ""), ([Self.databaseBeingRebuilt] + Self.listed(lost)).joined(separator: "\n"),
                     NSLocalizedString("OK", comment: "")] as NSArray, waitUntilDone: false)
            }
            return true
        }

        // This used to refuse every retrieval whenever the listener was off,
        // and to return in silence. A WADO retrieval is a C-FIND and then plain
        // HTTP GETs, so nothing listens for it; a user who runs no SCP was
        // blocked from the one method that would have worked, with only an
        // NSLog to say so. Refuse only a batch in which nothing could succeed,
        // and say it where it can be seen.
        let retrieveModes = given.map { item -> NSNumber in
            let parameters = (item as? DCMTKQueryNode)?.extraParameters() as? [String: Any] ?? [:]
            return NSNumber(value: RetrieveListenerRequirement.retrieveMode(forServer: parameters))
        }
        // This computer may be among the nodes too: its listener is the one off.
        let title = destination?.aeTitle, elsewhere = title == UserDefaults.defaultAETitle() ? nil : title
        guard workerGraph?.dicomListener.isListening == false &&
            RetrieveListenerRequirement.listenerRequired(forEveryRetrieveMode: retrieveModes, moveDestination: elsewhere) else { return false }
        NSLog("----- isStoreSCPRunning == NO, and every node in this retrieve needs the listener")
        DCMTKQueryNode.performSelector(onMainThread: #selector(DCMTKQueryNode.errorMessage(_:)), with:
            [NSLocalizedString("Retrieve Failed", comment: ""),
             NSLocalizedString("These nodes retrieve with C-MOVE, which requires the DICOM Listener. Activate it in Preferences - Listener, or use C-GET or WADO.", comment: ""),
             NSLocalizedString("OK", comment: "")] as NSArray, waitUntilDone: false)
        return true
    }

    /// Nothing of `items` is on its way: no try to open them stays scheduled.
    private nonisolated func stopLookingForImages(of items: [Any]) {
        let handed = QueryAnswers(items: items)
        DispatchQueue.main.async {
            for item in handed.items { self.deferredCalls.cancel(Self.checkAndViewName(item)) }
        }
    }

    /// Asks the nodes for `given`, one after the other, to send it to
    /// `destination`, nil for this computer.
    private nonisolated func askNodes(for given: [Any], to destination: DICOMNode?, turns: RetrieveQueue.Turns?, getRefusals batchRefusals: GetBatchRefusal?) {
        // A retrieve the user renamed in Activity keeps its name.
        let ticket = RetrieveQueue.ticket(of: Thread.current)
        let label = ticket.flatMap { RetrieveQueue.shared.label(of: $0) }
        Thread.current.name = (label ?? "").isEmpty ? NSLocalizedString("Retrieving images...", comment: "") : label

        let moveArray = NSMutableArray()

        // What the retrieve reads of the window: copied on the main thread
        // when it started, or by the last copy before an automatic one.
        let state = windowState

        // Apply the same order for retrieving, as the sources order
        var reorderedArray: [Any] = []
        func contains(_ list: [Any], _ item: Any) -> Bool { list.contains { ($0 as AnyObject) === (item as AnyObject) } }

        for source in state.sources {
            let server = source.server
            for case let node as DCMTKQueryNode in given {
                if node._hostname == server?.address && node._port == (server?.associationPort ?? 0) && !contains(reorderedArray, node) {
                    reorderedArray.append(node)
                }
            }
        }

        for node in given where !contains(reorderedArray, node) {
            reorderedArray.append(node)
        }

        var array = given
        if given.count == reorderedArray.count {
            array = reorderedArray
        } else {
            NSLog("------- array.count != reorderedArray.count : QueryController performRetrieve")
        }

        do {
            try HorosObjCException.perform {
                let dictionary = NSMutableDictionary(dictionary: self.queryManager?.parameters() as? [AnyHashable: Any] ?? [:], copyItems: true)

                NSLog("Retrieve START")

                var allowNonCMOVE = true

                for case let object as DCMTKQueryNode in array {
                    dictionary["retrieveMode"] = ((object.extraParameters() as NSDictionary?)?.value(forKey: "retrieveMode") as? NSObject)?.copy()
                    dictionary["calledAET"] = (object.value(forKey: "calledAET") as? NSObject)?.copy()
                    dictionary["hostname"] = (object.value(forKey: "hostname") as? NSObject)?.copy()
                    dictionary["port"] = (object.value(forKey: "port") as? NSObject)?.copy()
                    dictionary["transferSyntax"] = (object.value(forKey: "transferSyntax") as? NSObject)?.copy()

                    dictionary["moveDestination"] = UserDefaults.defaultAETitle()

                    // The C-MOVE destination chosen when it was asked for.
                    if let destination {
                        dictionary["moveDestination"] = destination[DICOMNode.Key.aeTitle]?.object

                        allowNonCMOVE = false
                    }

                    if let destination, Self.isSource(destination, of: object) {
                        // The window told so when it was asked for there.
                        NSLog("move source == move destination -> Do Nothing")
                        turns?.markEnded(object)
                    } else {
                        let d = NSMutableDictionary()
                        d["query"] = object
                        d[DCMTKQueryNode.settlesViewingKey] = true
                        d["retrieveMode"] = dictionary.object(forKey: "retrieveMode")

                        if type(of: object) == DCMTKSeriesQueryNode.self, let study = self.studyOfSeries(object) {
                            d["study"] = study // for WADO retrieve at Series level
                        }

                        if let destination = dictionary.object(forKey: "moveDestination") {
                            d["moveDestination"] = destination
                        }

                        moveArray.add(d)
                    }
                }

                // Several at once: what did not arrive complete is told in one
                // notice once all have ended, not in one notice each.
                let batch = moveArray.count > 1
                if batch {
                    for case let d as NSDictionary in moveArray {
                        (d.object(forKey: "query") as? DCMTKQueryNode)?.deferFailureNotice = true
                    }
                }
                // A node that refuses the Storage contexts of a C-GET in every
                // form answers each study so: this retrieve asks it once, and
                // tells once how many did not come. The next retrieve asks again.
                // A queued retrieve brings the memory of its earlier turns, with
                // the items they left to a refusal.
                let getRefusals = batch ? batchRefusals ?? GetBatchRefusal() : nil

                var i = 0
                for case let d as NSDictionary in moveArray {
                    if Thread.current.isCancelled { break }
                    guard let object = d.object(forKey: "query") as? DCMTKQueryNode else { continue }

                    // Ended in a turn before this retrieve yielded.
                    if turns?.hasEnded(object) == true {
                        i += 1
                        Thread.current.progress = CGFloat(Float(i) / Float(moveArray.count))
                        continue
                    }

                    // Not asked of a node that refused an earlier one in every
                    // form: it ends as a retrieve that brought nothing, and is
                    // counted in the notice of that refusal.
                    let getNode = object.getStorageRoleNode
                    let byGet = allowNonCMOVE && !DICOMwebSources.isDICOMwebServer(object.extraParameters())
                        && QueryController.int32(d.object(forKey: "retrieveMode")) == Int32(DICOMRetrieveMode.cGet.rawValue)
                    if byGet, getRefusals?.asksRetrieve(ObjectIdentifier(object), from: getNode) == false {
                        NSLog("---- retrieve: not asked, the node refused every form of the Storage presentation contexts of a C-GET earlier in this retrieve")
                        object.lastRetrieveIncomplete = true
                        object.lastRetrieveMissing = -1
                        object.countOfSuboperations = 0
                        object.countOfSuccessfulSuboperations = 0
                        self.forgetRetrieveInTransfer([object], to: destination)
                        turns?.markEnded(object)
                        i += 1
                        Thread.current.progress = CGFloat(Float(i) / Float(moveArray.count))
                        continue
                    }

                    var status: String?

                    if type(of: object) == DCMTKStudyQueryNode.self {
                        if array.count == 1 {
                            status = String(format: NSLocalizedString("%d study", comment: ""), Int32(array.count))
                        } else {
                            status = String(format: NSLocalizedString("%d studies", comment: ""), Int32(array.count))
                        }

                        if let name = object.name() {
                            status = (status ?? "") + " - " + name
                        }
                    }

                    if type(of: object) == DCMTKSeriesQueryNode.self {
                        status = String(format: NSLocalizedString("%d series", comment: ""), Int32(array.count))

                        // A series knows only its own number and description;
                        // who it belongs to is on the study it was listed under.
                        if let patientName = (d.object(forKey: "study") as? DCMTKQueryNode)?.name(), !patientName.isEmpty {
                            status = (status ?? "") + " - " + patientName
                        }

                        if let description = object.theDescription() {
                            status = (status ?? "") + " - " + description
                        }
                    }

                    Thread.current.status = status.map { Self.status($0.replacingOccurrences(of: "^", with: " "), to: Self.comesOnlyHere(object) ? nil : destination) }

                    object.getBatchRefusal = getRefusals
                    object.refusedCredentials = getRefusals?.credentials
                    do {
                        try HorosObjCException.perform {
                            if HorosDICOMGlobalAbortRequested() == 0 {
                                if allowNonCMOVE {
                                    object.move(d as? [AnyHashable: Any], retrieveMode: QueryController.int32(d.object(forKey: "retrieveMode")))
                                } else {
                                    object.move(d as? [AnyHashable: Any], retrieveMode: Int32(DICOMRetrieveMode.cMove.rawValue))
                                }
                            }
                        }
                    } catch {
                        NSLog("dictionary keys: %@", ((d.allKeys as? [String]) ?? []).joined(separator: ", "))
                        NSLog("object: %@", object.uid() ?? "(null)")
                        QueryController.log(error, "-[QueryController performRetrieve:]")
                    }
                    object.getBatchRefusal = nil
                    object.refusedCredentials = nil
                    // The one the node refused in every form.
                    if byGet { getRefusals?.leave(ObjectIdentifier(object), to: getNode) }

                    self.forgetRetrieveInTransfer([object], to: destination)
                    // A transfer cancelled, to yield or by the user, has not ended.
                    if !Thread.current.isCancelled { turns?.markEnded(object) }

                    i += 1
                    Thread.current.progress = CGFloat(Float(i) / Float(moveArray.count))
                    if Thread.current.isCancelled {
                        // move: has observed this worker's cancellation. Do not
                        // broadcast an abort to unrelated retrievals or another
                        // application instance.
                        break
                    }
                }

                if batch {
                    // A turn cancelled once every item had ended has no turn
                    // after it to tell how the batch ended: it tells it.
                    let ended = !Thread.current.isCancelled || turns?.remaining.isEmpty == true
                    let told = ended && HorosDICOMGlobalAbortRequested() == 0
                    // The refusal of every form, once for each node that gave it:
                    // how many of the batch it did not send, then what its notice
                    // says of the node and of the answer.
                    var toldRefusals: Set<GetStorageRoleNode> = []
                    for refusal in getRefusals?.refusals ?? [] where told {
                        guard let notice = refusal.notice else { continue }
                        let count = String(format: NSLocalizedString("%lu of %lu were not retrieved from this node. It refused the request below, and was not asked again in this retrieve:", comment: "retrieve of several studies; a notice of the refused request follows"),
                                           refusal.retrieves, moveArray.count)
                        DCMTKQueryNode.postNotice(NSLocalizedString("Query Failed (1)", comment: ""), count + "\n\n" + notice)
                        toldRefusals.insert(refusal.node)
                    }
                    var incomplete: [String] = []
                    for case let d as NSDictionary in moveArray {
                        guard let object = d.object(forKey: "query") as? DCMTKQueryNode else { continue }
                        object.deferFailureNotice = false
                        if !object.lastRetrieveIncomplete || !object.showErrorMessage() {
                            continue
                        }
                        // Counted in the notice of the refusal, which says why it did not come.
                        if let node = getRefusals?.node(refusing: ObjectIdentifier(object)), toldRefusals.contains(node) { continue }
                        var what = (object.name() ?? "").replacingOccurrences(of: "^", with: " ")
                        if let description = object.theDescription(), !description.isEmpty {
                            what = what.isEmpty ? description : String(format: "%@, %@", what, description)
                        }
                        let missing = object.lastRetrieveMissing > 0
                            ? String(format: NSLocalizedString("%ld missing", comment: "instances missing from a retrieved study"), object.lastRetrieveMissing)
                            : NSLocalizedString("not complete", comment: "a retrieved study with instances missing")
                        incomplete.append(String(format: "\u{2022} %@ \u{2014} %@", what, missing))
                    }
                    if !incomplete.isEmpty && told {
                        let message = String(format: NSLocalizedString("%lu of %lu did not arrive complete. Retrieve them again to complete them:", comment: "retrieve of several studies"),
                                             incomplete.count, moveArray.count) + "\n" + incomplete.joined(separator: "\n")
                        DCMTKQueryNode.performSelector(onMainThread: #selector(DCMTKQueryNode.errorMessage(_:)), with:
                            [NSLocalizedString("Retrieve Incomplete", comment: ""), message, NSLocalizedString("Continue", comment: "")] as NSArray,
                                                       waitUntilDone: false)
                    }
                }

                Thread.sleep(forTimeInterval: 0.5) // To allow errorMessage on the main thread...

                if self.windowState.visible && HorosDICOMGlobalAbortRequested() == 0 {
                    for item in array {
                        (item as? DCMTKQueryNode)?.setShowErrorMessage(true)
                    }
                }

                NSLog("Retrieve END")
            }
        } catch {
            QueryController.log(error, "-[QueryController performRetrieve:]")
        }
    }

    /// The study a series row was listed under: the outline's parent on the
    /// main thread, the one recorded when its retrieve started elsewhere.
    nonisolated func studyOfSeries(_ series: AnyObject) -> AnyObject? {
        if Thread.isMainThread {
            // Not assumeMainActor(series): a Debug (batch mode) build of
            // Swift 6.4 crashes in SILGen on the thunk it makes for an
            // AnyObject value. The series and the study stay on this thread.
            nonisolated(unsafe) let series = series
            nonisolated(unsafe) var study: AnyObject?
            MainActor.assumeIsolated { study = self.outlineView?.parent(forItem: series) as AnyObject? }
            return study
        }
        return workers.study(ofSeries: series)
    }

    /// The name of the delayed -checkAndView: of `item`, which only a viewer
    /// opened for that item cancels.
    nonisolated static func checkAndViewName(_ item: Any?) -> String {
        guard let item else { return "checkAndView" }
        return "checkAndView \(ObjectIdentifier(item as AnyObject).hashValue)"
    }

    // MARK: How a viewing ends

    /// How a viewing session ends, from what the peer reported and what is on
    /// disk. Called when a transfer finishes and when one never starts: a
    /// session left in "receiving" shows "transfer in progress" for ever.
    nonisolated func settleRetrieveViewing(forItems items: [Any]!, cancelled: Bool) {
        let items = items ?? []
        guard Thread.isMainThread else {
            // The nodes, which the retrieve threads and the window share.
            let handed = QueryAnswers(items: items)
            DispatchQueue.main.async {
                self.settleRetrieveViewing(forItems: handed.items, cancelled: cancelled)
            }
            return
        }

        let viewing = RetrieveViewing.shared
        var settled = items
        for item in items {
            settled.append(contentsOf: QueryController.seriesTakenByRetrieve(of: item))
        }
        for case let node as DCMTKQueryNode in settled {
            let study = QueryController.viewingStudyUID(node), series = QueryController.viewingSeriesUID(node)
            if viewing.state(studyUID: study, seriesUID: series) == nil { continue }
            // The retrieve inventory is what the completeness column trusts:
            // expected SOP instances from the hierarchical query, imported ones
            // from the database. The peer's counters only stand in when there
            // is none.
            let completeness = localCompleteness(forItem: node)
            let inventory = node.retrieveInventory
            var expected = Int(node.countOfSuboperations)
            let received = Int(node.countOfSuccessfulSuboperations)
            var failed = (expected > received && !cancelled) ? expected - received : 0
            let confirmed = inventory?.inventoryConfirmed ?? node.imageInventoryConfirmed
            // What the retrieve asked for: the series the node's rules left out
            // are no part of it, nor a failure.
            if let inventory, inventory.inventoryConfirmed {
                expected = inventory.scopeExpectedCount
                failed = max(failed, inventory.rejectedUIDs.count)
                if DICOMwebSources.isDICOMwebServer(node.extraParameters()) && inventory.excludedSeries.isEmpty
                    && inventory.reportedCount > inventory.localCountWithVersions {
                    // It holds more than it listed, and than is here.
                    expected = max(expected, inventory.reportedCount)
                } else if !inventory.needsAttention && inventory.receivedAwaitingImportCount == 0 {
                    // All is here but what the node was known not to send: no
                    // loss. What it failed to send for the first time is one.
                    (expected, failed) = (inventory.scopeImportedCount, 0)
                }
            }
            let fallback: Int
            if (inventory?.excludedSeries.count ?? 0) > 0 {
                fallback = 0
            } else {
                fallback = completeness?.remoteCountIsKnown == true ? completeness?.remoteCount ?? 0 : 0
            }
            let localCount: Int
            if let inventory, inventory.inventoryConfirmed {
                localCount = inventory.scopeImportedCount
            } else {
                localCount = completeness?.localCount ?? 0
            }
            viewing.transferEnded(studyUID: study, seriesUID: series, cancelled: cancelled, received: received,
                                  expected: expected > 0 ? expected : fallback,
                                  failed: failed, inventoryConfirmed: confirmed, localCount: localCount,
                                  at: Date.timeIntervalSinceReferenceDate)
            if !viewing.isPending(studyUID: study, seriesUID: series) {
                removePendingRetrieveAndViewItem(node)
            }
        }
    }

    /// What was indexed after the transfer ended still counts for its viewing.
    @objc(retrieveInventoryDidRefresh:)
    nonisolated func retrieveInventoryDidRefresh(_ notification: Notification) {
        let node = notification.object as? DCMTKQueryNode
        onMainActor {
            self.outlineView?.needsDisplay = true
            guard let node, let inventory = node.retrieveInventory, inventory.inventoryConfirmed else { return }
            RetrieveViewing.shared.importedCountChanged(studyUID: QueryController.viewingStudyUID(node), seriesUID: QueryController.viewingSeriesUID(node),
                                                        localCount: inventory.scopeImportedCount)
        }
    }

    // MARK: Retrieve & View

    // Retrieve-and-view on the host viewer. The transfer is the existing one;
    // what changes is when the viewer opens (as soon as the database holds the
    // first image of the item, on the batch that brings it, not on a 20-try
    // timer), how the open viewer learns about the rest, and what the operator
    // is told.
    private nonisolated static let pendingItems = PendingItems()

    private final class PendingItems: @unchecked Sendable {
        let lock = NSLock()
        var items: [AnyObject] = []
    }

    nonisolated static func progressiveRetrieveViewingEnabled() -> Bool {
        return PreferencesSource.process.preferences[NetworkPreferences.progressiveRetrieveViewing]
    }

    nonisolated static func viewingStudyUID(_ item: Any?) -> String {
        if let series = item as? DCMTKSeriesQueryNode { return series.studyInstanceUID() ?? "" }
        return ((item as AnyObject?)?.value(forKey: "uid") as? String) ?? ""
    }

    nonisolated static func viewingSeriesUID(_ item: Any?) -> String {
        if let series = item as? DCMTKSeriesQueryNode { return series.uid() ?? "" }
        return ""
    }

    @objc(addPendingRetrieveAndViewItem:)
    public nonisolated func addPendingRetrieveAndViewItem(_ item: Any?) {
        guard let item = item as AnyObject? else { return }
        let pending = QueryController.pendingItems
        pending.lock.lock()
        if !pending.items.contains(where: { $0 === item || $0.isEqual(item) }) { pending.items.append(item) }
        pending.lock.unlock()
    }

    @objc(removePendingRetrieveAndViewItem:)
    public nonisolated func removePendingRetrieveAndViewItem(_ item: Any?) {
        guard let item = item as AnyObject? else { return }
        let pending = QueryController.pendingItems
        pending.lock.lock()
        pending.items.removeAll { $0 === item || $0.isEqual(item) }
        pending.lock.unlock()
    }

    /// Retrieve-and-view items waiting for their first image.
    @objc(pendingRetrieveAndViewItems)
    public nonisolated func pendingRetrieveAndViewItems() -> [Any] {
        let pending = QueryController.pendingItems
        pending.lock.lock()
        defer { pending.lock.unlock() }
        return pending.items
    }

    /// A batch just landed: open every pending item it concerns, now.
    @objc(openPendingRetrieveAndViewItemsForStudyUIDs:)
    public func openPendingRetrieveAndViewItems(forStudyUIDs studyUIDs: [Any]!) {
        let studyUIDs = (studyUIDs ?? []).compactMap { $0 as? String }
        let viewing = RetrieveViewing.shared
        for item in pendingRetrieveAndViewItems() {
            let study = QueryController.viewingStudyUID(item)
            if !studyUIDs.contains(study) { continue }
            if !viewing.isPending(studyUID: study, seriesUID: QueryController.viewingSeriesUID(item)) {
                removePendingRetrieveAndViewItem(item)
                continue
            }
            checkAndView(item)
        }
    }

    /// A C-STORE for a pending item completed: the importer looks on a timer, so
    /// nudge it. The listener nudges it as well, for a study a viewer shows
    /// while no query window is open; the two share one throttle.
    @objc(observeStoreCompletedNotification:)
    nonisolated func observeStoreCompletedNotification(_ notification: Notification) {
        guard let study = notification.userInfo?["study"] as? String, !study.isEmpty,
              QueryController.progressiveRetrieveViewingEnabled() else { return }
        DatabaseIngest.process.instanceQueued(ofStudy: study)
    }

    /// Images were added: refresh the windows, and open the pending items
    /// their studies concern.
    @objc(observeDatabaseAddNotification:)
    nonisolated func observeDatabaseAddNotification(_ notification: Notification) {
        performSelector(onMainThread: #selector(refresh(_:)), with: self, waitUntilDone: false)

        guard QueryController.progressiveRetrieveViewingEnabled() && !pendingRetrieveAndViewItems().isEmpty else { return }
        let images = notification.userInfo?[OsirixAddToDBNotificationImagesArray] as? [Any] ?? []
        var studies = Set<String>()
        for image in images {
            if let uid = (image as AnyObject).value(forKeyPath: "series.study.studyInstanceUID") as? String {
                studies.insert(uid)
            }
        }
        if RetrieveViewing.shared.concernsPending(studyUIDs: Array(studies)) {
            performSelector(onMainThread: #selector(openPendingRetrieveAndViewItems(forStudyUIDs:)), with: Array(studies), waitUntilDone: false)
        }
    }

    /// Opens the item once its first image is here, trying again every second
    /// while it is pending (or twenty times, without progressive viewing). It
    /// is looked for in the local database whatever database the window shows,
    /// which comes back to the local one, closing its viewers, only to open it.
    @objc(checkAndView:)
    func checkAndView(_ item: Any?) {
        guard window?.isVisible == true else { return }

        let pending = QueryController.progressiveRetrieveViewingEnabled() &&
            RetrieveViewing.shared.isPending(studyUID: QueryController.viewingStudyUID(item), seriesUID: QueryController.viewingSeriesUID(item))

        if checkAndViewTry < 0 && !pending {
            return
        }

        let db = DicomDatabase.activeLocal()
        let browser = processGraph.currentBrowser
        DatabaseIngest.process.requestImport(of: db)

        var hidden = false
        func look() {
            guard let context = db?.managedObjectContext else { return }

            N2ManagedObjectContextPerformAndWait(context) {
                MainActor.assumeIsolated {
                    hidden = self.checkAndView(item, in: context, database: db, browser: browser)
                }
            }
        }
        look()
        if hidden {
            // Showing it gives the database another context: looked for again.
            browser?.database = db
            look()
        }
    }

    /// Whether an image of the item is here, in a database the window does not
    /// show: nothing is then opened, nor another try scheduled.
    private func checkAndView(_ item: Any?, in context: NSManagedObjectContext, database db: DicomDatabase?, browser: BrowserController?) -> Bool {
        var hidden = false
        do {
            try HorosObjCException.perform {
                var success = false
                let node = item as AnyObject?
                // The local copies, when all are under another patient than the row's.
                var anothers: [DicomStudy] = []

                if let node, type(of: node) == DCMTKStudyQueryNode.self {
                    let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
                    request.predicate = NSPredicate(format: "(studyInstanceUID == %@)", argumentArray: [node.value(forKey: "uid") as Any])

                    let copies = ((try? context.fetch(request)) ?? []).compactMap { $0 as? DicomStudy }
                    // A copy under another patient than the row's is not what was asked for.
                    let own = (item as? DCMTKQueryNode)?.ownCopy(among: copies)
                    if own == nil { anothers = copies }
                    if let study = own, let browser {
                        let seriesArray = browser.childrenArray(study) ?? []

                        if let series = seriesArray.first as AnyObject?, let image = (series.value(forKey: "images") as? NSSet)?.anyObject() as? DicomImage,
                           browser.database != nil { // Not during its rebuild
                            if browser.database !== db {
                                hidden = true
                                return
                            }
                            if !browser.findAndSelectFile(nil, image: image, shouldExpand: false) {
                                browser.showEntireDatabase()
                                // The server mode hides the browser and stops rebuilding its
                                // list, which is where the study is opened from.
                                browser.refreshStudyList(whileHidden: true)
                                if browser.findAndSelectFile(nil, image: image, shouldExpand: false) { success = true }
                            } else {
                                success = true
                            }

                            if success {
                                browser.databaseOpenStudy(study)
                                RetrieveViewing.shared.viewerOpened(studyUID: QueryController.viewingStudyUID(item), seriesUID: QueryController.viewingSeriesUID(item),
                                                                    localCount: RetrieveViewing.uniqueInstanceCount(ofStudyOrSeries: study),
                                                                    at: Date.timeIntervalSinceReferenceDate)
                                self.removePendingRetrieveAndViewItem(item)
                            }
                        }
                    }
                }

                if let node, type(of: node) == DCMTKSeriesQueryNode.self {
                    let predicate = NSPredicate(format: "(seriesDICOMUID == %@)", argumentArray: [node.value(forKey: "uid") as Any])

                    let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Series")
                    request.predicate = predicate

                    let seriesArray = ((try? context.fetch(request)) ?? []).compactMap { $0 as? DicomSeries }
                    let copies = seriesArray.compactMap(\.study)
                    let own = (item as? DCMTKQueryNode)?.ownCopy(among: copies)
                    if own == nil { anothers = copies }
                    if let own, let series = seriesArray.first(where: { $0.study === own }), let browser,
                       let images = browser.childrenArray(series), !images.isEmpty, browser.database != nil {
                        if browser.database !== db {
                            hidden = true
                            return
                        }
                        NSLog("%d local series", Int32(seriesArray.count))

                        browser.viewerOpener.asOneCommand {
                            browser.openViewer(fromImages: [images], movie: false, viewer: nil, keyImagesOnly: false)
                        }

                        if self.preferences[ViewerPreferences.autoTiling] {
                            NSApp.sendAction(#selector(AppController.tileWindows(_:)), to: nil, from: self)
                        } else {
                            self.processGraph.appController?.checkAllWindowsAreVisible(self, makeKey: true)
                        }

                        success = true
                        RetrieveViewing.shared.viewerOpened(studyUID: QueryController.viewingStudyUID(item), seriesUID: QueryController.viewingSeriesUID(item),
                                                            localCount: RetrieveViewing.uniqueInstanceCount(ofStudyOrSeries: series),
                                                            at: Date.timeIntervalSinceReferenceDate)
                        self.removePendingRetrieveAndViewItem(item)
                    }
                }

                // The corrected study may be on its way while the item is in
                // transfer, however long that takes. Once it has ended, what
                // came under another patient ends the viewing, and is told.
                let arriving = !anothers.isEmpty && RetrieveInTransfer.withLock { $0[Self.transfer(of: item, to: nil)] } != nil
                if !anothers.isEmpty && !arriving
                    && (item as? DCMTKQueryNode)?.tellStudySentAsAnothers(copies: anothers.map { StudyPatientIdentity($0) }) == true {
                    self.removePendingRetrieveAndViewItem(item)
                    self.deferredCalls.cancel(Self.checkAndViewName(item))
                } else if !success {
                    DatabaseIngest.process.requestImport(of: db)

                    let stillPending = QueryController.progressiveRetrieveViewingEnabled() &&
                        RetrieveViewing.shared.isPending(studyUID: QueryController.viewingStudyUID(item), seriesUID: QueryController.viewingSeriesUID(item))
                    let tries = self.checkAndViewTry
                    self.checkAndViewTry -= 1
                    if (tries > 0 || stillPending || arriving) && self.sendToPopup.indexOfSelectedItem == 0 {
                        self.deferredCalls.perform(Self.checkAndViewName(item), after: 1.0) { [weak self] in
                            if arriving, let self { self.checkAndViewTry = max(self.checkAndViewTry, 0) }
                            self?.checkAndView(item)
                        }
                    }
                } else {
                    // The viewer is open. A retry scheduled before (by -view:,
                    // or by a batch that came too early) would find the item
                    // too and open a second viewer: a batch the database adds
                    // opens a pending item at once, before the retry fires.
                    self.deferredCalls.cancel(Self.checkAndViewName(item))
                }
            }
        } catch {
            QueryController.log(error, "-[QueryController checkAndView:]")
        }
        return hidden
    }

    @IBAction @objc(view:)
    public func view(_ sender: Any?) {
        let item = outlineView.item(atRow: outlineView.selectedRow)

        checkAndViewTry = 20
        if let item {
            (item as? DCMTKQueryNode)?.forgetStudySentAsAnothersTold()
            checkAndView(item)
        }
    }
}
