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

@Suite struct OrientationToolTests {

    @Test func stackedOrientationsNameTheirTool() {
        #expect(SliceStackOrientation.axialNegative.tool == .axial)
        #expect(SliceStackOrientation.coronalPositive.tool == .coronal)
        #expect(SliceStackOrientation.sagittalNegative.tool == .sagittal)
        for orientation in [SliceStackOrientation.axialPositive, .axialNegative, .coronalPositive, .coronalNegative,
                            .sagittalPositive, .sagittalNegative] {
            #expect(orientation.tool.rawValue == orientation.orthogonalTag)
        }
    }

    @Test func everyChangeReslicesThenStandsTheSlicesUp() {
        let table: [(OrientationTool, OrientationTool, Int, [SeriesReorientation.Step])] = [
            (.axial, .coronal, 0, []), (.axial, .sagittal, 1, []),
            (.coronal, .axial, 0, [.flipVertically]), (.coronal, .sagittal, 1, [.rotateClockwise]),
            (.sagittal, .axial, 0, [.rotateClockwise, .flipHorizontally]),
            (.sagittal, .coronal, 1, [.rotateClockwise, .flipHorizontally]),
        ]
        for (from, to, direction, steps) in table {
            let change = SeriesReorientation(from: from, to: to)
            #expect(change?.resliceDirection == direction && change?.steps == steps, "\(from) → \(to)")
            #expect(SeriesReorientation(from: Int(from.rawValue), to: Int(to.rawValue)) == change)
        }
        for tool in OrientationTool.allCases { #expect(SeriesReorientation(from: tool, to: tool) == nil) }
    }

    @Test func tagsThatAreNotToolsReslicesNothing() {
        #expect(SeriesReorientation(from: -1, to: 1) == nil)
        #expect(SeriesReorientation(from: 0, to: 3) == nil)
        #expect(SeriesReorientation(from: 65536, to: 1) == nil)
    }

    @Test func thePlaneOfTheFilesIsReadAgainUnlessTheSlicesWereEdited() {
        func way(_ current: Int, _ target: Int, files: Int?, edited: Bool = false, times: Int = 1) -> PlaneChangeWay {
            PlaneChangeWay(from: current, to: target, filesPlane: files, isEdited: edited, timePoints: times)
        }
        // Axial files: away from their plane, between two others, and back from either.
        #expect(way(0, 1, files: 0) == .reslice && way(1, 2, files: 0) == .reslice)
        #expect(way(1, 0, files: 0) == .readFiles && way(2, 0, files: 0) == .readFiles)
        // Coronal files: axial is one more reslice.
        #expect(way(0, 1, files: 1) == .readFiles && way(2, 0, files: 1) == .reslice)
        // A cut in 3D would be undone; the times of a 4D series are not read again one by one.
        #expect(way(1, 0, files: 0, edited: true) == .reslice && way(1, 0, files: 0, times: 3) == .reslice)
        // Slices made in another way are of no plane of files.
        #expect(way(1, 0, files: nil) == .reslice)
        #expect(way(0, 0, files: 0) == .none && way(1, 1, files: nil, edited: true) == .none)
    }

    @Test func flipsTurnTheirAxisAndMoveTheOriginToTheOtherEnd() {
        let axial: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        #expect(SeriesReorientation.orientation(axial, after: .flipVertically) == [1, 0, 0, -0.0, -1, -0.0, 0, 0, 1])
        #expect(SeriesReorientation.orientation(axial, after: .flipHorizontally) == [-1, -0.0, -0.0, 0, 1, 0, 0, 0, 1])
        #expect(SeriesReorientation.orientation(axial, after: .rotateClockwise) == nil)
        #expect(SeriesReorientation.originPixel(after: .flipVertically, width: 4, height: 3)! == (0, -2))
        #expect(SeriesReorientation.originPixel(after: .flipHorizontally, width: 4, height: 3)! == (-3, 0))
        #expect(SeriesReorientation.originPixel(after: .rotateClockwise, width: 4, height: 3) == nil)
    }
}

@Suite struct SliceIntervalCorrectionTests {

    let axial: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]

