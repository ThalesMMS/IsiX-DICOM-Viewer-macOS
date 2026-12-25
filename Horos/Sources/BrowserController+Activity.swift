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

// BrowserController (Activity) and ThreadsTableView are implemented in Swift,
// with the selectors and the Objective-C names of the former file.
// The state the category used is the class's (BrowserState.swift and
// BrowserOutlets.swift), read through its accessors.
//
// Every @synchronized on the threads controller is the same recursive lock on
// the same object: HorosObjCException.synchronized where KVC, a cell's cleanup
// or AppKit may raise, objc_sync_enter/objc_sync_exit with defer elsewhere.

/// `[NSArray arrayWithObjects: a, b, …, nil]`: the list ends at the first nil.
fileprivate func objcArray(_ items: Any?...) -> NSArray {
    let array = NSMutableArray()
    for item in items {
        guard let item else { break }
        array.add(item)
    }
    return array
}

public extension BrowserController {

    @objc(awakeActivity)
    func awakeActivity() {
        let helper = BrowserActivityHelper(browser: self)
        horos_activityHelper = helper
        horos_activityTableView?.delegate = helper
        horos_activityTableView?.dataSource = helper
    }

    /// The first step of the browser's deinit: the activity list lets go of
    /// its helper before the helper is released. It neither removes an
    /// observer nor ends the deallocation, which the deinit does.
    @objc(deallocActivity)
    func deallocActivity() {
        let table = activityTableViewOutlet
        if let helper = _activityHelper {
            if (table?.delegate as AnyObject?) === helper { table?.delegate = nil }
            if (table?.dataSource as AnyObject?) === helper { table?.dataSource = nil }
        }
        _activityHelper = nil
    }

    @objc(_activityTableView)
    func _activityTableView() -> NSTableView! {
        return horos_activityTableView
    }
}

/// The activity list of the database window. It shows the threads of the
/// ThreadsManager and takes no selection.
@objc(ThreadsTableView)
public final class ThreadsTableView: NSTableView {

    // -accessibilityRows, -accessibilityChildren and -accessibilityVisibleRows
    // stay Objective-C, in a category in BrowserController+Activity+CAPI.m:
    // Swift types NSTableView's rows as NSAccessibilityRow, which the
    // NSAccessibilityElement rows returned here do not adopt.

    public override func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
    }

    /// A click does nothing, except on the row of a retrieve waiting in line
    /// with others, which the table then lets be dragged to another place.
    public override func mouseDown(with evt: NSEvent) {
        if evt.modifierFlags.contains(.control) { rightMouseDown(with: evt); return }
        let helper = delegate as? BrowserActivityHelper
        if helper?.canDragRow(row(at: convert(evt.locationInWindow, from: nil))) == true { super.mouseDown(with: evt) }
    }

    /// Only a queued download's line has a menu (HorosRetrieveQueueActivity);
    /// the list still takes no selection. The menu returns once its command
    /// ran, so a move shows in the rows at once.
    public override func rightMouseDown(with evt: NSEvent) {
        guard let menu = menu(for: evt) else { return }
        NSMenu.popUpContextMenu(menu, with: evt, for: self)
        (delegate as? BrowserActivityHelper)?.arrangeQueue()
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let cell = (delegate as? BrowserActivityHelper)?.tableView(self, dataCellFor: nil, row: row) as? ThreadCell,
              let thread = cell.thread else { return nil }
        return RetrieveQueueActivity.menu(for: thread)
    }
}

fileprivate let BrowserActivityHelperContext = IdentityToken()

