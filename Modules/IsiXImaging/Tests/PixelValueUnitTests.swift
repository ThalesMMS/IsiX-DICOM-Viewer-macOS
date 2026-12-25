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
@testable import IsiXImaging

@Suite struct PixelValueUnitTests {
    private let ctImage = PixelValueUnit.Description(sopClassUID: "1.2.840.10008.5.1.4.1.1.2", imageType: "ORIGINAL\\PRIMARY\\AXIAL",
                                                     statesRescale: true, isMultiEnergy: false)

    @Test func theStatedUnitIsKept() {
        for description in [ctImage, PixelValueUnit.Description()] {
            #expect(PixelValueUnit.settled(stated: "HU", of: description) == "HU")
            #expect(PixelValueUnit.settled(stated: "houndsfield unit", of: description) == "HU")
            #expect(PixelValueUnit.settled(stated: "Houndsfield Unit", of: description) == "HU")
            #expect(PixelValueUnit.settled(stated: "BQML", of: description) == "BQML")
            #expect(PixelValueUnit.settled(stated: "US", of: description) == "", "unspecified is no unit")
        }
    }

    @Test func aCTImageWithARescaleImpliesHounsfield() {
        #expect(PixelValueUnit.settled(stated: nil, of: ctImage) == "HU")
        #expect(PixelValueUnit.settled(stated: "", of: ctImage) == "HU")
        #expect(PixelValueUnit.settled(stated: " ", of: ctImage) == "HU")

        var localizer = ctImage
        localizer.imageType = "ORIGINAL\\PRIMARY\\LOCALIZER"
        var multiEnergy = ctImage
        multiEnergy.isMultiEnergy = true
        var stored = ctImage
        stored.statesRescale = false
        var enhanced = ctImage
        enhanced.sopClassUID = "1.2.840.10008.5.1.4.1.1.2.1"
        var untyped = ctImage
        untyped.imageType = nil
        #expect(PixelValueUnit.settled(stated: nil, of: untyped) == "HU", "no Image Type is no localizer")
        for other in [localizer, multiEnergy, stored, enhanced, PixelValueUnit.Description()] {
            #expect(PixelValueUnit.settled(stated: nil, of: other) == "")
            #expect(PixelValueUnit.settled(stated: "", of: other) == "")
        }
    }

    /// What an ROI label writes after a statistic: the unit set off by
    /// spaces, and never the text of a missing value.
    @Test func theLabelOfAValueNeverNamesAMissingUnit() {
        func mean(_ rescaleType: String?, suv: Bool = false) -> String {
            String(format: "Mean: %0.3f%@", 45.0, PixelValueUnit.labelSuffix(rescaleType: rescaleType, suvConverted: suv, suv: "SUV"))
        }
        #expect(mean("HU") == "Mean: 45.000 HU ")
        #expect(mean("Gy") == "Mean: 45.000 Gy ")
        #expect(mean("HU", suv: true) == "Mean: 45.000 SUV ")
        #expect(mean(nil, suv: true) == "Mean: 45.000 SUV ")
        // No unit known: the value alone, as for an image that states none.
        #expect(mean(nil) == mean(""))
        #expect(mean(nil).trimmingCharacters(in: .whitespaces) == "Mean: 45.000")
        #expect(!mean(nil).contains("null"))
    }

    @Test func theNameOfAUnitIsEmptyWhenNoneIsKnown() {
        #expect(PixelValueUnit.name(rescaleType: nil, suvConverted: false) == "")
        #expect(PixelValueUnit.name(rescaleType: "", suvConverted: false) == "")
        #expect(PixelValueUnit.name(rescaleType: "HU", suvConverted: false) == "HU")
        #expect(PixelValueUnit.name(rescaleType: "HU", suvConverted: true) == "SUV")
        #expect(PixelValueUnit.name(rescaleType: nil, suvConverted: true, suv: "VCS") == "VCS")
    }

    /// A ratio of two CTs is no longer in HU, nor a PET divided by a reference region in SUV; what a
    /// plugin declares is written, over the unit of the images it computed from.
    @Test func aCalculatedImageHasTheUnitOfItsCalculation() {
        for (rescaleType, suv) in [("HU", false), ("", true), ("HU", true), (nil, false)] as [(String?, Bool)] {
            #expect(PixelValueUnit.name(rescaleType: rescaleType, suvConverted: suv, calculated: "") == "")
            #expect(PixelValueUnit.name(rescaleType: rescaleType, suvConverted: suv, calculated: "ml/100 ml/min") == "ml/100 ml/min")
            #expect(PixelValueUnit.name(rescaleType: rescaleType, suvConverted: suv, calculated: nil)
                    == PixelValueUnit.name(rescaleType: rescaleType, suvConverted: suv))
            #expect(PixelValueUnit.labelSuffix(rescaleType: rescaleType, suvConverted: suv, calculated: "").trimmingCharacters(in: .whitespaces).isEmpty)
        }
        #expect(PixelValueUnit.isHounsfieldCT(rescaleType: "HU", calculated: nil, modality: "CT"))
        #expect(!PixelValueUnit.isHounsfieldCT(rescaleType: "HU", calculated: "", modality: "CT"))
        #expect(!PixelValueUnit.isHounsfieldCT(rescaleType: "HU", calculated: "1/min", modality: "CT"))
        #expect(PixelValueUnit.isHounsfieldCT(rescaleType: "HU", calculated: "HU", modality: "CT"))
    }

    /// The crop of the content a series opens on tells the scanner's table
    /// from the patient only in CT numbers.
    @Test func hounsfieldCTIsACTInHounsfieldUnits() {
        #expect(PixelValueUnit.isHounsfieldCT(rescaleType: "HU", modality: "CT"))
        #expect(!PixelValueUnit.isHounsfieldCT(rescaleType: "", modality: "CT"))
        #expect(!PixelValueUnit.isHounsfieldCT(rescaleType: nil, modality: "CT"))
        #expect(!PixelValueUnit.isHounsfieldCT(rescaleType: "HU", modality: "PT"))
        #expect(!PixelValueUnit.isHounsfieldCT(rescaleType: "HU", modality: nil))
    }
}
