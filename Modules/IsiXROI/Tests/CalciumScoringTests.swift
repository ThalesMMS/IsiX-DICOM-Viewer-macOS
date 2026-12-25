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
@testable import IsiXROI

// Values worked out by hand. The comparison with the Objective-C the module
// replaced runs outside the package, in tests/.
@Suite struct CalciumScoringTests {
    @Test func thresholdsOfEachScanner() {
        #expect(CalciumScoringScanner.lowerThreshold(ctType: 0) == 90)
        #expect(CalciumScoringScanner.lowerThreshold(ctType: 1) == 130)
        #expect(CalciumScoringScanner.lowerThreshold(ctType: 2) == nil)
    }

    @Test func aSliceStandsForTheTissueNoOtherShows() {
        // Interval and thickness: contiguous, overlapping, stacked downwards, with a gap, not known.
        for (interval, thickness, effective) in [(3, 3, 3), (1.5, 3, 1.5), (-1.5, 3, 1.5), (5, 3, 3), (0, 3, 3), (.nan, 3, 3)] as [(Double, Double, Double)] {
            #expect(CalciumScoringSlice.effectiveThickness(interval: interval, thickness: thickness) == effective)
        }
        #expect(CalciumScoringSlice.effectiveThickness(interval: 3, thickness: 0) == nil)
        #expect(CalciumScoringSlice.effectiveThickness(interval: 0, thickness: 0) == nil)
        #expect(CalciumScoringSlice.effectiveThickness(interval: 3, thickness: .nan) == nil)
        // 10 mm2 on four slices of 3 mm every 1.5 mm: 6 mm of tissue.
        let volume = (0..<4).reduce(0.0) { sum, _ in sum + 10 * (CalciumScoringSlice.effectiveThickness(interval: 1.5, thickness: 3) ?? 0) }
        #expect(volume == 60)
    }

    @Test func aLesionWithoutThicknessLeavesItsVesselUnknown() {
        let measures: [String: [CalciumScoreSums]] = ["A": [CalciumScoreSums(score: 1, mass: 2, volume: 3), .unknown],
                                                      "B": [CalciumScoreSums(score: 4, mass: 5, volume: 6)]]
        let result = CalciumScoreTotals.compute(rowNames: ["A", "B", "C", "Total"], totalName: "Total") { measures[$0] ?? [] }
        #expect(result.rows.map { $0?.isKnown } == [false, true, true, false])
        #expect(result.rows[1] == CalciumScoreSums(score: 4, mass: 5, volume: 6))
        #expect(result.total?.isKnown == false)
    }

    @Test func totalsStopAtTheTotalRow() {
        let measures: [String: [CalciumScoreSums]] = [
            "A": [CalciumScoreSums(score: 1, mass: 2, volume: 3), CalciumScoreSums(score: 10, mass: 20, volume: 30)],
            "B": [],
            "C": [CalciumScoreSums(score: 100, mass: 0, volume: 0)],
        ]
        let result = CalciumScoreTotals.compute(rowNames: ["A", "B", "Total", "C"], totalName: "Total") { measures[$0] ?? [] }
        #expect(result.rows[0] == CalciumScoreSums(score: 11, mass: 22, volume: 33))
        #expect(result.rows[1] == .zero)
        #expect(result.rows[2] == CalciumScoreSums(score: 11, mass: 22, volume: 33))
        #expect(result.rows[3] == nil)
        #expect(result.total == CalciumScoreSums(score: 11, mass: 22, volume: 33))
        #expect(CalciumScoreTotals.compute(rowNames: ["Total"], totalName: "Total") { _ in [] }.total == nil)
    }

    @Test func vesselRowsAndColours() {
        #expect(CalciumScoringVessels.insertionIndex(forName: "Plaque", rowNames: ["A", "B", "Total"]) == 2)
        #expect(CalciumScoringVessels.insertionIndex(forName: "B", rowNames: ["A", "B", "Total"]) == nil)
        // A name is a name: a mark in it does not stand for the other vessels.
        #expect(CalciumScoringVessels.insertionIndex(forName: "?", rowNames: ["A", "B", "Total"]) == 2)
        let row = CalciumScoringVessels.row(name: "A")
        #expect(row["vesselName"] as? String == "A")
        #expect((row["score"] as? NSNumber)?.floatValue == 0)
        let colour = CalciumScoringColor.color(roiName: "LAD", leftCoronary: "LCA", leftAnteriorDescending: "LAD",
                                               leftCircumflex: "LCX", rightCoronary: "RCA")
        #expect(colour == (0, 0, 65535))
    }

