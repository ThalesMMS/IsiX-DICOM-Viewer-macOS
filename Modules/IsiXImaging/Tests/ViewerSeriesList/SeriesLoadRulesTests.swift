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

@Suite struct SeriesLoadRulesTests {

    @Test func compressedSeriesLeaveOneProcessorAboveFour() {
        #expect(SeriesLoadRules.compressedDecoders(processors: 0) == 1)
        #expect(SeriesLoadRules.compressedDecoders(processors: 1) == 1)
        #expect(SeriesLoadRules.compressedDecoders(processors: 4) == 4)
        #expect(SeriesLoadRules.compressedDecoders(processors: 5) == 4)
        #expect(SeriesLoadRules.compressedDecoders(processors: 12) == 11)
    }

    @Test func decodedShare() {
        #expect(SeriesLoadRules.decodedShare(decoded: 0, of: 0) == 1)
        #expect(SeriesLoadRules.decodedShare(decoded: 1, of: 4) == 0.25)
        #expect(SeriesLoadRules.decodedShare(decoded: 4, of: 4) == 1)
    }

    @Test func orientations() {
        let axial: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        let coronal: [Float] = [1, 0, 0, 0, 0, -1, 0, 1, 0]
        #expect(SeriesLoadRules.compareOrientations(axial, axial) == (true, true))
        #expect(SeriesLoadRules.compareOrientations(axial, coronal) == (false, true))
        #expect(SeriesLoadRules.compareOrientations(axial, [Float](repeating: 0, count: 9)) == (false, false))
        #expect(SeriesLoadRules.compareOrientations([Float](repeating: 0, count: 9), [Float](repeating: 0, count: 9)) == (true, false))
    }

    @Test func nearestSliceStaysWithinTheSeries() {
        let ascending: [Float] = [0, 2, 4, 6, 8]
        #expect(SeriesLoadRules.nearestSlice(to: 5.1, sliceLocations: ascending) == 3)
        #expect(SeriesLoadRules.nearestSlice(to: 5, sliceLocations: ascending) == 2, "the first of equally near slices")
        #expect(SeriesLoadRules.nearestSlice(to: 8, sliceLocations: ascending) == 4)
        #expect(SeriesLoadRules.nearestSlice(to: 8.5, sliceLocations: ascending) == nil, "beyond the last slice")
        #expect(SeriesLoadRules.nearestSlice(to: -1, sliceLocations: ascending) == nil, "before the first slice")
        #expect(SeriesLoadRules.nearestSlice(to: 0.5, sliceLocations: ascending) == 0, "the first slice")
        #expect(SeriesLoadRules.nearestSlice(to: 6.9, sliceLocations: [8, 6, 4, 2, 0]) == 1, "a descending series")
        #expect(SeriesLoadRules.nearestSlice(to: 3, sliceLocations: []) == nil)
        #expect(SeriesLoadRules.nearestSlice(to: 8, sliceLocations: [8, 6, 4, 2, 0]) == 0, "the first of a descending series")
        #expect(SeriesLoadRules.flippedIndex(1, count: 5) == 3)
    }

