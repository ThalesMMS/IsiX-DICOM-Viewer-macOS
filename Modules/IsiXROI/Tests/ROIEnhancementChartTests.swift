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

@Suite struct ROIEnhancementChartTests {

    typealias Chart = ROIEnhancementChart

    /// A vessel that enhances from 40 to 220 and washes out over eight
    /// phases two seconds apart, and a muscle that barely changes.
    static let vessel = Chart.Series(name: "vessel", samples: zip([0.0, 2, 4, 6, 8, 10, 12, 14], [40.0, 80, 150, 220, 200, 140, 90, 60]).map {
        Chart.Sample(time: $0, minimum: $1 - 12, mean: $1, maximum: $1 + 15)
    })
    static let muscle = Chart.Series(name: "muscle, left", samples: [0.0, 2, 4, 6, 8, 10, 12, 14].map {
        Chart.Sample(time: $0, minimum: 48.25, mean: 55.5, maximum: 61.125)
    })

    static func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    // MARK: Axes

    @Test func stepsAreOneTwoOrFiveTimesAPowerOfTen() {
        #expect(Chart.step(over: 207, intervals: 5).step == 50)
        #expect(Chart.step(over: 14, intervals: 6).step == 5)
        #expect(Chart.step(over: 10, intervals: 5).step == 2)
        #expect(Chart.step(over: 100, intervals: 5).step == 20)
        #expect(Self.close(Chart.step(over: 1, intervals: 5).step, 0.2))
        #expect(Chart.step(over: 1, intervals: 5).exponent == -1)
        #expect(Self.close(Chart.step(over: 0.013, intervals: 5).step, 0.005))
        #expect(Chart.step(over: 0.013, intervals: 5).exponent == -3)
        #expect(Chart.step(over: 9.6, intervals: 5).step == 2)
        #expect(Chart.step(over: 48, intervals: 5).step == 10)
        #expect(Chart.step(over: 0, intervals: 5).step == 1)
        #expect(Chart.step(over: .nan, intervals: 5).step == 1)
    }

    @Test func theValueAxisHoldsEveryMinimumAndMaximumBetweenRoundMarks() throws {
        let axis = try #require(Chart.valueAxis(of: [Self.vessel, Self.muscle]))
        // From 28 (40 - 12) to 235 (220 + 15).
        #expect(axis.lower == 0)
        #expect(axis.upper == 250)
        #expect(axis.ticks == [0, 50, 100, 150, 200, 250])
        #expect(axis.decimals == 0)
        #expect(axis.position(of: 0) == 0)
        #expect(axis.position(of: 250) == 1)
        #expect(axis.position(of: 125) == 0.5)
    }

    @Test func theValueAxisOfNegativeAndFractionalValues() throws {
        let hounsfield = Chart.Series(name: "air", samples: [Chart.Sample(time: 0, minimum: -1012, mean: -998, maximum: -985),
                                                             Chart.Sample(time: 1, minimum: -1003, mean: -990, maximum: -971)])
        let axis = try #require(Chart.valueAxis(of: [hounsfield]))
        #expect(axis.lower == -1020)
        #expect(axis.upper == -970)
        #expect(axis.ticks == [-1020, -1010, -1000, -990, -980, -970])

        let uptake = Chart.Series(name: "lesion", samples: [Chart.Sample(time: 0, minimum: 1.12, mean: 1.31, maximum: 1.48),
                                                            Chart.Sample(time: 1, minimum: 1.2, mean: 1.52, maximum: 1.93)])
        let small = try #require(Chart.valueAxis(of: [uptake]))
        #expect(Self.close(small.lower, 1))
        #expect(Self.close(small.upper, 2))
        #expect(small.ticks.count == 6)
        #expect(small.decimals == 1)
        #expect(small.label(small.ticks[1], locale: Locale(identifier: "en_US_POSIX")) == "1.2")
        #expect(small.label(small.ticks[1], locale: Locale(identifier: "pt_BR")) == "1,2")
    }

