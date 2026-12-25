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

/// The series that the copies of a teaching case are filed in, and the source
/// series that would come back as one.
struct TeachingCaseSeriesTests {
    static let ct = "1.2.840.10008.5.1.4.1.1.2"

    /// The factory settings.
    static func settings(_ change: (inout ImportSettings) -> Void = { _ in }) -> ImportSettings {
        var settings = ImportSettings()
        settings.separateCardiac4D = true
        settings.noLocalizer = true
        settings.combineProjectionSeries = true
        settings.combineProjectionSeriesMode = 1
        change(&settings)
        return settings
    }

    func key(_ tags: [UInt32: String], source: String? = nil, instance: String = "1.9",
             _ settings: ImportSettings = settings()) -> String {
        let dataset = [0x00080016: Self.ct, 0x00080060: "CT", 0x00200011: "4", 0x00200013: "7"].merging(tags) { $1 }
        return TeachingCaseSeries.key(seriesUID: "1.2.3", sourceKey: source, instance: instance, settings: settings) { dataset[$0] }
    }

    @Test func thePhasesOfOneSeriesStaySeparate() {
        let phases = ["TP00", "TP10", "TP20"].map { key([0x00180022: $0]) }
        #expect(phases == ["00000004 1.2.3 00", "00000004 1.2.3 10", "00000004 1.2.3 20"])
        #expect(TeachingCaseSeries.joined(phases.map { (0, $0) }) == [])
        // The phases are not told apart with the preference off.
        let together = Self.settings { $0.separateCardiac4D = false }
        #expect(TeachingCaseSeries.joined(["TP00", "TP10"].map { (0, key([0x00180022: $0], together)) }) == [0, 1])
    }

    @Test func seriesToldApartByWhatTheCopiesLoseAreJoined() {
        let described = Self.settings { $0.useSeriesDescription = true }
        let rows: [(study: Int, key: String?)] = [
            (0, key([:], described)), (0, key([0x00080008: "ORIGINAL\\PRIMARY\\AXIAL"], described)), (0, key([:], described)),
            (1, key([:], described)), (0, nil), (0, nil)
        ]
        #expect(TeachingCaseSeries.joined(rows) == [0, 2])
    }

    @Test func theImagesFiledOneByOneStaySeparate() {
        for modality in ["DX", "CR", "MG"] {
            #expect(key([0x00080060: modality]) != key([0x00080060: modality, 0x00200013: "8"]))
            #expect(key([0x00080060: modality]) == key([0x00080060: modality], instance: "1.10"))
            let combined = Self.settings { $0.combineProjectionSeriesMode = 0 }
            #expect(key([0x00080060: modality], combined) == key([0x00080060: modality, 0x00200011: "9"], combined))
        }
        let ultrasound = Self.settings { $0.oneFileOnSeriesForUS = true }
        #expect(key([0x00080060: "US"], ultrasound) != key([0x00080060: "US"], instance: "1.10", ultrasound))
    }

    @Test func multiframeFilesAreFiledAsTheirOriginals() {
        let frames: [UInt32: String] = [0x00280008: "20"]
        #expect(key(frames) != key(frames, instance: "1.10"))
        let volume = "00000004 1.2.3-volume-64x64x20-1234567890abcdef"
        #expect(key(frames, source: volume) == volume)
        #expect(key(frames, source: volume, instance: "1.10") == volume)
    }

    @Test func theLocalizersOfAStudyAreOneSeries() {
        #expect(key([0x00080008: "ORIGINAL\\PRIMARY\\LOCALIZER"]) == "LOCALIZER")
        #expect(key([0x00080008: "ORIGINAL\\PRIMARY\\AXIAL"]) == "00000004 1.2.3")
    }
}