    /// The table in Portuguese, of lesions saved in it, in English and in German.
    private let names = CalciumScoringNames(
        arteries: [("Artéria Coronária Esquerda", ["Left Coronary Artery", "Linke Koronararterie", "Artéria Coronária Esquerda"]),
                   ("Artéria Coronária Direita", ["Right Coronary Artery", "Rechte Koronararterie", "Artéria Coronária Direita"])],
        previews: ["Segmentation Preview", "Segmentierungsvorschau", "Visualização da segmentação"])

    @Test func aLesionCountsForItsVesselInAnyLanguage() {
        for name in ["Left Coronary Artery", "Linke Koronararterie", "Artéria Coronária Esquerda"] {
            #expect(names.vessel(of: name) == "Artéria Coronária Esquerda")
        }
        #expect(names.vessel(of: "Rechte Koronararterie") == "Artéria Coronária Direita")
        // A vessel the user typed is its own row, whatever it looks like.
        for name in ["Graft", "Left*", "left coronary artery", ""] { #expect(names.vessel(of: name) == name) }
        for name in ["Segmentation Preview", "Segmentierungsvorschau", "Visualização da segmentação"] { #expect(names.vessel(of: name) == nil) }
        // A text two languages use for different arteries is the one the table shows.
        let shared = CalciumScoringNames(arteries: [("A", ["A", "B"]), ("B", ["B"])], previews: ["A"])
        #expect(shared.vessel(of: "B") == "B" && shared.vessel(of: "A") == "A")
    }

    @Test func lesionsAreTheScoredMasksOfEveryVessel() {
        #expect(names.isLesion(named: "Left Coronary Artery", isMask: true, isScored: true))
        #expect(names.isLesion(named: "Graft", isMask: true, isScored: true))
        // An annotation or a mask painted by hand may have the name of a vessel.
        #expect(!names.isLesion(named: "Graft", isMask: true, isScored: false))
        #expect(!names.isLesion(named: "Left Coronary Artery", isMask: false, isScored: true))
        #expect(!names.isLesion(named: "Segmentierungsvorschau", isMask: true, isScored: true))
    }

    @Test func onlyConfirmedEditableLesionsAreReplaced() {
        func plan(_ masks: [String], committing: Bool) -> [String]? {
            CalciumScoringOverlap.replacements(
                among: masks, committing: committing,
                belongsToScore: { !$0.hasPrefix("reference") },
                isLocked: { $0.hasSuffix("locked") },
                intersects: { !$0.hasPrefix("adjacent") })
        }
        let masks = ["reference", "reference-locked", "editable", "adjacent-locked"]
        #expect(plan(masks, committing: false) == [])
        #expect(plan(masks, committing: true) == ["editable"])
        #expect(plan(masks + ["locked"], committing: false) == [])
        #expect(plan(masks + ["locked"], committing: true) == nil)
        #expect(plan(["locked"] + masks, committing: true) == nil)
    }

    @Test func ageAndOverlap() {
        #expect(CalciumScoringReport.age(years: 40, months: 3, days: 2) == "40 Y")
        #expect(CalciumScoringReport.age(years: 0, months: 3, days: 2) == "3 M")
        #expect(CalciumScoringReport.age(years: 0, months: 0, days: 2) == "2 D")
        let values: [Float] = [0, 1], locations: [Float] = [5, 5, 6.7, 7]
        let newValues: [Float] = [2], newLocations: [Float] = [6, 7.9]
        let overlap = values.withUnsafeBufferPointer { v in locations.withUnsafeBufferPointer { l in
            newValues.withUnsafeBufferPointer { nv in newLocations.withUnsafeBufferPointer { nl in
                CalciumScoringOverlap.intersects(values: v, locations: l, newValues: nv, newLocations: nl) } } } }
        #expect(overlap)
        #expect(CalciumScoringOverlap.cInt(.nan) == 0)
        #expect(CalciumScoringOverlap.cInt(-3e9) == Int32.min)
    }
}
