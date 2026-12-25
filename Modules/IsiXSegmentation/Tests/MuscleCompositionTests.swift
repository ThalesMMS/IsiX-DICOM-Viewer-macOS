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
import IsiXSegmentation

@Suite struct MuscleCompositionTests {
    private let size = 128 * 128
    private let names = ["psoas_major_left", "psoas_major_right"]

    private func layer(_ terms: [String], wide: Bool = false, square: Bool = false,
                       clipped: Bool = false) throws -> MaskLayer {
        let key = MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "2", frameOfReferenceUID: "3", phase: 2)
        let grid = MaskPlacement(orientation: [1,0,0,0,1,0], origins: [[0,0,6],[0,0,3],[0,0,0]],
                                 columnSpacing: square ? 1 : 0.5, rowSpacing: square ? 1 : 2)
        let labels = terms.enumerated().map { i, name in
            MaskLabel(value: i+1+(wide ? 300 : 0), name: name, red: 1, green: 0, blue: 0)
        }
        var data = [UInt16](repeating: 0, count: 3 * size)
        for y in 47..<57 {
            for x in 26..<40 {
                data[size + 128*y + x] = UInt16(labels[x < 36 ? 1 : 0].value)
            }
        }
        if clipped { data[0] = 1 }
        if terms.count > 2 { data[size + 128*57 + 39] = UInt16(labels[2].value) }
        let storage: MaskLabelVolume.Storage = wide ? .uint16(data.withUnsafeBytes { Data($0) }) :
            .uint8(Data(data.map { UInt8($0) }))
        let volume = try MaskLabelVolume(columns: 128, rows: 128, slices: 3, storage: storage)
        return try MaskLayer(name: "CT", key: key, volume: volume, labels: labels, placement: grid)
    }

    private func image() -> [Float] {
        var hu = [Float](repeating: -1000, count: size)
        for y in 10..<118 {
            for x in 10..<118 {
                var v: Float = -90
                if (25..<103).contains(y) && (25..<103).contains(x) { v = 50 }
                if (40..<88).contains(y) && (40..<88).contains(x) { v = -100 }
                if (28..<31).contains(y) && (40..<47).contains(x) { v = -120 }
                hu[y*128+x] = v
            }
        }
        return hu
    }

    private func source(_ z: Int) -> MaskSourceSlice {
        MaskSourceSlice(sopInstanceUID: "1.2.3", frameNumber: z + 1, origin: [0,0,Double(6 - 3*z)],
                        orientation: [1,0,0,0,1,0])
    }

    private func analyze(_ mask: MaskLayer, _ hu: [Float], z: Int = 1) throws -> L3Composition {
        let ref = try #require(L3Composition.Reference(layer: mask, slice: z, source: source(z), confirmed: true))
        return try L3Composition(layers: [mask], reference: ref, calibratedCT: hu)
    }

    @Test(arguments: [false, true]) func physicalRegionsAndBrush(wide: Bool) throws {
        let abdominal = try layer(names, wide: wide)
        let profile = MuscleProfile.abdomen
        let scored = try MaskRegions(.muscles(profile), layers: [abdominal])
        #expect(scored.measures[19]?.volumeML == 0.3)
        #expect(scored.measures[20]?.volumeML == 0.12)
        #expect(scored.measures[profile.right]?.voxels == 100)
        #expect(scored.measures[profile.left]?.voxels == 40)
        #expect(!scored.touchesBoundary)
        let cut = try analyze(abdominal, image())
        #expect(cut.muscles[19]?.areaCM2 == 1)
        #expect(cut.muscles[profile.left]?.areaCM2 == 0.4)
        #expect(cut.muscles[profile.right]?.meanHU == 50)
        #expect(cut.identifiedMuscles?.areaCM2 == 1.4)
        #expect(cut.muscles[1] == nil)
        #expect(cut.reference.phase == 2 && cut.reference.frame == 2)
        let before = abdominal.volume.plane(1)
        let value = abdominal.labels[1].value
        let after = try profile.correctedPlane(layer: abdominal, slice: 1, plane: before, label: value, x: 35, y: 51, adding: false)
        #expect(before != after)
        let restored = try profile.correctedPlane(layer: abdominal, slice: 1, plane: after, label: value, x: 35, y: 51, adding: true)
        #expect(restored == before)
        let head = try layer(["masseter_left","masseter_right","tongue"], wide: wide)
        let group = try MaskRegions(.muscles(.head), layers: [head])
        #expect(group.union.voxels == 141)
        #expect(group.measures[MuscleProfile.head.right]?.voxels == 100)
        #expect(group.measures[MuscleProfile.head.left]?.voxels == 40)
        #expect(!MaskRegions.Study.muscles(.abdomen).supports(head))
    }

    /// One correction at a time, however many, down to the slice of the layer.
    @Test(arguments: [false, true]) func everyCorrectionIsUndoneInTurn(wide: Bool) throws {
        let mask = try layer(names, wide: wide)
        let original = mask.volume.plane(1), value = mask.labels[1].value
        func corrected(_ plane: Data, _ step: Int) throws -> Data {
            // Discs that overlap, and every fifth one takes part of them off.
            try MuscleProfile.abdomen.correctedPlane(layer: mask, slice: 1, plane: plane, label: value,
                                                     x: 60 + step % 10 * 2, y: 60 + step / 10 * 2, adding: step % 5 != 4)
        }
        var history = PlaneEditHistory()
        var shown = [original]
        for step in 0..<50 {
            let plane = history.current ?? original
            let next = try corrected(plane, step)
            let changed = history.record(next, from: plane)
            #expect(changed)
            #expect(history.current == next)
            shown.append(next)
        }
        let last = shown[50]
        let unchanged = history.record(last, from: last)
        #expect(!unchanged, "a click that changes nothing is no correction")
        for left in stride(from: 49, through: 1, by: -1) {
            history.undo()
            #expect(history.current == shown[left], "\(left) corrections left")
            guard left == 30 else { continue }
            // What a reviewed layer made now has.
            var volume = mask.volume
            let plane = try #require(history.current)
            try volume.replace(slices: 1..<2, with: wide ? .uint16(plane) : .uint8(plane))
            #expect(volume.plane(1) == shown[30])
            // A correction made after some are undone follows the plane shown.
            let other = try MuscleProfile.abdomen.correctedPlane(layer: mask, slice: 1, plane: plane, label: value, x: 100, y: 100, adding: true)
            let changed = history.record(other, from: plane)
            #expect(changed)
            history.undo()
            #expect(history.current == shown[30])
        }
        history.undo()
        #expect(history.current == nil, "the slice is the layer's again")
        history.undo()
        #expect(history.current == nil)
    }

    @Test func touchingCompartmentsAndOpenWall() throws {
        let abdominal = try layer(names, square: true)
        var hu = image()
        let result = try analyze(abdominal, hu)
        #expect(result.wallClosed)
        // Independent 6 mm disk closure of the rectangular phantom on a 1 mm grid.
        #expect(result.tissues[1]?.areaCM2 == 55.8)
        #expect(result.tissues[2]?.areaCM2 == 0.77)
        #expect(result.tissues[3]?.areaCM2 == 22.48)
        #expect(result.tissues[4]?.areaCM2 == 37.59)
        #expect(result.tissues[1]?.meanHU == -90)
        #expect(result.tissues[2]?.meanHU == -8120.0/77)
        #expect(result.tissues[3]?.meanHU == -100)
        #expect(result.tissueCodesUInt8[29*128+43] == 2)
        #expect(result.tissueCodesUInt8[60*128+60] == 3)
        #expect(result.tissues[5] == nil)
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String:Any]
        #expect(saved?["muscleBitsUInt32LE"] as? String == result.muscleBitsUInt32LE.base64EncodedString())
        #expect(saved?["tissueCodesUInt8"] as? String == result.tissueCodesUInt8.base64EncodedString())
        for y in 25..<40 { for x in 45..<83 { hu[y*128+x] = -90 } }
        let open = try analyze(abdominal, hu)
        #expect(!open.wallClosed)
        #expect(open.tissues[6]?.areaCM2 == 84.69)
        #expect(open.tissues[3] == nil && open.tissues[1] == nil && open.tissues[2] == nil)
    }

    /// Nested ellipses of 340 x 230 mm on a 0.75 mm grid: skin, 25 mm of subcutaneous
    /// fat, a 14 mm muscular wall and visceral fat around two psoas discs. Every edge
    /// is blurred by 0.55 mm, and the noise has a deviation of 10 HU.
    private func skinned(_ skin: Double, open: Bool) throws -> L3Composition {
        let width = 480, height = 336, step = 0.75
        var hu = [Float](repeating: 0, count: width * height)
        var labels = Data(count: hu.count)
        var random: UInt64 = 1
        func uniform() -> Double {
            random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(random >> 32) / 4_294_967_296
        }
        for row in 0..<height {
            for column in 0..<width {
                let x = (Double(column) - 239.5) * step, y = (Double(row) - 167.5) * step
                /// How much of the pixel is deeper than `depth` under the surface.
                func inside(_ depth: Double) -> Double {
                    let a = 170 - depth, b = 115 - depth
                    let k = hypot(x / a, y / b), slope = hypot(x / (a*a), y / (b*b))
                    return 0.5 * erfc(k * (k - 1) / slope / 0.55 / 2.squareRoot())
                }
                var value = -1000 + 1045 * inside(0) - 145 * inside(skin)
                if !(open && abs(x) < 30 && y < 0) {
                    value += 145 * inside(skin + 25) - 145 * inside(skin + 39)
                }
                if hypot(abs(x) - 40, y - 20) <= 15 {
                    value = 45
                    labels[row*width + column] = x < 0 ? 2 : 1
                }
                let noise = (0..<12).reduce(-6.0) { sum, _ in sum + uniform() }
                hu[row*width + column] = Float(value + 10 * noise)
            }
        }
        let grid = MaskPlacement(orientation: [1,0,0,0,1,0], origins: [[0,0,0]], columnSpacing: step, rowSpacing: step)
        let volume = try MaskLabelVolume(columns: width, rows: height, slices: 1, storage: .uint8(labels))
        let mask = try MaskLayer(name: "CT", key: MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "2", frameOfReferenceUID: "3", phase: 0),
                                 volume: volume, labels: names.enumerated().map { MaskLabel(value: $0+1, name: $1, red: 1, green: 0, blue: 0) },
                                 placement: grid)
        let source = MaskSourceSlice(sopInstanceUID: "1.2.3", frameNumber: 1, origin: [0,0,0], orientation: [1,0,0,0,1,0])
        let reference = try #require(L3Composition.Reference(layer: mask, slice: 0, source: source, confirmed: true))
        return try L3Composition(layers: [mask], reference: reference, calibratedCT: hu)
    }

    @Test(arguments: [1.0, 2.4, 3.0]) func skinIsNotTheMuscularWall(skin: Double) throws {
        func ellipse(_ depth: Double) -> Double { .pi * (170 - depth) * (115 - depth) / 100 }
        let subcutaneous = ellipse(skin) - ellipse(skin + 25)
        let visceral = ellipse(skin + 39) - 2 * .pi * 15 * 15 / 100
        let result = try skinned(skin, open: false)
        #expect(result.method == "L3-CT/2")
        #expect(result.wallClosed)
        #expect(abs(try #require(result.tissues[1]).areaCM2 / subcutaneous - 1) < 0.05)
        #expect(abs(try #require(result.tissues[3]).areaCM2 / visceral - 1) < 0.05)
        let open = try skinned(skin, open: true)
        #expect(!open.wallClosed)
        #expect(open.tissues[6] != nil)
        #expect(open.tissues[1] == nil && open.tissues[2] == nil && open.tissues[3] == nil)
    }

    @Test func overlappingMapsKeepBothContoursAndCountUnionOnce() throws {
        let a = try layer(names)
        let b = try layer(["quadratus_lumborum_left", "quadratus_lumborum_right"], wide: true)
        let measure = try MaskRegions(.muscles(.abdomen), layers: [a, b])
        #expect(measure.union.voxels == 140)
        #expect(measure.overlap.voxels == 140)
        #expect(measure.measures[MuscleProfile.abdomen.right]?.voxels == 100)
        let reference = try #require(L3Composition.Reference(layer: a, slice: 1, source: source(1), confirmed: true))
        let cut = try L3Composition(layers: [a, b], reference: reference, calibratedCT: image())
        #expect(cut.identifiedMuscles?.areaCM2 == 1.4)
        #expect(cut.muscles[21]?.areaCM2 == 1)
        let pixel = cut.muscleBitsUInt32LE.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: (47 * 128 + 26) * 4, as: UInt32.self)
        }
        #expect(pixel == 1 << 19 | 1 << 21)
    }

    @Test func missingLevelMetalTruncationAndEmptyPlane() throws {
        let clipped = try layer(names, clipped: true)
        let partial = try MaskRegions(.muscles(.abdomen), layers: [clipped])
        #expect(partial.touchesBoundary)
        #expect(L3Composition.Reference(layer: clipped, slice: 1, source: source(1), confirmed: false) == nil)
        #expect(L3Composition.Reference(layer: clipped, slice: 1, source: source(0), confirmed: true) == nil)
        var hu = image()
        let reference = try #require(L3Composition.Reference(layer: clipped, slice: 1, source: source(1), confirmed: true))
        let changed = try layer(names, square: true)
        #expect(throws: L3Composition.Failure.selection) {
            try L3Composition(layers: [changed], reference: reference, calibratedCT: hu)
        }
        #expect(throws: L3Composition.Failure.segmentation) { try analyze(clipped, hu, z: 2) }
        hu[64*128+64] = 3000
        #expect(throws: L3Composition.Failure.saturation) { try analyze(clipped, hu) }
        hu[64*128+64] = .nan
        #expect(throws: L3Composition.Failure.calibration) { try analyze(clipped, hu) }
        hu = image()
        for x in 0..<11 { hu[64*128+x] = 10 }
        #expect(throws: L3Composition.Failure.coverage) { try analyze(clipped, hu) }
        let spine = try layer(["other","vertebrae_L3"])
        let repeatRead = try (0..<3).map { _ in try SpineLevels(layer: spine).suggestedL3 }
        #expect(repeatRead == [1,1,1])
        let noL3 = try SpineLevels(layer: layer(["other","vertebrae_L2"]))
        #expect(noL3.suggestedL3 == nil)
    }
}
