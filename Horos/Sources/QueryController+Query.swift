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
import IsiXContracts
import IsiXDICOMNetwork
import IsiXDICOMFile
import IsiXPreferences

/// The query of the window: the filters of a preset sent to each activated
/// node, the answers merged into one list as they come, and the nodes the
/// window lists. The rules of each field are QueryWindowField of
/// IsiXDICOMNetwork.
extension QueryController {
    // MARK: Asking

    @IBAction @objc(query:)
    public func query(_ sender: Any?) {
        do {
            try HorosObjCException.perform {
                if sender is NSSearchField, let chars = NSApp.currentEvent?.characters, let first = chars.utf16.first {
                    if first != 13 && first != 3 { return }
                }

                self.autoQueryTimer(self)

                _ = self.queryWithDisplayingErrors(true)

                self.queryButtonPressed = true

                if let field = sender as? NSSearchField {
                    field.selectText(self)
                }
            }
        } catch {
            if let exception = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException {
                LogText.log(exception, stack: false, in: "-[QueryController query:]")
            }
        }
    }

    /// Queries with the filters of the window, on the main thread.
    @objc(queryWithDisplayingErrors:)
    public func queryWithDisplayingErrors(_ showError: Bool) -> Bool {
        let run = windowRun()
        captureWindowState()
        _ = queryAnswers(showError, run: run, showing: !autoQueryValue)
        return false
    }

    /// Queries the activated nodes of `instance`, a preset, with its filters,
    /// and shows the answers in the Query/Retrieve window. In the automatic
    /// query's window a query of the window shows its answers as they come
    /// only: the scheduler keeps and shows those of each instance.
    @objc(queryWithDisplayingErrors:instance:)
    public func queryWithDisplayingErrors(_ showError: Bool, instance: NSMutableDictionary!) -> Bool {
        let filters = QueryWindowFilters(propertyList: instance as? [String: Any] ?? [:])
        _ = queryAnswers(showError, run: queryRun(filters), showing: !autoQueryValue)
        return false
    }

    /// The query of the window itself: its filters, and the very nodes
    /// checked in it, or the selected one when none is.
    func windowRun() -> QueryWindowRun {
        var run = queryRun(windowFilters(withDICOMNodes: true))
        run.checkedSources = currentWindowState().sourcesForPatientQuery()
        return run
    }

    /// One query with `filters`, as the thread that runs it receives it; main
    /// thread. A query of the window reads the dates of its pickers, whatever
    /// dates the filters hold.
    func queryRun(_ filters: QueryWindowFilters) -> QueryWindowRun {
        var filters = filters
        filters.fromDate = fromDate?.dateValue ?? Date()
        filters.toDate = toDate?.dateValue ?? Date()
        return queryRun(dated: filters)
    }

    /// The same with the dates `filters` hold, and the nodes as the sources
    /// table lists them when it starts.
    func queryRun(dated filters: QueryWindowFilters) -> QueryWindowRun {
        preferences.set(sourcesArray, forKey: queryArrayPrefs)
        let keyword = filters.field == .customField ? customFieldKeyword(forAttribute: filters.customFieldAttribute) : nil
        var sources = QueryWindowState()
        sources.sources = currentSources()
        return QueryWindowRun(filters: filters, customFieldKeyword: keyword, sources: sources)
    }

    /// The keyword of the attribute titled `title` in the custom field's menu.
    func customFieldKeyword(forAttribute title: String?) -> String? {
        let dicomField = dicomFields.first { $0.title() == title }
        let tag = (UInt32(UInt16(truncatingIfNeeded: dicomField?.group() ?? 0)) << 16) | UInt32(UInt16(truncatingIfNeeded: dicomField?.element() ?? 0))
        return try? IsiXDCMTKDictionary.keyword(forTag: tag)
    }

