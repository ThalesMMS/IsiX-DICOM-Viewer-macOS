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
import Testing
@testable import IsiXDatabase

@Suite struct ViewerSendSelectionTests {
    private let axial = (1...200).map { "axial \($0)" }

    @Test func aSeriesAsItsFilesHaveIt() {
        #expect(ViewerSendSelection.all(shown: [axial], originals: nil) == axial)
        #expect(ViewerSendSelection.current(shown: axial, index: 7, originals: nil) == "axial 8")
        #expect(ViewerSendSelection.current(shown: axial, index: 200, originals: nil) == nil)
        // The frames of a file the database keeps as one image.
        #expect(ViewerSendSelection.all(shown: [["cine", "cine", "cine"]], originals: nil) == ["cine"])
    }

    @Test func anotherPlaneSendsTheSeriesItWasMadeOf() {
        let coronal = Array(repeating: axial[0], count: 512)
        #expect(ViewerSendSelection.all(shown: [coronal], originals: [axial]) == axial)
        // Never the first image in place of the one on screen.
        #expect(ViewerSendSelection.current(shown: coronal, index: 30, originals: [axial]) == nil)
        // The images the viewer was opened with, not those of the whole series.
        #expect(ViewerSendSelection.all(shown: [coronal], originals: [Array(axial[10..<20])]) == Array(axial[10..<20]))
    }

    @Test func everyTimePointIsSentOnce() {
        let phases = (1...3).map { phase in (1...4).map { "phase \(phase) \($0)" } }
        #expect(ViewerSendSelection.all(shown: phases, originals: nil) == phases.flatMap { $0 })
        #expect(ViewerSendSelection.all(shown: phases.map { Array(repeating: $0[0], count: 9) }, originals: phases) == phases.flatMap { $0 })
        // An image in two time points.
        #expect(ViewerSendSelection.all(shown: [["a", "b"], ["b", "c"]], originals: nil) == ["a", "b", "c"])
    }
}
