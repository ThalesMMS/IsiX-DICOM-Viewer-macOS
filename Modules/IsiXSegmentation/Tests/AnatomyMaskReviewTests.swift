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

@Suite struct AnatomyMaskReviewTests {
    private func layer(_ names: [Int:String], phase: Int = 0, angle: Double = 0, step: Double = -2,
                       value: (Int, Int, Int) -> UInt8) throws -> MaskLayer {
        var bytes = Data()
        for z in 0..<26 { for y in 0..<42 { for x in 0..<52 { bytes.append(value(x, y, z)) } } }
        let volume = try MaskLabelVolume(columns: 52, rows: 42, slices: 26, storage: .uint8(bytes))
        let place = MaskPlacement(orientation: [cos(angle), sin(angle), 0, -sin(angle), cos(angle), 0],
                                  origins: (0..<26).map { SIMD3(0, 0, Double($0) * step) },
                                  columnSpacing: 0.8, rowSpacing: 1, sliceThickness: 4)
        let key = MaskVolumeKey(studyInstanceUID: "1.1", seriesInstanceUID: "2.25.12", frameOfReferenceUID: "1.3", phase: phase)
        return try MaskLayer(name: "synthetic", key: key, volume: volume,
                             labels: names.map { MaskLabel(value: $0.key, name: $0.value, red: 1, green: 0, blue: 0) },
                             placement: place)
    }

    @Test func recordRequiresPhaseCoverageAndUnchangedMap() throws {
        let source = try layer([12:"liver_lesion"], phase: 3) { x,y,z in
            y == 10 && z == 10 && (x == 0 || (4...10).contains(x) || (22...24).contains(x)) ? 12 : 0
        }
        let map = try layer([8:"liver_segment_1"], phase: 3) { x,_,_ in x <= 22 ? 8 : 0 }
        var review = try AnatomyMaskReview(source: source, label: source.labels[0], context: map)
        for id in 1...3 { try review.revise(id, .accept(true)) }
        let unknown = try review.output(contrast: .unknown)
        #expect(!unknown.record.followUpEligible(label: 2))
        let (volume, record) = try review.output(contrast: .portal)
        #expect(!record.followUpEligible(label: 1))
        #expect(record.followUpEligible(label: 2))
        #expect(!record.followUpEligible(label: 3))
        #expect(record.belongs(to: source.key))
        #expect(!record.belongs(to: source.key.at(phase: 4)))
        let labels = (1...3).map { MaskLabel(value: $0, name: "Liver lesion #\($0)", red: 1, green: 0, blue: 0) }
        var entries = [Int:String]()
        for i in 1...3 { entries[i] = record.description(label: i) }
        #expect(entries.count == 3)
        #expect(AnatomyReviewRecord.restored(descriptions: entries, volume: volume, labels: labels) == record)
        let altered = entries.mapValues { $0.replacingOccurrences(of: "portal", with: "arterial") }
        #expect(AnatomyReviewRecord.restored(descriptions: altered, volume: volume, labels: labels) == nil)
        var moved = volume
        var plane = Data(moved.plane(10))
        plane.swapAt(10 * 52 + 4, 10 * 52 + 12)
        try moved.replace(slices: 10..<11, with: .uint8(plane))
        #expect(AnatomyReviewRecord.restored(descriptions: entries, volume: moved, labels: labels) == nil)
        var layer = try MaskLayer(name: "reviewed", key: source.key, volume: volume, labels: labels, anatomyReview: record)
        let original = layer
        layer.markSaved(as: "2.2", labelMap: true, snapshot: original, tracking: [1:"2.25.77"],
                        algorithms: [1:AnatomyReviewRecord.algorithm])
        try layer.update(opacity: 0.7)
        #expect(layer.anatomyReview == record && layer.trackingUIDs[1] == "2.25.77")
        #expect(layer.segmentAlgorithms[1] == AnatomyReviewRecord.algorithm)
        try layer.replace(slices: 10..<11, with: .uint8(plane))
        #expect(layer.anatomyReview == nil && layer.trackingUIDs.isEmpty && layer.segmentAlgorithms.isEmpty)
        var restored = original
        restored.markRead(from: "2.2", complete: false, review: record)
        #expect(restored.anatomyReview == nil)
        entries.removeValue(forKey: 3)
        #expect(AnatomyReviewRecord.restored(descriptions: entries, volume: volume, labels: labels) == nil)
    }

