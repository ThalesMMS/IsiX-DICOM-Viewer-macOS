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
import CryptoKit

public struct MaskSegmentAlgorithm: Sendable, Equatable {
    /// How a segment was made, by its Segment Algorithm Type.
    public enum Kind: String, Sendable {
        case automatic = "AUTOMATIC", semiautomatic = "SEMIAUTOMATIC", manual = "MANUAL"
    }

    public let name: String
    public let version: String?
    /// Nil when the segment does not say it.
    public let kind: Kind?
    /// The family its identification gives the algorithm.
    public let family: MaskCodedConcept?

    public init(name: String, version: String?, kind: Kind? = nil, family: MaskCodedConcept? = nil) {
        self.name = name
        self.version = version
        self.kind = kind
        self.family = family
    }

    /// The algorithm of a segment someone changed since: it is still where the
    /// segment comes from, which is no longer automatic.
    var edited: MaskSegmentAlgorithm {
        MaskSegmentAlgorithm(name: name, version: version, kind: kind == .manual ? .manual : .semiautomatic, family: family)
    }

    /// Whether this is the reader's review of an anatomy mask, which only the
    /// layer that holds the review can state.
    public var isAnatomyReview: Bool { name == AnatomyReviewRecord.algorithm.name }
}

/// The contrast protocol is explicitly supplied by the reader. A movie
/// index or an isolated mention of contrast does not identify a phase.
public enum AnatomyContrast: String, Codable, CaseIterable, Sendable {
    case unknown, unenhanced, arterial, portal, delayed
}

/// One description per accepted region. Bind the set to the source series,
/// viewer phase and exact label map. A partial or altered reconstruction
/// must not present its measurements as the result of this review.
public struct AnatomyReviewRecord: Sendable, Equatable {
    public static let algorithm = MaskSegmentAlgorithm(name: "IsiX anatomy review", version: "1", kind: .semiautomatic)
    public struct Compression: Sendable, Codable, Equatable {
        public let version: String
        public let decision: AnatomyMaskReview.CompressionDecision
        public let heightsMM: SIMD3<Double>
        public let slice: Int
    }
    public struct Region: Sendable, Codable, Equatable {
        public let component: Int
        public let edited: Bool
        public let level: String?
        public let voxels: Int
        public let complete: Bool
        public let compression: Compression?
        /// Counts in segments I...VIII for an accepted, completely mapped
        /// liver region. Absent in older reviews, even when marked complete.
        public let hepaticVoxels: [Int]?
    }

    public let kind: AnatomyMaskReview.Kind
    public let contrast: AnatomyContrast
    public let phase: Int
    public let regions: [Int:Region]
    private let origin: Origin

    private struct Origin: Codable, Sendable, Equatable {
        let version: Int
        let kind: AnatomyMaskReview.Kind
        let contrast: AnatomyContrast
        let phase: Int
        let source: String
        let sourceLabel: Int
        let sourceSEG: String?
        let mapSEG: String?
        var gridDigest: String?
        var digest: String
    }

    private struct Description: Codable {
        let origin: Origin
        let label: Int
        let accepted: Region
    }

    private init(origin: Origin, regions: [Int:Region]) {
        self.origin = origin
        self.kind = origin.kind
        self.contrast = origin.contrast
        self.phase = origin.phase
        self.regions = regions
    }

    public func followUpEligible(label: Int) -> Bool {
        kind == .liver && contrast != .unknown && regions[label]?.complete == true
    }

    public static func isReviewedLabel(_ label: MaskLabel) -> Bool {
        label.name.hasPrefix("Liver lesion #") || label.name.hasPrefix("Vertebral body ")
    }

