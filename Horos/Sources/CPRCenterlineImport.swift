//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// Why a text is not taken as a centerline, for the window to say it in the user's language.
enum CPRCenterlineRefusal {
    case notPatientSpace, notMillimetres, malformedLine, notFinite, tooFewPoints
}

/// Result of reading an external CPR centerline in patient millimetres.
@objc(HorosCPRCenterlineImportResult)
public final class CPRCenterlineImportResult: NSObject {
    @objc public let accepted: Bool
    @objc public let phase: String
    @objc public let diagnosis: String
    @objc public let space: String
    @objc public let nodeCount: Int
    @objc public let packedNodes: [NSNumber]
    @objc public let viewIdentity: String
    /// Why it was refused, with the line of the file that says so, counted from 1, when one does.
    fileprivate(set) var refusal: CPRCenterlineRefusal?
    fileprivate(set) var refusedLine: (number: Int, text: String)?

    @objc public init(accepted: Bool, phase: String, diagnosis: String, space: String,
                      nodeCount: Int, packedNodes: [NSNumber], viewIdentity: String) {
        self.accepted = accepted
        self.phase = phase
        self.diagnosis = diagnosis
        self.space = space
        self.nodeCount = nodeCount
        self.packedNodes = packedNodes
        self.viewIdentity = viewIdentity
    }
}

/// Import xyz centerlines in DICOM patient space and build the same view
/// contract as adding those nodes with the interactive Curved MPR session.
@objc(HorosCPRCenterlineImport)
public final class CPRCenterlineImport: NSObject {
    private static let patientSpaces: Set<String> = ["patient", "lps", "dicom"]
    private static let rejectedSpaces: Set<String> = ["pixel", "voxel", "index", "volume", "image"]
    private static let millimetreUnits: Set<String> = [
        "mm", "millimeter", "millimeters", "millimetre", "millimetres"
    ]
    private static let defaultTransversePosition = 0.5
    private static let defaultTransverseSpacingMm = 2.0

    @objc(importPatientSpaceText:)
    public static func importPatientSpaceText(_ text: String) -> CPRCenterlineImportResult {
        let parsed = parse(text)
        if let refusal = parsed.refusal {
            return refused(refusal.diagnosis, refusal.reason, at: refusal.line, space: parsed.space)
        }
        return apply(parsed.nodes, space: parsed.space)
    }

    @objc(patientSpaceTextFromPackedNodes:)
    public static func patientSpaceText(from packedNodes: [NSNumber]) -> String {
        var lines = ["# space=patient", "# units=mm"]
        var index = 0
        while index + 2 < packedNodes.count {
            lines.append(String(format: "%.6f %.6f %.6f",
                                packedNodes[index].doubleValue,
                                packedNodes[index + 1].doubleValue,
                                packedNodes[index + 2].doubleValue))
            index += 3
        }
        return lines.joined(separator: "\n") + "\n"
    }

    @objc(viewIdentityFromPackedNodes:)
    public static func viewIdentity(from packedNodes: [NSNumber]) -> String {
        identity(nodes(from: packedNodes))
    }

    private struct ParsedFile {
        var space = "patient"
        var nodes: [(Double, Double, Double)] = []
        var refusal: (diagnosis: String, reason: CPRCenterlineRefusal, line: (number: Int, text: String))?
        /// The line being read.
        var line = (number: 0, text: "")

        mutating func refuse(_ diagnosis: String, _ reason: CPRCenterlineRefusal) {
            refusal = (diagnosis, reason, line)
        }
    }

