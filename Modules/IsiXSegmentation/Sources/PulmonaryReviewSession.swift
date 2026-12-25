//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation
import IsiXROI

/// A reversible sequence of manual operations on an immutable segmentation.
/// The original voxel array never becomes part of the review file.
///
/// A file counts the voxels from the first slice of the layer it was made on,
/// and a 3D window may have turned the stack that layer was laid on. Opened
/// again on the other end, the same segmentation has its slices the other way:
/// the review then goes on in the order it was made in (`isTurned`), with the
/// seeds, the parts of each split and the identities it had, and only what it
/// gives and takes is in the order of the layer.
public struct PulmonaryReviewSession: Sendable {
    public enum Failure: Error { case stale, invalidScore, invalidSplit, invalidArchive, capacity }
    public enum Decision: String, Codable, Sendable { case keep, omit }

    public struct Score: Codable, Equatable, Sendable {
        public let value: Double
        public let minimum: Double
        public let maximum: Double
        public let source: String
        public let version: String
        public let method: String

        fileprivate var valid: Bool {
            guard value.isFinite, minimum.isFinite, maximum.isFinite, minimum < maximum,
                  (minimum...maximum).contains(value) else { return false }
            return [source, version, method].allSatisfy {
                (1...128).contains($0.utf8.count) && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                $0.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            }
        }
    }

    private struct Record: Codable, Sendable {
        let number: Int
        let component: String
        let score: Score?
        var review: Description?
    }

    /// The source token binds the geometry and mask. Frame tokens are scoped
    /// to that source so an exchange never needs to disclose a DICOM UID.
    private struct Description: Codable, Sendable, Equatable {
        let decision: String
        let origin: String
        let method: String
        let methodVersion: Int
        let algorithm: String?
        let algorithmVersion: String?
        let algorithmSource: String?
        let sopDigest: String
        let frameNumber: Int?
        let phaseIndex: Int
        let sliceIndex: Int
        let columnIndex: Int
        let rowIndex: Int
        let centerLPSMM: SIMD3<Double>
        let extentLPSMM: SIMD3<Double>
        let volumeMM3: Double
        let touchesBoundary: Bool
    }

    private struct ScoreFile: Codable, Sendable {
        let version: Int
        let source: String
        let records: [Record]
    }

    private enum Operation: Codable, Sendable {
        case decision(seed: Int, value: Decision)
        case split(seed: Int, first: Int, second: Int)
        case scores([Record])
    }

    private struct Archive: Codable {
        let version: Int
        let source: String
        let operations: [Operation]
    }

    public static let maximumBytes = 4 * 1024 * 1024
    private static let version = 1
    /// The layer in the order the review counts its slices.
    private let context: PulmonaryCandidates.Context
    /// Whether that is the opposite of the order of the layer given.
    private let isTurned: Bool
    private let initial: [PulmonaryCandidate]
    private var operations = [Operation]()
    private var totalSplitVoxels = 0
    public let source: String
    /// In the order of the review.
    private var parts: [PulmonaryCandidate]
    /// Where the layer given has them.
    public var candidates: [PulmonaryCandidate] { isTurned ? parts.map(placedInLayer) : parts }
    private var decisions = [Int: Decision]()
    private var scores = [Int: Score]()
    /// Every component the decisions were on or an undo may bring back, by its digest.
    fileprivate private(set) var components: Set<String>
    public var canUndo: Bool { !operations.isEmpty }
    public var accepted: [PulmonaryCandidate] { candidates.filter { decisions[$0.id.seed] == .keep } }

    /// The planar footprint of one accepted component. Never collapse the
    /// class, a pair of split candidates, or a hollow section into one box.
    public struct Section: Sendable {
        public let seed, slice, x, y, width, height: Int
        public let volumeMM3: Double
    }

