/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit
import IsiXImaging
import IsiXPreferences

// MARK: - Navigation

/// Finding a study, a series or an image in the study list, and going from a
/// viewer to the next or previous series or patient: the browser's
/// -findAndSelectFile:image:shouldExpand:, -displayStudy:object:command:,
/// -loadNextPatient::::keyImagesOnly:, -loadNextSeries::::keyImagesOnly: and
/// -loadSeries:::keyImagesOnly: hand their work here.
extension ViewerOpener {

    /// Whether a viewer shows one of `children`, the series of the study asked
    /// for: the same rows, or those of the same series of the same study and
    /// patient (`PatientSeriesKey`).
    func hasDisplayedSeries(from children: [Any]) -> Bool {
        func identity(_ series: DicomSeries) -> PatientSeriesKey {
            PatientSeriesKey(seriesUID: series.seriesInstanceUID, studyUID: series.study?.studyInstanceUID, patientUID: series.study?.patientUID)
        }
        let asked = children.compactMap { $0 as? DicomSeries }
        return (ViewerController.getDisplayedSeries() ?? []).contains { shown in
            guard let shown = shown as? DicomSeries else { return false }
            return asked.contains { $0.objectID == shown.objectID || identity($0).isSameSeries(as: identity(shown)) }
        }
    }

    /// The image of the database whose study, series and SOP instance UIDs
    /// are those of the file at `path`, or of the first readable file of the
    /// folder at `path`.
    private func image(atPath path: String) -> DicomImage? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        var curFile: DicomFile? = nil

        if let exception = HorosObjCException.caught({
            if isDirectory.boolValue {
                let enumerator = FileManager.default.enumerator(atPath: path)
                while curFile == nil, let pathname = enumerator?.nextObject() as? String {
                    let itemPath = (path as NSString).appendingPathComponent(pathname)
                    if (enumerator?.fileAttributes?[FileAttributeKey.type] as? FileAttributeType) == .typeRegular,
                       !(itemPath as NSString).lastPathComponent.hasPrefix(".") {
                        curFile = DicomFile(itemPath)
                    }
                }
            } else {
                curFile = DicomFile(path)
            }
        }) {
            BrowserObjC.log(exception, stack: true, "-[BrowserController findAndSelectFile:image:shouldExpand:extendingSelection:]")
            curFile = nil
        }
        guard let curFile else { return nil }

