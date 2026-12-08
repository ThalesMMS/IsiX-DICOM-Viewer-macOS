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
import IsiXDICOMNetwork
import SecurityInterface

// The value of MovedRowsType, which stays exported from DNDArrayController+CAPI.m
// (with CopiedRowsType, which only -tableView:writeRows:toPasteboard: uses there).
fileprivate let movedRowsType = NSPasteboard.PasteboardType("MOVED_ROWS_TYPE")

/// NSParameterAssert, which the Objective-C left enabled in every
/// configuration: the current NSAssertionHandler gets the failure, and by
/// default raises NSInternalInconsistencyException. The description is the one
/// NSParameterAssert formats, written out: the variadic method is called with
/// no arguments, and the text has no format specifiers.
fileprivate func parameterAssertion(_ condition: Bool, _ conditionText: String, in selector: Selector, object: AnyObject, line: Int = #line) {
    if condition { return }
    let handler = NSAssertionHandler.current
    let handleFailure = NSSelectorFromString("handleFailureInMethod:object:file:lineNumber:description:")
    typealias HandleFailure = @convention(c) (AnyObject, Selector, Selector, AnyObject, NSString, Int, NSString) -> Void
    let function = unsafeBitCast(handler.method(for: handleFailure), to: HandleFailure.self)
    function(handler, handleFailure, selector, object, "DNDArrayController.swift", line, "Invalid parameter not satisfying: \(conditionText)" as NSString)
}

/// [value intValue] on an id: 0 for nil.
fileprivate func objcIntValue(_ value: Any?) -> Int32 {
    if let number = value as? NSNumber { return number.int32Value }
    if let string = value as? NSString { return string.intValue }
    return 0
}

/// What a row shows of the verification of its node: the state, and the
/// sentence of the reason when it failed.
fileprivate final class ShownVerification {
    let state: NodeVerificationState
    let reason: String

    init(state: NodeVerificationState, reason: String) {
        self.state = state
        self.reason = reason
    }
}

/// Network destination Array Controller for Q/R.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/DNDArrayController.h> are those of the former class. Query.xib and
/// the Listener, Locations and On-Demand preference panes use the name as
/// customClass and connect its tableView outlet, which KVC sets through
/// -setTableView:. The table view data source and delegate methods keep their
/// selectors; as before, the class does not declare the protocols.
///
/// Main actor: the controller of a window's table. Its NSArrayController
/// overrides are nonisolated in the SDK; the table sends them on the main
/// thread, and they run their part on the main actor through assumeMainActor.
@MainActor
@objc(DNDArrayController)
public final class DNDArrayController: NSArrayController {
    /// The former `IBOutlet NSTableView *tableView` ivar. The xibs set it by
    /// KVC, which retained it; the getter is the former -tableView.
    private var tableViewOutlet: NSTableView?

    /// The former `IBOutlet SFAuthorizationView *_authView` ivar, which no xib
    /// connects and -setAuthView: assigned without retaining: weak. Public for
    /// the -tableView:writeRows:toPasteboard: of DNDArrayController+CAPI.m.
    @IBOutlet public weak var _authView: SFAuthorizationView?

    // NSTableColumn *sortedColumn was never used.

    @objc(tableView)
    public func tableView() -> NSTableView? {
        return tableViewOutlet
    }

    /// Where KVC sets the tableView outlet of the xibs.
    @objc(setTableView:)
    public func setTableView(_ tableView: NSTableView?) {
        tableViewOutlet = tableView
    }

    /// [self arrangedObjects], the array itself (not a Swift copy).
    private var arranged: NSArray {
        return (self.arrangedObjects as? NSArray) ?? NSArray()
    }

    /// Whether _authView, when there is one, is locked.
    private var isLockedByAuthView: Bool {
        guard let authView = _authView else { return false }
        return authView.authorizationState() != SFAuthorizationViewUnlockedState
    }

    public override func addObject(_ object: Any) {
        super.addObject(object)
        assumeMainActor(self) { $0.selectLastRow() }
    }

    private func selectLastRow() {
        tableViewOutlet?.selectRowIndexes(NSIndexSet(index: self.arranged.count - 1) as IndexSet, byExtendingSelection: false)
    }

    @objc(setAuthView:)
    public func setAuthView(_ v: SFAuthorizationView?) {
        _authView = v
    }

