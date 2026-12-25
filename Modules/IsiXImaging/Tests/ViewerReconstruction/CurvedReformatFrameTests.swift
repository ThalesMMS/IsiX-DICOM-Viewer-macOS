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
import Testing
@testable import IsiXImaging

@Suite struct CurvedReformatFrameTests {

    @Test(arguments: [(CGSize(width: 600, height: 900), 120.0, 80.0), (CGSize(width: 484, height: 950), 150.0, 76.42)])
    func anUprightPathCoversTheWidthOfItsView(view: CGSize, length: Double, covered: Double) {
        let frame = CurvedReformatFrame(view: view, upright: true)
        #expect(frame.width == view.height && frame.height == view.width)
        #expect(abs(frame.heightCovered(pathLength: length) - covered) < 0.01)
        // The picture itself, of whole pixels a fifth more than the view, as the views ask for it.
        let columns = (frame.width * 1.2).rounded(.down), rows = (frame.height * 1.2).rounded(.down)
        #expect(abs(rows * length / columns / frame.heightCovered(pathLength: length) - 1) < 0.01)
    }

    @Test func aLevelPathKeepsItsFrame() {
        for view in [CGSize(width: 900, height: 600), CGSize(width: 484, height: 950), CGSize(width: 1311, height: 407)] {
            let frame = CurvedReformatFrame(view: view, upright: false)
            #expect(frame.width == view.width && frame.height == view.height)
            #expect(frame.heightCovered(pathLength: 120) == (120 / view.width) * view.height)
        }
    }
}
