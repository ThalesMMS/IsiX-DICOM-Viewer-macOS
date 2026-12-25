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
import Testing
@testable import IsiXDatabase

@Suite final class CommentsFromFilesTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CommentsFromFiles-" + UUID().uuidString)

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    private var marks: CommentsFromFiles { CommentsFromFiles(in: folder.path) }

    /// An import that leaves `text` in a field where there was `former`.
    private func copy(_ text: String?, over former: String? = nil, study: String = "1.2", series: String? = nil, field: String = "comment") {
        let copies = CopiedComments()
        copies.copied(text, over: former, at: CommentPlace(study: study, series: series, field: field))
        copies.record(in: folder.path)
    }

    @Test func aCopiedCommentIsKnownInItsPlaceAlone() {
        copy("portable", series: "1.2.1")
        copy("fasting", field: "comment2")
        #expect(marks.include(["comment": "portable"], study: "1.2", series: "1.2.1"))
        #expect(marks.include(["comment": "", "comment2": "fasting"], study: "1.2"))
        #expect(!marks.include(["comment": "portable"], study: "1.2"))
        #expect(!marks.include(["comment": "portable"], study: "1.2", series: "1.2.2"))
        #expect(!marks.include(["comment": "portable"], study: "1.3", series: "1.2.1"))
        #expect(!marks.include(["comment2": "portable"], study: "1.2", series: "1.2.1"))
    }

    @Test func anEditedOrAddedCommentIsNot() {
        copy("portable")
        #expect(!marks.include(["comment": "portable, compare with May"], study: "1.2"))
        #expect(!marks.include(["comment": "portable", "comment2": "mine"], study: "1.2"))
    }

    /// The index of an earlier version, whose comments may be anybody's.
    @Test func aCommentStoredBeforeIsNot() {
        #expect(!marks.include(["comment": "portable"], study: "1.2"))
        #expect(!CommentsFromFiles(in: nil).include(["comment": "portable"], study: "1.2"))
    }

    /// The application writes the user's comment in the files, which can come back.
    @Test func aFileWithTheCommentThatIsThereDoesNotMarkIt() {
        copy("compare with May", over: "compare with May")
        let copies = CopiedComments(), place = CommentPlace(study: "1.2", field: "comment")
        copies.copied("portable", over: "compare with May", at: place)
        copies.copied("compare with May", over: "portable", at: place)
        copies.record(in: folder.path)
        #expect(!marks.include(["comment": "compare with May"], study: "1.2"))
    }

    @Test func theLastFileOfABatchDecides() {
        let copies = CopiedComments(), place = CommentPlace(study: "1.2", series: "1.2.1", field: "comment")
        copies.copied("phase 1", over: nil, at: place)
        copies.copied("phase 2", over: "phase 1", at: place)
        copies.copied("phase 2", over: "phase 2", at: place)
        copies.record(in: folder.path)
        #expect(marks.include(["comment": "phase 2"], study: "1.2", series: "1.2.1"))
        #expect(!marks.include(["comment": "phase 1"], study: "1.2", series: "1.2.1"))
    }

    @Test func aMarkCutShortSpoilsNoOther() throws {
        copy("first")
        let file = folder.appendingPathComponent(CommentsFromFiles.fileName)
        try (Data(contentsOf: file) + Data([1, 2, 3])).write(to: file)
        #expect(marks.include(["comment": "first"], study: "1.2"))
        copy("second", over: "first")
        #expect(marks.include(["comment": "first"], study: "1.2"))
        #expect(marks.include(["comment": "second"], study: "1.2"))
        #expect(try Data(contentsOf: file).count == 32)
    }

    @Test func noCommentNeedsNoMark() {
        #expect(marks.include([:], study: nil))
        #expect(marks.include(["comment": ""], study: nil))
        copy(nil, over: "cleared")
        copy("")
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(CommentsFromFiles.fileName).path))
    }
}
