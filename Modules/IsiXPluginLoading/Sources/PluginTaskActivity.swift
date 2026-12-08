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

/// What the list of the work under way shows of a task of a plugin: the name
/// of its row, the line beside it and its bar.
///
/// The plugin gives the name once and reports the rest from its own thread,
/// as often as it likes; the row is made again from what it last reported,
/// and changed only when it differs from the one shown.
public struct PluginTaskActivity: Equatable, Sendable {
    /// The progress of a row whose bar has no known end.
    public static let unknownProgress = -1.0

    /// The plugin and the task: the user sees whose work it is.
    public let title: String
    /// What the task last said it was doing; empty when it said nothing.
    public let status: String
    /// From 0 to 1, or `unknownProgress`.
    public let progress: Double

    /// The row of the task `task` of the plugin `plugin`. A task that has
    /// not said how far it is, or whose fraction is not a number, has a bar
    /// with no known end; a fraction is kept between 0 and 1. A task with no
    /// name is listed by its plugin, and one named after its plugin is not
    /// named twice.
    public init(plugin: String, task: String, fraction: Double, isIndeterminate: Bool, message: String?) {
        let plugin = plugin.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = task.trimmingCharacters(in: .whitespacesAndNewlines)
        if task.isEmpty {
            title = plugin
        } else if plugin.isEmpty || task.range(of: plugin, options: [.caseInsensitive, .anchored]) != nil {
            title = task
        } else {
            title = "\(plugin) — \(task)"
        }
        // One line: the row has no room for more, and a line break would hide the rest.
        status = (message ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        progress = isIndeterminate || fraction.isNaN ? Self.unknownProgress : min(max(fraction, 0), 1)
    }

    /// Whether the user's Cancel, seen on the row, is still to be handed to
    /// the plugin: once, however long the task takes to stop.
    public static func deliversCancel(rowCancelled: Bool, alreadyDelivered: Bool) -> Bool {
        rowCancelled && !alreadyDelivered
    }
}