    private static func parse(_ raw: String) -> ParsedFile {
        var parsed = ParsedFile()
        var hasHeader = false
        var text = raw
        if text.hasPrefix("\u{feff}") {
            text.removeFirst()
        }
        let decimalComma = usesDecimalComma(text)
        for original in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            parsed.line = (parsed.line.number + 1, original.trimmingCharacters(in: .whitespaces))
            // An outer tab can be an empty coordinate in a tab-separated row.
            var line = String(original)
            if let hash = line.firstIndex(of: "#") {
                let comment = String(line[hash...].dropFirst()).trimmingCharacters(in: .whitespaces)
                applyMetadata(comment, to: &parsed)
                line = String(line[..<hash])
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") {
                applyMetadata(String(trimmed.dropFirst(2)), to: &parsed)
                continue
            }
            if trimmed.isEmpty { continue }
            if applyMetadata(line, to: &parsed) { continue }
            if parsed.refusal != nil { return parsed }
            if isHeader(line) {
                hasHeader = true
                continue
            }
            var fields = fields(in: line, hasHeader: hasHeader, decimalComma: decimalComma)
            // A decimal comma and a decimal point in one file: there is no telling what either means.
            if decimalComma, fields.contains(where: { $0.contains(".") && Double($0) != nil }) {
                parsed.refuse("malformed centerline line", .malformedLine)
                return parsed
            }
            guard fields.count >= 3 else {
                parsed.refuse("malformed centerline line", .malformedLine)
                return parsed
            }
            // Only headerless text can pack several XYZ triples into a row.
            // A final separator after a complete triple may terminate the row.
            if !hasHeader, fields.last?.isEmpty == true, (fields.count - 1).isMultiple(of: 3) {
                fields.removeLast()
            }
            let count = !hasHeader && fields.count.isMultiple(of: 3) ? fields.count : 3
            for index in stride(from: 0, to: count, by: 3) {
                guard let x = coordinate(fields[index], decimalComma: decimalComma),
                      let y = coordinate(fields[index + 1], decimalComma: decimalComma),
                      let z = coordinate(fields[index + 2], decimalComma: decimalComma) else {
                    parsed.refuse("malformed centerline line", .malformedLine)
                    return parsed
                }
                parsed.nodes.append((x, y, z))
            }
        }
        return parsed
    }

    @discardableResult
    private static func applyMetadata(_ raw: String, to parsed: inout ParsedFile) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let equal = text.firstIndex(of: "=") else { return false }
        let key = text[..<equal].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let value = text[text.index(after: equal)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if key == "space" || key == "frame" || key == "coords" {
            if rejectedSpaces.contains(value) {
                parsed.refuse("coordinates are not patient space", .notPatientSpace)
                return true
            }
            if patientSpaces.contains(value) {
                parsed.space = "patient"
                return true
            }
            parsed.refuse("unknown coordinate space", .notPatientSpace)
            return true
        }
        if key == "units" || key == "unit" {
            if !millimetreUnits.contains(value) {
                parsed.refuse("coordinates are not patient millimetres", .notMillimetres)
            }
            return true
        }
        return false
    }

    /// Whether the commas of the file are decimal marks, as a spreadsheet writes them in many languages:
    /// some row has its cells apart by semicolons, tabs or spaces, and a number with one comma between
    /// digits. Decided once for the file, so that a damaged row is refused and not read the other way.
    private static func usesDecimalComma(_ text: String) -> Bool {
        var hasHeader = false
        for original in text.split(whereSeparator: \.isNewline) where original.contains(",") || isHeader(original) {
            let line = original.prefix { $0 != "#" }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") || line.contains("=") { continue }
            if isHeader(line) {
                hasHeader = true
                continue
            }
            let cells = fields(in: line, hasHeader: hasHeader, decimalComma: true)
            guard cells.count > 1, cells.contains(where: isDecimalCommaNumber),
                  cells.prefix(3).allSatisfy({ !$0.contains(",") || isDecimalCommaNumber($0) }) else { continue }
            // "0 0 0,10 0 0" is compact text too: whole triples with a comma between them.
            let groups = line.split { $0 == "," || $0 == ";" }.map { $0.split(whereSeparator: \.isWhitespace) }
                .filter { !$0.isEmpty }
            if !hasHeader, groups.allSatisfy({ $0.count == 3 }) { continue }
            return true
        }
        return false
    }

    /// A number such as "-10,5": one comma, with a digit on each side. "1.010,5" has the same shape, and no value.
    private static func isDecimalCommaNumber(_ cell: Substring) -> Bool {
        let parts = cell.split(separator: ",", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0].last?.isNumber == true && parts[1].first?.isNumber == true
            && parts.allSatisfy { Double($0) != nil }
    }

    private static func coordinate(_ cell: Substring, decimalComma: Bool) -> Double? {
        decimalComma && isDecimalCommaNumber(cell) ? Double(cell.replacingOccurrences(of: ",", with: ".")) : Double(cell)
    }

    private static func isHeader(_ line: some StringProtocol) -> Bool {
        fields(in: line, hasHeader: false, decimalComma: false).prefix(3).map { $0.lowercased() } == ["x", "y", "z"]
    }

    private static func fields(in line: some StringProtocol, hasHeader: Bool, decimalComma: Bool) -> [Substring] {
        let line = String(line)
        let commaSeparates = !decimalComma && line.contains(",")
        let punctuation = commaSeparates || line.contains(";")
        guard punctuation || line.contains("\t") else {
            return line.split(whereSeparator: \.isWhitespace)
        }
        // Keep empty fields in place. In compact text a group may itself be
        // a whitespace-separated triple, for example "0 0 0; 10 0 0".
        return line.split(omittingEmptySubsequences: false) {
            (commaSeparates && $0 == ",") || $0 == ";" || (!punctuation && $0 == "\t")
        }.flatMap { field -> [Substring] in
            let value = field.trimmingCharacters(in: .whitespaces)
            if hasHeader || value.isEmpty { return [value[...]] }
            return value.split(whereSeparator: \.isWhitespace)
        }
    }

    private static func apply(_ points: [(Double, Double, Double)],
                              space: String) -> CPRCenterlineImportResult {
        let session = CurvedMPRPathSession()
        var accepted: [(Double, Double, Double)] = []
        for point in points {
            let decision = session.addPatientNodeX(point.0, y: point.1, z: point.2)
            if decision.accepted {
                accepted.append(point)
                continue
            }
            if decision.diagnosis == "coincident with last node" {
                continue
            }
            return refused(decision.diagnosis, .notFinite, space: space)
        }
        let done = session.complete()
        if done.accepted == false {
            return refused(done.diagnosis, .tooFewPoints, space: space)
        }
        let packed = packedNodes(from: accepted)
        return CPRCenterlineImportResult(
            accepted: true,
            phase: "complete",
            diagnosis: "imported patient-space centerline",
            space: space,
            nodeCount: accepted.count,
            packedNodes: packed,
            viewIdentity: identity(accepted)
        )
    }

    private static func refused(_ diagnosis: String, _ reason: CPRCenterlineRefusal, at line: (number: Int, text: String)? = nil,
                                space: String) -> CPRCenterlineImportResult {
        let result = CPRCenterlineImportResult(accepted: false, phase: "rejected", diagnosis: diagnosis,
                                               space: space, nodeCount: 0, packedNodes: [], viewIdentity: "")
        (result.refusal, result.refusedLine) = (reason, line)
        return result
    }

    private static func packedNodes(from nodes: [(Double, Double, Double)]) -> [NSNumber] {
        nodes.flatMap { [NSNumber(value: $0.0), NSNumber(value: $0.1), NSNumber(value: $0.2)] }
    }

    private static func nodes(from packed: [NSNumber]) -> [(Double, Double, Double)] {
        var result: [(Double, Double, Double)] = []
        var index = 0
        while index + 2 < packed.count {
            result.append((packed[index].doubleValue,
                           packed[index + 1].doubleValue,
                           packed[index + 2].doubleValue))
            index += 3
        }
        return result
    }

    private static func identity(_ nodes: [(Double, Double, Double)]) -> String {
        var length = 0.0
        var cumulative = [0.0]
        for index in 1..<nodes.count {
            let dx = nodes[index].0 - nodes[index - 1].0
            let dy = nodes[index].1 - nodes[index - 1].1
            let dz = nodes[index].2 - nodes[index - 1].2
            length += (dx * dx + dy * dy + dz * dz).squareRoot()
            cumulative.append(length)
        }
        let rel = cumulative.map { length > 0 ? $0 / length : 0 }
        var dir = (1.0, 0.0, 0.0)
        if nodes.count >= 2 {
            let dx = nodes[1].0 - nodes[0].0
            let dy = nodes[1].1 - nodes[0].1
            let dz = nodes[1].2 - nodes[0].2
            let norm = (dx * dx + dy * dy + dz * dz).squareRoot()
            if norm > 0 {
                dir = (dx / norm, dy / norm, dz / norm)
            }
        }
        let nodeText = nodes.map { String(format: "%.6f,%.6f,%.6f", $0.0, $0.1, $0.2) }
            .joined(separator: ";")
        let relText = rel.map { String(format: "%.6f", $0) }.joined(separator: ",")
        return [
            "space=patient",
            "units=mm",
            "nodes=\(nodes.count)",
            String(format: "length=%.6f", length),
            "rel=\(relText)",
            String(format: "transverse=%.1f", defaultTransversePosition),
            String(format: "spacing=%.1f", defaultTransverseSpacingMm),
            "thickness=0",
            "angle=0",
            String(format: "dir=%.6f,%.6f,%.6f", dir.0, dir.1, dir.2),
            "path=\(nodeText)",
        ].joined(separator: "\n")
    }
}
