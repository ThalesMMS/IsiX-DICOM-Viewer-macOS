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

/// How the portal reads what a WADO request asks.
public enum WADORequestRules {
    /// Whether the value of the parameter `anonymize` asks for an object
    /// without the patient: "yes", in any case of the letters. DICOM defines
    /// no other value.
    public static func asksForAnonymization(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespaces).lowercased() == "yes"
    }

    /// The place, counted from 0, of the frame that `number` names: DICOM
    /// counts the frames of an object from 1. Without a number it is the first
    /// frame, and so it is for 0, which a client that counts from 0 asks. nil
    /// for a number no object can have.
    public static func frameIndex(ofNumber number: String?) -> Int? {
        let number = (number as NSString?)?.integerValue ?? 0
        return number < 0 ? nil : max(number - 1, 0)
    }

    /// The size of the movie that `rows` and `columns` ask for, within
    /// `maximum` on both sides and in the proportions asked for. (0, 0), the
    /// size of the images, unless both are given.
    public static func movieSize(rows: Int, columns: Int, maximum: Int) -> (rows: Int, columns: Int) {
        guard rows > 0, columns > 0 else { return (0, 0) }
        let longest = max(rows, columns)
        guard maximum > 0, longest > maximum else { return (rows, columns) }
        func reduced(_ side: Int) -> Int { max(Int(Double(side) * Double(maximum) / Double(longest)), 1) }
        return (reduced(rows), reduced(columns))
    }
}