        // The file's UIDs, compared as -indexOfObject: compares them.
        func matches(_ value: Any?, _ key: String) -> Bool {
            (curFile.element(forKey: key) as? NSObject)?.isEqual(value) ?? false
        }
        let context = database?.managedObjectContext
        var found: DicomImage? = nil
        N2ManagedObjectContextPerformAndWait(context) {
            if let exception = HorosObjCException.caught({
                let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
                request.predicate = NSPredicate(value: true)
                let studies = ((try? context?.fetch(request)) ?? []).compactMap { $0 as? DicomStudy }
                guard let study = studies.first(where: { matches($0.studyInstanceUID, "studyID") }) else { return }
                // The file's series, or the one it was filed in under the key a
                // multi-frame file had of its own: both can be in the study.
                let series = ((study.series as NSSet?)?.allObjects ?? []).compactMap({ $0 as? DicomSeries })
                    .filter { matches($0.seriesInstanceUID, "seriesID") || matches($0.seriesInstanceUID, "formerSeriesID") }
                found = series.lazy.flatMap { (($0.images as NSSet?)?.allObjects ?? []).compactMap { $0 as? DicomImage } }
                    .first { matches($0.value(forKey: "sopInstanceUID"), "SOPUID") }
            }) {
                BrowserObjC.log(exception, stack: true, "-[BrowserController findAndSelectFile:image:shouldExpand:extendingSelection:]")
            }
        }
        return found
    }

    /// Whether the selection of the list needs no change to be the row of
    /// `item`: that row and no other, or, extending the selection, the last
    /// row selected. `selectedRow` alone does not tell the others, which
    /// would stay selected.
    private func isSelected(_ item: Any?, in outline: NSOutlineView, extending: Bool) -> Bool {
        outline.row(forItem: item) == outline.selectedRow && (extending || outline.numberOfSelectedRows <= 1)
    }

    /// Selects the study of the image (or of the file at `path`) in the study
    /// list, and its series: expanded in the list, or as the selected
    /// thumbnail. Whether the study is in the list.
    func findAndSelectFile(_ path: String?, image: DicomImage?, expand: Bool, extendingSelection: Bool) -> Bool {
        var curImage = image
        if curImage == nil, let path { curImage = self.image(atPath: path) }
        let databaseOutline = browser.horos_databaseOutline
        let oMatrix = browser.horos_oMatrix
        let series = curImage?.series
        let study = series?.study

        guard let study, (browser.horos_outlineViewArray ?? []).contains(where: { ($0 as AnyObject) === study }) else { return false }

        if expand {
            databaseOutline?.expandItem(study)

            if let databaseOutline, !isSelected(series, in: databaseOutline, extending: extendingSelection) {
                OutlineSelectionRestore.select(series, in: databaseOutline, extending: extendingSelection)
                databaseOutline.scrollRowToVisible(databaseOutline.selectedRow)
            }
            return false
        }

        if let databaseOutline, !isSelected(study, in: databaseOutline, extending: extendingSelection) {
            OutlineSelectionRestore.select(study, in: databaseOutline, extending: extendingSelection)
            databaseOutline.scrollRowToVisible(databaseOutline.selectedRow)
        }

        let seriesID = series?.objectID
        if (oMatrix?.selectedCell()?.representedObject as AnyObject?) === seriesID {
            return true
        }

        for cell in oMatrix?.cells ?? [] where (cell.representedObject as AnyObject?) === seriesID {
            oMatrix?.selectCell(cell)
            browser.matrixPressed(oMatrix)
            return true
        }

        let seriesArray = browser.childrenArray(study) ?? []

        browser.outlineViewSelectionDidChange(nil)

        browser.matrixDisplayIcons(browser)

        if let seriesPosition = seriesArray.firstIndex(where: { ($0 as AnyObject) === series }) {
            if (oMatrix?.selectedCell()?.tag ?? 0) != seriesPosition {
                // Select the right thumbnail matrix
                var rows = 0, cols = 0
                oMatrix?.getNumberOfRows(&rows, columns: &cols)
                if cols < 1 { cols = 1 }
                oMatrix?.selectCell(atRow: seriesPosition / cols, column: seriesPosition % cols)
                browser.matrixPressed(oMatrix)
            }
            return true
        }
        return false
    }

    /// Brings to the front the viewers showing the study, the series or the
    /// image, and opens it when none does (with "Open"). Whether the study
    /// could be selected in the study list.
    func display(_ study: DicomStudy?, object element: NSManagedObject?, command execute: String?) -> Bool {
        guard browser.selectThisStudy(study) else { return false }
        guard execute == "Open" else { return true }

        let viewersList = processGraph.viewerRegistry.displayedViewers
        /// The viewers showing the image, brought to the front at it.
        func showImage(_ image: NSManagedObject) -> Bool {
            var found = false
            for viewer in processGraph.viewerRegistry.displayedViewers {
                for case let shown as NSManagedObject in (viewer.fileList() as? [Any]) ?? [] where shown === image {
                    viewer.window?.makeKeyAndOrderFront(browser)
                    found = true
                    viewer.setImage(shown)
                }
            }
            return found
        }
        var found = false

        if let element = element as? DicomStudy {
            // Is a viewer containing this study opened? -> select it. The
            // study was asked for: it is the one its window goes by from now on.
            for viewer in viewersList where (viewer.fileList()?.firstObject as? DicomImage)?.series?.study === element {
                viewer.window?.makeKeyAndOrderFront(browser)
                ViewerWindowBorder.reopened(viewer)
                found = true
            }
        } else if let element = element as? DicomSeries {
            // Is a viewer containing this series opened? -> select it
            for viewer in viewersList where (viewer.fileList()?.firstObject as? DicomImage)?.series === element {
                viewer.window?.makeKeyAndOrderFront(browser)
                ViewerWindowBorder.reopened(viewer)
                found = true
            }
        } else if let element = element as? DicomImage {
            found = showImage(element)
        }

        if !found {
            if let element = element as? DicomSeries {
                _ = findAndSelectFile(nil, image: (element.images as NSSet?)?.anyObject() as? DicomImage, expand: false, extendingSelection: false)
                browser.databaseOpenStudy(element)
            } else if let element = element as? DicomImage {
                _ = findAndSelectFile(nil, image: element, expand: false, extendingSelection: false)
                browser.databaseOpenStudy(element.series)
                _ = showImage(element)
            } else {
                browser.databaseOpenStudy(element)
            }
        }
        return true
    }

    /// The study of an image, a series or a study.
    static func study(of element: NSManagedObject?) -> DicomStudy? {
        if let image = element as? DicomImage { return image.series?.study }
        if let series = element as? DicomSeries { return series.study }
        return element as? DicomStudy
    }

    /// The former XML-RPC lookup: the objects of `table` that match
    /// `request`, selected, opened or deleted, and their attributes as an
    /// XML-RPC array. 0 when found, -1 when not, a negative code for a
    /// missing argument, the fetch error's code otherwise.
    func findObject(_ request: String?, table: String?, execute: String?) -> (code: Int32, elements: String?) {
        guard let request else { return (-32, nil) }
        guard let table else { return (-33, nil) }
        guard let execute else { return (-34, nil) }

        var error: NSError? = nil
        var element: NSManagedObject? = nil
        var objects: [NSManagedObject] = []
        let context = database?.managedObjectContext

        DatabaseIngest.process.requestImport()
        // We cannot import the queue here, because we currently have the lock for context, and IF a separate checkIncoming thread has started, he is currently waiting for the context lock, and we will wait for the checkIncomingLock...

        let dbRequest = NSFetchRequest<NSFetchRequestResult>(entityName: table)
        dbRequest.predicate = NSPredicate(format: request)

        N2ManagedObjectContextPerformAndWait(context) {
            if let exception = HorosObjCException.caught({
                do {
                    objects = (try context?.fetch(dbRequest) ?? []).compactMap { $0 as? NSManagedObject }
                } catch let fetchError {
                    error = fetchError as NSError
                    return
                }
                element = objects.first
                if element != nil, execute != "Delete", (ViewerOpener.study(of: element)?.imageSeries()?.count ?? 0) == 0 {
                    element = nil
                }
            }) {
                BrowserObjC.log(exception, stack: true, "-[BrowserController findObject:table:execute:elements:]")
            }
        }
        if let error {
            return (Int32(truncatingIfNeeded: error.code), nil)
        }

        guard let element else { return (-1, nil) }

        if execute == "Select" || execute == "Open" {
            let study = ViewerOpener.study(of: element)
            if study == nil { NSLog("DB selectObject : Unknown table") }
            if !display(study, object: element, command: execute) {
                return (-1, nil)
            }
        }

        // Generate an answer containing the elements
        var answer = "<value><array><data>"
        let attributes = database?.managedObjectModel?.entitiesByName[table]?.attributesByName.keys.map { $0 } ?? []
        for object in objects {
            answer += "<value><struct>"
            for name in attributes {
                if let exception = HorosObjCException.caught({
                    // The entity's attributes, by name.
                    let objectValue = object.value(forKey: name)
                    if objectValue is NSString || objectValue is NSDate || objectValue is NSNumber {
                        let value = (objectValue as AnyObject).description as String
                        let escaped = CFXMLCreateStringByEscapingEntities(nil, value as CFString, nil) as String?
                        answer += "<member><name>\(name)</name><value>\(escaped ?? "(null)")</value></member>"
                    }
                }) {
                    BrowserObjC.log(exception, stack: true, "-[BrowserController findObject:table:execute:elements:]")
                }
            }
            answer += "</struct></value>"
        }
        answer += "</data></array></value>"

        if execute == "Delete" {
            N2ManagedObjectContextPerformAndWait(context) {
                if let exception = HorosObjCException.caught({
                    for object in objects {
                        if let study = ViewerOpener.study(of: object) {
                            context?.delete(study)
                        } else {
                            NSLog("DB selectObject : Unknown table")
                        }
                    }
                    _ = database?.save(nil)
                }) {
                    BrowserObjC.log(exception, stack: true, "-[BrowserController findObject:table:execute:elements:]")
                }
            }
        }
        return (0, answer)
    }

    /// Opens the next (`direction` 1) or previous (-1) patient of the study
    /// list with images, in place of the 2D viewers, whose workspace is saved
    /// when the preference asks for it. Which row that is, counted from the
    /// patient on screen and not from the active window, is
    /// `PatientNavigation`; without one the viewers stay as they are.
    ///
    /// The viewers of the patient left are closed here, not by the load of the
    /// first series of the next: "onlyDisplayImagesOfSamePatient" is off for
    /// this process while the patient changes (TemporaryPreferenceWork).
    func loadNextPatient(_ curImage: NSManagedObject?, direction: Int, viewer: ViewerController?) {
        let study = (curImage as? DicomImage)?.series?.study
        let rows = (browser.horos_originalOutlineViewArray ?? browser.horos_outlineViewArray ?? []).map { $0 as AnyObject }
        let shown = processGraph.viewerRegistry.displayedViewers.compactMap { ($0.fileList()?.firstObject as? DicomImage)?.series?.study }

        let destination = PatientNavigation.destination(
            in: rows, direction: direction, current: study, shown: shown,
            patientUID: { StudyListItem.patientUID($0) },
            date: { ($0 as? DicomStudy)?.date ?? ($0 as? DCMTKStudyQueryNode)?.date() as Date? },
            opens: { $0 is DCMTKStudyQueryNode || (($0 as? DicomStudy)?.images()?.count ?? 0) != 0 })
        switch destination {
        case .endOfList:
            NSSound.beep()
        case .notListed:
            tellPatientIsNotListed(direction: direction, viewer: viewer)
        case .row(let index):
            guard ViewerUnstoredROIs.allowsLeaving(processGraph.viewerRegistry.displayedViewers) else { return }
            TemporaryPreferenceWork.during(ViewerPreferences.onlyDisplayImagesOfSamePatient, at: false) {
                changePatient(from: study, to: rows[index])
            }
        }
    }

    /// Why the command opened nothing, on the window that shows the viewer's
    /// images, the full screen one included; a beep without it.
    private func tellPatientIsNotListed(direction: Int, viewer: ViewerController?) {
        guard let window = viewer?.imageView()?.window, window.attachedSheet == nil else { return NSSound.beep() }
        let alert = NSAlert()
        alert.messageText = direction < 0 ? NSLocalizedString("Previous Patient", comment: "") : NSLocalizedString("Next Patient", comment: "")
        alert.informativeText = StudyNotOpenedReason.reasonForStudyNotListed(nil)
        alert.beginSheetModal(for: window, completionHandler: nil)
    }

    /// Closes the 2D viewers, which show `study`, and opens the row `next` of
    /// the list.
    private func changePatient(from study: DicomStudy?, to next: AnyObject) {
        arranger.cancelScheduledTiling()

        let viewers = processGraph.viewerRegistry.viewers ?? []
        if !viewers.isEmpty {
            // Before they close, as +[ViewerController closeAllWindows] saves it.
            ViewerWorkspaceArchiver(processGraph: processGraph).save(for: .automatic)

            // If multiple viewer are opened, apply it to the entire list
            for other in viewers { other.window?.orderOut(browser) }
            for other in processGraph.viewerRegistry.viewers ?? [] { other.close() }
        }

        arranger.cancelScheduledTiling()

        if let distant = next as? DCMTKStudyQueryNode {
            browser.retrieveComparativeStudy(distant, select: true, open: true)
        } else if let local = next as? DicomStudy {
            if let databaseOutline = browser.horos_databaseOutline {
                OutlineSelectionRestore.select(local, in: databaseOutline, extending: false)
            }
            browser.databaseOpenStudy(local)
        }

        NotificationCenter.default.post(name: .OsirixDidLoadNewObject, object: study, userInfo: nil)
    }

    /// Shows in each viewer the next (`direction` 1) or previous (-1) series
    /// of the patient, the studies most recent first: in the viewer given, or
    /// in every viewer when "nextSeriesToAllViewers" says so (Shift inverts
    /// it). A viewer past the last series is closed.
    func loadNextSeries(_ curImage: NSManagedObject?, direction: Int, viewer: ViewerController?, firstViewer: Bool, keyImagesOnly: Bool) {
        viewerNavigations += 1
        defer { viewerNavigations -= 1 }
        var curImage = curImage
        var direction = direction
        var viewer = viewer
        let context = database?.managedObjectContext
        var viewersList: [ViewerController] = []
        var applyToAllViewers = preferences[ViewerPreferences.nextSeriesToAllViewers]

        let previousNumberOf2DViewers = processGraph.viewerRegistry.displayedViewers.count

        if NSApplication.shared.currentEvent?.modifierFlags.contains(.shift) ?? false {
            applyToAllViewers = !applyToAllViewers
        }

        if let viewer, viewer.fullScreenON() {
            viewersList.append(viewer)
        } else if applyToAllViewers {
            // If multiple viewer are opened, apply it to the entire list
            for window in NSApp.windows {
                if let controller = window.windowController as? ViewerController, !controller.windowWillClose() {
                    viewersList.append(controller)
                }
            }
            viewer = viewersList.first
            curImage = viewer?.fileList()?.firstObject as? NSManagedObject
        } else if let viewer {
            viewersList.append(viewer)
        }

        // The series of each viewer, NSNull for one closed.
        var viewersArray: [Any] = []
        N2ManagedObjectContextPerformAndWait(context) {
            // FIND ALL STUDIES of this patient
            let currentSeries = (curImage as? DicomImage)?.series
            let study = currentSeries?.study

            let dbRequest = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
            dbRequest.predicate = PatientStudyOrder.Patient(identifier: study?.patientUID, name: study?.name).studiesPredicate

            if let exception = HorosObjCException.caught({
                let studies = ((try? context?.fetch(dbRequest)) ?? []).compactMap { $0 as? DicomStudy }
                guard studies.contains(where: { $0 === study }) else { return }

                var seriesArray: [Any] = []
                for curStudy in studies.sorted(by: { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }) {
                    seriesArray += browser.childrenArray(curStudy) ?? []
                }

                guard var index = seriesArray.firstIndex(where: { ($0 as AnyObject) === currentSeries }) else { return }
                if direction == 0 {	// Called from loadNextPatient
                    if !firstViewer { direction = 1 }
                }

                index += direction * viewersList.count
                if index < 0 && index + viewersList.count == 0 {
                    NSSound.beep()
                    return
                }
                if index < 0 { index = 0 }
                guard index < seriesArray.count else {
                    NSSound.beep()
                    return
                }
                if index + viewersList.count > seriesArray.count {
                    index = max(seriesArray.count - viewersList.count, 0)
                }

                for other in viewersList {
                    if index >= 0 && index < seriesArray.count {
                        // A series without images stops here, as the
                        // former -addObject: of nil did: no viewer changes.
                        guard let children = browser.childrenArray(seriesArray[index]) else {
                            NSLog("loadNextSeries: a series without images")
                            return
                        }
                        viewersArray.append(children)
                    } else {
                        viewersArray.append(NSNull())

                        // Close the viewer
                        other.window?.performClose(browser)
                    }
                    index += 1
                }
            }) {
                BrowserObjC.log(exception, stack: true, "-[BrowserController loadNextSeries::::keyImagesOnly:]")
            }
        }

        if viewersArray.count == viewersList.count {
            for (other, images) in zip(viewersList, viewersArray) where !(images is NSNull) {
                _ = openSeriesImages(images as? [Any] ?? [], movie: false, viewer: other, keyImagesOnly: keyImagesOnly)
            }
        }

        if previousNumberOf2DViewers != processGraph.viewerRegistry.displayedViewers.count {
            arranger.tileNow()
        }
    }

    /// Opens the series in `viewer`, or in a new viewer: a presentation
    /// state's images, the 4D player with Control, a reparse with Shift.
    func loadSeries(_ series: NSManagedObject?, viewer: ViewerController?, keyImagesOnly: Bool) -> ViewerController? {
        viewerNavigations += 1
        defer { viewerNavigations -= 1 }
        let presentationState = openPresentationState(series as? DicomSeries, viewer: viewer, keyImagesOnly: keyImagesOnly)
        if presentationState.handled {
            return presentationState.viewer
        }

        let modifiers = NSApplication.shared.currentEvent?.modifierFlags ?? []
        guard let images = browser.childrenArray(series) else {
            // [NSArray arrayWithObject: nil] raised here.
            NSException(name: .invalidArgumentException, reason: "*** -[__NSPlaceholderArray initWithObjects:count:]: attempt to insert nil object from objects[0]", userInfo: nil).raise()
            return nil
        }
        if modifiers.contains(.shift) {
            browser.horos_openReparsedSeriesFlag = true
            open(lists: [images], movie: false, viewer: viewer)
            browser.horos_openReparsedSeriesFlag = false
            return nil
        }
        return openSeriesImages(images, movie: modifiers.contains(.control), viewer: viewer, keyImagesOnly: keyImagesOnly, tryToFlipData: true)
    }

    // MARK: - One patient at a time

    /// Runs `work`, which opens images, as one command of the database window
    /// (or as part of the one under way), given with the rows `items` selected
    /// when each opens by itself. The viewers of other patients that were on
    /// screen before it close after it, when "onlyDisplayImagesOfSamePatient"
    /// says so.
    func asOneCommand(choosing items: [Any] = [], _ work: () -> Void) {
        let outer = command
        command = outer ?? OpeningCommand(viewers: processGraph.viewerRegistry.displayedViewers, choosing: items)
        // An Objective-C exception would leave the command under way.
        let raised = HorosObjCException.caught {
            work()
            self.closeViewersOfOtherPatients()
        }
        command = outer
        raised?.raise()
    }

    /// The command that opens the study `item`, or its series: the one under
    /// way, the one that asked a node for the study, or a new one. Returns the
    /// one under way, to be put back.
    func beginStudyCommand(_ item: NSManagedObject?) -> OpeningCommand? {
        let outer = command
        if outer == nil, let uid = (item as? DicomStudy)?.studyInstanceUID, studyCommand?.arrived(uid) == true {
            command = studyCommand
        } else {
            command = outer ?? OpeningCommand(viewers: processGraph.viewerRegistry.displayedViewers)
            studyCommand = command
        }
        return outer
    }

    /// Once the command under way has something on screen (what it opened, or
    /// `study`, which was there), closes the viewers of other patients that
    /// were there before it, when only one patient's images are displayed at a
    /// time. An opening that fails or is cancelled shows nothing and closes
    /// nothing; the patients chosen together stay together; and with no
    /// command (a plugin that opens images) no viewer closes.
    func closeViewersOfOtherPatients(than study: DicomStudy? = nil) {
        guard preferences[ViewerPreferences.onlyDisplayImagesOfSamePatient], let command else { return }
        func patient(_ viewer: ViewerController) -> SeriesLoadRules.Patient {
            SeriesLoadRules.Patient((viewer.fileList()?.firstObject as? DicomImage)?.series?.study)
        }
        let shown = processGraph.viewerRegistry.displayedViewers
        let earlier = shown.filter { command.earlier.contains($0) }
        var opened = shown.filter { !command.earlier.contains($0) }.map(patient)
        if let study { opened.append(SeriesLoadRules.Patient(study)) }
        let leaving = SeriesLoadRules.viewersOfOtherPatients(earlier.map(patient), opened: opened, chosen: command.chosen).map { earlier[$0] }
        guard ViewerUnstoredROIs.allowsLeaving(leaving) else { return }
        for viewer in leaving { viewer.window?.close() }
    }

    // MARK: - Several lines together

    /// The selected database lines in the 4D player. More than two show
    /// "Opening...", which only the tiling of the windows closes, and that is
    /// a preference, does nothing beside a viewer in full screen and is not
    /// reached after an error: the command closes it as it ends.
    func openSelectionIn4D() {
        defer { closeWaitWindow() }
        var selectedItems: [Any] = []
        if let outline = browser.horos_databaseOutline {
            for index in outline.selectedRowIndexes {
                if let item = outline.item(atRow: index) { selectedItems.append(item) }
            }
        }
        asOneCommand { open(selectedItems, movie: true, viewer: nil) }
    }

    /// The images of the selection that have ROIs; with Esc down, exported
    /// and closed.
    func openROIImages(sender: Any?) {
        let roisImagesArray = browser.roiImages(sender) ?? []
        if !roisImagesArray.isEmpty {
            BrowserController.horos_dontShowOpenSubSeries = true
            asOneCommand { openViewer([roisImagesArray], movie: false, viewer: nil, keyImagesOnly: false) }
            BrowserController.horos_dontShowOpenSubSeries = false
            tileOrShowViewers()
        } else {
            _ = HorosAlertPanel.runInformational(title: NSLocalizedString("ROIs Images", comment: ""),
                                                 message: NSLocalizedString("No images containing ROIs are found in this selection.", comment: ""),
                                                 defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
        #if !OSIRIX_LIGHT
        exportFirstViewerIfEscapeIsDown("ROIs images")
        #endif
    }

    /// The key images of the selection; with Esc down, exported and closed.
    func openKeyImages(sender: Any?) {
        let selectedItems = selectedImages(sender: sender)
        BrowserController.horos_dontShowOpenSubSeries = true
        asOneCommand { openViewer([selectedItems], movie: false, viewer: nil, keyImagesOnly: true) }
        BrowserController.horos_dontShowOpenSubSeries = false
        tileOrShowViewers()
        #if !OSIRIX_LIGHT
        exportFirstViewerIfEscapeIsDown("Key images")
        #endif
    }

    #if !OSIRIX_LIGHT
    /// With Esc held down, the images just opened are exported and their
    /// viewer closed.
    private func exportFirstViewerIfEscapeIsDown(_ seriesName: String) {
        guard CGEventSource.keyState(.combinedSessionState, key: 53) else { return }
        if let v = ViewerController.getDisplayed2DViewers()?.first as? ViewerController {
            v.exportAllImages(seriesName)
            v.window?.close()
        }
    }
    #endif

    /// Opens the rows `items` of the study list in their order, each selected
    /// and by its hanging protocol. Several open side by side as one command,
    /// none with its saved layout. One that waits, for its comparatives or
    /// for the headers of its series, holds those after it until it has opened
    /// or was given up; another study asked for meanwhile, another row
    /// selected or another database shown leaves the rest closed
    /// (StudyOpeningQueue).
    func openStudies(_ items: [Any]) {
        let database = self.database
        var row: NSManagedObjectID?
        // The studies that open after a wait go by what was asked for them all.
        let asked = ViewerOpeningRequest(of: browser)
        var request: ViewerOpeningRequest?
        let queue = StudyOpeningQueue(items, open: { [weak self] item in
            guard let self, !Self.isGone(item) else { return }
            if let outline = self.browser.horos_databaseOutline { OutlineSelectionRestore.select(item, in: outline, extending: false) }
            row = self.selectedOpeningRowID
            self.openStudy(item as? NSManagedObject, request: request)
        }, waits: { [weak self] in
            self?.isWaitingToOpen ?? false
        }, stands: { [weak self] item in
            // The list selects another row when the study leaves the database.
            self?.database === database && (row == self?.selectedOpeningRowID || Self.isGone(item))
        })
        guard items.count > 1 else { return queue.goOn() }
        asOneCommand(choosing: items) {
            self.studyQueue = (queue, self.command)
            self.endingWait {}
        }
        request = asked
    }

    /// Whether the row was deleted since it was chosen.
    private static func isGone(_ item: Any) -> Bool {
        (item as? NSManagedObject).map { $0.isDeleted || $0.managedObjectContext == nil } ?? false
    }

    /// Runs `work`, which ends the wait of a study that opens, then opens the
    /// studies chosen with it, as part of their command. The automatic load of
    /// the saved layout is off for this process meanwhile, not during the wait:
    /// what else is opened then has its own.
    func endingWait(_ work: () -> Void) {
        guard let (studies, command) = studyQueue else { return work() }
        let outer = self.command
        self.command = command
        // An Objective-C exception ends the queue, as it ended a loop.
        let raised = HorosObjCException.caught {
            self.asOneCommand {
                TemporaryPreferenceWork.during(ViewerPreferences.automaticWorkspaceLoad, at: false) { studies.goOn(after: work) }
            }
        }
        self.command = outer
        if raised != nil || studies.isOver { studyQueue = nil }
        raised?.raise()
    }

    // MARK: - Series of several multi-frame files

    /// The times of a series held in several multi-frame files, a volume
    /// each (SeriesSplitting.fileGroups): the images of each file, in the
    /// order of the series, which sorts its files by their time. Nil for any
    /// other images, read no further than the first unless it is a frame of
    /// a multi-frame file.
    func fileTimePoints(of images: [Any]) -> [[Any]]? {
        guard (images.first as? DicomImage)?.numberOfFrames?.intValue ?? 0 > 1, let rows = images as? [DicomImage] else { return nil }
        let groups = SeriesSplitting.fileGroups(files: rows.map { $0.path() ?? "" }, frames: rows.map { $0.numberOfFrames?.intValue ?? 0 },
                                                sliceLocations: rows.map { $0.sliceLocation?.floatValue ?? 0 }, maximum: Int(MAX4D))
        return groups?.map { group in group.map { images[$0] } }
    }

    /// The lists -openViewerFromImages:… was sent, each a viewer of its own
    /// or a time of the 4D player, as the sender chose them. One list that is
    /// every image of a series held in several multi-frame files, a volume
    /// each, is that series and opens as the database window opens it, its
    /// times in the 4D player: a retrieve that shows its series, a reload
    /// while its files arrive, a plugin handed the series. Some of its
    /// images, its key images and several lists stay what was asked.
    func openChosenImages(_ lists: [[Any]], movie: Bool, viewer: ViewerController?, keyImagesOnly: Bool, tryToFlipData: Bool) -> ViewerController? {
        if lists.count == 1, !movie, !keyImagesOnly, let times = fileTimePoints(of: lists[0]), isWholeSeries(lists[0]) {
            return openViewer(times, movie: true, viewer: viewer, keyImagesOnly: false)
        }
        return openViewer(lists, movie: movie, viewer: viewer, keyImagesOnly: keyImagesOnly, tryToFlipData: tryToFlipData)
    }

    /// Whether the images are every image of one series, each once.
    private func isWholeSeries(_ images: [Any]) -> Bool {
        guard let rows = images as? [DicomImage], let series = rows.first?.series, rows.allSatisfy({ $0.series === series }) else { return false }
        return rows.count == (series.horosImages()?.count ?? 0) && Set(rows.map { ObjectIdentifier($0) }).count == rows.count
    }

    /// The images of one series in `viewer`, or in a new viewer: its times
    /// in the 4D player when it has them by its files, as the database
    /// window opens it, unless only its key images are asked for.
    private func openSeriesImages(_ images: [Any], movie: Bool, viewer: ViewerController?, keyImagesOnly: Bool, tryToFlipData: Bool = false) -> ViewerController? {
        if !keyImagesOnly, let times = fileTimePoints(of: images) {
            return openViewer(times, movie: true, viewer: viewer, keyImagesOnly: false)
        }
        return openViewer([images], movie: movie, viewer: viewer, keyImagesOnly: keyImagesOnly, tryToFlipData: tryToFlipData)
    }
}

/// A command of the database window that opens images.
@MainActor final class OpeningCommand {
    /// The viewers that were on screen when it was given.
    let earlier = NSHashTable<ViewerController>.weakObjects()
    /// The patients of the rows it opens together, each by itself.
    let chosen: [SeriesLoadRules.Patient]
    /// The studies among them still to come from a node.
    private var distant: Set<String>

    init(viewers: [ViewerController], choosing items: [Any] = []) {
        let nodes = items.compactMap { $0 as? DCMTKStudyQueryNode }
        chosen = items.compactMap { $0 as? DicomStudy }.map { SeriesLoadRules.Patient($0) }
            + nodes.map { SeriesLoadRules.Patient(uid: $0.patientUID(), id: $0.patientID()) }
        distant = Set(nodes.compactMap { $0.studyInstanceUID() })
        for viewer in viewers { earlier.add(viewer) }
    }

    /// Whether the study was still to come; it no longer is.
    func arrived(_ studyInstanceUID: String) -> Bool { distant.remove(studyInstanceUID) != nil }
}

extension SeriesLoadRules.Patient {
    init(_ study: DicomStudy?) { self.init(uid: study?.patientUID, id: study?.patientID) }
}
