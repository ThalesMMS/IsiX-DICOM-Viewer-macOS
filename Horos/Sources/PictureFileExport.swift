//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit

/// The picture of a 3D or reconstruction window as a JPEG or a TIFF file: every
/// window that saves one ends here, so that none fails in silence.
@MainActor
enum PictureFileExport {
    enum Format { case jpeg, tiff }

    /// The picture in `format`, a JPEG at 0.9; nil for no picture, for one the
    /// window could not capture, which has nothing in it, and for one that
    /// cannot be encoded.
    static func data(of picture: NSImage?, as format: Format) -> Data? {
        guard let picture, !picture.representations.isEmpty else { return nil }
        let data = switch format {
        case .jpeg:
            NSBitmapImageRep.representationOfImageReps(in: picture.representations, using: .jpeg,
                                                       properties: [.compressionFactor: NSDecimalNumber(value: 0.9)])
        case .tiff: picture.tiffRepresentation
        }
        return data?.isEmpty == false ? data : nil
    }

    /// Writes the file whole or not at all: a failure leaves the file that was
    /// at `url` as it was.
    static func write(_ picture: NSImage?, as format: Format, to url: URL) throws {
        guard let data = data(of: picture, as: format) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        try data.write(to: url, options: .atomic)
    }

    /// What follows the save panel: writes the file and, if `opensFile`, opens
    /// it, or tells the user why it was not written.
    static func save(_ picture: NSImage?, as format: Format, to url: URL, opensFile: Bool) {
        do {
            try write(picture, as: format, to: url)
            if opensFile { NSWorkspace.shared.open(url) }
        } catch {
            NSLog("Export of a picture: %@", error as NSError)
            let reason = NSLocalizedString("Failed to export this file.", comment: "") + "\n\n" + error.localizedDescription
            // The panel can answer from the main queue, which a modal alert would hold.
            onMainRunLoop {
                HorosAlertPanel.run(title: NSLocalizedString("Export", comment: ""), message: reason,
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            }
        }
    }
}
