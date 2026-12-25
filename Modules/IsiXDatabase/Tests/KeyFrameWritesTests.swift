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
@testable import IsiXDatabase

@Suite struct KeyFrameWritesTests {

    private let path = "/data/1.dcm"

    @Test func twoMarksBeforeTheWriteLeaveBothFrames() {
        let writes = KeyFrameWrites()
        writes.ask([2], forFileAt: path)
        writes.ask([2, 5], forFileAt: path)
        // The two threads, in whichever order they come: the first writes both, the other nothing.
        #expect(writes.take(forFileAt: path) == [2, 5])
        #expect(writes.take(forFileAt: path) == nil)
    }

    @Test func aMarkAfterTheWriteBeganIsWrittenByTheNext() {
        let writes = KeyFrameWrites()
        writes.ask([2], forFileAt: path)
        #expect(writes.take(forFileAt: path) == [2])
        writes.ask([], forFileAt: path)
        #expect(writes.take(forFileAt: path) == [])
    }

    @Test func eachFileHasItsOwnFrames() {
        let writes = KeyFrameWrites()
        writes.ask([1], forFileAt: path)
        writes.ask([3], forFileAt: "/data/2.dcm")
        #expect(writes.take(forFileAt: path) == [1])
        #expect(writes.take(forFileAt: "/data/2.dcm") == [3])
    }

    @Test func theValueListsEachFrameOnceInOrder() {
        #expect(KeyFrameWrites.value(of: [5, 2, 11, 2]) == "2\\5\\11")
        #expect(KeyFrameWrites.value(of: [0]) == "0")
        #expect(KeyFrameWrites.value(of: []) == nil)
    }
}
