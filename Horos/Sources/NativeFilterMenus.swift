//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit

/// Menu items for the filters the app provides itself. A plugin bundle declares its items in its
/// Info.plist, and `+[PluginManager setMenus::::]` makes them; T1 Fit Map, T2 Fit Map and ROI Enhancement
/// have no bundle, so they were registered and never reachable from a menu.
@objc(HorosNativeFilterMenus)
public final class NativeFilterMenus: NSObject {
    /// Each native filter: its menu title, the class registered under that title, and whether its
    /// historical bundle was a ROI tool (`roiTool`) rather than an image filter (`imageFilter`).
    private static let filters: [(title: String, className: String, roiTool: Bool)] = [
        ("T1 Fit Map", "IsiXT1FitMapFilter", false),
        ("T2 Fit Map", "T2FitMapFilter", false),
        ("ROI Enhancement", "ROIEnhancementFilter", true),
    ]

    /// Adds an item for each native filter that `plugins` holds under its title, to the image filters or
    /// the ROI tools menu, unless that menu already has an item of the title, at any depth. A compatible
    /// bundle that declares the title has its own item, and its filter is the one registered. The item
    /// sends -executeFilter: to the first responder - the viewer - as a bundle's item does. Returns the
    /// items added.
    @discardableResult
    @objc(addItemsForPlugins:filtersMenu:roisMenu:)
    public static func addItems(for plugins: NSDictionary, filtersMenu: NSMenu, roisMenu: NSMenu) -> [NSMenuItem] {
        var added: [NSMenuItem] = []
        for filter in filters {
            guard let registered = plugins[filter.title] as AnyObject?,
                  NSStringFromClass(type(of: registered)) == filter.className else { continue }
            let menu = filter.roiTool ? roisMenu : filtersMenu
            guard !contains(menu, title: filter.title) else { continue }
            let item = NSMenuItem(title: filter.title, action: NSSelectorFromString("executeFilter:"), keyEquivalent: "")
            item.target = nil
            // The viewer finds the filter by the item's title, which stays the
            // name it is registered under; what the menu shows is the name in
            // the user's language, when it has one, as the item's attributed
            // title. Setting that one sets the title too, which is put back.
            let shown = shownTitle(of: filter.title)
            if shown != filter.title {
                item.attributedTitle = NSAttributedString(string: shown)
                item.title = filter.title
            }
            menu.addItem(item)
            added.append(item)
        }
        return added
    }

    /// The name the menu shows for the filter registered as `title`: ROI
    /// Enhancement as its chart window is titled; the others have no other
    /// name.
    private static func shownTitle(of title: String) -> String {
        title == "ROI Enhancement"
            ? NSLocalizedString("ROI Enhancement", comment: "Title of the chart of ROI values over the phases of a 4D series, and of its alerts")
            : title
    }

    private static func contains(_ menu: NSMenu, title: String) -> Bool {
        menu.items.contains { $0.title == title || ($0.submenu.map { contains($0, title: title) } ?? false) }
    }
}
