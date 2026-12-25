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
import IsiXDatabase

/// A DICOM file whose bytes after the dataset's Pixel Data do not parse - a block of
/// zeros, or part of another file written past the image - is intact up to the end of
/// Pixel Data. DCMTK refuses the whole file, so the import sent it to NOT READABLE and
/// a PACS holding one may be unable to send it, leaving the study incomplete.
@objc(HorosTrailingDataRepair)
public final class DICOMTrailingDataRepair: NSObject {
    /// The length of the file up to the end of its dataset's Pixel Data, when more bytes
    /// follow; nil when nothing follows, there is no Pixel Data, or Pixel Data is not
    /// complete - a truncated image is not repaired.
    @objc(intactLengthOfFileAtPath:)
    public static func intactLength(ofFileAt path: String) -> NSNumber? {
        guard let end = intactLength(of: DICOMTriageFile(path: path)) else { return nil }
        return NSNumber(value: end)
    }

    private static func intactLength(of file: DICOMTriageFile) -> Int? {
        guard let end = file.parsed?.pixelDataEnd, let reader = file.reader, end < reader.count else { return nil }
        return end
    }

    /// Writes the intact part of `path` to `destination`, which must not exist. Returns
    /// the number of bytes left out, or -1 when the file is not one this repairs or the
    /// copy could not be written. `path` itself is only read.
    @objc(writeIntactCopyOfFileAtPath:toPath:)
    public static func writeIntactCopy(ofFileAt path: String, to destination: String) -> Int64 {
        let file = DICOMTriageFile(path: path)
        guard let end = intactLength(of: file), let reader = file.reader else { return -1 }
        let temporary = URL(fileURLWithPath: destination).deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).part").path
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return -1 }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            var offset = 0
            while offset < end {
                let bytes = try reader.bytes(at: offset, count: min(end - offset, 1024 * 1024))
                try output.write(contentsOf: bytes)
                offset += bytes.count
            }
            try output.close()
            guard reader.sizeUnchanged, VolumeRename.system.withoutReplacing(temporary, destination) == 0 else {
                try? FileManager.default.removeItem(atPath: temporary)
                return -1
            }
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(atPath: temporary)
            return -1
        }
        return Int64(reader.count - end)
    }
}
