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
@testable import IsiXDICOMFile

extension SecondaryCaptureExportTests {
    @Test func radiofluoroscopyKeepsItsStorageClass() {
        let image = Export.Image(width: 128, height: 128, samplesPerPixel: 1, bitsPerSample: 16, isSigned: false,
                                 offset: 0, slope: 1, windowWidth: 1024, windowLevel: 512, spacingX: 0.2, spacingY: 0.1,
                                 sliceThickness: 0, orientation: [0, 0, 0, 0, 0, 0], position: nil, slicePosition: nil)
        // Without detector tags the DX export falls back to secondary capture.
        // A stored RF image keeps its original class and its measured spacing.
        let edits = Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true, sourceModality: "RF")
        #expect(!edits.contains(.put(0x0008_0060, "SC")))
        #expect(!edits.contains(.put(0x0008_0016, Export.secondaryCaptureStorage)))
        #expect(edits.contains(.put(0x0028_0030, "0.100000\\0.200000")))
        let dx = Export.imageEdits(image, instanceNumber: 1, modalityAsSource: true, sourceModality: "DX")
        #expect(dx.contains(.put(0x0008_0016, Export.secondaryCaptureStorage)))
    }
}
