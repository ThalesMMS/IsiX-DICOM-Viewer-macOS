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

extension ImageAttributeReaderTests {
    /// A calibrated Pixel Spacing has the magnification in it already; the
    /// spacing of the detector does not.
    @Test(arguments: ["XA", "CR"])
    func calibratedSpacingIsNotMagnifiedAgain(modality: String) throws {
        let data = FakeDataset(["Modality": modality, "EstimatedRadiographicMagnificationFactor": "2",
                                "ImagerPixelSpacing": ["0.2", "0.4"]])
        func check(_ pixel: [String]?, type: String? = nil, source: ImageScaleSource, x: Double, y: Double) throws {
            data.values["PixelSpacing"] = pixel
            data.values["0028,0A02"] = type.map { [$0] }
            var geometry = try read(data).attributes.geometry
            geometry.settlePixelSpacing()
            #expect(geometry.scaleSource == source)
            #expect(geometry.pixelSpacingX == x && geometry.pixelSpacingY == y)
        }
        try check(nil, source: .magnification, x: 0.2, y: 0.1)
        try check(["0.2", "0.4"], source: .magnification, x: 0.2, y: 0.1)
        try check(["0.1", "0.2"], source: .adjusted, x: 0.2, y: 0.1)
        try check(["0.1", "0.2"], type: "GEOMETRY", source: .calibrated, x: 0.2, y: 0.1)
        try check(["0.075", "0.15"], type: "FIDUCIAL", source: .calibrated, x: 0.15, y: 0.075)

        // With a position, XA keeps the rule of RF, and CR that of DX.
        data.values["ImagePositionPatient"] = ["0", "0", "0"]
        let divided = modality == "CR"
        try check(["0.1", "0.2"], type: "GEOMETRY", source: divided ? .magnification : .calibrated,
                  x: divided ? 0.1 : 0.2, y: divided ? 0.05 : 0.1)
        // The storage class of an export is chosen by this list, without them.
        #expect(!RadiographSpacing.applies(to: modality))
    }
}