    private func frames(_ layer: MaskLayer) throws -> [MaskSourceSlice] {
        let place = try #require(layer.placement)
        return place.origins.enumerated().map { z, origin in
            MaskSourceSlice(sopInstanceUID: "2.25.438", frameNumber: z + 1,
                            origin: origin, orientation: place.orientation)
        }
    }

    @Test func aReviewAfterAChangeOfPlaneKeepsTheImagesOfItsLayer() throws {
        let drawn = try layer([2:"liver lesion"]) { x,y,z in (9...10).contains(z) && (3...7).contains(x) && (8...10).contains(y) ? 2 : 0 }
        let map = try layer([7:"liver_segment_3", 4:"liver_segment_8"]) { x,_,_ in x < 5 ? 7 : 4 }
        let place = try #require(drawn.placement)
        func laid(_ images: [MaskSliceImage?]) throws -> MaskLayer {
            try MaskLayer(name: "drawn", key: drawn.key, volume: drawn.volume, labels: drawn.labels, placement: place, sliceImages: images)
        }
        let source = try laid((0..<26).map { MaskSliceImage(sopInstanceUID: "2.25.\(500 + $0)", frameNumber: nil) })
        // Read from the files, and after a change of plane and back: each image is a copy of the first,
        // and its position went through the arithmetic of two reslices.
        func stack(_ image: (Int) -> Int, moved: Double = 0) -> [MaskSourceSlice] {
            place.origins.enumerated().map { z, origin in
                MaskSourceSlice(sopInstanceUID: "2.25.\(500 + image(z))", frameNumber: nil, origin: origin + SIMD3(moved, 0, 0), orientation: place.orientation)
            }
        }
        let native = stack { $0 }, returned = stack({ _ in 0 }, moved: 1e-6)
        let label = MaskLabel(value: 1, name: "Liver lesion #1", red: 1, green: 0, blue: 0)
        func reviewed(_ source: MaskLayer, frames: [MaskSourceSlice]?) throws -> MaskLayer {
            var review = try AnatomyMaskReview(source: source, label: source.labels[0], context: map)
            try review.revise(1, .accept(true))
            let (volume, record) = try review.output(contrast: .portal, frames: frames)
            return try MaskLayer(name: "review", key: source.key, volume: volume, labels: [label], placement: source.placement,
                                 sliceImages: source.sliceImages ?? [], anatomyReview: record)
        }
        func segments(_ layer: MaskLayer, shown: [MaskSourceSlice]) throws -> [String: Double]? {
            try #require(layer.anatomyReview).hepaticTargets(in: layer, frames: try #require(layer.sourceSlices(shown: shown))).first?.segmentsMM3
        }
        let before = try reviewed(source, frames: source.sourceSlices(shown: native))
        let after = try reviewed(source, frames: source.sourceSlices(shown: returned))
        let expected = try #require(try segments(before, shown: native))
        #expect(expected.keys.sorted() == ["3", "8"])
        #expect(try segments(after, shown: returned) == expected && segments(after, shown: native) == expected)
        #expect(after.anatomyReview == before.anatomyReview && after.anatomyReview?.regions[1]?.hepaticVoxels != nil)
        // The images of the stack on the screen, which name one image, give no distribution.
        #expect(try reviewed(source, frames: returned).anatomyReview?.regions[1]?.hepaticVoxels == nil)

        // Written, each frame names its own image and finds it in the series opened again.
        let written = try #require(after.sourceSlices).map {
            MaskFramePlace(references: [.init(sopInstanceUID: $0.sopInstanceUID ?? "", frameNumbers: [])], origin: $0.origin, orientation: $0.orientation)
        }
        #expect(MaskSliceMatcher(slices: native).slices(of: written) == (0..<26).map { $0 })

