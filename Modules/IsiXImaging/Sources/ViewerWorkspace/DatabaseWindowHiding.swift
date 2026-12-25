//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Whether the database window is out of the way while 2D viewers are open.
///
/// The app tells it, once things settle, which viewers are on screen and how
/// the window is, and does what it answers. One decision is taken for a whole
/// reading, from the first viewer to the last: the window hidden then stays
/// so through every change of series or number of windows, and a window the
/// user brought back stays too. Viewers that all gave way to others at once
/// are another reading.
///
/// Only a window hidden by this rule is ever brought back by it.
public struct DatabaseWindowHiding<Viewer: Hashable> {

    /// How the database window is.
    public enum Window: Sendable {
        case shown
        /// Ordered out, by the app or by the user.
        case hidden
        case miniaturized
        /// In a space of its own, which hiding it would leave empty.
        case fullScreen
        /// A sheet waits for the user in it: the decision waits as well.
        case asking
    }

    /// What the app does to the window.
    public enum Step: Sendable {
        case none, hide, show
    }

    /// The window is hidden because of this rule.
    public private(set) var hidWindow = false

    /// The viewers of the reading the decision was taken for.
    private var reading: Set<Viewer> = []

    public init() {}

    /// `viewers` are the 2D viewers on screen, and `hides` the preference.
    public mutating func settle(viewers: Set<Viewer>, hides: Bool, window: Window) -> Step {
        guard hides, !viewers.isEmpty else {
            reading = []
            guard hidWindow else { return .none }
            hidWindow = false
            return window == .hidden ? .show : .none
        }

        if hidWindow, window != .hidden {
            // A sheet brings out the window it is put on: that one goes again
            // once answered. Otherwise the user showed it, and it is theirs.
            if window == .asking { reading = [] }
            hidWindow = false
        }

        let continues = !reading.isDisjoint(with: viewers)
        if !continues, window == .asking { return .none }
        reading = viewers
        guard !continues, window == .shown else { return .none }
        hidWindow = true
        return .hide
    }
}
