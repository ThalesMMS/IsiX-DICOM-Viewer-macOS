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

/// PS3.3 C.7.6.16.2.11. The independent variable is the stored sample,
/// before any modality, presentation or display transform.
struct RealWorldMapping: Sendable {
    struct Scale: Sendable, Equatable {
        let unit: String
        let quantity: String
        private enum Component: Sendable, Equatable {
            case unit(String)
            case code(String, String)
            case text(String, String)
            case numeric(String, Double, String)
            case label(String)
        }

        private let identity: [Component]
        static let stored = Scale(unit: "", quantity: "", identity: [])

        private init(unit: String, quantity: String, identity: [Component]) {
            self.unit = unit
            self.quantity = quantity
            self.identity = identity
        }

        init?(_ item: DICOMAttributeSource) {
            guard let unit = Code(item, sequence: "MeasurementUnitsCodeSequence") else { return nil }
            var identity: [Component] = [.unit(unit.key)]
            var quantities: [String] = []
            switch item.sequence(named: "QuantityDefinitionSequence") {
            case .absent: break
            case .notASequence: return nil
            case .items(let definitions):
                for definition in definitions {
                    guard let name = Code(definition, sequence: "ConceptNameCodeSequence") else { return nil }
                    let type = definition.attributeValue(withName: "ValueType") as? String
                    let text = definition.attributeValue(withName: "TextValue") as? String
                    let numbers = definition.attributeArray(withName: "NumericValue")
                    switch definition.sequence(named: "ConceptCodeSequence") {
                    case .items where type == "CODE" || type == nil:
                        guard numbers == nil, text == nil,
                              let code = Code(definition, sequence: "ConceptCodeSequence") else { return nil }
                        identity.append(.code(name.key, code.key))
                        quantities.append(code.meaning)
                    case .absent where type == "TEXT" || type == nil:
                        guard numbers == nil, let text, !text.isEmpty else { return nil }
                        identity.append(.text(name.key, text))
                        quantities.append(text)
                    case .absent where type == "NUMERIC":
                        // PS3.3 10.2. A modifier such as a diffusion b-value
                        // distinguishes quantities without rescaling samples.
                        guard text == nil, let numbers, numbers.count == 1,
                              let value = Self.number(numbers[0]), value.isFinite,
                              let units = Code(definition, sequence: "MeasurementUnitsCodeSequence") else { return nil }
                        identity.append(.numeric(name.key, value, units.key))
                    default: return nil
                    }
                }
            }
            if quantities.isEmpty, let label = item.attributeValue(withName: "LUTLabel") as? String {
                quantities = [label]
                identity.append(.label(label))
            }
            self.init(unit: unit.scheme == "UCUM" ? unit.value : unit.meaning,
                      quantity: quantities.joined(separator: ", "), identity: identity)
        }

        private static func number(_ raw: Any) -> Double? {
            if let number = raw as? NSNumber { return number.doubleValue }
            guard let text = raw as? String, text.utf8.count <= 16,
                  text.allSatisfy({ "0123456789+-.Ee ".contains($0) }) else { return nil }
            return Double(text.trimmingCharacters(in: .whitespaces))
        }
    }

    private struct Code {
        let scheme: String, value: String, meaning: String, key: String

        init?(_ source: DICOMAttributeSource, sequence: String) {
            guard case .items(let items) = source.sequence(named: sequence),
                  items.count == 1, let item = items.first else { return nil }
            func text(_ name: String) -> String? { item.attributeValue(withName: name) as? String }
            guard let scheme = text("CodingSchemeDesignator"), !scheme.isEmpty,
                  let value = text("CodeValue") ?? text("LongCodeValue") ?? text("URNCodeValue"),
                  !value.isEmpty else { return nil }
            self.scheme = scheme
            self.value = value
            meaning = text("CodeMeaning") ?? value
            key = [scheme, text("CodingSchemeVersion") ?? "", value].joined(separator: "\u{1f}")
        }
    }

    private struct RangeMap: Sendable {
        let range: ClosedRange<Double>
        let scale: Scale
        let slope: Double
        let intercept: Double
        let table: [Double]?

        init?(_ item: DICOMAttributeSource) {
            func number(_ name: String) -> Double? {
                (item.attributeValue(withName: name) as? NSNumber)?.doubleValue
            }
            let lower = number("DoubleFloatRealWorldValueFirstValueMapped") ?? number("RealWorldValueFirstValueMapped")
            let upper = number("DoubleFloatRealWorldValueLastValueMapped") ?? number("RealWorldValueLastValueMapped")
            guard let lower, let upper, lower.isFinite, upper.isFinite, lower <= upper, let scale = Scale(item) else { return nil }
            range = lower...upper
            self.scale = scale
            let factor = number("RealWorldValueSlope")
            let offset = number("RealWorldValueIntercept")
            if let values = item.attributeArray(withName: "RealWorldValueLUTData") {
                guard factor == nil, offset == nil, lower.rounded() == lower, upper.rounded() == upper,
                      Double(values.count) == upper - lower + 1, let numbers = values as? [NSNumber] else { return nil }
                table = numbers.map(\.doubleValue)
                slope = 1
                intercept = 0
            } else {
                guard let factor, let offset, factor.isFinite, offset.isFinite else { return nil }
                slope = factor
                intercept = offset
                table = nil
            }
        }

        func value(_ stored: Double) -> Double? {
            if let table {
                guard let index = Int(exactly: stored - range.lowerBound), table.indices.contains(index) else { return nil }
                return table[index]
            }
            return intercept.addingProduct(slope, stored)
        }
    }

    private let maps: [RangeMap]

    /// No sequence means the original pixel measurement still applies. An
    /// invalid sequence must not silently fall back to display intensities.
    init?(dataset: DICOMAttributeSource, frame: Int) {
        var groups: [DICOMAttributeSource] = []
        if case .items(let frames) = dataset.sequence(named: "Per-frameFunctionalGroupsSequence"),
           frames.indices.contains(frame) { groups.append(frames[frame]) }
        if let shared = try? dataset.firstItem(ofSequence: "SharedFunctionalGroupsSequence") { groups.append(shared) }
        for group in groups + [dataset] {
            switch group.sequence(named: "RealWorldValueMappingSequence") {
            case .absent: continue
            case .notASequence: maps = []
            case .items(let items):
                let parsed = items.compactMap { RangeMap($0) }
                maps = parsed.count == items.count ? parsed : []
            }
            return
        }
        return nil
    }

    func reading(_ stored: Double) -> QuantitativeFrame.Reading {
        guard !maps.isEmpty else { return .ambiguous }
        var applicable: RangeMap?
        for map in maps where map.range.contains(stored) {
            guard applicable == nil else { return .ambiguous }
            applicable = map
        }
        guard let map = applicable, let value = map.value(stored), value.isFinite else { return .missing }
        return .measured(value, map.scale)
    }
}