    private static func digest(_ volume: MaskLabelVolume, _ origin: Origin, _ regions: [Int:Region]) -> String {
        var hash = SHA256()
        var header = origin
        header.digest = ""
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let records = regions.map { Description(origin: header, label: $0.key, accepted: $0.value) }.sorted { $0.label < $1.label }
        guard let bytes = try? encoder.encode(records) else { return "" }
        hash.update(data: bytes)
        hash.update(data: Data("\(volume.columns),\(volume.rows),\(volume.slices),\(volume.bytesPerLabel):".utf8))
        hash.update(data: volume.storage.data)
        return Data(hash.finalize()).base64EncodedString()
    }

    private static func validUID(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.contains(".") &&
        value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && ($0.count == 1 || $0.first != "0") && $0.utf8.allSatisfy { (48...57).contains($0) }
        }
    }

    /// A volume with the same pixel bytes placed on different source images
    /// must not inherit a reviewed location or physical volume.
    private static func gridDigest(_ source: MaskLayer, frames: [MaskSourceSlice]) -> String? {
        guard let place = source.placement, let x = place.columnSpacing, let y = place.rowSpacing,
              frames.count == source.volume.slices else { return nil }
        var data = Data(source.key.studyInstanceUID.utf8)
        data.append(0)
        data.append(contentsOf: source.key.frameOfReferenceUID.utf8)
        data.append(0)
        func append(_ value: Double) {
            var bits = (value == 0 ? 0 : value.bitPattern).littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        append(x)
        append(y)
        for value in place.orientation { append(value) }
        var references = [String: Set<Int>]()
        for (z, frame) in frames.enumerated() {
            let number = frame.frameNumber ?? 0
            guard let uid = frame.sopInstanceUID, Self.validUID(uid),
                  frame.frameNumber == nil || number > 0,
                  references[uid, default: []].insert(number).inserted,
                  let framesOfImage = references[uid], framesOfImage.count == 1 || !framesOfImage.contains(0),
                  place.holds(slice: z, origin: frame.origin, orientation: frame.orientation)
            else { return nil }
            let p = place.origins[z]
            append(p.x)
            append(p.y)
            append(p.z)
            data.append(contentsOf: uid.utf8)
            data.append(0)
            data.append(contentsOf: String(number).utf8)
            data.append(0)
        }
        return Data(SHA256.hash(data: data)).base64EncodedString()
    }

    init(review: AnatomyMaskReview, contrast: AnatomyContrast, volume: MaskLabelVolume, frames: [MaskSourceSlice]? = nil) {
        let source = review.source
        var origin = Origin(version: 1, kind: review.kind, contrast: contrast, phase: source.key.phase,
                            source: source.key.seriesInstanceUID, sourceLabel: review.sourceLabel,
                            sourceSEG: source.currentSeriesInstanceUID.flatMap { Self.validUID($0) ? $0 : nil },
                            mapSEG: review.context?.currentSeriesInstanceUID.flatMap { Self.validUID($0) ? $0 : nil },
                            digest: "")
        if review.kind == .liver, let frames { origin.gridDigest = Self.gridDigest(source, frames: frames) }
        var regions = [Int:Region]()
        for item in review.pieces where item.accepted {
            var compression: Compression?
            if review.kind == .spine, item.compression == .candidate, let decision = item.decision,
               let profile = item.vertebra, item.level != nil, !item.touchesBoundary, item.limitation == nil {
                compression = Compression(version: VertebralCompression.version, decision: decision,
                    heightsMM: profile.heights, slice: item.component.representativeIndex / review.plane)
            }
            let complete = !item.touchesBoundary &&
                (review.kind == .liver ? item.coverage == .contained : item.vertebra != nil && item.level != nil)
            let counts = origin.gridDigest != nil && complete
                ? AnatomyMaskReview.segments.map { item.distributionVoxels[$0] ?? 0 } : nil
            regions[regions.count + 1] = Region(component: item.id, edited: item.edited, level: item.level,
                voxels: item.component.indices.count, complete: complete, compression: compression, hepaticVoxels: counts)
        }
        origin.digest = Self.digest(volume, origin, regions)
        self.init(origin: origin, regions: regions)
    }

    public func belongs(to key: MaskVolumeKey) -> Bool {
        phase == key.phase && origin.source == key.seriesInstanceUID
    }

    public func description(label: Int) -> String? {
        guard let region = regions[label], Self.validUID(origin.source) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let bytes = try? encoder.encode(Description(origin: origin, label: label, accepted: region)),
              bytes.count <= 1024 else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// DICOM descriptions are untrusted input. Require a single compatible
    /// set and verify the actual pixels independently of the stored counts.
    public static func restored(descriptions: [Int:String], volume: MaskLabelVolume,
                                labels: [MaskLabel]) -> AnatomyReviewRecord? {
        guard !labels.isEmpty, labels.count <= 1024, labels.count == descriptions.count else { return nil }
        let decoder = JSONDecoder()
        var regions = [Int:Region]()
        var ids = Set<Int>()
        var common: Origin?
        for label in labels {
            guard let text = descriptions[label.value], text.utf8.count <= 1024,
                  let entry = try? decoder.decode(Description.self, from: Data(text.utf8)),
                  entry.label == label.value, entry.origin.version == 1, entry.origin.sourceLabel > 0,
                  entry.origin.phase >= 0, validUID(entry.origin.source),
                  entry.origin.sourceSEG.map(validUID) != false, entry.origin.mapSEG.map(validUID) != false,
                  common == nil || common == entry.origin, ids.insert(entry.accepted.component).inserted,
                  entry.accepted.component > 0, entry.accepted.voxels > 0,
                  entry.accepted.level.map({ entry.origin.kind == .spine && AnatomyMaskReview.levels.contains($0) }) != false
            else { return nil }
            if let finding = entry.accepted.compression {
                guard entry.origin.kind == .spine, entry.accepted.level != nil, entry.accepted.complete,
                      finding.version == VertebralCompression.version,
                      (0..<volume.slices).contains(finding.slice),
                      (0..<3).allSatisfy({ finding.heightsMM[$0] > 0 && finding.heightsMM[$0] <= 80 })
                else { return nil }
            }
            if let stamp = entry.origin.gridDigest {
                guard entry.origin.kind == .liver, Data(base64Encoded: stamp)?.count == 32 else { return nil }
            }
            if let counts = entry.accepted.hepaticVoxels {
                guard entry.origin.gridDigest != nil, entry.accepted.complete,
                      counts.count == AnatomyMaskReview.segments.count,
                      counts.allSatisfy({ (0...volume.storage.data.count).contains($0) }),
                      counts.reduce(0, +) == entry.accepted.voxels else { return nil }
            }
            common = entry.origin
            regions[entry.label] = entry.accepted
        }
        guard let origin = common, !origin.digest.isEmpty,
              digest(volume, origin, regions) == origin.digest else { return nil }
        var counts = [Int](repeating: 0, count: volume.storage.maximumLabel + 1)
        volume.storage.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            if volume.bytesPerLabel == 1 {
                for n in bytes { counts[Int(n)] += 1 }
            } else {
                for i in stride(from: 0, to: bytes.count, by: 2) {
                    counts[Int(bytes.loadUnaligned(fromByteOffset: i, as: UInt16.self))] += 1
                }
            }
        }
        for i in counts.indices.dropFirst() where counts[i] != (regions[i]?.voxels ?? 0) { return nil }
        return AnatomyReviewRecord(origin: origin, regions: regions)
    }
}

