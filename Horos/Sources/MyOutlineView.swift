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

import Cocoa
import IsiXDatabase

/// NSFilenamesPboardType, which Swift marks unavailable: the same type name.
fileprivate let filenamesPboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

/// NSAssert, which the Objective-C left enabled in every configuration: the
/// current NSAssertionHandler gets the failure, and by default raises
/// NSInternalInconsistencyException. The descriptions have no format
/// specifiers, so the variadic method is called with none.
fileprivate func assertion(_ condition: Bool, _ description: NSString, in selector: Selector, object: AnyObject, line: Int = #line) {
    if condition { return }
    let handler = NSAssertionHandler.current
    let handleFailure = NSSelectorFromString("handleFailureInMethod:object:file:lineNumber:description:")
    typealias HandleFailure = @convention(c) (AnyObject, Selector, Selector, AnyObject, NSString, Int, NSString) -> Void
    let function = unsafeBitCast(handler.method(for: handleFailure), to: HandleFailure.self)
    function(handler, handleFailure, selector, object, "MyOutlineView.swift", line, description)
}

/// A column identifier as the former code passed it: an NSString in an id.
fileprivate func columnIdentifier(_ identifier: Any?) -> NSUserInterfaceItemIdentifier? {
    guard let string = identifier as? String else { return nil }
    return NSUserInterfaceItemIdentifier(string)
}

/// [identifier isEqualToString:@"name"]: NO for nil, as a message to nil.
fileprivate func isNameIdentifier(_ identifier: Any?) -> Bool {
    return (identifier as? NSString)?.isEqual(to: "name") ?? false
}

/// OutlineView for BrowserController.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/MyOutlineView.h> are those of the former class, and MainMenu.xib
/// uses the name as customClass.
@objc(MyOutlineView)
public final class MyOutlineView: NSOutlineView {

    /// allColumns of an older header of the former Horos and OsiriX plugin
    /// SDK, exported at this field's offset for the plugins built with it: the
    /// columns the outline had when the nib connected it to the database
    /// window, which writes it with its own copy, and when -setInitialState
    /// was sent. The outline itself reads tableColumns, never this.
    final var allColumnsOfSDK: NSArray?

    /// The graph of the database window this outline is in, which hands it
    /// the browser and the database it shows; nil outside that window.
    private var browserWindow: BrowserWindowGraph? {
        PreferencesSource.process.processGraph.browserWindow(of: window)
    }

