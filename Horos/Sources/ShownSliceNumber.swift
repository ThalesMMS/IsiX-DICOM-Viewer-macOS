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
import IsiXImaging

/// The number a viewer writes on an image of its stack, "Im: 244/300", for
/// the texts that name one: a report draft, a list, a file. The stack of a
/// flipped series runs the other way, so the index of an image in it, which
/// the panels keep and navigate by, is not its number less one.
@MainActor enum ShownSliceNumber {
    /// A viewer numbers its images from the other end from now on: its series
    /// was flipped, or its stack was turned end for end to make a volume. The
    /// texts on screen are written again.
    static let changed = Notification.Name("IsiXShownSliceNumberChanged")

    /// The number of the image at `index` of the `count` of the viewer's stack.
    static func of(_ index: Int, among count: Int, in viewer: ViewerController?) -> Int {
        SeriesBrowsing.shownNumber(ofViewImage: index, count: count, flipped: viewer?.imageView()?.flippedData ?? false)
    }

    /// The Instance Number of the image `pix` shows, which does not depend on
    /// the order of the stack; nil without one, and for a generated image.
    static func instance(of pix: DCMPix?) -> Int? {
        guard let pix, !pix.generated else { return nil }
        return pix.imageObj()?.instanceNumber.map { Int($0.int32Value) }
    }

    /// `number` as a text says it; a dash for an image the viewer does not show.
    static func text(_ number: Int?) -> String { number.map(String.init) ?? "—" }

    /// Several numbers as a text says them, a run of them by its ends:
    /// "41–43, 57". A long list ends in an ellipsis.
    static func text(_ numbers: [Int]) -> String {
        var runs: [ClosedRange<Int>] = []
        for number in Set(numbers).sorted() {
            if let last = runs.last, last.upperBound + 1 == number {
                runs[runs.count - 1] = last.lowerBound...number
            } else {
                runs.append(number...number)
            }
        }
        let named = runs.prefix(12).map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)–\($0.upperBound)" }
        return named.joined(separator: ", ") + (runs.count > named.count ? "…" : "")
    }
}
