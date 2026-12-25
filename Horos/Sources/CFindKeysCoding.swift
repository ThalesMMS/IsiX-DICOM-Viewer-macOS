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
import IsiXDICOMFile
import IsiXDICOMNetwork

/// A C-FIND identifier written from the keys IsiXDICOMNetwork makes
/// (PluginQueryKeys.Key), and the values of a match read back by keyword:
/// the plugin API's C-FIND and the Modality Worklist window ask through it.
///
/// A key of the scheduled procedure step goes in the first item of the
/// Scheduled Procedure Step Sequence, as the Modality Worklist model has it.
/// An empty value asks for the attribute back without matching on it.
enum CFindKeysCoding {
    /// The identifier of `keys`, declared ISO_IR 192 when a filter is not ASCII.
    static func identifier(for keys: [PluginQueryKeys.Key]) throws -> IsiXDCMTKDataset {
        let identifier = IsiXDCMTKDataset()
        let sequence = PluginQueryKeys.scheduledProcedureStepSequence.rawValue
        if PluginQueryKeys.needsUTF8(keys) {
            try identifier.putValue(Data("ISO_IR 192".utf8), forTag: DICOMTag.specificCharacterSet.rawValue)
        }
        for key in keys {
            let value = key.value.isEmpty ? nil : Data(key.value.utf8)
            if key.inScheduledStep {
                try identifier.putValue(value, forTag: key.tag.rawValue, inItemOfSequence: sequence)
            } else if let value {
                try identifier.putValue(value, forTag: key.tag.rawValue)
            } else {
                try identifier.insertEmptyElement(withTag: key.tag.rawValue)
            }
        }
        return identifier
    }

    /// The non-empty values of `keys` in `match`, by keyword, read in the
    /// character sets of its Specific Character Set, switching at each escape
    /// sequence, as the import and the query window read text; a key of the
    /// scheduled step is the first value of its first item.
    static func values(of match: IsiXDCMTKDataset, keys: [PluginQueryKeys.Key]) -> [String: String] {
        let sets = characterSets(of: match)
        let sequence = PluginQueryKeys.scheduledProcedureStepSequence.rawValue
        var values: [String: String] = [:]
        for key in keys {
            let raw = key.inScheduledStep ? match.stringArrayValues(forTag: key.tag.rawValue, inItemsOfSequence: sequence).first
                : match.stringArrayValue(forTag: key.tag.rawValue)
            guard let raw else { continue }
            let declared = raw.contains(0x1B) ? sets.withEscapes : sets.withoutEscapes
            let bytes = key.inScheduledStep ? DICOMTextDecoding.firstValue([UInt8](raw), declaring: declared) : [UInt8](raw)
            let text = DICOMCharacterSet.decoded(bytes, declaring: declared)
            if !text.isEmpty { values[key.keyword] = text }
        }
        return values
    }

    /// What a match's Specific Character Set declares for a value with escape
    /// sequences and for one without, Latin-1 when it names none. An empty first
    /// term is the ASCII that text starts in before an escape sequence. Without
    /// one it is passed over: some nodes that declare \ISO 2022 IR 149 or
    /// \ISO 2022 IR 58 leave the escape sequences out.
    private static func characterSets(of match: IsiXDCMTKDataset) -> (withEscapes: String, withoutEscapes: String) {
        let value = match.stringArrayValue(forTag: DICOMTag.specificCharacterSet.rawValue).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let terms = value.components(separatedBy: "\\").map { $0.trimmingCharacters(in: .whitespaces) }
        let named = terms.filter { !$0.isEmpty }
        if named.isEmpty { return ("ISO_IR 100", "ISO_IR 100") }
        return (terms.joined(separator: "\\"), named.joined(separator: "\\"))
    }
}
