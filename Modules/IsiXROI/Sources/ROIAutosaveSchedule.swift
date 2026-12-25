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

/// When the ROIs of a series on screen are saved while it stays open, so that
/// an application that dies takes at most the last moments of the work.
///
/// Nothing is saved without an edit. After one, the save waits for the user to
/// pause, and for a while since the save before; an edit that never pauses is
/// saved all the same after `longest`. It never falls in a drag. Once the
/// application is left there is nothing to wait for but the end of a drag, and
/// a series whose ROIs can only be written all at once is saved only then.
///
/// The times are seconds of any clock that does not go back.
public struct ROIAutosaveSchedule: Sendable {
    /// The pause after an edit that lets a save start.
    public static let pause: TimeInterval = 5
    /// The least time between the starts of two saves.
    public static let interval: TimeInterval = 30
    /// How long edits without a pause between them wait.
    public static let longest: TimeInterval = 120
    /// How long to wait for a drag to end.
    public static let dragCheck: TimeInterval = 1

    public enum Decision: Equatable, Sendable {
        /// There is nothing to save, or it is saved when the application is left.
        case nothing
        /// To be asked again after so many seconds.
        case wait(TimeInterval)
        case save
    }

    private var firstEdit: TimeInterval?
    private var lastEdit: TimeInterval?
    private var lastSave: TimeInterval?

    public init() {}

    /// Whether something was edited since the last save.
    public var hasEdits: Bool { lastEdit != nil }

    public mutating func edited(at now: TimeInterval) {
        if firstEdit == nil { firstEdit = now }
        lastEdit = now
    }

    /// What to do at `now`; after `.save` the edits so far are taken as saved.
    public mutating func decide(at now: TimeInterval, isDragging: Bool, isAway: Bool, onlyWhenAway: Bool) -> Decision {
        guard let firstEdit, let lastEdit else { return .nothing }
        if !isAway {
            if onlyWhenAway { return .nothing }
            let paused = min(lastEdit + Self.pause, firstEdit + Self.longest)
            let ready = max(paused, lastSave.map { $0 + Self.interval } ?? paused)
            if now < ready { return .wait(ready - now) }
        }
        if isDragging { return .wait(Self.dragCheck) }
        (self.firstEdit, self.lastEdit, lastSave) = (nil, nil, now)
        return .save
    }
}
