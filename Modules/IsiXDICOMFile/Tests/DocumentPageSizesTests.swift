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
import IsiXDICOMFile
import Testing

struct DocumentPageSizesTests {
    func value(_ side: String, _ frame: Int, _ elements: [String: Any]) -> Int? {
        (DocumentPageSizes.value(side, ofFrame: frame) { elements[$0] } as? NSNumber)?.intValue
    }

    @Test func eachPageHasItsOwnSize() {
        let elements = ["width": 1190, "height": 1684].merging(DocumentPageSizes.elements([(1190, 1684), (1684, 1190), (1190, 1684)])) { $1 }
        #expect((0..<3).map { value("width", $0, elements) } == [1190, 1684, 1190])
        #expect((0..<3).map { value("height", $0, elements) } == [1684, 1190, 1684])
        #expect(value("width", 3, elements) == 1190 && value("height", 3, elements) == 1684)
    }

    @Test func pagesOfOneSizeAndOtherFilesHaveTheSizeOfTheFile() {
        #expect(DocumentPageSizes.elements([(512, 256), (512, 256)]).isEmpty && DocumentPageSizes.elements([]).isEmpty)
        let elements: [String: Any] = ["width": 512, "height": 256]
        #expect(value("width", 1, elements) == 512 && value("height", 1, elements) == 256)
        #expect(value("width", 0, [:]) == nil)
    }
}
