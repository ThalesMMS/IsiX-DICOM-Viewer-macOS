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
@testable import IsiXVolumeRendering

@Suite struct VisibleVolumeTests {
    private func solids(reversed: Bool = false, mr: Bool = false) -> (VisibleVolume, Data, Data) {
        let calibration = VisibleVolume.Calibration(column: [0.8, 0, 0], row: [0, 1.25, 0],
                                                    step: [0, 0, reversed ? -2.5 : 2.5])
        let volume = VisibleVolume(columns: 64, rows: 64, slices: 36, calibration: calibration, hounsfield: !mr)!
        var pixels = [Float](), mask = Data()
        for k in 0..<36 {
            let z = reversed ? 35 - k : k
            for y in 0..<64 {
                for x in 0..<64 {
                    let a = (8..<24).contains(x) && (20..<44).contains(y) && (6..<20).contains(z)
                    let b = (34..<50).contains(x) && (20..<44).contains(y) && (16..<30).contains(z)
                    let body = (x - 32) * (x - 32) * 24 * 24 + (y - 32) * (y - 32) * 29 * 29 < 29 * 29 * 24 * 24
                    let value: Float = a ? 780 : b ? 1150 : (60..<62).contains(y) ? 330 : body ? 50 : -1000
                    pixels.append(mr ? value + 1000 : value)
                    mask.append(a || b ? 1 : 0)
                }
            }
        }
        return (volume, pixels.withUnsafeBytes { Data($0) }, mask)
    }

    @Test(arguments: [false, true])
    func thresholdCropPlaneLabelsAndRestore(reversed: Bool) throws {
        let (volume, data, known) = solids(reversed: reversed)
        let original = Data(data)
        let whole = try volume.measure(samples: data, threshold: 500, delta: 50, clippingPlanes: [])
        #expect(whole.count == 10752)
        #expect(whole.mask == known)
        #expect(abs((whole.millilitres ?? 0) - 26.880) < 1e-8)
        let box: [Float] = [1,0,0,-8, -1,0,0,23, 0,1,0,-20, 0,-1,0,43, 0,0,1,0, 0,0,-1,35]
        let plane = try VisibleVolume.slabPlanes(camera: [0,0,0, 0,1,0], near: 0, far: 100,
                                                  voxelToWorld: [0.8,0,0,0, 0,1.25,0,0, 0,0,2.5,0, -25.2,-39.375,0,1])
        let labels = Data(known.indices.map { $0 % 64 < 32 ? 0 : 1 })
        let clipped = try volume.measure(samples: data, threshold: 500, delta: 50, clippingPlanes: box)
        let cut = try volume.measure(samples: data, threshold: 500, delta: 50, clippingPlanes: plane)
        let hidden = try volume.measure(samples: data, threshold: 500, delta: 50, clippingPlanes: [], labels: labels)
        for half in [clipped, cut, hidden] {
            #expect(half.count == 5376)
            #expect(abs((half.millilitres ?? 0) - 13.44) < 1e-8)
        }
        #expect(clipped.mask == Data(known.indices.map { $0 % 64 < 32 ? known[$0] : 0 }))
        #expect(cut.mask == Data(known.indices.map { ($0 / 64) % 64 >= 32 ? known[$0] : 0 }))
        #expect(hidden.mask == Data(known.indices.map { $0 % 64 >= 32 ? known[$0] : 0 }))
        let empty = try volume.measure(samples: data, threshold: 500, delta: 50, clippingPlanes: box, labels: labels)
        #expect(empty.count == 0)
        #expect(empty.mask == Data(count: known.count))
        let before = try volume.measure(samples: data, threshold: 240, delta: 50, clippingPlanes: [])
        #expect(abs((before.millilitres ?? 0) - 38.4) < 1e-8)
        let body = try volume.bodySelection(samples: data)
        let after = try volume.measure(samples: data, threshold: 240, delta: 50, clippingPlanes: [], body: body)
        #expect(after.mask == known)
        #expect(after.millilitres == whole.millilitres)
        let combined = try volume.measure(samples: data, threshold: 240, delta: 50, clippingPlanes: plane,
                                          labels: labels, body: body)
        #expect(combined.count == 2688)
        #expect(combined.mask == Data(known.indices.map { $0 % 64 >= 32 ? cut.mask[$0] : 0 }))
        let restored = try volume.measure(samples: data, threshold: 240, delta: 50, clippingPlanes: [])
        #expect(restored.mask == before.mask)
        #expect(original == data)
    }