    /// Whether the database the window shows is read-only: NO when there is no
    /// browser or no database, as the messages to nil answered.
    private func currentDatabaseIsReadOnly() -> Bool {
        return browserWindow?.database?.isReadOnly ?? false
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

    // MARK: Control-hover anywhere along a row

    /// Exclude remote query results even when they appear in a local database.
    private func hasPreview(_ row: Int) -> Bool {
        guard row >= 0, row < numberOfRows, let item = item(atRow: row) else { return false }
        return (item is DicomStudy || item is DicomSeries) && browserWindow?.database?.isLocal() == true
    }

    private var previewArea: NSTrackingArea?
    private var previewMonitor: Any?
    private var pendingPreview: Task<Void, Never>?
    private var pendingRow: Int?

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let previewArea { removeTrackingArea(previewArea); self.previewArea = nil }
        if let previewMonitor { NSEvent.removeMonitor(previewMonitor); self.previewMonitor = nil }
        cancelPendingPreview()
        StudyPreview.dismiss(in: self)
        guard window != nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        previewArea = area
        // Control may go down after the pointer stops, with focus elsewhere.
        // Never consume a key, a contextual click or the start of a drag.
        previewMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .flagsChanged {
                    self?.previewHover(event.modifierFlags)
                } else if self?.pendingRow != nil {
                    self?.cancelPendingPreview()
                }
            }
            return event
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        if event.modifierFlags.contains(.control) { previewHover(event.modifierFlags) }
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === previewArea { previewHover(event.modifierFlags) }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard event.trackingArea === previewArea else { return }
        cancelPendingPreview()
        StudyPreview.leaveRow(in: self)
    }

    func cancelPendingPreview() {
        pendingPreview?.cancel()
        pendingPreview = nil
        pendingRow = nil
    }

    func previewRow(at point: NSPoint, flags: NSEvent.ModifierFlags) -> Int? {
        guard flags.intersection([.control, .shift, .command, .option, .function]) == .control,
              visibleRect.contains(point) else { return nil }
        let index = row(at: point)
        return hasPreview(index) ? index : nil
    }

    private func previewHover(_ flags: NSEvent.ModifierFlags) {
        guard NSEvent.pressedMouseButtons == 0, let window, window.isMainWindow || window.isKeyWindow,
              window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor,
              let index = previewRow(at: convert(window.mouseLocationOutsideOfEventStream, from: nil), flags: flags) else {
            cancelPendingPreview()
            StudyPreview.leaveRow(in: self)
            return
        }
        if pendingRow == index { return }
        cancelPendingPreview()
        guard !StudyPreview.isShowing(in: self, at: index) else { return }
        pendingRow = index
        pendingPreview = Task { [weak self] in
            // Skip rows crossed in transit, including the way into the popover.
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard let self else { return }
            pendingRow = nil
            guard let window = self.window, window.isVisible, NSApp.isActive, window.attachedSheet == nil,
                  NSEvent.pressedMouseButtons == 0, let browser = browserWindow?.browser else { return }
            let here = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            guard previewRow(at: here, flags: NSEvent.modifierFlags) == index,
                  NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber else { return }
            StudyPreview.present(in: self, at: index, browser: browser, hover: here)
        }
    }

    public override func reloadData() {
        guard !childrenWait.isWaiting else {
            childrenWait.hold(once: "reload") { [weak self] in self?.reloadData() }
            return
        }
        StudyPreview.dismiss(in: self)
        super.reloadData()
    }

    /// The wait for the series of a study of a node, during which the rows
    /// stay as they are.
    let childrenWait = OutlineChildrenWait()

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .option,
           let browser = browserWindow?.browser, hasPreview(selectedRow) {
            StudyPreview.present(in: self, at: selectedRow, browser: browser)
            return
        }
        // Option and a digit: the state of that number, in the database list.
        if StudyStates.applyShortcut(event, in: self.window?.windowController) { return }
        guard let characters = event.characters as NSString?, characters.length > 0 else { return }

        let c = characters.character(at: 0)

        if (c >= 0xF700 && c <= 0xF8FF) || c == 9 { // Functions keys, 9 == Tab Key
            super.keyDown(with: event)
        } else {
            self.window?.windowController?.keyDown(with: event)
        }
    }

    @objc(columnState)
    public func columnState() -> NSObject & NSCoding {
        let columns = self.tableColumns
        let state = NSMutableArray(capacity: columns.count)

        for column in columns where !column.isHidden {
            state.add(NSDictionary(objects: [column.identifier.rawValue as NSString, NSNumber(value: Float(column.width))],
                                   forKeys: ["Identifier" as NSString, "Width" as NSString]))
        }

        return state
    }

    @objc(restoreColumnState:)
    public func restoreColumnState(_ columnState: NSObject?) {
        assertion(columnState != nil, "nil columnState!", in: #selector(restoreColumnState(_:)), object: self)
        assertion(columnState is NSArray, "columnState is not an NSArray!", in: #selector(restoreColumnState(_:)), object: self)

        // The columns shown first and their widths last, with nothing fitted
        // to the view afterwards: a width given while columns are still being
        // shown is taken away by the list as it makes room for the next ones.
        let steps = StudyListColumnSteps.restoring(savedState: columnState, tableColumns: self.tableColumns.map(\.identifier.rawValue))
        StudyListColumnArranger.apply(steps, to: self)
        for case .show(let identifier) in steps {
            if let column = self.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(identifier)) {
                self.setIndicatorImage(nil, in: column)
            }
        }
    }

    /// The widths kept with the column state are those of the language they were set in: a header of another
    /// language may need more than its column has. The first time the list opens in a language, each visible
    /// column narrower than its header grows to it, up to its maximum. It is done once for a language, so a
    /// column made narrower afterwards stays as it was left. English is what the columns were laid out for.
    func restoreColumnState(_ columnState: NSObject?, headersLanguageIn defaults: UserDefaults) {
        restoreColumnState(columnState)
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let key = "databaseColumnsHeadersLanguage"
        guard language != (defaults.string(forKey: key) ?? "en") else { return }
        defaults.set(language, forKey: key)
        guard language != "en" else { return }
        for column in self.tableColumns where !column.isHidden {
            let needed = min(ceil(column.headerCell.cellSize.width), column.maxWidth)
            if column.width < needed { column.width = needed }
        }
    }

    @objc(setColumnWithIdentifier:visible:)
    public func setColumnWithIdentifier(_ identifier: Any?, visible: Bool) {
        if isNameIdentifier(identifier) {
            return
        }

        let column = columnIdentifier(identifier).flatMap { self.tableColumn(withIdentifier: $0) } // [self initialColumnWithIdentifier:identifier];
        assertion(column != nil, "nil column!", in: #selector(setColumnWithIdentifier(_:visible:)), object: self)
        guard let column else { return }

        // Every other column keeps the width it has: the list would share
        // among the columns that resize with it the width of the one shown or
        // hidden.
        let steps = StudyListColumnSteps.toggling(column.identifier.rawValue, visible: visible,
                                                  columns: StudyListColumnArranger.columns(of: self))
        StudyListColumnArranger.apply(steps, to: self)
    }

    @objc(isColumnWithIdentifierVisible:)
    public func isColumnWithIdentifierVisible(_ identifier: Any?) -> Bool {
        guard let identifier = columnIdentifier(identifier), let column = self.tableColumn(withIdentifier: identifier) else { return false }
        return !column.isHidden
    }

    @objc(initialColumnWithIdentifier:)
    public func initialColumn(withIdentifier identifier: Any?) -> NSTableColumn? {
        guard let identifier = columnIdentifier(identifier) else { return nil }
        return self.tableColumn(withIdentifier: identifier)
    }

    @objc(hideAllColumns)
    public func hideAllColumns() {
        for column in self.tableColumns where column.identifier.rawValue != "name" {
            column.isHidden = true
        }
    }

    @available(*, deprecated, message: "hideAllColumns")
    @objc(removeAllColumns)
    public func removeAllColumns() {
        self.hideAllColumns()
    }

    @available(*, deprecated, message: "just use tableColumns")
    @objc(allColumns)
    public func allColumns() -> [NSTableColumn] {
        return self.tableColumns
    }

    @available(*, deprecated)
    @objc(setInitialState)
    public func setInitialState() {
        allColumnsOfSDK = self.tableColumns as NSArray
    }

    // MARK: Dragging destination

    /// The study that the images and PDFs of the drop being concluded go
    /// into (StudyFileImporter), from concludeDragOperation: until
    /// terminateDrag: takes the files; nil for every other drop.
    private var studyOfConvertedDrop: DicomStudy?

    /// [[sender draggingSource] isEqual:self]
    private func isOwnDrag(_ sender: NSDraggingInfo?) -> Bool {
        return (sender?.draggingSource as? NSObject)?.isEqual(self) ?? false
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isOwnDrag(sender) {
            return []
        }

        if currentDatabaseIsReadOnly() {
            return []
        }

        if sender.draggingSourceOperationMask.contains(.generic) {
            //this means that the sender is offering the type of operation we want
            //return that we want the NSDragOperationGeneric operation that they
            //are offering
            return .generic
        } else {
            //since they aren't offering the type of operation we want, we have
            //to tell them we aren't interested
        }

        return []
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        //we aren't particularily interested in this so we will do nothing
        //this is one of the methods that we do not have to implement
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if currentDatabaseIsReadOnly() {
            return []
        }

        if sender.draggingSourceOperationMask.contains(.generic) {
            //this means that the sender is offering the type of operation we want
            //return that we want the NSDragOperationGeneric operation that they
            //are offering
            return .generic
        } else {
            //since they aren't offering the type of operation we want, we have
            //to tell them we aren't interested
            return []
        }
    }

    public override func draggingEnded(_ sender: NSDraggingInfo) {
    }

    public override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if currentDatabaseIsReadOnly() {
            return false
        }

        return true
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if currentDatabaseIsReadOnly() {
            return false
        }

        if !isOwnDrag(sender) {
            let paste = sender.draggingPasteboard

            let types = [filenamesPboardType]

            let desiredType = paste.availableType(from: types)
            let carriedData = desiredType.flatMap { paste.data(forType: $0) }

            if carriedData == nil {
                return false
            } else {
                //the pasteboard was able to give us some meaningful data
                if desiredType == filenamesPboardType {
                    return true
                } else {
                    //this can't happen
                    assertion(false, "This can't happen", in: #selector(performDragOperation(_:)), object: self)
                    return false
                }
            }
        }
        return false
    }

    @objc(terminateDrag:)
    public func terminateDrag(_ fileArray: NSArray?) {
        if let study = studyOfConvertedDrop {
            studyOfConvertedDrop = nil
            if let browser = browserWindow?.browser, let paths = fileArray as? [String] {
                StudyFileImporter.convert(paths, into: study, browser: browser)
                return
            }
        }

        var directory: ObjCBool = false
        var done = false
        let count = fileArray?.count ?? 0
        let first = count > 0 ? fileArray?.object(at: 0) as? NSString : nil

        if count == 1, let first, FileManager.default.fileExists(atPath: first as String, isDirectory: &directory) {
            if DatabaseLocation.isDataDirectoryName(first.lastPathComponent) { // It's a database folder !
                if FileManager.default.fileExists(atPath: first.appendingPathComponent("Database.sql")) {
                    // A Horos database is opened only after the user has read
                    // what that does to it; importing or cancelling ends here.
                    if ForeignDatabaseChoice.confirmOpening(path: first as String, browserWindow: browserWindow) {
                        if let database = DicomDatabase(atPath: first.deletingLastPathComponent) { browserWindow?.browser.database = database }
                    }
                    done = true
                }
            }
        }

        if !done {
            let paths = (fileArray ?? []).compactMap { $0 as? String }
            if browserWindow?.browser.droppedFiles.openDatabaseFile(paths) == true { // It's a database file !
                return
            } else if count == 1, let first, first.pathExtension == "albums" { // It's a database albums file !
                browserWindow?.browser.addAlbumsFile(first as String)
            } else {
                browserWindow?.browser.droppedFiles.addInBackground(paths)
            }
        }
    }

    public override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if currentDatabaseIsReadOnly() {
            return
        }

        guard let paste = sender?.draggingPasteboard else { return }
        //gets the dragging-specific pasteboard from the sender
        let types = [filenamesPboardType]
        //a list of types that we can accept
        let desiredType = paste.availableType(from: types)
        let carriedData = desiredType.flatMap { paste.data(forType: $0) }

        if carriedData == nil {
            return
        } else {
            //the pasteboard was able to give us some meaningful data
            if desiredType == filenamesPboardType {
                //we have a list of file names in an NSData object
                let fileArray = paste.propertyList(forType: filenamesPboardType)
                // Images and PDFs dropped on a study row are converted into that study.
                studyOfConvertedDrop = StudyFileImporter.study(receivingDropOf: fileArray as? [String] ?? [],
                                                               at: convert(sender?.draggingLocation ?? .zero, from: nil),
                                                               in: self, browser: browserWindow?.browser)

                self.perform(#selector(terminateDrag(_:)), with: fileArray, afterDelay: 0.1)
            } else {
                //this can't happen
                assertion(false, "This can't happen", in: #selector(concludeDragOperation(_:)), object: self)
            }
        }
        self.needsDisplay = true
    }

    // The former -draggingSourceOperationMaskForLocal:, deprecated since macOS
    // 10.7 and unavailable in Swift: NSTableView asks it from this method,
    // which answers in its place.
    public override func draggingSession(_ session: NSDraggingSession,
                                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return context == .withinApplication ? .every : .copy
    }

    // The browser's columns stay: removing one is a programming error.
    public override func removeTableColumn(_ tableColumn: NSTableColumn) {
        N2LogStackTraceMessage("this is not allowed")
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        //Find which row is under the cursor
        self.window?.makeFirstResponder(self)
        let menuPoint = self.convert(event.locationInWindow, from: nil)
        let row = Int32(truncatingIfNeeded: self.row(at: menuPoint))

        /* Update the table selection before showing menu
         Preserves the selection if the row under the mouse is selected (to allow for
         multiple items to be selected), otherwise selects the row under the mouse */
        let currentRowIsSelected = (self.selectedRowIndexes as NSIndexSet).contains(Int(row))
        if !currentRowIsSelected {
            self.selectRowIndexes(NSIndexSet(index: Int(row)) as IndexSet, byExtendingSelection: false)
        }

        if self.numberOfSelectedRows <= 0 {
            //No rows are selected, so the table should be displayed with all items disabled
            let tableViewMenu = self.menu?.copy() as? NSMenu
            var i: Int32 = 0
            while i < Int32(truncatingIfNeeded: tableViewMenu?.numberOfItems ?? 0) {
                tableViewMenu?.item(at: Int(i))?.isEnabled = false
                i += 1
            }
            return tableViewMenu
        } else {
            return self.menu
        }
    }

    public override func rightMouseDown(with theEvent: NSEvent) {
        self.window?.makeKeyAndOrderFront(self)
        self.window?.makeFirstResponder(self)
        super.rightMouseDown(with: theEvent)
    }
}
