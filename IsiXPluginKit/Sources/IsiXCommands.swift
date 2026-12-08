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

/// A keyboard shortcut a plugin suggests for one of its commands. Registering
/// a command with one needs the `command.shortcut` capability.
///
/// It is a suggestion. The application assigns it to the command the first
/// time it sees it, and only when no other command, shortcut of the user or
/// viewer hot key has the same keys: a shortcut that is taken is not given,
/// and the command stays without one. From then on the shortcut is the
/// user's: the application's shortcuts panel lists the command, and the user
/// changes or removes its shortcut there. A plugin never learns which keys its
/// command ended with; the handler runs the same way from the menu and from
/// the keyboard.
public struct IsiXKeyboardShortcut: Hashable, Sendable {
    /// The keys held with the character.
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let command = Modifiers(rawValue: 1 << 0)
        public static let shift = Modifiers(rawValue: 1 << 1)
        public static let option = Modifiers(rawValue: 1 << 2)
        public static let control = Modifiers(rawValue: 1 << 3)
    }

    /// One character, as the key gives it without modifiers: a letter in
    /// lower case, a digit or a sign.
    public var key: String
    /// A shortcut with none of Command, Option and Control gets Command, as
    /// a menu's key equivalent does.
    public var modifiers: Modifiers

    /// `key` is lowercased: Shift is asked for with `.shift`.
    public init(_ key: Character, modifiers: Modifiers = .command) {
        self.key = String(key).lowercased()
        self.modifiers = modifiers
    }
}

/// A menu command of a plugin.
public struct IsiXCommand: Hashable, Sendable {
    /// Which of the application's plugin menus shows the command.
    public enum Placement: Hashable, Sendable {
        /// The viewer's image filters.
        case imageFilters
        /// The viewer's ROI tools.
        case roiTools
        /// The database window's plugins.
        case database
        case other
        /// The plugins of reporting: structured reports, scores and the
        /// forms a reading is written with. Registering a command here needs
        /// the `report` capability, which an application older than the menu
        /// does not know: it refuses the plugin before loading it and says
        /// so, in place of a load that fails on the missing case.
        case report
    }

    /// When the command can run; the menu item is disabled otherwise.
    public enum Requirement: Hashable, Sendable {
        case none
        /// An open 2D viewer: the invocation carries the frontmost one.
        case viewer
    }

    /// Stable within the plugin: the host uses it, never the title, to tell commands apart.
    public var id: String
    /// The menu item's title.
    public var title: String
    public var placement: Placement
    public var requirement: Requirement
    /// The keyboard shortcut the plugin suggests for the command, nil for
    /// none. The application gives it only while it is free, and the user
    /// changes it in the shortcuts panel: see `IsiXKeyboardShortcut`.
    /// Registering a command with one needs the `command.shortcut`
    /// capability.
    public var shortcut: IsiXKeyboardShortcut?

    public init(id: String, title: String, placement: Placement = .other, requirement: Requirement = .none) {
        self.id = id
        self.title = title
        self.placement = placement
        self.requirement = requirement
        self.shortcut = nil
    }

    /// A command with a suggested keyboard shortcut, which needs the
    /// `command.shortcut` capability when the command is registered.
    public init(id: String, title: String, placement: Placement = .other, requirement: Requirement = .none,
                shortcut: IsiXKeyboardShortcut?) {
        self.init(id: id, title: title, placement: placement, requirement: requirement)
        self.shortcut = shortcut
    }
}

/// One run of a command.
@MainActor
public final class IsiXCommandInvocation {
    public let command: IsiXCommand
    /// The frontmost 2D viewer when the command ran, if there is one and the
    /// plugin declared `viewer.read`.
    public let viewer: IsiXViewer?
    /// A window to attach sheets to: the viewer's, or the database window's.
    public let parentWindow: NSWindow?

    init(command: IsiXCommand, viewer: IsiXViewer?, parentWindow: NSWindow?) {
        self.command = command
        self.viewer = viewer
        self.parentWindow = parentWindow
    }
}

/// Long work of a plugin, cancelled when the plugin is deactivated.
///
/// The application lists a running task with the work it has under way (its
/// Activity panel): the task's name, the progress and the message its
/// `progress` reports, and a Cancel button. Cancel there is `cancel()` here:
/// the operation sees `Task.isCancelled` and `progress.isCancelled`, and the
/// task leaves the list when the operation returns or throws.
@MainActor
public final class IsiXTask {
    public let name: String
    public let progress: IsiXTaskProgress
    private var task: Task<Void, any Error>?
    public private(set) var isFinished = false
    public private(set) var error: (any Error)?

    init(name: String, progress: IsiXTaskProgress) {
        self.name = name
        self.progress = progress
    }

    func start(_ operation: @escaping @Sendable (IsiXTaskProgress) async throws -> Void, finished: @escaping @MainActor (IsiXTask) -> Void) {
        let progress = self.progress
        // Detached: the operation runs off the main actor whatever isolation
        // the plugin's compiler gives a nonisolated async closure.
        task = Task.detached { [weak self] in
            var failure: (any Error)?
            do {
                try await operation(progress)
            } catch {
                failure = error
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isFinished = true
                self.error = failure
                finished(self)
            }
        }
    }

    /// Asks the operation to stop: `Task.isCancelled` and `progress.isCancelled` become true.
    public func cancel() {
        progress.markCancelled()
        task?.cancel()
    }

    /// Waits for the operation to end, and rethrows what it threw.
    public func value() async throws {
        try await task?.value
    }
}

/// Reports the progress of an `IsiXTask` from any thread.
///
/// A task that has reported nothing is shown as under way with no known end
/// (an indeterminate bar). `report(_:message:)` gives it a fraction, which
/// the application shows as a bar that fills; `reportIndeterminate(message:)`
/// goes back to a bar with no known end, for a step that cannot say how far
/// it is. The message is the line beside the task's name.
public final class IsiXTaskProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var fraction = 0.0
    private var text: String?
    private var cancelled = false
    private var indeterminate = true
    /// Whether the plugin declared `task.indeterminate`.
    private let allowsIndeterminateReports: Bool

    init(allowsIndeterminateReports: Bool = false) {
        self.allowsIndeterminateReports = allowsIndeterminateReports
    }

    /// Whether the task has not said how far it is: true until the first
    /// `report(_:message:)`, and again after `reportIndeterminate(message:)`.
    /// For the host, which chooses the bar it shows by it.
    @_spi(IsiXHost)
    public var isIndeterminate: Bool {
        lock.lock(); defer { lock.unlock() }
        return indeterminate
    }

    public var fractionCompleted: Double {
        lock.lock(); defer { lock.unlock() }
        return fraction
    }

    public var message: String? {
        lock.lock(); defer { lock.unlock() }
        return text
    }

    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// `fraction` between 0 and 1. A nil message keeps the last one.
    public func report(_ fraction: Double, message: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        self.fraction = min(max(fraction, 0), 1)
        indeterminate = false
        if let message { text = message }
    }

    /// The task is under way and cannot say how far it is: the application
    /// shows a bar with no known end, and `message` beside the task's name
    /// (a nil message keeps the last one). The next `report(_:message:)`
    /// shows a fraction again. Needs the `task.indeterminate` capability;
    /// without it this throws `capabilityNotDeclared` and changes nothing.
    public func reportIndeterminate(message: String? = nil) throws {
        guard allowsIndeterminateReports else { throw IsiXPluginError.capabilityNotDeclared(.taskIndeterminate) }
        lock.lock(); defer { lock.unlock() }
        indeterminate = true
        if let message { text = message }
    }

    func markCancelled() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
    }
}
