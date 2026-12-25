//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation
import Synchronization

/// Where a comment is: the field of a study, or of one of its series.
public struct CommentPlace: Hashable, Sendable {
    public let study: String
    /// Nil for a comment of the study itself.
    public let series: String?
    /// "comment" to "comment4".
    public let field: String

    public init(study: String, series: String? = nil, field: String) {
        self.study = study
        self.series = series
        self.field = field
    }
}

/// Which comments of a database the application copied from the DICOM files.
///
/// The index keeps them in the fields where the user writes, so a comment there
/// does not say whose it is. This file, in the folder of the database, has a mark
/// for each one copied: a digest of its place and its text, so that it holds no
/// text of the patient. A comment edited afterwards has another text, and no
/// mark, whoever wrote it and by whatever way; nor has one that an earlier
/// version copied. Without a mark a comment counts as the user's.
///
/// The marks are only added to. That of a deleted study stays, 16 bytes that
/// match nothing. The index can be built again without losing them.
public struct CommentsFromFiles: Sendable {
    static let fileName = "CommentsFromFiles.marks"

    private struct Mark: Hashable {
        static let size = 16
        let first: UInt64, second: UInt64

        init(_ bytes: UnsafeRawBufferPointer, at offset: Int) {
            first = bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            second = bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self)
        }
    }

    private let marks: Set<Mark>

    /// The marks of the database in `folder`: none when they cannot be read.
    public init(in folder: String?) {
        guard let folder, let data = try? Data(contentsOf: Self.file(in: folder)) else {
            marks = []
            return
        }
        marks = data.withUnsafeBytes { bytes in
            Set((0..<bytes.count / Mark.size).map { Mark(bytes, at: $0 * Mark.size) })
        }
    }

    /// Whether every comment with text, by field, of a study or of one of its
    /// series, is as it was copied from a file.
    public func include(_ comments: [String: String], study: String?, series: String? = nil) -> Bool {
        let written = comments.filter { !$0.value.isEmpty }
        guard !written.isEmpty else { return true }
        guard !marks.isEmpty, let study else { return false }
        return written.allSatisfy { field, text in
            Self.digest(of: text, at: CommentPlace(study: study, series: series, field: field)).withUnsafeBytes { marks.contains(Mark($0, at: 0)) }
        }
    }

    private static func file(in folder: String) -> URL {
        URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(fileName)
    }

    private static func digest(of text: String, at place: CommentPlace) -> Data {
        let parts = [place.study, place.series ?? "", place.field, text]
        return Data(SHA256.hash(data: Data(parts.joined(separator: "\0").utf8))).prefix(Mark.size)
    }

    /// One writer at a time.
    private static let writing = Mutex(())

    /// Adds the marks of comments just copied from files. One that cannot be
    /// written is only logged: its comment counts as the user's.
    static func add(_ comments: [CommentPlace: String], in folder: String) {
        let added = comments.reduce(into: Data()) { $0.append(digest(of: $1.value, at: $1.key)) }
        guard !added.isEmpty else { return }
        writing.withLock { _ in
            do {
                let file = file(in: folder)
                if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
                let handle = try FileHandle(forUpdating: file)
                defer { try? handle.close() }
                // Over what a write that was cut short left of a mark.
                let end = try handle.seekToEnd()
                try handle.seek(toOffset: end - end % UInt64(Mark.size))
                try handle.write(contentsOf: added)
            } catch {
                NSLog("The comments copied from DICOM files could not be marked as such, and will keep their studies from the automatic cleanup: %@", error as NSError)
            }
        }
    }
}

/// The comments that an import, or the command that fills them again, copies
/// from the files, until it saves.
public final class CopiedComments {
    private var texts: [CommentPlace: String] = [:]
    /// What was there before the first copy.
    private var stored: [CommentPlace: String] = [:]

    public init() {}

    /// A file left `text` where there was `former`. The text that was stored
    /// is not a copy, nor when another file came between: it had its mark
    /// already, or it is what the user wrote, which the application also writes
    /// in the files.
    public func copied(_ text: String?, over former: String?, at place: CommentPlace) {
        guard text != former else { return }
        if texts[place] == nil, stored[place] == nil { stored[place] = former ?? "" }
        texts[place] = text == stored[place] || (text?.isEmpty ?? true) ? nil : text
    }

    /// Those of a file indexed apart, which goes in with the rest.
    public func include(_ file: CopiedComments) {
        for (place, text) in file.texts { copied(text, over: file.stored[place], at: place) }
    }

    /// Marks them in the folder of the database, once it saved them.
    public func record(in folder: String?) {
        guard let folder, !folder.isEmpty else { return }
        CommentsFromFiles.add(texts, in: folder)
        texts = [:]
        stored = [:]
    }
}
