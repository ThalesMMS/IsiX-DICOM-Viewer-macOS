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

@Suite struct ReconstructionWindowTitleTests {

    @Test func theTitleSaysTheSeriesOfTheTimeShown() {
        let title = ReconstructionWindowTitle(window: "3D MPR", times: ["CTA 10% (4)", "CTA 70% (5)"])
        #expect(title.text(at: 0) == "3D MPR: CTA 10% (4)")
        #expect(title.text(at: 1) == "3D MPR: CTA 70% (5)")
        #expect(title.text(at: 0) == "3D MPR: CTA 10% (4)")
    }

    @Test func aTimeTheWindowDidNotOpenWithHasNoTitle() {
        let title = ReconstructionWindowTitle(window: "3D MPR", times: ["CTA"])
        #expect(title.text(at: 1) == nil && title.text(at: -1) == nil)
    }
}