    public func acceptedSections(frames given: [MaskSourceSlice]) throws -> [Section] {
        let layer = context.layer, frames = isTurned ? given.reversed() : given
        guard context.ordered == frames, layer.isVisible, layer.opacity > 0, layer.viewerOpacity > 0,
              layer.palette.colour(of: 2).last != 0 else { return [] }
        let cols = layer.volume.columns, plane = cols * layer.volume.rows
        return try parts.filter({ decisions[$0.id.seed] == .keep }).compactMap { candidate in
            try Task.checkCancellation()
            guard !candidate.touchesBoundary, candidate.volumeMM3.isFinite, candidate.volumeMM3 > 0,
                  candidate.key == layer.key, candidate.id.layer == layer.id,
                  candidate.id.revision == layer.voxelRevision,
                  frames.indices.contains(candidate.slice), frames[candidate.slice] == candidate.source else { return nil }
            let start = candidate.slice * plane
            var left = cols, right = 0, top = layer.volume.rows, bottom = 0
            var area = 0
            for i in candidate.component.indices where i >= start && i < start + plane {
                let x = i % cols, y = (i - start) / cols
                left = min(x, left)
                right = max(x, right)
                top = min(y, top)
                bottom = max(y, bottom)
                area += 1
            }
            let w = right - left + 1, h = bottom - top + 1
            guard w >= 2, h >= 2, area * 2 >= w * h,
                  candidate.component.indices.contains(start + (top + h / 2) * cols + left + w / 2)
            else { return nil }
            return Section(seed: candidate.id.seed, slice: isTurned ? frames.count - 1 - candidate.slice : candidate.slice, x: left, y: top,
                           width: w, height: h, volumeMM3: candidate.volumeMM3)
        }
    }
    public static var localFolder: URL {
        URL.applicationSupportDirectory.appendingPathComponent("IsiX/PulmonaryReviews", isDirectory: true)
    }

    /// Follow-up gets individual, explicitly accepted components. Recreate
    /// the same immutable source on its worker before replaying any decisions.
    public static func restored(layer: MaskLayer, frames: [MaskSourceSlice],
                                folder: URL = localFolder) throws -> Self {
        var session = try Self(layer: layer, frames: frames)
        _ = try PulmonaryReviewFile(folder: folder, session: &session)
        return session
    }

    public init(layer: MaskLayer, frames: [MaskSourceSlice]) throws {
        try self.init(PulmonaryCandidates.Context(layer: layer, frames: frames), isTurned: false)
    }

    private init(_ context: PulmonaryCandidates.Context, isTurned: Bool) throws {
        self.context = context
        self.isTurned = isTurned
        source = Self.signature(context)
        initial = try context.extract()
        parts = initial
        components = Set(initial.map(\.id.component))
    }

    /// The source of a review made on the same layer with its slices from the
    /// other end.
    fileprivate var turnedSource: String { Self.signature(context, turned: true) }

    /// Nothing reviewed yet, in the other order of the slices.
    fileprivate func turned() throws -> Self {
        try Self(PulmonaryCandidates.Context(layer: context.layer.turned(), frames: context.ordered), isTurned: !isTurned)
    }

    private func placedInLayer(_ part: PulmonaryCandidate) -> PulmonaryCandidate {
        let grid = context.grid
        return PulmonaryCandidate(id: part.id, key: part.key, source: part.source, column: part.column, row: part.row,
                                  slice: grid.slices - 1 - part.slice, centerMM: part.centerMM, extentMM: part.extentMM,
                                  volumeMM3: part.volumeMM3, touchesBoundary: part.touchesBoundary,
                                  component: part.component.turned(plane: grid.columns * grid.rows, slices: grid.slices))
    }

    /// The source of this review once its layer is `saved`, the same voxels.
    fileprivate func source(as saved: MaskLayer, frames: [MaskSourceSlice]) throws -> String {
        Self.signature(try PulmonaryCandidates.Context(layer: saved, frames: frames), turned: isTurned)
    }

    /// What the lesion follow-up knows the component of a review by.
    fileprivate static func followUpKey(source: String, component: String) -> String {
        lesionFingerprint([source, component])
    }

    public func followUpKey(for candidate: PulmonaryCandidate) -> String {
        Self.followUpKey(source: source, component: candidate.id.component)
    }

