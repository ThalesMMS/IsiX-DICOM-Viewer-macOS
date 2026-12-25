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
import IsiXImaging
import IsiXVolumeRendering
import Testing
import simd

@Suite struct VolumeStructureDisplayTests {
    @Test func physicalPlacement() {
        let size = SIMD3(64, 64, 36)
        let image = simd_float4x4(diagonal: SIMD4(0.8, 1.25, 2.5, 1))
        var mask = image
        #expect(VolumeStructureSelection.order(size: size, image: image, mask: mask) == .forward)
        mask.columns.0.x = -0.8
        mask.columns.3.x = 63 * 0.8
        #expect(VolumeStructureSelection.order(size: size, image: image, mask: mask) == nil)
        mask = image
        mask.columns.2.z = -2.5
        mask.columns.3.z = 35 * 2.5
        #expect(VolumeStructureSelection.order(size: size, image: image, mask: mask) == .reversed)
        mask.columns.3.z += 0.03
        #expect(VolumeStructureSelection.order(size: size, image: image, mask: mask) == nil)
    }

    /// Slices whose positions were rounded in the file. The volume counts them
    /// along the normal, `step` apart from the first; the mask was laid on
    /// them in the order of the file, which may be the other one.
    @Test(arguments: [(0.0, 2.0 / 3, 450, 1000.0), (1.0, 1.0, 176, 1000.0), (1.0, 1.0, 176, 100.0)], [false, true])
    func roundedPositions(series: (tilt: Double, step: Double, count: Int, scale: Double), descending: Bool) throws {
        let (a, b) = (0.2 * series.tilt, -0.15 * series.tilt)
        let row = SIMD3(cos(a), sin(a), 0), column = SIMD3(-sin(a) * cos(b), cos(a) * cos(b), sin(b)), normal = simd_cross(row, column)
        let first = SIMD3(-83.417, -101.293, -62.8561), size = SIMD3(12, 10, series.count)
        let origins = (0..<series.count).map { i in
            ((first + normal * (series.step * Double(i))) * series.scale).rounded(.toNearestOrAwayFromZero) / series.scale
        }
        func placed(_ origin: SIMD3<Double>, _ step: SIMD3<Double>) -> simd_float4x4 {
            func column4(_ v: SIMD3<Double>, _ w: Float) -> SIMD4<Float> { SIMD4(SIMD3<Float>(v), w) }
            return simd_float4x4(columns: (column4(row * 0.5, 0), column4(column * 0.5, 0), column4(step, 0), column4(origin, 1)))
        }
        let laid = descending ? origins.reversed() : origins
        let mask = placed(laid[0], (laid[series.count - 1] - laid[0]) / Double(series.count - 1))

        let orientation = [row.x, row.y, row.z, column.x, column.y, column.z, normal.x, normal.y, normal.z]
        let stack = SliceStackOrder(origins: origins.map { [$0.x, $0.y, $0.z] }, orientations: origins.map { _ in orientation })
        let measured = simd_distance(origins[1], origins[2]), interval = stack.volumeInterval(measured: measured)
        let order = VolumeStructureSelection.order(size: size, image: placed(origins[0], normal * interval), mask: mask)
        #expect(order == (descending ? .reversed : .forward))
        // The step from slice 1 to 2 leaves the last slice further than the mask is let to be.
        #expect(VolumeStructureSelection.order(size: size, image: placed(origins[0], normal * measured), mask: mask) == nil)

        // Another place is still told.
        #expect(VolumeStructureSelection.order(size: size, image: placed(origins[0] + normal * 0.03, normal * interval), mask: mask) == nil)
        var reflected = mask
        reflected.columns.0 = -mask.columns.0
        reflected.columns.3 += mask.columns.0 * Float(size.x - 1)
        #expect(VolumeStructureSelection.order(size: size, image: placed(origins[0], normal * interval), mask: reflected) == nil)

        // A label of the last slice of the volume, hidden: its voxels leave the measurement.
        var labels = Data(count: size.x * size.y * size.z)
        let plane = size.x * size.y, last = descending ? 0 : (series.count - 1) * plane
        for i in 0..<7 { labels[last + i] = 3 }
        var selection = VolumeStructureSelection(size: size)
        let taken = selection.intersect(labels: labels, bytesPerLabel: 1, order: try #require(order), hidden: [3], isolated: nil)
        let bytes = try #require(selection.bytes)
        #expect(taken && bytes.filter { $0 == 0 }.count == 7)
        #expect(bytes[(series.count - 1) * plane..<(series.count - 1) * plane + 7].allSatisfy { $0 == 0 })
    }

    @Test func filteringInBothOrders() throws {
        let size = SIMD3(64, 64, 36)
        var labels = Data(count: 64 * 64 * 36)
        for z in 6..<20 {
            for y in 20..<44 {
                for x in 8..<24 {
                    labels[(z * 64 + y) * 64 + x] = 1
                    labels[((z + 10) * 64 + y) * 64 + x + 26] = 51
                }
            }
        }
        var selection = VolumeStructureSelection(size: size)
        let acceptedShort = selection.intersect(labels: Data(labels.dropLast(4096)), bytesPerLabel: 1, order: .forward, hidden: [1], isolated: nil)
        #expect(!acceptedShort)
        #expect(selection.bytes == nil)
        let acceptedGroup = selection.intersect(labels: labels, bytesPerLabel: 1, order: .forward, hidden: [], isolated: [1, 51])
        #expect(acceptedGroup)
        let both = try #require(selection.bytes)
        #expect(both.filter { $0 == 1 }.count == 10_752)
        let acceptedHidden = selection.intersect(labels: labels, bytesPerLabel: 1, order: .forward, hidden: [1], isolated: nil)
        #expect(acceptedHidden)
        let right = try #require(selection.bytes)
        #expect(right.filter { $0 == 1 }.count == 5_376)
        #expect(right == Data(labels.map { $0 == 51 ? 1 : 0 }))
        #expect(selection.includingBody(Data(count: right.count)) == Data(count: right.count))
        #expect(selection.bytes == right)
        var mirrored: [UInt16] = []
        for z in (0..<36).reversed() {
            let start = z * 4096
            mirrored += labels[start..<(start + 4096)].map { UInt16($0) }
        }
        var reverse = VolumeStructureSelection(size: size)
        let words = mirrored.withUnsafeBytes { Data($0) }
        let acceptedReverse = reverse.intersect(labels: words, bytesPerLabel: 2, order: .reversed, hidden: [], isolated: [51])
        #expect(acceptedReverse)
        #expect(reverse.bytes == right)
    }

    @Test func privatePresentationPreservesSharedOpacity() {
        var source = Data(count: 1024)
        source[4] = 255; source[7] = 77
        source[205] = 255; source[207] = 255
        var changed = source
        VolumeStructureStyle(brightness: 0.2, contrast: 0.75, hue: 120).apply(to: &changed, label: 1)
        #expect(changed != source)
        #expect(changed[7] == 77)
        #expect(changed[204...207] == source[204...207])
        #expect(source[4] == 255)
        var restored = source
        VolumeStructureStyle().apply(to: &restored, label: 1)
        #expect(restored == source)
    }
}
