//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The window a series or an image keeps in the database: the last one the user
/// gave it in a viewer. The level is that of the stored values, which an
/// inverted image keeps negated.
public struct KeptWindow: Sendable, Equatable {
    public let width: Float
    public let storedLevel: Float

    /// Nil when none is kept: no width, or a width of zero, as for the viewer.
    /// A width equal to the level is a window like any other (40/40 for a brain).
    public init?(width: Float?, storedLevel: Float?) {
        guard let width, width != 0 else { return nil }
        self.width = width
        self.storedLevel = storedLevel ?? 0
    }

    /// The window an image leaves the database with, in the order the viewer
    /// takes it: its own, then that of its series, unless each image of the
    /// modality has a window of its own (`ofEachImage`): that of the series is
    /// then only the last one given to any of them. Nil for the file's window.
    public static func shown(image: KeptWindow?, series: KeptWindow?, ofEachImage: Bool) -> KeptWindow? {
        image ?? (ofEachImage ? nil : series)
    }
}
