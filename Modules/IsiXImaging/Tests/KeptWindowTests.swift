//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXImaging
import Testing

@Suite struct KeptWindowTests {
    @Test func aWidthEqualToTheLevelIsKept() {
        let brain = KeptWindow(width: 40, storedLevel: 40)
        #expect(KeptWindow.shown(image: nil, series: brain, ofEachImage: false) == brain)
        #expect(brain?.width == 40 && brain?.storedLevel == 40)
    }

    @Test func noWidthLeavesTheWindowOfTheFile() {
        for width in [nil, 0] as [Float?] {
            let none = KeptWindow(width: width, storedLevel: 40)
            #expect(none == nil)
            #expect(KeptWindow.shown(image: none, series: none, ofEachImage: false) == nil)
        }
        #expect(KeptWindow(width: 400, storedLevel: nil)?.storedLevel == 0)
    }

    @Test func eachImageLeavesWithItsOwn() {
        let light = KeptWindow(width: 100, storedLevel: 10), dark = KeptWindow(width: 2000, storedLevel: 900)
        // The series has the last one given to any of its images.
        for ofEachImage in [false, true] {
            #expect(KeptWindow.shown(image: light, series: dark, ofEachImage: ofEachImage) == light)
            #expect(KeptWindow.shown(image: dark, series: dark, ofEachImage: ofEachImage) == dark)
        }
        #expect(KeptWindow.shown(image: nil, series: dark, ofEachImage: true) == nil)
        #expect(KeptWindow.shown(image: nil, series: dark, ofEachImage: false) == dark)
    }
}
