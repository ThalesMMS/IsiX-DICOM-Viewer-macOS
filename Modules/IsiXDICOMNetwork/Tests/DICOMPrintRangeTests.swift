//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXDICOMNetwork
import Testing

@Suite struct DICOMPrintRangeTests {
    @Test(arguments: [
        (3, 2, 1, [2, 3]),
        (2, 3, 1, [2, 3]),
        (3, 3, 1, [3]),
        (4, 2, 1, [2, 3, 4]),
        (3, 2, 2, [2]),
        (4, 2, 2, [2, 4]),
        (1, 4, 2, [1, 3]),
        (4, 1, 0, [1, 2, 3, 4]),
    ] as [(Int32, Int32, Int32, [Int32])])
    func pageCountMatchesTheImagesSentToThePreview(from: Int32, to: Int32, interval: Int32, expected: [Int32]) {
        let selection = DICOMPrintRange(from: from, to: to, interval: interval)
        let images = stride(from: selection.indices.lowerBound, to: selection.indices.upperBound,
                            by: Int(selection.interval)).map { $0 + 1 }
        #expect(images == expected)
        #expect(Int(selection.imageCount) == expected.count)
    }
}
