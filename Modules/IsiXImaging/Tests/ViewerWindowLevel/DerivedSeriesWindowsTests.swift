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
@testable import IsiXImaging

struct DerivedSeriesWindowsTests {
    private final class Object {}
    private let mask = DerivedSeriesWindows.Window(width: 1, storedLevel: 0.5)
    private let other = DerivedSeriesWindows.Window(width: 80, storedLevel: 30)

    @Test func theSeriesKeepsTheWindowOfItsOwnImagesAndOfAChangeOfPlane() {
        #expect(DerivedSeriesWindows.seriesKeepsWindow(postprocessed: false, onlyPlaneChanged: false, hasOtherValues: false))
        #expect(DerivedSeriesWindows.seriesKeepsWindow(postprocessed: true, onlyPlaneChanged: true, hasOtherValues: false))
        #expect(!DerivedSeriesWindows.seriesKeepsWindow(postprocessed: true, onlyPlaneChanged: false, hasOtherValues: false))
    }

    @Test func theSeriesDoesNotKeepTheWindowOfOtherValues() {
        for (postprocessed, onlyPlaneChanged) in [(false, false), (true, true), (true, false)] {
            #expect(!DerivedSeriesWindows.seriesKeepsWindow(postprocessed: postprocessed, onlyPlaneChanged: onlyPlaneChanged, hasOtherValues: true))
        }
    }

    @Test func theViewerFindsItsWindowAgain() {
        let windows = DerivedSeriesWindows(), series = Object(), first = Object(), second = Object()
        #expect(windows.window(ofImage: first, in: series, imageOnly: false) == nil)
        windows.keep(mask, of: series)
        #expect(windows.window(ofImage: first, in: series, imageOnly: false) == mask)
        #expect(windows.window(ofImage: first, in: series, imageOnly: true) == nil)
        windows.keep(other, ofImage: first, in: series)
        #expect(windows.window(ofImage: first, in: series, imageOnly: true) == other)
        #expect(windows.window(ofImage: second, in: series, imageOnly: false) == mask)
        windows.keep(nil, ofImage: first, in: series)
        #expect(windows.window(ofImage: first, in: series, imageOnly: false) == mask)
    }

    @Test func theWindowIsOfOneSeries() {
        let windows = DerivedSeriesWindows(), series = Object(), next = Object(), image = Object()
        windows.keep(mask, of: series)
        windows.keep(mask, ofImage: image, in: series)
        #expect(windows.window(ofImage: image, in: next, imageOnly: false) == nil)
        #expect(windows.window(ofImage: image, in: nil, imageOnly: false) == nil)
        windows.keep(other, of: next)
        #expect(windows.window(ofImage: image, in: next, imageOnly: false) == other)
        #expect(windows.window(ofImage: image, in: series, imageOnly: false) == nil)
        windows.forget()
        #expect(windows.window(ofImage: image, in: next, imageOnly: false) == nil)
    }
}