    /// The answers of the nodes of `run`, queried with its filters, merged and
    /// sorted, and those of each node with whether it answered; on any thread,
    /// and shown in the window when `showing`. The automatic query runs it on a
    /// thread of its own.
    nonisolated func queryAnswers(_ showError: Bool, run: QueryWindowRun, showing: Bool) -> QueryAnswers {
        let onMain = Thread.isMainThread
        let workers = self.workers
        let tempResultArray = NSMutableArray()

        workers.beginRealtimeAnswers(showing: onMain)

        objc_sync_enter(self)
        workers.cancelQueryThreads()
        objc_sync_exit(self)

        autoQueryLock.lock()

        let nodes = run.asked
        var replies: [QueryNodeAnswers<AnyObject>.Reply] = []
        // The query was refused here: the nodes it did not go to are not silent.
        var refused = false

        do {
            try HorosObjCException.perform {
                workers.isFirstNode = true

                if onMain {
                    MainActor.assumeIsolated { // Clean the list
                        self.answersByNode[self.windowRefreshID] = nil
                        self.refreshList([])
                    }
                }

                for node in nodes {
                    guard let server = node.server else { continue }
                    let manager = QueryArrayController(callingAET: UserDefaults.defaultAETitle(), distantServer: server.propertyList as NSDictionary)
                    queryManager = manager

                    let filters = self.addFilters(of: run, to: manager, showError: showError)
                    // The next node would be asked in the same character set.
                    if filters.givenUp {
                        refused = true
                        break
                    }
                    var answered = true
                    // The studies this node found, merged into those of the nodes before it.
                    var nodeAnswers: [Any]?

                    if filters.asksForSomething {
                        if let name = filters.patientName {
                            // A PACS compares the name as it is sent: one that
                            // keeps names in capitals without diacritics, or
                            // the family name first with «^» after it, finds
                            // nothing for «jan kowalski». A name that found
                            // nothing is asked again in its other spellings,
                            // then, when the preferences let a name be found in
                            // any word order, with «^» between its words in
                            // each order, and the answers of the forms of one
                            // step are merged (PatientNameQueryForms). A query
                            // that failed or was given up (Escape) ends it.
                            let steps = PatientNameQueryForms.steps(
                                for: name, spellings: filters.nameAlternatives,
                                anyWordOrder: self.preferences[NetworkPreferences.findsPatientNamesInAnyWordOrder])
                            let encoding = NSString.encoding(forDICOMCharacterSet: self.preferences[NetworkPreferences.queryCharacterSet])
                            let found = PatientNameQueryForms.answers(of: steps, stops: { Thread.current.isCancelled }, ask: { (term: String) -> PatientNameQueryForms.Answer<Any> in
                                if term != name {
                                    NSLog("Q&R: nothing found yet for the name, asking for %@",
                                          QueryLog.term(key: QueryWindowField.patientName.key, value: term))
                                }
                                // A form the character set cannot write finds nothing, and
                                // a later one, without diacritics, may still be written.
                                guard (term as NSString).canBeConverted(to: encoding) else {
                                    NSLog("Q&R: a form of the name was not asked: the character set of the queries cannot write it")
                                    return PatientNameQueryForms.Answer([], answered: true)
                                }
                                manager.addFilter(term + "*", forDescription: QueryWindowField.patientName.key)
                                let answer = self.ask(manager, days: filters.days, showError: showError)
                                if !answer.answered {
                                    NSLog("Q&R: the query for the name failed or was given up; the name is not asked again")
                                }
                                answered = answer.answered
                                return PatientNameQueryForms.Answer(answer.studies, answered: answer.answered)
                            }, uid: { (study: Any) -> String? in QueryController.queryUID(study as AnyObject)?.base as? String })
                            NSLog("Q&R: %@ was asked %d quer%@ for the patient name",
                                  server.nodeDescription ?? server.aeTitle ?? "?", Int32(found.queries), found.queries == 1 ? "y" : "ies")
                            nodeAnswers = found.studies
                        } else {
                            let answer = self.ask(manager, days: filters.days, showError: showError)
                            nodeAnswers = answer.studies
                            answered = answer.answered
                        }
                    } else {
                        // if filter is empty and there is no date the query may
                        // be prolonged and fail. Ask first. Don't run if cancelled
                        var doit = false

                        if !self.preferences[NetworkPreferences.allowsBlankQuery] {
                            if Thread.isMainThread {
                                MainActor.assumeIsolated {
                                    _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Query Error", comment: ""),
                                                                    message: NSLocalizedString("No query parameters provided. Blank query is not allowed.", comment: ""),
                                                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                                }
                            }
                        } else if showError && Thread.isMainThread {
                            doit = MainActor.assumeIsolated {
                                let alert = NSAlert()
                                alert.messageText = NSLocalizedString("Query", comment: "")
                                alert.informativeText = NSLocalizedString("No query parameters provided. The query may take a long time.", comment: "")
                                alert.addButton(withTitle: NSLocalizedString("Continue", comment: ""))
                                alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
                                return alert.runModal() == .alertFirstButtonReturn
                            }
                        } else {
                            doit = true
                        }

                        if doit {
                            answered = self.performQuery(NSNumber(value: showError)) && QueryController.answered(manager)
                        } else {
                            NSLog("The PACS query was not allowed.")
                            refused = true
                            break
                        }
                    }

                    if Thread.isMainThread {
                        workers.resetRealtimeUpdate()
                        // If there are multiple sources
                        self.realtimeCFindResults(Notification(name: Notification.Name("realtimeCFindResults"), object: manager.rootNode()))
                    }

                    let answers = nodeAnswers ?? (manager.queries() as? [Any]) ?? []
                    if workers.isFirstNode {
                        workers.isFirstNode = false
                        tempResultArray.removeAllObjects()
                        tempResultArray.addObjects(from: answers)
                    } else {
                        QueryController.mergeAnswers(answers, into: tempResultArray)
                    }
                    replies.append(.init(node: node.reference, studies: answers.map { $0 as AnyObject },
                                         answered: answered && !Thread.current.isCancelled, cutAt: manager.cutAt))
                }

                if tempResultArray.count > 0 {
                    tempResultArray.sort(using: self.sortArray())
                }

                workers.isFirstNode = true
            }
        } catch {
            QueryController.log(error, "-[QueryController queryAnswers:run:showing:]")
        }

        autoQueryLock.unlock()

        for node in nodes.dropFirst(replies.count) {
            replies.append(.init(node: node.reference, studies: [], answered: refused))
        }
        let found = QueryAnswers(items: tempResultArray.map { $0 }, replies: replies)

        if showing {
            showResults(found, to: run.filters)
        }

        if nodes.isEmpty && Thread.isMainThread && showError {
            MainActor.assumeIsolated {
                _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Query", comment: ""),
                                                message: NSLocalizedString("Please select a DICOM node (check box).", comment: ""),
                                                defaultButton: NSLocalizedString("Continue", comment: ""), alternateButton: nil, otherButton: nil)
            }
        }

