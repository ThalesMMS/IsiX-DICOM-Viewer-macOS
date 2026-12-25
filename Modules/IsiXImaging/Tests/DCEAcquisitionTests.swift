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

@Suite struct DCEAcquisitionTests {
    private let sample = DCEFrame(width: 96, height: 80, rgb: false, spacing: [0.8, 1.2],
                                  origin: [12, -17, 2], row: [1, 0, 0], column: [0, 1, 0],
                                  study: "1.2.3", reference: "1.2.4")

    @Test func checksEverySliceInEveryPhase() {
        func failure(_ edit: (inout DCEFrame) -> Void) -> DCEFrame.Failure? {
            DCEFrame.validate(phaseCount: 7, slices: { _ in 4 }) { t, z in
                var p = sample
                p.origin.z += Double(z * 3)
                if t == 5 && z == 3 { edit(&p) }
                return p
            }
        }
        #expect(failure { _ in } == nil)
        let color = failure { $0.rgb = true }
        #expect(color?.problem == .rgb && color?.phase == 5 && color?.slice == 3)
        #expect(failure { $0.slab = true }?.problem == .slab)
        #expect(failure { $0.width += 1 }?.problem == .dimensions)
        #expect(failure { $0.row.x = -1 }?.problem == .orientation)
        #expect(failure { $0.column = .zero }?.problem == .orientation)
        #expect(failure { $0.origin.z += 3 }?.problem == .position)
        #expect(failure { $0.origin.x = .nan }?.problem == .position)
        #expect(failure { $0.spacing.y *= 2 }?.problem == .spacing)
        #expect(failure { $0.study = "9.8.7" }?.problem == .identity)
        #expect(failure { $0.reference = nil }?.problem == .identity)
        #expect(failure { $0.origin.x += 0.009; $0.spacing.y += 0.0009 } == nil)
        for count in [0, 1, 2, 257] {
            #expect(DCEFrame.validate(phaseCount: count, slices: { _ in 1 }, frame: { _, _ in sample })?.problem == .phaseCount)
        }
        #expect(DCEFrame.validate(phaseCount: 7, slices: { $0 == 4 ? 0 : 1 }, frame: { _, _ in sample })?.problem == .sliceCount)
        #expect(DCEFrame.validate(phaseCount: 7, slices: { _ in 1 }, frame: { t, _ in t == 5 ? nil : sample })?.problem == .missing)
        let otherPatient = DCEFrame.validate(phaseCount: 7, slices: { _ in 4 },
                                             sameStudy: { $0 != 6 || $1 != 3 }, frame: { _, _ in sample })
        #expect(otherPatient?.problem == .identity && otherPatient?.phase == 6 && otherPatient?.slice == 3)
    }

    @Test func refusesMixedDatesAndNormalizesZoneOffsets() {
        func clock(_ records: [[String: String]]) -> DCETimeline {
            DCETimeline.resolve(acquisition: [nil, nil, nil], filed: []) { records }
        }
        let times = ["090000", "090007", "090014"].map { ["AcquisitionTime": $0] }
        var partial = times
        partial[0]["AcquisitionDate"] = "20260101"
        partial[2]["AcquisitionDate"] = "20260102"
        #expect(clock(partial).source == .index && clock(partial).problem == .missing)
        var shifted = times
        shifted[0]["TimezoneOffsetFromUTC"] = "+0100"
        shifted[1]["TimezoneOffsetFromUTC"] = "+0100"
        #expect(clock(shifted).source == .index && clock(shifted).problem == .invalid)
        shifted[2]["TimezoneOffsetFromUTC"] = "+0200"
        #expect(clock(shifted).source == .index && clock(shifted).problem == .invalid)
        shifted[2]["AcquisitionTime"] = "100014"
        #expect(clock(shifted).seconds == [0, 7, 14])
        let malformed = ["090000", "090007", "090014"].map { ["AcquisitionDateTime": "20260101" + $0 + "++100"] }
        #expect(clock(malformed).source == .index && clock(malformed).problem == .invalid)
        var frameTimes = times
        frameTimes[0]["FrameAcquisitionDateTime"] = "20260101090000"
        frameTimes[1]["FrameAcquisitionDateTime"] = "20260101090005+0000"
        frameTimes[2]["FrameAcquisitionDateTime"] = "20260101090010+0000"
        #expect(clock(frameTimes).source == .acquisitionTime && clock(frameTimes).seconds == [0, 7, 14])
    }

