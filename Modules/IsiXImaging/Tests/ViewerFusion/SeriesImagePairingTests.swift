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

@Suite struct SeriesImagePairingTests {

    private func axial(_ positions: [Float], thickness: Float = 0, type: String = "") -> [SeriesImagePairing.Image] {
        positions.map { .init(normal: [0, 0, 1], center: [3, -7, $0], thickness: thickness, type: type) }
    }

    private func pairs(_ a: [SeriesImagePairing.Image], _ b: [SeriesImagePairing.Image], shown: Int = 0) -> [Int?] {
        SeriesImagePairing.pairs(of: a, in: b, shown: shown, tolerance: 0.01)
    }

    @Test func eachImageGoesWithTheOneAtItsPosition() {
        let a = axial([0, 5, 10, 15])
        #expect(pairs(a, a, shown: 2) == [0, 1, 2, 3])
        #expect(pairs(a, a.reversed()) == [3, 2, 1, 0])
        // Another interval, finer and coarser.
        #expect(pairs(a, axial([0, 2.5, 5, 7.5, 10, 12.5, 15])) == [0, 2, 4, 6])
        #expect(pairs(axial([0, 1, 2, 3, 4, 5]), axial([0, 5])) == [0, 0, 0, 1, 1, 1])
        // An oblique plane, by the distance between the planes and not along an axis.
        let n = SIMD3<Float>(0, 0.6, 0.8)
        let oblique = (0..<4).map { SeriesImagePairing.Image(normal: n, center: n * (Float($0) * 3) + [40, 0, 0]) }
        let other = (0..<4).map { SeriesImagePairing.Image(normal: n, center: n * (Float($0) * 3) + [0, 0.8 * 50, -0.6 * 50]) }
        #expect(pairs(oblique, other) == [0, 1, 2, 3])
    }

    @Test func anImageWithNothingAtItsPositionHasNoPair() {
        // Past the coverage, over half an interval away; and in a gap of the other series.
        #expect(pairs(axial([-5, -2.4, 0, 5, 7.4, 10]), axial([0, 5])) == [nil, 0, 0, 1, 1, nil])
        #expect(pairs(axial([0, 5, 10, 15, 20, 25]), axial([0, 5, 20, 25])) == [0, 1, nil, nil, 2, 3])
        // One image reaches half its thickness.
        #expect(pairs(axial([0, 2, 4]), axial([0], thickness: 5)) == [0, 0, nil])
        #expect(pairs(axial([0, 2]), []) == [nil, nil])
        // Planes that are not parallel, or face the other way.
        let sagittal = [SeriesImagePairing.Image(normal: [1, 0, 0], center: [0, 0, 0], thickness: 5)]
        let mirrored = [SeriesImagePairing.Image(normal: [0, 0, -1], center: [0, 0, 0], thickness: 5)]
        #expect(pairs(axial([0]), sagittal) == [nil])
        #expect(pairs(axial([0]), mirrored) == [nil])
        #expect(pairs(axial([0]), sagittal + axial([0], thickness: 5)) == [1])
    }

    @Test func repeatedPositionsKeepTheirOrder() {
        // Three phases stacked on both sides; the same with one phase, which goes to each.
        let stacked = axial([0, 5, 0, 5, 0, 5])
        #expect(pairs(stacked, stacked, shown: 3) == [0, 1, 2, 3, 4, 5])
        #expect(pairs(stacked, axial([0, 5])) == [0, 1, 0, 1, 0, 1])
        // One phase against three: the one on the screen.
        #expect(pairs(axial([0, 5]), stacked, shown: 3) == [2, 3])
        // The same image type first.
        let water = axial([0, 5], type: "W"), fat = axial([0, 5], type: "F")
        #expect(pairs(water + fat, fat + water) == [2, 3, 0, 1])
        #expect(pairs(water, fat + water, shown: 0) == [2, 3])
        // A series at one position: the first with the first.
        #expect(pairs(axial([0, 0, 0]), axial([0, 0, 0], thickness: 5)) == [0, 1, 2])
        #expect(pairs(axial([0, 0, 0]), axial([0], thickness: 5)) == [0, 0, 0])
        #expect(pairs(axial([0, 0, 0]), axial([0, 0], thickness: 5), shown: 1) == [0, 1, nil])
    }

    /// 512 × 512 pixels of `spacing` mm, from `corner`, turned by `angle` in the plane `tilt` gives.
    private func grid(_ spacing: Float = 0.45, corner: SIMD3<Float> = [-115, -120, 40], angle: Float = 0, tilt: Float = 0) -> SeriesImagePairing.Grid {
        func turned(_ v: SIMD2<Float>) -> SIMD3<Float> {
            let x = v.x * cos(angle) - v.y * sin(angle), y = v.x * sin(angle) + v.y * cos(angle)
            return [x, y * cos(tilt), y * sin(tilt)]
        }
        return .init(origin: corner, rowEnd: corner + turned([512 * spacing, 0]), columnEnd: corner + turned([0, 512 * spacing]), columns: 512, rows: 512)
    }

