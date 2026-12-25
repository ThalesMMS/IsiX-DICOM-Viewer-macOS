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
    /// square thumbnail of that side of the centre of the picture; with
    /// `holdingImage`, for a picture of that longer side with the whole of the
    /// image the view shows, which the square cuts when it is wide. The user is
    /// told of a file that could not be written, unless `reportsFailure` is
    /// false: an export of many images tells it once.
    func write(through exportDCM: DICOMExport?, size: Int32, views: [Any]?, viewsRect: [Any]?,
               exportSpacingAndOrigin: Bool, holdingImage: Bool = false, reportsFailure: Bool = true) -> [AnyHashable: Any] {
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
            case .square:
                let geometry = ViewCaptureRequest.thumbnailGeometry(width: width, height: height, size: size,
                                                                    holding: holdingImage ? view.smartCrop() : nil)
                if let thumbnail = Self.thumbnail(pixels, width: width, geometry: geometry, zeroed: true) {
                    free(pixels)
                    pixels = thumbnail
                    width = geometry.width
                    height = geometry.height

                    // The spacing and origin of the thumbnail: the centre of
                    // its first pixel, which is 1 / rescale of the capture's.
                    PlanePictureOrigin.firstPixelCentre(of: view, corner: geometry.origin, pixel: 1 / CGFloat(geometry.rescale), into: &imOrigin)
                    imSpacing[0] /= geometry.rescale
                    imSpacing[1] /= geometry.rescale
                }
            }

            exportDCM?.setSource(of: Self.sourceImage(of: view))
            exportDCM?.anatomyFrame = view.curDCM?.frameNo

            // The exporter may have written another image before (a view of
            // a 3D window shares one with its volume rendering): what this
            // picture does not give is not left from that one. Several views
            // side by side lie in no plane: no slice, orientation or position.
            exportDCM?.clearGeometry()
            if !assembled {
                let plane = SyncedSlab.place(&imOrigin, of: view)
                exportDCM?.setSliceThickness(plane.thickness)
                exportDCM?.setSlicePosition(plane.location)

                view.orientationCorrected(toView: &o)
                exportDCM?.setOrientation(&o)
            }

            if ViewCaptureRequest.writesSpacingAndOrigin(asked: exportSpacingAndOrigin) {
                if !assembled { exportDCM?.setPosition(&imOrigin) }
                exportDCM?.setPixelSpacing(imSpacing[0], imSpacing[1])
            }
            exportDCM?.setPixelData(pixels, samplesPerPixel: Int32(truncatingIfNeeded: spp),
                                    bitsPerSample: Int32(truncatingIfNeeded: bpp), width: width, height: height)
            exportDCM?.setModalityAsSource(false)
            // The picture shows the view's image flipped and turned as the
            // view does, and the letters of Patient Orientation go with it.
            exportDCM?.pixelTransform = assembled ? .reformatted
                : Self.pixelTransform(of: view, screenCapture: request.screenCapture, samplesPerPixel: spp)
            exportDCM?.shownUltrasound = assembled ? nil : Self.shownUltrasound(in: view)

            f = exportDCM?.writeDCMFile(nil, withExportDCM: view.dcmExportPlugin)
            free(pixels)
        }

        DCMView.setCLUTBARS(Int32(truncatingIfNeeded: clutBarsCopy), annotations: Int32(truncatingIfNeeded: annotCopy))

        guard let f else {
            if reportsFailure { Self.reportFailure() }
            return [:]
        }
        return ["file": f]
    }

    /// Where the views of `viewers` go in the one picture of them all, as
    /// -getRawPixelsWidth:…views:viewsRect: takes them: with `tiled`, the whole
    /// grid of a viewer that shows several images, whose lower left corner is
    /// that of the first image of its last row.
    static func places(of viewers: [ViewerController], tiled: Bool) -> [Any] {
        ViewCaptureRequest.capturedRects(viewers.map { viewer in
            let grid = ViewCaptureRequest.TileGrid(columns: Int(viewer.seriesView()?.imageColumns() ?? 0),
                                                   rows: Int(viewer.seriesView()?.imageRows() ?? 0))
            var view = viewer.imageView()
            if tiled, let images = viewer.seriesView()?.imageViews(), (0..<images.count).contains(grid.index(column: 0, row: grid.rows - 1)) {
                view = images[grid.index(column: 0, row: grid.rows - 1)] as? DCMView
            }
            let bounds = view?.bounds ?? .zero
            let inWindow = NSRect(origin: view?.convert(bounds.origin, to: nil) ?? .zero, size: .zero)
            return ViewCaptureRequest.ScreenView(
                bounds: bounds, origin: viewer.window?.convertToScreen(inWindow).origin ?? .zero, tiles: tiled ? grid : nil,
                backingScale: viewer.window?.backingScaleFactor ?? 0)
        }).map { NSValue(rect: $0) }
    }

    static func reportFailure() {
        HorosAlertPanel.runCritical(title: NSLocalizedString("Error", comment: ""),
                                    message: NSLocalizedString("Error during the creation of the DICOM File!", comment: ""),
                                    defaultButton: NSLocalizedString("OK", comment: ""),
                                    alternateButton: nil, otherButton: nil)
    }

    /// The image whose file a capture of `view` is written over, which gives it
    /// the times of its acquisition: the one the view shows. A plane of the 3D
    /// MPR or of the curved MPR keeps the last slice of the first phase, as its
    /// window was opened with; it is cut through the phase shown, whose last
    /// slice is taken.
    static func sourceImage(of view: DCMView) -> DicomImage? {
        let window = view.windowController() as? Window3DController
        let cutsPhases = window is MPRController || window is CPRController
        let slice = cutsPhases ? window?.pixList()?.lastObject as? DCMPix : nil
        return slice?.imageObj() ?? view.imageObj()
    }

    /// How the pixels `view` exports stand to the image the view gives as
    /// their source (`sourceImage(of:)`, the file the export writes over):
    /// flipped and turned as the view shows them. A thick slab, and in a
    /// picture of the screen a fusion, hold other values on that image's
    /// grid. A view of a 3D window (MPR, CPR) shows a plane reformatted from
    /// the volume, whose source is one of the slices it was made from. The
    /// views of the other windows (a 2D viewer, the orthogonal reslices, a
    /// picture made of a database image) show the image of their DCMPix, on
    /// its plane: the export tells a reslice by that plane.
    ///
    /// A picture of the screen in colour (`samplesPerPixel` 3) is at the zoom
    /// and the pan of the view, and has the size of its frame, which can be
    /// that of the image: what the source places in its rows and columns (the
    /// calibrated regions of an ultrasound image, the shutter, the overlay
    /// planes) does not lie there in the picture. A capture in 16 bits is
    /// rendered at the image's own size.
    ///
    /// The view knows its own flips and turn only: its image says those done to
    /// the pixels of the series, and the Patient Orientation it has since.
    static func pixelTransform(of view: DCMView, screenCapture: Bool, samplesPerPixel: Int) -> SecondaryCaptureExport.PixelTransform {
        let movedPicture = screenCapture && samplesPerPixel == 3 && (view.scaleValue != 1 || view.origin != .zero)
        let content: SecondaryCaptureExport.PixelTransform.Content
        if view.windowController() as? Window3DController != nil {
            content = .ownPlane
        } else if (view.curDCM?.stack ?? 1) > 1 || (screenCapture && view.blending != nil) || movedPicture {
            content = .derivedImage
        } else {
            content = .sourceImage
        }
        var transform = SecondaryCaptureExport.PixelTransform(xFlipped: view.xFlipped, yFlipped: view.yFlipped,
                                                              rotation: view.rotation, showing: content)
        transform.shownPatientOrientation = view.curDCM?.patientOrientation
        transform.showsImage(movedBy: view.curDCM?.seriesMoves ?? [])
        return transform
    }

    /// The ultrasound image `view` shows, with its regions as the user may have
    /// calibrated them: the export places them in the picture by the position,
    /// the orientation and the spacing it is given with it. Nil for another
    /// image, and in a 3D window, whose planes are not that image. Once the
    /// series was mirrored or turned in its pixels, its regions went with them:
    /// they are given as the file has them, for an export in its place, and
    /// without a place in this plane, where they do not lie so.
    static func shownUltrasound(in view: DCMView) -> SecondaryCaptureExport.UltrasoundPlane? {
        guard let pix = view.curDCM, pix.hasUSRegions(), !(view.windowController() is Window3DController) else { return nil }
        var series = SecondaryCaptureExport.PixelTransform.identity
        series.showsImage(movedBy: pix.seriesMoves)
        var o = [Double](repeating: 0, count: 9)
        pix.orientationDouble(&o)
        return SecondaryCaptureExport.UltrasoundPlane(
            origin: SIMD3(pix.originX, pix.originY, pix.originZ), row: SIMD3(o[0], o[1], o[2]), column: SIMD3(o[3], o[4], o[5]),
            spacingX: series.isIdentity ? pix.pixelSpacingX : 0, spacingY: series.isIdentity ? pix.pixelSpacingY : 0,
            regions: (pix.usRegions ?? []).compactMap {
                ($0 as? USRegion)?.values.turnedBack(from: pix.seriesMoves, width: pix.pwidth, height: pix.pheight)
            })
    }

    /// The `size` × `size` thumbnail of the centre of an RGB capture, in a
    /// new buffer, or nil when it cannot be allocated.
    static func thumbnail(_ data: UnsafeMutablePointer<UInt8>, width: Int, height: Int, size: Int,
                          zeroed: Bool) -> UnsafeMutablePointer<UInt8>? {
        thumbnail(data, width: width, geometry: ViewCaptureRequest.thumbnailGeometry(width: width, height: height, size: Int32(size)),
                  zeroed: zeroed)
    }

    /// The picture `geometry` makes of an RGB capture `width` pixels wide, in
    /// a new buffer, or nil when it cannot be allocated.
    private static func thumbnail(_ data: UnsafeMutablePointer<UInt8>, width: Int, geometry: ViewCaptureRequest.ThumbnailGeometry,
                                  zeroed: Bool) -> UnsafeMutablePointer<UInt8>? {
        let spp = 3
        let part = data + spp * (geometry.columns.lowerBound + geometry.rows.lowerBound * width)
        let bytes = geometry.width * geometry.height * spp
        guard let dest = zeroed ? calloc(bytes, 1) : malloc(bytes) else { return nil }
        CaptureRaster.scaleRGB(part, width: geometry.columns.count, height: geometry.rows.count, sourceRowBytes: width * spp,
                               into: dest, destinationWidth: geometry.width, destinationHeight: geometry.height)
        return dest.assumingMemoryBound(to: UInt8.self)
    }
}

extension DICOMExport {
    /// Says the unit of the values of the next write, samples of the images
    /// `shown`: that of a calculated image where it has one, and none when
    /// they differ. It is written as a Rescale Type, which SUV have none of:
    /// `valuesAreSUV` says those.
    @nonobjc final func setUnit(of shown: [DCMPix?]) {
        let units = shown.map { $0?.calculatedUnit ?? $0?.rescaleType }
        valueUnit = units.allSatisfy { $0 == units.first } ? units.first ?? nil : ""
        valuesAreCalculated = shown.contains { $0?.calculatedUnit != nil }
    }
}
