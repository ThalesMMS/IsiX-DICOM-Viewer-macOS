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

/// When a text narrows a query enough to ask a node with it. The browser, before
/// it asks the PACS On-Demand nodes, and the filters of every such query, those
/// of the web portal included, go by the same rule: a text one let through and
/// the other dropped would ask nothing, and nobody would know.
public enum DistantSearchText {
    /// The characters of `text` a node compares: its wildcards (`*`) do not
    /// count, and a letter written as a base and a mark, or as the parts of a
    /// Hangul syllable, counts as the one character it is.
    private static func compared(_ text: String) -> [Unicode.Scalar] {
        text.precomposedStringWithCanonicalMapping.unicodeScalars.filter { $0 != "*" }
    }

    public static func count(_ text: String) -> Int { compared(text).count }

    /// Three characters, or two when both are ideographs, kana or Hangul
    /// syllables: in Chinese, Japanese and Korean they are a whole name or a
    /// family name, while two letters of an alphabet would bring most of the
    /// patients of a node. One character never is enough.
    public static func isEnough(_ text: String) -> Bool {
        let characters = compared(text)
        return characters.count > 2 || characters.count == 2 && characters.allSatisfy(isWholeSyllableOrWord)
    }

    private static func isWholeSyllableOrWord(_ character: Unicode.Scalar) -> Bool {
        if character.properties.isIdeographic { return true }
        switch character.value {
        case 0x3005,                                        // the mark that repeats an ideograph
             0x3041...0x3096, 0x309D...0x309F,              // hiragana
             0x30A1...0x30FA, 0x30FC...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D,  // katakana
             0xAC00...0xD7A3:                               // Hangul syllables
            return true
        default:
            return false
        }
    }
}
