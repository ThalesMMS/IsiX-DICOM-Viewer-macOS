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

/// What became of a file someone uploaded to the web portal, for the page
/// that sent it: the files are gone from the server either way, so whoever
/// sent them has to know what did not get in.
public struct PortalUploadOutcome: Equatable, Sendable {
    /// Why an archive, or part of it, was not expanded.
    public enum Obstacle: Equatable, Sendable {
        /// It is protected by a password, which nobody can be asked for here.
        case password
        /// It holds more than an upload may expand to.
        case tooLarge
        /// It is damaged, or made in a way the server cannot read.
        case unreadable
    }

    /// The DICOM files that went into the database.
    public var imported = 0
    /// The files that are not DICOM.
    public var ignored = 0
    /// The DICOM files the server could not keep.
    public var notStored = 0
    public var obstacle: Obstacle?

    public init(imported: Int = 0, ignored: Int = 0, notStored: Int = 0, obstacle: Obstacle? = nil) {
        self.imported = imported
        self.ignored = ignored
        self.notStored = notStored
        self.obstacle = obstacle
    }

    /// The status of the answer: an upload of which nothing was imported is a
    /// failure, also to the pages that only look at the status.
    public var status: Int {
        if imported > 0 { return 200 }
        return notStored > 0 ? 500 : 422
    }

    /// The text of the answer, which the page shows. In English, as the pages.
    public var message: String {
        guard imported > 0 else {
            if notStored > 0 { return "Nothing was imported: the server could not store the files." }
            switch obstacle {
            case .password: return "Nothing was imported: the ZIP file is protected by a password."
            case .tooLarge: return "Nothing was imported: the ZIP file holds more than this server accepts."
            case .unreadable: return "Nothing was imported: the ZIP file could not be expanded. It may be damaged."
            case nil: return "Nothing was imported: there is no DICOM file in the upload."
            }
        }
        var text = "Upload completed: \(Self.files(imported)) imported"
        if ignored > 0 { text += ", \(Self.files(ignored)) ignored (not DICOM)" }
        if notStored > 0 { text += ", \(Self.files(notStored)) not stored by the server" }
        text += "."
        switch obstacle {
        case .password: text += " Part of the ZIP file is protected by a password and was not imported."
        case .tooLarge, .unreadable: text += " Part of the ZIP file could not be expanded."
        case nil: break
        }
        return text
    }

    private static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }
}

/// The line of a study's comment that says who sent it to the web portal.
public enum PortalUploadMark {
    /// `comment` with `label` and `name` in a line of their own, or nil when it
    /// already says so: the page sends one file at a time, and a study comes in
    /// many. The mark ends with the line, or with the next mark, as they used
    /// to follow each other: "ana" is not "anabela" nor "ana maria".
    public static func comment(_ comment: String?, adding label: String, of name: String) -> String? {
        let mark = label + name
        guard let comment, !comment.isEmpty else { return mark }
        var rest = Substring(comment)
        while let found = rest.range(of: mark) {
            rest = rest[found.upperBound...]
            if rest.first?.isNewline ?? true || rest.hasPrefix(label) { return nil }
        }
        return comment + (comment.last?.isNewline == true ? "" : "\n") + mark
    }
}
