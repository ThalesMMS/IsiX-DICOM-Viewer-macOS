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

import AppKit
import Foundation
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXImaging
import IsiXDatabase

/// Bind the renderer to the app's bundled converter and PDF service.
enum StructuredReportRenderer {
    /// Writes the XHTML of the report at `source` to `xml` with the bundled
    /// dsr2html, which gets `timeout` seconds in all, and answers whether it is
    /// there, whole: a part of a report can be printed as if it were all of it.
    static func convert(_ source: String, to xml: String, timeout: TimeInterval, cancelled: (() -> Bool)? = nil) -> Bool {
        guard let resources = Bundle.main.resourcePath as NSString? else { return false }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        return StructuredReportConversion.convert(source, to: xml, whenAbsent: DICOMCharacterSet.characterSetWhenAbsent()) { arguments in
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return nil }
            let task = Process()
            task.environment = ["DCMDICTPATH": resources.appendingPathComponent("dicom.dic")]
            task.launchPath = resources.appendingPathComponent("dsr2html")
            task.arguments = arguments
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            guard HorosRunTaskUntilExitCheckingCancellation(task, remaining, cancelled, nil), task.terminationReason == .exit else { return nil }
            return task.terminationStatus
        }
    }

    static func pdf(for source: String?, in folder: String = FileManager.default.tmpDirPath(),
                    timeout: TimeInterval = EncapsulatedDocument.conversionTimeout) -> String? {
        guard let source else { return nil }
        return EncapsulatedDocument.reportPDF(of: source, in: folder) { snapshot, xml in
            guard convert(snapshot, to: xml, timeout: timeout) else {
                NSLog("Structured report conversion failed")
                return false
            }
            guard case .success(true)? = DecompressService.shared?.updateReportPDF(
                atPath: xml, timeout: EncapsulatedDocument.renderingTimeout) else {
                NSLog("Structured report PDF rendering failed")
                return false
            }
            return true
        }
    }
}

/// The objects -loadDICOMWithDCMTK shows without reading pixel data: an
/// encapsulated PDF (its page frameNo), an encapsulated CDA, an image file
/// carried whole in encapsulated pixel data, a structured report (the PDF made
/// of its rendering) and an object of a class that is not an image.
extension DCMPix {
    /// Loads `dcmObject` when it is one of those, with its annotations, and
    /// answers true; false for anything else, and for a structured report whose
    /// rendering could not be made, which is then read as any other object.
    @objc(loadEncapsulatedDocumentOf:)
    public dynamic func loadEncapsulatedDocument(of dcmObject: DCMObject) -> Bool {
        let sopClassUID = self.sopClassUID
        let kind = EncapsulatedDocument.kind(sopClassUID: sopClassUID, pdfStorage: DICOMSOPClass.pdfStorageClassUID(),
                                             cdaStorage: DICOMSOPClass.encapsulatedCDAStorage())
        switch kind {
        case .pdf:
            let data = dcmObject.attributeValue(withName: "EncapsulatedDocument") as? Data
            loadPDFPage(data.flatMap { NSPDFImageRep(data: $0) })
            loadCustomImageAnnotationsPapyLink(-1, dcmLink: dcmObject)
            return true
        case .cda:
            loadCustomImageAnnotationsPapyLink(-1, dcmLink: dcmObject)
            return true
        default:
            break
        }
        // An image file carried whole in encapsulated Pixel Data under a private
        // transfer syntax - a PACS's CCITT G4 TIFF scans. No DICOM codec reads
        // it; the file inside is drawn as any other raster image.
        if loadImageFileWrapped(inPixelDataOf: dcmObject) {
            loadCustomImageAnnotationsPapyLink(-1, dcmLink: dcmObject)
            return true
        }
        if kind == .structuredReport {
            return loadStructuredReport(dcmObject)
        }
        // A dose grid is the radiotherapy object with pictures: its frames are
        // read as any image's, each a plane of the grid.
        if DICOMSOPClass.isRTDose(sopClassUID) && dcmObject.attributeValue(withName: "PixelData") != nil {
            return false
        }
        if DICOMSOPClass.isNonImageStorage(sopClassUID) {
            loadEmptyFrame(dcmObject)
            return true
        }
        return false
    }

    /// Draws page frameNo of `rep` as the image.
    private func loadPDFPage(_ rep: NSPDFImageRep?) {
        rep?.currentPage = horos_frameNo
        let image = NSImage()
        if let rep { image.addRepresentation(rep) }
        getData(from: image)
    }

    /// Loading for display bounds each conversion stage to ten seconds.
    private func loadStructuredReport(_ dcmObject: DCMObject) -> Bool {
        var loaded = false
        if let exception = HorosObjCException.caught({
            let path = StructuredReportRenderer.pdf(for: srcFile, timeout: EncapsulatedDocument.conversionTimeoutOnDisplay)
            let data = path.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
            loadPDFPage(data.flatMap { NSPDFImageRep(data: $0) })
            loadCustomImageAnnotationsPapyLink(-1, dcmLink: dcmObject)
            loaded = true
        }) {
            _N2LogExceptionImpl(exception, true, "-[DCMPix loadDICOMWithDCMTK]")
        }
        return loaded
    }

    /// An object that is not an image: an empty square, which says why.
    private func loadEmptyFrame(_ dcmObject: DCMObject) {
        let side = EncapsulatedDocument.emptyFrameSide
        let pixels = horos_fExternalOwnedImage ?? malloc(side * side * 4)?.assumingMemoryBound(to: Float.self)
        horos_fImage = pixels
        horos_height = side
        horos_width = side
        horos_isRGB = false
        // What was here filled the frame with alternating zeroes and ones: on
        // screen, a picture of vertical stripes. The object is kept and indexed;
        // it just has no picture, and the frame says so instead of inventing one.
        if let pixels { memset(pixels, 0, side * side * 4) }
        missingPixelsReason = MissingPixelsReason.reasonForNonImageStorage(sopClassUID)
        NSLog("---- %@ is not an image storage class (%@); it is shown empty", ((srcFile ?? "") as NSString).lastPathComponent, sopClassUID ?? "(null)")
        loadCustomImageAnnotationsPapyLink(-1, dcmLink: dcmObject)
    }
}
