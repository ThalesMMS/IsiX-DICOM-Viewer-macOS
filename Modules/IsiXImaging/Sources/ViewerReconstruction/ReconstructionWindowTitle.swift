//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The title of a 3D window on a series of several times: "<window>: <series>".
///
/// Each time can be a series of its own, 10% and 70% of a heart cycle for
/// instance: the title says the one the window shows, not the one it opened on.
public struct ReconstructionWindowTitle: Sendable, Equatable {
    private let window: String
    /// What the title says of each time.
    private let times: [String]

    public init(window: String, times: [String]) {
        self.window = window
        self.times = times
    }

    /// The title with the time `time` shown; nil for one that came after the window opened.
    public func text(at time: Int) -> String? {
        times.indices.contains(time) ? "\(window): \(times[time])" : nil
    }
}
