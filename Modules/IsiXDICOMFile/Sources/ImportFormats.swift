/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, Êversion 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ÊSee the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ÊIf not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: Ê OsiriX
 ÊCopyright (c) OsiriX Team
 ÊAll rights reserved.
 ÊDistributed under GNU - LGPL
 Ê
 ÊSee http://www.osirix-viewer.com/copyright.html for details.
 Ê Ê This software is distributed WITHOUT ANY WARRANTY; without even
 Ê Ê the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 Ê Ê PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import CryptoKit
import Foundation

/// The extensions that decide which reader the import tries on a file that is
/// not DICOM, and the limits it keeps to.
public enum ImportFormats {
    /// What NSImage (and libtiff, for a TIFF) reads, bmp included: it was the
    /// one common raster format missing from the list, so a bitmap could not
    /// be imported at all while a GIF could.
    public static let imageExtensions: Set<String> = ["tiff", "tif", "stk", "png", "jpg", "jpeg", "jp2", "pdf",
                                                      "pct", "gif", "bmp"]
    /// What libtiff opens, its pages counted.
    public static let tiffExtensions: Set<String> = ["tiff", "tif", "stk"]
    /// The movies AVFoundation reads, a frame an image.
    public static let movieExtensions: Set<String> = ["mov", "mpg", "mpeg", "avi"]

    /// Whether a file of this extension is identified by its name: the images,
    /// the movies, and the microscopes' formats.
    public static func isIdentifiedByName(_ pathExtension: String) -> Bool {
        let pathExtension = pathExtension.lowercased()
        return imageExtensions.contains(pathExtension) || movieExtensions.contains(pathExtension) || ["pic", "lsm"].contains(pathExtension)
    }

    /// Whether a shared database takes a file of this extension, which is not
    /// DICOM, from a client: it sends one file at a time, so an image in two
    /// (.hdr and .img) is not among them.
    public static func isTakenFromClient(_ pathExtension: String) -> Bool {
        isIdentifiedByName(pathExtension) || pathExtension.lowercased() == "nii"
    }

    /// The most frames kept of a movie.
    public static let movieFrameLimit = 1200
    /// The most pages kept of a PDF.
    public static let pdfPageLimit = 50

    /// The identifiers of a file that is not DICOM, from the name it arrived
    /// with: the trailing number is the image's, the rest names the series and
    /// the study; without one the name is all four.
    public struct NameIdentifiers: Equatable {
        public let imageID: String
        public let sopUID: String
        public let seriesID: String
        public let studyID: String
    }

    /// The identifiers of `name` (without its extension) for an image or a
    /// movie file read through NSImage or libtiff; `fullName` (with it) when
    /// the name does not end in a number.
    ///
    /// `folderKey` is that of the folder the file came from, and the identifiers
    /// are then of that folder: the 1.jpg of another one is another image, of
    /// another study. A file without one, which the database took in before it
    /// kept them, has the identifiers it had.
    public static func identifiers(ofName name: NSString, fullName: String, folderKey: String? = nil) -> NameIdentifiers {
        if let folderKey {
            let number = FileNameNumbering.trailingNumber(of: name)
            let series = groupIdentifier(number.map { name.substring(to: $0.start) } ?? fullName, folderKey: folderKey)
            return NameIdentifiers(imageID: number?.digits ?? fullName, sopUID: instanceIdentifier(fullName, folderKey: folderKey),
                                   seriesID: series, studyID: series)
        }
        guard let number = FileNameNumbering.trailingNumber(of: name) else {
            return NameIdentifiers(imageID: fullName, sopUID: fullName, seriesID: fullName, studyID: fullName)
        }
        let stem = name.substring(to: number.start)
        return NameIdentifiers(imageID: number.digits, sopUID: stem + number.digits, seriesID: stem, studyID: stem)
    }

    /// The identifier of the study or the series that the files of one folder
    /// have in common by `stem`, what their names share; `stem` without a key.
    /// Never empty with one, for names that are only a number.
    public static func groupIdentifier(_ stem: String, folderKey: String?) -> String {
        guard let folderKey else { return stem }
        return stem.isEmpty ? folderKey : stem + "-" + folderKey
    }

    /// The instance identifier of the file `name` of a folder; `name` without a
    /// key. The database packs an instance UID as digits and dots, and anything
    /// else in it is not read back as it was: this is a UID, 2.25 and a number of
    /// 128 bits, so that the file is found again by a later import.
    public static func instanceIdentifier(_ name: String, folderKey: String?) -> String {
        guard let folderKey else { return name }
        let digest = SHA256.hash(data: Data((folderKey + "/" + name).utf8))
        return "2.25.\(digest.prefix(16).reduce(UInt128(0)) { $0 << 8 | UInt128($1) })"
    }

    /// What the database calls a NIfTI or Analyze volume, and what identifies it.
    ///
    /// The person sees the name the file arrived with: the one it is stored under
    /// is a number that says nothing of whose it is. The identifiers stay made of
    /// the stored name and `pathKey`, the key of where the file is, as those of
    /// the volumes already in a database are: a rebuild finds each again, and two
    /// files of one name are two studies, of two patient IDs once copied in.
    public struct VolumeNames: Equatable, Sendable {
        /// The name of the study and of the series.
        public let title: String
        public let patientName: String
        public let patientID: String
        public let studyID: String
        public let seriesID: String
        /// The instance and the image.
        public let imageID: String

        /// `datasetName` is the one an Analyze header gives, which names the
        /// patient unless it is blank; nil for a NIfTI file, which has none.
        public init(storedName: String, pathKey: String, arrivedAs importedName: String, datasetName: String? = nil) {
            func cleaned(_ name: String) -> String { ImportedText.cleaned(name as NSString).map { $0 as String } ?? name }
            let identity = datasetName ?? cleaned(storedName)
            let isBlank = datasetName?.allSatisfy(\.isWhitespace) ?? true
            title = cleaned(importedName)
            patientName = isBlank ? title : identity
            patientID = identity
            studyID = "\(identity)-\(pathKey)"
            seriesID = "\((storedName as NSString).deletingPathExtension)-\(pathKey)"
            imageID = studyID
        }
    }
}
