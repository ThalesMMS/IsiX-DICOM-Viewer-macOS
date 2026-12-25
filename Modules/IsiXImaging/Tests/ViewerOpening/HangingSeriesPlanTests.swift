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

@Suite struct HangingSeriesPlanTests {
    typealias Plan = HangingSeriesPlan
    private func series(_ uid: String, _ name: String?, _ values: Plan.Values = [:], source: String = "") -> Plan.Candidate {
        .init(uid: uid, source: source, name: name, values: values)
    }

    @Test func legacyCandidatesFallbackAndCellLimit() {
        let seven = ["Scout", "AX FLAIR", "ADC", "AX T1", "SAG T1", "AX T2", "DWI"].enumerated().map {
            series(String($0.offset + 1), $0.element)
        }
        let plan = Plan(seven, names: "AX T1,AX T2,AX FLAIR,DWI,ADC,SAG T1", ignoreCase: false, rules: [])
        #expect(plan.order.map { seven[$0].uid } == ["4", "6", "2", "7", "3", "5", "1"])
        #expect(plan.fallback == [0])
        #expect(ViewerTiling.series(plan.order, comparatives: [], windowsTiling: 0, rows: 3, columns: 2, screens: 1,
                                    repeatSeries: false) == [3, 5, 1, 6, 2, 4])
        let repeated = Plan(seven + [series("8", nil)], names: "T1, t1,Missing, ", ignoreCase: true, rules: [])
        #expect(repeated.decisions.map(\.matches) == [[3, 4], [3], [], []])
        #expect(repeated.order == [4, 3, 0, 1, 2, 5, 6, 7])
    }

    @Test func metadataSelectionIsOrderedAndIndependentOfArrival() {
        let adc = ["modality": "MR", "role": "CURRENT", "sequence": "ADC", "plane": "AXIAL", "imageType": "DERIVED"]
        var dwi = adc
        dwi["sequence"] = "DWI"
        dwi["imageType"] = "ORIGINAL"
        var unknown = adc
        unknown["plane"] = nil
        var prior = adc
        prior["role"] = "PRIOR"
        let inputs = [series("2", "ADC", adc), series("1", "Map", adc, source: "b"),
                      series("1", "Map", adc, source: "a"), series("3", "ADC", dwi),
                      series("4", "ADC", unknown), series("5", "ADC", prior)]
        for list in [inputs, Array(inputs.reversed())] {
            let plan = Plan(list, names: "ADC", ignoreCase: false, rules: [adc, dwi])
            #expect(plan.order.prefix(2).map { list[$0].uid } == ["1", "3"])
            #expect(list[plan.order[0]].source == "a")
            #expect(plan.decisions[0].unknown.map { list[$0].uid } == ["4"])
            #expect(plan.decisions[0].matches.count == 3)
            #expect(plan.fallback.count == 4)
            let reversed = Plan(list, names: nil, ignoreCase: false, rules: [dwi, adc])
            #expect(reversed.order.prefix(2).map { list[$0].uid } == ["3", "1"])
        }
        let absent = Plan(inputs, names: "Map", ignoreCase: false, rules: [["modality": "CT"]])
        #expect(absent.decisions.first?.chosen == nil)
        #expect(absent.decisions.last?.reason == .name("Map"))
        #expect(absent.order.first == 2)
        #expect(!Plan.valid(["unknown": "CT"]))
        #expect(!Plan.valid(["sequence": "FLAIR"]))
        #expect(!Plan.valid([:]))
    }

    @Test func aProtocolChoosesSeriesByANameOrAValidRule() {
        #expect(Plan.choosesSeries(["SeriesOrder": "FLAIR"]))
        #expect(Plan.choosesSeries(["SeriesOrder": " , T2"]))
        #expect(Plan.choosesSeries(["SeriesOrder": "", Plan.preferenceKey: [["plane": "AXIAL"]]]))
        #expect(!Plan.choosesSeries(["SeriesOrder": " , \n"]))
        #expect(!Plan.choosesSeries([Plan.preferenceKey: [["plane": "UPSIDE DOWN"], [:]]]))
        #expect(!Plan.choosesSeries(["WindowsTiling": 11]))
        #expect(!Plan.choosesSeries(nil))
    }

    @Test func sampledHeadersAbstainOnMissingOrMixedEvidence() {
        let axial = [1, 0, 0, 0, 1, 0]
        let sample = Plan.Sample(FakeDataset(["0008,0060": "MR", "0008,0008": ["DERIVED", "PRIMARY", "ADC"],
                                              "0020,0037": axial, "0018,1030": "DWI"]))
        let dwi = Plan.Sample(FakeDataset(["0008,0060": "MR", "0008,0008": ["ORIGINAL", "PRIMARY"],
                                           "0018,9087": 800]))
        let multiframe = Plan.Sample(FakeDataset(["0008,0060": "MR", "0020,0037": axial, "0028,0008": 4]))
        #expect(Plan.metadata([sample], name: "") == ["plane": "AXIAL", "imageType": "DERIVED", "sequence": "ADC"])
        #expect(Plan.metadata([dwi], name: "") == ["imageType": "ORIGINAL", "sequence": "DWI"])
        #expect(Plan.metadata([sample, dwi], name: "").isEmpty)
        #expect(Plan.metadata([multiframe], name: "").isEmpty)
        #expect(Plan.plane([1, 0, 0, 0, 0.6, 0.8]) == "OBLIQUE")
        #expect(Plan.plane([1, 0, 0, 1, 0, 0]) == nil)
        #expect(Plan.plane([1, 0, 0, 0, .nan, 0]) == nil)
    }
}
