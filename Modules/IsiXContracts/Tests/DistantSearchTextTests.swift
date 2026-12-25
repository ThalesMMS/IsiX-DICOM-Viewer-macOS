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
import IsiXContracts
import Testing

struct DistantSearchTextTests {
    @Test func aNameOfTwoIdeographsKanaOrHangulSyllablesIsEnough() {
        for name in ["张伟", "佐藤", "김민", "野々", "さと", "サト", "ｻﾄ", "𠮷田", "佐藤*", "李小明"] {
            #expect(DistantSearchText.isEnough(name), "\(name)")
        }
        // Hangul as a file system decomposes it: two syllables, or one.
        #expect(DistantSearchText.isEnough("김민".decomposedStringWithCanonicalMapping))
        #expect(!DistantSearchText.isEnough("김".decomposedStringWithCanonicalMapping))
    }

    @Test func twoLettersOfAnAlphabetOrOneCharacterAreNot() {
        for text in ["", "a", "ab", "ab*", "*a*b*", "王", "王*", "𠮷", "김*", "あ", "王a", "王 ", "Ян", "**"] {
            #expect(!DistantSearchText.isEnough(text), "\(text)")
        }
        for text in ["abc", "DOE*", "Янв", "राम"] {
            #expect(DistantSearchText.isEnough(text), "\(text)")
        }
    }
}
