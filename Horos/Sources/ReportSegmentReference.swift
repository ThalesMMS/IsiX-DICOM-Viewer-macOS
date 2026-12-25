//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import DicomData
import DicomSEG
import Foundation
import IsiXSegmentation

/// Only relationships in the same TID 1500 measurement group belong together.
/// The report's image library and illustrations cannot select a source slice.
struct ReportSegmentReference: Sendable {
    struct Image: Sendable {
        let instance: String
        let frame: Int?
        let sopClass: String
    }

    struct Finding: Sendable {
        let title: String
        /// An invalid or ambiguous link still has a menu item explaining the refusal.
        let reference: ReportSegmentReference?
    }

    let segment: Image
    let number: Int
    let source: Image?
    let sourceSeries: String?
    let trackingUID: String?
    let trackingID: String?

    static func findings(at url: URL, study: String, instance: String) -> [Finding] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let meta = try? DicomPart10FileMetaParser.parse(data),
              let syntax = DicomTransferSyntax(uid: meta.transferSyntaxUID ?? ""),
              let report = try? DicomDataSetParser.dataSet(from: data, startingAt: meta.dataSetOffset,
                                                           transferSyntax: syntax, throughTag: 0x0040_A730),
              report.string(for: 0x0020_000D) == study, report.string(for: 0x0008_0018) == instance else { return [] }
        return findings(in: report)
    }

    static func findings(in report: DicomDataSet) -> [Finding] {
        guard let template = report.onlyItem(0x0040_A504), template.string(for: 0x0008_0105) == "DCMR",
              template.string(for: 0x0040_DB00) == "1500" else { return [] }
        let groups = report.content.filter { $0.concept == "126010" }.flatMap(\.content)
            .filter { $0.concept == "125007" && $0.string(for: 0x0040_A040) == "CONTAINER" }
        var findings: [Finding] = []
        for (index, group) in groups.enumerated() {
            let items = group.content
            let segments = items.filter { $0.concept == "121191" || $0.concept == "121214" }
            guard !segments.isEmpty else { continue }
            let tracking = items.first { $0.concept == "112039" }?.string(for: 0x0040_A160)
            let meaning = items.first { $0.concept == "121071" }?.onlyItem(0x0040_A168)?.string(for: 0x0008_0104)
            let reference = Self.resolve(items: items, segments: segments, tracking: tracking)
            let name = [tracking, meaning].compactMap { $0 }.joined(separator: " · ")
            let title = "\(index + 1). " + String(name.prefix(96)) + (reference.map { " · SEG \($0.number)" } ?? " · SEG ?")
            findings.append(Finding(title: title, reference: reference))
        }
        return findings
    }

    private static func resolve(items: [DicomDataSet], segments: [DicomDataSet], tracking: String?) -> Self? {
        let sources = items.filter { $0.concept == "121233" }
        let series = items.filter { $0.concept == "121232" }
        guard segments.count == 1, let segment = segments[0].image,
              ["1.2.840.10008.5.1.4.1.1.66.4", "1.2.840.10008.5.1.4.1.1.66.7"].contains(segment.sopClass),
              let numbers = segments[0].onlyItem(0x0008_1199)?.ints(for: 0x0062_000B),
              numbers.count == 1, numbers[0] > 0,
              segments[0].concept != "121214" || segment.frame != nil,
              sources.count <= 1, sources.isEmpty || sources[0].image != nil,
              series.count <= 1, series.isEmpty || series[0].string(for: 0x0040_A124)?.isEmpty == false
        else { return nil }
        return Self(segment: segment, number: numbers[0], source: sources.first?.image,
                    sourceSeries: series.first?.string(for: 0x0040_A124),
                    trackingUID: items.first { $0.concept == "112040" }?.string(for: 0x0040_A124),
                    trackingID: tracking)
    }
}

private extension DicomDataSet {
    func onlyItem(_ tag: Int) -> DicomDataSet? {
        let sequence = sequenceItems(for: tag)
        return sequence.count == 1 ? sequence[0].dataSet : nil
    }

    var content: [DicomDataSet] { sequenceItems(for: 0x0040_A730).map(\.dataSet) }

    var concept: String? {
        guard let name = onlyItem(0x0040_A043), name.string(for: 0x0008_0102) == "DCM" else { return nil }
        return name.string(for: 0x0008_0100)
    }

