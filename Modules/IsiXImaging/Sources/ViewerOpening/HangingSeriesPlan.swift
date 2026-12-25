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
import simd

/// The selected indices refer to the original, unsorted series of one study.
/// The caller applies the per-study and screen limits after ranking.
public struct HangingSeriesPlan: Sendable {
    public static let preferenceKey = "SeriesMetadataRules"
    public static let fields = ["modality", "role", "plane", "imageType", "sequence"]
    public typealias Values = [String: String]

    public struct Candidate: Sendable {
        public let uid: String
        public let source: String
        public let name: String?
        public let values: Values

        public init(uid: String, source: String, name: String?, values: Values) {
            self.uid = uid
            self.source = source
            self.name = name
            self.values = values
        }
    }

    public struct Decision: Equatable, Sendable {
        public enum Reason: Equatable, Sendable {
            case metadata(Values)
            case name(String)
        }

        public let reason: Reason
        public let matches: [Int]
        public let unknown: [Int]
        public let chosen: Int?
    }

    public let decisions: [Decision]
    public let order: [Int]
    public let fallback: [Int]

    /// An omitted field never restricts selection. Invalid fields cannot
    /// turn a corrupt rule into a wildcard.
    public static func valid(_ rule: Values) -> Bool {
        guard !rule.isEmpty else { return false }
        return rule.allSatisfy { field, value in
            switch field {
            case "modality":
                return (1...16).contains(value.count) && value.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "_") }
            case "role": return ["CURRENT", "PRIOR"].contains(value)
            case "plane": return ["AXIAL", "CORONAL", "SAGITTAL", "OBLIQUE"].contains(value)
            case "imageType": return ["ORIGINAL", "DERIVED"].contains(value)
            case "sequence": return MRSequence.Category(rawValue: value) != nil
            default: return false
            }
        }
    }

    /// Whether the hanging protocol `options` says which series come first: a
    /// name in "SeriesOrder", or a valid rule. Without either the series stay
    /// in the order of the study, which is no choice of the protocol.
    public static func choosesSeries(_ options: [AnyHashable: Any]?) -> Bool {
        let names = (options?["SeriesOrder"] as? String)?.components(separatedBy: ",") ?? []
        return names.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || (options?[preferenceKey] as? [Values] ?? []).contains(where: valid)
    }

    public init(_ series: [Candidate], names: String?, ignoreCase: Bool, rules: [Values]) {
        var remaining = Array(series.indices)
        var decisions = [Decision]()
        for rule in rules where Self.valid(rule) {
            var matches = [Int]()
            var unknown = [Int]()
            for i in remaining {
                let actual = series[i].values
                if rule.contains(where: { field, value in actual[field].map { $0 != value } == true }) { continue }
                if rule.keys.contains(where: { actual[$0] == nil }) { unknown.append(i) }
                else { matches.append(i) }
            }
            let selected = matches.min { (series[$0].uid, series[$0].source) < (series[$1].uid, series[$1].source) }
            decisions.append(.init(reason: .metadata(rule), matches: matches, unknown: unknown, chosen: selected))
            if let selected { remaining.removeAll { $0 == selected } }
        }
        // A legacy protocol chooses the last unused match. Name selection
        // also remains the fallback if all metadata rules abstained.
        if remaining.count == series.count {
            for raw in names?.components(separatedBy: ",") ?? [] {
                let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let matches = remaining.filter { i in
                    guard let name = series[i].name as NSString? else { return false }
                    return ignoreCase ? name.range(of: term, options: .caseInsensitive).length > 0
                        : name.range(of: term, options: .literal).location != NSNotFound
                }
                decisions.append(.init(reason: .name(term), matches: matches, unknown: [], chosen: matches.last))
                if let selected = matches.last { remaining.removeAll { $0 == selected } }
            }
        }
        self.decisions = decisions
        self.order = decisions.compactMap(\.chosen) + remaining
        self.fallback = remaining
    }

    /// Direction cosines must form an orthonormal basis. Within one degree of
    /// an axis use its principal plane, otherwise retain an explicit oblique
    /// classification. Do not infer a plane from the series description.
    static func plane(_ values: [Double]) -> String? {
        guard values.count == 6, values.allSatisfy(\.isFinite) else { return nil }
        let row = SIMD3(values[0], values[1], values[2])
        let column = SIMD3(values[3], values[4], values[5])
        guard abs(simd_length(row) - 1) <= 0.001, abs(simd_length(column) - 1) <= 0.001,
              abs(simd_dot(row, column)) <= 0.001 else { return nil }
        let normal = simd_normalize(simd_cross(row, column))
        for (axis, name) in ["SAGITTAL", "CORONAL", "AXIAL"].enumerated() where abs(normal[axis]) >= cos(Double.pi / 180) {
            return name
        }
        return "OBLIQUE"
    }

    public struct Sample: Sendable {
        let mr: MRSequence.Sample
        let imageType: String?
        let plane: String?

        public init(_ header: DICOMAttributeSource) {
            mr = MRSequence.Sample(header)
            let first = (header.attributeArray(forKey: "0008,0008")?.first as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            imageType = first == "ORIGINAL" || first == "DERIVED" ? first : nil
            let orientation = header.attributeArray(forKey: "0020,0037") ?? []
            plane = orientation.count == 6 ? HangingSeriesPlan.plane(orientation.compactMap { ParsedValue.number($0) }) : nil
        }
    }

    /// The returned values describe the sampled headers only. Attribute
    /// absence, mixed samples and unresolved frame-level values abstain.
    public static func metadata(_ samples: [Sample], name: String) -> Values {
        guard let first = samples.first, !samples.contains(where: { $0.mr.multiframe }) else { return [:] }
        var result: Values = [:]
        if let type = first.imageType, samples.allSatisfy({ $0.imageType == type }) { result["imageType"] = type }
        if let plane = first.plane, samples.allSatisfy({ $0.plane == plane }) { result["plane"] = plane }
        if case let .identified(category, _) = MRSequence.classify(samples.map(\.mr), seriesName: name) {
            result["sequence"] = category.rawValue
        }
        return result
    }
}