    /// A complete SEG is durable across application launches. A layer without
    /// one belongs to its run, even if two runs yielded identical arrays.
    /// A layer saved here has the bytes its file gives back, so that the
    /// review is the same one when the segmentation is opened again. `turned`
    /// is for the same layer with its slices from the other end.
    fileprivate static func signature(_ context: PulmonaryCandidates.Context, turned: Bool = false) -> String {
        let layer = context.layer, key = layer.key, grid = context.grid
        let run = layer.currentSeriesInstanceUID.flatMap { $0.isEmpty ? nil : "SEG/" + $0 }
            ?? "run/\(layer.id.uuidString)/\(layer.voxelRevision)"
        func storedPlane(_ slice: Int) -> Data { MaskSegmentPlan.readBack(slice: slice, of: layer.volume, labels: layer.labels) }
        let bytesPerLabel = layer.isSavedHere ? storedPlane(0).count / (grid.columns * grid.rows) : layer.volume.bytesPerLabel
        var hash = SHA256()
        func append(_ string: String) {
            hash.update(data: Data("\(string.utf8.count):\(string)".utf8))
        }
        for part in ["lung_nodules/2/faces/v\(version)", run, key.studyInstanceUID, key.seriesInstanceUID,
                     key.frameOfReferenceUID, String(key.phase), String(grid.columns), String(grid.rows),
                     String(grid.slices), String(grid.columnSpacing), String(grid.rowSpacing),
                     String(bytesPerLabel)] { append(part) }
        append(layer.trackingUIDs[2] ?? "")
        let algorithm = PulmonaryCandidates.declaredAlgorithm(layer)
        append(algorithm?.name ?? "")
        append(algorithm?.version ?? "")
        for frame in turned ? context.ordered.reversed() : context.ordered {
            append(frame.sopInstanceUID ?? "")
            append(String(frame.frameNumber ?? 0))
            for value in [frame.origin.x, frame.origin.y, frame.origin.z] + frame.orientation {
                append(value == 0 ? "0" : String(value))
            }
        }
        for index in 0..<grid.slices {
            let slice = turned ? grid.slices - 1 - index : index
            hash.update(data: layer.isSavedHere ? storedPlane(slice) : layer.volume.plane(slice))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func decision(for id: PulmonaryCandidate.ID) -> Decision? {
        belongs(id) ? decisions[id.seed] : nil
    }

    public func score(for id: PulmonaryCandidate.ID) -> Score? {
        belongs(id) ? scores[id.seed] : nil
    }

    private func belongs(_ id: PulmonaryCandidate.ID) -> Bool {
        parts.contains { $0.id == id }
    }

    public mutating func decide(_ value: Decision, on id: PulmonaryCandidate.ID) throws {
        guard belongs(id) else { throw Failure.stale }
        if decisions[id.seed] != value { try apply(.decision(seed: id.seed, value: value)) }
    }

    public mutating func split(_ id: PulmonaryCandidate.ID, first: Int, second: Int) throws {
        guard belongs(id) else { throw Failure.stale }
        let plane = context.grid.columns * context.grid.rows, last = context.grid.slices - 1
        func counted(_ index: Int) -> Int { isTurned ? (last - index / plane) * plane + index % plane : index }
        try apply(.split(seed: id.seed, first: counted(first), second: counted(second)))
    }

    public mutating func undo() throws {
        guard canUndo else { return }
        try replay(Array(operations.dropLast()))
    }

    private func describe(_ candidate: PulmonaryCandidate, original: Set<String>) -> Description {
        let layer = context.layer
        let sop = source + "/" + (candidate.source.sopInstanceUID ?? "")
        let digest = SHA256.hash(data: Data(sop.utf8)).map { String(format: "%02x", $0) }.joined()
        let algorithm = PulmonaryCandidates.declaredAlgorithm(layer)
        let origin = layer.segmentAlgorithms[2] == nil ? "layer-title" : "seg"
        return Description(decision: decisions[candidate.id.seed]?.rawValue ?? "pending",
                           origin: layer.currentSeriesInstanceUID == nil ? "layer" : "seg",
                           method: original.contains(candidate.id.component) ? "face6" : "face6-split",
                           methodVersion: Self.version, algorithm: algorithm?.name, algorithmVersion: algorithm?.version,
                           algorithmSource: algorithm == nil ? nil : origin,
                           sopDigest: digest, frameNumber: candidate.source.frameNumber,
                           phaseIndex: layer.key.phase, sliceIndex: candidate.slice,
                           columnIndex: candidate.column, rowIndex: candidate.row,
                           centerLPSMM: candidate.centerMM, extentLPSMM: candidate.extentMM,
                           volumeMM3: candidate.volumeMM3, touchesBoundary: candidate.touchesBoundary)
    }

    public func exportedIDs() throws -> Data {
        let original = Set(initial.map(\.id.component))
        let records = parts.map {
            Record(number: $0.id.seed + 1, component: $0.id.component, score: scores[$0.id.seed],
                   review: describe($0, original: original))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(ScoreFile(version: Self.version, source: source, records: records))
    }

    public mutating func importScores(_ data: Data) throws {
        guard data.count <= Self.maximumBytes,
              let file = try? JSONDecoder().decode(ScoreFile.self, from: data),
              file.version == Self.version, file.source == source else { throw Failure.invalidScore }
        let original = Set(initial.map(\.id.component))
        let byNumber = Dictionary(uniqueKeysWithValues: parts.map { ($0.id.seed + 1, $0) })
        // Earlier templates carried only the source and component identifiers.
        // Additional metadata is checked, never trusted as authority to edit.
        let records = try file.records.map { record in
            if let review = record.review {
                guard let candidate = byNumber[record.number],
                      review == describe(candidate, original: original) else { throw Failure.invalidScore }
            }
            return Record(number: record.number, component: record.component, score: record.score)
        }
        try apply(.scores(records))
    }

    public func archive() throws -> Data { try archive(source: source) }

    fileprivate func archive(source: String) throws -> Data {
        let encoded = try JSONEncoder().encode(Archive(version: Self.version, source: source, operations: operations))
        guard encoded.count <= Self.maximumBytes else { throw Failure.capacity }
        return encoded
    }

    public mutating func restore(_ data: Data) throws {
        guard data.count <= Self.maximumBytes,
              let archive = try? JSONDecoder().decode(Archive.self, from: data),
              archive.version == Self.version, archive.source == source else { throw Failure.invalidArchive }
        try replay(archive.operations)
    }

    private mutating func replay(_ history: [Operation]) throws {
        var copy = self
        copy.operations = []
        copy.totalSplitVoxels = 0
        copy.parts = initial
        copy.decisions = [:]
        copy.scores = [:]
        for item in history {
            try Task.checkCancellation()
            try copy.apply(item)
        }
        self = copy
    }

    private mutating func apply(_ item: Operation) throws {
        guard operations.count < 4096 else { throw Failure.capacity }
        switch item {
        case let .decision(seed, value):
            guard parts.contains(where: { $0.id.seed == seed }) else { throw Failure.stale }
            decisions[seed] = value
        case let .split(seed, first, second):
            guard let index = parts.firstIndex(where: { $0.id.seed == seed }) else { throw Failure.stale }
            let original = parts[index].component
            let count = original.indices.count
            guard count <= 250_000, totalSplitVoxels + count <= 2_000_000,
                  parts.count < 10_000 else { throw Failure.capacity }
            let pieces = try Self.divide(original, first: first, second: second, grid: context.grid)
                .map(context.measure).sorted { $0.id.seed < $1.id.seed }
            parts.replaceSubrange(index...index, with: pieces)
            components.formUnion(pieces.map(\.id.component))
            totalSplitVoxels += count
            // A score or decision for the parent is not a score or decision for either child.
            decisions[seed] = nil
            scores[seed] = nil
        case let .scores(records):
            guard !records.isEmpty, records.count <= parts.count else { throw Failure.invalidScore }
            let byNumber = Dictionary(uniqueKeysWithValues: parts.map { ($0.id.seed + 1, $0) })
            var updated = scores
            var seen = Set<Int>()
            for record in records {
                guard let candidate = byNumber[record.number], seen.insert(record.number).inserted,
                      record.component == candidate.id.component,
                      let score = record.score, score.valid else { throw Failure.invalidScore }
                updated[candidate.id.seed] = score
            }
            scores = updated
        }
        operations.append(item)
    }

    /// Simultaneous six-neighbour growth inside the selected component. The
    /// lower seed wins equal path lengths. Both pieces stay face-connected.
    private static func divide(_ original: MaskComponent, first: Int, second: Int,
                               grid: MaskVolumeGrid) throws -> [MaskComponent] {
        var remaining = Set(original.indices)
        guard remaining.remove(first) != nil, remaining.remove(second) != nil else { throw Failure.invalidSplit }
        let w = grid.columns, plane = w * grid.rows
        var queue = [(min(first, second), 0), (max(first, second), 1)]
        var parts = [[Int](), [Int]()]
        var cursor = 0
        while cursor < queue.count {
            if cursor & 4095 == 0 { try Task.checkCancellation() }
            let (i, side) = queue[cursor]
            parts[side].append(i)
            func visit(_ offset: Int) {
                if remaining.remove(offset) != nil { queue.append((offset, side)) }
            }
            if i % w > 0 { visit(i - 1) }
            if i % w + 1 < w { visit(i + 1) }
            if i % plane >= w { visit(i - w) }
            if i % plane < plane - w { visit(i + w) }
            visit(i - plane)
            visit(i + plane)
            cursor += 1
        }
        guard remaining.isEmpty else { throw Failure.invalidSplit }
        return parts.map { MaskComponent(indices: $0.sorted(), columns: w, plane: plane) }
    }
}

/// One local file per immutable origin. Refuse changes from a stale window.
/// Caller chooses an application-private folder. Files carry no original UIDs.
public struct PulmonaryReviewFile: Sendable {
    private static let lock = NSLock()
    private let url: URL
    private var previous: Data?
    /// The file of the same segmentation with its slices from the other end,
    /// for a review that had none when it was opened: one has the review.
    private var other: URL?

    /// A reader may have changed a decision without changing the mask.
    public var isCurrent: Bool {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        do { return try stored() == previous } catch { return false }
    }

    private func stored() throws -> Data? {
        if let data = try Self.read(url) { return data }
        return try other.flatMap(Self.read)
    }

    public init(folder: URL, session: inout PulmonaryReviewSession) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        func file(_ source: String) -> URL { folder.appendingPathComponent(source + ".json") }
        let own = file(session.source)
        if let data = try Self.read(own) {
            url = own
            previous = data
        } else {
            let turned = file(session.turnedSource)
            previous = try Self.read(turned)
            // Goes on in its file, in the order it was made in.
            url = previous == nil ? own : turned
            other = previous == nil ? turned : nil
            if previous != nil { session = try session.turned() }
        }
        if let previous { try session.restore(previous) }
    }

    /// The review of `session`, kept as that of `source`.
    fileprivate static func copy(_ session: Data, as source: String, in folder: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        try session.write(to: folder.appendingPathComponent(source + ".json"), options: .atomic)
    }

    public mutating func save(_ session: PulmonaryReviewSession) throws {
        guard url.lastPathComponent == session.source + ".json" else { throw PulmonaryReviewSession.Failure.stale }
        let encoded = try session.archive()
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard try stored() == previous else { throw PulmonaryReviewSession.Failure.stale }
        try encoded.write(to: url, options: .atomic)
        previous = encoded
        other = nil
    }

    private static func read(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= PulmonaryReviewSession.maximumBytes
        else { throw PulmonaryReviewSession.Failure.invalidArchive }
        return try Data(contentsOf: url)
    }
}

/// The review of a nodule mask on its way to the segmentation the mask was
/// saved as: the same voxels under another identity. It is read while the
/// segmentation is written, and written once that is in place.
public struct PulmonaryReviewTransfer: Sendable {
    private let saved: MaskLayer
    private let source: String
    private let archive: Data?
    private let file: PulmonaryReviewFile
    private let folder: URL
    /// From what the lesion follow-up knows each candidate of the layer by to
    /// the same of the segmentation.
    public let followUpKeys: [String: String]

    /// `saved` is `layer` as the segmentation leaves it (`MaskLayer.markSaved`).
    public init(from layer: MaskLayer, to saved: MaskLayer, frames: [MaskSourceSlice],
                folder: URL = PulmonaryReviewSession.localFolder) throws {
        var review = try PulmonaryReviewSession(layer: layer, frames: frames)
        file = try PulmonaryReviewFile(folder: folder, session: &review)
        let source = try review.source(as: saved, frames: frames)
        archive = review.canUndo ? try review.archive(source: source) : nil
        let former = review.source
        followUpKeys = Dictionary(uniqueKeysWithValues: review.components.map {
            (PulmonaryReviewSession.followUpKey(source: former, component: $0),
             PulmonaryReviewSession.followUpKey(source: source, component: $0))
        })
        self.source = source
        self.saved = saved
        self.folder = folder
    }

    /// Whether the review is still the one read.
    public var isCurrent: Bool { file.isCurrent }

    /// Gives the segmentation the review, unless `layer`, as it is now, is no
    /// longer what was saved. False when it is not.
    public func finish(on layer: MaskLayer?) throws -> Bool {
        guard let layer, layer.id == saved.id, layer.voxelRevision == saved.voxelRevision,
              layer.currentSeriesInstanceUID == saved.currentSeriesInstanceUID else { return false }
        if let archive { try PulmonaryReviewFile.copy(archive, as: source, in: folder) }
        return true
    }
}
