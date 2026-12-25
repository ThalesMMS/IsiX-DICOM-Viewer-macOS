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

/// A value given to a row of a client's copy of the index of a shared database
/// that the server does not know by the row's identifier: a row the client
/// added, which the server numbers itself. It is told by what stays the same,
/// the SOP Instance UID and the frame of an image, once the server's index has
/// the image.
public struct SharedRowEdit: Sendable, Equatable {
    /// The row the value is of: the image, or what it is in.
    public enum Row: Sendable { case image, series, study }

    /// A value as `SETVA` carries it.
    public enum Value: Sendable, Equatable {
        case none
        case text(String)
        case number(NSNumber)

        public init(_ value: Any?) {
            switch value {
            case let number as NSNumber: self = .number(number)
            case let text as String: self = .text(text)
            default: self = .none
            }
        }

        public var object: Any? {
            switch self {
            case .none: nil
            case .text(let text): text
            case .number(let number): number
            }
        }
    }

    /// The SOP Instance UID of the image, or of one of the row's, as the index keeps it.
    public let instance: Data
    /// Its frame, as the index keeps it.
    public let frame: NSNumber?
    public let row: Row
    public let key: String
    public let value: Value

    public init(instance: Data, frame: NSNumber?, row: Row, key: String, value: Value) {
        (self.instance, self.frame, self.row, self.key, self.value) = (instance, frame, row, key, value)
    }

    fileprivate func isOfSamePlace(as other: SharedRowEdit) -> Bool {
        instance == other.instance && frame == other.frame && row == other.row && key == other.key
    }
}

/// An album a study is put in or taken out of. As an edit of the study it is a
/// key of its own (`key`), whose value says whether the album has the study.
public enum SharedAlbum: Sendable, Equatable {
    /// One of the server's index, by its identifier there, which every copy keeps.
    case row(URL)
    /// One made here, which the server does not have: by its name.
    case named(String)

    private static let row = "album row ", named = "album named "

    public var key: String {
        switch self {
        case .row(let uri): Self.row + uri.absoluteString
        case .named(let name): Self.named + name
        }
    }

    /// nil for the key of an attribute.
    public init?(key: String) {
        if key.hasPrefix(Self.row), let uri = URL(string: String(key.dropFirst(Self.row.count))) {
            self = .row(uri)
        } else if key.hasPrefix(Self.named) {
            self = .named(String(key.dropFirst(Self.named.count)))
        } else {
            return nil
        }
    }

    /// The parameter of `ADDAL` and `REMAL` that says which album it is. A
    /// server that does not know the name of the second refuses the request.
    public var parameter: (key: String, value: String) {
        switch self {
        case .row(let uri): ("albumUID", uri.absoluteString)
        case .named(let name): ("albumName", name)
        }
    }
}

/// The edits that wait for the update that brings their row, the oldest first.
public struct SharedRowEdits: Sendable {
    private var edits: [SharedRowEdit] = []

    public init() {}

    public var isEmpty: Bool { edits.isEmpty }

    /// `edit` takes the place of an earlier one of the same value.
    public mutating func add(_ edit: SharedRowEdit) {
        edits.removeAll { $0.isOfSamePlace(as: edit) }
        edits.append(edit)
    }

    /// The edits, which no longer wait.
    public mutating func take() -> [SharedRowEdit] {
        defer { edits = [] }
        return edits
    }

    /// An edit of `take` that did not reach the server waits again, unless a
    /// later one of the same value came meanwhile.
    public mutating func keep(_ edit: SharedRowEdit) {
        if !edits.contains(where: { $0.isOfSamePlace(as: edit) }) { edits.append(edit) }
    }
}
