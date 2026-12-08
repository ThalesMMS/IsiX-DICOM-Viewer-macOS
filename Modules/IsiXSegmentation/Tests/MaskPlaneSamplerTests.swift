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
@testable import IsiXSegmentation

@Suite struct MaskPlaneSamplerTests {
    private static let axial: [Double] = [1, 0, 0, 0, 1, 0]
    private static let series = MaskVolumeKey(studyInstanceUID: "1.2", seriesInstanceUID: "1.2.3", frameOfReferenceUID: "1.2.9", phase: 0)

    /// The label of voxel (column, row, slice) of the synthetic volumes: never
    /// 0, and different for every voxel of a volume of up to 6 x 5 x 8.
    private static func label(_ column: Int, _ row: Int, _ slice: Int, wide: Bool) -> Int {
        1 + slice * 30 + row * 6 + column + (wide ? 1000 : 0)
    }

    private static func volume(columns: Int = 6, rows: Int = 5, slices: Int, wide: Bool = false) throws -> MaskLabelVolume {
        var values: [Int] = []
        for slice in 0..<slices { for row in 0..<rows { for column in 0..<columns { values.append(label(column, row, slice, wide: wide)) } } }
        let storage: MaskLabelVolume.Storage = wide
            ? .uint16(values.map(UInt16.init).withUnsafeBytes { Data($0) })
            : .uint8(Data(values.map(UInt8.init)))
        return try MaskLabelVolume(columns: columns, rows: rows, slices: slices, storage: storage)
    }

    /// The labels of a sampled plane, whatever their width.
    private static func values(_ data: Data, wide: Bool) -> [Int] {
        wide ? data.withUnsafeBytes { $0.bindMemory(to: UInt16.self).map(Int.init) } : data.map(Int.init)
    }

