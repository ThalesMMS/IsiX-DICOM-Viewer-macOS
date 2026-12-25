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
@testable import IsiXSegmentation

@Suite struct AnatomyReviewStandingTests {
    private func layer(_ label: String, phase: Int = 2) throws -> MaskLayer {
        try MaskLayer(name: "synthetic",
                      key: MaskVolumeKey(studyInstanceUID: "1.1", seriesInstanceUID: "1.2", frameOfReferenceUID: "1.3", phase: phase),
                      volume: MaskLabelVolume(columns: 2, rows: 2, slices: 2, storage: .uint8(Data([0, 1, 1, 0, 0, 1, 1, 0]))),
                      labels: [MaskLabel(value: 1, name: label, red: 1, green: 0, blue: 0)])
    }

    @Test func aPhaseOutOfSightSuspendsAndAChangedSourceEnds() throws {
        let source = try layer("liver lesion"), map = try layer("liver_segment_3")
        func standing(phase: Int? = 2, source live: MaskLayer?, map liveMap: MaskLayer?, laid: Bool = true) -> AnatomyReviewStanding {
            AnatomyReviewStanding(source: source, context: map, shownPhase: phase, liveSource: live, liveContext: liveMap, isLaid: laid)
        }
        #expect(standing(source: source, map: map) == .current)
        // The images of another phase are not those of the layer.
        #expect(standing(phase: 0, source: source, map: map, laid: false) == .suspended)
        #expect(standing(source: source, map: map, laid: false) == .ended(.sourceChanged))
        #expect(standing(phase: nil, source: source, map: map) == .ended(.viewerClosed))

        // Gone or changed, in the phase shown or in another.
        let renamed = try layer("liver lesion 2")
        for phase in [0, 2] {
            #expect(standing(phase: phase, source: nil, map: map) == .ended(.sourceChanged))
            #expect(standing(phase: phase, source: source, map: nil) == .ended(.sourceChanged))
            #expect(standing(phase: phase, source: renamed, map: map) == .ended(.sourceChanged))
            #expect(standing(phase: phase, source: source, map: source) == .ended(.sourceChanged))
        }
        #expect(AnatomyReviewStanding(source: source, context: nil, shownPhase: 2, liveSource: source, liveContext: nil, isLaid: true) == .current)
    }

    @Test func aLayerShownDifferentlyIsStillTheOneReviewed() throws {
        let source = try layer("liver lesion")
        func standing(_ live: MaskLayer) -> AnatomyReviewStanding {
            AnatomyReviewStanding(source: source, context: nil, shownPhase: 2, liveSource: live, liveContext: nil, isLaid: true)
        }
        var live = source
        try live.update(opacity: 0.2, isVisible: false)
        #expect(standing(live) == .current)
        try live.replace(slices: 0..<1, with: .uint8(Data([1, 1, 1, 1])))
        #expect(standing(live) == .ended(.sourceChanged))
    }
}
