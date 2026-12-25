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

/// The comments and states the database could not write into the DICOM files of
/// its images, gathered so that the user is told once.
///
/// Each write runs on a thread of its own, one for each study, series or image
/// commented, over all its files. One notice stands for a whole write, and what
/// fails while a notice is on screen goes together into the next.
public final class AnnotationWriteFailures: @unchecked Sendable {
    /// What one notice tells: how many files kept their former values, and why,
    /// each reason once.
    public struct Notice: Equatable, Sendable {
        public var files = 0
        public var reasons: [String] = []
    }

    /// The most reasons a notice lists.
    static let listed = 5

    /// Guards the two below.
    private let lock = NSLock()
    private var pending = Notice()
    private var showing = false

    public init() {}

    /// Adds a write that left `files` files as they were. True when the caller
    /// has to show the notices, with `next()`: none is on screen or coming.
    public func add(files: Int, reasons: [String]) -> Bool {
        lock.withLock {
            pending.files += files
            for reason in reasons where pending.reasons.count < Self.listed && !pending.reasons.contains(reason) {
                pending.reasons.append(reason)
            }
            defer { showing = true }
            return !showing
        }
    }

    /// The next notice to show; nil when there is none left, and the next
    /// failure has to be shown again.
    public func next() -> Notice? {
        lock.withLock {
            guard pending.files > 0 else {
                showing = false
                return nil
            }
            defer { pending = Notice() }
            return pending
        }
    }

    /// The reasons of the tag editor for one file, without what it saved, which
    /// comes first, and without the name of the file, which the patient's may be.
    public static func reasons(_ told: [String], ofFileAt path: String) -> [String] {
        let name = (path as NSString).lastPathComponent
        return told.dropFirst().map { reason in
            guard reason.hasPrefix(name) else { return reason }
            // The colon as each language writes it: "a: b", "a : b", "a\u{FF1A}b".
            let rest = reason.dropFirst(name.count).drop(while: \.isWhitespace)
            guard let colon = rest.first, colon == ":" || colon == "\u{FF1A}" else { return reason }
            return String(rest.dropFirst().drop(while: \.isWhitespace))
        }
    }
}