        // A layer that knows no image has those of the stack, as read from the files.
        let unknown = try laid([])
        #expect(unknown.sourceSlices(shown: native) == native)
        // In the order of its slices, also from a stack turned end for end.
        #expect(unknown.sourceSlices(shown: native.reversed()) == native)
        #expect(try reviewed(unknown, frames: unknown.sourceSlices(shown: native)).anatomyReview?.regions[1]?.hepaticVoxels != nil)
    }

    @Test func reviewedLiverTargetsPreservePartitionAndRequireOriginalGrid() throws {
        let source = try layer([2:"liver lesion"], phase: 3, angle: .pi / 6) { x,y,z in
            if z == 2 && x == 3 && y == 4 { return 2 } // Not accepted.
            return (9...10).contains(z) && (3...7).contains(x) && (8...10).contains(y) ? 2 : 0
        }
        let map = try layer([7:"liver_segment_3", 4:"liver_segment_8"], phase: 3, angle: .pi / 6) { x,_,_ in
            x < 5 ? 7 : 4
        }
        var review = try AnatomyMaskReview(source: source, label: source.labels[0], context: map)
        try review.revise(2, .accept(true))
        let refs = try frames(source)
        let (volume, record) = try review.output(contrast: .portal, frames: refs)
        let label = MaskLabel(value: 1, name: "Liver lesion #2", red: 1, green: 0, blue: 0)
        let description = try #require(record.description(label: 1))
        let restored = try #require(AnatomyReviewRecord.restored(descriptions: [1:description],
                                                                  volume: volume, labels: [label]))
        var output = try MaskLayer(name: "review", key: source.key, volume: volume, labels: [label],
                                   placement: source.placement, anatomyReview: restored)
        let older = try review.output(contrast: .portal)
        let legacy = try MaskLayer(name: "review", key: source.key, volume: older.volume, labels: [label],
                                   placement: source.placement, anatomyReview: older.record)
        #expect(older.record.hepaticTargets(in: legacy, frames: refs).isEmpty)
        let results = restored.hepaticTargets(in: output, frames: refs)
        #expect(results.count == 1)
        let result = try #require(results.first)
        #expect(result.label == 1 && result.component == 2 && result.slice == 9)
        #expect(result.columns == 3...7 && result.rows == 8...10)
        #expect(abs(result.volumeMM3 - 48) < 1e-6)
        #expect(abs((result.segmentsMM3["3"] ?? 0) - 19.2) < 1e-6)
        #expect(abs((result.segmentsMM3["8"] ?? 0) - 28.8) < 1e-6)
        #expect(result.segmentsMM3.count == 2)

        var misplaced = refs
        misplaced.swapAt(0, 1)
        #expect(restored.hepaticTargets(in: output, frames: misplaced).isEmpty)
        misplaced = refs
        misplaced[0] = .init(sopInstanceUID: refs[1].sopInstanceUID, frameNumber: refs[1].frameNumber,
                             origin: refs[0].origin, orientation: refs[0].orientation)
        #expect(restored.hepaticTargets(in: output, frames: misplaced).isEmpty)
        misplaced[0] = .init(sopInstanceUID: "2.25.99", frameNumber: refs[0].frameNumber,
                             origin: refs[0].origin, orientation: refs[0].orientation)
        #expect(restored.hepaticTargets(in: output, frames: misplaced).isEmpty)
        let other = try layer([2:"liver lesion"], phase: 3, angle: .pi / 6, step: -3) { _,_,_ in 2 }
        let changed = try MaskLayer(name: "review", key: source.key, volume: volume, labels: [label],
                                    placement: other.placement, anatomyReview: restored)
        let otherRefs = try frames(other)
        #expect(restored.hepaticTargets(in: changed, frames: otherRefs).isEmpty)
        var hidden = label
        hidden.isVisible = false
        try output.update(labels: [hidden])
        #expect(restored.hepaticTargets(in: output, frames: refs).isEmpty)
        try output.update(labels: [label])
        try output.update(isVisible: false)
        #expect(restored.hepaticTargets(in: output, frames: refs).isEmpty)
        try output.update(isVisible: true)
        #expect(restored.hepaticTargets(in: output, frames: refs) == results)
        var swapped = Data(volume.plane(9))
        swapped.swapAt(8 * 52 + 3, 8 * 52 + 2)
        var modified = volume
        try modified.replace(slices: 9..<10, with: .uint8(swapped))
        let stale = try MaskLayer(name: "review", key: source.key, volume: modified, labels: [label],
                                  placement: source.placement, anatomyReview: restored)
        #expect(restored.hepaticTargets(in: stale, frames: refs).isEmpty)
        try output.replace(slices: 9..<10, with: .uint8(swapped))
        #expect(restored.hepaticTargets(in: output, frames: refs).isEmpty)
    }

    @Test func reviewedLiverTargetsRejectHolesEdgesPartialMapsAndUnknownPhase() throws {
        let source = try layer([2:"liver lesion"]) { x,y,z in
            guard z == 10 && (7...11).contains(y) else { return 0 }
            if (10...14).contains(x) && !(x == 12 && y == 9) { return 2 }
            return [0, 19, 20, 33, 34, 35, 40].contains(x) ? 2 : 0
        }
        let map = try layer([6:"liver_segment_4"]) { x,_,_ in x == 35 ? 0 : 6 }
        var review = try AnatomyMaskReview(source: source, label: source.labels[0], context: map)
        for id in 1...5 { try review.revise(id, .accept(true)) }
        let refs = try frames(source)
        let labels = (1...5).map { MaskLabel(value: $0, name: "Liver lesion #\($0)", red: 1, green: 0, blue: 0) }
        for phase in [AnatomyContrast.unknown, .arterial] {
            let (volume, record) = try review.output(contrast: phase, frames: refs)
            let output = try MaskLayer(name: "review", key: source.key, volume: volume, labels: labels,
                                       placement: source.placement, anatomyReview: record)
            let ids = record.hepaticTargets(in: output, frames: refs).map(\.component)
            #expect(ids == (phase == .unknown ? [] : [3]))
        }
    }

    @Test func sagittalProfileNeedsIndependentNativeSamples() throws {
        let body = try layer([3:"vertebral body"], step: 6) { x,y,z in
            (6...45).contains(x) && (10...31).contains(y) && (8...10).contains(z) ? 3 : 0
        }
        var result = try AnatomyMaskReview(source: body, label: body.labels[0], context: nil)
        let part = try #require(result.pieces.first)
        #expect(!part.touchesBoundary && part.vertebra == nil)
        try result.revise(part.id, .accept(true))
        let (_, record) = try result.output(contrast: .portal)
        #expect(!record.followUpEligible(label: 1))
    }

    @Test func hepaticOverlapPartitionAndSEG() throws {
        let source = try layer([12:"Lesion of liver"]) { x,y,z in
            func sphere(_ dx: Int, _ dy: Int, _ dz: Int) -> Bool { dx * dx + dy * dy + dz * dz <= 9 }
            return sphere(x-18, y-18, z-10) || sphere(x-41, y-28, z-22) || x == 0 && y == 0 && z == 0 ? 12 : 0
        }
        let segments = try layer([9:"liver_segment_3", 17:"Couinaud hepatic segment IV"]) { x,_,_ in
            x < 18 ? 9 : x < 20 ? 17 : 0
        }
        var result = try AnatomyMaskReview(source: source, label: source.labels[0], context: segments)
        #expect(result.pieces.count == 3)
        #expect(result.pieces[0].touchesBoundary)
        let original = result.unionMM3
        let lesion = result.pieces[1]
        #expect(lesion.component.representativeIndex == 10 * result.plane + 18 * 52 + 18)
        #expect(Set(lesion.distributionMM3.keys) == ["III", "IV", "?"])
        #expect(lesion.coverage == .partial)
        #expect(result.pieces[2].coverage == .outside)
        #expect(result.pieces[2].mappedMM3 == 0)
        let overlap = try #require(result.mappedUnionMM3)
        #expect(overlap < original)
        let unpaired = try AnatomyMaskReview(source: source, label: source.labels[0], context: nil)
        #expect(unpaired.mappedUnionMM3 == nil)
        #expect(unpaired.pieces[1].coverage == .unavailable)
        #expect(abs(lesion.distributionMM3.values.reduce(0,+) - lesion.volumeMM3) < 1e-6)
        #expect(abs(lesion.volumeMM3 - Double(lesion.component.indices.count) * 1.6) < 1e-6)
        let key = lesion.id
        try result.revise(key, .accept(true))
        try result.revise(key, .splitAtColumn(18))
        #expect(result.pieces[1].coverage == .contained)
        #expect(abs((result.mappedUnionMM3 ?? 0) - overlap) < 1e-6)
        #expect(!result.pieces[1].accepted)
        #expect(abs(result.unionMM3 - original) < 1e-6)
        let new = try #require(result.pieces.last)
        #expect(throws: AnatomyMaskReview.Failure.self) {
            try result.revise(key, .paint(indices: [new.component.indices[0]], adding: true))
        }
        try result.revise(key, .merge(new.id))
        try result.revise(key, .paint(indices: [lesion.component.representativeIndex], adding: false))
        #expect(abs((result.mappedUnionMM3 ?? 0) + 1.6 - overlap) < 1e-6)
        #expect(abs(result.unionMM3 + 1.6 - original) < 1e-6)
        #expect(result.pieces[1].component.representativeIndex != lesion.component.representativeIndex)
        try result.revise(key, .accept(true))
        let output = try result.reviewedVolume()
        let labels = [MaskLabel(value: 1, name: "reviewed", red: 1, green: 0, blue: 0)]
        var builder = MaskLabelMapAssembly(columns: 52, rows: 42, slices: 26, largestNumber: 1)
        for (i, plane) in MaskSegmentPlan.planes(of: output, labels: labels).enumerated() {
            let placed = try builder.place(plane, slice: i, background: 0)
            #expect(placed)
        }
        #expect(try builder.volume().storage.data == output.storage.data)
        #expect(output.storage.data.reduce(0) { $0 + Int($1) } == lesion.component.indices.count - 1)
        #expect(source.volume.storage.data[lesion.component.representativeIndex] == 12)
        #expect(throws: AnatomyMaskReview.Failure.self) {
            _ = try AnatomyMaskReview(source: source, label: source.labels[0],
                context: layer([4:"liver_segment_2"], phase: 1) { _,_,_ in 4 })
        }
    }

    @Test func vertebralLimitationsAndReview() throws {
        let bodies = try layer([4:"Vertebral body"], step: 1) { x,y,z in
            guard (6...45).contains(x), (10...31).contains(y) else { return 0 }
            // Mild wedging on a synthetic contour provides a ratio only.
            return (4...(y < 18 ? 19 : 20)).contains(z) ? 4 : 0
        }
        var result = try AnatomyMaskReview(source: bodies, label: bodies.labels[0], context: nil)
        let part = try #require(result.pieces.first)
        let profile = try #require(part.vertebra)
        #expect(abs(profile.anteriorToPosterior - 16.0 / 17.0) < 0.01)
        #expect(part.level == nil && !part.accepted)
        for reason in [AnatomyMaskReview.Limitation.implant, .previousDeformity, .endplates, .numbering] {
            try result.revise(part.id, .accept(true))
            try result.revise(part.id, .limitation(reason))
            #expect(!result.pieces[0].accepted)
            #expect(throws: AnatomyMaskReview.Failure.self) { try result.revise(part.id, .accept(true)) }
            #expect(throws: AnatomyMaskReview.Failure.self) { _ = try result.reviewedVolume() }
            try result.revise(part.id, .limitation(nil))
        }
    }

    @Test func sagittalMeasurementsAndAbstentions() throws {
        for angle in [0.0, .pi/7] {
            for loss in [0, 1, 2] {
                let bodies = try layer([8:"Intervertebral disc",11:"Vertebral body"], angle: angle) { x,y,z in
                    guard (6...45).contains(x), (10...31).contains(y) else { return 0 }
                    if z == 20 { return 8 }
                    let shortened = loss == 1 && y < 18 || loss == 2 && (18...24).contains(y)
                    return (7...(shortened ? 14 : 18)).contains(z) ? 11 : 0
                }
                let names = try layer([68:"T12 vertebra"], angle: angle) { _,_,_ in 68 }
                var report = try AnatomyMaskReview(source: bodies, label: bodies.labels[1], context: names)
                #expect(report.pieces.count == 1)
                let item = report.pieces[0]
                #expect(item.level == "T12")
                let shape = try #require(item.vertebra)
                #expect(abs(shape.heights.x - (loss == 1 ? 16 : 24)) <= 0.5)
                #expect(abs(shape.heights.y - (loss == 2 ? 16 : 24)) <= 0.5)
                #expect(abs(shape.heights.z - 24) <= 0.5)
                #expect(shape.lines.count == 3)
                #expect(shape.spread.max() <= 0.5)
                try report.revise(item.id, .accept(true))
                let before = report
                try report.revise(item.id, .level("L1"))
                #expect(report.pieces[0].level == "L1")
                #expect(!report.pieces[0].accepted)
                #expect(before.pieces[0].level == "T12" && before.pieces[0].accepted)
                let edge = item.component.indices[0]
                try report.revise(item.id, .paint(indices: [edge], adding: false))
                #expect(report.pieces[0].level == "L1")
                try report.revise(item.id, .level("?"))
                try report.revise(item.id, .paint(indices: [edge], adding: true))
                #expect(report.pieces[0].level == nil)
                #expect(AnatomyMaskReview.kind(of: bodies.labels[0]) == nil)
            }
        }
        let uncertain = try layer([12:"vertebrae_T11",13:"T12 vertebra"]) { x,_,_ in x < 26 ? 12 : 13 }
        for cut in [true, false] {
            let layer = try layer([19:"vertebrae_body"]) { x,y,z in
                guard (6...45).contains(x), (10...31).contains(y), z <= 15 else { return 0 }
                if cut { return 19 }
                return z >= 5 && !(z == 10 && (18...24).contains(y)) ? 19 : 0
            }
            let study = try AnatomyMaskReview(source: layer, label: layer.labels[0], context: uncertain)
            #expect(study.pieces[0].level == nil)
            #expect(study.pieces[0].touchesBoundary == cut)
            #expect(study.pieces[0].vertebra == nil)
        }
    }
}