    @Test func imagesOfOneMatrixAreAtOneGridOnlyWhereTheirPixelsAre() {
        #expect(SeriesImagePairing.haveOneGrid(grid(), grid()))
        // Another plane of the same series, and the rounding of the files.
        #expect(SeriesImagePairing.haveOneGrid(grid(), grid(corner: [-115, -120, 42.5])))
        #expect(SeriesImagePairing.haveOneGrid(grid(), grid(0.450001, corner: [-115.001, -119.999, 40], angle: 1e-5)))
        // An oblique plane, moved along its normal alone, and along an axis of the patient.
        let normal = SIMD3<Float>(0, -sin(0.5), cos(0.5)), corner = SIMD3<Float>(-115, -120, 40)
        #expect(SeriesImagePairing.haveOneGrid(grid(tilt: 0.5), grid(corner: corner + normal * 5, tilt: 0.5)))
        #expect(!SeriesImagePairing.haveOneGrid(grid(tilt: 0.5), grid(corner: corner + [0, 0, 5], tilt: 0.5)))
        // Another pixel size, from the same corner and about the same centre; another origin; turned; mirrored.
        #expect(!SeriesImagePairing.haveOneGrid(grid(), grid(0.6)))
        #expect(!SeriesImagePairing.haveOneGrid(grid(), grid(0.6, corner: [-153.4, -158.4, 40])))
        #expect(!SeriesImagePairing.haveOneGrid(grid(), grid(corner: [-114, -120, 40])))
        #expect(!SeriesImagePairing.haveOneGrid(grid(), grid(angle: 0.02)))
        let mirrored = SeriesImagePairing.Grid(origin: grid().rowEnd, rowEnd: grid().origin, columnEnd: grid().rowEnd + [0, 230.4, 0], columns: 512, rows: 512)
        #expect(!SeriesImagePairing.haveOneGrid(grid(), mirrored))
        // In the plane of an only image, wherever in it; beside it, and tilted out of it.
        #expect(SeriesImagePairing.lies(grid(0.6, corner: [-153, -158, 40.01], angle: 0.3), inPlaneOf: grid()))
        #expect(!SeriesImagePairing.lies(grid(corner: [-115, -120, 40.1]), inPlaneOf: grid()))
        #expect(!SeriesImagePairing.lies(grid(tilt: 0.001), inPlaneOf: grid()))
        // Images that do not say where their pixels are.
        let unknown = SeriesImagePairing.Grid(origin: .zero, rowEnd: .zero, columnEnd: .zero, columns: 512, rows: 512)
        #expect(SeriesImagePairing.haveOneGrid(grid(), unknown) && SeriesImagePairing.haveOneGrid(unknown, grid()))
    }

    @Test func aFieldHasThePixelsWithinItsVoxels() {
        // 40 images of 512 × 512, 2 mm apart from the plane of the first.
        let axial = SeriesField(first: grid(), normal: [0, 0, 1], interval: 2, count: 40)
        func pixels(_ image: SeriesImagePairing.Grid, _ field: SeriesField? = nil) -> Int { ((field ?? axial)?.rows(of: image) ?? []).reduce(0) { $0 + $1.count } }
        #expect(pixels(grid()) == 512 * 512)
        // From half an interval before the first image to half past the last.
        for (z, isReached) in [(38.9, false), (39.1, true), (79, true), (118.9, true), (119.1, false)] as [(Float, Bool)] {
            #expect(pixels(grid(corner: [-115, -120, z])) == (isReached ? 512 * 512 : 0), "at \(z) mm")
        }
        // Moved 100 pixels along the rows and 50 along the columns; and twice as large, about the same corner.
        let moved = axial?.rows(of: grid(corner: [-160, -97.5, 40]))
        #expect(moved?[0] == 100..<512 && moved?[461] == 100..<512 && moved?[462].isEmpty == true)
        let large = axial?.rows(of: grid(0.9))
        #expect(large?[0] == 0..<256 && large?[255] == 0..<256 && large?[256].isEmpty == true)
        // Turned half a turn about the corner of the field, and beside it.
        #expect(axial?.rows(of: grid(corner: [115.4, 110.4, 40], angle: .pi))[0] == 0..<512)
        #expect(pixels(grid(corner: [200, -120, 40])) == 0)
        // A coronal image crosses the 40 planes: 80 mm of its rows from top to bottom.
        let coronal = axial?.rows(of: grid(1, corner: [-115, 0, 30], tilt: .pi / 2))
        #expect(coronal?[8].isEmpty == true && coronal?[9] == 0..<230 && coronal?[88] == 0..<230 && coronal?[89].isEmpty == true)
        // An only image is as thick as the resampling makes it.
        let only = SeriesField(first: grid(), normal: [0, 0, 1], interval: 0, count: 1)
        #expect(pixels(grid(corner: [-115, -120, 40.04]), only) == 512 * 512 && pixels(grid(corner: [-115, -120, 40.06]), only) == 0)
        // What does not say where it is has no field.
        let unknown = SeriesImagePairing.Grid(origin: .zero, rowEnd: .zero, columnEnd: .zero, columns: 512, rows: 512)
        #expect(SeriesField(first: unknown, normal: .zero, interval: 1, count: 4) == nil && SeriesField(first: grid(), normal: [0, 0, 1], interval: 0, count: 4) == nil)
    }
}