    @Test func valuesThatAreAllOneGetRoomOnBothSides() throws {
        let flat = Chart.Series(name: "water", samples: [Chart.Sample(time: 0, minimum: 0, mean: 0, maximum: 0),
                                                         Chart.Sample(time: 1, minimum: 0, mean: 0, maximum: 0)])
        let axis = try #require(Chart.valueAxis(of: [flat]))
        #expect(axis.lower < 0 && axis.upper > 0)
        #expect(Self.close(axis.position(of: 0), 0.5))
        #expect(axis.label(-0.0001, locale: Locale(identifier: "en_US_POSIX")) == axis.label(0, locale: Locale(identifier: "en_US_POSIX")))

        let high = Chart.Series(name: "bone", samples: [Chart.Sample(time: 0, minimum: 1000, mean: 1000, maximum: 1000)])
        let wide = try #require(Chart.valueAxis(of: [high]))
        #expect(wide.lower <= 950 && wide.upper >= 1050)
        #expect(wide.ticks.count >= 2)
    }

    @Test func theTimeAxisRunsFromTheFirstPhaseToTheLast() throws {
        let axis = try #require(Chart.timeAxis(of: [Self.vessel, Self.muscle], kind: .seconds))
        #expect(axis.lower == 0)
        #expect(axis.upper == 14)
        #expect(axis.ticks == [0, 5, 10])
        #expect(axis.decimals == 0)
        #expect(axis.position(of: 7) == 0.5)

        // Times that do not start at a round value keep their ends; the marks are round.
        let late = Chart.Series(name: "late", samples: [Chart.Sample(time: 0.4, minimum: 1, mean: 2, maximum: 3),
                                                        Chart.Sample(time: 2.9, minimum: 1, mean: 2, maximum: 3)])
        let fine = try #require(Chart.timeAxis(of: [late], kind: .seconds))
        #expect(fine.lower == 0.4 && fine.upper == 2.9)
        #expect(fine.ticks.map { (($0 * 10).rounded()) / 10 } == [0.5, 1, 1.5, 2, 2.5])
        #expect(fine.decimals == 1)
    }

    @Test func phasesAreMarkedWhole() throws {
        let three = Chart.Series(name: "roi", samples: (0..<3).map { Chart.Sample(time: Double($0), minimum: 1, mean: 2, maximum: 3) })
        let axis = try #require(Chart.timeAxis(of: [three], kind: .phase))
        #expect(axis.ticks == [0, 1, 2])
        #expect(axis.decimals == 0)
        // The same times as seconds may be marked between the phases.
        let seconds = try #require(Chart.timeAxis(of: [three], kind: .seconds))
        #expect(seconds.ticks.count == 5)
        #expect(seconds.decimals == 1)

        let forty = Chart.Series(name: "roi", samples: (0..<40).map { Chart.Sample(time: Double($0), minimum: 1, mean: 2, maximum: 3) })
        #expect(try #require(Chart.timeAxis(of: [forty], kind: .phase)).ticks == [0, 10, 20, 30])
    }

    @Test func timesThatAreAllOneStillMakeAnAxis() throws {
        let still = Chart.Series(name: "roi", samples: [Chart.Sample(time: 3, minimum: 1, mean: 2, maximum: 3),
                                                        Chart.Sample(time: 3, minimum: 2, mean: 3, maximum: 4)])
        let axis = try #require(Chart.timeAxis(of: [still], kind: .seconds))
        #expect(axis.lower == 3 && axis.upper == 4)
        #expect(axis.position(of: 3) == 0)
    }

    @Test func noFiniteSampleMakesNoAxis() {
        let broken = Chart.Series(name: "roi", samples: [Chart.Sample(time: 0, minimum: .nan, mean: .nan, maximum: .nan)])
        #expect(Chart.valueAxis(of: [broken]) == nil)
        #expect(Chart.timeAxis(of: [broken], kind: .seconds) == nil)
        #expect(Chart.valueAxis(of: []) == nil)
        #expect(Chart.timeAxis(of: [Chart.Series(name: "empty", samples: [])], kind: .phase) == nil)
    }

    // MARK: Curves

