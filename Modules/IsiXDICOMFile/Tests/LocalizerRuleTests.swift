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
import IsiXDICOMFile
import Testing

/// Which images go in the one series of a study's localizers.
struct LocalizerRuleTests {
    static let names = "localizer,scout,survey,locator,tracker"

    func isLocalizer(_ modality: String?, _ imageType: String, _ description: String?, names: String? = names) -> Bool {
        DICOMImportRules.isLocalizer(modality: modality, imageType: imageType.isEmpty ? [] : imageType.components(separatedBy: "\\"),
                                     seriesDescription: description, names: names)
    }

    @Test(arguments: ["BONE SURVEY 1.0", "BONE SURVEY 5.0", "BONE SURVEY COR"])
    func aCTOfAnotherKindIsNotOneWhateverItsDescription(description: String) {
        #expect(!isLocalizer("CT", "ORIGINAL\\PRIMARY\\AXIAL", description))
        #expect(!isLocalizer("CT", "DERIVED\\SECONDARY\\MPR", description))
    }

    @Test(arguments: ["CR", "DX", "DR", "MG", "RF"]) func aRadiographIsOneOnlyByItsImageType(modality: String) {
        #expect(!isLocalizer(modality, "ORIGINAL\\PRIMARY", "XR BONE SURVEY"))
        #expect(!isLocalizer(modality, "", "SKELETAL SURVEY"))
        #expect(isLocalizer(modality, "ORIGINAL\\PRIMARY\\LOCALIZER", nil))
    }

    @Test func theImageTypeSaysSoInAnyModality() {
        #expect(isLocalizer("CT", "ORIGINAL\\PRIMARY\\LOCALIZER", "Topogram"))
        #expect(isLocalizer("CT", "DERIVED\\SECONDARY\\REF", nil))
        #expect(isLocalizer("MR", "ORIGINAL\\PRIMARY\\LOCALIZER", nil))
    }

    @Test func theDescriptionSaysSoWhereNothingElseDoes() {
        #expect(isLocalizer("MR", "ORIGINAL\\PRIMARY\\M\\ND", "Survey"))
        #expect(isLocalizer("MR", "ORIGINAL\\PRIMARY\\M\\ND", "AAHScout"))
        #expect(isLocalizer("CT", "ORIGINAL\\PRIMARY", "Scout") && isLocalizer("CT", "ORIGINAL\\PRIMARY\\", "Scout"))
        #expect(!isLocalizer("MR", "ORIGINAL\\PRIMARY\\M\\ND", "T2 TSE") && !isLocalizer("MR", "", nil))
        #expect(!isLocalizer("MR", "", "Survey", names: nil) && !isLocalizer("MR", "", "Survey", names: ""))
        #expect(isLocalizer("MR", "", "Whole tracker", names: "scout, tracker"))
    }

    /// The space at the end of a name took its last letter along: "loc " was
    /// "lo", which half the exams of a department hold.
    @Test(arguments: ["localizer, loc , scout", "localizer,loc ,scout", "localizer,  loc,\n scout\n", "localizer, , loc\t,scout,", " ,localizer,loc,scout, "])
    func aNameIsComparedWholeWithoutTheSpaceAroundIt(names: String) {
        for description in ["3-plane loc", "SCOUT AP", "Localizer"] {
            #expect(isLocalizer("MR", "", description, names: names) && DICOMImportRules.holdsLocalizerName(description, names: names))
        }
        for description in ["COLUNA LOMBAR", "COLON 1.0 B30f", "AX T1 FLOW", "TORNOZELO DIR", "LOW DOSE CHEST", "T2 TSE"] {
            #expect(!isLocalizer("MR", "", description, names: names) && !DICOMImportRules.holdsLocalizerName(description, names: names))
        }
    }

    @Test(arguments: ["", " ", ",", " , ,\n"]) func aListOfNoNameHoldsNone(names: String) {
        #expect(!isLocalizer("MR", "", "T2 TSE, sag", names: names))
    }
}