    @Test func coherentClockAndRollover() {
        let missing = [Date?](repeating: nil, count: 3)
        let dates: [Date?] = [Date(timeIntervalSince1970: 10), Date(timeIntervalSince1970: 14), Date(timeIntervalSince1970: 18)]
        let axis = DCETimeline.resolve(acquisition: dates, filed: missing) {
            Issue.record("Read the files although all viewer times were present")
            return []
        }
        #expect(axis.seconds == [0, 4, 8] && axis.source == .viewer)
        let midnight = DCETimeline.resolve(acquisition: missing, filed: dates) {
            ["235958.750", "235959.5", "000000.250"].map { ["AcquisitionTime": $0] }
        }
        #expect(midnight.seconds == [0, 0.75, 1.5] && !midnight.irregular)
        let fixedDate = DCETimeline.resolve(acquisition: missing, filed: dates) {
            ["235959", "000000", "000001"].map { ["AcquisitionDate": "20261218", "AcquisitionTime": $0] }
        }
        #expect(fixedDate.seconds == [0, 1, 2])
        let dateOnly = DCETimeline.resolve(acquisition: missing, filed: dates) {
            Array(repeating: ["AcquisitionDate": "20261218"], count: 3)
        }
        #expect(dateOnly.seconds == nil && dateOnly.problem == .missing)
        let dt = DCETimeline.resolve(acquisition: missing, filed: dates) {
            ["20260101015957+0200", "20260101005959+0100", "20260101000003+0000"].map { ["AcquisitionDateTime": $0] }
        }
        #expect(dt.seconds == [0, 2, 6] && dt.irregular)
        for times in [["090000", "090007", "090007"], ["090000", "090007", "090006"],
                      ["090000", "09", "090014"], ["090000", "090007", "119090"]] {
            let ambiguous = DCETimeline.resolve(acquisition: missing, filed: dates) {
                times.map { ["AcquisitionTime": $0] }
            }
            #expect(ambiguous.source == .index && ambiguous.seconds == nil)
            #expect(ambiguous.overriding(interval: 3.5, phases: 3).seconds == [0, 3.5, 7])
            #expect(ambiguous.overriding(interval: nil, phases: 3).seconds == nil)
        }
    }
}

@Suite struct DCEMetricsTests {
    private let signal: [Double] = [100, 100, 180, 250, 214, 170, 155]
    private let clock: [Double] = [0, 7, 14, 21, 28, 35, 42]

    @Test func expectedMeasuresAndParameterChanges() throws {
        let first = DCEParameters(baselineCount: 2, earlyPhase: 2, subtractionPhase: 6, seconds: clock)
        let values = first.measure(signal)
        let expected: [(DCEMetric, Double)] = [(.baseline, 100), (.early, 80), (.peak, 150), (.washIn, 80.0 / 7),
                                                (.timeToPeak, 14), (.washOut, 38), (.auc, 280), (.subtraction, 55)]
        for (name, reference) in expected {
            let value = try #require(values[name])
            #expect(abs(value - reference) < 0.001)
        }
        let later = DCEParameters(baselineCount: 2, earlyPhase: 3, subtractionPhase: 3, seconds: clock).measure(signal)
        #expect(later[.auc] == 1085 && later[.subtraction] == 150)
        let other = DCEParameters(baselineCount: 3, earlyPhase: 3, subtractionPhase: 5, seconds: clock).measure(signal)
        let peak = try #require(other[.peak])
        #expect(abs(peak - 97.36842) < 0.001)
        let uneven = DCEParameters(baselineCount: 2, earlyPhase: 2, subtractionPhase: 6, seconds: [0, 7, 9, 14, 21, 28, 35])
        let exact = uneven.measure(signal)
        #expect(exact[.timeToPeak] == 7 && exact[.auc] == 80 && exact[.washIn] == 40)
    }

    @Test func unknownClockAndMissingSamplesAreDistinctFromZero() {
        let indices = DCEParameters(baselineCount: 2, earlyPhase: 2, subtractionPhase: 6, seconds: nil)
        let values = indices.measure(signal)
        #expect(values[.peak] == 150 && values[.washOut] == 38)
        #expect(values[.washIn] == nil && values[.timeToPeak] == nil && values[.auc] == nil)
        #expect(indices.measure([100,100,110,125,150,170,190])[.washOut] == 0)
        #expect(indices.measure([100,100,100,100,100,100,100])[.washOut] == nil)
        let threshold = DCEParameters(baselineCount: 2, earlyPhase: 2, subtractionPhase: 3, seconds: nil)
        #expect(threshold.measure([100,100,110,100])[.washOut] == nil)
        #expect(threshold.measure([100,100,110.001,100])[.washOut] != nil)
        for invalid in [[0,0,0,0,0,0,0], [-1,-1,0,1,1,1,1], [100,100,100,100,100,100,.nan],
                        [100,.infinity,100,100,100,100,100], [100,100,100]] as [[Double]] {
            let output = indices.measure(invalid)
            #expect(DCEMetric.allCases.allSatisfy { output[$0] == nil })
        }
        for choice in [(0,2,6), (7,6,6), (2,1,6), (2,7,6), (2,2,7), (2,2,-1)] {
            let p = DCEParameters(baselineCount: choice.0, earlyPhase: choice.1, subtractionPhase: choice.2, seconds: nil)
            #expect(!p.valid(for: signal.count))
        }
    }
}