    var image: ReportSegmentReference.Image? {
        guard string(for: 0x0040_A040) == "IMAGE", string(for: 0x0040_A010) == "CONTAINS",
              let reference = onlyItem(0x0008_1199),
              let instance = reference.string(for: 0x0008_1155), !instance.isEmpty,
              let sopClass = reference.string(for: 0x0008_1150), !sopClass.isEmpty else { return nil }
        let frames = reference.ints(for: 0x0008_1160)
        guard !reference.contains(0x0008_1160) || (frames.count == 1 && frames[0] > 0 &&
              reference.strings(for: 0x0008_1160).count == 1) else { return nil }
        return .init(instance: instance, frame: frames.first, sopClass: sopClass)
    }
}

extension ReportSegmentReference {
    struct Object: Sendable {
        let sourceSeries: String
        let frameOfReference: String
        let description: DicomSegmentationDescription
    }

    func object(at url: URL, study: String, series: String) -> Object? {
        guard let header = MaskSegmentationStorage.studyHeader(url),
              header.string(for: 0x0008_0016) == segment.sopClass,
              header.string(for: 0x0020_000D) == study, header.string(for: 0x0020_000E) == series,
              let description = try? DicomSegmentationReader.description(contentsOf: url),
              description.sopInstanceUID == segment.instance,
              let frame = description.frameOfReferenceUID, !frame.isEmpty,
              description.segments.filter({ $0.number == number }).count == 1,
              let match = description.segments.first(where: { $0.number == number }),
              trackingID == nil || match.trackingID == nil || trackingID == match.trackingID,
              trackingUID == nil || match.trackingUID == nil || trackingUID == match.trackingUID,
              !description.frames.isEmpty, description.frames.count == description.numberOfFrames else { return nil }
        let sources = Set(description.referencedSeriesInstanceUIDs).union(description.referencedInstancesBySeries.keys)
        guard sources.count == 1, let original = sources.first, !original.isEmpty, original != series,
              sourceSeries == nil || original == sourceSeries else { return nil }
        if let index = segment.frame {
            guard description.frames.indices.contains(index - 1),
                  description.segmentationType == .labelmap || description.frames[index - 1].segmentNumber == number
            else { return nil }
        }
        return Object(sourceSeries: original, frameOfReference: frame, description: description)
    }

    enum Location: Equatable, Sendable {
        case representative
        case explicit(Int)

        var slice: Int? {
            guard case .explicit(let value) = self else { return nil }
            return value
        }
    }

    /// Match a whole phase before considering the requested slice. A named
    /// frame cannot fall back to a different frame at the same position.
    func location(in object: Object, slices: [MaskSourceSlice], spacing: SIMD2<Double>) -> Location? {
        let byInstance = Dictionary(grouping: slices.indices, by: { slices[$0].sopInstanceUID ?? "" })
        func candidates(_ instance: String, _ frames: [Int]) -> [Int] {
            (byInstance[instance] ?? []).filter { frames.isEmpty || frames.contains(slices[$0].frameNumber ?? 1) }
        }
        var explicit: Int?
        if let source {
            let indices = candidates(source.instance, source.frame.map { [$0] } ?? [])
            guard indices.count == 1 else { return nil }
            explicit = indices[0]
        }
        for frame in object.description.frames {
            let geometry = frame.geometry
            let references = frame.sourceImageReferences + (geometry?.sourceImageReferences ?? [])
            var indices: [Int]?
            for reference in references {
                guard let uid = reference.referencedSOPInstanceUID, !uid.isEmpty else { return nil }
                let matches = candidates(uid, reference.referencedFrameNumbers)
                guard !matches.isEmpty else { return nil }
                indices = indices.map { $0.filter(matches.contains) } ?? matches
            }
            if let measures = geometry?.pixelMeasures?.pixelSpacing {
                guard abs(measures.x - spacing.x) <= 0.001, abs(measures.y - spacing.y) <= 0.001 else { return nil }
            }
            guard let origin = geometry?.imagePositionPatient, let axes = geometry?.imageOrientationPatient else { return nil }
            let cosines = [axes.row.x, axes.row.y, axes.row.z, axes.column.x, axes.column.y, axes.column.z]
            let placed = (indices ?? Array(slices.indices)).filter { index in
                let slice = slices[index], offset = slice.origin - origin
                return slice.orientation.count == 6 && (offset * offset).sum().squareRoot() <= MaskSliceMatcher.positionTolerance &&
                    zip(slice.orientation, cosines).allSatisfy { abs($0 - $1) <= MaskSliceMatcher.directionTolerance }
            }
            guard placed.count == 1 else { return nil }
            if frame.index + 1 == segment.frame {
                guard explicit == nil || explicit == placed[0] else { return nil }
                explicit = placed[0]
            }
        }
        if segment.frame != nil && explicit == nil { return nil }
        return explicit.map(Location.explicit) ?? .representative
    }
}
