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
import IsiXImaging
import IsiXPreferences

/// The roles of the screens (IsiXImaging's ScreenRoles) as the preferences
/// keep them, for the screens connected now. Made for one question or one
/// change: it keeps nothing.
///
/// The screens the viewers do not use stay where the plugin SDK has them,
/// behind the methods of NSUserDefaults that read and write them.
@MainActor struct ScreenRolesStore {
    /// A screen connected now, by the lasting identity of its display.
    struct Connected: Equatable {
        let id: String
        let screen: NSScreen
        let frame: NSRect

        static func == (first: Connected, second: Connected) -> Bool {
            first.id == second.id && first.frame == second.frame
        }
    }

    let preferences: UserDefaults
    let connected: [Connected]

    /// The screen the database window is on; nil without a window, or for one
    /// that is on no screen.
    let windowOn: String?

    init(preferences: UserDefaults, databaseWindow: NSWindow?) {
        self.preferences = preferences
        connected = Self.connectedScreens()
        windowOn = databaseWindow.flatMap { [connected] window in
            ScreenRoles.screen(holding: window.frame, among: connected.map(\.frame)).map { connected[$0].id }
        }
    }

    static func connectedScreens() -> [Connected] {
        NSScreen.screens.map { Connected(id: $0.displayIdentity, screen: $0, frame: $0.frame) }
    }

    /// The identities of the screens connected, in the system's order.
    var ids: [String] { connected.map(\.id) }

    func screen(_ id: String?) -> NSScreen? {
        connected.first { $0.id == id }?.screen
    }

    // MARK: - Reading and writing

    var roles: ScreenRoles {
        // Asked first: it converts what an earlier version stored, the former
        // reserve among it.
        let used = preferences.screensUsedForViewers() as? [NSScreen] ?? []
        let excluded = connected.filter { entry in !used.contains { $0.isEqual(entry.screen) } }.map(\.id)
        return ScreenRoles(database: preferences[ViewerPreferences.databaseScreen], excluded: Set(excluded),
                           reservesDatabaseScreen: preferences[ViewerPreferences.reserveScreenForDB])
    }

    /// Writes what differs from `former`. Screens that are away keep what is
    /// stored of them.
    func store(_ roles: ScreenRoles, replacing former: ScreenRoles) {
        if roles.database != former.database {
            preferences.set(roles.database, for: ViewerPreferences.databaseScreen)
        }
        for entry in connected where roles.excluded.contains(entry.id) != former.excluded.contains(entry.id) {
            preferences.screen(entry.screen, setIsUsedForViewers: !roles.excluded.contains(entry.id))
        }
        if roles.reservesDatabaseScreen != former.reservesDatabaseScreen {
            preferences.set(roles.reservesDatabaseScreen, for: ViewerPreferences.reserveScreenForDB)
        }
    }

    // MARK: - What the screens are used for now

    /// The screens the viewers use, never none while one is connected.
    func viewerScreens() -> [NSScreen] {
        roles.viewerScreens(connected: ids, windowOn: windowOn).compactMap { screen($0) }
    }

    /// The screen of the database window: the one chosen, or, while it is away,
    /// the one the window is on.
    func databaseScreen() -> NSScreen? {
        screen(roles.databaseScreen(connected: ids, windowOn: windowOn))
    }

    /// The database window's screen when the viewers leave it alone; nil when
    /// they use it too.
    func reservedDatabaseScreen() -> NSScreen? {
        let roles = self.roles
        guard let database = roles.databaseScreen(connected: ids, windowOn: windowOn),
              !roles.viewerScreens(connected: ids, windowOn: windowOn).contains(database) else { return nil }
        return screen(database)
    }

    /// The screens `windows` viewers are arranged on.
    func arrangementScreens(windows: Int) -> [NSScreen] {
        roles.arrangementScreens(connected: ids, windowOn: windowOn, windows: windows,
                                 databaseLast: preferences[ViewerPreferences.usesDatabaseScreenLast]).compactMap { screen($0) }
    }
}
