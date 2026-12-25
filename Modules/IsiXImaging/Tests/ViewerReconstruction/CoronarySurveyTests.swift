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

@Suite struct CoronarySurveyTests {
    private let settings = Stenosis.Settings(vessel: .coronary)
    private func profile(_ dips: [ClosedRange<Double>] = []) -> [Stenosis.Section] {
        (0...80).map { i in
            let z = Double(i) / 2
            let width = (3.5 - z / 40) * (dips.contains(where: { $0.contains(z) }) ? 0.55 : 1)
            let frame = Stenosis.Frame(point: [0, 0, z], tangent: [0, 0, 1], normal: [1, 0, 0])
            return Stenosis.Section(position: z, relativePosition: z / 40, frame: frame,
                                    area: .pi * width * width / 4, minDiameter: width,
                                    centerValue: 400, contour: [[0, width / 2, z]])
        }
    }

    @Test func twoNarrowingsUseSeparateExteriorReferences() throws {
        let dips: [ClosedRange<Double>] = [8...11, 14...17]
        let sections = profile(dips)
        let survey = CoronarySurvey(sections: sections, settings: settings)
        try #require(survey.candidates.count == 2)
        for (candidate, dip) in zip(survey.candidates, dips) {
            #expect(dip.contains(candidate.minimumPosition))
            #expect(candidate.proximal.upperBound < dip.lowerBound)
            #expect(candidate.distal.lowerBound > dip.upperBound)
            let within = sections.filter { (candidate.proximal.lowerBound...candidate.distal.upperBound).contains($0.position) }
            let result = try #require(Stenosis.result(of: within, proximal: candidate.proximal, distal: candidate.distal))
            #expect(abs(result.nascetByDiameter - 45) < 0.01)
            #expect(abs(result.nascetByArea - 69.75) < 0.1)
            #expect(CoronarySurvey.limitations(of: within, settings: settings, proximal: candidate.proximal, distal: candidate.distal).isEmpty)
        }
    }

    @Test func normalTaperNoiseAndCarotidAreNotCandidates() {
        #expect(CoronarySurvey(sections: profile(), settings: settings).candidates.isEmpty)
        #expect(CoronarySurvey(sections: profile([15...15.5]), settings: settings).candidates.isEmpty)
        #expect(CoronarySurvey(sections: profile([15...20]), settings: .init()).candidates.isEmpty)
    }

    @Test func insufficientReferencesAtOriginAndAfterEditing() {
        let sections = profile([0...3])
        let survey = CoronarySurvey(sections: sections, settings: settings)
        #expect(survey.candidates.isEmpty)
        #expect(survey.warnings[.insufficientReference] != nil)
        #expect(CoronarySurvey(sections: Array(sections.prefix(5)), settings: settings).warnings[.insufficientReference] != nil)
        #expect(CoronarySurvey.limitations(of: sections, settings: settings, proximal: 0...5, distal: 4...8).contains(.insufficientReference))
    }

    @Test func gapsAreNamedAndDoNotJoinTwoHalves() {
        var sections = profile([8...11, 27...31])
        sections[20].strutRingMissed = true
        sections[19].area = 0
        sections[21].centerValue = 60
        sections[59].area *= 3
        sections[60].calciumBeside = true
        let survey = CoronarySurvey(sections: sections, settings: settings)
        #expect(survey.candidates.isEmpty)
        #expect(Set(survey.warnings.keys) == Set(CoronarySurvey.Warning.allCases))
    }
}