    @Test func theMeanAndTheBandBetweenMinimumAndMaximum() throws {
        let time = try #require(Chart.timeAxis(of: [Self.vessel], kind: .seconds))
        let value = try #require(Chart.valueAxis(of: [Self.vessel]))
        let mean = Chart.line(Self.vessel, .mean, time: time, value: value)
        #expect(mean.count == 8)
        #expect(mean[0] == Chart.Point(x: 0, y: 40.0 / 250))
        #expect(mean[7] == Chart.Point(x: 1, y: 60.0 / 250))
        #expect(Self.close(mean[3].x, 6.0 / 14) && Self.close(mean[3].y, 220.0 / 250))

        let band = Chart.band(Self.vessel, time: time, value: value)
        #expect(band.count == 16)
        // The maximum forward, then the minimum back to the first phase.
        #expect(band[0] == Chart.Point(x: 0, y: 55.0 / 250))
        #expect(band[7] == Chart.Point(x: 1, y: 75.0 / 250))
        #expect(band[8] == Chart.Point(x: 1, y: 48.0 / 250))
        #expect(band[15] == Chart.Point(x: 0, y: 28.0 / 250))
    }

    @Test func aSampleThatIsNotFiniteIsLeftOutOfTheCurve() throws {
        var gap = Self.vessel
        gap.samples[2].mean = .nan
        let time = try #require(Chart.timeAxis(of: [gap], kind: .seconds))
        let value = try #require(Chart.valueAxis(of: [gap]))
        #expect(Chart.line(gap, .mean, time: time, value: value).count == 7)
        #expect(Chart.band(gap, time: time, value: value).count == 14)
        #expect(gap.segments.map { $0.samples.count } == [2, 5])
        #expect(gap.segments.map { $0.name } == [gap.name, gap.name])
        gap.samples[0].mean = .infinity
        gap.samples[7].mean = .nan
        #expect(gap.segments.map { $0.samples.count } == [1, 4])
        #expect(Chart.timeAxis(of: [gap], kind: .seconds) == time)
        #expect(Chart.rows([gap], axis: .seconds).count == 9)
    }

    // MARK: Phases and colours

    @Test func phasesAreCountedFromOneWhereTheyAreShown() throws {
        #expect(Chart.shownTime(0, axis: .phase) == 1)
        #expect(Chart.shownTime(7, axis: .phase) == 8)
        #expect(Chart.shownTime(0, axis: .seconds) == 0)
        #expect(Chart.shownTime(12.5, axis: .seconds) == 12.5)

        // Three phases measured at 0, 1 and 2 are charted and written as 1, 2 and 3.
        let measured = [0.0, 1, 2]
        let shown = Chart.Series(name: "roi", samples: measured.map {
            Chart.Sample(time: Chart.shownTime($0, axis: .phase), minimum: 1, mean: 2, maximum: 3)
        })
        let axis = try #require(Chart.timeAxis(of: [shown], kind: .phase))
        #expect(axis.lower == 1 && axis.upper == 3)
        #expect(axis.ticks == [1, 2, 3])
        #expect(Chart.rows([shown], axis: .phase).dropFirst().map { $0[0] } == ["1", "2", "3"])

        let forty = Chart.Series(name: "roi", samples: (0..<40).map {
            Chart.Sample(time: Chart.shownTime(Double($0), axis: .phase), minimum: 1, mean: 2, maximum: 3)
        })
        #expect(try #require(Chart.timeAxis(of: [forty], kind: .phase)).ticks == [10, 20, 30, 40])
    }

    @Test func aROIWithAColourOfItsOwnKeepsIt() {
        let green = Chart.Colour(red: 0, green: 1, blue: 0), purple = Chart.Colour(red: 0.5, green: 0, blue: 0.5)
        #expect(Chart.curveColours(own: [green, purple], dark: false) == [green, purple])
        #expect(Chart.curveColours(own: [green], dark: true) == [green])
        #expect(Chart.curveColours(own: [], dark: false).isEmpty)
    }