    @Test func unitsSensitivityLimitsAndInputChecks() throws {
        let (mr, data, mask) = solids(reversed: true, mr: true)
        #expect(!mr.hounsfield)
        #expect(throws: VisibleVolume.Failure.invalidInput) { try mr.bodySelection(samples: data) }
        let selected = try mr.measure(samples: data, threshold: 1500, delta: 43, clippingPlanes: [])
        #expect(selected.mask == mask)
        let grid = try #require(VisibleVolume(columns: 4, rows: 2, slices: 1, calibration: nil, hounsfield: true))
        let samples = [Float](arrayLiteral: 149,150,199,200,249,250,.nan,.infinity).withUnsafeBytes { Data($0) }
        let result = try grid.measure(samples: samples, threshold: 200, delta: 50, clippingPlanes: [])
        #expect(result.count == 3)
        #expect(result.atLowerThreshold == 5)
        #expect(result.atHigherThreshold == 1)
        #expect(result.millilitres == nil)
        #expect(throws: VisibleVolume.Failure.invalidInput) { try grid.bodySelection(samples: samples) }
        #expect(throws: VisibleVolume.Failure.invalidInput) {
            try grid.measure(samples: samples, threshold: 200, delta: 50, clippingPlanes: [.nan,0,0,0])
        }
        #expect(throws: VisibleVolume.Failure.invalidInput) {
            try grid.measure(samples: samples, threshold: 200, delta: 50, clippingPlanes: [], labels: Data(count: 4))
        }
        #expect(VisibleVolume(columns: .max, rows: 2, slices: 1, calibration: nil, hounsfield: true) == nil)
        #expect(VisibleVolume.Calibration(column: [1,0,0], row: [0,2,0], step: [1,2,0]) == nil)
        let tilted = try #require(VisibleVolume.Calibration(column: [1,0,0], row: [0,2,0], step: [1,2,-3]))
        #expect(abs(tilted.millilitres - 0.006) < 1e-9)
    }

    @Test func thresholdRequiresAWholeLocalizedFloat() throws {
        let english = Locale(identifier: "en_US")
        #expect(VisibleVolume.threshold("200,5", locale: english) == nil)
        #expect(VisibleVolume.threshold(" 200.5 ", locale: english) == 200.5)
        for invalid in ["", "100foo", "200 HU", "1 000", "5e", "1e50", "1e-50", "nan", "inf"] {
            #expect(VisibleVolume.threshold(invalid, locale: english) == nil)
        }
        for language in ["pt_BR", "fr_FR", "de_DE"] {
            let locale = Locale(identifier: language)
            #expect(VisibleVolume.threshold("200.5", locale: locale) == nil)
            let threshold = try #require(VisibleVolume.threshold("200,5", locale: locale))
            let grid = try #require(VisibleVolume(columns: 3, rows: 1, slices: 1, calibration: nil, hounsfield: true))
            let pixels = [Float](arrayLiteral: 200, 200.25, 200.5).withUnsafeBytes { Data($0) }
            let result = try grid.measure(samples: pixels, threshold: threshold, delta: 50, clippingPlanes: [])
            #expect(result.mask == Data([0, 0, 1]))
        }
        for language in ["en_US", "pt_BR", "fr_FR", "de_DE", "ar_SA"] {
            let locale = Locale(identifier: language)
            for signal: Float in [-0.00000023, 0, 0.3, 1.000005, 500, .leastNonzeroMagnitude, .greatestFiniteMagnitude] {
                let text = VisibleVolume.thresholdText(signal, locale: locale)
                #expect(VisibleVolume.threshold(text, locale: locale) == signal)
            }
        }
    }

    @Test func placementChangesCanPreserveVoxelVolume() throws {
        func calibrated(_ origin: SIMD3<Double> = .zero, z: Double = 2.5, frame: String = "1.2.3") throws
            -> VisibleVolume.Calibration {
            try #require(VisibleVolume.Calibration(column: [0.8, 0, 0], row: [0, 1.25, 0], step: [0, 0, z],
                                                   origin: origin, frameOfReference: frame))
        }
        let initial = try calibrated()
        let unchanged = try calibrated()
        #expect(initial == unchanged)
        for changed in try [calibrated([1, 0, 0]), calibrated(z: -2.5), calibrated(frame: "1.2.4")] {
            #expect(changed.millilitres == initial.millilitres)
            #expect(changed != initial)
        }
    }

    @Test func clippingAndEmptyBodyAreIndependentOfTransferSettings() throws {
        let calibration = try #require(VisibleVolume.Calibration(column: [1,0,0], row: [0,1,0], step: [0,0,1]))
        let grid = try #require(VisibleVolume(columns: 8, rows: 8, slices: 8, calibration: calibration, hounsfield: true))
        let samples = [Float](repeating: -1000, count: grid.count).withUnsafeBytes { Data($0) }
        #expect(throws: VisibleVolume.Failure.noBody) { try grid.bodySelection(samples: samples) }
        let restored = try grid.measure(samples: samples, threshold: -1000, delta: 50, clippingPlanes: [])
        #expect(restored.count == grid.count)
        #expect(restored.mask == Data(repeating: 1, count: grid.count))
        let slice = try grid.measure(samples: samples, threshold: -1000, delta: 50,
                                     clippingPlanes: [1,1,1,-7, -1,-1,-1,7])
        let expected = Data((0..<grid.count).map { i -> UInt8 in
            let x = i % 8, y = i / 8 % 8, z = i / 64
            return x + y + z == 7 ? 1 : 0
        })
        #expect(slice.mask == expected)
        #expect(slice.count == 36)
        #expect(slice.atLowerThreshold == 36)
        #expect(slice.atHigherThreshold == 0)
    }

    @Test func cancelledMeasurementCannotPublishAPartialLayer() async throws {
        let (grid, data, _) = solids()
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try grid.measure(samples: data, threshold: 500, delta: 50, clippingPlanes: [])
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }
}
