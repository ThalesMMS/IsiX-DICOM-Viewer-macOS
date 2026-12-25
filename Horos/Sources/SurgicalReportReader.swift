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

/// Reads a surgical procedure report through the DCMTK adapter: the metadata
/// editor, the anonymizer and other systems write its sequences with undefined
/// lengths, and may write it without value representations.
enum SurgicalReportReader {
    /// What the file at `path` says; nil when it is not a DICOM file.
    static func content(ofFile path: String) -> SurgicalReportContent? {
        guard let dataset = (try? IsiXDCMTKFile.file(atPath: path))?.dataset else { return nil }
        let characterSet = trimmed(String(decoding: bytes(of: 0x0008_0005, in: dataset), as: UTF8.self))
        func text(_ tag: UInt32) -> String {
            let value = bytes(of: tag, in: dataset)
            // The first reports are in UTF-8 and do not say so.
            if characterSet.isEmpty, let plain = String(bytes: value, encoding: .utf8) { return trimmed(plain) }
            return trimmed(DICOMCharacterSet.decoded(value, declaring: characterSet))
        }
        var content = SurgicalReportContent()
        content.sopClassUID = text(0x0008_0016)
        content.sopInstanceUID = text(0x0008_0018)
        content.modality = text(0x0008_0060)
        content.seriesDescription = text(0x0008_103E)
        content.patientName = text(0x0010_0010)
        content.patientID = text(0x0010_0020)
        content.patientBirthDate = text(0x0010_0030)
        content.studyInstanceUID = text(0x0020_000D)
        content.seriesInstanceUID = text(0x0020_000E)
        var index = 0
        while let item = dataset.item(at: index, ofSequence: 0x0040_A730) {
            index += 1
            guard let concept = item.item(at: 0, ofSequence: 0x0040_A043),
                  trimmed(String(decoding: bytes(of: 0x0008_0100, in: concept), as: UTF8.self)) == SurgicalReportContent.recordCode else { continue }
            let record = bytes(of: 0x0040_A160, in: item)
            content.recordJSON = trimmed(String(bytes: record, encoding: .utf8) ?? DICOMCharacterSet.decoded(record, declaring: characterSet))
            break
        }
        return content
    }

    private static func bytes(of tag: UInt32, in item: IsiXDCMTKItem) -> [UInt8] {
        guard let text = item.string(forTag: tag) else { return [] }
        return UnsafeBufferPointer(start: text, count: strlen(text)).map { UInt8(bitPattern: $0) }
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
    }
}