        // After the complete list: a list made while the C-FIND ran may still
        // be on its way through the main queue, and must not replace it.
        workers.endRealtimeAnswers()

        return found
    }

    /// What the node of `manager` answers to its filters, asked once for each
    /// of `days` when the date choice needs several queries, and whether it
    /// answered all of them. While they run, the answers of a day join those
    /// of the days before it in the window.
    private nonisolated func ask(_ manager: QueryArrayController, days: [QueryDateFilter.DayQuery],
                                 showError: Bool) -> (studies: [Any], answered: Bool) {
        guard !days.isEmpty else {
            performQuery(NSNumber(value: showError))
            return ((manager.queries() as? [Any]) ?? [], QueryController.answered(manager))
        }
        var first = true
        return QueryController.answers(of: manager, days: days, ask: {
            if !first && Thread.isMainThread {
                workers.resetRealtimeUpdate()
                self.realtimeCFindResults(Notification(name: Notification.Name("realtimeCFindResults"), object: manager.rootNode()))
                workers.isFirstNode = false
            }
            first = false
            return self.performQuery(NSNumber(value: showError))
        })
    }

    /// Gives `manager` the filters of `run`, as each node receives them
    /// (QueryWindowFilters builds them): whether the query asks for something,
    /// the queries by day that a period from an earlier day needs, the
    /// patient's name as typed when it is sent, and the other spellings of it
    /// to try when that one finds nothing. A value the character set cannot
    /// write is reported on the main thread, with the offer to switch to UTF-8;
    /// `givenUp` when the user declines it.
    nonisolated func addFilters(of run: QueryWindowRun, to manager: QueryArrayController, showError: Bool)
        -> (asksForSomething: Bool, days: [QueryDateFilter.DayQuery], patientName: String?, nameAlternatives: [String], givenUp: Bool) {
        let preferences = self.preferences
        let query = run.filters.query(settings: QueryWindowQuerySettings(defaults: preferences), customFieldKeyword: run.customFieldKeyword,
                                      now: Date(), timeZone: NSTimeZone.default)
        if query.field == .customField {
            NSLog("DICOM Q&R with custom field: %@", QueryLog.term(key: run.customFieldKeyword, value: query.typedValue))
        }
        if query.unknownDateChoice {
            NSLog("******* unknown setDateQuery tag: %d", run.filters.dateChoice)
        }

        for filter in query.filters {
            manager.addFilter(filter.value, forDescription: filter.key)
        }

        if let field = query.field, field.checksEncoding, showError, Thread.isMainThread, let typed = query.typedValue as NSString?,
           typed.cString(using: NSString.encoding(forDICOMCharacterSet: preferences[NetworkPreferences.queryCharacterSet])) == nil {
            let switchToUTF8 = MainActor.assumeIsolated {
                HorosAlertPanel.runCritical(title: NSLocalizedString("Query Encoding", comment: ""),
                                            message: NSLocalizedString("The query cannot be encoded in current character set. Should I switch to UTF-8 (ISO_IR 192) encoding?", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""),
                                            alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil) == HorosAlertDefaultResponse
            }
            guard switchToUTF8 else { return (query.asksForSomething, query.days, nil, [], true) }
            preferences.set("ISO_IR 192", for: NetworkPreferences.queryCharacterSet)
            manager.addFilter(preferences[NetworkPreferences.queryCharacterSet], forDescription: "SpecificCharacterSet")
        }

        guard let name = query.patientName else { return (query.asksForSomething, query.days, nil, [], false) }
        let alternatives = PatientNameMatching.alternativeRemoteTerms(
            for: name, encoding: NSString.encoding(forDICOMCharacterSet: preferences[NetworkPreferences.queryCharacterSet]))
        return (query.asksForSomething, query.days, name, alternatives, false)
    }

    /// The answers of one more node, merged into those of the nodes before it.
    nonisolated static func mergeAnswers(_ answers: [Any], into results: NSMutableArray) {
        var merged = results.map { $0 as AnyObject }
        QueryResultMerge.merge(answers.map { $0 as AnyObject }, into: &merged, indexingAdditions: false,
                               uid: queryUID, images: queryImageCount)
        results.setArray(merged)
    }

    /// The same, for the answers shown while a C-FIND runs.
    nonisolated static func mergeAnswers(_ answers: [AnyObject], into results: inout [AnyObject]) {
        QueryResultMerge.merge(answers, into: &results, indexingAdditions: false, uid: queryUID, images: queryImageCount)
    }

    /// Shows `answers`, those of a whole query with `filters`, in the window,
    /// from any thread. The query the user asks for, on the main thread, starts
    /// a list with only what it found and its first study selected, for the
    /// keys that act on it; a refresh keeps the studies of a node that did not
    /// answer, and selects nothing by itself.
    nonisolated func showResults(_ answers: QueryAnswers, to filters: QueryWindowFilters) {
        let controller = self
        let asked = Thread.isMainThread
        onMainActor {
            let studies = controller.studiesToList(of: answers, to: filters, for: controller.windowRefreshID, startingOver: asked)
            controller.showCompletedResults(studies, selectingFirst: asked)
        }
    }

    /// Runs the query prepared in the query manager, on any thread; a query of
    /// the window cancels the ones still running.
    /// Answers whether the query ran, as later headers of the plugin SDK declare it: not while another one runs.
    @objc(performQuery:)
    @discardableResult
    public nonisolated func performQuery(_ showErrors: NSNumber!) -> Bool {
        let controller = self
        onMainActor { controller.checkAndViewTry = -1 }

        var showErrors = showErrors?.boolValue ?? false
        if !Thread.isMainThread {
            showErrors = false
        }

        var performQuery = false
        autoreleasepool {
            objc_sync_enter(self)
            workers.cancelQueryThreads()

            if workers.beginCFind(on: Thread.current) {
                startProgress()

                performQuery = true
            }
            objc_sync_exit(self)

            if performQuery {
                workers.queryManager?.performQuery(showErrors)

                objc_sync_enter(self)
                stopProgress()

                workers.endCFind(on: Thread.current)
                objc_sync_exit(self)
            }
        }
        return performQuery
    }

    nonisolated func startProgress() {
        let controller = self
        onMainActor { controller.progressIndicator?.startAnimation(nil) }
    }

    nonisolated func stopProgress() {
        let controller = self
        onMainActor { controller.progressIndicator?.stopAnimation(nil) }
    }

    /// The answers of a node while its C-FIND runs: shown once a second.
    @objc(realtimeCFindResults:)
    nonisolated func realtimeCFindResults(_ notification: Notification) {
        guard let root = notification.object as AnyObject?, root === (workers.queryManager?.rootNode() as AnyObject?) else { return }

        let visible = Thread.isMainThread ? MainActor.assumeIsolated { self.window?.isVisible ?? false } : windowState.visible
        let now = Date.timeIntervalSinceReferenceDate
        guard visible && workers.realtimeAnswersAreDue(now: now) else { return }

        let curResult = ((root as? DCMTKQueryNode)?.children() ?? []).map { $0 as AnyObject }
        if let shown = workers.realtimeAnswers(adding: curResult, now: now, merge: QueryController.mergeAnswers) {
            showPartialResults(shown.answers, turn: shown.turn)
        }
    }

    /// Shows `results`, what a C-FIND under way has answered so far, from any
    /// thread, unless the window has moved on: the C-FIND reports on its own
    /// thread and the list crosses the main queue, while the thread that
    /// asked shows the complete list itself as soon as the C-FIND ends. A
    /// partial list that arrives after that, or after a later one, is dropped.
    nonisolated func showPartialResults(_ results: [AnyObject], turn: LiveQueryAnswers<AnyObject>.Turn) {
        let controller = self
        let handed = QueryAnswers(items: results)
        onMainActor {
            guard controller.workers.takeRealtimeTurn(turn) else { return }
            controller.refreshList(handed.items)
        }
    }

    private func showCompletedResults(_ studies: [Any], selectingFirst: Bool) {
        if outlineView?.isWaitingForChildren == true {
            outlineView.holdUntilChildrenArrive { [weak self] in self?.showCompletedResults(studies, selectingFirst: selectingFirst) }
            return
        }
        refreshList(studies)
        if selectingFirst, let outlineView, outlineView.numberOfRows > 0, outlineView.selectedRowIndexes.isEmpty {
            outlineView.selectRowIndexes([0], byExtendingSelection: false)
        }
        guard !autoQueryValue, let window, !studies.isEmpty else { return }
        let modalities = StudyResultModalities(studies.map { ($0 as? DCMTKStudyQueryNode)?.modalityValue })
        guard !modalities.choices.isEmpty else { return }

        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        let label = NSLocalizedString("Modality", comment: "")
        popup.addItem(withTitle: label + " · " + NSLocalizedString("All", comment: ""))
        popup.addItems(withTitles: modalities.choices)
        popup.setAccessibilityLabel(label)
        popup.target = self
        popup.action = #selector(filterReturnedStudies(_:))
        popup.controlSize = .small
        popup.sizeToFit()
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        accessory.view = popup
        window.addTitlebarAccessoryViewController(accessory)
        resultFilter = (accessory, studies, modalities)
    }

    @objc private func filterReturnedStudies(_ sender: NSPopUpButton) {
        guard let filter = resultFilter, filter.accessory.view === sender else { return }
        if outlineView.isWaitingForChildren {
            outlineView.holdUntilChildrenArrive { [weak self] in self?.filterReturnedStudies(sender) }
            return
        }
        let choice = sender.indexOfSelectedItem > 0 ? sender.titleOfSelectedItem : nil
        let indices = filter.modalities.indices(for: choice)
        replaceDisplayedStudies(indices.map { filter.studies[$0] })
    }

    /// Shows `l`, sorted as the outline is; main thread.
    @objc(refreshList:)
    public func refreshList(_ l: [Any]!) {
        if outlineView?.isWaitingForChildren == true {
            outlineView.holdUntilChildrenArrive { [weak self] in self?.refreshList(l) }
            return
        }
        resultFilter?.accessory.removeFromParent()
        resultFilter = nil
        replaceDisplayedStudies(l ?? [])
    }

    /// Replaces the rows, whose nodes are new objects for the same studies. The
    /// outline keeps the row numbers: the studies selected, and the one the
    /// context menu is open on, are found again by their UIDs, and one that
    /// left the list leaves nothing selected in its place.
    private func replaceDisplayedStudies(_ list: [Any]) {
        let selected = outlineView?.selectedRowIndexes.map { QueryController.resultRow(ofItem: outlineView.item(atRow: $0)) } ?? []
        let hasContext = outlineView?.contextItem != nil
        let clicked = QueryController.resultRow(ofItem: outlineView?.contextItem)

        resultArray.removeAllObjects()
        if !list.isEmpty {
            resultArray.addObjects(from: list)
            resultArray.sort(using: sortArray())
        }
        outlineView?.reloadData()
        if let outlineView, !selected.isEmpty || hasContext {
            let rows = (0..<outlineView.numberOfRows).map { QueryController.resultRow(ofItem: outlineView.item(atRow: $0)) }
            outlineView.selectRowIndexes(QueryResultSelection.rows(of: selected, in: rows), byExtendingSelection: false)
            if hasContext {
                outlineView.replaceContextItem(with: QueryResultSelection.rows(of: [clicked], in: rows).first.flatMap { outlineView.item(atRow: $0) })
            }
        }

        updateStudyCountLabel()
        scheduleLocalSnapshot()
    }

    /// Which study or series `item`, a row of the results, is; nil without a UID.
    static func resultRow(ofItem item: Any?) -> QueryResultSelection.Row? {
        guard let node = item as? DCMTKQueryNode, let study = node.inventoryStudyUID, !study.isEmpty else { return nil }
        guard node is DCMTKSeriesQueryNode else { return QueryResultSelection.Row(studyInstanceUID: study) }
        let series = node.inventorySeriesUID
        return series.isEmpty ? nil : QueryResultSelection.Row(studyInstanceUID: study, seriesInstanceUID: series)
    }

    // MARK: Asking for a patient

    /// The studies of the patient `ID` on the nodes of the window; the user's
    /// filters come back afterwards.
    @discardableResult @objc(queryPatientID:)
    public func queryPatientID(_ ID: String!) -> [Any]! {
        let savedSettings = savePresetInDictionary(withDICOMNodes: false)

        emptyPreset(self)

        PatientModeMatrix.selectTabViewItem(at: QueryWindowField.patientID.rawValue) // PatientID search
        searchFieldID.stringValue = ID ?? ""

        query(self)

        let result = resultArray.copy() as? [Any]

        applyPresetDictionary(savedSettings)

        return result
    }

    /// The same, by patient name: the user's filters come back afterwards.
    @discardableResult @objc(queryPatientName:)
    public func queryPatientName(_ name: String!) -> [Any]! {
        let savedSettings = savePresetInDictionary(withDICOMNodes: false)

        emptyPreset(self)

        PatientModeMatrix.selectTabViewItem(at: QueryWindowField.patientName.rawValue) // Patient name search
        searchFieldName.stringValue = name ?? ""

        query(self)

        let result = resultArray.copy() as? [Any]

        applyPresetDictionary(savedSettings)

        return result
    }

    /// All the studies of one patient: of the study clicked in the context
    /// menu, else of the selected one.
    @objc(querySelectedStudy:)
    func querySelectedStudy(_ sender: Any?) {
        let item = outlineView.item(atRow: outlineView.rowForSingleStudyCommand(from: sender))

        if let item = item as AnyObject?, type(of: item) == DCMTKStudyQueryNode.self {
            queryButtonPressed = true
            _ = queryPatientID(item.value(forKey: "patientID") as? String)
        } else {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("No Study Selected", comment: ""),
                                            message: NSLocalizedString("Select a study to query all studies of this patient.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    /// The studies of the patient `patientID` on the activated nodes (or the
    /// one selected), without the window; any thread. Off the main thread the
    /// nodes are those of the last copy of the window.
    nonisolated func queryPatientIDwithoutGUI(_ patientID: String!) -> [Any]! {
        let state = Thread.isMainThread ? MainActor.assumeIsolated { self.currentWindowState() } : windowState
        return QueryController.queryPatientID(patientID, servers: state.sourcesForPatientQuery().compactMap(\.server))
    }

    /// The studies of the patient `patientID` on `servers`, on the calling thread.
    nonisolated static func queryPatientID(_ patientID: String?, servers: [DICOMNode]) -> [Any] {
        let filterValue = (patientID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [Any] = []

        if (filterValue as NSString).length > 0 {
            for server in servers {
                let qm = QueryArrayController(callingAET: UserDefaults.defaultAETitle(), distantServer: server.propertyList as NSDictionary)

                qm.addFilter(filterValue, forDescription: QueryWindowField.patientID.key)

                qm.performQuery(false)

                result.append(contentsOf: qm.queries() as? [Any] ?? [])
            }
        }

        return result
    }

    @objc(clearQuery:)
    public func clearQuery(_ sender: Any?) {
        queryManager = nil
        progressIndicator.stopAnimation(nil)
        searchFieldName.stringValue = ""
        searchFieldRefPhysician.stringValue = ""
        searchInstitutionName.stringValue = ""
        searchFieldID.stringValue = ""
        searchFieldAN.stringValue = ""
        searchFieldStudyDescription.stringValue = ""
        searchFieldComments.stringValue = ""
        outlineView.reloadData()
    }

    @IBAction @objc(pressButtons:)
    public func pressButtons(_ sender: Any?) {
        switch (sender as? NSSegmentedControl)?.selectedSegment ?? -1 {
        case 0: // Query
            query(sender)
        case 2: // Retrieve
            retrieve(sender)
        case 3: // Verify
            verify(sender)
        case 1: // Query Selected Patient
            querySelectedStudy(self)
        default:
            break
        }
    }

    /// Verifies every node of the window and shows each answer in its row.
    /// The nodes are asked from this process, one after the other, on a
    /// thread of their own: a row reads "verifying" from the click until its
    /// own answer, and one that failed says why, as in Locations. Nothing is
    /// shown as answered that did not answer.
    @IBAction @objc(verify:)
    public func verify(_ sender: Any?) {
        let rows = sourcesArray.map { $0 as AnyObject }
        // One verification at a time: a row still waiting belongs to the one that runs.
        guard let table = sourcesVerifications, !rows.isEmpty, !table.isVerifying else { return }

        for row in rows { table.showVerification(.verifying, ofRow: row) }
        progressIndicator?.startAnimation(nil)

        // The rows belong to the main thread, which gets each result; the
        // thread reads only the settings of each node, as they are now.
        let asked = UncheckedSendableBox(rows.map { (row: $0, server: ($0 as? NSDictionary)?.object(forKey: "server") as? [AnyHashable: Any]) })
        let controller = self
        ActivityThread.startUnlisted(name: "DICOM verification") { _ in
            for node in asked.value {
                let outcome = autoreleasepool { QueryController.verificationOutcome(ofServer: node.server) }
                // The sentence in the user's language, with the condition under it.
                let reason = outcome.failure == nil ? "" : outcome.text { NSLocalizedString($0, comment: "") }
                let state = outcome.state
                let row = UncheckedSendableBox(node.row)
                onMainActor { controller.sourcesVerifications?.showVerification(state, reason: reason, ofRow: row.value) }
            }
            onMainActor { controller.progressIndicator?.stopAnimation(nil) }
        }
    }

    /// The controller of the sources table, the one its nib binds the rows
    /// to and makes the table's delegate: it keeps what each row shows of
    /// the verification of its node, beside the rows, which are stored with
    /// the window.
    private var sourcesVerifications: DNDArrayController? {
        let controller: Any? = sourcesTable?.infoForBinding(.content)?[.observedObject] ?? sourcesTable?.delegate
        return controller as? DNDArrayController
    }

    // MARK: The nodes of the window

    /// Activates only the node double-clicked.
    @IBAction @objc(selectUniqueSource:)
    public func selectUniqueSource(_ sender: Any?) {
        willChangeValue(forKey: "sourcesArray")

        let selectedRow = (sender as? NSTableView)?.selectedRow ?? -1
        for i in 0..<sourcesArray.count {
            let source = NSMutableDictionary(dictionary: sourcesArray[i] as? NSDictionary ?? [:])
            source.setObject(NSNumber(value: selectedRow == i), forKey: "activated" as NSString)
            sourcesArray.replaceObject(at: i, with: source)
        }

        didChangeValue(forKey: "sourcesArray")
    }

    /// The node of `servers` that the saved source `savedServer` names
    /// (QueryNodeReference): a DICOMweb node by its identifier, whatever its
    /// name, address and paths became in Locations; a DIMSE node by its AE
    /// title, address and port, or by its name when those changed.
    @objc(findCorrespondingServer:inServers:)
    func findCorrespondingServer(_ savedServer: NSDictionary!, inServers servers: [Any]!) -> NSDictionary! {
        guard let savedServer else { return nil }
        let servers = (servers ?? []).compactMap { $0 as? NSDictionary }
        let row = QueryNodeReference.rows(of: [QueryController.source(ofRow: savedServer).reference],
                                          among: servers.map { QueryController.reference(ofServer: $0) })[0]
        return row.map { servers[$0] }
    }

    /// A node of Locations as its source, a preset and an instance name it.
    static func reference(ofServer server: NSDictionary) -> QueryNodeReference {
        QueryNodeReference(address: DicomNodeConfiguration.address(forServer: server as? [String: Any] ?? [:]),
                           aeTitle: server.object(forKey: "AETitle") as? String,
                           identifier: server.object(forKey: DICOMwebSources.nodeKey) as? String,
                           name: server.object(forKey: "Description") as? String)
    }

    // The local address only labels the first destination. Name resolution
    // can take tens of seconds when offline and must not delay a retrieve.
    private static let destinationAddress = Task.detached(priority: .utility) {
        String(utf8String: GetPrivateIP()) ?? ""
    }

    /// The nodes of the window from Locations, keeping the activation saved
    /// for each, and the destinations of the retrieve menu. The instances of
    /// the automatic query follow a node that changed.
    @objc(refreshSources)
    public func refreshSources() {
        preferences.set(sourcesArray, forKey: queryArrayPrefs)

        var serversArray: [Any] = DICOMNodeService.dicomNodes(sendOnly: false, queryRetrieveOnly: false).map(\.propertyList)
        let savedArray = preferences.array(forKey: queryArrayPrefs) ?? []

        // DICOMweb nodes with Q&R on are sources too, after the DIMSE nodes;
        // they need no listener. The retrieve destinations below stay DIMSE.
        serversArray.append(contentsOf: DICOMwebSources.queryRetrieveServers() as [Any])

        willChangeValue(forKey: "sourcesArray")

        sourcesArray.removeAllObjects()

        func queryRetrieve(_ server: NSDictionary) -> Bool {
            let qr = server.value(forKey: "QR")
            return qr == nil || QueryController.bool(qr)
        }
        func source(_ server: NSDictionary, activated: Any?) -> NSMutableDictionary {
            let source = NSMutableDictionary()
            // dictionaryWithObjectsAndKeys: stopped at the first nil.
            guard let activated else { return source }
            source["activated"] = activated
            guard let name = server.value(forKey: "Description") else { return source }
            source["name"] = name
            guard let title = server.value(forKey: "AETitle") else { return source }
            source["AETitle"] = title
            source["AddressAndPort"] = DicomNodeConfiguration.address(forServer: server as? [String: Any] ?? [:])
            source["server"] = server
            return source
        }

        // Each once. All the saved ones are looked for together, so that two
        // nodes alike in what is compared do not become the same one.
        let servers = NSOrderedSet(array: serversArray).array.compactMap { $0 as? NSDictionary }
        let savedSources = savedArray.compactMap { $0 as? NSDictionary }
        let change = QueryNodeChange(former: savedSources.map { QueryController.source(ofRow: $0).reference },
                                     among: servers.map { QueryController.reference(ofServer: $0) })

        for (saved, row) in zip(savedSources, change.rows) {
            guard let row, queryRetrieve(servers[row]) else { continue }
            sourcesArray.add(source(servers[row], activated: saved.value(forKey: "activated")))
        }

        for (row, server) in servers.enumerated() where !change.rows.contains(row) && queryRetrieve(server) {
            sourcesArray.add(source(server, activated: NSNumber(value: false)))
        }

        sourcesTable?.reloadData()

        didChangeValue(forKey: "sourcesArray")

        if autoQueryValue {
            followNodes(change)
            checkNodesOfShownInstance()
        }

        // *********** Update Send To popup menu

        guard let sendToPopup else { return }

        let previousItem = sendToPopup.selectedItem?.title
        let previousNode = sendToPopup.selectedItem?.representedObject as? DICOMNode

        sendToPopup.removeAllItems()

        let ae = UserDefaults.defaultAETitle() ?? ""
        let port = Int32(UserDefaults.defaultAEPort())
        func localTitle(_ address: String) -> String {
            String(format: NSLocalizedString("This Computer - %@/%@:%d", comment: ""), ae, address, port)
        }
        sendToPopup.addItem(withTitle: localTitle("…"))
        Task { @MainActor [weak item = sendToPopup.lastItem] in
            let address = await Self.destinationAddress.value
            item?.title = localTitle(address)
        }

        sendToPopup.menu?.addItem(NSMenuItem.separator())

        // The C-MOVE destinations: the retrieve sends to the node chosen here.
        func text(_ value: PropertyListValue?) -> String { value?.text ?? "(null)" }
        for node in DICOMNodeService.dicomNodes(sendOnly: false, queryRetrieveOnly: false) {
            var title = String(format: "%@ - %@/%@:%@", text(node[DICOMNode.Key.description]), text(node[DICOMNode.Key.aeTitle]),
                               text(node[DICOMNode.Key.address]), text(node[DICOMNode.Key.port]))

            while sendToPopup.indexOfItem(withTitle: title) != -1 {
                title += " "
            }

            sendToPopup.addItem(withTitle: title)
            sendToPopup.lastItem?.representedObject = node

            if title == previousItem {
                sendToPopup.selectItem(withTitle: title)
            }
        }
        // Renamed, the destination stays chosen. Gone from the list, too, for
        // the retrieve to say so: what was meant for it is not to come here.
        if let previousNode, let previousItem, sendToPopup.indexOfSelectedItem == 0 {
            if let same = sendToPopup.itemArray.first(where: { ($0.representedObject as? DICOMNode).map { Self.isSameNode($0, previousNode) } ?? false }) {
                sendToPopup.select(same)
            } else {
                sendToPopup.addItem(withTitle: previousItem)
                sendToPopup.lastItem?.representedObject = previousNode
                sendToPopup.select(sendToPopup.lastItem)
            }
        }
        captureWindowState()
    }

    /// The node list changed in Locations: posted on any thread.
    @objc(servicesDidChange:)
    nonisolated func servicesDidChange(_ notification: Notification) {
        let controller = self
        onMainActor { controller.refreshSources() }
    }

    /// %@ of a value.
    nonisolated static func text(_ value: Any?) -> String {
        guard let value else { return "(null)" }
        return (value as? NSObject)?.description ?? String(describing: value)
    }

    /// The attributes of the DICOM dictionary that no private creator owns, in
    /// tag order, for the custom field's menu.
    nonisolated static func publicDICOMFields() -> [CIADICOMField] {
        var fields: [CIADICOMField] = []
        do {
            try IsiXDCMTKDictionary.enumeratePublicAttributes { tag, keyword in
                fields.append(CIADICOMField(group: Int32(tag >> 16), element: Int32(tag & 0xffff), name: keyword))
            }
        } catch {
            NSLog("The DICOM dictionary could not be read: %@", LogText.error(error))
        }
        return fields
    }
}
