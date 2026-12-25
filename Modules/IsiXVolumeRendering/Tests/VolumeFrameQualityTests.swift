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
import IsiXVolumeRendering

@Test func volumeFrameQualitySeparatesImageStepAndProgressiveSamples() {
    var quality = VolumeFrameQuality()
    quality.include(imageDistance: .nan, requested: 0, step: .infinity, requestedStep: 1)
    quality.include(imageDistance: 2, requested: 2, step: 0.20000001, requestedStep: 0.2)
    #expect(quality == VolumeFrameQuality())
    quality.include(imageDistance: 2, requested: 2, refining: true)
    #expect(quality.refining && quality.imageFactor == 1 && quality.stepFactor == 1)
    quality.include(imageDistance: 4, requested: 2)
    #expect(quality.imageFactor == 2 && quality.stepFactor == 1)
    quality.include(imageDistance: 1, requested: 2, step: 1.5, requestedStep: 0.5)
    #expect(quality.imageFactor == 2 && quality.stepFactor == 3 && quality.refining)
}

@Test func volumeFrameQualityFollowsPresentationAcrossScenes() {
    let full = VolumeFrameQuality()
    var preview = full
    preview.include(imageDistance: 5, requested: 2)
    var display = VolumePresentation()
    func present(_ frame: VolumePresentation.Submission) -> Bool { display.present(frame) }
    let first = display.submit(preview)
    let lateFull = display.submit(full)
    #expect(display.visible == full)
    #expect(present(first))
    let nextScene = display.submit(preview)
    #expect(!present(nextScene))
    #expect(!present(lateFull))
    #expect(display.visible == preview)
    let latePreview = display.submit(preview)
    let final = display.submit(full)
    #expect(present(final))
    #expect(!present(latePreview))
    #expect(display.visible == full)
}
