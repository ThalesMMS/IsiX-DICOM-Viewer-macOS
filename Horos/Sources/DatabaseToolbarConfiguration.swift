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

/// The items of a database toolbar saved before the filters became one item.
enum DatabaseToolbarConfiguration {
    static let filters = "DatabaseFilters"
    /// The time interval and the modality, each an item of its own.
    static let separateFilters = ["TimeInterval", "ModalityFilter"]

    private static let items = "TB Item Identifiers", defaultItems = "TB Default Item Identifiers"

    /// The saved items with the filters in the place of the first of the two,
    /// if the toolbar had any.
    static func updated(_ saved: [String]) -> [String] {
        var result: [String] = []
        for identifier in saved {
            guard separateFilters.contains(identifier) else {
                result.append(identifier)
                continue
            }
            if !result.contains(filters), !saved.contains(filters) { result.append(filters) }
        }
        return result
    }

    /// Updates what AppKit saved for the toolbar, before the toolbar reads it.
    static func update(toolbar identifier: String, defaults: [String], in preferences: UserDefaults) {
        let key = "NSToolbar Configuration \(identifier)"
        guard var saved = preferences.dictionary(forKey: key), let current = saved[items] as? [String] else { return }
        let wanted = updated(current)
        guard wanted != current else { return }
        saved[items] = wanted
        saved[defaultItems] = defaults
        preferences.set(saved, forKey: key)
    }
}
