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
import IsiXDICOMDataset
import IsiXDICOMFile

/// The question about what the fields chosen for an anonymization leave of the
/// patient, asked before the copies are written.
///
/// The anonymizer replaces the fields chosen and no other. A unified or merged
/// study has its former names and IDs in fields of its files the sheet does not
/// list, and a comment is in them too: whoever replaces the name and the ID is
/// told of those, and may have them blank in the copies as well. Which they
/// are is SelectedFieldAnonymization's.
@MainActor enum AnonymizationIdentityLeft {

    /// The fields to replace, as the anonymizer takes them (the tag, and the
    /// value unless it is left blank): `tags`, those chosen, and the ones the
    /// user answers to blank with them. Nil when the user cancels.
    ///
    /// - Parameter images: the database object of each file, in step with
    ///   `paths`, or none: one file of each series is read, and each file of
    ///   no known series.
    static func confirm(_ tags: NSArray?, paths: [String], images: [DicomImage?]) -> NSArray? {
        let chosen = tags as? [Any] ?? []
        let selected = Set(chosen.compactMap { (($0 as? NSArray)?.firstObject as? DICOMAttributeTag).map { UInt32(truncatingIfNeeded: $0.longValue) } })
        var series = Set<ObjectIdentifier>()
        var left = Set<UInt32>()
        for (index, path) in paths.enumerated() {
            if index < images.count, let own = images[index]?.series, !series.insert(ObjectIdentifier(own)).inserted { continue }
            left.formUnion(fieldsLeft(by: selected, inFileAt: path))
        }
        guard !left.isEmpty else { return chosen as NSArray }

        let fields = SelectedFieldAnonymization.identityTagsBesideThePatient.filter(left.contains)
            .map { DICOMAttributeTag(group: Int32($0 >> 16), element: Int32($0 & 0xffff)) }
        // As the sheet names them.
        let names = fields.map { "\($0.name.map { "\($0) " } ?? "")(\($0.stringValue ?? ""))" }.joined(separator: "\n")
        switch HorosAlertPanel.run(title: NSLocalizedString("Make these fields blank too?", comment: "Anonymization: title of the question about fields that were not chosen"),
                                   message: String(format: NSLocalizedString("The files have other fields that may identify the patient, and that were not chosen:\n\n%@\n\nThe names and IDs a patient had before a unification, and the comments of studies and series, are kept in them.", comment: "Anonymization: the names of the fields, one in each line"), names),
                                   defaultButton: NSLocalizedString("Make Blank", comment: "Anonymization: the fields listed are blank in the copies"),
                                   alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: NSLocalizedString("Keep", comment: "")) {
        case HorosAlertPanel.defaultResponse: return (chosen + fields.map { [$0] }) as NSArray
        case HorosAlertPanel.otherResponse: return chosen as NSArray
        default: return nil
        }
    }

    /// Those of the file at `path`; none when it cannot be read, which the
    /// anonymization tells.
    private static func fieldsLeft(by selected: Set<UInt32>, inFileAt path: String) -> [UInt32] {
        var left: [UInt32] = []
        if let raised = HorosObjCException.caught({
            // Not read when nothing would be asked of it.
            guard !SelectedFieldAnonymization.identityLeft(selected: selected, isFilled: { _ in true }).isEmpty,
                  let file = DCMObject.object(contentsOfFile: path, decodingPixelData: false, lastGroup: 0x0032) else { return }
            left = SelectedFieldAnonymization.identityLeft(selected: selected) { tag in
                switch file.attribute(for: DICOMAttributeTag(group: Int32(tag >> 16), element: Int32(tag & 0xffff))) as DCMAttribute? {
                case nil: false
                case let sequence as DCMSequenceAttribute: sequence.sequenceItems.count > 0
                case let attribute?: attribute.values?.contains { "\($0)".contains { !$0.isWhitespace && $0 != "\0" } } ?? false
                }
            }
        }) {
            NSLog("The fields of a file to anonymize were not read: %@", raised)
        }
        return left
    }
}
