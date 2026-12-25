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

/// A text exported to a file the person chose in a panel, which closed before
/// it is written: a list of studies, or the metadata of a file.
enum ExportedTextFile {
    /// Writes the whole text or nothing: when it cannot be, the file that was
    /// there stays as it was, and an alert with `title` says why.
    @MainActor static func write(_ text: String, to url: URL?, title: String) {
        guard let url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            HorosAlertPanel.run(title: title, message: error.localizedDescription, defaultButton: nil, alternateButton: nil, otherButton: nil)
        }
    }
}