    @Test func roisThatShareAColourGetOneEachFromThePalette() {
        let green = Chart.Colour(red: 0, green: 1, blue: 0), purple = Chart.Colour(red: 0.5, green: 0, blue: 0.5)
        let light = Chart.palette.map(\.light), dark = Chart.palette.map(\.dark)

        // Three default ROIs, no colour kept: the palette from its first colour.
        #expect(Chart.curveColours(own: [green, green, green], dark: false) == Array(light.prefix(3)))
        #expect(Chart.curveColours(own: [green, green, green], dark: true) == Array(dark.prefix(3)))

        // The one with a colour of its own keeps it, wherever it stands; the others take the palette in their order.
        #expect(Chart.curveColours(own: [green, purple, green], dark: false) == [light[0], purple, light[1]])
        // Two pairs: four colours, all different.
        let pairs = Chart.curveColours(own: [green, purple, purple, green], dark: false)
        #expect(pairs == Array(light.prefix(4)))
        // A colour that differs by less than a screen shows is the same colour.
        let nearly = Chart.Colour(red: 0.001, green: 0.999, blue: 0)
        #expect(Chart.curveColours(own: [green, nearly], dark: false) == Array(light.prefix(2)))
    }

    @Test func thePaletteLeavesOutWhatIsTooNearAColourThatIsKept() {
        let green = Chart.Colour(red: 0, green: 1, blue: 0)
        let light = Chart.palette.map(\.light)
        // A ROI nearly of the palette's first blue keeps its colour: the others start at the second colour.
        let blue = Chart.Colour(red: 0.16, green: 0.5, blue: 0.9)
        #expect(blue.distance(to: light[0]) < Chart.paletteClearance)
        #expect(Chart.curveColours(own: [blue, green, green], dark: false) == [blue, light[1], light[2]])
    }

