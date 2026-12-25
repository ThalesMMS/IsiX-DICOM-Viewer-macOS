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
import IsiXROI

struct ROIArchiveMergeTests {
    private typealias Entry = ROIArchiveMerge.Entry

    private static let first = UUID(), second = UUID()

    /// "A" is a ROI, "A@1" the same one with an identifier: its content is what is before the @.
    private func entry(_ text: String) -> Entry {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        let identifier = parts.count == 1 ? nil : parts[1] == "1" ? Self.first : Self.second
        return Entry(archive: Data(text.utf8), content: Data(parts[0].utf8), identifier: identifier)
    }

    private func merge(_ loaded: [String], _ current: [String], _ stored: [String]) -> [String] {
        ROIArchiveMerge.merged(loaded: loaded.map(entry), current: current.map(entry), stored: stored.map(entry)).map { source in
            switch source {
            case let .stored(index): stored[index]
            case let .current(index): current[index]
            }
        }
    }

    @Test func aROIDrawnInEachWindowStaysWhicheverSavesLast() {
        #expect(merge([], ["B"], ["A"]) == ["A", "B"])
        #expect(merge([], ["A"], ["B"]) == ["B", "A"])
        #expect(merge(["O"], ["O", "B"], ["O", "A"]) == ["O", "A", "B"])
    }

    @Test func aROIDeletedInOneWindowStaysDeleted() {
        #expect(merge(["A", "O"], ["O"], ["A", "O", "B"]) == ["O", "B"], "deleted here")
        #expect(merge(["A", "O"], ["A", "O", "B"], ["O"]) == ["O", "B"], "deleted by the other, untouched here")
        #expect(merge(["A"], [], []) == [])
    }

    @Test func aROIChangedInOneWindowIsThereOnce() {
        #expect(merge(["A", "O"], ["A2", "O"], ["A", "O", "B"]) == ["O", "B", "A2"], "changed here, no identifier")
        #expect(merge(["A@1", "O"], ["A2@1", "O"], ["A@1", "O", "B"]) == ["A2@1", "O", "B"], "changed here, in its place")
        #expect(merge(["A", "O"], ["A", "O", "B"], ["A2", "O"]) == ["A2", "O", "B"], "changed by the other")
        #expect(merge(["A@1"], ["A@1", "B"], ["A2@1"]) == ["A2@1", "B"])
    }

    @Test func aROIChangedOnBothSidesIsNotLost() {
        #expect(merge(["A@1"], ["A3@1"], ["A2@1"]) == ["A3@1"], "the last save wins when the ROI is known")
        #expect(merge(["A"], ["A3"], ["A2"]) == ["A2", "A3"], "both stay when it is not")
        #expect(merge(["A@1"], [], ["A2@1"]) == ["A2@1"], "deleted here, changed by the other")
        #expect(merge(["A@1"], ["A2@1"], []) == ["A2@1"], "changed here, deleted by the other")
    }

    @Test func anIdentifierIsNoOtherROI() {
        #expect(merge(["A"], ["A@1", "B"], ["A@2"]) == ["A@2", "B"], "each window named the same ROI")
        #expect(merge(["A"], ["A@1", "B"], ["A", "C"]) == ["A@1", "C", "B"], "named here only")
        #expect(merge(["A"], ["B"], ["A@2"]) == ["B"], "named by the other and deleted here")
        #expect(merge(["A"], ["A@1"], []) == [], "named here and deleted by the other")
    }

    @Test func whatIsStoredAlreadyIsNotAddedAgain() {
        #expect(merge([], ["A", "B"], ["A", "B"]) == ["A", "B"])
        #expect(merge([], ["A", "A"], ["A"]) == ["A", "A"], "two equal ROIs are two")
    }

    @Test func withoutAnotherWriterTheListIsTheViewers() {
        #expect(Set(merge(["A", "B"], ["B", "C"], ["A", "B"])) == ["B", "C"])
        #expect(merge(["A", "B"], ["A", "B"], ["A", "B"]) == ["A", "B"])
    }
}
