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

/// A hint about sampled images, not a statement about every frame of a series.
/// Keep only tag names in the explanation, never the free text of a header.
public enum MRSequence {
    public enum Category: String, Sendable, CaseIterable {
        case t1 = "T1", t2 = "T2", dwi = "DWI", adc = "ADC", swi = "SWI", tof = "TOF"
    }

    public enum Abstention: Sendable {
        case notMR, insufficient, conflicting, mixed, unsupported
    }

    public enum Result: Equatable, Sendable {
        case identified(Category, tags: [String])
        case uncertain(Abstention)
    }

    public struct Sample: Sendable {
        let modality: String
        let description: String
        let protocolName: String
        let sequenceName: String
        let imageType: String
        let contrast: String
        let bValue: Double?
        let timings: [Double?]
        let multiframe: Bool

        public init(_ header: DICOMAttributeSource) {
            func value(_ key: String) -> String {
                (header.attributeValue(forKey: key) as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            modality = value("0008,0060").uppercased()
            description = value("0008,103E")
            protocolName = value("0018,1030")
            sequenceName = value("0018,0024")
            imageType = (header.attributeArray(forKey: "0008,0008") ?? [])
                .compactMap { $0 as? String }.joined(separator: " ")
            contrast = value("0008,9209")
            bValue = BValueSplit.bValue(BValueSplit.tags.map { header.attributeValue(forKey: $0) })
            timings = ["0018,0080", "0018,0081", "0018,0082"].map {
                ParsedValue.number(header.attributeValue(forKey: $0))
            }
            multiframe = (ParsedValue.number(header.attributeValue(forKey: "0028,0008")) ?? 1) > 1
        }
    }

    /// Include both ends, sample every instance of a short series and keep
    /// work bounded for a long one. The caller supplies stable ordering.
    public static func sampleIndices(count: Int) -> [Int] {
        guard count > 7 else { return Array(0..<max(0, count)) }
        return (0...6).map { ($0 * (count - 1)) / 6 }
    }

    public static func classify(_ samples: [Sample], seriesName: String = "") -> Result {
        guard let first = samples.first else { return .uncertain(.insufficient) }
        var tags = Set<String>()
        var category: Category?
        for sample in samples {
            let result = identify(sample, seriesName: seriesName)
            guard case let .identified(kind, evidence) = result else { return result }
            if let category, category != kind { return .uncertain(.mixed) }
            category = kind
            tags.formUnion(evidence)
        }
        guard let category else { return .uncertain(.insufficient) }
        // A generic series title can span multiple echoes or inversion
        // times. Times alone neither identify a contrast nor override a
        // conflict. Check consistency for conventional weighted images.
        if category == .t1 || category == .t2 {
            for index in first.timings.indices {
                let values = Set(samples.compactMap { $0.timings[index] })
                if values.count > 1 { return .uncertain(.mixed) }
            }
        }
        return .identified(category, tags: tags.sorted())
    }

    private static func identify(_ sample: Sample, seriesName: String) -> Result {
        guard sample.modality == "MR" else { return .uncertain(.notMR) }
        // A top-level description cannot resolve differing functional groups.
        guard !sample.multiframe else { return .uncertain(.unsupported) }
        var evidence = [Category: Set<String>]()
        var derived = false
        for (tag, raw) in [("Series", seriesName), ("0008,103E", sample.description),
                           ("0018,1030", sample.protocolName), ("0018,0024", sample.sequenceName),
                           ("0008,0008", sample.imageType), ("0008,9209", sample.contrast)] {
            let text = raw.uppercased()
            let words = Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init))
            if tag == "0008,0008" { derived = words.contains("DERIVED") }
            if !words.isDisjoint(with: ["LOCALIZER", "SCOUT", "EADC", "SURVEY", "T2STAR", "T2S", "T1MAP", "T2MAP", "FA", "DTI"])
                || text.contains("T2*") || text.contains("T2 *") {
                return .uncertain(.unsupported)
            }
            func record(_ kind: Category, _ names: Set<String>) {
                if !words.isDisjoint(with: names) { evidence[kind, default: []].insert(tag) }
            }
            record(.t1, ["T1", "T1W", "T1WI", "T1TSE", "T1WEIGHTED"])
            record(.t2, ["T2", "T2W", "T2WI", "T2TSE", "T2WEIGHTED"])
            record(.dwi, ["DWI", "DW", "DIFFUSION", "DIFF"])
            record(.adc, ["ADC"])
            record(.swi, ["SWI", "SWAN"])
            record(.tof, ["TOF", "TOF3D", "3DTOF", "2DTOF"])
        }
        if let b = sample.bValue, b > 0, !derived { evidence[.dwi, default: []].insert("b") }
        // A derived ADC map often retains the acquisition's DWI protocol.
        // A name that just mentions both products does not disambiguate them.
        if let tags = evidence[.adc],
           tags.contains("0008,0008") || (derived && tags.contains("0008,103E")) {
            evidence[.dwi] = nil
        }
        if evidence.count > 1 { return .uncertain(.conflicting) }
        guard let (category, tags) = evidence.first else { return .uncertain(.insufficient) }
        if derived && (category == .t1 || category == .t2) { return .uncertain(.unsupported) }
        return .identified(category, tags: tags.sorted())
    }
}