    /// Another series of the study opens at the position (mm) of the image
    /// that was shown, whether the viewer read the former series backwards or
    /// not, for a series recorded from either end, and whether the loader
    /// reversed its list (and has the viewer read it backwards) or not.
    @Test func anotherSeriesOpensAtThePositionShown() {
        let ascending = (0..<300).map { Float($0) }
        for target: Float in [0, 50, 149, 249, 299] {
            for formerIsFlipped in [false, true] {
                for descends in [false, true] {
                    for reversedByLoader in [false, true] {
                        // The former series, the image on screen at `target` in its list.
                        let former = formerIsFlipped ? Array(ascending.reversed()) : ascending
                        let shownBefore = former.firstIndex(of: target) ?? -1

                        let recorded = descends ? Array(ascending.reversed()) : ascending
                        let given = reversedByLoader ? Array(recorded.reversed()) : recorded
                        let index = SeriesLoadRules.nearestSlice(to: former[shownBefore], sliceLocations: given)
                        var shown = SeriesLoadRules.openingIndex(index ?? 0, count: given.count, reversedByLoader: reversedByLoader)
                        // -flipDataSeries: turns the index over and leaves the list.
                        if reversedByLoader { shown = given.count - 1 - shown }
                        #expect(index != nil && given[shown] == target,
                                "at \(target) mm, former flipped \(formerIsFlipped), descending \(descends), reversed \(reversedByLoader): \(given[shown]) mm")
                    }
                }
            }
        }
    }

    /// A stack of 31 slices centred on one point, the plane tilted about the
    /// x axis: what the database records of it (the coordinate of the corner
    /// along the dominant axis) and where its first and last corners are.
    private struct ObliqueSeries {
        let normal: SIMD3<Double>
        let origins: [SIMD3<Double>]
        let locations: [Float]

        init(tilt: Double, fieldOfView: Double, interval: Double, inPlaneShift: Double = 0, descending: Bool = false, table: Bool = false) {
            let angle = tilt * .pi / 180
            let row = SIMD3(1.0, 0, 0), column = SIMD3(0, cos(angle), sin(angle)), normal = SIMD3(0, -sin(angle), cos(angle))
            let step = table ? SIMD3(0, 0, 1.0) : normal   // a tilted gantry: the table moves along z
            let half = fieldOfView / 2
            let origins = (0..<31).map { index -> SIMD3<Double> in
                let along = Double(descending ? 15 - index : index - 15) * interval
                return step * along + column * (inPlaneShift - half) - row * half
            }
            let axis = tilt > 45 ? 1 : 2
            (self.normal, self.origins, self.locations) = (normal, origins, origins.map { Float($0[axis]) })
        }

        var stack: SeriesLoadRules.SliceStack { .init(first: origins[0], last: origins[30], normal: normal) }

        /// Where the series opens when `place` was on screen, in `former`.
        func opens(at place: SIMD3<Double>, from former: ObliqueSeries) -> Int? {
            SeriesLoadRules.nearestSlice(to: place, normal: normal, firstOrigin: origins[0], sliceLocations: locations, reference: former.stack)
        }
    }

    @Test(arguments: [(15.0, 180.0, 240.0, 3.0, 0.0), (20, 240, 220, 5, 0), (30, 160, 200, 4, 0), (45.5, 340, 380, 8, 0),
                      (15, 200, 200, 3, 20), (20, 200, 200, 3, 0), (0, 200, 240, 3, 0)])
    func anObliqueSeriesOpensOnThePlaneShown(tilt: Double, before: Double, after: Double, interval: Double, shift: Double) {
        for descends in [false, true] {
            let former = ObliqueSeries(tilt: tilt, fieldOfView: before, interval: interval)
            let new = ObliqueSeries(tilt: tilt, fieldOfView: after, interval: interval, inPlaneShift: shift, descending: descends)
            for shown in [0, 3, 15, 16, 30] {
                #expect(new.opens(at: former.origins[shown], from: former) == (descends ? 30 - shown : shown))
            }
            // The corners alone, as they were compared, open another level.
            if tilt != 0 && (before != after || shift != 0) {
                #expect(SeriesLoadRules.nearestSlice(to: former.locations[16], sliceLocations: new.locations) != (descends ? 14 : 16))
            }
        }
    }

    @Test func aSeriesTakesThePlaneOfTheOneBesideIt() {
        // Parallel within the tolerance, not identical: by the centre of the image.
        let former = ObliqueSeries(tilt: 20.4, fieldOfView: 180, interval: 4)
        let new = ObliqueSeries(tilt: 20, fieldOfView: 260, interval: 3)
        let centre = former.normal * (4 * 6)
        #expect(new.opens(at: centre, from: former) == 15 + 8)
        #expect(new.opens(at: former.normal * 60, from: former) == nil, "beyond the last slice")
    }

    @Test func aTiltedGantryKeepsItsSlices() {
        let former = ObliqueSeries(tilt: 25, fieldOfView: 220, interval: 5, table: true)
        let new = ObliqueSeries(tilt: 25, fieldOfView: 250, interval: 2.5, table: true)
        for shown in 8...22 {
            #expect(new.opens(at: former.origins[shown], from: former) == 15 + (shown - 15) * 2)
        }
    }

    @Test func theLocationRecordedIsTheOneOfTheCorner() {
        let tilted = ObliqueSeries(tilt: 30, fieldOfView: 200, interval: 4)
        // The centre of slice 15 is at 0, its corner at -100 sin 30.
        let offset = SeriesLoadRules.centreOffset(centreLocation: 0, origin: tilted.origins[15], normal: tilted.normal)
        #expect(abs(offset - 50) < 1e-9)
        #expect(SeriesLoadRules.centreOffset(centreLocation: 12, origin: SIMD3(-100, -100, 12), normal: SIMD3(0, 0, 1)) == 0)
        #expect(SeriesLoadRules.centreOffset(centreLocation: 12, origin: SIMD3(1, 2, 3), normal: SIMD3(0, 0, 0)) == 0)
    }

    @Test func onlyKeyImages() {
        #expect(SeriesLoadRules.showsOnlyKeyImages(listed: [true, true], seriesCount: 5, postprocessed: false))
        #expect(!SeriesLoadRules.showsOnlyKeyImages(listed: [true, false], seriesCount: 5, postprocessed: false))
        #expect(!SeriesLoadRules.showsOnlyKeyImages(listed: [true, true], seriesCount: 2, postprocessed: false), "the whole series")
        #expect(!SeriesLoadRules.showsOnlyKeyImages(listed: [true, true], seriesCount: 5, postprocessed: true))
    }

    @Test func viewersOfOtherPatientsClose() {
        typealias Patient = SeriesLoadRules.Patient
        let a = Patient(uid: "SILVA-1-1970", id: "1"), b = Patient(uid: "SOUZA-2-1980", id: "2"), c = Patient(uid: "LIMA-3-1990", id: "3")
        #expect(SeriesLoadRules.viewersOfOtherPatients([a, b, a], opened: [b]) == [0, 2])
        #expect(SeriesLoadRules.viewersOfOtherPatients([a, a], opened: [a]).isEmpty, "another study of the same patient")
        #expect(SeriesLoadRules.viewersOfOtherPatients([a, c], opened: []).isEmpty, "an opening that fails closes nothing")
        // A and B selected together, A on screen before: only C goes, whichever opens first.
        #expect(SeriesLoadRules.viewersOfOtherPatients([a, c], opened: [b], chosen: [a, b]) == [1])
        #expect(SeriesLoadRules.viewersOfOtherPatients([a, c], opened: [a, b]) == [1])

        #expect(!Patient(uid: "sílva-1-1970", id: nil).isAnother(than: a), "case and diacritics")
        #expect(!Patient(uid: "SILVA J-1-1970", id: "1").isAnother(than: a), "the same Patient ID under a corrected name")
        #expect(Patient(uid: "X", id: "").isAnother(than: Patient(uid: "Y", id: "")), "an empty Patient ID names nobody")
        #expect(Patient(uid: nil, id: nil).isAnother(than: a))
        #expect(!a.isAnother(than: Patient(uid: nil, id: nil)), "a patient that is not known")
    }

    @Test func tablesASeriesOpensWith() {
        typealias Table = SeriesLoadRules.OpeningTable
        #expect(SeriesLoadRules.colourTable(modality: "PT", isRGB: false, nmAsPET: false, petMode: "B/W Inverse", petDefault: "PET") == Table.named("B/W Inverse"))
        #expect(SeriesLoadRules.colourTable(modality: "PT", isRGB: false, nmAsPET: false, petMode: "Colour", petDefault: "PET") == Table.named("PET"))
        #expect(SeriesLoadRules.colourTable(modality: "PT", isRGB: false, nmAsPET: false, petMode: nil, petDefault: nil) == Table.named(nil))
        #expect(SeriesLoadRules.colourTable(modality: "NM", isRGB: false, nmAsPET: false, petMode: "Colour", petDefault: "PET") == Table.plain)
        #expect(SeriesLoadRules.colourTable(modality: "NM", isRGB: false, nmAsPET: true, petMode: "Colour", petDefault: "PET") == Table.named("PET"))
        #expect(SeriesLoadRules.colourTable(modality: "PT", isRGB: true, nmAsPET: false, petMode: "Colour", petDefault: "PET") == Table.plain)
        #expect(SeriesLoadRules.colourTable(modality: nil, isRGB: false, nmAsPET: true, petMode: "Colour", petDefault: "PET") == Table.plain)

        #expect(SeriesLoadRules.opacityTable(modality: "PT", isRGB: false, nmAsPET: false, petOpacity: true, petDefault: "Logarithmic Table") == Table.named("Logarithmic Table"))
        #expect(SeriesLoadRules.opacityTable(modality: "PT", isRGB: false, nmAsPET: false, petOpacity: false, petDefault: "Logarithmic Table") == Table.plain)
        #expect(SeriesLoadRules.opacityTable(modality: "NM", isRGB: false, nmAsPET: true, petOpacity: true, petDefault: "Log") == Table.named("Log"))
        #expect(SeriesLoadRules.opacityTable(modality: "CT", isRGB: false, nmAsPET: true, petOpacity: true, petDefault: "Log") == Table.plain)

        #expect(SeriesLoadRules.opensTwelveBit(modality: "MG", isRGB: false, automatic: true, displayCanShow: { true }))
        #expect(!SeriesLoadRules.opensTwelveBit(modality: "MG", isRGB: false, automatic: true, displayCanShow: { false }))
        #expect(!SeriesLoadRules.opensTwelveBit(modality: "MG", isRGB: false, automatic: false, displayCanShow: { true }))
        #expect(!SeriesLoadRules.opensTwelveBit(modality: "CT", isRGB: false, automatic: true, displayCanShow: { true }))
        #expect(!SeriesLoadRules.opensTwelveBit(modality: "DX", isRGB: true, automatic: true, displayCanShow: { true }))
    }

    @Test func savedTilingIsTheLastViewerOfTheSeries() {
        let state: [Any] = [
            ["studyInstanceUID": "1.2", "seriesInstanceUID": "1.2.3", "rows": NSNumber(value: 2), "columns": NSNumber(value: 3)],
            "not a viewer",
            ["studyInstanceUID": "1.2", "seriesInstanceUID": "1.2.4", "rows": NSNumber(value: 4), "columns": NSNumber(value: 4)],
            ["studyInstanceUID": "1.2", "seriesInstanceUID": "1.2.3", "rows": "1", "columns": "2"],
        ]
        let found = SeriesLoadRules.savedTiling(in: state, studyUID: "1.2", seriesUID: "1.2.3")
        #expect(found?.rows == 1 && found?.columns == 2)
        #expect(SeriesLoadRules.savedTiling(in: state, studyUID: "1.2", seriesUID: "9") == nil)
        #expect(SeriesLoadRules.savedTiling(in: state, studyUID: nil, seriesUID: "1.2.3") == nil)
    }

    @Test func openingScreenRespectsViewerSelection() {
        let screens = ["main", "upper"]
        #expect(SeriesLoadRules.openingScreen(multipleScreens: 0, screens: screens, viewerScreens: ["upper"]) == "upper")
        #expect(SeriesLoadRules.openingScreen(multipleScreens: 1, screens: screens, viewerScreens: ["main"]) == "main")
        #expect(SeriesLoadRules.openingScreen(multipleScreens: 1, screens: screens, viewerScreens: screens) == "upper")
        #expect(SeriesLoadRules.openingScreen(multipleScreens: 0, screens: screens, viewerScreens: ["upper", "main"]) == "main")
        #expect(SeriesLoadRules.openingScreen(multipleScreens: 1, screens: ["main"], viewerScreens: ["main"]) == "main")
        #expect(SeriesLoadRules.openingScreen(multipleScreens: 0, screens: [String](), viewerScreens: []) == nil)
    }

    @Test func openingScreenAndResampling() {
        #expect(SeriesLoadRules.openingScreen(multipleScreens: 1, screenCount: 2) == 1)
        #expect(SeriesLoadRules.openingScreen(multipleScreens: 1, screenCount: 1) == 0)
        #expect(SeriesLoadRules.openingScreen(multipleScreens: 2, screenCount: 3) == 0)
        #expect(SeriesLoadRules.openingScreen(multipleScreens: 0, screenCount: 3) == 0)

        #expect(SeriesLoadRules.resampleRatio(width: 64, height: 128, smallerOrEqual: 128, destination: 256) == 0.25)
        #expect(SeriesLoadRules.resampleRatio(width: 128, height: 64, smallerOrEqual: 64, destination: 256) == 0.25)
        #expect(SeriesLoadRules.resampleRatio(width: 512, height: 512, smallerOrEqual: 256, destination: 512) == nil)
        #expect(SeriesLoadRules.resampleRatio(width: 0, height: 0, smallerOrEqual: 256, destination: 512) == nil)
    }
}
