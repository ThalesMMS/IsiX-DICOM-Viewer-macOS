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

/// The DICOM files a view writes one after the other as one series, before any
/// of them is imported.
///
/// The series stops at the first file that cannot be written, on a full disk for
/// instance: the files after it would fail the same way, each with its own
/// alert, and those before it would be taken for the whole series. Who exports
/// then asks once what to do with them.
public final class SeriesExportBatch {
    /// The images the series was to have.
    public var total: Int
    /// The files written, in order.
    public private(set) var files: [String] = []
    /// Whether a file could not be written.
    public private(set) var failed = false

    public init(total: Int = 0) { self.total = total }

    /// Takes the file of the next image, nil when none was written. Answers
    /// whether the export goes on.
    @discardableResult public func take(_ file: String?) -> Bool {
        if let file { files.append(file) } else { failed = true }
        return !failed
    }

    /// Deletes the files written: left in the folder of the database, they would
    /// take its space, and be imported when it is rebuilt.
    public func discard() {
        for file in files { try? FileManager.default.removeItem(atPath: file) }
        files = []
    }
}