extension AnatomyReviewRecord {
    /// An accepted contour and its physical measurements. The box is in
    /// zero-based native image coordinates and has no diagnostic meaning.
    public struct HepaticTarget: Sendable, Equatable {
        public let component: Int
        public let label: Int
        public let slice: Int
        public let columns: ClosedRange<Int>
        public let rows: ClosedRange<Int>
        public let volumeMM3: Double
        public let segmentsMM3: [String: Double]
    }

    /// Never infer reader acceptance from the name or color of a layer.
    /// Recompute the box from the verified mask on a worker, including for
    /// reopened segmentations. Legacy reviews lack the segment partition.
    public func hepaticTargets(in layer: MaskLayer, frames: [MaskSourceSlice]) -> [HepaticTarget] {
        let volume = layer.volume
        guard !Task.isCancelled, kind == .liver, contrast != .unknown,
              layer.anatomyReview == self, belongs(to: layer.key), layer.isVisible,
              layer.opacity > 0, layer.viewerOpacity > 0, phase >= 0,
              Self.validUID(layer.key.seriesInstanceUID), Self.validUID(layer.key.studyInstanceUID),
              Self.validUID(layer.key.frameOfReferenceUID),
              let stamp = origin.gridDigest, stamp == Self.gridDigest(layer, frames: frames),
              let mm3 = try? AnatomyMaskReview.voxelVolume(of: layer) else { return [] }
        let visible = layer.labels.filter {
            $0.isVisible && layer.palette.colour(of: $0.value).last != 0 && regions[$0.value]?.hepaticVoxels != nil
        }
        guard !visible.isEmpty, !origin.digest.isEmpty,
              Self.digest(volume, origin, regions) == origin.digest else { return [] }
        let w = volume.columns, h = volume.rows, plane = w * h
        let maxLabel = volume.storage.maximumLabel
        var tracked = [Bool](repeating: false, count: maxLabel + 1)
        for label in visible { tracked[label.value] = true }
        struct Box {
            var slice = -1, count = 0
            var x0 = Int.max, y0 = Int.max, x1 = 0, y1 = 0
            mutating func include(_ x: Int, _ y: Int) {
                count += 1
                x0 = min(x0, x)
                y0 = min(y0, y)
                x1 = max(x1, x)
                y1 = max(y1, y)
            }
        }
        var largest = [Int: Box]()
        let wide = volume.bytesPerLabel == 2
        return volume.storage.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func value(_ index: Int) -> Int {
                wide ? Int(raw.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self)) : Int(raw[index])
            }
            for z in frames.indices {
                if Task.isCancelled { return [] }
                var boxes = [Int: Box]()
                for i in 0..<plane {
                    let label = value(z * plane + i)
                    guard label != 0, tracked[label] else { continue }
                    let x = i % w, y = i / w
                    if x == 0 || x == w - 1 || y == 0 || y == h - 1 || z == 0 || z == frames.count - 1 {
                        tracked[label] = false
                        continue
                    }
                    boxes[label, default: Box(slice: z)].include(x, y)
                }
                for (label, box) in boxes where box.count > (largest[label]?.count ?? 0) {
                    largest[label] = box
                }
            }
            return visible.compactMap { item -> HepaticTarget? in
                let label = item.value
                // A one-pixel side gives a zero-length axis in the receiving
                // pixel-center coordinate system. Keep it for local review.
                guard tracked[label], let box = largest[label], box.x1 > box.x0, box.y1 > box.y0,
                      let part = regions[label],
                      part.complete, let counts = part.hepaticVoxels else { return nil }
                // A ring, a concavity or two manually joined components can
                // leave the center of the enclosing rectangle outside the mask.
                for y in ((box.y0 + box.y1) / 2)...((box.y0 + box.y1 + 1) / 2) {
                    for x in ((box.x0 + box.x1) / 2)...((box.x0 + box.x1 + 1) / 2) {
                        guard value(box.slice * plane + y * w + x) == label else { return nil }
                    }
                }
                var segments = [String: Double]()
                for (i, count) in counts.enumerated() where count > 0 {
                    segments[String(i + 1)] = Double(count) * mm3
                }
                return HepaticTarget(component: part.component, label: label, slice: box.slice,
                    columns: box.x0...box.x1, rows: box.y0...box.y1,
                    volumeMM3: Double(part.voxels) * mm3, segmentsMM3: segments)
            }
        }
    }
}