    @Test func aDescendingStackIsReversedOnlyWhenItFlipsNow() throws {
        let later = try #require(SliceIntervalCorrection(orientation1: axial, orientation2: axial, origin1: [0, 0, 10], origin2: [0, 0, 7.5],
                                                         firstOrigin: [0, 0, 12.5], firstOriginIsDefined: true, spacingBetweenSlices: 0, flipNow: false))
        #expect(later.spacing.orientation == .axialPositive && later.interval == -2.5 && !later.stacksWithoutPosition)
        #expect(!later.reversesStack && later.sliceInterval == -2.5)
        let now = try #require(SliceIntervalCorrection(orientation1: axial, orientation2: axial, origin1: [0, 0, 10], origin2: [0, 0, 7.5],
                                                       firstOrigin: [0, 0, 12.5], firstOriginIsDefined: true, spacingBetweenSlices: 0, flipNow: true))
        #expect(now.reversesStack && now.reversedSliceInterval == 2.5)
    }

    @Test func anObliqueStepGivesTheThreeDimensionalInterval() throws {
        let correction = try #require(SliceIntervalCorrection(orientation1: axial, orientation2: axial, origin1: [0, 0, 0], origin2: [3, 0, 4],
                                                              firstOrigin: [0, 0, -4], firstOriginIsDefined: true, spacingBetweenSlices: 0, flipNow: true))
        #expect(correction.interval == 4 && correction.interval3D == 5 && correction.sliceInterval == 5 && !correction.reversesStack)
    }

    @Test func slicesOfOtherOrientationsAreLeftAlone() {
        let coronal: [Double] = [1, 0, 0, 0, 0, -1, 0, 1, 0]
        #expect(SliceIntervalCorrection(orientation1: axial, orientation2: coronal, origin1: [0, 0, 0], origin2: [0, 0, 1],
                                        firstOrigin: [0, 0, 0], firstOriginIsDefined: false, spacingBetweenSlices: 2, flipNow: true) == nil)
    }

    @Test func slicesWithoutAPositionAreStackedByTheirSpacing() throws {
        let zero = [Double](repeating: 0, count: 3)
        let correction = try #require(SliceIntervalCorrection(orientation1: axial, orientation2: axial, origin1: zero, origin2: zero,
                                                              firstOrigin: zero, firstOriginIsDefined: false, spacingBetweenSlices: 1.5, flipNow: false))
        #expect(correction.stacksWithoutPosition && correction.interval == 1.5 && correction.interval3D == -1.5)
        // The 3D interval is the negated spacing, as the viewer has always set it.
        #expect(correction.sliceInterval == -1.5)
        let unspaced = try #require(SliceIntervalCorrection(orientation1: axial, orientation2: axial, origin1: zero, origin2: zero,
                                                            firstOrigin: zero, firstOriginIsDefined: false, spacingBetweenSlices: 0, flipNow: false))
        #expect(!unspaced.stacksWithoutPosition && unspaced.interval == 0)
        #expect(SliceIntervalCorrection.originsWithoutPosition(count: 3, interval: 0.1) == [[0, 0, 0], [0, 0, 0.1], [0, 0, Float(Double(Float(0.1)) + 0.1)]])
    }

    /// Frames that all say they are at 0, 0, 0 are a cine: their spacing between
    /// slices places none of them. A volume whose first slice is there has an
    /// interval of its own.
    @Test func slicesThatSayTheyAreAtZeroAreNotStacked() throws {
        let zero = [Double](repeating: 0, count: 3)
        let cine = try #require(SliceIntervalCorrection(orientation1: axial, orientation2: axial, origin1: zero, origin2: zero,
                                                        firstOrigin: zero, firstOriginIsDefined: true, spacingBetweenSlices: 2.5, flipNow: false))
        #expect(!cine.stacksWithoutPosition && cine.interval == 0 && cine.interval3D == 0 && cine.sliceInterval == 0)
        let volume = try #require(SliceIntervalCorrection(orientation1: axial, orientation2: axial, origin1: [0, 0, 2.5], origin2: [0, 0, 5],
                                                          firstOrigin: zero, firstOriginIsDefined: true, spacingBetweenSlices: 2.5, flipNow: false))
        #expect(!volume.stacksWithoutPosition && volume.interval == 2.5 && volume.sliceInterval == 2.5)
    }

    @Test func gantryTiltAgainstTheTolerance() {
        let degree = Double(Float(Double.pi / 180.0))
        #expect(SliceIntervalCorrection.gantryTilt(angle: 3.5 * degree, tolerance: 0.2) == .tilted(degrees: 3.5))
        #expect(SliceIntervalCorrection.gantryTilt(angle: -0.1 * degree, tolerance: 0.2) == .tolerated(degrees: 0.1))
        #expect(SliceIntervalCorrection.gantryTilt(angle: 90 * degree, tolerance: 0.2) == .none)
        #expect(SliceIntervalCorrection.gantryTilt(angle: 3.5 * degree, tolerance: 0.2).isTilted)
        #expect(SliceIntervalCorrection.GantryTilt.none.degrees == nil)
    }

    @Test func theSheetChecksItsFieldsAndStacksAlongTheNormal() throws {
        let vectors: [Float?] = [1, 0, 0, 0, 0, -1]
        #expect(SliceIntervalCorrection.Sheet(interval: 2, spacingX: 0, spacingY: 1, vectors: vectors, origin: [0, 0, 0], sliceCount: 4) == nil)
        #expect(SliceIntervalCorrection.Sheet(interval: 0, spacingX: 1, spacingY: 1, vectors: vectors, origin: [0, 0, 0], sliceCount: 4) == nil)
        #expect(SliceIntervalCorrection.Sheet(interval: 2, spacingX: 1, spacingY: 1, vectors: [1, 0, 0, 0, nil, -1], origin: [0, 0, 0], sliceCount: 4) == nil)
        #expect(SliceIntervalCorrection.Sheet(interval: nil, spacingX: 1, spacingY: 1, vectors: vectors, origin: [0, 0, 0], sliceCount: 1) == nil)
        #expect(SliceIntervalCorrection.Sheet(interval: 0, spacingX: 1, spacingY: 1, vectors: vectors, origin: [0, 0, 0], sliceCount: 1) != nil)

        let sheet = try #require(SliceIntervalCorrection.Sheet(interval: 2, spacingX: 0.5, spacingY: 1, vectors: vectors, origin: [1, 2, 3], sliceCount: 4))
        #expect(sheet.orientation == [1, 0, 0, 0, 0, -1, 0, 1, 0] && sheet.axis == 1 && sheet.pixelRatio == 2)
        #expect(sheet.origins(sliceCounts: [2, 1]) == [[[1, 2, 3], [1, 4, 3]], [[1, 2, 3]]])
    }

    @Test func onlyATypedSpacingChangesTheScale() throws {
        func sheet(_ x: Float, _ y: Float) throws -> SliceIntervalCorrection.Sheet {
            try #require(SliceIntervalCorrection.Sheet(interval: 3, spacingX: x, spacingY: y, vectors: [1, 0, 0, 0, 1, 0], origin: [0, 0, 0], sliceCount: 2))
        }
        let read = 0.13888888888889, shown = try #require(Float(String(format: "%.7g", read)))
        #expect(try !sheet(shown, shown).changesSpacing(fromX: read, y: read))
        #expect(try sheet(shown, 0.14).changesSpacing(fromX: read, y: read))
        #expect(try sheet(0.2, 0.2).changesSpacing(fromX: 0, y: 0))
    }

    @Test func onlyAnotherGeometryMovesTheSlices() throws {
        // As the sheet shows a value: seven digits, in single precision.
        func shown(_ value: Double) throws -> Float { try #require(Float(String(format: "%.7g", value))) }
        let interval = 1.2500123456, start = [-123.456789, 87.6543219, 1021.33333333], tilt = 0.3
        let cosines = [1, 0, 0, 0, cos(tilt), sin(tilt)], normal = [0, -sin(tilt), cos(tilt)]
        let origins = (0..<300).map { i in (0..<3).map { start[$0] + normal[$0] * interval * Double(i) } }
        let orientation = (cosines + normal).map(Float.init)
        func moves(interval typed: Double? = nil, cosines other: [Double]? = nil, start origin: [Double]? = nil, at places: [[Double]]? = nil) throws -> Bool {
            let sheet = try #require(SliceIntervalCorrection.Sheet(interval: shown(typed ?? interval), spacingX: 0.7, spacingY: 0.7,
                                                                  vectors: (other ?? cosines).map { try shown($0) },
                                                                  origin: (origin ?? start).map { try shown($0) }, sliceCount: 300))
            return sheet.movesSlices(at: places ?? origins, orientation: orientation, interval: interval)
        }
        #expect(try !moves())
        #expect(try moves(interval: 1.26))
        #expect(try moves(interval: -interval))
        #expect(try moves(cosines: [1, 0, 0, 0, 1, 0]))
        #expect(try moves(start: [start[0], start[1], start[2] + 1]))
        // Positions rounded in the file stay; a gap of the series, which the sheet closes, does not.
        #expect(try !moves(at: origins.map { $0.map { ($0 * 10).rounded() / 10 } }.enumerated().map { $0.offset == 0 ? origins[0] : $0.element }))
        #expect(try moves(at: origins.enumerated().map { $0.offset < 200 ? $0.element : [$0.element[0], $0.element[1], $0.element[2] + 5] }))
        #expect(try !moves(at: []))
    }

    @Test func sheetRestartsEachPhaseAtTheEnteredOrigin() throws {
        for interval: Float in [5, -5] {
            let sheet = try #require(SliceIntervalCorrection.Sheet(interval: interval, spacingX: 1, spacingY: 1,
                                                                  vectors: [1, 0, 0, 0, 1, 0], origin: [0, 0, 10], sliceCount: 4))
            let expected: [[Double]] = (0..<4).map { [0, 0, 10 + Double($0) * Double(interval)] }
            #expect(sheet.origins(sliceCounts: [4]) == [expected])
            #expect(sheet.origins(sliceCounts: [4, 4]) == [expected, expected])
        }
    }

    @Test func sheetUsesTheSignedDistanceAlongTheUnitNormal() throws {
        let axes: [[Float?]] = [[1, 0, 0, 0, 0.8, 0.6], [2, 0, 0, 0, 4, 3]]
        for vectors in axes {
            for interval: Float in [5, -5] {
                let sheet = try #require(SliceIntervalCorrection.Sheet(interval: interval, spacingX: 1, spacingY: 1,
                                                                      vectors: vectors, origin: [0, 0, 10], sliceCount: 4))
                #expect(sheet.orientation == [1, 0, 0, 0, 0.8, 0.6, 0, -0.6, 0.8])
                for counts in [[4], [4, 4]] {
                    for phase in sheet.origins(sliceCounts: counts) {
                        for (index, point) in phase.enumerated() {
                            let distance = Double(index) * Double(interval)
                            #expect(point[0] == 0)
                            #expect(abs(point[1] + 0.6 * distance) < 1e-6)
                            #expect(abs(point[2] - 10 - 0.8 * distance) < 1e-6)
                            if index > 0 {
                                let previous = phase[index - 1]
                                let projected = -0.6 * (point[1] - previous[1]) + 0.8 * (point[2] - previous[2])
                                #expect(abs(projected - Double(interval)) < 1e-6)
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func sheetRejectsDegenerateGeometryBeforeApplyingIt() {
        func sheet(_ axes: [Float?] = [1, 0, 0, 0, 1, 0], origin: [Float?] = [0, 0, 10],
                   interval: Float = 5, spacing: Float = 1) -> SliceIntervalCorrection.Sheet? {
            SliceIntervalCorrection.Sheet(interval: interval, spacingX: spacing, spacingY: 1,
                                           vectors: axes, origin: origin, sliceCount: 4)
        }
        #expect(sheet([0, 0, 0, 0, 1, 0]) == nil)
        #expect(sheet([1, 0, 0, -1, 0, 0]) == nil)
        #expect(sheet([1, 0, 0, 1, 1, 0]) == nil)
        #expect(sheet([1, 0, 0, 0, .nan, 0]) == nil)
        #expect(sheet(origin: [0, 0, .infinity]) == nil)
        #expect(sheet(origin: [0, 0, .greatestFiniteMagnitude]) == nil)
        #expect(sheet(interval: .infinity) == nil)
        #expect(sheet(interval: .greatestFiniteMagnitude) == nil)
        #expect(sheet(spacing: .infinity) == nil)
    }
}

@Suite struct SeriesResliceWorkerTests {

    /// A stack of `count` slices of width×height floats, each value naming its slice, row and column.
    func stack(_ count: Int, _ width: Int, _ height: Int) -> UnsafeMutablePointer<Float> {
        let base = UnsafeMutablePointer<Float>.allocate(capacity: count * width * height)
        for s in 0..<count { for y in 0..<height { for x in 0..<width { base[(s * height + y) * width + x] = Float(s * 10000 + y * 100 + x) } } }
        return base
    }

    func volume(_ plan: SeriesReslicePlan) -> (UnsafeMutablePointer<Float>, [UnsafeMutablePointer<Float>]) {
        let floats = plan.width * plan.height
        let base = UnsafeMutablePointer<Float>.allocate(capacity: plan.sliceCount * floats)
        base.initialize(repeating: -1, count: plan.sliceCount * floats)
        return (base, (0..<plan.sliceCount).map { base + $0 * floats })
    }

    /// New slice `destination` as the viewer's loop made it: its `count` rows
    /// gathered by `gather`, then, squared, resampled where the plan places them.
    func made(_ destination: UnsafeMutablePointer<Float>, plan: SeriesReslicePlan, count: Int,
              gather: (UnsafeMutablePointer<Float>) -> Void) {
        guard let sampling = plan.rowSampling(gathered: count) else { return gather(destination) }
        let rows = UnsafeMutablePointer<Float>.allocate(capacity: count * plan.width)
        defer { rows.deallocate() }
        gather(rows)
        SeriesReslice.resampleRows(rows, rows: count, into: destination, newRows: plan.height, width: plan.width,
                                   first: sampling.first, step: sampling.step)
    }

    @Test func rowsAreGatheredAsTheLoopOfTheViewerDid() async {
        let count = 6, width = 8, height = 10
        let source = stack(count, width, height)
        defer { source.deallocate() }
        for interval in [3.0, 0.5] {
            let plan = SeriesReslicePlan(direction: 0, sliceCount: count, width: width, height: height, spacingX: 1, spacingY: 1, sliceInterval: interval)
            let slices = (0..<count).map { UnsafePointer(source + $0 * width * height) }
            let (expected, expectedSlices) = volume(plan)
            let (waited, waitedSlices) = volume(plan)
            let (awaited, awaitedSlices) = volume(plan)
            defer { expected.deallocate(); waited.deallocate(); awaited.deallocate() }
            for (i, destination) in expectedSlices.enumerated() {
                made(destination, plan: plan, count: count) {
                    SeriesReslice.gatherRows(slices, row: i, sourceWidth: width, width: plan.width, into: $0, sign: 1)
                }
            }
            SeriesResliceWorker().gatherAndWait(.rows(of: slices, sourceWidth: width, isRGB: false, plan: plan, sign: 1, into: waitedSlices))
            await SeriesResliceWorker().gather(.rows(of: slices, sourceWidth: width, isRGB: false, plan: plan, sign: 1, into: awaitedSlices))
            let floats = plan.sliceCount * plan.width * plan.height
            #expect(memcmp(expected, waited, floats * 4) == 0 && memcmp(expected, awaited, floats * 4) == 0, "interval \(interval)")
            #expect(expected[0] != -1)
        }
    }

    @Test func columnsAreGatheredAsTheThreadsOfTheViewerDid() {
        let count = 6, width = 8, height = 10
        let source = stack(count, width, height)
        defer { source.deallocate() }
        for interval in [3.0, 0.5] {
            let plan = SeriesReslicePlan(direction: 1, sliceCount: count, width: width, height: height, spacingX: 1, spacingY: 1, sliceInterval: interval)
            let base = UnsafePointer(source + (count - 1) * width * height)
            let (expected, expectedSlices) = volume(plan)
            let (waited, waitedSlices) = volume(plan)
            defer { expected.deallocate(); waited.deallocate() }
            for (i, destination) in expectedSlices.enumerated() {
                made(destination, plan: plan, count: count) {
                    SeriesReslice.gatherColumns(base, column: i, count: count, sliceFloatCount: width * height, rowFloats: width,
                                                width: plan.width, into: $0, sign: 1)
                }
            }
            SeriesResliceWorker().gatherAndWait(.columns(from: base, count: count, sliceFloatCount: width * height,
                                                              rowFloats: width, isRGB: false, plan: plan, sign: 1, into: waitedSlices))
            #expect(memcmp(expected, waited, plan.sliceCount * plan.width * plan.height * 4) == 0, "interval \(interval)")
        }
    }

    /// A squared reslice of an odd stack gathers every slice, the last one
    /// too, and writes every row of the new slices from them: whatever the
    /// new volume held must not reach the result. The new volume starts full
    /// of NaN, as memory that held one may.
    @Test func aSquaredOddStackGathersEverySlice() {
        let stackCount = 13, width = 25, height = 21, value: Float = 100
        let uniform = UnsafeMutablePointer<Float>.allocate(capacity: stackCount * width * height)
        uniform.initialize(repeating: value, count: stackCount * width * height)
        let ramp = stack(stackCount, width, height)
        defer { uniform.deallocate(); ramp.deallocate() }
        for direction in [0, 1] {
            let plan = SeriesReslicePlan(direction: direction, sliceCount: stackCount, width: width, height: height,
                                         spacingX: 0.75, spacingY: 0.5, sliceInterval: 1.5)
            #expect(plan.square && plan.height > stackCount)
            let count = plan.gatheredSliceCount(of: stackCount)
            #expect(count == stackCount)
            let floats = plan.sliceCount * plan.width * plan.height

            func job(_ source: UnsafeMutablePointer<Float>, into slices: [UnsafeMutablePointer<Float>]) -> SeriesResliceJob {
                if direction == 0 {
                    let rows = (0..<count).map { UnsafePointer(source + $0 * width * height) }
                    return .rows(of: rows, sourceWidth: width, isRGB: false, plan: plan, sign: 1, into: slices)
                }
                return .columns(from: UnsafePointer(source + (count - 1) * width * height), count: count,
                                sliceFloatCount: width * height, rowFloats: width, isRGB: false, plan: plan, sign: 1, into: slices)
            }

            // A stack of one value stays that value once squared.
            let (flat, flatSlices) = volume(plan)
            defer { flat.deallocate() }
            flat.update(repeating: .nan, count: floats)
            SeriesResliceWorker().gatherAndWait(job(uniform, into: flatSlices))
            let off = (0..<floats).filter { flat[$0] != value }
            #expect(off.isEmpty, "direction \(direction): \(off.count) of \(floats) values are not \(value), first \(off.first.map { flat[$0] } ?? 0)")

            // Any stack gives what gathering all its slices aside and
            // resampling their rows gives.
            let (expected, expectedSlices) = volume(plan)
            let (got, gotSlices) = volume(plan)
            defer { expected.deallocate(); got.deallocate() }
            for (i, destination) in expectedSlices.enumerated() {
                made(destination, plan: plan, count: count) { rows in
                    if direction == 0 {
                        SeriesReslice.gatherRows((0..<count).map { UnsafePointer(ramp + $0 * width * height) }, row: i, sourceWidth: width,
                                                 width: plan.width, into: rows, sign: 1)
                    } else {
                        SeriesReslice.gatherColumns(ramp + (count - 1) * width * height, column: i, count: count, sliceFloatCount: width * height,
                                                    rowFloats: width, width: plan.width, into: rows, sign: 1)
                    }
                }
            }
            got.update(repeating: .nan, count: floats)
            SeriesResliceWorker().gatherAndWait(job(ramp, into: gotSlices))
            #expect(!(0..<floats).contains { got[$0].isNaN }, "direction \(direction)")
            #expect(memcmp(expected, got, floats * 4) == 0, "direction \(direction)")
        }
    }
}
