//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The mouse tool of a window of planes while one view fills it.
///
/// The cross that moves the planes has no use over a single view: the window
/// goes on with the contrast tool, and takes the cross again as the views come
/// back. Any other tool is the user's, and so is the one chosen over the single
/// view: it stays. The tools are the tags of the window's.
public struct EnlargedViewTool: Sendable {
    private let cross: Int
    private let contrast: Int
    /// The contrast tool stands in for the cross.
    private var replacedCross = false

    public init(cross: Int, contrast: Int) {
        self.cross = cross
        self.contrast = contrast
    }

    /// The tool to take as a view fills the window with `tool`; nil to keep it.
    public mutating func enlarging(with tool: Int) -> Int? {
        replacedCross = tool == cross
        return replacedCross ? contrast : nil
    }

    /// The tool to take as the views come back with `tool`; nil to keep it.
    public mutating func returning(with tool: Int) -> Int? {
        defer { replacedCross = false }
        return replacedCross && tool == contrast ? cross : nil
    }
}
