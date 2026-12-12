/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)

 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.

 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.

 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.

 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html

 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Cocoa
import IsiXDICOMFile
import IsiXImaging
import IsiXPreferences

/// The DICOM secondary capture of what a view shows, or of the views of
/// several viewers placed as their windows are, that -[DCMView
/// exportDCMCurrentImage:size:views:viewsRect:exportSpacingAndOrigin:]
/// writes: the picture taken with the bars and annotations the capture
/// preferences keep, its thumbnail when one is asked, and what the exporter
/// is told of it. The view gives its pixels and its geometry; the rules of
/// the capture are ViewCaptureRequest's, those of the file
/// SecondaryCaptureExport's.
@MainActor struct ViewSecondaryCapture {
    let view: DCMView

    /// Writes the capture through `exportDCM`: ["file": path], or an empty
    /// dictionary when no file was written. `size`, when not 0, asks for a
    /// square thumbnail of that side of the centre of the picture.
    func write(through exportDCM: DICOMExport?, size: Int32, views: [Any]?, viewsRect: [Any]?,
               exportSpacingAndOrigin: Bool) -> [AnyHashable: Any] {
        var f: String?
        var o = [Float](repeating: 0, count: 9)
        var imOrigin = [Float](repeating: 0, count: 3), imSpacing = [Float](repeating: 0, count: 2)
        var width = 0, height = 0, spp = 0, bpp = 0

        let preferences = PreferencesSource.process.preferences
        let annotCopy = preferences[ViewerPreferences.annotations]
        let clutBarsCopy = preferences[ViewerPreferences.clutBars]
        let bars = ViewCaptureRequest.secondaryCaptureBars(
            keepsCLUTBars: preferences[SeriesExportSettings.keepsCLUTBarsForSecondaryCapture],
            current: clutBarsCopy, hidden: Int(barHide))
        DCMView.setCLUTBARS(Int32(truncatingIfNeeded: bars), annotations: Int32(annotGraphics))

        let request = ViewCaptureRequest.secondaryCapture
        let viewCount = views?.count ?? 0
        let assembled = ViewCaptureRequest.assemblesViews(viewCount: viewCount, rectCount: viewsRect?.count ?? 0)
        var data: UnsafeMutablePointer<UInt8>?
        if assembled {
            data = view.getRawPixelsWidth(&width, height: &height, spp: &spp, bpp: &bpp,
                                          screenCapture: request.screenCapture, force8bits: request.force8bits,
                                          removeGraphical: request.removeGraphical, squarePixels: request.squarePixels,
                                          allTiles: request.allTiles, allowSmartCropping: request.allowSmartCropping,
                                          origin: &imOrigin, spacing: &imSpacing, offset: nil, isSigned: nil,
                                          views: views, viewsRect: viewsRect)
        } else {
            data = view.getRawPixelsViewWidth(&width, height: &height, spp: &spp, bpp: &bpp,
                                              screenCapture: request.screenCapture, force8bits: request.force8bits,
                                              removeGraphical: request.removeGraphical,
                                              squarePixels: request.squarePixels,
                                              allowSmartCropping: request.allowSmartCropping,
                                              origin: &imOrigin, spacing: &imSpacing, offset: nil, isSigned: nil)
        }

        if var pixels = data {
            switch ViewCaptureRequest.thumbnail(size: size, samplesPerPixel: spp) {
            case .asCaptured:
                break
            case .notResized:
                NSLog("********* spp != 3 I'll NOT resize")
            case .square(let side):
                let geometry = ViewCaptureRequest.thumbnailGeometry(width: width, height: height, size: size)
                if let thumbnail = Self.thumbnail(pixels, width: width, height: height, size: side, zeroed: true) {
                    free(pixels)
                    pixels = thumbnail
                    width = side
                    height = side

                    // The spacing and origin of the thumbnail: the centre of
                    // its first pixel, which is 1 / rescale of the capture's.
                    PlanePictureOrigin.firstPixelCentre(of: view, corner: geometry.origin, pixel: 1 / CGFloat(geometry.rescale), into: &imOrigin)
                    imSpacing[0] /= geometry.rescale
                    imSpacing[1] /= geometry.rescale
                }
            }

            exportDCM?.setSourceFile(view.imageObj()?.completePath())

            // The exporter may have written another image before (a view of
            // a 3D window shares one with its volume rendering): what this
            // picture does not give is not left from that one. Several views
            // side by side lie in no plane: no slice, orientation or position.
            exportDCM?.clearGeometry()
            if !assembled {
                var thickness: Float = 0, location: Float = 0
                view.getThickSlabThickness(&thickness, location: &location)
                exportDCM?.setSliceThickness(Double(thickness))
                exportDCM?.setSlicePosition(location)

                view.orientationCorrected(toView: &o)
                exportDCM?.setOrientation(&o)
            }

            if ViewCaptureRequest.writesSpacingAndOrigin(asked: exportSpacingAndOrigin) {
                if !assembled {
                    SyncedSlab(shownIn: view).moveToCentre(&imOrigin, from: view.curDCM)
                    exportDCM?.setPosition(&imOrigin)
                }
                exportDCM?.setPixelSpacing(imSpacing[0], imSpacing[1])
            }
            exportDCM?.setPixelData(pixels, samplesPerPixel: Int32(truncatingIfNeeded: spp),
                                    bitsPerSample: Int32(truncatingIfNeeded: bpp), width: width, height: height)
            exportDCM?.setModalityAsSource(false)
            // The picture shows the view's image flipped and turned as the
            // view does, and the letters of Patient Orientation go with it.
            exportDCM?.pixelTransform = assembled ? .reformatted
                : Self.pixelTransform(of: view, screenCapture: request.screenCapture)

            f = exportDCM?.writeDCMFile(nil, withExportDCM: view.dcmExportPlugin)
            if f == nil {
                HorosAlertPanel.runCritical(title: NSLocalizedString("Error", comment: ""),
                                            message: NSLocalizedString("Error during the creation of the DICOM File!", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""),
                                            alternateButton: nil, otherButton: nil)
            }

            free(pixels)
        }

        DCMView.setCLUTBARS(Int32(truncatingIfNeeded: clutBarsCopy), annotations: Int32(truncatingIfNeeded: annotCopy))

        guard let f else { return [:] }
        return ["file": f]
    }

