//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation

/// The file, in the ROIs folder of the database, with the ROIs of an image that
/// is not DICOM.
///
/// The ROIs of a DICOM image are in a report of its study. A NIfTI file, a
/// photograph, a PDF or a movie is of a study named after the file, which no
/// report can be filed in.
public enum ImageROIFile {
    /// That of the ROI files the viewer saves, which have the same contents.
    public static let pathExtension = "roi"

    /// The name of the file for the frame, the page or the slice `frame` of an
    /// image; nil without anything that tells the image from another.
    ///
    /// `instanceUID` is taken when the import made it of the name and the folder
    /// of the file (ImportFormats.instanceIdentifier): it stays when a copy takes
    /// the place of a linked file. The other ones come from the name alone, and
    /// the database packs their letters into digits, so that two files can have
    /// one. The image is then the one of its `path`, as the index has it, which
    /// for a file of the data folder stays when that is moved; `number` tells
    /// apart the images of a file of several series that have the same frame.
    public static func name(instanceUID: String?, path: String?, number: Int, frame: Int) -> String? {
        let image: String
        if let instanceUID, instanceUID.hasPrefix("2.25.") {
            image = instanceUID
        } else if let path, !path.isEmpty {
            let digest = SHA256.hash(data: Data(path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
            image = "\(digest)-\(number)"
        } else {
            return nil
        }
        return "\(image)-\(frame).\(pathExtension)"
    }
}