    @objc(deleteSelectedRow:)
    public func deleteSelectedRow(_ sender: Any?) {
        if _authView == nil || _authView?.authorizationState() == SFAuthorizationViewUnlockedState {
            if HorosAlertPanel.runInformational(title: NSLocalizedString("Delete", comment: ""),
                                                message: NSLocalizedString("Are you sure you want to delete the selected item?", comment: ""),
                                                defaultButton: NSLocalizedString("OK", comment: ""),
                                                alternateButton: NSLocalizedString("Cancel", comment: ""),
                                                otherButton: nil) == HorosAlertPanel.defaultResponse {
                // [tableView selectedRow]: 0 without a table, as a message to nil.
                self.remove(atArrangedObjectIndex: tableViewOutlet?.selectedRow ?? 0)
            }
        }
    }

    @objc(numberOfRowsInTableView:)
    public func numberOfRows(in aTableView: NSTableView?) -> Int {
        return self.arranged.count
    }

    /// The text colour the nib gave the address cell, read the first time the
    /// cell is shown, before the verification of a row changes it.
    private var plainAddressColor: NSColor?

    /// What each row shows of the verification of its node, by the object of
    /// the row and not in it. The rows are the nodes as their preference
    /// stores them, and a list bound to its preference writes every key of
    /// its rows when one of them is edited: a result kept in a row went to
    /// the preference with the node, and came back as a result that nobody
    /// had asked for. A row that leaves the list takes what it showed with it.
    private let verifications = NSMapTable<AnyObject, ShownVerification>(keyOptions: [.weakMemory, .objectPointerPersonality],
                                                                        valueOptions: .strongMemory)

    /// The row `row` shows `state` of the verification of its node, and
    /// `reason`, the sentence that says why it failed.
    func showVerification(_ state: NodeVerificationState, reason: String = "", ofRow row: AnyObject) {
        verifications.setObject(ShownVerification(state: state, reason: reason), forKey: row)
        tableViewOutlet?.needsDisplay = true
    }

    /// No row shows anything of a verification.
    func forgetVerifications() {
        verifications.removeAllObjects()
        tableViewOutlet?.needsDisplay = true
    }

    /// Whether a row of the list still waits for the answer of its node.
    var isVerifying: Bool {
        NodeVerificationState.isVerifying(self.arranged.map { verifications.object(forKey: $0 as AnyObject)?.state })
    }

    /// What the row at `row` shows of the verification of its node; nil for
    /// a row that was not verified.
    private func verification(atRow row: Int) -> ShownVerification? {
        guard row >= 0, row < self.arranged.count else { return nil }
        return verifications.object(forKey: self.arranged.object(at: row) as AnyObject)
    }

    /// The state of the verification of a row; nil for a row that was not verified.
    private func verificationState(atRow row: Int) -> NodeVerificationState? {
        verification(atRow: row)?.state
    }

    /// The AE title of this computer's listener, once the rows warn of the AE
    /// titles of their nodes (the DIMSE nodes of Locations); nil, and no
    /// warning, in the other tables of the class.
    private var listenerAETitleForWarnings: String?

    /// The text colour the nib gave the AE title cell, read the first time the
    /// cell is shown, before a warning changes it.
    private var plainAETitleColor: NSColor?

    /// What the rows warned of when the AE title column was last drawn. An
    /// edit of one row (its title, its activation, a row added or removed)
    /// changes the warnings of others, which are drawn again then.
    private var drawnAETitleClashes: [NodeAETitleClash] = []

    /// The rows warn, without blocking anything, of an AE title another
    /// activated node has, or that is `listenerAETitle`, the AE title of this
    /// computer's listener: the AE title of the row is drawn in orange, and
    /// its tooltip says why.
    func warnOfSharedAETitles(listenerAETitle: String) {
        listenerAETitleForWarnings = listenerAETitle
        tableViewOutlet?.needsDisplay = true
    }

    /// What each row warns of its AE title; none when the rows do not warn.
    private var aeTitleClashes: [NodeAETitleClash] {
        guard let listenerAETitleForWarnings else { return [] }
        return NodeAETitleClash.clashes(ofEntries: arranged.map { $0 }, listenerAETitle: listenerAETitleForWarnings)
    }

    /// What the row at `row` warns of its AE title.
    private func aeTitleClash(atRow row: Int) -> NodeAETitleClash {
        let clashes = aeTitleClashes
        return row >= 0 && row < clashes.count ? clashes[row] : []
    }

