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
@testable import IsiXROI

@Suite struct ROIXMLPlacementTests {
    private typealias Image = ROIXMLPlacement.Image

    /// The images in the viewer's lists: turned round when the stack is flipped.
    private func series(_ prefix: String = "1.2", count: Int = 5, flipped: Bool = false) -> [Image?] {
        let images = (0..<count).map { Image(sopInstanceUID: "\(prefix).\($0)", frame: 0) }
        return flipped ? images.reversed() : images
    }

    @Test(arguments: [false, true], [false, true])
    func anImageIsFoundAgainWhicheverWayTheStackIs(written: Bool, read: Bool) {
        let before = series(flipped: written), after = series(flipped: read)
        for (index, image) in before.enumerated() {
            let number = ROIXMLPlacement.number(ofIndex: index, count: before.count, flipped: written)
            for named in [image, nil] {
                let place = ROIXMLPlacement.destination(number: number, image: named, movies: [after], movie: 0, flipped: read)
                #expect(place == .image(movie: 0, index: after.firstIndex(of: image)!))
            }
        }
    }

    @Test func theNumberIsTheOneShown() {
        #expect(ROIXMLPlacement.number(ofIndex: 0, count: 300, flipped: false) == 1)
        #expect(ROIXMLPlacement.number(ofIndex: 0, count: 300, flipped: true) == 300)
        #expect(ROIXMLPlacement.index(ofNumber: 40, count: 300, flipped: false) == 39)
        #expect(ROIXMLPlacement.index(ofNumber: 40, count: 300, flipped: true) == 260)
        // Past the images: the nearest end.
        #expect(ROIXMLPlacement.index(ofNumber: 400, count: 300, flipped: false) == 299)
        #expect(ROIXMLPlacement.index(ofNumber: 400, count: 300, flipped: true) == 0)
        #expect(ROIXMLPlacement.index(ofNumber: 0, count: 300, flipped: false) == 0)
        #expect(ROIXMLPlacement.index(ofNumber: 1, count: 0, flipped: false) == nil)
    }

    @Test func anImageOfAnotherSeriesIsMissing() {
        let other = Image(sopInstanceUID: "9.9.2", frame: 0)
        #expect(ROIXMLPlacement.destination(number: 3, image: other, movies: [series()], movie: 0, flipped: false) == .missing)
        // Another frame of the same file is another image.
        let frame = Image(sopInstanceUID: "1.2.2", frame: 1)
        #expect(ROIXMLPlacement.destination(number: 3, image: frame, movies: [series()], movie: 0, flipped: false) == .missing)
        #expect(ROIXMLPlacement.destination(number: 3, image: other, movies: [[nil, nil, nil]], movie: 0, flipped: false) == .missing)
    }

    @Test func anEntryThatSaysNoImageGoesOnTheOneShown() {
        #expect(ROIXMLPlacement.destination(number: nil, image: nil, movies: [series()], movie: 0, flipped: true) == .shown)
    }

    @Test func imagesMadeFromOneFileAreToldByTheirNumber() {
        let same = Image(sopInstanceUID: "1.2.0", frame: 0)
        let resliced = [Image?](repeating: same, count: 6)
        #expect(ROIXMLPlacement.destination(number: 4, image: same, movies: [resliced], movie: 0, flipped: false) == .image(movie: 0, index: 3))
        #expect(ROIXMLPlacement.destination(number: 4, image: same, movies: [resliced], movie: 0, flipped: true) == .image(movie: 0, index: 2))
    }

    @Test func anImageOfAnotherTimePointIsFoundThere() {
        let movies = [series("1"), series("2"), series("3")]
        #expect(ROIXMLPlacement.destination(number: 2, image: Image(sopInstanceUID: "3.1", frame: 0), movies: movies, movie: 1, flipped: false)
                == .image(movie: 2, index: 1))
        #expect(ROIXMLPlacement.destination(number: 2, image: nil, movies: movies, movie: 1, flipped: false) == .image(movie: 1, index: 1))
    }
}
