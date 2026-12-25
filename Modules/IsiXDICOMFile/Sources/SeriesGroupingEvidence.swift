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
import IsiXImaging

/// Verify an import decision against its persisted identifier. Neither
/// current preferences nor differences between two headers alone can
/// establish why the importer separated them. Only rule names leave here.
public struct SeriesGroupingEvidence: Sendable {
    public enum Rule: CaseIterable, Sendable {
        case localizer, number, cardiac, imageType, description, sopClass, echo, multiframe
    }

    private let uid: String
    private let key: String
    private let fields: [Rule: String]

    public func difference(from other: Self) -> Rule? {
        guard uid == other.uid, key != other.key else { return nil }
        return Rule.allCases.first { fields[$0] != other.fields[$0] }
    }

    public init?(header: DICOMAttributeSource, uid: String, key: String) {
        func text(_ tag: String) -> String? {
            let value = header.attributeValue(forKey: tag)
            return value as? String ?? (value as? NSNumber)?.stringValue
        }
        guard !uid.isEmpty, !key.isEmpty, text("0020,000E") == uid else { return nil }
        self.uid = uid
        self.key = key
        if key == "LOCALIZER" {
            fields = [.localizer: key]
            return
        }

        var rule = DICOMImportRules.SeriesGrouping()
        rule.seriesInstanceUID = uid
        rule.seriesNumber = text("0020,0011") ?? "0"
        rule.modality = text("0008,0060") ?? "OT"
        rule.cardiacTime = DICOMImportRules.cardiacTime(scanOptions: Array((text("0018,0022") ?? "").utf8))
        rule.imageType = header.attributeArray(forKey: "0008,0008")?.dropFirst(2).first as? String
        rule.seriesDescription = text("0008,103E") ?? text("0040,0254") ?? text("0018,1400") ?? "unnamed"
        rule.echoTime = text("0018,0081")
        let sopClass = text("0008,0016")
        let frames = Int(text("0028,0008") ?? "1") ?? 0
        guard frames > 0 else { return nil }
        var base = key
        var components = [Rule: String]()
        if frames > 1 {
            guard let suffix = Self.multiframeSuffix(key: key, frames: frames, sopClass: sopClass,
                    instance: text("0020,0013"), sop: text("0008,0018"),
                    columns: text("0028,0011"), rows: text("0028,0010")) else { return nil }
            components[.multiframe] = suffix
            base = String(key.dropLast(suffix.count))
        }

        // Preferences can change between import and reopening. Keep only
        // decisions that reproduce the complete stored grouping exactly.
        var match: [Rule: String]?
        for mask in 0..<16 {
            if mask & 1 != 0 && rule.cardiacTime == -1 { continue }
            if mask & 4 != 0 && sopClass == nil { continue }
            if mask & 8 != 0 && rule.echoTime == nil { continue }
            rule.separateCardiac4D = mask & 1 != 0
            rule.useSeriesDescription = mask & 2 != 0
            rule.hiddenSOPClassUID = mask & 4 != 0 ? sopClass : nil
            rule.splitMultiEchoMR = mask & 8 != 0
            var candidate = components
            let rebuilt = rule.identifier { candidate[$0] = $1 }
            guard rebuilt == base else { continue }
            if let match, match != candidate { return nil }
            match = candidate
        }
        guard let match else { return nil }
        fields = match
    }

    private static func multiframeSuffix(key: String, frames: Int, sopClass: String?,
                                         instance: String?, sop: String?, columns: String?, rows: String?) -> String? {
        if let sop, !sop.isEmpty, let instance, let number = Int32(instance), number < 99999 {
            let suffix = DICOMImportRules.formerMultiframeSeriesKey(grouping: "",
                imageID: DICOMImportRules.imageIdentifier(instanceNumber: number), sopInstanceUID: sop)
            if key.hasSuffix(suffix) { return suffix }
        }
        guard let sopClass, DICOMImportRules.volumeMultiframeSOPClasses.contains(sopClass),
              let columns, let width = Int(columns), width > 0,
              let rows, let height = Int(rows), height > 0 else { return nil }
        let hash = key.suffix(16)
        guard hash.utf8.count == 16, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        let suffix = "-volume-\(width)x\(height)x\(frames)-\(hash)"
        return key.hasSuffix(suffix) ? suffix : nil
    }
}
