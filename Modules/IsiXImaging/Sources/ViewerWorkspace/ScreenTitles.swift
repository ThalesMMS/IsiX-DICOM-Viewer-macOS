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

/// What the connected screens are called where one of them is chosen.
public enum ScreenTitles {
    /// A title for each screen, in the order given, no two the same: its name,
    /// or `untitled` for one the system names not. Screens of the same name,
    /// as the two of a diagnostic pair, which have the same size too, are
    /// numbered as they stand on the desk, from left to right and from the
    /// bottom up (`frames`, in the coordinates of the desktop).
    public static func titles(names: [String?], frames: [CGRect], untitled: String) -> [String] {
        let names = names.map { name in name.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } ?? untitled }
        var titles = names
        var taken = Set(names)
        for name in Set(names).sorted() {
            let same = names.indices.filter { names[$0] == name }
            guard same.count > 1 else { continue }
            var number = 0
            for index in same.sorted(by: { (frames[$0].minX, frames[$0].minY) < (frames[$1].minX, frames[$1].minY) }) {
                repeat { number += 1 } while taken.contains("\(name) (\(number))")
                titles[index] = "\(name) (\(number))"
                taken.insert(titles[index])
            }
        }
        return titles
    }
}
