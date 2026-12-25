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

@Suite struct KeyImageAnnotationTests {

    private typealias Row = KeyImageAnnotation.Row

    private let uid = Data([0x12, 0x3b])

    private func frames(_ count: Int) -> [Row] {
        (0..<count).map { Row(frameID: NSNumber(value: $0), numberOfFrames: NSNumber(value: count)) }
    }

    /// `rows`, all of one UID, each in its place, in the series "A" unless said.
    private func index(_ rows: [Row], series: (Int) -> String = { _ in "A" }) -> KeyImageAnnotation.Index<Int, String> {
        var index = KeyImageAnnotation.Index<Int, String>()
        for (place, row) in rows.enumerated() { index.add(place, uid: uid, row: row, of: series(place)) }
        return index
    }

    private func marked(_ frame: Int?, in rows: [Row]) -> [Int] {
        index(rows).images(uid: uid, frame: frame, listedIn: "A")
    }

    @Test func onlyTheImageOfAMultiframeObjectNamesItsFrame() {
        #expect(frames(3).map(\.frame) == [0, 1, 2])
        #expect(Row(frameID: nil, numberOfFrames: nil).frame == nil)
        #expect(Row(frameID: 0, numberOfFrames: 1).frame == nil)
        #expect(Row(frameID: nil, numberOfFrames: 4).frame == 0)
        // A row that lacks the number of frames still tells its frame.
        #expect(Row(frameID: 5, numberOfFrames: nil).frame == 5)
    }

    @Test func anEntryWithAFrameMarksThatFrameAlone() {
        #expect(marked(0, in: frames(8)) == [0])
        #expect(marked(5, in: frames(8)) == [5])
        #expect(marked(5, in: frames(8).reversed()) == [2])
        #expect(marked(8, in: frames(8)).isEmpty)
        #expect(marked(-1, in: frames(8)).isEmpty)
    }

    @Test func anEntryWithoutAFrameMarksNoFrameOfAMultiframeObject() {
        #expect(marked(nil, in: frames(8)).isEmpty)
        // The one frame left of an object is still a frame of it.
        #expect(marked(nil, in: [frames(8)[3]]).isEmpty)
        // Without the number of frames the first looks like a single image; the others tell.
        let unnumbered = (0..<3).map { Row(frameID: NSNumber(value: $0), numberOfFrames: nil) }
        #expect(marked(nil, in: unnumbered).isEmpty)
        #expect(marked(0, in: unnumbered) == [0])
    }

    @Test func anEntryWithoutAFrameMarksAnImageOfASingleFrame() {
        #expect(marked(nil, in: [Row(frameID: nil, numberOfFrames: nil)]) == [0])
        #expect(marked(0, in: [Row(frameID: nil, numberOfFrames: nil)]) == [0])
        #expect(marked(nil, in: []).isEmpty)
    }

    @Test func theCopyInTheSeriesOfTheEntryIsMeant() {
        #expect(index(frames(4) + frames(4)) { $0 < 4 ? "B" : "A" }.images(uid: uid, frame: 2, listedIn: "A") == [6])
        let single = Row(frameID: nil, numberOfFrames: nil)
        #expect(index([single, single]) { ["A", "B"][$0] }.images(uid: uid, frame: nil, listedIn: "A") == [0])
    }

    @Test func anImageThatLeftTheSeriesOfTheEntryIsStillFound() {
        #expect(index(frames(4)).images(uid: uid, frame: 2, listedIn: "B") == [2])
        #expect(index(frames(4) + frames(4)).images(uid: uid, frame: 2, listedIn: nil) == [2, 6])
    }

    /// A compressed UID is the same with a zero byte after it, on either side.
    @Test func theUIDTellsTheObjects() {
        let single = Row(frameID: nil, numberOfFrames: nil)
        var index = KeyImageAnnotation.Index<Int, String>()
        index.add(0, uid: Data([0x12, 0x30, 0]), row: single, of: "A")
        index.add(1, uid: Data([0x12, 0x31]), row: single, of: "A")
        index.add(2, uid: nil, row: single, of: "A")
        index.add(3, uid: Data(), row: single, of: "A")
        #expect(index.images(uid: Data([0x12, 0x30]), frame: nil, listedIn: "A") == [0])
        #expect(index.images(uid: Data([0x12, 0x31, 0]), frame: nil, listedIn: "A") == [1])
        #expect(index.images(uid: Data([0x12]), frame: nil, listedIn: "A").isEmpty)
        #expect(index.images(uid: nil, frame: nil, listedIn: "A").isEmpty)
        #expect(index.images(uid: Data(), frame: nil, listedIn: "A").isEmpty)
    }
}
