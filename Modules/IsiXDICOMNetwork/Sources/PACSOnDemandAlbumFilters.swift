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
import IsiXPreferences

/// The saved PACS On-Demand filters of the smart albums, kept in step with
/// the albums: the database window says here that a smart album of a local
/// database was deleted or renamed, and its filter goes or is renamed with it
/// (`PACSOnDemandAlbumTable.following`).
///
/// The settings that edit the filters hold them in rows while they are shown
/// and save the rows when they are left, which would bring back a filter that
/// was removed meanwhile. So each change is announced, on the thread that
/// makes it: before it, for the rows to be saved, and after it, for them to be
/// read again.
public struct PACSOnDemandAlbumFilters: Sendable {
    /// Posted before the saved filters follow an album: who holds them
    /// unsaved saves them now.
    public static let willFollowAlbum = Notification.Name("IsiXPACSOnDemandAlbumFiltersWillFollowAlbum")
    /// Posted after the saved filters followed an album, changed or not: who
    /// shows them reads them again.
    public static let didFollowAlbum = Notification.Name("IsiXPACSOnDemandAlbumFiltersDidFollowAlbum")

    private let preferences: any PreferenceStore

    public init(preferences: any PreferenceStore) {
        self.preferences = preferences
    }

    /// An album was deleted. Answers whether a saved filter went with it.
    @discardableResult
    public func albumDeleted(named name: String?, isSmart: Bool, announcingIn center: NotificationCenter = .default) -> Bool {
        follow(PACSOnDemandAlbumTable.AlbumChange.deletion(ofAlbumNamed: name, isSmart: isSmart), announcingIn: center)
    }

    /// An album that was named `former` was edited and is named `name` now.
    /// Answers whether a saved filter was renamed or removed.
    @discardableResult
    public func albumRenamed(from former: String?, isSmart: Bool, to name: String?,
                             announcingIn center: NotificationCenter = .default) -> Bool {
        follow(PACSOnDemandAlbumTable.AlbumChange.renaming(ofAlbumNamed: former, isSmart: isSmart, to: name), announcingIn: center)
    }

    /// Makes the saved filters follow `change`, and writes them only when
    /// they differ. Filters that cannot be read as a list are left alone.
    private func follow(_ change: PACSOnDemandAlbumTable.AlbumChange?, announcingIn center: NotificationCenter) -> Bool {
        guard let change else { return false }
        center.post(name: Self.willFollowAlbum, object: nil)
        defer { center.post(name: Self.didFollowAlbum, object: nil) }

        let key = WebPortalPreferences.smartAlbumStudiesDICOMNodes
        guard let saved = preferences[key] else { return false }
        let entries = PACSOnDemandAlbumTable.following(change, entries: saved, name: Self.albumName, renamed: Self.renamed)
        guard entries != saved else { return false }
        preferences.set(entries, for: key)
        return true
    }

    /// The album a saved filter names; none for an entry that is not a filter.
    private static func albumName(_ entry: PropertyListValue) -> String? {
        guard case .dictionary(let filter) = entry else { return nil }
        return filter["name"]?.stringValue
    }

    /// The saved filter, naming `name`.
    private static func renamed(_ entry: PropertyListValue, _ name: String) -> PropertyListValue {
        guard case .dictionary(var filter) = entry else { return entry }
        filter["name"] = .string(name)
        return .dictionary(filter)
    }
}
