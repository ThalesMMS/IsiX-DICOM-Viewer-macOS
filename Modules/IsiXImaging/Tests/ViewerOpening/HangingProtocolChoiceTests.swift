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
import IsiXImaging

struct HangingProtocolChoiceTests {
    private static let factory = ["CR", "CT", "DX", "ES", "MG", "MR", "NM", "OT", "PT", "RF", "SC", "US", "XA"]

    /// The default of every modality, and the protocols of `added` after it.
    private func protocols(_ added: [String: [String?]] = [:]) -> [String: [String?]] {
        Dictionary(uniqueKeysWithValues: Self.factory.shuffled().map { ($0, ["Default"] + (added[$0] ?? [])) })
    }

    private func choice(_ study: String, _ description: String? = "Oncology", _ added: [String: [String?]] = [:]) -> String? {
        HangingProtocolChoice(modalities: study, description: description, protocols: protocols(added)).map {
            "\($0.modality) \($0.index)\($0.matchesDescription ? " by name" : "")"
        }
    }

    // A dictionary of the same keys has another order in each case.
    @Test(arguments: 0..<20)
    func aHybridStudyTakesTheDefaultOfItsNuclearModality(_ round: Int) {
        for study in ["CT\\PT", "PT\\CT", "MR\\PT", "NM\\PT\\CT", "SEG\\CT\\PT"] { #expect(choice(study) == "PT 0") }
        for study in ["NM\\CT", "CT\\NM"] { #expect(choice(study) == "NM 0") }
        for study in ["MR\\CT", "CT\\MR"] { #expect(choice(study) == "CT 0") }
        let keys = Self.factory.shuffled()
        #expect(HangingProtocolChoice.modalities(of: "MR\\CT\\NM\\PT", among: keys) == ["PT", "NM", "CT", "MR"])
    }

    @Test func aProtocolOfTheDescriptionComesBeforeADefault() {
        #expect(choice("CT\\PT", "Whole Body PET-CT", ["CT": ["Chest", "pet-ct"]]) == "CT 2 by name")
        #expect(choice("CT\\PT", "Chest", ["CT": ["Chest", "pet-ct"]]) == "CT 1 by name")
        #expect(choice("CT\\PT", "Whole Body PET-CT", ["CT": ["pet-ct"], "PT": ["Whole body"]]) == "PT 1 by name")
        // Of a modality the study does not have, it does not count.
        #expect(choice("CT\\PT", "Whole Body PET-CT", ["MR": ["pet-ct"]]) == "PT 0")
    }

    @Test func aStudyOfOneModalityTakesItsOwn() {
        for modality in Self.factory { #expect(choice(modality) == "\(modality) 0") }
        #expect(choice("MR", "Knee left", ["MR": [nil, "", "knee", "left"]]) == "MR 3 by name")
        #expect(choice("MR", nil) == "MR 0 by name")
        #expect(choice("MR", "", ["MR": [""]]) == "MR 0")
    }

    @Test func aModalityWithoutProtocolsKeepsTheMatchInsideItsText() {
        #expect(choice("OPT") == "PT 0")
        #expect(choice("RTSTRUCT") == "CT 0")
        // Only when none of the study is a key.
        #expect(choice("OCT\\MR") == "MR 0")
        #expect(choice("SEG") == nil)
        #expect(choice("") == nil)
        #expect(HangingProtocolChoice(modalities: "CT\\PT", description: "", protocols: ["PT": [], "CT": ["Default"]])?.modality == "CT")
    }
}
