/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, �version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. �See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. �If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: � OsiriX
 �Copyright (c) OsiriX Team
 �All rights reserved.
 �Distributed under GNU - LGPL
 �
 �See http://www.osirix-viewer.com/copyright.html for details.
 � � This software is distributed WITHOUT ANY WARRANTY; without even
 � � the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 � � PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import CoreGraphics
import CryptoKit
import Foundation

/// The DICOM objects DCMPix shows as a document rather than as pixel data
/// (-[DCMPix loadDICOMWithDCMTK]): an encapsulated PDF or CDA, a structured
/// report rendered to PDF, and an object of a class that is not an image.
public enum EncapsulatedDocument {
    public enum Kind: Equatable {
        /// Encapsulated PDF: a page of the document is the frame.
        case pdf
        /// Encapsulated CDA: nothing is drawn.
        case cda
        /// A structured report, drawn from the PDF made of its rendering.
        case structuredReport
        /// Anything else.
        case other
    }

    /// The SOP class prefix of the structured reports.
    public static let structuredReportPrefix = "1.2.840.10008.5.1.4.1.1.88"

    /// The kind of an object of `sopClassUID`, given the UIDs of the PDF and CDA storage classes.
    public static func kind(sopClassUID: String?, pdfStorage: String?, cdaStorage: String?) -> Kind {
        guard let sopClassUID else { return .other }
        if sopClassUID == pdfStorage { return .pdf }
        if sopClassUID == cdaStorage { return .cda }
        if sopClassUID.hasPrefix(structuredReportPrefix) { return .structuredReport }
        return .other
    }

    /// Render an immutable snapshot. A replacement may retain both the size and
    /// the modification date, and different databases reuse the same filenames.
    public static func reportPDF(of file: String, in folder: String,
                                 render: (_ snapshot: String, _ xml: String) -> Bool) -> String? {
        guard !file.isEmpty, !folder.isEmpty else { return nil }
        let source = URL(fileURLWithPath: file)
        guard let bytes = try? Data(contentsOf: source), !bytes.isEmpty else { return nil }
        var hash = SHA256()
        hash.update(data: Data(source.path.utf8))
        hash.update(data: Data([0]))
        hash.update(data: bytes)
        let key = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let cache = URL(fileURLWithPath: folder).appendingPathComponent("dicomsr_osirix", isDirectory: true)
        let pdf = cache.appendingPathComponent(key).appendingPathExtension("pdf")
        let files = FileManager.default
        if files.fileExists(atPath: pdf.path), isReadablePDF(pdf) { return pdf.path }

        // Each invocation owns its intermediates. Even simultaneous conversions
        // of the same revision can publish only a finished, readable PDF.
        let work = cache.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let snapshot = work.appendingPathComponent("source.dcm")
        let xml = work.appendingPathComponent("report.xml")
        let output = xml.appendingPathExtension("pdf")
        do {
            try files.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: work) }
            try bytes.write(to: snapshot)
            guard render(snapshot.path, xml.path), isReadablePDF(output),
                  try Data(contentsOf: source, options: .mappedIfSafe) == bytes,
                  rename(output.path, pdf.path) == 0 else { return nil }
            return pdf.path
        } catch {
            return nil
        }
    }

    private static func isReadablePDF(_ url: URL) -> Bool {
        guard let document = CGPDFDocument(url as CFURL), document.numberOfPages > 0 else { return false }
        return document.page(at: 1) != nil
    }

    /// The side of the empty square shown for an object that is not an image.
    public static let emptyFrameSide = 128

    /// How long the PDF of a structured report may take to be made, in seconds.
    public static let renderingTimeout: TimeInterval = 10

    /// How long dsr2html may take to write the XML of a structured report, in
    /// seconds, where a command renders the report: an export that gave up on a
    /// slow report would leave it out of what it writes without a word.
    public static let conversionTimeout: TimeInterval = 60

    /// The same wait where the report is loaded as the image to show. The image
    /// view loads the image it shows on the main thread, in the database preview
    /// and in a viewer, where a minute would freeze the interface: the
    /// conversion gets what the PDF stage after it gets.
    public static let conversionTimeoutOnDisplay: TimeInterval = renderingTimeout
}