    @Test func thePaletteIsEightColoursToldApartAndComesAgainPastThem() {
        #expect(Chart.palette.count == 8)
        for mode in [Chart.palette.map(\.light), Chart.palette.map(\.dark)] {
            for (index, colour) in mode.enumerated() {
                for other in mode.dropFirst(index + 1) { #expect(colour.distance(to: other) > 0.15) }
            }
        }
        let green = Chart.Colour(red: 0, green: 1, blue: 0)
        let ten = Chart.curveColours(own: Array(repeating: green, count: 10), dark: false)
        #expect(Array(ten.prefix(8)) == Chart.palette.map(\.light))
        #expect(ten[8] == ten[0] && ten[9] == ten[1])
    }

    // MARK: Legend

    @Test func theLegendWrapsAtTheWidthOfTheChart() {
        let placed = Chart.legend(widths: [60, 80, 50, 120], spacing: 16, available: 200)
        #expect(placed == [Chart.LegendPlacement(row: 0, x: 0), Chart.LegendPlacement(row: 0, x: 76),
                           Chart.LegendPlacement(row: 1, x: 0), Chart.LegendPlacement(row: 1, x: 66)])
        // An entry that ends exactly at the width stays on its row.
        #expect(Chart.legend(widths: [100, 84], spacing: 16, available: 200).map(\.row) == [0, 0])
        #expect(Chart.legend(widths: [100, 85], spacing: 16, available: 200).map(\.row) == [0, 1])
        // An entry wider than a row has a row to itself, and no empty row before it.
        #expect(Chart.legend(widths: [300, 40, 300], spacing: 16, available: 200)
                == [Chart.LegendPlacement(row: 0, x: 0), Chart.LegendPlacement(row: 1, x: 0), Chart.LegendPlacement(row: 2, x: 0)])
        #expect(Chart.legend(widths: [], spacing: 16, available: 200).isEmpty)
    }

    // MARK: CSV

    @Test func theFileOfTimedCurves() {
        let short = Chart.Series(name: "vessel", samples: Array(Self.vessel.samples.prefix(2)))
        let other = Chart.Series(name: "muscle, left", samples: Array(Self.muscle.samples.prefix(2)))
        let text = ROICSVExport.csv(Chart.rows([short, other], axis: .seconds))
        #expect(text == "Time (s),ROI,Min,Mean,Max\r\n"
                + "0.000,vessel,28.000,40.000,55.000\r\n"
                + "2.000,vessel,68.000,80.000,95.000\r\n"
                + "0.000,\"muscle, left\",48.250,55.500,61.125\r\n"
                + "2.000,\"muscle, left\",48.250,55.500,61.125\r\n")
        let data = Chart.file([short, other], axis: .seconds)
        #expect(Array(data.prefix(3)) == [0xEF, 0xBB, 0xBF])
        #expect(String(decoding: data.dropFirst(3), as: UTF8.self) == text)
    }

    @Test func theFileOfCurvesWithoutTimesNamesThePhase() {
        let phases = Chart.Series(name: "roi \"a\"", samples: [Chart.Sample(time: 0, minimum: -3.5, mean: 0.25, maximum: 4),
                                                              Chart.Sample(time: 1, minimum: .nan, mean: 1, maximum: 2)])
        #expect(ROICSVExport.csv(Chart.rows([phases], axis: .phase))
                == "Phase,ROI,Min,Mean,Max\r\n0,\"roi \"\"a\"\"\",-3.500,0.250,4.000\r\n1,\"roi \"\"a\"\"\",,1.000,2.000\r\n")
        #expect(Chart.rows([], axis: .phase) == [["Phase", "ROI", "Min", "Mean", "Max"]])
    }

    @Test func theProposedFileName() {
        #expect(Chart.fileName(seriesName: "Perfusion 4D") == "Perfusion 4D ROI Enhancement.csv")
        #expect(Chart.fileName(seriesName: "") == "Series ROI Enhancement.csv")
        #expect(Chart.fileName(seriesName: "  ") == "Series ROI Enhancement.csv")
        #expect(Chart.fileName(seriesName: "AX T1/DCE: 3") == "AX T1-DCE- 3 ROI Enhancement.csv")
    }

    // MARK: Window and curves kept

    @Test func theWindowTitleDropsTheSpacesAViewerPadsItsTitleWith() {
        #expect(Chart.windowTitle(feature: "ROI Enhancement", viewerTitle: "Perfusion (1)         ") == "ROI Enhancement \u{2014} Perfusion (1)")
        #expect(Chart.windowTitle(feature: "ROI Enhancement", viewerTitle: "  Doe^Jane - CT \n") == "ROI Enhancement \u{2014} Doe^Jane - CT")
        #expect(Chart.windowTitle(feature: "ROI Enhancement", viewerTitle: "A  B") == "ROI Enhancement \u{2014} A  B")
        #expect(Chart.windowTitle(feature: "ROI Enhancement", viewerTitle: "") == "ROI Enhancement")
        #expect(Chart.windowTitle(feature: "ROI Enhancement", viewerTitle: "     ") == "ROI Enhancement")
    }

    @Test func curvesAreKeptOnAnotherPhaseOfTheImageTheyWereMeasuredOn() {
        let measured = Chart.Place(slice: 12, phase: 3)
        // The movie stops on a phase the ROI was not drawn in.
        #expect(Chart.keepsCurves(measuredAt: measured, nowAt: Chart.Place(slice: 12, phase: 0)))
        #expect(Chart.keepsCurves(measuredAt: measured, nowAt: Chart.Place(slice: 12, phase: 7)))
        // Where they were measured, no ROI means it was removed.
        #expect(!Chart.keepsCurves(measuredAt: measured, nowAt: measured))
        // Another image has other curves, or none.
        #expect(!Chart.keepsCurves(measuredAt: measured, nowAt: Chart.Place(slice: 11, phase: 3)))
        #expect(!Chart.keepsCurves(measuredAt: measured, nowAt: Chart.Place(slice: 11, phase: 0)))
        // A viewer that never had a ROI, and a viewer whose place is not known.
        #expect(!Chart.keepsCurves(measuredAt: nil, nowAt: Chart.Place(slice: 12, phase: 0)))
        #expect(!Chart.keepsCurves(measuredAt: measured, nowAt: nil))
    }
}
