//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics

/// What each screen is for: the one the database window opens on, and those
/// the 2D viewers use. The two choices are independent.
///
/// A screen is named by the lasting identity of its display, never by the
/// number the system gives it for a session. A choice names a screen that may
/// be disconnected: what is shown meanwhile is worked out from the screens
/// `connected`, and the choice itself stays for when the screen comes back.
public struct ScreenRoles: Equatable, Sendable {

    /// The screen chosen for the database window; nil while none is known.
    public private(set) var database: String?

    /// The connected screens the viewers do not use.
    public private(set) var excluded: Set<String>

    /// The former preference that kept the viewers off whatever screen the
    /// database window was on. It is turned into an excluded screen as soon as
    /// there is a second screen, and until then it waits: with one screen it
    /// says nothing yet.
    public private(set) var reservesDatabaseScreen: Bool

    public init(database: String?, excluded: Set<String>, reservesDatabaseScreen: Bool) {
        self.database = database
        self.excluded = excluded
        self.reservesDatabaseScreen = reservesDatabaseScreen
    }

    // MARK: - What the screens connected are used for

    /// The screen the database window belongs on now: the one chosen, or, while
    /// that one is away, the one the window is on.
    public func databaseScreen(connected: [String], windowOn: String?) -> String? {
        if let database, connected.contains(database) { return database }
        return windowOn.flatMap { connected.contains($0) ? $0 : nil }
    }

    /// The screens the viewers use now, in the order of `connected`: never
    /// none, so that a viewer always has a screen to open on.
    public func viewerScreens(connected: [String], windowOn: String?) -> [String] {
        var used = connected.filter { !excluded.contains($0) }
        if reservesDatabaseScreen, used.count > 1, let database = databaseScreen(connected: connected, windowOn: windowOn) {
            used.removeAll { $0 == database }
        }
        return used.isEmpty ? connected : used
    }

    /// Whether the viewers may stop using `screen`: another one is left.
    public func mayExclude(_ screen: String, connected: [String], windowOn: String?) -> Bool {
        viewerScreens(connected: connected, windowOn: windowOn).contains { $0 != screen }
    }

    /// Whether using the database's screen last means anything: the viewers
    /// use that screen and another one.
    public func offersDatabaseScreenLast(connected: [String], windowOn: String?) -> Bool {
        let used = viewerScreens(connected: connected, windowOn: windowOn)
        guard used.count > 1, let database = databaseScreen(connected: connected, windowOn: windowOn) else { return false }
        return used.contains(database)
    }

    /// The screens `windows` viewers are arranged on: with `databaseLast` and
    /// fewer viewers than screens, the database's screen is left free.
    public func arrangementScreens(connected: [String], windowOn: String?, windows: Int, databaseLast: Bool) -> [String] {
        let used = viewerScreens(connected: connected, windowOn: windowOn)
        guard databaseLast, windows < used.count,
              let database = databaseScreen(connected: connected, windowOn: windowOn) else { return used }
        let others = used.filter { $0 != database }
        return others.isEmpty ? used : others
    }

    // MARK: - What the user chooses

    /// The database window goes to `screen`, and to no other.
    public mutating func chooseDatabase(_ screen: String, connected: [String], windowOn: String?) {
        // The former reserve follows the window: it is settled on the screen
        // it is on before the window goes, so the viewers keep theirs.
        settleReserve(connected: connected, windowOn: windowOn)
        database = screen
    }

    /// The viewers use `screen`, or stop using it. False, with nothing
    /// changed, when it is the last one they have.
    @discardableResult
    public mutating func setViewers(_ used: Bool, on screen: String, connected: [String], windowOn: String?) -> Bool {
        guard connected.contains(screen) else { return false }
        var screens = Set(viewerScreens(connected: connected, windowOn: windowOn))
        if used { screens.insert(screen) } else { screens.remove(screen) }
        guard !screens.isEmpty else { return false }
        excluded = Set(connected).subtracting(screens)
        if connected.count > 1 { reservesDatabaseScreen = false }
        return true
    }

    // MARK: - What happens to the screens and the window

    /// The user moved the database window to `screen`: the choice goes with
    /// it. While the chosen screen is away the window is only a guest where it
    /// is, and moving it changes nothing.
    public mutating func windowMoved(to screen: String, connected: [String]) {
        guard connected.contains(screen), database.map(connected.contains) ?? true else { return }
        chooseDatabase(screen, connected: connected, windowOn: database)
    }

    /// The choices of an earlier version, taken from where the database window
    /// was: `windowOn` is the screen of its saved frame, nil when that screen
    /// is not connected.
    public mutating func adopt(connected: [String], windowOn: String?) {
        if database == nil, let windowOn, connected.contains(windowOn) { database = windowOn }
        settleReserve(connected: connected, windowOn: windowOn)
    }

    private mutating func settleReserve(connected: [String], windowOn: String?) {
        guard reservesDatabaseScreen, connected.count > 1,
              databaseScreen(connected: connected, windowOn: windowOn) != nil else { return }
        excluded = Set(connected).subtracting(viewerScreens(connected: connected, windowOn: windowOn))
        reservesDatabaseScreen = false
    }

    // MARK: - Frames

    /// The index of the screen of `frames` that holds the most of `window`;
    /// nil when it is on none of them.
    public static func screen(holding window: CGRect, among frames: [CGRect]) -> Int? {
        func area(_ frame: CGRect) -> CGFloat {
            let common = frame.intersection(window)
            return common.isNull ? 0 : common.width * common.height
        }
        guard let best = frames.indices.max(by: { area(frames[$0]) < area(frames[$1]) }), area(frames[best]) > 0 else { return nil }
        return best
    }

    /// `window` as it is kept for the return of its screen, from the corner of
    /// that screen: the screen may come back at another place.
    public static func offset(of window: CGRect, in screen: CGRect) -> CGRect {
        window.offsetBy(dx: -screen.minX, dy: -screen.minY)
    }

    /// The frame `offset` wrote, on the screen where it is now.
    public static func frame(at offset: CGRect, in screen: CGRect) -> CGRect {
        offset.offsetBy(dx: screen.minX, dy: screen.minY)
    }
}
