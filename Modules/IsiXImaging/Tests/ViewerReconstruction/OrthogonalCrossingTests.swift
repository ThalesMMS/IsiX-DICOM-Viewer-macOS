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

struct OrthogonalCrossingTests {
    /// The rows and columns of an axial image of a supine and of a prone patient, and of a coronal whose rows are slices.
    static let orientations: [[Double]] = [[1, 0, 0, 0, 1, 0, 0, 0, 1], [-1, 0, 0, 0, -1, 0, 0, 0, 1], [1, 0, 0, 0, 0, -1, 0, 1, 0]]
    /// The pixels of the CT and of the PET, in mm and in number: the columns of a slice, and two pairs of slices.
    static let grids: [(ct: Double, columns: Int, pet: Double, petColumns: Int)] = [(0.98, 512, 4.07, 128), (1.25, 267, 3, 111), (1, 301, 5, 60)]

    /// An image centred on `centre`: its origin is the centre of its first pixel.
    func image(_ orientation: [Double], _ spacing: Double, _ size: Int, centre: SIMD3<Double> = SIMD3(12, -180, 455)) -> OrthogonalCrossing.Image {
        var origin = centre
        for i in 0..<3 { origin[i] -= (orientation[i] + orientation[3 + i]) * spacing * Double(size - 1) / 2 }
        return .init(origin: origin, orientation: orientation, spacing: SIMD2(spacing, spacing), width: size, height: size)
    }

    /// The pixel whose centre is nearest to that of pixel `index` of the other grid, both centred on one point, and how far it is.
    func nearest(_ index: Int, _ spacing: Double, _ size: Int, _ other: Double, _ otherSize: Int) -> (indices: [Int], place: Double) {
        let place = (Double(index) - Double(size - 1) / 2) * spacing
        let distances = (0..<otherSize).map { abs((Double($0) - Double(otherSize - 1) / 2) * other - place) }
        let least = distances.min()!
        return (distances.indices.filter { distances[$0] - least < 1e-6 }, place)
    }

    @Test func thePixelCrossedIsTheNearestOne() {
        for orientation in Self.orientations {
            for grid in Self.grids {
                let ct = image(orientation, grid.ct, grid.columns), pet = image(orientation, grid.pet, grid.petColumns)
                for (from, to, sizes) in [(ct, pet, (grid.ct, grid.columns, grid.pet, grid.petColumns)), (pet, ct, (grid.pet, grid.petColumns, grid.ct, grid.columns))] {
                    for index in 0..<sizes.1 {
                        let expected = nearest(index, sizes.0, sizes.1, sizes.2, sizes.3)
                        guard abs(expected.place) < sizes.2 * Double(sizes.3) / 2 - 1e-6 else { continue }
                        let position = OrthogonalCrossing.position(x: Float(index) + 0.5, y: Float(index) + 0.5, from: from, to: to)
                        #expect(expected.indices.contains(Int(position.x)) && expected.indices.contains(Int(position.y)),
                                "\(sizes.0) to \(sizes.2) mm: pixel \(index) crosses \(position), not \(expected.indices)")
                    }
                }
            }
        }
    }

    @Test func aCrossingComesBackFromTheOtherSeries() {
        for orientation in Self.orientations {
            for grid in Self.grids {
                let ct = image(orientation, grid.ct, grid.columns), pet = image(orientation, grid.pet, grid.petColumns)
                let half = Float(grid.pet / 2 / grid.ct) + 0.001
                for index in 0..<grid.columns where abs(Double(index) - Double(grid.columns - 1) / 2) * grid.ct < grid.pet * Double(grid.petColumns) / 2 {
                    let x = Float(index) + 0.5, there = OrthogonalCrossing.position(x: x, y: x, from: ct, to: pet)
                    let back = OrthogonalCrossing.position(x: there.x, y: there.y, from: pet, to: ct)
                    #expect(abs(back.x - x) < 0.001 && abs(back.y - x) < 0.001)
                    // From the centre of the pixel of the PET, where the row of the PET puts it.
                    let centre = OrthogonalCrossing.position(x: there.x.rounded(.down) + 0.5, y: there.y.rounded(.down) + 0.5, from: pet, to: ct)
                    #expect(abs(centre.x - x) <= half && abs(centre.y - x) <= half)
                }
            }
        }
    }

    @Test func pixelsOfOneSizeAreCrossedAsTheyWere() {
        for orientation in Self.orientations {
            let ct = image(orientation, 1.25, 267), same = image(orientation, 1.25, 267), smaller = image(orientation, 1.25, 201)
            for index in 0..<267 {
                let x = Float(index) + 0.5
                #expect(OrthogonalCrossing.position(x: x, y: Float(index), from: ct, to: same) == SIMD2(x, Float(index)))
                // 33 pixels less on each side.
                let cut = OrthogonalCrossing.position(x: x, y: x, from: ct, to: smaller)
                #expect(abs(cut.x - min(max(x - 33, 0), 201)) < 0.001 && abs(cut.y - min(max(x - 33, 0), 201)) < 0.001)
            }
        }
    }

    @Test func aCrossingStaysOnTheImage() {
        let ct = image(Self.orientations[0], 1, 300), pet = image(Self.orientations[0], 4, 50)
        #expect(OrthogonalCrossing.position(x: 2, y: 298, from: ct, to: pet) == SIMD2(0, 50))
        #expect(OrthogonalCrossing.position(x: -3, y: 400, from: ct, to: ct) == SIMD2(0, 300))
        var flat = pet
        flat.spacing.y = 0
        #expect(OrthogonalCrossing.position(x: 150, y: 150, from: ct, to: flat).y == 0)
        #expect(OrthogonalCrossing.Image(origin: .zero, orientation: [Double](repeating: 0, count: 9), spacing: SIMD2(1, 1), width: 1, height: 1).orientation
                == Self.orientations[0])
    }
}
