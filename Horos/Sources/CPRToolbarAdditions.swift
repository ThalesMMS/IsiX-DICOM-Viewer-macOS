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
import IsiXPreferences

/// The items the curved MPR toolbar gained after users had saved theirs.
///
/// A toolbar the user arranged is kept as arranged, and an item that did not
/// exist then is not in it: the tool would be there for a new user and
/// nowhere for the others. Each addition is put into a saved toolbar once,
/// beside the item it goes with; removed afterwards, it stays removed.
@MainActor
enum CPRToolbarAdditions {
    static func insertOnce(into toolbar: NSToolbar?, store: any PreferenceStore) {
        guard let toolbar else { return }
        let additions: [(key: PreferenceKey<Bool>, items: [String], after: String)] = [
            (ReconstructionPreferences.cprToolbarStenosisInserted, ["tbStenosis"], "tbPathAssistant"),
            (ReconstructionPreferences.cprToolbarPathsInserted, [CurvedPathLibrary.pathsItem, CurvedPathLibrary.coronaryMIPItem], "tbStenosis"),
        ]
        for addition in additions where !store[addition.key] {
            store.set(true, for: addition.key)
            var index = toolbar.items.firstIndex { $0.itemIdentifier.rawValue == addition.after }.map { $0 + 1 } ?? toolbar.items.count
            for item in addition.items where !toolbar.items.contains(where: { $0.itemIdentifier.rawValue == item }) {
                toolbar.insertItem(withItemIdentifier: NSToolbarItem.Identifier(item), at: index)
                index += 1
            }
        }
    }
}

/// The axis and cursor buttons share their icon selection during initial
/// configuration and after a visibility change.
extension CPRController {
    func configureVisibilityButton(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier.rawValue {
        case "AxisShowHide":
            item.label = NSLocalizedString("Axis", comment: "")
            item.action = #selector(toogleAxisVisibility(_:))
        case "CPRAxisShowHide":
            item.label = NSLocalizedString("CPR Axis", comment: "")
            item.action = #selector(toogleCPRAxisVisibility(_:))
        case "MousePositionShowHide":
            item.label = NSLocalizedString("Mouse Position", comment: "")
            item.action = #selector(toogleMousePositionVisibility(_:))
        default:
            return false
        }
        item.paletteLabel = item.label
        item.target = self
        updateVisibilityImage(item)
        return true
    }

    func updateVisibilityImage(_ item: NSToolbarItem) {
        switch item.itemIdentifier.rawValue {
        case "AxisShowHide":
            let selected = selectedViewOnlyMPRView(true) as? CPRMPRDCMView
            item.image = NSImage(named: selected?.displayCrossLines == true ? "MPRAxisShow" : "MPRAxisHide")
        case "CPRAxisShowHide":
            item.image = NSImage(named: cprView?.displayCrossLines == true ? "MPRAxisShow" : "MPRAxisHide")
        case "MousePositionShowHide":
            item.image = NSImage(named: displayMousePosition ? "MPRMousePositionShow" : "MPRMousePositionHide")
        default:
            break
        }
    }

    @objc(toogleCPRAxisVisibility:)
    private dynamic func toogleCPRAxisVisibility(_ sender: Any!) {
        cprView?.displayCrossLines.toggle()
        let sections = [topTransverseView, middleTransverseView, bottomTransverseView]
        for section in sections { section?.displayCrossLines.toggle() }
        cprView?.needsDisplay = true
        for section in sections { section?.needsDisplay = true }
        updateToolbarItems()
    }

    @objc(toogleAxisVisibility:)
    public dynamic func toogleAxisVisibility(_ sender: Any!) {
        let planes = [mprView1, mprView2, mprView3]
        if NSApplication.shared.currentEvent?.modifierFlags.contains(.shift) == true {
            (selectedViewOnlyMPRView(true) as? CPRMPRDCMView)?.displayCrossLines.toggle()
        } else {
            for plane in planes { plane?.displayCrossLines.toggle() }
        }
        for plane in planes { plane?.needsDisplay = true }
        updateToolbarItems()
    }

    @objc(toogleMousePositionVisibility:)
    private dynamic func toogleMousePositionVisibility(_ sender: Any!) {
        displayMousePosition.toggle()
        if displayMousePosition && selectedView()?.displayCrossLines != true {
            toogleAxisVisibility(sender)
        }
        for plane in [mprView1, mprView2, mprView3] { plane?.needsDisplay = true }
        cprView?.needsDisplay = true
        updateToolbarItems()
    }
}
