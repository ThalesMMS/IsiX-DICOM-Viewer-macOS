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

/// Keeps the database window on the screen chosen for it: at launch, when it
/// is shown, when the screens change and when the choice does. Only that
/// window: the others stay where they are.
///
/// While the chosen screen is away the window is on another one, and comes
/// back to its place when the screen does, in this launch or in a later one.
/// A window the user moves to another screen takes the choice with it.
@MainActor final class DatabaseWindowKeeper {
    private let processGraph: ProcessGraph
    private weak var window: NSWindow?

    /// The screens as they were when the window was last placed. While they
    /// are others the system is moving the windows, not the user.
    private var placedFor: [ScreenRolesStore.Connected] = []

    /// Where the window is on the chosen screen, from the corner of its
    /// visible frame.
    private var place: NSRect?

    /// The frame an earlier version saved on a screen that is not connected,
    /// while no screen is chosen yet: the one it is on, once back, is the choice.
    private var frameAway: NSRect?

    private var observers: [any NSObjectProtocol] = []
    private var hiding: DatabaseWindowDuringReading?

    /// Made by the process graph, one per process.
    nonisolated init(processGraph: ProcessGraph) {
        self.processGraph = processGraph
    }

    private var preferences: UserDefaults { processGraph.preferences }

    /// The roles of the screens, with the database window where it is now.
    var screens: ScreenRolesStore {
        ScreenRolesStore(preferences: preferences, databaseWindow: window)
    }

    // MARK: - Launch and quitting

    /// Places the window at launch, `savedFrame` being its frame when the
    /// application last quit, and starts following it.
    func start(_ window: NSWindow, savedFrame: NSRect) {
        self.window = window
        let screens = self.screens
        placedFor = screens.connected
        let former = screens.roles
        var roles = former
        let kept = preferences[ViewerPreferences.databaseScreenPlace].map(NSRectFromString).flatMap { $0.isEmpty ? nil : $0 }

        if roles.database == nil {
            let last = kept ?? savedFrame
            var on = Self.id(of: last, in: screens.connected)
            // While the screen of the frame is away, the window is where the user last had it.
            DatabaseWindowPlacement.restore(window, savedFrame: on == nil && !savedFrame.isEmpty ? savedFrame : last)
            // Nothing saved: the first launch, whose window goes to the main screen.
            if on == nil, last.isEmpty { on = Self.id(of: window.frame, in: screens.connected) }
            if on == nil { frameAway = last }
            roles.adopt(connected: screens.ids, windowOn: on)
        } else {
            place = kept
            DatabaseWindowPlacement.restore(window, savedFrame: savedFrame)
            roles.adopt(connected: screens.ids, windowOn: nil)
        }
        screens.store(roles, replacing: former)
        returnToChosenScreen()
        notePlace()

        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            observe(name, of: window) { $0.windowChanged() }
        }
        observe(NSWindow.didExitFullScreenNotification, of: window) { $0.returnToChosenScreen() }
        hiding = DatabaseWindowDuringReading(processGraph: processGraph, window: window, keeper: self)
    }

    private func observe(_ name: Notification.Name, of window: NSWindow, _ respond: @escaping @MainActor (DatabaseWindowKeeper) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { if let self { respond(self) } }
        })
    }

    /// The place of the window, kept for the next launch: `frame` is the one
    /// it has out of full screen.
    func save(frame: NSRect) {
        let screens = self.screens
        if let database = screens.roles.database {
            if Self.id(of: frame, in: screens.connected) == database, let screen = screens.screen(database) {
                place = ScreenRoles.offset(of: frame, in: screen.visibleFrame)
            }
            // A screen that is away keeps the place the window had on it.
            preferences.set(place.map(NSStringFromRect), for: ViewerPreferences.databaseScreenPlace)
        } else if let frameAway {
            preferences.set(NSStringFromRect(frameAway), for: ViewerPreferences.databaseScreenPlace)
        }
    }

    // MARK: - Showing and moving

    /// Before the window is shown: on its screen, within reach and out of the Dock.
    func placeForShowing() {
        guard let window else { return }
        returnToChosenScreen()
        DatabaseWindowPlacement.restore(window, savedFrame: window.frame)
        if window.isMiniaturized { window.deminiaturize(nil) }
    }

    /// The user gave the database `screen`: the window goes there now.
    func choose(_ screen: String) {
        let screens = self.screens
        let former = screens.roles
        var roles = former
        roles.chooseDatabase(screen, connected: screens.ids, windowOn: screens.windowOn)
        frameAway = nil
        if former.database != screen { place = nil }
        screens.store(roles, replacing: former)
        returnToChosenScreen()
        notePlace()
    }

    /// The viewers use `screen`, or stop using it, unless it is their last one.
    func setViewers(_ used: Bool, on screen: String) {
        let screens = self.screens
        let former = screens.roles
        var roles = former
        roles.setViewers(used, on: screen, connected: screens.ids, windowOn: screens.windowOn)
        screens.store(roles, replacing: former)
    }

    /// The screens changed, and the windows left off them were brought back.
    func screensChanged() {
        let screens = self.screens
        placedFor = screens.connected
        let former = screens.roles
        var roles = former
        let back = roles.database == nil ? frameAway.flatMap { Self.id(of: $0, in: screens.connected) } : nil
        roles.adopt(connected: screens.ids, windowOn: back)
        if back != nil, let window, let frameAway {
            self.frameAway = nil
            DatabaseWindowPlacement.restore(window, savedFrame: frameAway)
        }
        screens.store(roles, replacing: former)
        returnToChosenScreen()
    }

    /// Moves the window to the chosen screen, when that one is connected and
    /// the window is on another: to the place it had there, or to the one it
    /// has where it is. A window in full screen goes once it leaves it.
    private func returnToChosenScreen() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let screens = self.screens
        guard let database = screens.roles.database, database != screens.windowOn, let target = screens.screen(database) else { return }
        let from = screens.screen(screens.windowOn)?.visibleFrame ?? target.visibleFrame
        let frame = ScreenRoles.frame(at: place ?? ScreenRoles.offset(of: window.frame, in: from), in: target.visibleFrame)
        window.setFrame(DatabaseWindowPlacement.recoveredFrame(frame, visibleFrames: [NSValue(rect: target.visibleFrame)],
                                                               minimumSize: window.minSize), display: true)
    }

    /// The window moved or changed size.
    private func windowChanged() {
        guard let window, !window.styleMask.contains(.fullScreen), ScreenRolesStore.connectedScreens() == placedFor else { return }
        let screens = self.screens
        // Moving the window on the only screen there is chooses nothing while the screen it was saved on is awaited.
        if frameAway != nil, screens.connected.count == 1 { return }
        if let on = screens.windowOn {
            let former = screens.roles
            var roles = former
            roles.windowMoved(to: on, connected: screens.ids)
            if roles != former {
                frameAway = nil
                screens.store(roles, replacing: former)
            }
        }
        notePlace()
    }

    private func notePlace() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let screens = self.screens
        guard let on = screens.windowOn, on == screens.roles.database, let screen = screens.screen(on) else { return }
        place = ScreenRoles.offset(of: window.frame, in: screen.visibleFrame)
    }

    private static func id(of frame: NSRect, in connected: [ScreenRolesStore.Connected]) -> String? {
        ScreenRoles.screen(holding: frame, among: connected.map(\.frame)).map { connected[$0].id }
    }
}
