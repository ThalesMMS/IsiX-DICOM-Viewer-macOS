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

@Suite struct DICOMPrintFormatTests {
    /// The formats of the print window, in the order of its menu.
    private let offered = [(1, 1), (1, 2), (2, 1), (2, 2), (2, 3), (2, 4), (3, 3), (3, 4), (3, 5), (4, 4), (4, 5), (4, 6), (5, 6), (5, 7)]
        .enumerated().map { DICOMPrintFormat(tag: $0.offset, rows: Int32($0.element.0), columns: Int32($0.element.1)) }

    @Test(arguments: [
        (0, false, 1, 1), (0, true, 1, 1),
        (1, false, 1, 1), (1, true, 1, 1),
        (2, false, 2, 1), (2, true, 1, 2),
        (3, false, 2, 2), (3, true, 2, 2),
        (4, false, 2, 2), (4, true, 2, 2),
        (5, false, 2, 3), (7, true, 2, 4), (35, false, 5, 7),
    ] as [(Int32, Bool, Int32, Int32)])
    func automaticFormatHoldsTheImagesOnOneFilm(images: Int32, landscape: Bool, rows: Int32, columns: Int32) throws {
        let format = try #require(DICOMPrintFormat.automatic(for: images, among: offered, landscape: landscape))
        #expect(format.rows == rows && format.columns == columns)
        #expect(format == offered[format.tag])
        #expect(format.filmCount(for: images) == 1)
    }

    @Test func moreImagesThanTheLargestFormatHoldsTakeMoreFilms() throws {
        let format = try #require(DICOMPrintFormat.automatic(for: 36, among: offered, landscape: false))
        #expect(format.tag == 13)
        #expect(format.filmCount(for: 35) == 1 && format.filmCount(for: 36) == 2 && format.filmCount(for: 70) == 2 && format.filmCount(for: 71) == 3)
    }

    @Test func aFormatThatIsNotOfferedIsNotChosen() {
        #expect(DICOMPrintFormat.automatic(for: 2, among: [], landscape: false) == nil)
        #expect(DICOMPrintFormat.automatic(for: 2, among: Array(offered.prefix(2)), landscape: false)?.tag == 1)
    }
}