    @Test func aPlaneOfASliceGivesThatSlice() throws {
        // Slices 2.5 mm apart, out of order and moved sideways as a tilted
        // gantry moves them; pixels 0.8 by 0.6 mm.
        let origins: [SIMD3<Double>] = [SIMD3(-10, 20, 5), SIMD3(-10.4, 20, 10), SIMD3(-10.2, 20, 7.5), SIMD3(-10.6, 20, 12.5)]
        for wide in [false, true] {
            let volume = try Self.volume(slices: 4, wide: wide)
            let grid = try #require(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: origins,
                                                   columnSpacing: 0.8, rowSpacing: 0.6))
            for slice in 0..<4 {
                let plane = try #require(MaskSamplingPlane(origin: origins[slice], orientation: Self.axial, columnSpacing: 0.8,
                                                           rowSpacing: 0.6, width: 6, height: 5))
                let sampled = try #require(grid.sample(volume, on: plane))
                #expect(sampled == Data(volume.plane(slice)), "slice \(slice), \(wide ? 16 : 8) bits")
            }
        }
    }

    @Test func anObliquePlaneHitsTheVoxelsItCrosses() throws {
        // Voxels of 1 mm; slices 1 mm apart along z. A plane whose rows run
        // along x and z together, √2 mm a pixel, crosses voxel (x, y, x) at
        // its pixel (x, y): the diagonal of the volume, and nothing past it.
        let volume = try Self.volume(slices: 4)
        let origins = (0..<4).map { SIMD3(0, 0, Double($0)) }
        let grid = try #require(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: origins,
                                               columnSpacing: 1, rowSpacing: 1))
        let diagonal = [1 / 2.0.squareRoot(), 0, 1 / 2.0.squareRoot(), 0, 1, 0]
        let plane = try #require(MaskSamplingPlane(origin: SIMD3(0, 0, 0), orientation: diagonal, columnSpacing: 2.0.squareRoot(),
                                                   rowSpacing: 1, width: 6, height: 5))
        let sampled = Self.values(try #require(grid.sample(volume, on: plane)), wide: false)
        for y in 0..<5 {
            for x in 0..<6 {
                #expect(sampled[y * 6 + x] == (x < 4 ? Self.label(x, y, x, wide: false) : 0), "pixel (\(x), \(y))")
            }
        }

        // A plane across slices unevenly spaced and stored from the top
        // down: each line of it, 1 mm lower, takes the nearest slice, and
        // nothing beyond half the gap to the next slice past either end.
        let uneven: [SIMD3<Double>] = [SIMD3(0, 0, 10), SIMD3(0, 0, 7.2), SIMD3(0, 0, 6), SIMD3(0, 0, 2.1)]
        let stacked = try #require(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: uneven,
                                                  columnSpacing: 1, rowSpacing: 1))
        // Rows along x, columns downwards, through row 1 of the volume, from 11.5 mm down.
        let coronal = try #require(MaskSamplingPlane(origin: SIMD3(0, 1, 11.5), orientation: [1, 0, 0, 0, 0, -1],
                                                     columnSpacing: 1, rowSpacing: 1, width: 6, height: 13))
        let across = Self.values(try #require(stacked.sample(volume, on: coronal)), wide: false)
        let nearest: [Int?] = [nil, 0, 0, 1, 1, 2, 2, 2, 3, 3, 3, 3, nil]
        for (y, slice) in nearest.enumerated() {
            let expected = (0..<6).map { x in slice.map { Self.label(x, 1, $0, wide: false) } ?? 0 }
            #expect(Array(across[(y * 6)..<(y * 6 + 6)]) == expected, "line \(y)")
        }
    }

    @Test func whatLiesOutsideTheVolumeIsZero() throws {
        let volume = try Self.volume(slices: 3, wide: true)
        let origins = (0..<3).map { SIMD3(0, 0, Double($0) * 2) }
        let grid = try #require(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: origins,
                                               columnSpacing: 1, rowSpacing: 1))
        // Two pixels to the left of the volume and one above it, on slice 1.
        let shifted = try #require(MaskSamplingPlane(origin: SIMD3(-2, -1, 2), orientation: Self.axial, columnSpacing: 1,
                                                     rowSpacing: 1, width: 6, height: 5))
        let sampled = Self.values(try #require(grid.sample(volume, on: shifted)), wide: true)
        for y in 0..<5 {
            for x in 0..<6 {
                let inside = x >= 2 && y >= 1
                #expect(sampled[y * 6 + x] == (inside ? Self.label(x - 2, y - 1, 1, wide: true) : 0), "pixel (\(x), \(y))")
            }
        }
        // Half a voxel past the last column is outside; just before it, inside.
        let edge = try #require(MaskSamplingPlane(origin: SIMD3(5.49, 0, 0), orientation: Self.axial, columnSpacing: 0.02,
                                                  rowSpacing: 1, width: 2, height: 1))
        let atEdge = Self.values(try #require(grid.sample(volume, on: edge)), wide: true)
        #expect(atEdge == [Self.label(5, 0, 0, wide: true), 0])
        // Past half a gap beyond the last slice, and far away, nothing.
        for z in [5.01, 400.0, -1.01] {
            let away = try #require(MaskSamplingPlane(origin: SIMD3(0, 0, z), orientation: Self.axial, columnSpacing: 1,
                                                      rowSpacing: 1, width: 6, height: 5))
            let labels = try #require(grid.sample(volume, on: away))
            #expect(labels.count == 60 && labels.allSatisfy { $0 == 0 }, "z \(z)")
        }
        // A volume of one slice is as thick as its slices, or as its smaller pixel.
        let single = try Self.volume(slices: 1)
        let thick = try #require(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: [SIMD3(0, 0, 0)],
                                                columnSpacing: 1, rowSpacing: 0.5, sliceThickness: 3))
        let thin = try #require(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: [SIMD3(0, 0, 0)],
                                               columnSpacing: 1, rowSpacing: 0.5))
        let near = try #require(MaskSamplingPlane(origin: SIMD3(0, 0, 1.4), orientation: Self.axial, columnSpacing: 1,
                                                  rowSpacing: 0.5, width: 6, height: 5))
        let inThick = try #require(thick.sample(single, on: near)), inThin = try #require(thin.sample(single, on: near))
        #expect(inThick == Data(single.plane(0)))
        #expect(inThin.count == 30 && inThin.allSatisfy { $0 == 0 })
    }

    @Test func aPictureOfTheVoxelCentresStopsAtTheOuterCentres() throws {
        let volume = try Self.volume(slices: 3)
        let origins = (0..<3).map { SIMD3(0, 0, Double($0) * 2) }
        let grid = try #require(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: origins,
                                               columnSpacing: 1, rowSpacing: 1))
        // In depth: a plane across the slices through row 1, rows along x and
        // columns downwards, half a millimetre a line from z 5.5 to z -1.5.
        func across(_ extent: MaskVolumeExtent) throws -> [Int?] {
            let plane = try #require(MaskSamplingPlane(origin: SIMD3(0, 1, 5.5), orientation: [1, 0, 0, 0, 0, -1], columnSpacing: 1,
                                                       rowSpacing: 0.5, width: 6, height: 15, extent: extent))
            let labels = Self.values(try #require(grid.sample(volume, on: plane)), wide: false)
            return (0..<15).map { y -> Int? in
                let line = Array(labels[(y * 6)..<(y * 6 + 6)])
                guard let slice = (0..<3).first(where: { slice in line == (0..<6).map { Self.label($0, 1, slice, wide: false) } }) else {
                    #expect(line.allSatisfy { $0 == 0 }, "line \(y) is neither a slice nor empty")
                    return nil
                }
                return slice
            }
        }
        // Whole voxels: from half a gap above the last slice (z 5, excluded)
        // to half a gap below the first (z -1); the centres: z 4 to z 0.
        #expect(try across(.wholeVoxels) == [nil, nil, 2, 2, 2, 2, 1, 1, 1, 1, 0, 0, 0, 0, nil])
        #expect(try across(.voxelCentres) == [nil, nil, nil, 2, 2, 2, 1, 1, 1, 1, 0, 0, nil, nil, nil])

        // Along a row: half a millimetre a pixel from x -1 to x 6, on slice 1.
        func along(_ extent: MaskVolumeExtent) throws -> [Int] {
            let plane = try #require(MaskSamplingPlane(origin: SIMD3(-1, 1, 2), orientation: Self.axial, columnSpacing: 0.5,
                                                       rowSpacing: 1, width: 15, height: 1, extent: extent))
            return Self.values(try #require(grid.sample(volume, on: plane)), wide: false)
        }
        let row = (0..<6).map { Self.label($0, 1, 1, wide: false) }
        // Whole voxels: x -0.5 to 5.5 excluded; the centres: x 0 to x 5.
        #expect(try along(.wholeVoxels) == [0, row[0], row[0], row[1], row[1], row[2], row[2], row[3], row[3], row[4], row[4],
                                            row[5], row[5], 0, 0])
        #expect(try along(.voxelCentres) == [0, 0, row[0], row[1], row[1], row[2], row[2], row[3], row[3], row[4], row[4],
                                             row[5], row[5], 0, 0])

        // 41 slices 2 mm apart: the whole voxels are 82 mm deep, a picture
        // of the centres 80 mm; one line a tenth of a millimetre.
        let deep = try Self.volume(columns: 1, rows: 1, slices: 41, wide: true)
        let stack = try #require(MaskVolumeGrid(columns: 1, rows: 1, orientation: Self.axial,
                                                origins: (0..<41).map { SIMD3(0, 0, Double($0) * 2) }, columnSpacing: 1, rowSpacing: 1))
        func depth(_ extent: MaskVolumeExtent) throws -> Double {
            let line = try #require(MaskSamplingPlane(origin: SIMD3(0, 0, 85), orientation: [1, 0, 0, 0, 0, -1], columnSpacing: 1,
                                                      rowSpacing: 0.1, width: 1, height: 1000, extent: extent))
            let labels = Self.values(try #require(stack.sample(deep, on: line)), wide: true)
            return Double(labels.filter { $0 != 0 }.count) * 0.1
        }
        #expect(abs(try depth(.wholeVoxels) - 82) < 0.15)
        #expect(abs(try depth(.voxelCentres) - 80) < 0.15)

        // The extent is part of the plane: the same plane of another extent
        // is sampled apart, and a plane placed by its corner keeps it.
        let whole = try #require(MaskSamplingPlane(origin: .zero, orientation: Self.axial, columnSpacing: 1, rowSpacing: 1,
                                                   width: 6, height: 5))
        let centres = try #require(MaskSamplingPlane(origin: .zero, orientation: Self.axial, columnSpacing: 1, rowSpacing: 1,
                                                     width: 6, height: 5, extent: .voxelCentres))
        #expect(whole.extent == .wholeVoxels && whole != centres && whole.text != centres.text)
        #expect(MaskSamplingPlane(corner: .zero, orientation: Self.axial, columnSpacing: 1, rowSpacing: 1, width: 2, height: 2,
                                  extent: .voxelCentres)?.extent == .voxelCentres)
        let layer = try Self.layer(slices: 3)
        var sampled = MaskSampledPlanes()
        let wholeLabels = sampled.plane(of: layer, on: whole), centreLabels = sampled.plane(of: layer, on: centres)
        #expect(sampled.samplings == 2 && wholeLabels != nil && centreLabels != nil)
        #expect(wholeLabels?.planeKey != centreLabels?.planeKey)
    }

    @Test func gridsAndPlanesThatMakeNoVolumeAreRefused() throws {
        let origins = (0..<3).map { SIMD3(0, 0, Double($0)) }
        #expect(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: origins, columnSpacing: 0, rowSpacing: 1) == nil)
        #expect(MaskVolumeGrid(columns: 6, rows: 5, orientation: [1, 0, 0, 1, 0.01, 0], origins: origins, columnSpacing: 1,
                               rowSpacing: 1) == nil)
        #expect(MaskVolumeGrid(columns: 6, rows: 5, orientation: [0, 0, 0, 0, 1, 0], origins: origins, columnSpacing: 1,
                               rowSpacing: 1) == nil)
        #expect(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: [SIMD3(0, 0, 1), SIMD3(3, 0, 1)],
                               columnSpacing: 1, rowSpacing: 1) == nil, "two slices at one depth")
        #expect(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: [], columnSpacing: 1, rowSpacing: 1) == nil)
        #expect(MaskSamplingPlane(origin: SIMD3(0, 0, .nan), orientation: Self.axial, columnSpacing: 1, rowSpacing: 1,
                                  width: 2, height: 2) == nil)
        #expect(MaskSamplingPlane(origin: SIMD3(0, 0, 0), orientation: Self.axial, columnSpacing: 1, rowSpacing: 1,
                                  width: 0, height: 2) == nil)
        // A placement without its pixel spacing gives no grid: such a layer
        // is drawn only over the images it was laid on.
        let placement = try #require(MaskPlacement(orientation: Self.axial, origins: origins))
        #expect(MaskVolumeGrid(columns: 6, rows: 5, placement: placement) == nil)
        let spaced = try #require(MaskPlacement(orientation: Self.axial, origins: origins, columnSpacing: 1, rowSpacing: 2))
        #expect(MaskVolumeGrid(columns: 6, rows: 5, placement: spaced)?.rowSpacing == 2)
        // A volume of another size is not sampled on the grid.
        let grid = try #require(MaskVolumeGrid(columns: 6, rows: 5, placement: spaced))
        let plane = try #require(MaskSamplingPlane(origin: .zero, orientation: Self.axial, columnSpacing: 1, rowSpacing: 1,
                                                   width: 2, height: 2))
        let larger = try Self.volume(slices: 4)
        #expect(grid.sample(larger, on: plane) == nil)
    }

    @Test func aPlanePlacedByItsCornerStartsHalfAPixelOn() throws {
        let plane = try #require(MaskSamplingPlane(corner: SIMD3(10, 20, 30), orientation: [0, 1, 0, 0, 0, -2], columnSpacing: 0.5,
                                                   rowSpacing: 0.25, width: 4, height: 4))
        #expect(plane.origin == SIMD3(10, 20.25, 29.875))
        #expect(plane.columnDirection == SIMD3(0, 0, -1))
    }

    private static func layer(slices: Int = 4, spaced: Bool = true) throws -> MaskLayer {
        let origins = (0..<slices).map { SIMD3(0, 0, Double($0) * 2) }
        let placement = spaced ? MaskPlacement(orientation: axial, origins: origins, columnSpacing: 1, rowSpacing: 1)
            : MaskPlacement(orientation: axial, origins: origins)
        let labels = (1...200).map { MaskLabel(value: $0, name: "label \($0)", red: 1, green: 0, blue: 0) }
        return try MaskLayer(name: "layer", key: series, volume: volume(slices: slices), labels: labels, placement: placement)
    }

    private static func plane(z: Double) -> MaskSamplingPlane? {
        MaskSamplingPlane(origin: SIMD3(0, 0, z), orientation: [1, 0, 0, 0, 0.6, 0.8], columnSpacing: 1, rowSpacing: 1, width: 6, height: 5)
    }

    @Test func planesAreSampledOnceForEachPlaneAndVoxels() throws {
        var layer = try Self.layer()
        var sampled = MaskSampledPlanes(capacity: 2)
        let first = try #require(Self.plane(z: 2))
        func take(_ plane: MaskPlane?) throws -> MaskPlane { try #require(plane) }
        let one = try take(sampled.plane(of: layer, on: first))
        let again = try take(sampled.plane(of: layer, on: first))
        #expect(sampled.samplings == 1 && one.labels == again.labels && one.planeKey == again.planeKey)
        #expect(one.columns == 6 && one.rows == 5 && one.bytesPerLabel == 1 && one.labels.count == 30)
        #expect(one.planeKey != layer.plane(1).planeKey && one.paletteKey == layer.plane(1).paletteKey)

        // A colour or a visibility changes the palette, not the plane.
        try layer.update(labels: [MaskLabel(value: 3, name: "three", red: 0, green: 1, blue: 0, isVisible: false)])
        let recoloured = try take(sampled.plane(of: layer, on: first))
        #expect(sampled.samplings == 1 && recoloured.planeKey == one.planeKey && recoloured.paletteKey != one.paletteKey)
        #expect(recoloured.palette.colour(of: 3) == [0, 0, 0, 0])

        // New voxels, and a plane moved, are sampled again.
        try layer.replace(slices: 1..<2, with: .uint8(Data(repeating: 9, count: 30)))
        let changed = try take(sampled.plane(of: layer, on: first))
        #expect(sampled.samplings == 2 && changed.planeKey != one.planeKey)
        let moved = try #require(Self.plane(z: 2.5))
        _ = sampled.plane(of: layer, on: moved)
        #expect(sampled.samplings == 3 && sampled.count == 2)
        // Past the capacity the plane used least lately goes.
        _ = sampled.plane(of: layer, on: try #require(Self.plane(z: 3)))
        _ = sampled.plane(of: layer, on: first)
        #expect(sampled.samplings == 5 && sampled.count == 2)
    }

    @Test func storeSamplesThePlanesOfReformattedPictures() throws {
        var store = MaskLayerStore()
        let laid = try Self.layer()
        let unplaced = try Self.layer(spaced: false)
        var hidden = try Self.layer()
        try hidden.update(isVisible: false)
        for layer in [laid, unplaced, hidden] { try store.add(layer) }
        var sampled = MaskSampledPlanes()

        // An image the layers were laid on: their own slice, not sampled.
        let place = MaskImagePlace(slice: 1, sliceCount: 4, columns: 6, rows: 5, origin: SIMD3(0, 0, 2), orientation: Self.axial)
        let own = store.planes(on: Self.series, at: place, sampling: Self.plane(z: 2), sampled: &sampled)
        #expect(own.map(\.planeKey) == [laid.plane(1).planeKey, unplaced.plane(1).planeKey] && sampled.samplings == 0)

        // A reformatted plane: sampled for the layer that knows where it
        // lies; none for the one that does not, nor for the hidden one.
        let reformatted = store.planes(on: Self.series, at: nil, sampling: Self.plane(z: 2), sampled: &sampled)
        #expect(reformatted.count == 1 && sampled.samplings == 1)
        #expect(reformatted.first?.planeKey.hasPrefix(laid.id.uuidString) == true)
        // The series resliced: an image of it is sampled too.
        let resliced = MaskImagePlace(slice: 0, sliceCount: 5, columns: 6, rows: 5, origin: SIMD3(0, 0, 2), orientation: [1, 0, 0, 0, 0.6, 0.8])
        #expect(store.planes(on: Self.series, at: resliced, sampling: Self.plane(z: 2), sampled: &sampled).count == 1)
        #expect(sampled.samplings == 1)
        // Another phase has no layer.
        #expect(store.planes(on: Self.series.at(phase: 1), at: nil, sampling: Self.plane(z: 2), sampled: &sampled).isEmpty)
    }

    /// A 512 x 512 plane turned 30 degrees across a volume of 512 x 512 x 500
    /// labels: what a reformatted view pays each time its plane moves.
    @Test func timingOfA512Plane() throws {
        let columns = 512, rows = 512, slices = 500
        let volume = try MaskLabelVolume(columns: columns, rows: rows, slices: slices,
                                         storage: .uint8(Data(repeating: 5, count: columns * rows * slices)))
        let grid = try #require(MaskVolumeGrid(columns: columns, rows: rows, orientation: Self.axial,
                                               origins: (0..<slices).map { SIMD3(-200, -200, Double($0) * 0.8) },
                                               columnSpacing: 0.78, rowSpacing: 0.78))
        let angle = Double.pi / 6
        let plane = try #require(MaskSamplingPlane(corner: SIMD3(-200, -200 + 0.78 * 256 - 200 * cos(angle), 200 - 200 * sin(angle)),
                                                   orientation: [1, 0, 0, 0, cos(angle), sin(angle)], columnSpacing: 0.78,
                                                   rowSpacing: 0.78, width: 512, height: 512))
        var timings: [Double] = []
        var inside = 0
        for run in 0..<6 {
            let started = ContinuousClock.now
            let labels = try #require(grid.sample(volume, on: plane))
            let elapsed = ContinuousClock.now - started
            if run == 0 { inside = labels.reduce(0) { $0 + ($1 == 0 ? 0 : 1) } } else {
                timings.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1e3)
            }
        }
        timings.sort()
        print("MaskVolumeGrid.sample 512x512 oblique plane on 512x512x500 (8-bit): median \(timings[timings.count / 2]) ms, "
              + "best \(timings[0]) ms, \(inside) pixels inside")
        #expect(inside > 100_000)
        // Generous: a draw that takes this long would be seen dragging.
        #expect(timings[timings.count / 2] < 100)
    }

    @Test func aRegularGridIsOneAffine() throws {
        // A tilted gantry: each slice 2.5 mm on and 0.2 mm sideways.
        let origins = (0..<4).map { SIMD3(-10 - 0.2 * Double($0), 20, 5 + 2.5 * Double($0)) }
        let grid = try #require(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: origins,
                                               columnSpacing: 0.8, rowSpacing: 0.6))
        let affine = try #require(grid.affine)
        #expect(affine.origin == origins[0])
        #expect(affine.columnStep == SIMD3(0.8, 0, 0))
        #expect(affine.rowStep == SIMD3(0, 0.6, 0))
        let off = affine.sliceStep - SIMD3(-0.2, 0, 2.5)
        #expect((off * off).sum().squareRoot() < 1e-12)
        // The voxel the affine names is the one a plane through it samples.
        let volume = try Self.volume(slices: 4)
        let centre = affine.origin + affine.columnStep * 4 + affine.rowStep * 3 + affine.sliceStep * 2
        let plane = try #require(MaskSamplingPlane(origin: centre, orientation: Self.axial, columnSpacing: 0.8, rowSpacing: 0.6,
                                                   width: 1, height: 1))
        #expect(Self.values(try #require(grid.sample(volume, on: plane)), wide: false) == [Self.label(4, 3, 2, wide: false)])
    }

    @Test func aGridOfOneSliceStepsByItsThickness() throws {
        let grid = try #require(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: [SIMD3(1, 2, 3)],
                                               columnSpacing: 0.8, rowSpacing: 0.6, sliceThickness: 4))
        #expect(grid.affine?.sliceStep == SIMD3(0, 0, 4))
    }

    @Test func slicesOutOfTheirRegularPlaceMakeNoAffine() throws {
        // Out of the order of their depth, and unevenly spaced by more than half a step.
        for origins in [[SIMD3<Double>(0, 0, 0), SIMD3(0, 0, 5), SIMD3(0, 0, 2.5), SIMD3(0, 0, 7.5)],
                        [SIMD3<Double>(0, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 0, 2), SIMD3(0, 0, 12)]] {
            let grid = try #require(MaskVolumeGrid(columns: 6, rows: 5, orientation: Self.axial, origins: origins,
                                                   columnSpacing: 0.8, rowSpacing: 0.6))
            #expect(grid.affine == nil)
        }
    }
}