    @objc(tableView:willDisplayCell:forTableColumn:row:)
    public func tableView(_ aTableView: NSTableView?, willDisplayCell aCell: Any?, for aTableColumn: NSTableColumn?, row rowIndex: Int) {
        let identifier = aTableColumn?.identifier.rawValue
        if identifier == "AddressAndPort" ||
            identifier == "Address" { // Warning ! DNDArrayController is used in Query.xib AND in OSILocations.xib
            parameterAssertion(rowIndex >= 0 && rowIndex < self.arranged.count,
                               "rowIndex >= 0 && rowIndex < [[self arrangedObjects] count]",
                               in: #selector(tableView(_:willDisplayCell:for:row:)), object: self)

            if plainAddressColor == nil { plainAddressColor = (aCell as? NSTextFieldCell)?.textColor }

            // The table draws every row of the column with one cell, which
            // keeps the last colour it was given: each row sets its own, and
            // a row that was not verified, or whose node answered, gets the
            // colour of the nib back, not the one of the row drawn before it.
            let color: NSColor?
            switch verificationState(atRow: rowIndex)?.tint ?? .plain {
            case .plain: color = plainAddressColor
            case .pending: color = NSColor.secondaryLabelColor
            case .warning: color = NSColor.orange
            case .error: color = NSColor.red
            }
            if let color {
                // [aCell setTextColor:], sent whatever the cell's class, as before.
                let setTextColor = #selector(setter: NSTextFieldCell.textColor)
                _ = (aCell as? NSObject)?.perform(setTextColor, with: color)
            }
        } else if identifier == "AETitle", listenerAETitleForWarnings != nil, let cell = aCell as? NSTextFieldCell {
            let clashes = aeTitleClashes
            if clashes != drawnAETitleClashes {
                drawnAETitleClashes = clashes
                // Other rows may warn of something else now: drawn again
                // once this pass is over.
                DispatchQueue.main.async { [weak self] in self?.tableViewOutlet?.needsDisplay = true }
            }
            if plainAETitleColor == nil { plainAETitleColor = cell.textColor }
            let warns = rowIndex >= 0 && rowIndex < clashes.count && !clashes[rowIndex].isEmpty
            // Each row sets its own colour: the cell keeps the last one it was given.
            if let color = warns ? NSColor.orange : plainAETitleColor { cell.textColor = color }
        }
    }

    /// What a row says of the verification of its node: under way, answered,
    /// or why it failed; then what it warns of its AE title. The empty text,
    /// which shows no tooltip, for a row that was not verified and warns of
    /// nothing.
    @objc(tableView:toolTipForCell:rect:tableColumn:row:mouseLocation:)
    public func tableView(_ aTableView: NSTableView?, toolTipFor aCell: NSCell?, rect: NSRectPointer?, tableColumn aTableColumn: NSTableColumn?,
                          row rowIndex: Int, mouseLocation: NSPoint) -> String {
        let warning = aeTitleClash(atRow: rowIndex).text { NSLocalizedString($0, comment: "") }
        guard let shown = verification(atRow: rowIndex) else { return warning }
        let said = shown.state.textKey.map { NSLocalizedString($0, comment: "") } ?? shown.reason
        return [said, warning].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public override func awakeFromNib() {
        // register for drag and drop
        assumeMainActor(self) { $0.tableViewOutlet?.registerForDraggedTypes([movedRowsType]) }
        super.awakeFromNib()
    }

    // -tableView:writeRows:toPasteboard: stays in Objective-C, in
    // DNDArrayController+CAPI.m: NSObject (NSTableViewDataSourceDeprecated)
    // declares it deprecated since macOS 10.4, which Swift makes unavailable,
    // so a Swift class can neither override it nor reuse its selector.

    @objc(tableView:validateDrop:proposedRow:proposedDropOperation:)
    public func tableView(_ tv: NSTableView?, validateDrop info: NSDraggingInfo?, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        if _authView != nil {
            if isLockedByAuthView {
                return []
            }
        }

        var dragOp: NSDragOperation = .copy

        // if drag source is self, it's a move
        if (info?.draggingSource as AnyObject?) === tableViewOutlet {
            dragOp = .move
        }
        // we want to put the object at, not over,
        // the current row (contrast NSTableViewDropOn)
        tv?.setDropRow(row, dropOperation: .above)

        return dragOp
    }

    @objc(tableView:shouldEditTableColumn:row:)
    public func tableView(_ aTableView: NSTableView?, shouldEdit aTableColumn: NSTableColumn?, row rowIndex: Int) -> Bool {
        if _authView != nil {
            if isLockedByAuthView { return false }
        }

        return true
    }

    @objc(tableView:didClickTableColumn:)
    public func tableView(_ tb: NSTableView?, didClick tableColumn: NSTableColumn?) {
        if _authView != nil {
            if isLockedByAuthView { return }
        }

        self.sortDescriptors = tb?.sortDescriptors ?? []
        self.rearrangeObjects()

        let a = self.arranged.copy() as! NSArray

        self.remove(contentsOf: self.arranged as! [Any])
        self.add(contentsOf: a as! [Any])
    }

    @objc(tableView:acceptDrop:row:dropOperation:)
    public func tableView(_ tv: NSTableView?, acceptDrop info: NSDraggingInfo?, row: Int, dropOperation op: NSTableView.DropOperation) -> Bool {
        if _authView != nil {
            if isLockedByAuthView {
                return false
            }
        }

        var row = row
        if row < 0 {
            row = 0
        }

        // if drag source is self, it's a move
        if (info?.draggingSource as AnyObject?) === tableViewOutlet {

            self.sortDescriptors = []

            let rows = info?.draggingPasteboard.propertyList(forType: movedRowsType) as? NSArray
            var indexSet = self.indexSet(fromRows: rows)

            self.moveObjectsInArrangedObjects(fromIndexes: indexSet, toIndex: UInt32(truncatingIfNeeded: row))

            // set selected rows to those that were just moved
            // Need to work out what moved where to determine proper selection...
            let rowsAbove = self.rowsAbove(Int32(truncatingIfNeeded: row), in: indexSet)

            let range = NSMakeRange(row - Int(rowsAbove), indexSet.count)
            indexSet = NSIndexSet(indexesIn: range)
            _ = self.setSelectionIndexes(indexSet as IndexSet)

            return true
        }
        return false
    }

    @objc(moveObjectsInArrangedObjectsFromIndexes:toIndex:)
    public func moveObjectsInArrangedObjects(fromIndexes indexSet: NSIndexSet?, toIndex insertIndex: UInt32) {
        // With a nil set the former loop never ended ([nil lastIndex] and
        // [nil indexLessThanIndex:] are 0): nothing moves.
        guard let indexSet else { return }

        let objects = self.arranged
        var index: Int = indexSet.lastIndex
        var insertIndex = insertIndex

        var aboveInsertIndexCount: Int32 = 0
        var object: Any
        var removeIndex: Int32

        while NSNotFound != index {
            if index >= Int(insertIndex) {
                removeIndex = Int32(truncatingIfNeeded: index + Int(aboveInsertIndexCount))
                aboveInsertIndexCount += 1
            } else {
                removeIndex = Int32(truncatingIfNeeded: index)
                insertIndex &-= 1
            }
            object = objects.object(at: Int(removeIndex))
            self.remove(atArrangedObjectIndex: Int(removeIndex))
            self.insert(object, atArrangedObjectIndex: Int(insertIndex))

            tableViewOutlet?.selectRowIndexes(NSIndexSet(index: Int(insertIndex)) as IndexSet, byExtendingSelection: false)

            index = indexSet.indexLessThanIndex(index)
        }
    }

    @objc(indexSetFromRows:)
    public func indexSet(fromRows rows: NSArray?) -> NSIndexSet {
        let indexSet = NSMutableIndexSet()
        for idx in rows ?? NSArray() {
            indexSet.add(Int(objcIntValue(idx)))
        }
        return indexSet
    }

    @objc(rowsAboveRow:inIndexSet:)
    public func rowsAbove(_ row: Int32, in indexSet: NSIndexSet?) -> Int32 {
        // With a nil set the former loop never ended ([nil indexGreaterThanIndex:]
        // is 0): no rows.
        guard let indexSet else { return 0 }
        var currentIndex: Int = indexSet.firstIndex
        var i: Int = 0
        while currentIndex != NSNotFound {
            if currentIndex < Int(row) { i += 1 }
            currentIndex = indexSet.indexGreaterThanIndex(currentIndex)
        }
        return Int32(truncatingIfNeeded: i)
    }
}