/// The data source and delegate of the activity list: one ThreadCell per thread
/// of the ThreadsManager.
// Main actor: the activity table's data source. The threads list notifies on
// the thread that changed it; the observer goes to the main thread first.
@MainActor
@objc(BrowserActivityHelper)
public final class BrowserActivityHelper: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// Not retained, as before ("no retaining here"): the browser owns the helper.
    private weak var _browser: BrowserController?
    private let _cells: NSMutableArray
    // nonisolated(unsafe): set once in init, on the main thread, and only
    // invalidated in deinit, when nothing else reads it.
    nonisolated(unsafe) private var progressTimer: Timer?

    @objc(initWithBrowser:)
    public init(browser: BrowserController!) {
        _browser = browser // no retaining here
        _cells = NSMutableArray()
        super.init()
        // The cells and the observer of the threads, for a plugin built with
        // an older header of the former SDK, which read them off the browser.
        browser?._activityCells = _cells
        browser?._activityObserver = self
        browser?._activityTableView()?.registerForDraggedTypes([Self.queuedRowType])
        browser?._activityTableView()?.setDraggingSourceOperationMask(.move, forLocal: true)

        // we observe the threads array so we can release cells when they're not needed anymore
        ThreadsManager.default().threadsController.addObserver(self, forKeyPath: "arrangedObjects", options: [.new, .old, .initial], context: BrowserActivityHelperContext.pointer)

        // Each bar reads its thread twice a second, as the Dock's sector does,
        // besides following the thread's notifications. The timer ends with
        // the helper.
        let timer = Timer(timeInterval: DockProgress.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncProgressIndicators() }
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    /// Every bar of the list in its thread's state.
    @objc public func syncProgressIndicators() {
        let lock: NSArrayController = ThreadsManager.default().threadsController
        objc_sync_enter(lock)
        defer { objc_sync_exit(lock) }
        for case let cell as ThreadCell in _cells { cell.syncProgressIndicator() }
        arrangeQueue()
    }

    // MARK: - The line of waiting retrieves

    /// What a dragged row carries: the number of its retrieve's ticket, read
    /// back only by this list. Not the row's own number: the rows above may
    /// end while the row is being dragged, and every row below moves up.
    static let queuedRowType = NSPasteboard.PasteboardType("org.isix.activity.queued-retrieve")

    /// The ticket of a row that waits in the line of retrieves; nil for a
    /// retrieve under way and for any other task.
    private func waitingTicket(_ cell: ThreadCell) -> RetrieveQueue.Ticket? {
        guard let thread = cell.thread, !thread.isFinished, let ticket = RetrieveQueue.ticket(of: thread),
              RetrieveQueue.shared.position(of: ticket) > 0 else { return nil }
        return ticket
    }

    /// A row's place in the line of waiting retrieves, from 1; nil for a row
    /// that does not wait.
    private func queuePosition(_ cell: ThreadCell) -> Int? {
        guard let ticket = waitingTicket(cell) else { return nil }
        let position = RetrieveQueue.shared.position(of: ticket)
        return position > 0 ? position : nil
    }

    /// Puts the rows of the waiting retrieves in the order of the line, which
    /// a move changes without touching the list of threads the rows come from.
    /// Looked at with the bars, twice a second, and at once after a move made
    /// here.
    @objc public func arrangeQueue() {
        let lock: NSArrayController = ThreadsManager.default().threadsController
        objc_sync_enter(lock)
        defer { objc_sync_exit(lock) }
        let rows = _cells.compactMap { $0 as? ThreadCell }
        guard rows.count == _cells.count else { return }
        let arranged = RetrieveQueue.arranged(rows, position: queuePosition)
        guard !zip(rows, arranged).allSatisfy({ $0 === $1 }) else { return }
        _cells.setArray(arranged)
        _browser?._activityTableView()?.reloadData()
    }

    /// The row this list gives a cell, or nil when it is not in the list.
    func row(of cell: ThreadCell) -> Int? {
        let lock: NSArrayController = ThreadsManager.default().threadsController
        objc_sync_enter(lock)
        defer { objc_sync_exit(lock) }
        let row = _cells.indexOfObjectIdentical(to: cell)
        return row == NSNotFound ? nil : row
    }

    private func rowCell(_ row: Int) -> ThreadCell? {
        row >= 0 && row < _cells.count ? _cells.object(at: row) as? ThreadCell : nil
    }

    /// Whether the row is a retrieve waiting in line with at least another.
    func canDragRow(_ row: Int) -> Bool {
        guard let cell = rowCell(row), waitingTicket(cell) != nil else { return false }
        return RetrieveQueue.shared.waitingCount > 1
    }

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard canDragRow(row), let ticket = rowCell(row).flatMap(waitingTicket) else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(ticket.id), forType: Self.queuedRowType)
        return item
    }

    /// Where the retrieve a drag from this list carries is now, while it
    /// still waits in line with others.
    private func draggedRow(_ info: NSDraggingInfo, in tableView: NSTableView) -> Int? {
        guard (info.draggingSource as AnyObject?) === tableView,
              let id = info.draggingPasteboard.string(forType: Self.queuedRowType).flatMap({ Int($0) }),
              let row = RetrieveQueue.row(ofTicket: id, waiting: _cells.map { ($0 as? ThreadCell).flatMap(waitingTicket)?.id }),
              canDragRow(row) else { return nil }
        return row
    }

    /// A waiting retrieve drops between rows, never on one; where it lands in
    /// the line is counted from the waiting rows above the gap.
    public func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                          proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard draggedRow(info, in: tableView) != nil else { return [] }
        tableView.setDropRow(dropOperation == .on ? row + 1 : row, dropOperation: .above)
        return .move
    }

    public func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                          dropOperation: NSTableView.DropOperation) -> Bool {
        guard let dragged = draggedRow(info, in: tableView), let ticket = rowCell(dragged).flatMap(waitingTicket) else { return false }
        let waits = (0..<_cells.count).map { rowCell($0).flatMap(waitingTicket) != nil }
        RetrieveQueue.shared.move(ticket, toIndex: RetrieveQueue.index(ofRow: dragged, droppedAbove: row, waits: waits))
        arrangeQueue()
        return true
    }

    nonisolated deinit {
        ThreadsManager.default().threadsController.removeObserver(self, forKeyPath: "arrangedObjects")
        progressTimer?.invalidate()
    }

    @objc(cellForThread:)
    public func cell(for thread: Thread!) -> NSCell! {
        let lock: NSArrayController = ThreadsManager.default().threadsController
        objc_sync_enter(lock)
        defer { objc_sync_exit(lock) }
        for case let cell as ThreadCell in _cells {
            if cell.thread === thread {
                return cell
            }
        }
        return nil
    }

    @objc(_observeValueForKeyPathOfObjectChangeContext:)
    func _observeValueForKeyPathOfObjectChangeContext(_ args: NSArray) {
        observeOnMainActor(args.object(at: 0) as? String, args.object(at: 1), args.object(at: 2) as? [NSKeyValueChangeKey: Any], (args.object(at: 3) as? NSValue)?.pointerValue)
    }

    public override nonisolated func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if !Thread.isMainThread {
            performSelector(onMainThread: #selector(_observeValueForKeyPathOfObjectChangeContext(_:)), with: objcArray(keyPath, object, change, NSValue(pointer: context)), waitUntilDone: false)
            return
        }
        assumeMainActor((self, keyPath, object, change, context)) { $0.0.observeOnMainActor($0.1, $0.2, $0.3, $0.4) }
    }

    private func observeOnMainActor(_ keyPath: String?, _ object: Any?, _ change: [NSKeyValueChangeKey: Any]?, _ context: UnsafeMutableRawPointer?) {

        if context == BrowserActivityHelperContext.pointer {
            let arrangedObjects = (object as? NSArrayController)?.arrangedObjects as? [Any]
            HorosObjCException.synchronized(ThreadsManager.default().threadsController) {
                // we are looking for removed threads
                let threadsThatHaveCellsToRemove = ((_cells.value(forKey: "thread") as? NSArray)?.mutableCopy() as? NSMutableArray) ?? NSMutableArray()
                threadsThatHaveCellsToRemove.removeObjects(in: arrangedObjects ?? [])

                let cellsToRemove = NSMutableArray()
                for case let thread as Thread in threadsThatHaveCellsToRemove {
                    if let cell = self.cell(for: thread) as? ThreadCell {
                        cell.cleanup()
                        _ = Unmanaged.passUnretained(cell).retain()
                        cellsToRemove.add(cell)

                        NSObject.cancelPreviousPerformRequests(withTarget: cell, selector: NSSelectorFromString("autorelease"), object: nil)
                        cell.perform(NSSelectorFromString("autorelease"), with: nil, afterDelay: 60) //Yea... I know... not very nice, but avoid a zombie crash, if a thread is cancelled (GUI) AFTER released here...
                    }
                }

                var needToReloadData = false

                if cellsToRemove.count > 0 {
                    _cells.removeObjects(in: cellsToRemove as? [Any] ?? [])
                    needToReloadData = true
                }

                // Check for new added threads
                for case let thread as Thread in arrangedObjects ?? [] {
                    let cell = self.cell(for: thread)
                    if cell == nil {
                        _cells.add(ThreadCell(thread: thread, manager: ThreadsManager.default(), view: _browser?._activityTableView()))
                        needToReloadData = true
                    }
                }

                if needToReloadData {
                    _browser?._activityTableView()?.reloadData()
                    if let tableView = _browser?._activityTableView() {
                        NSAccessibility.post(element: tableView, notification: .layoutChanged)
                    }
                }
            }
            return
        }

        super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
    }

    @objc(tableView:dataCellForTableColumn:row:)
    public func tableView(_ tableView: NSTableView, dataCellFor tableColumn: NSTableColumn?, row: Int) -> NSCell? {
        let lock: NSArrayController = ThreadsManager.default().threadsController
        objc_sync_enter(lock)
        defer { objc_sync_exit(lock) }
        // -objectAtIndex: raised out of range, and the @catch returned NULL.
        guard row >= 0 && row < _cells.count else { return nil }
        return _cells.object(at: row) as? NSCell
    }

    @objc(numberOfRowsInTableView:)
    public func numberOfRows(in aTableView: NSTableView) -> Int {
        let lock: NSArrayController = ThreadsManager.default().threadsController
        objc_sync_enter(lock)
        defer { objc_sync_exit(lock) }
        return _cells.count
    }

    @objc(tableView:willDisplayCell:forTableColumn:row:)
    public func tableView(_ tableView: NSTableView, willDisplayCell cellObject: Any, for tableColumn: NSTableColumn?, row: Int) {
        let frame: NSRect
        if let tableColumn { frame = tableView.frameOfCell(atColumn: (tableView.tableColumns as NSArray).index(of: tableColumn), row: row) }
        else { frame = tableView.rect(ofRow: row) }

        HorosObjCException.synchronized(ThreadsManager.default().threadsController) {
            if let cell = cellObject as? ThreadCell, _cells.contains(cell) {
                let activityName = cell.thread?.name ?? NSLocalizedString("Unspecified Task", comment: "")
                cell.cancelButton?.setAccessibilityElement(true)
                cell.progressIndicator?.setAccessibilityElement(true)
                cell.cancelButton?.setAccessibilityLabel(String(format: NSLocalizedString("Cancel %@", comment: ""), activityName))
                cell.cancelButton?.setAccessibilityHelp(cell.thread?.status)
                cell.progressIndicator?.setAccessibilityLabel(activityName)

                // cancel
                if cell.cancelButton.superview == nil {
                    tableView.addSubview(cell.cancelButton)
                }

                let cancelFrame = NSMakeRect(frame.origin.x + frame.size.width - 15 - 5, frame.origin.y + 5, 15, 15)
                if !NSEqualRects(cell.cancelButton.frame, cancelFrame) {
                    cell.cancelButton.frame = cancelFrame
                }

                // progress: the cell places the bar and puts it in its
                // thread's state as it draws, in one frame.
            }
        }
    }
}
