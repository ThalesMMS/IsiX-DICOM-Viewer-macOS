//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The text typed in a field that shows the comments of the ROIs selected in
/// a list, until it is stored.
///
/// The end of the editing of a text view does not say that something was
/// typed, and the view says nothing at all when its window closes or another
/// one comes to the front. The first change ties the text to the ROIs shown
/// then: the list can be made again, with another selection, before the text
/// is stored.
public struct ROICommentEdit<Owner: AnyObject> {
    /// The ROIs whose comments the field shows.
    private var shown: [Owner] = []
    /// What the field shows of them: nothing for ROIs of different comments.
    public private(set) var text = ""
    /// Whether the ROIs shown have different comments.
    public private(set) var differs = false
    private var typed: (owners: [Owner], text: String)?

    public init() {}

    /// The field now shows `owners`, with these `comments`. A text not stored
    /// yet is forgotten.
    public mutating func show(_ owners: [Owner], comments: [String]) {
        let values = Set(comments)
        shown = owners
        differs = values.count > 1
        text = differs ? "" : (values.first ?? "")
        typed = nil
    }

    /// The user changed the text of the field to `text`. Back at what the
    /// field showed there is nothing to store: a comment begun for ROIs of
    /// different comments and given up leaves each its own.
    public mutating func type(_ text: String) {
        let owners = typed?.owners ?? shown
        typed = text == self.text ? nil : (owners, text)
    }

    /// Whether a text waits to be stored in exactly `owners`, in any order.
    public func waits(for owners: [Owner]) -> Bool {
        guard let typed else { return false }
        return Set(typed.owners.map(ObjectIdentifier.init)) == Set(owners.map(ObjectIdentifier.init))
    }

    /// The text to store and its ROIs, once; nil when nothing was typed.
    public mutating func take() -> (owners: [Owner], text: String)? {
        guard let taken = typed else { return nil }
        typed = nil
        text = taken.text
        differs = false
        return taken
    }
}
