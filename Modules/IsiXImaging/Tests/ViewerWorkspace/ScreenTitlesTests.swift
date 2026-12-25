//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Testing
@testable import IsiXImaging

/// The titles of the screens: the name of each, never two the same.
struct ScreenTitlesTests {
    private func titles(_ screens: [(String?, CGFloat, CGFloat)]) -> [String] {
        ScreenTitles.titles(names: screens.map(\.0), frames: screens.map { CGRect(x: $0.1, y: $0.2, width: 1000, height: 800) }, untitled: "Untitled Display")
    }

    @Test func aNameOfItsOwnIsTheTitle() {
        #expect(titles([("Built-in Display", 0, 0), ("Reading Monitor", 1000, 0)]) == ["Built-in Display", "Reading Monitor"])
    }

    @Test func aScreenWithoutANameIsUntitled() {
        #expect(titles([(nil, 0, 0), ("Reading Monitor", 1000, 0)]) == ["Untitled Display", "Reading Monitor"])
        #expect(titles([("", 0, 0)]) == ["Untitled Display"])
        #expect(titles([(nil, 0, 0), (" ", 1000, 0)]) == ["Untitled Display (1)", "Untitled Display (2)"])
    }

    @Test func screensOfTheSameNameAreNumberedAsTheyStand() {
        // The main screen comes first in the system's order, wherever it is.
        #expect(titles([("Reading Monitor", 0, 0), ("Built-in Display", 1000, 0), ("Reading Monitor", -1000, 0)])
                == ["Reading Monitor (2)", "Built-in Display", "Reading Monitor (1)"])
        #expect(titles([("Reading Monitor", 0, 800), ("Reading Monitor", 0, 0)]) == ["Reading Monitor (2)", "Reading Monitor (1)"])
    }

    @Test func aNumberDoesNotRepeatTheNameOfAnotherScreen() {
        #expect(titles([("A", 0, 0), ("A", 1000, 0), ("A (1)", 2000, 0)]) == ["A (2)", "A (3)", "A (1)"])
    }
}
