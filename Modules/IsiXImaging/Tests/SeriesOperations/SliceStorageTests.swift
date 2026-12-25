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

@Suite struct SliceStorageTests {
    @Test func imagesOfSeveralMatricesFollowOneAnother() {
        let localizer = (width: 888, height: 733), slice = (width: 512, height: 512)
        let large = 888 * 733 * 4, small = 512 * 512 * 4

        let first = SliceStorage(matrices: [localizer, slice, slice, slice])
        #expect(first.offsets == [0, large, large + small, large + 2 * small])
        #expect(first.length == large + 3 * small)

        // The larger images last: placed as if every image had their matrix, they passed the end of the buffer.
        let last = SliceStorage(matrices: [slice, slice, slice, localizer, localizer])
        #expect(last.offsets == [0, small, 2 * small, 3 * small, 3 * small + large])
        #expect(last.length == 3 * small + 2 * large)

        for storage in [first, last] {
            #expect(zip(storage.offsets, storage.sizes).allSatisfy { $0 + $1 <= storage.length })
        }
    }

    @Test func imagesOfOneMatrixAreContiguous() {
        let storage = SliceStorage(matrices: Array(repeating: (width: 5, height: 3), count: 4))
        #expect(storage.offsets == [0, 60, 120, 180])
        #expect(storage.length == 240)
        #expect(SliceStorage(matrices: []).length == 0)
        // An image without a matrix takes no place.
        #expect(SliceStorage(matrices: [(width: 0, height: 7), (width: 2, height: 2)]).offsets == [0, 0])
    }
}
