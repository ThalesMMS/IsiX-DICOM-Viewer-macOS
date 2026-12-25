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
import IsiXPreferences

/// The outline of the query window: keys other than function keys and Tab go
/// to the window controller (the query window's type-to-search), only an item
/// that is one of its rows is expanded, and the context menu opens on the row
/// under the pointer.
///
/// Implemented in Swift: the Objective-C name and
/// <Horos/QueryOutlineView.h> are those of the former class, which
/// Query.xib names as customClass.
@objc(QueryOutlineView)
public final class QueryOutlineView: NSOutlineView {
    // MARK: Expanding only rows the outline holds

    /// Whether `item` can be expanded now: the root (nil), or an item that is
    /// a row of the outline as it stands.
    ///
    /// The window's list is replaced as a whole on every query and refresh,
    /// and the outline only learns of it when -refreshList: reloads it, so a
    /// study of a list not shown yet or already replaced is not a row. Current
    /// AppKit ignores such a call; macOS 15 could not be checked, so the
    /// outline does not rely on it. The call is not kept for after the reload:
    /// the reload brings new objects for the same studies, and expanding one
    /// later would run a series query nobody asked for at that moment.
    /// Studies are the outline's only expandable rows and they are all
    /// top-level, so an item without a row is never one hidden inside a
    /// collapsed parent.
    func holdsRow(for item: Any?) -> Bool {
        item == nil || row(forItem: item) >= 0
    }

    public override func expandItem(_ item: Any?) {
        guard holdsRow(for: item) else { return }
        super.expandItem(item)
    }

    public override func expandItem(_ item: Any?, expandChildren: Bool) {
        guard holdsRow(for: item) else { return }
        super.expandItem(item, expandChildren: expandChildren)
    }

    // MARK: Waiting for a study's series

    /// What changes the rows while the data source waits for a study's series
    /// runs after it.
    private let childrenWait = OutlineChildrenWait()

    var isWaitingForChildren: Bool { childrenWait.isWaiting }

    func beginWaitingForChildren() {
        childrenWait.begin()
    }

    func endWaitingForChildren() {
        childrenWait.end()
    }

    func holdUntilChildrenArrive(_ work: @escaping @MainActor () -> Void) {
        childrenWait.hold(work)
    }

    public override func reloadData() {
        guard !childrenWait.isWaiting else {
            holdUntilChildrenArrive { [weak self] in self?.reloadData() }
            return
        }
        super.reloadData()
    }

    // MARK: Events

    public override func keyDown(with event: NSEvent) {
        guard let characters = event.characters as NSString?, characters.length != 0 else { return }

        let c = characters.character(at: 0)

        if c >= 0xF700 && c <= 0xF8FF { // Functions keys
            if c == NSRightArrowFunctionKey {
                // After a reload AppKit can start its keyboard expansion
                // before it has row data. Resizing the outline column after
                // the series wait then creates it midway through that update,
                // whose end has no matching begin. An empty public update
                // prepares the row data before AppKit starts the expansion.
                beginUpdates()
                endUpdates()
            }
            super.keyDown(with: event)
        } else if c == 9 { // Tab Key
            super.keyDown(with: event)
        } else {
            window?.windowController?.keyDown(with: event)
        }
    }

    /// Command on a download arrow queues that row's retrieve. A table takes
    /// a click with Command to toggle the row in the selection and never
    /// tracks the arrow's button, so the click is taken here first; elsewhere
    /// Command still extends the selection.
    public override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let point = convert(event.locationInWindow, from: nil)
            let clickedRow = row(at: point), clickedColumn = column(at: point)
            let queue = #selector(QueryController.queueRetrieveOfItem(_:))
            if clickedRow >= 0, clickedColumn >= 0, tableColumns[clickedColumn].identifier.rawValue == "Button",
               let controller = window?.windowController, controller.responds(to: queue) {
                _ = controller.perform(queue, with: item(atRow: clickedRow))
                return
            }
        }
        super.mouseDown(with: event)
    }

    /// The menu's commands act on the selection, as the keys and the buttons
    /// that send the same actions do, and AppKit opens a context menu without
    /// changing it: the row under the pointer is selected first, or the
    /// commands would act on another study. A row that is part of a multiple
    /// selection keeps it. Outside the rows there is no study to act on, so
    /// there is no menu.
    public override func menu(for event: NSEvent) -> NSMenu? {
        let clickedRow = row(at: convert(event.locationInWindow, from: nil))
        guard clickedRow >= 0 else { return nil }
        contextItem = item(atRow: clickedRow) as AnyObject?
        contextItemIsGone = false
        if !isRowSelected(clickedRow) {
            selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
        }
        return super.menu(for: event)
    }

    /// The item of the row the context menu was opened on last.
    private(set) weak var contextItem: AnyObject?
    /// Whether a new list came without the study of that row.
    private var contextItemIsGone = false

    /// A new list replaced the rows, maybe with the context menu open: `item`
    /// is the study of `contextItem` in it, nil when it is not there.
    func replaceContextItem(with item: Any?) {
        contextItem = item as AnyObject?
        contextItemIsGone = item == nil
    }

    /// The row of a command that can only act on one study. Sent by the
    /// context menu, it is the row the menu was opened on, wherever its study
    /// is by now, -1 when the study left the list meanwhile: that menu keeps a
    /// multiple selection, whose `selectedRow` is the last row selected and
    /// may be another patient's. A button, a key or the menu bar takes the
    /// selection. So does a menu whose row is not selected: a right click
    /// selects its row, so it is an earlier click's, and the menu came without one.
    func rowForSingleStudyCommand(from sender: Any?) -> Int {
        if let menu, (sender as? NSMenuItem)?.menu === menu {
            if contextItemIsGone { return -1 }
            let clicked = contextItem.map { row(forItem: $0) } ?? -1
            if clicked >= 0, isRowSelected(clicked) { return clicked }
        }
        return selectedRow
    }

    /// Does not call super, as the former class did not.
    public override func becomeFirstResponder() -> Bool {
        if PreferencesSource.process.preferences[DatabasePreferences.displaySamePatientWithColorBackground] {
            needsDisplay = true
        }

        return true
    }

    /// Does not call super, as the former class did not.
    public override func resignFirstResponder() -> Bool {
        if PreferencesSource.process.preferences[DatabasePreferences.displaySamePatientWithColorBackground] {
            needsDisplay = true
        }

        return true
    }
}