    /// How the pixels `view` exports stand to the image the view gives as
    /// their source (its `imageObj()`, the file the export writes over):
    /// flipped and turned as the view shows them. A thick slab, and in a
    /// picture of the screen a fusion, hold other values on that image's
    /// grid. A view of a 3D window (MPR, CPR) shows a plane reformatted from
    /// the volume, whose source is one of the slices it was made from. The
    /// views of the other windows (a 2D viewer, the orthogonal reslices, a
    /// picture made of a database image) show the image of their DCMPix, on
    /// its plane: the export tells a reslice by that plane.
    static func pixelTransform(of view: DCMView, screenCapture: Bool) -> SecondaryCaptureExport.PixelTransform {
        let content: SecondaryCaptureExport.PixelTransform.Content
        if view.windowController() as? Window3DController != nil {
            content = .ownPlane
        } else if (view.curDCM?.stack ?? 1) > 1 || (screenCapture && view.blending != nil) {
            content = .derivedImage
        } else {
            content = .sourceImage
        }
        return SecondaryCaptureExport.PixelTransform(xFlipped: view.xFlipped, yFlipped: view.yFlipped,
                                                     rotation: view.rotation, showing: content)
    }

    /// The `size` × `size` thumbnail of the centre of an RGB capture, in a
    /// new buffer, or nil when it cannot be allocated.
    static func thumbnail(_ data: UnsafeMutablePointer<UInt8>, width: Int, height: Int, size: Int,
                          zeroed: Bool) -> UnsafeMutablePointer<UInt8>? {
        let spp = 3
        let square = CaptureRaster.centredSquare(width: width, height: height)
        let crop = data + spp * square.x + spp * square.y * width
        guard let dest = zeroed ? calloc(size * size * spp, 1) : malloc(size * size * spp) else { return nil }
        CaptureRaster.scaleRGB(crop, width: square.side, height: square.side, sourceRowBytes: width * spp,
                               into: dest, destinationWidth: size, destinationHeight: size)
        return dest.assumingMemoryBound(to: UInt8.self)
    }
}
