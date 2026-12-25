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

@Suite struct OrientationLettersTests {
    @Test func directionsByRegion() {
        let cases: [(String, String, String, String, String)] = [
            ("HEAD", "D", "V", "R", "CD"),
            ("CHEST", "D", "V", "CR", "CD"),
            ("FEMUR", "CR", "CD", "PR", "DI"),
            ("METACARPUS", "D", "PA", "PR", "DI"),
            ("METATARSUS", "D", "PL", "PR", "DI"),
            ("DIGIT", "D", "", "PR", "DI"),
            ("WHOLEBODY", "", "", "", "")
        ]
        for (region, y, minusY, z, minusZ) in cases {
            let context = AnatomicalOrientation(type: "QUADRUPED ", bodyPart: region)
            let letters = context.letters()
            #expect(letters.text((1, 0, 0), inverted: false) == "LE")
            #expect(letters.text((1, 0, 0), inverted: true) == "RT")
            #expect(letters.text((0, 1, 0), inverted: false) == y)
            #expect(letters.text((0, 1, 0), inverted: true) == minusY)
            #expect(letters.text((0, 0, 1), inverted: false) == z)
            #expect(letters.text((0, 0, 1), inverted: true) == minusZ)
            #expect(letters.text((-0.3, 0.8, -0.5), inverted: false) == y + minusZ + "RT")
            #expect(letters.text((-0.3, 0.8, -0.5), inverted: true) == minusY + z + "LE")
            #expect(context.incomplete == (minusY == ""))
        }
    }

    @Test func frameBeforeSharedAndBodyPart() {
        func anatomy(_ code: String) -> FakeDataset {
            let region = FakeDataset(["0008,0100": code, "0008,0102": "SCT"])
            let anatomy = FakeDataset(sequences: ["AnatomicRegionSequence": [region]])
            return FakeDataset(sequences: ["FrameAnatomySequence": [anatomy]])
        }
        let data = FakeDataset(["0010,2210": "QUADRUPED", "0018,0015": "HEAD"], sequences: [
            "SharedFunctionalGroupsSequence": [anatomy("71341001")],
            "Per-frameFunctionalGroupsSequence": [anatomy("36455000"), anatomy("280711000"), FakeDataset()]
        ])
        #expect(AnatomicalOrientation(dataset: data, frame: 0) == .distalForelimb)
        #expect(AnatomicalOrientation(dataset: data, frame: 1) == .distalHindlimb)
        #expect(AnatomicalOrientation(dataset: data, frame: 2) == .proximalLimb)
        #expect(AnatomicalOrientation(type: "QUADRUPED", bodyPart: "HEAD", scheme: "SCT", code: "774007") == .unknown)
        for type in ["BIPED", ""] {
            #expect(AnatomicalOrientation(type: type, bodyPart: "HEAD").letters() == .english)
        }
        let species = FakeDataset(["0010,2201": "Canine", "0018,0015": "HEAD"])
        #expect(AnatomicalOrientation(dataset: species, frame: 0) == .biped)
    }
}
