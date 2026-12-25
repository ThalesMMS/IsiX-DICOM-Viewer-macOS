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

extension VertebralCompressionTests {
    @Test func compressionDraftRequiresAnExplicitReview() throws {
        var exam = try exam(.middle)
        let id = exam.pieces[1].id
        #expect(throws: AnatomyMaskReview.Failure.self) { try exam.revise(id, .reviewCompression(.retain)) }
        try exam.assessCompression { _ in 160 }
        #expect(exam.nextCandidate(after: -1) == 1)
        #expect(exam.retainedCandidates.isEmpty)
        try exam.revise(id, .accept(true))
        #expect(exam.retainedCandidates.isEmpty)
        let unreviewed = try exam.output(contrast: .unknown)
        #expect(unreviewed.record.regions[1]?.compression == nil)

        try exam.revise(id, .reviewCompression(.retain))
        let retained = try #require(exam.retainedCandidates.first)
        #expect(retained.level == "T12")
        #expect(retained.heights == SIMD3(24, 12, 24))
        // The draft names the image by the number the viewer writes on it, which
        // in a flipped series counts from the other end, not by its place in the mask.
        let slices = exam.source.volume.slices
        func draft(_ number: (Int) -> (shown: String, instance: String?)) -> [String] {
            exam.draftLines(finding: "Possible compression", sliceTitle: "Slice", instanceTitle: "Instance Number", number: number)
        }
        let heights = [24.0, 12.0, 24.0].map { $0.formatted(.number.precision(.fractionLength(1))) }.joined(separator: " / ")
        let line = "T12 · Possible compression · A/M/P \(heights) mm · Slice "
        #expect(draft { ("\(slices - $0)", "7") } == [line + "\(slices - retained.slice) · Instance Number 7"])
        #expect(draft { ("\($0 + 1)", nil) } == [line + "\(retained.slice + 1)"])
        let saved = try exam.output(contrast: .unknown)
        let label = MaskLabel(value: 1, name: "Vertebral body T12", red: 1, green: 0, blue: 0)
        let text = try #require(saved.record.description(label: 1))
        let record = try #require(AnatomyReviewRecord.restored(descriptions: [1:text], volume: saved.volume, labels: [label]))
        #expect(record.regions[1]?.compression?.decision == .retain)
        #expect(record.regions[1]?.compression?.slice == retained.slice)
        #expect(record.regions[1]?.compression?.heightsMM == retained.heights)
        #expect(record.regions[1]?.compression?.version == VertebralCompression.version)
        let changed = text.replacingOccurrences(of: "retain", with: "dismiss")
        #expect(AnatomyReviewRecord.restored(descriptions: [1:changed], volume: saved.volume, labels: [label]) == nil)
        let former = exam
        try exam.revise(id, .reviewCompression(.dismiss))
        #expect(exam.nextCandidate(after: 2) == nil && exam.retainedCandidates.isEmpty)
        #expect(former.retainedCandidates.count == 1)
        try exam.revise(id, .reviewCompression(.retain))
        try exam.assessCompression { _ in nil }
        #expect(exam.retainedCandidates.isEmpty && exam.pieces[1].decision == nil)
    }

    @Test func compressionLevelCorrectionsAndBrushStayLocal() throws {
        var review = try exam(.anterior)
        let source = review.source.volume.storage.data
        let map = try #require(review.context)
        var levels = try SpineLevels(layer: map)
        let i = try #require(levels.landmarks.firstIndex { $0.original == "T12" })
        let id = review.pieces[1].id
        try review.assessCompression { _ in 160 }
        try review.revise(id, .reviewCompression(.retain))
        let snapshot = review
        levels.revise(i, as: nil, hidden: false)
        try review.applyLevels(levels)
        try review.assessCompression { _ in 160 }
        #expect(review.pieces[1].compression == .numbering)
        #expect(review.retainedCandidates.isEmpty)
        #expect(review.pieces.map(\.level) == ["L1", nil, "T11"])
        levels.revise(i, as: "T12", hidden: false)
        try review.applyLevels(levels)
        try review.assessCompression { _ in 160 }
        #expect(review.pieces[1].compression == .candidate)
        #expect(review.retainedCandidates.isEmpty)
        let other = try #require(exam(.normal).context)
        #expect(throws: AnatomyMaskReview.Failure.self) { try review.applyLevels(SpineLevels(layer: other)) }

        review = snapshot
        let point = review.pieces[1].component.indices[0]
        try review.revise(id, .paint(indices: [point], adding: false))
        try review.assessCompression { _ in 160 }
        #expect(review.retainedCandidates.isEmpty)
        #expect(review.pieces[1].volumeMM3 < snapshot.pieces[1].volumeMM3)
        for index in [0,2] {
            #expect(review.pieces[index].component == snapshot.pieces[index].component)
            #expect(review.pieces[index].id == snapshot.pieces[index].id)
        }
        #expect(review.source.volume.storage.data == source)
        #expect(snapshot.retainedCandidates.count == 1)
    }

    @Test func compressionInterruptedScanPublishesNothing() async throws {
        let initial = try exam(.middle)
        let task = Task.detached {
            var review = initial
            do {
                try review.assessCompression { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return 160
                }
                return false
            } catch is CancellationError {
                return review.pieces.allSatisfy { $0.compression == nil }
            }
        }
        let unchanged = try await task.value
        #expect(unchanged)
    }
}
