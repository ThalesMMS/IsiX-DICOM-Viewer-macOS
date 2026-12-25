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

@Suite struct MRSequenceTests {
    private func sample(_ changes: [String: Any]) -> MRSequence.Sample {
        let header = FakeDataset(["0008,0060": "MR"].merging(changes) { _, new in new })
        return MRSequence.Sample(header)
    }

    @Test func explicitSequenceHints() {
        for (name, expected) in [
            ("ax_t1wi+c", MRSequence.Category.t1), ("T2-TSE", .t2), ("3DTOF", .tof),
            ("SWI_minIP", .swi), ("ADC map", .adc), ("Ax DWI", .dwi)
        ] {
            #expect(MRSequence.classify([sample(["0018,1030": name])]) ==
                    .identified(expected, tags: ["0018,1030"]))
        }
        #expect(MRSequence.classify([sample(["0018,0024": "*ep_b800t"])]) == .identified(.dwi, tags: ["b"]))
        #expect(MRSequence.classify([sample(["0018,9087": 800])]) == .identified(.dwi, tags: ["b"]))
        #expect(MRSequence.classify([sample(["0008,9209": "T2"])]) == .identified(.t2, tags: ["0008,9209"]))
    }

    @Test func derivedDiffusionMaps() {
        let adc = sample(["0008,0008": ["DERIVED", "PRIMARY", "ADC"], "0018,1030": "AX DWI", "0018,9087": 900])
        #expect(MRSequence.classify([adc]) == .identified(.adc, tags: ["0008,0008"]))
        #expect(MRSequence.classify([sample(["0008,103E": "ADC DWI"])]) == .uncertain(.conflicting))
        #expect(MRSequence.classify([sample(["0008,0008": ["DERIVED", "T2"]])]) == .uncertain(.unsupported))
    }

    @Test func incompleteOrContradictorySeries() {
        #expect(MRSequence.classify([]) == .uncertain(.insufficient))
        #expect(MRSequence.classify([sample(["0008,0060": "CT", "0008,103E": "T1"])]) == .uncertain(.notMR))
        #expect(MRSequence.classify([sample(["0018,0080": 3000, "0018,0081": 100])]) == .uncertain(.insufficient))
        #expect(MRSequence.classify([sample(["0018,0024": "T1", "0018,1030": "T2"])]) == .uncertain(.conflicting))
        #expect(MRSequence.classify([sample(["0008,103E": "T1"])], seriesName: "T2") == .uncertain(.conflicting))
        #expect(MRSequence.classify([sample(["0008,103E": "T2*"])]) == .uncertain(.unsupported))
        #expect(MRSequence.classify([sample(["0008,103E": "SCOUT T1"])]) == .uncertain(.unsupported))
        #expect(MRSequence.classify([sample(["0028,0008": 12, "0008,103E": "T2"])]) == .uncertain(.unsupported))
        #expect(MRSequence.classify([sample(["0008,103E": "Ax T12"])]) == .uncertain(.insufficient))
        let first = sample(["0008,103E": "T1", "0018,0081": 20])
        #expect(MRSequence.classify([first, sample(["0008,103E": "T2"])]) == .uncertain(.mixed))
        #expect(MRSequence.classify([first, sample(["0008,103E": "T1", "0018,0081": 95])]) == .uncertain(.mixed))
    }

    @Test func stableSampling() {
        #expect(MRSequence.sampleIndices(count: 0) == [])
        #expect(MRSequence.sampleIndices(count: 4) == [0, 1, 2, 3])
        #expect(MRSequence.sampleIndices(count: 25) == [0, 4, 8, 12, 16, 20, 24])
    }
}
