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

@Suite struct CropSourcesTests {
    @Test func aMultiframeFileIsCroppedOnce() {
        #expect(CropSources.files(Array(repeating: "/a.dcm", count: 200)) == ["/a.dcm"])
        // Several files, their frames not one after the other.
        #expect(CropSources.files(["/b.dcm", "/a.dcm", "/b.dcm", "/c.dcm", "/a.dcm"]) == ["/b.dcm", "/a.dcm", "/c.dcm"])
        #expect(CropSources.files(["/1.dcm", "/2.dcm", "/3.dcm"]) == ["/1.dcm", "/2.dcm", "/3.dcm"])
        #expect(CropSources.files([]) == [])
    }

    @Test func anImageWithoutAFileIsStillCounted() {
        #expect(CropSources.files([nil, "/a.dcm", nil, "/a.dcm"]) == [nil, "/a.dcm", nil])
    }

    private final class Image {}

    @Test func onlyTheImagesOfTheFilesAreCropped() {
        let axial = (0..<4).map { _ in Image() }
        func refusal(_ shown: [Image], frames: Int = 1, postprocessed: Bool = false, tilt: Bool = false) -> CropSources.Refusal? {
            CropSources.refusal(images: shown.map { (ObjectIdentifier($0), frames) }, postprocessed: postprocessed, gantryTiltCorrected: tilt)
        }
        #expect(refusal(axial) == nil)
        #expect(refusal(axial.reversed()) == nil)
        #expect(refusal([]) == nil)
        // A reslice, a flip, a rotation and a resampling mark the viewer.
        #expect(refusal(axial, postprocessed: true) == .postprocessed)
        #expect(refusal(axial, tilt: true) == .gantryTiltCorrected)
        // The new slices of another plane all have the first image; so have
        // the frames of a file the database keeps as one image.
        let resliced = Array(repeating: axial[0], count: 512)
        #expect(refusal(resliced) == .postprocessed)
        #expect(refusal(resliced, frames: 0) == .postprocessed)
        #expect(refusal(resliced, frames: 512) == nil)
        #expect(refusal(resliced, frames: 511) == .postprocessed)
        #expect(CropSources.Refusal.postprocessed.reason != CropSources.Refusal.gantryTiltCorrected.reason)
    }
}
