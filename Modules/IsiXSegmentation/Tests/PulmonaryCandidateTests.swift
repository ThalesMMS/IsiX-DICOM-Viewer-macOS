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
import IsiXROI
import Testing
@testable import IsiXSegmentation

@Suite struct PulmonaryCandidateTests {
    private let key = MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "2", frameOfReferenceUID: "3", phase: 1)
    private let orientation: [Double] = [1,0,0,0,1,0]
    private var frames: [MaskSourceSlice] {
        (0..<4).map { i in
            MaskSourceSlice(sopInstanceUID: "4", frameNumber: 4-i, origin: SIMD3(0,0,Double(i)*2), orientation: orientation)
        }
    }
    private func layer(_ offsets: [Int], name: String = "lung_nodules", wide: Bool = false) throws -> MaskLayer {
        var data = [UInt8](repeating: 1, count: 100)
        for i in offsets { data[i] = 2 }
        let storage: MaskLabelVolume.Storage = wide ? .uint16(data.map(UInt16.init).withUnsafeBytes { Data($0) }) : .uint8(Data(data))
        let volume = try MaskLabelVolume(columns: 5, rows: 5, slices: 4, storage: storage)
        let placement = MaskPlacement(orientation: orientation, origins: frames.map(\.origin), columnSpacing: 0.5, rowSpacing: 1)
        return try MaskLayer(name: "SEG", key: key, volume: volume,
                             labels: [MaskLabel(value: 2, name: name, red: 1, green: 1, blue: 0)], placement: placement)
    }

    @Test(arguments: [false, true]) func reversedMultiframeAndPeripheralVoxel(wide: Bool) throws {
        let layer = try layer([0,37,38,62,63,87], wide: wide)
        let candidates = try PulmonaryCandidates.extract(layer: layer, frames: frames.reversed())
        #expect(candidates.count == 2)
        let c = candidates[1]
        #expect(c.slice == 1 && c.column == 2 && c.row == 2)
        #expect(c.volumeMM3 == 5 && candidates[0].volumeMM3 == 1)
        #expect(c.centerMM == SIMD3(1.2,2,3.6))
        #expect(c.touchesBoundary && candidates[0].touchesBoundary)
        #expect(c.source.frameNumber == 3 && c.resolve(in: key, frames: frames.reversed()) == 2)
        #expect(c.resolve(in: key.at(phase: 0), frames: frames) == nil)
        #expect(c.resolve(in: key, frames: frames + [frames[1]]) == nil)
        #expect(c.resolve(in: key, frames: Array(frames.dropFirst(2))) == nil)
        #expect(try PulmonaryCandidates.extract(layer: layer, frames: frames).map(\.id) == candidates.map(\.id))
    }

    @Test func faceContactDoesNotWrapAcrossEdges() throws {
        let x = try layer([4,5,6,12,37,74,75])
        let components = try MaskComponents.connected(in: x.volume, label: 2)
        #expect(components.map(\.indices) == [[4],[5,6],[12,37],[74],[75]])
        #expect(throws: MaskComponents.Failure.self) { try MaskComponents.connected(in: x.volume, label: 2, maximumVoxels: 4) }
        #expect(throws: MaskComponents.Failure.self) { try MaskComponents.connected(in: x.volume, label: 2, maximumComponents: 3) }
    }

    @Test func acceptedSectionsStayBoundToDecisionsAndFrames() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try layer([0, 31, 32, 36, 37, 56, 57, 61, 62])
        var session = try PulmonaryReviewSession(layer: input, frames: frames)
        var file = try PulmonaryReviewFile(folder: folder, session: &session)
        #expect(try session.acceptedSections(frames: frames).isEmpty)
        for candidate in session.candidates { try session.decide(.keep, on: candidate.id) }
        try file.save(session)
        let sections = try session.acceptedSections(frames: frames)
        #expect(sections.count == 1)
        let row = try #require(sections.first)
        #expect(row.slice == 1 && row.seed == 31 && row.volumeMM3 == 8)
        #expect(row.x == 1 && row.y == 1 && row.width == 2 && row.height == 2)
        #expect(try session.acceptedSections(frames: frames.reversed()).isEmpty)
        #expect(file.isCurrent)
        let old = file
        try session.decide(.omit, on: session.candidates[1].id)
        try file.save(session)
        #expect(!old.isCurrent && file.isCurrent)
        #expect(try session.acceptedSections(frames: frames).isEmpty)
        var hollow = try PulmonaryReviewSession(layer: layer([31,32,33,36,38,41,42,43]), frames: frames)
        try hollow.decide(.keep, on: hollow.candidates[0].id)
        #expect(try hollow.acceptedSections(frames: frames).isEmpty)
    }

    @Test func missingReferencesAndWrongTaskAreNotEmptyDetections() throws {
        let empty = try layer([])
        #expect(try PulmonaryCandidates.extract(layer: empty, frames: frames).isEmpty)
        #expect(throws: PulmonaryCandidates.Failure.self) {
            try PulmonaryCandidates.extract(layer: layer([37], name: "lung"), frames: frames)
        }
        let anonymous = frames.map { MaskSourceSlice(sopInstanceUID: "4", frameNumber: nil, origin: $0.origin, orientation: orientation) }
        #expect(throws: PulmonaryCandidates.Failure.self) { try PulmonaryCandidates.extract(layer: empty, frames: anonymous) }
    }

    private func template(_ session: PulmonaryReviewSession, source: String = "lab", high: Double = 100,
                          duplicate: Bool = false) throws -> Data {
        var root = try #require(try JSONSerialization.jsonObject(with: session.exportedIDs()) as? [String: Any])
        var records = try #require(root["records"] as? [[String: Any]])
        records[0]["score"] = ["value": 72, "minimum": 10, "maximum": high, "source": source,
                               "method": "external measurement", "version": "1.6"] as [String: Any]
        root["records"] = duplicate ? [records[0], records[0]] : [records[0]]
        return try JSONSerialization.data(withJSONObject: root)
    }

    @Test func splitUndoAndScoreProvenance() throws {
        let input = try layer([4,30,31,32,33,34,35,39,55,59])
        var review = try PulmonaryReviewSession(layer: input, frames: frames)
        let parent = review.candidates[1]
        try review.decide(.keep, on: parent.id)
        let original = try review.archive()
        #expect(throws: PulmonaryReviewSession.Failure.self) { try review.split(parent.id, first: 30, second: 30) }
        #expect(throws: PulmonaryReviewSession.Failure.self) { try review.split(parent.id, first: 30, second: 4) }
        try review.split(parent.id, first: 34, second: 30)
        #expect(review.candidates.count == 3)
        let parts = review.candidates.dropFirst()
        #expect(parts.map(\.component.indices) == [[30,31,32,35,55], [33,34,39,59]])
        #expect(Set(parts.flatMap(\.component.indices)) == Set(parent.component.indices))
        #expect(parts.reduce(0.0) { $0 + $1.volumeMM3 } == parent.volumeMM3)
        #expect(parts.allSatisfy { review.decision(for: $0.id) == nil && $0.id != parent.id })
        #expect(throws: PulmonaryReviewSession.Failure.self) { try review.decide(.omit, on: parent.id) }
        let ids = review.candidates.map(\.id)
        try review.undo()
        #expect(review.candidates[1].id == parent.id)
        #expect(review.decision(for: parent.id) == .keep)
        try review.undo()
        #expect(!review.canUndo)
        try review.restore(original)
        try review.split(parent.id, first: 30, second: 34)
        #expect(ids == review.candidates.map(\.id))
        #expect(try PulmonaryCandidates.extract(layer: input, frames: frames).count == 2)
    }

    @Test func externalScoresNeverTransferAcrossMasksOrSplits() throws {
        let mask = try layer([30,31,32,33,34,88])
        var review = try PulmonaryReviewSession(layer: mask, frames: frames)
        let parent = review.candidates[0].id
        let good = try template(review)
        for invalid in try [template(review, source: " "), template(review, high: 71),
                            template(review, duplicate: true), review.exportedIDs()] {
            #expect(throws: PulmonaryReviewSession.Failure.self) { try review.importScores(invalid) }
            #expect(!review.canUndo)
        }
        try review.importScores(good)
        let score = try #require(review.score(for: parent))
        #expect(score.value == 72 && score.minimum == 10 && score.maximum == 100)
        #expect(score.source == "lab" && score.method == "external measurement" && score.version == "1.6")
        #expect(review.score(for: review.candidates[1].id) == nil)
        try review.split(parent, first: 30, second: 34)
        #expect(review.candidates.allSatisfy { review.score(for: $0.id) == nil })
        #expect(throws: PulmonaryReviewSession.Failure.self) { try review.importScores(good) }
        try review.undo()
        #expect(review.score(for: parent) == score)
        try review.undo()
        #expect(review.score(for: parent) == nil)
        var rerun = try PulmonaryReviewSession(layer: layer([30,31,32,33,34,88]), frames: frames)
        #expect(throws: PulmonaryReviewSession.Failure.self) { try rerun.importScores(good) }
    }

    @Test func reloadAfterClosingAndRejectInvalidRevisions() throws {
        func saved(_ voxels: [Int] = [30,31,32,33,34,88], uid: String = "9.1",
                   version: String = "1", tracking: String = "9.5") throws -> MaskLayer {
            var input = try layer(voxels)
            input.markRead(from: uid, complete: true, tracking: [2: tracking],
                           algorithms: [2: .init(name: "segment", version: version)])
            return input
        }
        var first = try PulmonaryReviewSession(layer: saved(), frames: frames)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var file = try PulmonaryReviewFile(folder: folder, session: &first)
        var stale = try PulmonaryReviewFile(folder: folder, session: &first)
        try first.split(first.candidates[0].id, first: 30, second: 34)
        try first.importScores(template(first))
        try first.decide(.omit, on: first.candidates[1].id)
        try file.save(first)
        #expect(throws: PulmonaryReviewSession.Failure.self) { try stale.save(first) }
        let history = try first.archive()
        var restored = try PulmonaryReviewSession(layer: saved(), frames: frames.reversed())
        #expect(first.source == restored.source)
        #expect(first.candidates[0].id.layer != restored.candidates[0].id.layer)
        var other = try PulmonaryReviewFile(folder: folder, session: &restored)
        #expect(restored.candidates.count == 3)
        #expect(restored.decision(for: restored.candidates[1].id) == .omit)
        #expect(restored.score(for: restored.candidates[0].id)?.value == 72)
        try restored.undo()
        try other.save(restored)
        var changedFrames = frames
        changedFrames[0] = MaskSourceSlice(sopInstanceUID: "4", frameNumber: 9,
                                           origin: frames[0].origin, orientation: orientation)
        var edited = try saved()
        try edited.replace(slices: 0..<1, with: .uint8(Data(repeating: 1, count: 25)))
        for input in try [saved([31,32,33,34,88]), saved(uid: "9.2"), saved(version: "2"),
                          saved(tracking: "9.6"), edited] {
            var changed = try PulmonaryReviewSession(layer: input, frames: frames)
            #expect(throws: PulmonaryReviewSession.Failure.self) { try changed.restore(history) }
        }
        var moved = try PulmonaryReviewSession(layer: saved(), frames: changedFrames)
        #expect(throws: PulmonaryReviewSession.Failure.self) { try moved.restore(history) }
        let bad = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: []).first)
        try Data("bad".utf8).write(to: bad)
        #expect(throws: PulmonaryReviewSession.Failure.self) {
            try PulmonaryReviewFile(folder: folder, session: &restored)
        }
        #expect(throws: PulmonaryReviewSession.Failure.self) { try other.save(restored) }
        #expect(try Data(contentsOf: bad) == Data("bad".utf8))
    }

    /// The segmentation of `layer`, read again from its file: another layer,
    /// with the voxels, the names and the title the file gives.
    private func reopened(_ layer: MaskLayer, title: String, tracking: [Int: String]) throws -> MaskLayer {
        var stored = Data()
        for slice in 0..<4 { stored += MaskSegmentPlan.readBack(slice: slice, of: layer.volume, labels: layer.labels) }
        var read = try MaskLayer(name: title, key: key, volume: MaskLabelVolume(columns: 5, rows: 5, slices: 4, storage: .uint8(stored)),
                                 labels: layer.labels, placement: layer.placement)
        read.markRead(from: "9.1", complete: true, instance: "9.1.1", tracking: tracking)
        return read
    }

    @Test(arguments: ["Lung nodules · MLX 913 · crop 297 · 0.2.0 · research", "Nodules of the first visit"], [false, true])
    func aReviewGoesOnInTheSegmentationItsLayerWasSavedAs(title: String, wide: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Its other voxels hold 1, which no label has: the file gives them back empty.
        var mask = try layer([30,31,32,33,34,88], wide: wide)
        mask.name = "Lung nodules · MLX 913 · crop 297 · 0.2.0 · research"
        var review = try PulmonaryReviewSession(layer: mask, frames: frames)
        var file = try PulmonaryReviewFile(folder: folder, session: &review)
        try review.split(review.candidates[0].id, first: 30, second: 34)
        try review.importScores(template(review))
        try review.decide(.keep, on: review.candidates[0].id)
        try review.decide(.omit, on: review.candidates[1].id)
        try file.save(review)

        let snapshot = mask, tracking = [2: "9.5"]
        mask.markSaved(as: "9.1", labelMap: true, snapshot: snapshot, title: title, tracking: tracking)
        // The segmentation is another source, of which nothing is reviewed yet.
        #expect(try PulmonaryReviewSession.restored(layer: mask, frames: frames, folder: folder).accepted.isEmpty)

        let early = try PulmonaryReviewTransfer(from: snapshot, to: mask, frames: frames, folder: folder)
        #expect(early.isCurrent)
        try review.decide(.keep, on: review.candidates[2].id)
        try file.save(review)
        #expect(!early.isCurrent)
        let transfer = try PulmonaryReviewTransfer(from: snapshot, to: mask, frames: frames, folder: folder)
        #expect(transfer.isCurrent)

        // Not for a layer edited while the file was written, nor for one that is gone.
        var edited = snapshot
        try edited.replace(slices: 0..<1, with: wide ? .uint16(Data(count: 50)) : .uint8(Data(count: 25)))
        edited.markSaved(as: "9.1", labelMap: true, snapshot: snapshot, title: title, tracking: tracking)
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(try !transfer.finish(on: edited) && !transfer.finish(on: snapshot) && !transfer.finish(on: nil))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == before)

        // A link confirmed with a nodule of the layer before it was saved, and with one split since.
        let former = try PulmonaryReviewSession(layer: snapshot, frames: frames)
        var journal = LesionFollowUp.History()
        journal.confirm(previous: [review.followUpKey(for: review.candidates[0])], current: ["later"], registration: "R")
        journal.confirm(previous: [former.followUpKey(for: former.candidates[0])], current: ["another"], registration: "R")
        #expect(journal.links.count == 2)

        #expect(try transfer.finish(on: mask))
        journal.move(transfer.followUpKeys)
        for saved in try [mask, reopened(mask, title: title, tracking: tracking)] {
            var restored = try PulmonaryReviewSession.restored(layer: saved, frames: frames, folder: folder)
            #expect(restored.candidates.map(\.component.indices) == review.candidates.map(\.component.indices))
            #expect(restored.candidates.map { restored.decision(for: $0.id) } == [.keep, .omit, .keep])
            #expect(restored.score(for: restored.candidates[0].id)?.value == 72)
            #expect(journal.links.map(\.previous)[0] == [restored.followUpKey(for: restored.accepted[0])])
            while restored.canUndo { try restored.undo() }
            #expect(journal.links.map(\.previous)[1] == [restored.followUpKey(for: restored.candidates[0])])
        }
        // The layer as it was keeps its own.
        #expect(try PulmonaryReviewSession.restored(layer: snapshot, frames: frames, folder: folder).accepted.count == 2)
    }

    /// The segmentation as a viewer lays it on its stack, or on the stack
    /// turned end for end: the same voxels at the same places.
    private func segmentation(_ voxels: [Int], turned: Bool) throws -> MaskLayer {
        var mask = try layer(voxels)
        if turned {
            var data = Data()
            for slice in (0..<4).reversed() { data += mask.volume.plane(slice) }
            mask = try MaskLayer(name: mask.name, key: key,
                                 volume: MaskLabelVolume(columns: 5, rows: 5, slices: 4, storage: .uint8(data)), labels: mask.labels,
                                 placement: MaskPlacement(orientation: orientation, origins: frames.map(\.origin).reversed(),
                                                          columnSpacing: 0.5, rowSpacing: 1))
        }
        mask.markRead(from: "9.1", complete: true, instance: "9.1.1", tracking: [2: "9.5"],
                      algorithms: [2: .init(name: "segment", version: "1")])
        return mask
    }

    @Test(arguments: [false, true]) func aReviewIsFoundWithTheSlicesFromTheOtherEnd(turned: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A row of three slices, whose middle goes to the part of the lower
        // seed when it is split, a block of two slices and a lone voxel.
        let voxels = [4,29,54, 31,32,36,37,56,57,61,62, 95]
        let made = try segmentation(voxels, turned: turned), again = try segmentation(voxels, turned: !turned)
        let stack = turned ? frames.reversed() : frames, other: [MaskSourceSlice] = stack.reversed()
        func mirrored(_ i: Int) -> Int { (3 - i / 25) * 25 + i % 25 }
        func files() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: folder.path).count }

        var review = try PulmonaryReviewSession(layer: made, frames: stack)
        var file = try PulmonaryReviewFile(folder: folder, session: &review)
        var early = try PulmonaryReviewSession(layer: again, frames: other)
        var earlyFile = try PulmonaryReviewFile(folder: folder, session: &early)
        #expect(earlyFile.isCurrent && !early.canUndo)
        let row = try #require(review.candidates.first { $0.component.indices.count == 3 })
        try review.split(row.id, first: row.component.indices[0], second: row.component.indices[2])
        try review.importScores(template(review))
        for candidate in review.candidates {
            try review.decide(candidate.component.indices.count == 2 ? .omit : .keep, on: candidate.id)
        }
        try file.save(review)
        // A window opened on the other end before there was a review does not start a second one.
        try early.decide(.omit, on: early.candidates[0].id)
        #expect(!earlyFile.isCurrent)
        #expect(throws: PulmonaryReviewSession.Failure.self) { try earlyFile.save(early) }

        var found = try PulmonaryReviewSession(layer: again, frames: other)
        var foundFile = try PulmonaryReviewFile(folder: folder, session: &found)
        #expect(found.candidates.count == 4 && review.candidates.count == 4)
        for (a, b) in zip(review.candidates, found.candidates) {
            #expect(b.component.indices == a.component.indices.map(mirrored).sorted())
            #expect(b.slice == 3 - a.slice && b.component.representativeIndex == mirrored(a.component.representativeIndex))
            #expect(b.source == a.source && b.resolve(in: key, frames: other) == b.slice)
            #expect(b.column == a.column && b.row == a.row && b.volumeMM3 == a.volumeMM3)
            #expect(((b.centerMM - a.centerMM) * (b.centerMM - a.centerMM)).sum() < 1e-12)
            #expect(found.decision(for: b.id) == review.decision(for: a.id) && found.decision(for: b.id) != nil)
            #expect(found.score(for: b.id) == review.score(for: a.id))
            #expect(found.followUpKey(for: b) == review.followUpKey(for: a))
        }
        let section = try #require(try review.acceptedSections(frames: stack).first)
        let sections = try found.acceptedSections(frames: other)
        #expect(sections.map(\.slice) == [3 - section.slice] && sections[0].x == section.x && sections[0].y == section.y)
        #expect(try found.acceptedSections(frames: stack).isEmpty)

        // It goes on in the same file, with the voxels clicked where the layer has them.
        let block = try #require(found.candidates.first { $0.component.indices.count == 8 })
        let ends = [block.component.indices[0], block.component.indices[7]]
        try found.split(block.id, first: ends[0], second: ends[1])
        let halves = ends.map { end in found.candidates.first { $0.component.indices.contains(end) } }
        #expect(halves.allSatisfy { $0?.component.indices.count == 4 })
        try found.decide(.keep, on: #require(halves[0]).id)
        try foundFile.save(found)
        #expect(try files() == 1 && !file.isCurrent && foundFile.isCurrent)
        let back = try PulmonaryReviewSession.restored(layer: made, frames: stack, folder: folder)
        #expect(back.accepted.map { $0.component.indices.map(mirrored).sorted() } == found.accepted.map(\.component.indices))

        // And in the segmentation the layer is saved as.
        var saved = again
        saved.markSaved(as: "9.2", labelMap: true, snapshot: again, tracking: [2: "9.5"])
        let transfer = try PulmonaryReviewTransfer(from: again, to: saved, frames: other, folder: folder)
        #expect(try transfer.finish(on: saved))
        let moved = try PulmonaryReviewSession.restored(layer: saved, frames: other, folder: folder)
        #expect(moved.accepted.map(\.component.indices) == found.accepted.map(\.component.indices))
        #expect(moved.accepted.map(moved.followUpKey) == found.accepted.map { transfer.followUpKeys[found.followUpKey(for: $0)] })
    }

    @Test func aLayerWithoutAReviewIsSavedWithoutOne() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mask = try layer([30])
        var saved = mask
        saved.markSaved(as: "9.1", labelMap: true, snapshot: mask)
        #expect(try PulmonaryReviewTransfer(from: mask, to: saved, frames: frames, folder: folder).finish(on: saved))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func exportBindsFrameVersionAndReviewAndKeepsFormerTemplates() throws {
        var mask = try layer([30,31,32,33,34,88])
        mask.markRead(from: "2.999.128", complete: true, tracking: [2: "2.999.129"],
                      algorithms: [2: .init(name: "segment", version: "1.1")])
        var session = try PulmonaryReviewSession(layer: mask, frames: frames)
        try session.split(session.candidates[0].id, first: 30, second: 34)
        try session.decide(.keep, on: session.candidates[0].id)
        try session.decide(.omit, on: session.candidates[1].id)
        try session.importScores(template(session))
        let json = try session.exportedIDs()
        #expect(!String(decoding: json, as: UTF8.self).contains("2.999."))
        var root = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        let rows = try #require(root["records"] as? [[String: Any]])
        var record = rows[0]
        var details = try #require(record["review"] as? [String: Any])
        #expect(details["decision"] as? String == "keep" && details["method"] as? String == "face6-split")
        #expect(details["algorithmVersion"] as? String == "1.1" && details["algorithm"] as? String == "segment")
        #expect(details["phaseIndex"] as? Int == 1 && details["sliceIndex"] as? Int == 1)
        #expect(details["frameNumber"] as? Int == 3 && (details["sopDigest"] as? String)?.count == 64)
        #expect(details["volumeMM3"] as? Double == 3 && details["extentLPSMM"] as? [Double] == [1.5,1,2])
        #expect((record["score"] as? [String: Any])?["value"] as? Double == 72)
        details["frameNumber"] = 2
        record["review"] = details
        root["records"] = [record]
        let invalid = try JSONSerialization.data(withJSONObject: root)
        #expect(throws: PulmonaryReviewSession.Failure.self) { try session.importScores(invalid) }
        record["review"] = nil
        root["records"] = [record]
        try session.undo()
        try session.importScores(JSONSerialization.data(withJSONObject: root))
        #expect(session.score(for: session.candidates[0].id)?.value == 72)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var file = try PulmonaryReviewFile(folder: folder, session: &session)
        try file.save(session)
        let restored = try PulmonaryReviewSession.restored(layer: mask, frames: frames, folder: folder)
        #expect(restored.accepted.map(\.id) == [session.candidates[0].id])
        #expect(restored.accepted[0].volumeMM3 == 3)
        #expect(restored.accepted[0].extentMM == SIMD3(1.5,1,2))
    }

    @Test func declaredMetadataIsNotInferredFromUnstructuredTitles() throws {
        var mask = try layer([3,30])
        mask.name = "Not a source declaration 913"
        #expect(PulmonaryCandidates.declaredAlgorithm(mask) == nil)
        mask.name = "Lung nodules · MLX 913 · crop 297 · 0.2.0 · research"
        #expect(PulmonaryCandidates.declaredAlgorithm(mask)?.version == "0.2.0")
        let first = try PulmonaryReviewSession(layer: mask, frames: frames)
        mask.name = "Lung nodules · MLX 913 · crop 298 · 0.2.0 · research"
        let next = try PulmonaryReviewSession(layer: mask, frames: frames)
        #expect(next.source != first.source)
        mask.markRead(from: "9.2", complete: true, algorithms: [2: .init(name: "declared", version: "4")])
        #expect(PulmonaryCandidates.declaredAlgorithm(mask)?.name == "declared")
        let changed = try MaskLayer(name: "SEG", key: key, volume: mask.volume,
                                    labels: [.init(value: 1, name: "lung_nodules", red: 1, green: 0, blue: 0)])
        #expect(PulmonaryCandidates.containsNoduleLabel(changed))
        #expect(!PulmonaryCandidates.accepts(changed))
    }
}
