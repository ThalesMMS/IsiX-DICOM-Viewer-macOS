//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
@testable import IsiXROI

@Suite struct ROICommentEditTests {
    private final class Lesion {}
    private let a = Lesion(), b = Lesion()

    private func edit(_ owners: [Lesion], _ comments: [String]) -> ROICommentEdit<Lesion> {
        var edit = ROICommentEdit<Lesion>()
        edit.show(owners, comments: comments)
        return edit
    }

    @Test func nothingTypedStoresNothing() {
        var one = edit([a], ["seen"]), several = edit([a, b], ["seen", ""])
        #expect(one.text == "seen" && !one.differs)
        #expect(several.text == "" && several.differs)
        let taken = [one.take(), several.take()].compactMap { $0 }
        #expect(taken.isEmpty)
    }

    @Test func typedTextGoesToEveryROIOnce() {
        var edit = edit([a, b], ["seen", "new"])
        edit.type("s")
        edit.type("stable")
        let taken = edit.take(), again = edit.take()
        #expect(taken?.text == "stable")
        #expect(taken?.owners.map(ObjectIdentifier.init) == [a, b].map(ObjectIdentifier.init))
        #expect(again == nil && edit.text == "stable" && !edit.differs)
    }

    @Test func aTextGivenUpStoresNothing() {
        var several = edit([a, b], ["seen", "new"]), same = edit([a, b], ["seen", "seen"])
        several.type("s")
        several.type("")
        let begun = several.take()
        #expect(begun == nil)
        // The one comment two ROIs share can be erased, and typed back.
        same.type("")
        let erased = same.take()
        #expect(erased?.text == "")
        same.show([a], comments: ["seen"])
        same.type("see")
        same.type("seen")
        let back = same.take()
        #expect(back == nil)
    }

    @Test func theTextWaitsForTheROIsItWasTypedFor() {
        var edit = edit([a, b], ["", ""])
        #expect(!edit.waits(for: [a, b]))
        edit.type("stable")
        #expect(edit.waits(for: [b, a]))
        #expect(!edit.waits(for: [a]) && !edit.waits(for: []))
        let taken = edit.take()
        #expect(taken?.owners.count == 2 && !edit.waits(for: [a, b]))
    }
}
