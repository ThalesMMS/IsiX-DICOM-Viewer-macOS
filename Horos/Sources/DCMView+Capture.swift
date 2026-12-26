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
import IsiXImaging
import IsiXPreferences

// The capture, export and print block of DCMView is implemented in Swift: an
// extension of DCMView, with the same selectors. The view gathers what only it
// knows (what it draws, its geometry, its pixels, the windows of the other
// viewers, the database objects); ViewSecondaryCapture writes the DICOM file
// of a capture through the view's exporter; the rules of a
// capture (its tiles, its cropping, the form of its samples, its square pixels,
// its thumbnail, the placing of several viewers) are ViewCaptureRequest's and
// the buffer arithmetic CaptureRaster's, in IsiXImaging. Every buffer returned
// is allocated with malloc or calloc: the callers free() it.

/// The object a DCMView hands to DICOMExport when it writes a file: a hook,
/// kept for its selectors, through which plugins once finished the written
/// dataset and named the exported series. It does nothing by itself.
@objc(DCMExportPlugin)
public class DCMExportPlugin: NSObject {

    @objc(finalize:withSourceObject:)
    public func finalize(_ dcmDst: Any?, withSourceObject dcmObject: Any?) {
    }

    @objc(seriesName)
    public func seriesName() -> String? {
        return nil
    }
}

/// A capture is positioned at the centre of its first pixel, including
/// when the renderer specifies the origin at the corner of that pixel.
private func writeCaptureOrigin(of dcm: DCMPix, to origin: UnsafeMutablePointer<Float>) {
    if dcm.originIsFirstPixelCentre {
        origin[0] = Float(dcm.originX)
        origin[1] = Float(dcm.originY)
        origin[2] = Float(dcm.originZ)
    } else {
        dcm.convertX(0.5, pixY: 0.5, toDICOMCoords: origin, pixelCenter: false)
    }
}

extension DCMView {

    // MARK: - Raw pixels

    @objc(getRawPixels::::::)
    public dynamic func getRawPixels(_ width: UnsafeMutablePointer<Int>!, _ height: UnsafeMutablePointer<Int>!,
                                     _ spp: UnsafeMutablePointer<Int>!, _ bpp: UnsafeMutablePointer<Int>!,
                                     _ screenCapture: Bool, _ force8bits: Bool) -> UnsafeMutablePointer<UInt8>! {
        let request = ViewCaptureRequest.rawPixels(
            screenCapture: screenCapture, force8bits: force8bits,
            includeAllTiledViews: PreferencesSource.process.preferences[ViewerPreferences.includeAllTiledViews])
        return self.getRawPixelsWidth(width, height: height, spp: spp, bpp: bpp, screenCapture: request.screenCapture,
                                      force8bits: request.force8bits, removeGraphical: request.removeGraphical,
                                      squarePixels: request.squarePixels, allTiles: request.allTiles,
                                      allowSmartCropping: request.allowSmartCropping, origin: nil, spacing: nil)
    }

    @objc(getRawPixelsWidth:height:spp:bpp:screenCapture:force8bits:removeGraphical:squarePixels:allTiles:allowSmartCropping:origin:spacing:)
    public dynamic func getRawPixelsWidth(_ width: UnsafeMutablePointer<Int>!, height: UnsafeMutablePointer<Int>!,
                                          spp: UnsafeMutablePointer<Int>!, bpp: UnsafeMutablePointer<Int>!,
                                          screenCapture: Bool, force8bits: Bool, removeGraphical: Bool,
                                          squarePixels: Bool, allTiles: Bool, allowSmartCropping: Bool,
                                          origin imOrigin: UnsafeMutablePointer<Float>!,
                                          spacing imSpacing: UnsafeMutablePointer<Float>!) -> UnsafeMutablePointer<UInt8>! {
        return self.getRawPixelsWidth(width, height: height, spp: spp, bpp: bpp, screenCapture: screenCapture,
                                      force8bits: force8bits, removeGraphical: removeGraphical,
                                      squarePixels: squarePixels, allTiles: allTiles,
                                      allowSmartCropping: allowSmartCropping, origin: imOrigin, spacing: imSpacing,
                                      offset: nil, isSigned: nil)
    }

    /// With `allTiles`, in a viewer showing several images at once, the
    /// tiles side by side in one buffer, as they are on screen. The spacing is
    /// then theirs, or 0 when they are not of one scale.
    @objc(getRawPixelsWidth:height:spp:bpp:screenCapture:force8bits:removeGraphical:squarePixels:allTiles:allowSmartCropping:origin:spacing:offset:isSigned:)
    public dynamic func getRawPixelsWidth(_ width: UnsafeMutablePointer<Int>!, height: UnsafeMutablePointer<Int>!,
                                          spp: UnsafeMutablePointer<Int>!, bpp: UnsafeMutablePointer<Int>!,
                                          screenCapture: Bool, force8bits: Bool, removeGraphical: Bool,
                                          squarePixels: Bool, allTiles: Bool, allowSmartCropping: Bool,
                                          origin imOrigin: UnsafeMutablePointer<Float>!,
                                          spacing imSpacing: UnsafeMutablePointer<Float>!,
                                          offset: UnsafeMutablePointer<Int32>!,
                                          isSigned: UnsafeMutablePointer<ObjCBool>!) -> UnsafeMutablePointer<UInt8>! {
        return self.getRawPixelsWidth(width, height: height, spp: spp, bpp: bpp, screenCapture: screenCapture,
                                      force8bits: force8bits, removeGraphical: removeGraphical,
                                      squarePixels: squarePixels, allTiles: allTiles,
                                      allowSmartCropping: allowSmartCropping, origin: imOrigin, spacing: imSpacing,
                                      offset: offset, isSigned: isSigned, sampleScale: nil)
    }

    /// The same, for a caller that takes the scale of the 16-bit samples.
    @nonobjc func getRawPixelsWidth(_ width: UnsafeMutablePointer<Int>!, height: UnsafeMutablePointer<Int>!,
                                    spp: UnsafeMutablePointer<Int>!, bpp: UnsafeMutablePointer<Int>!,
                                    screenCapture: Bool, force8bits: Bool, removeGraphical: Bool,
                                    squarePixels: Bool, allTiles: Bool, allowSmartCropping: Bool,
                                    origin imOrigin: UnsafeMutablePointer<Float>!,
                                    spacing imSpacing: UnsafeMutablePointer<Float>!,
                                    offset: UnsafeMutablePointer<Int32>!, isSigned: UnsafeMutablePointer<ObjCBool>!,
                                    sampleScale: CaptureSampleScale?) -> UnsafeMutablePointer<UInt8>! {
        let request = ViewCaptureRequest(screenCapture: screenCapture, force8bits: force8bits,
                                         removeGraphical: removeGraphical, squarePixels: squarePixels,
                                         allTiles: allTiles, allowSmartCropping: allowSmartCropping)
        let grid = ViewCaptureRequest.TileGrid(columns: self.columns, rows: self.rows)
        guard request.capturesTiles(twoDViewer: self.is2DViewer(), rows: grid.rows, columns: grid.columns) else {
            return self.getRawPixelsViewWidth(width, height: height, spp: spp, bpp: bpp, screenCapture: screenCapture,
                                              force8bits: force8bits, removeGraphical: removeGraphical,
                                              squarePixels: squarePixels, allowSmartCropping: allowSmartCropping,
                                              origin: imOrigin, spacing: imSpacing, offset: offset, isSigned: isSigned,
                                              sampleScale: sampleScale)
        }

        guard let views = (self.windowController() as? ViewerController)?.seriesView()?.imageViews(),
              views.count > 0 else { return nil }
        // A view without an image gives no pixels, and no sign or offset of them.
        var samplesSigned: ObjCBool = false
        var samplesOffset: Int32 = 0
        let tileCount = grid.columns * grid.rows
        var spacings = [(x: Float, y: Float)?](repeating: nil, count: tileCount)
        func tile(_ index: Int, _ request: ViewCaptureRequest, _ sampleScale: CaptureSampleScale?) -> CaptureRaster.CapturedTile? {
            guard index < views.count, let view = views.object(at: index) as? DCMView else { return nil }
            // The pixels in memory have no text, bars or ROIs over them: their
            // picture taken from the screen has none either.
            let annotations = view.annotationType
            if request.screenCapture && !screenCapture { view.annotationType = Int32(annotNone) }
            defer { if view.annotationType != annotations { view.annotationType = annotations } }
            var tileSigned: ObjCBool = false
            var tileOffset: Int32 = 0
            guard let data = view.getRawPixelsViewWidth(
                width, height: height, spp: spp, bpp: bpp, screenCapture: request.screenCapture,
                force8bits: request.force8bits, removeGraphical: request.removeGraphical,
                squarePixels: request.squarePixels, allowSmartCropping: request.allowSmartCropping,
                origin: imOrigin, spacing: imSpacing, offset: &tileOffset, isSigned: &tileSigned,
                sampleScale: sampleScale) else { return nil }
            samplesSigned = tileSigned
            samplesOffset = tileOffset
            if let imSpacing, view.curDCM != nil { spacings[index] = (imSpacing[0], imSpacing[1]) }
            return CaptureRaster.CapturedTile(data: data, width: width.pointee, height: height.pointee,
                                              samplesPerPixel: spp.pointee, bitsPerSample: bpp.pointee)
        }
        if !force8bits {
            sampleScale?.share(among: tileCount) { index, own in
                tile(index, request.forTile, own)?.data.assumingMemoryBound(to: UInt8.self)
            }
        }

        // The images of a series can differ in size, and be grey or in colour:
        // the buffer is made for the tiles captured, not for the first one.
        var tiles = (0..<tileCount).map { tile($0, request.forTile, sampleScale) }
        if !CaptureRaster.haveOneForm(tiles) {
            for tile in tiles { free(tile?.data) }
            sampleScale?.forget()
            tiles = (0..<tileCount).map { tile($0, request.forTileInColour, nil) }
        }
        defer { for tile in tiles { free(tile?.data) } }

        guard let picture = CaptureRaster.assembleTiles(tiles, in: grid, signed: samplesSigned.boolValue,
                                                        blackIsGreatest: self.curDCM?.displayInverted == true) else { return nil }
        width.pointee = picture.width
        height.pointee = picture.height
        if let captured = tiles.compactMap({ $0 }).first {
            spp.pointee = captured.samplesPerPixel
            bpp.pointee = captured.bitsPerSample
        }
        isSigned?.pointee = samplesSigned
        offset?.pointee = samplesOffset
        if let imSpacing {
            let common = ViewCaptureRequest.commonSpacing(spacings.compactMap { $0 })
            imSpacing[0] = common.x
            imSpacing[1] = common.y
        }
        return picture.data.assumingMemoryBound(to: UInt8.self)
    }

    /// With several `views` and their rectangles on screen, the views in one
    /// buffer, placed as their windows are, without the gaps between them.
    @objc(getRawPixelsWidth:height:spp:bpp:screenCapture:force8bits:removeGraphical:squarePixels:allTiles:allowSmartCropping:origin:spacing:offset:isSigned:views:viewsRect:)
    public dynamic func getRawPixelsWidth(_ width: UnsafeMutablePointer<Int>!, height: UnsafeMutablePointer<Int>!,
                                          spp: UnsafeMutablePointer<Int>!, bpp: UnsafeMutablePointer<Int>!,
                                          screenCapture: Bool, force8bits: Bool, removeGraphical: Bool,
                                          squarePixels: Bool, allTiles: Bool, allowSmartCropping: Bool,
                                          origin imOrigin: UnsafeMutablePointer<Float>!,
                                          spacing imSpacing: UnsafeMutablePointer<Float>!,
                                          offset: UnsafeMutablePointer<Int32>!,
                                          isSigned: UnsafeMutablePointer<ObjCBool>!,
                                          views: [Any]!, viewsRect rects: [Any]!) -> UnsafeMutablePointer<UInt8>! {
        return self.getRawPixelsWidth(width, height: height, spp: spp, bpp: bpp, screenCapture: screenCapture,
                                      force8bits: force8bits, removeGraphical: removeGraphical,
                                      squarePixels: squarePixels, allTiles: allTiles,
                                      allowSmartCropping: allowSmartCropping, origin: imOrigin, spacing: imSpacing,
                                      offset: offset, isSigned: isSigned, views: views, viewsRect: rects,
                                      sampleScale: nil)
    }

    /// The same, for a caller that takes the scale of the 16-bit samples.
    @nonobjc func getRawPixelsWidth(_ width: UnsafeMutablePointer<Int>!, height: UnsafeMutablePointer<Int>!,
                                    spp: UnsafeMutablePointer<Int>!, bpp: UnsafeMutablePointer<Int>!,
                                    screenCapture: Bool, force8bits: Bool, removeGraphical: Bool,
                                    squarePixels: Bool, allTiles: Bool, allowSmartCropping: Bool,
                                    origin imOrigin: UnsafeMutablePointer<Float>!,
                                    spacing imSpacing: UnsafeMutablePointer<Float>!,
                                    offset: UnsafeMutablePointer<Int32>!, isSigned: UnsafeMutablePointer<ObjCBool>!,
                                    views: [Any]!, viewsRect rects: [Any]!,
                                    sampleScale: CaptureSampleScale?) -> UnsafeMutablePointer<UInt8>! {
        let views = views ?? [], rects = rects ?? []
        guard ViewCaptureRequest.assemblesViews(viewCount: views.count, rectCount: rects.count) else {
            return self.getRawPixelsWidth(width, height: height, spp: spp, bpp: bpp, screenCapture: screenCapture,
                                          force8bits: force8bits, removeGraphical: removeGraphical,
                                          squarePixels: squarePixels, allTiles: allTiles,
                                          allowSmartCropping: allowSmartCropping, origin: imOrigin,
                                          spacing: imSpacing, offset: offset, isSigned: isSigned,
                                          sampleScale: sampleScale)
        }

        let (viewsRect, size) = CaptureRaster.arrangeViewRects(rects.map { ($0 as? NSValue)?.rectValue ?? .zero })
        width.pointee = CaptureRaster.paddedWidth(size.width)
        height.pointee = Int(size.height)

        var data: UnsafeMutableRawPointer?
        var dataSize = 0

        func picture(_ index: Int, _ width: UnsafeMutablePointer<Int>, _ height: UnsafeMutablePointer<Int>,
                     _ spp: UnsafeMutablePointer<Int>, _ bpp: UnsafeMutablePointer<Int>, _ spacing: UnsafeMutablePointer<Float>?,
                     _ offset: UnsafeMutablePointer<Int32>?, _ isSigned: UnsafeMutablePointer<ObjCBool>?,
                     _ sampleScale: CaptureSampleScale?) -> UnsafeMutablePointer<UInt8>? {
            (views[index] as? DCMView)?.getRawPixelsWidth(
                width, height: height, spp: spp, bpp: bpp, screenCapture: screenCapture,
                force8bits: force8bits, removeGraphical: removeGraphical, squarePixels: squarePixels,
                allTiles: allTiles, allowSmartCropping: allowSmartCropping, origin: nil, spacing: spacing,
                offset: offset, isSigned: isSigned, sampleScale: sampleScale)
        }
        if !force8bits {
            sampleScale?.share(among: views.count) { index, own in
                var width = 0, height = 0, spp = 0, bpp = 0
                return picture(index, &width, &height, &spp, &bpp, nil, nil, nil, own)
            }
        }

        for i in 0..<views.count {
            var iwidth = 0, iheight = 0, ispp = 0, ibpp = 0
            var iimSpacing: [Float] = [0, 0]
            var iisSigned: ObjCBool = false
            var ioffset: Int32 = 0

            guard let tempData = picture(i, &iwidth, &iheight, &ispp, &ibpp, &iimSpacing, &ioffset, &iisSigned, sampleScale) else {
                // A missing panel must not silently become a blank part of the capture.
                free(data)
                return nil
            }

            if i == 0 {
                if let imSpacing {
                    imSpacing[0] = iimSpacing[0]
                    imSpacing[1] = iimSpacing[1]
                }
                if let imOrigin {
                    imOrigin[0] = 0
                    imOrigin[1] = 0
                    imOrigin[2] = 0
                }
                spp.pointee = ispp
                bpp.pointee = ibpp
                offset?.pointee = ioffset
                isSigned?.pointee = iisSigned

                dataSize = ViewCaptureRequest.canvasByteCount(width: width.pointee, height: height.pointee,
                                                              samplesPerPixel: spp.pointee, bitsPerSample: bpp.pointee)
                data = calloc(1, dataSize)
            } else if let imSpacing,
                      ViewCaptureRequest.spacingsDiffer((imSpacing[0], imSpacing[1]), (iimSpacing[0], iimSpacing[1])) {
                // Views of different spacings: the picture has none.
                imSpacing[0] = 0
                imSpacing[1] = 0
            }

            if let data {
                let skipped = CaptureRaster.placeView(tempData, width: iwidth, height: iheight, samplesPerPixel: ispp,
                                                      bounds: viewsRect[i], into: data, canvasWidth: width.pointee,
                                                      canvasHeight: height.pointee,
                                                      canvasSamplesPerPixel: spp.pointee,
                                                      bitsPerSample: bpp.pointee, canvasSize: dataSize)
                for _ in 0..<skipped {
                    NSLog("**** o + ooffset + size< data + dataSize\n%@", Thread.callStackSymbols.joined(separator: "\n"))
                }
            }
            free(tempData)
        }

        return data?.assumingMemoryBound(to: UInt8.self)
    }

    @objc(getRawPixelsViewWidth:height:spp:bpp:screenCapture:force8bits:removeGraphical:squarePixels:allowSmartCropping:origin:spacing:)
    public dynamic func getRawPixelsViewWidth(_ width: UnsafeMutablePointer<Int>!, height: UnsafeMutablePointer<Int>!,
                                              spp: UnsafeMutablePointer<Int>!, bpp: UnsafeMutablePointer<Int>!,
                                              screenCapture: Bool, force8bits: Bool, removeGraphical: Bool,
                                              squarePixels: Bool, allowSmartCropping: Bool,
                                              origin imOrigin: UnsafeMutablePointer<Float>!,
                                              spacing imSpacing: UnsafeMutablePointer<Float>!) -> UnsafeMutablePointer<UInt8>! {
        return self.getRawPixelsViewWidth(width, height: height, spp: spp, bpp: bpp, screenCapture: screenCapture,
                                          force8bits: force8bits, removeGraphical: removeGraphical,
                                          squarePixels: squarePixels, allowSmartCropping: allowSmartCropping,
                                          origin: imOrigin, spacing: imSpacing, offset: nil, isSigned: nil)
    }

    /// The pixels of this view. With `screenCapture`, what it shows: in RGB
    /// when asked for 8 bits, for a colour image or a fusion, with what is
    /// drawn over the image unless `removeGraphical`; otherwise the image as
    /// shown, re-rendered at full resolution in 16 bits. Without it, the
    /// image in memory, turned and flipped as shown, in RGB, 8 or 16 bits, its
    /// pixels made square on request.
    @objc(getRawPixelsViewWidth:height:spp:bpp:screenCapture:force8bits:removeGraphical:squarePixels:allowSmartCropping:origin:spacing:offset:isSigned:)
    public dynamic func getRawPixelsViewWidth(_ width: UnsafeMutablePointer<Int>!, height: UnsafeMutablePointer<Int>!,
                                              spp: UnsafeMutablePointer<Int>!, bpp: UnsafeMutablePointer<Int>!,
                                              screenCapture: Bool, force8bits: Bool, removeGraphical: Bool,
                                              squarePixels: Bool, allowSmartCropping: Bool,
                                              origin imOrigin: UnsafeMutablePointer<Float>!,
                                              spacing imSpacing: UnsafeMutablePointer<Float>!,
                                              offset: UnsafeMutablePointer<Int32>!,
                                              isSigned: UnsafeMutablePointer<ObjCBool>!) -> UnsafeMutablePointer<UInt8>! {
        getRawPixelsViewWidth(width, height: height, spp: spp, bpp: bpp, screenCapture: screenCapture,
                              force8bits: force8bits, removeGraphical: removeGraphical, squarePixels: squarePixels,
                              allowSmartCropping: allowSmartCropping, origin: imOrigin, spacing: imSpacing,
                              offset: offset, isSigned: isSigned, sampleScale: nil)
    }

    @nonobjc func getRawPixelsViewWidth(_ width: UnsafeMutablePointer<Int>!, height: UnsafeMutablePointer<Int>!,
                                        spp: UnsafeMutablePointer<Int>!, bpp: UnsafeMutablePointer<Int>!,
                                        screenCapture: Bool, force8bits: Bool, removeGraphical: Bool,
                                        squarePixels: Bool, allowSmartCropping: Bool,
                                        origin imOrigin: UnsafeMutablePointer<Float>!,
                                        spacing imSpacing: UnsafeMutablePointer<Float>!,
                                        offset: UnsafeMutablePointer<Int32>!, isSigned: UnsafeMutablePointer<ObjCBool>!,
                                        sampleScale: CaptureSampleScale?) -> UnsafeMutablePointer<UInt8>! {
        let request = ViewCaptureRequest(screenCapture: screenCapture, force8bits: force8bits,
                                         removeGraphical: removeGraphical, squarePixels: squarePixels,
                                         allTiles: false, allowSmartCropping: allowSmartCropping)
        var buf: UnsafeMutableRawPointer?

        isSigned?.pointee = false
        offset?.pointee = 0

        if screenCapture {
            for roi in self.horos_curRoiList ?? [] { (roi as? ROI)?.roImode = ROI_sleep }

            let form = request.form(isRGB: self.curDCM?.isRGB == true, fused: self.horos_blending != nil || ViewerMaskLayers.showsMasks(in: self),
                                    thickSlabVR: false, stackMode: 0)
            if form == .screenColour {
                // Screen capture in RGB, 8 bits.
                var shiftOrigin = NSPoint.zero
                var smartCropped = false
                var smartCroppedRect: NSRect
                let frameSize = self.horos_drawingFrameRect.size

                // The orthogonal MPR views are not cropped.
                let orthogonalMPR = self.isMember(of: OrthogonalMPRPETCTView.self) || self.isMember(of: OrthogonalMPRView.self)
                let smartCropping = PreferencesSource.process.preferences[ViewerPreferences.screenCaptureSmartCropping]
                if request.cropsSmartly(orthogonalMPR: orthogonalMPR, screenCaptureSmartCropping: smartCropping) {
                    smartCroppedRect = self.smartCrop(&shiftOrigin)
                    if smartCroppedRect.size.width != frameSize.width || smartCroppedRect.size.height != frameSize.height {
                        smartCropped = true
                    }
                } else {
                    smartCroppedRect = NSRect(x: 0, y: 0, width: frameSize.width, height: frameSize.height)
                }

                if let imOrigin {
                    // The position of a picture is the centre of its first pixel.
                    PlanePictureOrigin.firstPixelCentre(of: self, corner: smartCroppedRect.origin, into: imOrigin)
                }

                if let imSpacing {
                    let spacing = ViewCaptureRequest.screenSpacing(pixelSpacingX: self.curDCM?.pixelSpacingX ?? 0,
                                                                   scale: self.horos_scaleValue)
                    imSpacing[0] = spacing
                    imSpacing[1] = spacing
                }

                width.pointee = Int(smartCroppedRect.size.width)
                height.pointee = Int(smartCroppedRect.size.height)
                spp.pointee = form.samplesPerPixel
                bpp.pointee = form.bitsPerSample

                buf = calloc(1, form.byteCount(width: width.pointee, height: height.pointee))
                if let buf {
                    var formerID: String?
                    if removeGraphical {
                        formerID = self.stringID
                        self.stringID = "export"
                    }

                    if smartCropped { self.horos_screenCaptureRect = smartCroppedRect }

                    self.display()
                    self.horos_blending?.display()

                    // The picture Metal drew for this frame, drawn again and
                    // read back, rows from the top.
                    let inverted = ViewCaptureRequest.readsInverted(invertColors: DCMView.horos_static_gInvertColors,
                                                                    stringID: self.horos_stringID as String?)
                    let drawn = self.horos_drawingFrameRect.size
                    let frameWidth = Int(drawn.width), frameHeight = Int(drawn.height)
                    let frame = self.horosPlanarPixelsWidth(frameWidth, height: frameHeight, inverted: inverted)
                    let clear = ViewCaptureRequest.clearValue(
                        whiteBackground: self.whiteBackground,
                        showsImage: self.horos_dcmPixList != nil && self.horos_curImage > -1, inverted: inverted)
                    let rgb = buf.assumingMemoryBound(to: UInt8.self)
                    let x0 = Int(smartCroppedRect.origin.x), y0 = Int(smartCroppedRect.origin.y)
                    (frame ?? Data()).withUnsafeBytes { bytes in
                        CaptureRaster.rgbFromBGRAFrame(frame == nil ? nil : bytes, frameWidth: frameWidth,
                                                       frameHeight: frameHeight, originX: x0, originY: y0, width: width.pointee,
                                                       height: height.pointee, clear: clear, into: rgb)
                    }

                    self.horos_screenCaptureRect = .zero

                    // The former identifier comes back, nil included: a view
                    // that had none kept "export" and drew as if it were still
                    // exporting.
                    if removeGraphical { self.stringID = formerID }

                    self.needsDisplay = true

                    // The graphics and text are not in the picture: they are drawn above it.
                    AnnotationOverlay.overlay(for: self).composite(onto: rgb, width: width.pointee, height: height.pointee,
                                                                   originX: x0, originY: y0)
                }
            } else {
                // Screen capture in 16 bits, black and white: the image as
                // shown, at full resolution, not less, not more.
                let rendering = ViewCaptureRequest.fullResolution(frameSize: self.horos_drawingFrameRect.size,
                                                                  origin: self.origin, scale: self.scaleValue)

                if let im = self.curDCM?.renderedWithOverlays(inRectSize: rendering.size, atPosition: rendering.origin,
                                                              rotation: self.rotation, scale: 1,
                                                              xFlipped: self.horos_xFlipped, yFlipped: self.horos_yFlipped,
                                                              smartCrop: true) {
                    if let imSpacing {
                        imSpacing[0] = Float(im.pixelSpacingX)
                        imSpacing[1] = Float(im.pixelSpacingX)
                    }
                    if let imOrigin {
                        imOrigin[0] = Float(im.originX)
                        imOrigin[1] = Float(im.originY)
                        imOrigin[2] = Float(im.originZ)
                    }

                    width.pointee = Int(im.pwidth)
                    height.pointee = Int(im.pheight)
                    spp.pointee = form.samplesPerPixel
                    bpp.pointee = form.bitsPerSample

                    buf = malloc(form.byteCount(width: width.pointee, height: height.pointee))

                    if let buf {
                        let scale = CaptureSampleScale.scale(of: im, im.fImage, count: width.pointee * height.pointee,
                                                             minimumOfSeries: self.curDCM?.minValueOfSeries ?? 0, in: self, told: sampleScale)
                        isSigned?.pointee = ObjCBool(scale.encoding.isSigned)
                        offset?.pointee = scale.encoding.offset
                        CaptureRaster.convertFloatSamples(im.fImage, width: width.pointee, height: height.pointee,
                                                          scale: scale, into: buf)
                    }
                }
            }
        } else {
            // The pixels in memory: only RGB or 16 bits.
            var dcm = self.curDCM
            if self.xFlipped || self.yFlipped || self.rotation != 0 {
                dcm = self.curDCM?.isRGB == true
                    ? self.curDCM?.renderedPicture(rotation: self.rotation, xFlipped: self.xFlipped, yFlipped: self.yFlipped)
                    : self.curDCM?.renderedWithOverlays(rotation: self.rotation, scale: 1.0, xFlipped: self.xFlipped,
                                                        yFlipped: self.yFlipped)
            }

            if let dcm {
                if let imOrigin { writeCaptureOrigin(of: dcm, to: imOrigin) }
                if let imSpacing {
                    imSpacing[0] = Float(dcm.pixelSpacingX)
                    imSpacing[1] = Float(dcm.pixelSpacingY)
                }

                width.pointee = Int(dcm.pwidth)
                height.pointee = Int(dcm.pheight)

                let form = request.form(isRGB: dcm.isRGB, fused: false, thickSlabVR: dcm.thickSlabVRActivated(),
                                        stackMode: Int(dcm.stackMode))
                spp.pointee = form.samplesPerPixel
                bpp.pointee = form.bitsPerSample

                switch form {
                case .colour:
                    self.display()

                    buf = malloc(form.byteCount(width: width.pointee, height: height.pointee))
                    if let buf { dcm.writePicture(into: buf, colour: true) }
                case .grey8:
                    // 8 bits only, as displayed.
                    self.display()

                    buf = malloc(form.byteCount(width: width.pointee, height: height.pointee))
                    if let buf { dcm.writePicture(into: buf, colour: false) }
                default:
                    // 16 bits.
                    let samples = dcm.imageWithOverlays()

                    buf = malloc(form.byteCount(width: width.pointee, height: height.pointee))
                    if let buf {
                        let scale = CaptureSampleScale.scale(of: dcm, samples, count: width.pointee * height.pointee,
                                                             minimumOfSeries: dcm.minValueOfSeries, in: self, told: sampleScale)
                        isSigned?.pointee = ObjCBool(scale.encoding.isSigned)
                        offset?.pointee = scale.encoding.offset
                        CaptureRaster.convertFloatSamples(samples, width: width.pointee, height: height.pointee,
                                                          scale: scale, into: buf)
                    }

                    if samples != dcm.fImage { free(samples) }
                }

                // 8 bits or RGB with pixels that are not square: square pixels.
                // Those of the image written: turned or flipped, it has them already.
                if request.squaresPixels(bitsPerSample: bpp.pointee, spacingX: dcm.pixelSpacingX, spacingY: dcm.pixelSpacingY) {
                    let squareHeight = CaptureRaster.squarePixelHeight(height: height.pointee, spacingX: dcm.pixelSpacingX,
                                                                       spacingY: dcm.pixelSpacingY)
                    let rowBytes = width.pointee * (bpp.pointee / 8) * spp.pointee
                    let squared = malloc(rowBytes * squareHeight)

                    if let squared, let buf {
                        if spp.pointee == 3 {
                            CaptureRaster.scaleRGB(buf, width: width.pointee, height: height.pointee, sourceRowBytes: rowBytes,
                                                   into: squared, destinationWidth: width.pointee,
                                                   destinationHeight: squareHeight)
                        } else {
                            CaptureRaster.scalePlanar8(buf, width: width.pointee, height: height.pointee, into: squared,
                                                       destinationWidth: width.pointee, destinationHeight: squareHeight)
                        }
                    }

                    free(buf)

                    if let imSpacing { imSpacing[1] = imSpacing[0] }

                    buf = squared
                    height.pointee = squareHeight
                }
            }
        }

        return buf?.assumingMemoryBound(to: UInt8.self)
    }

    // MARK: - Smart cropping

    /// The part of the view that holds the image, at least 256 pixels each
    /// way; `ori`, when given, receives how far the crop moves the image's
    /// centre, as a pan of the view.
    @objc(smartCrop:)
    public dynamic func smartCrop(_ ori: UnsafeMutablePointer<NSPoint>!) -> NSRect {
        let rotation = self.horos_rotation
        let usefulRect = self.curDCM?.usefulRect(withRotation: rotation, scale: self.horos_scaleValue,
                                                 xFlipped: self.horos_xFlipped, yFlipped: self.horos_yFlipped) ?? .zero

        let angle = Float(Double(rotation) * DCMView.horos_static_deg2rad)
        let centre = ViewTransform.imageCentre(pan: self.origin, angle: angle, xFlipped: self.horos_xFlipped, yFlipped: self.horos_yFlipped)

        let crop = CaptureRaster.smartCrop(usefulSize: usefulRect.size, origin: centre,
                                           frameSize: self.horos_drawingFrameRect.size)
        if let ori {
            ori.pointee = .zero
            if crop.cut {
                ori.pointee = ViewTransform.pan(imageCentre: crop.shift, angle: angle, xFlipped: self.horos_xFlipped, yFlipped: self.horos_yFlipped)
            }
        }
        return crop.rect
    }

    @objc(smartCrop)
    public dynamic func smartCrop() -> NSRect {
        return self.smartCrop(nil)
    }

    // MARK: - Images

    /// The image shown, in RGB, its pixels made square, reduced to a
    /// `size` × `size` thumbnail of its centre when `size` is not 0.
    @objc(exportNSImageCurrentImageWithSize:)
    public dynamic func exportNSImageCurrentImage(withSize size: Int32) -> NSImage! {
        var imOrigin = [Float](repeating: 0, count: 3), imSpacing = [Float](repeating: 0, count: 2)
        var width = 0, height = 0, spp = 0, bpp = 0

        let request = ViewCaptureRequest.secondaryCapture
        guard var data = self.getRawPixelsViewWidth(&width, height: &height, spp: &spp, bpp: &bpp,
                                                    screenCapture: request.screenCapture,
                                                    force8bits: request.force8bits,
                                                    removeGraphical: request.removeGraphical,
                                                    squarePixels: request.squarePixels,
                                                    allowSmartCropping: request.allowSmartCropping,
                                                    origin: &imOrigin, spacing: &imSpacing,
                                                    offset: nil, isSigned: nil) else {
            return NSImage(named: "Empty.tif")
        }

        switch ViewCaptureRequest.thumbnail(size: size, samplesPerPixel: spp) {
        case .asCaptured:
            break
        case .notResized:
            NSLog("********* spp != 3 I'll NOT resize")
        case .square(let side):
            if let thumbnail = ViewSecondaryCapture.thumbnail(data, width: width, height: height, size: side, zeroed: false) {
                free(data)
                data = thumbnail
                width = side
                height = side
            }
        }

        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: bpp,
                                   samplesPerPixel: spp, hasAlpha: false, isPlanar: false,
                                   colorSpaceName: .calibratedRGB, bytesPerRow: width * bpp * spp / 8,
                                   bitsPerPixel: bpp * spp)
        let image = NSImage()
        if let rep {
            memcpy(rep.bitmapData, data, height * width * bpp * spp / 8)
            image.addRepresentation(rep)
        }
        free(data)
        return image
    }

    @objc(exportDCMCurrentImage:size:)
    public dynamic func exportDCMCurrentImage(_ exportDCM: DICOMExport!, size: Int32) -> [AnyHashable: Any]! {
        return self.exportDCMCurrentImage(exportDCM, size: size, views: nil, viewsRect: nil)
    }

    @objc(exportDCMCurrentImage:size:views:viewsRect:)
    public dynamic func exportDCMCurrentImage(_ exportDCM: DICOMExport!, size: Int32, views: [Any]!,
                                              viewsRect: [Any]!) -> [AnyHashable: Any]! {
        return self.exportDCMCurrentImage(exportDCM, size: size, views: views, viewsRect: viewsRect,
                                          exportSpacingAndOrigin: true)
    }

    /// Writes what the view shows (or the views of several viewers, placed
    /// as their windows are) as a DICOM secondary capture through
    /// `exportDCM` (ViewSecondaryCapture). Returns ["file": path], or an
    /// empty dictionary when no file was written.
    @objc(exportDCMCurrentImage:size:views:viewsRect:exportSpacingAndOrigin:)
    public dynamic func exportDCMCurrentImage(_ exportDCM: DICOMExport!, size: Int32, views: [Any]!, viewsRect: [Any]!,
                                              exportSpacingAndOrigin: Bool) -> [AnyHashable: Any]! {
        ViewSecondaryCapture(view: self).write(through: exportDCM, size: size, views: views, viewsRect: viewsRect,
                                               exportSpacingAndOrigin: exportSpacingAndOrigin)
    }

    @objc(nsimage)
    public dynamic func nsimage() -> NSImage! {
        return self.nsimage(false, allViewers: false)
    }

    @objc(nsimage:)
    public dynamic func nsimage(_ originalSize: Bool) -> NSImage! {
        return self.nsimage(originalSize, allViewers: false)
    }

    /// What the view shows, as copied or dragged: without the frame of the
    /// selected view, with every tile of the viewer when the preferences ask
    /// for them, and with `allViewers`, every 2D viewer shown, placed as
    /// their windows are. With `originalSize`, the image in memory instead.
    @objc(nsimage:allViewers:)
    public dynamic func nsimage(_ originalSize: Bool, allViewers: Bool) -> NSImage! {
        var width = 0, height = 0, spp = 0, bpp = 0
        let data: UnsafeMutablePointer<UInt8>?
        let preferences = PreferencesSource.process.preferences
        let tiled = ViewCaptureRequest.isTiled(twoDViewer: self.is2DViewer(), rows: self.rows, columns: self.columns)

        // "copy" removes the red square around the selected image.
        if ViewCaptureRequest.copyMarksViews(stringID: self.horos_stringID as String?, originalSize: originalSize) {
            if tiled {
                let vs = self.viewerImageViews()
                for view in vs { view.stringID = "copy" }
                for view in vs { view.display() }
            } else {
                self.stringID = "copy"
                self.display()
            }
        }

        let everyViewer = ViewCaptureRequest.copiesAllViewers(twoDViewer: self.is2DViewer(), allViewers: allViewers,
                                                              viewerCount: Int(ViewerController.numberOf2DViewer()))
        let request = ViewCaptureRequest.copy(originalSize: originalSize, allViewers: everyViewer,
                                              includeAllTiledViews: preferences[ViewerPreferences.includeAllTiledViews],
                                              allowSmartCropping: preferences[ViewerPreferences.allowSmartCropping])
        if everyViewer {
            // The windows from the top left to the bottom right.
            let displayed = (ViewerController.getDisplayed2DViewers() as? [ViewerController]) ?? []
            let viewers = ViewCaptureRequest.readingOrder(of: displayed.map { $0.window?.frame ?? .zero })
                .map { displayed[$0] }

            for viewer in viewers { viewer.seriesView()?.selectFirstTilingView() }

            // A viewer without an image view still takes its place, as an empty one.
            let views = viewers.map { viewer -> Any in
                if let view = viewer.imageView() { return view }
                return NSNull()
            }
            data = self.getRawPixelsWidth(&width, height: &height, spp: &spp, bpp: &bpp,
                                          screenCapture: request.screenCapture, force8bits: request.force8bits,
                                          removeGraphical: request.removeGraphical, squarePixels: request.squarePixels,
                                          allTiles: request.allTiles, allowSmartCropping: request.allowSmartCropping,
                                          origin: nil, spacing: nil, offset: nil, isSigned: nil,
                                          views: views,
                                          viewsRect: ViewSecondaryCapture.places(of: viewers, tiled: request.allTiles))
        } else {
            data = self.getRawPixelsWidth(&width, height: &height, spp: &spp, bpp: &bpp,
                                          screenCapture: request.screenCapture, force8bits: request.force8bits,
                                          removeGraphical: request.removeGraphical, squarePixels: request.squarePixels,
                                          allTiles: request.allTiles, allowSmartCropping: request.allowSmartCropping,
                                          origin: nil, spacing: nil)
        }

        if self.horos_stringID == "copy" {
            if tiled {
                let vs = self.viewerImageViews()
                for view in vs { view.stringID = nil }
                for view in vs { view.display() }
            } else {
                self.stringID = nil
                self.needsDisplay = true
            }
        }

        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: bpp,
                                   samplesPerPixel: spp, hasAlpha: false, isPlanar: false,
                                   colorSpaceName: spp == 3 ? .calibratedRGB : .calibratedWhite,
                                   bytesPerRow: width * bpp * spp / 8, bitsPerPixel: bpp * spp)
        if let data, let rep {
            memcpy(rep.bitmapData, data, height * width * bpp * spp / 8)
        }

        let image = NSImage()
        if let rep { image.addRepresentation(rep) }
        free(data)
        return image
    }

    /// The image views of this view's viewer.
    private func viewerImageViews() -> [DCMView] {
        guard let views = (self.windowController() as? ViewerController)?.imageViews() else { return [] }
        return views.compactMap { $0 as? DCMView }
    }

    // MARK: - Print

    /// A 2D viewer prints through its window controller; another view prints
    /// its image, fitted to the page in the orientation of the image.
    // NSView's print:, which Swift names printView(_:).
    @objc(print:)
    open override func printView(_ sender: Any?) {
        if self.is2DViewer() {
            (self.windowController() as? ViewerController)?.print(self)
            return
        }

        let printInfo = NSPrintInfo.shared
        NSLog("Orientation %d", Int32(truncatingIfNeeded: printInfo.orientation.rawValue))

        let im = self.nsimage(false)
        let imageSize = im?.size ?? .zero
        NSLog("w:%f, h:%f", imageSize.width, imageSize.height)

        printInfo.orientation = imageSize.height < imageSize.width ? .landscape : .portrait

        let imageView = NSImageView(frame: NSRect(x: 0, y: 0, width: imageSize.width / 2, height: imageSize.height / 2))
        imageView.image = im
        imageView.imageScaling = .scaleProportionallyDown
        imageView.imageAlignment = .alignCenter

        printInfo.isVerticallyCentered = true
        printInfo.isHorizontallyCentered = true
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .fit

        NSPrintOperation(view: imageView).run()
    }

    // MARK: - Database objects

    /// The database image shown: by index in the files of the view, by the
    /// shown DCMPix in its list, or the DCMPix's own.
    @objc(imageObj)
    public dynamic func imageObj() -> DicomImage! {
        self.warnIfNotOnMainThread()
        if let image = self.listedImage(at: Int(self.horos_curImage)) { return image }
        let index = self.indexOfShownPix()
        if index != NSNotFound && self.horos_dcmFilesList?.count ?? 0 == self.horos_dcmPixList?.count ?? 0 {
            return self.listedImage(at: index)
        }
        return self.curDCM?.imageObj()
    }

    @objc(seriesObj)
    public dynamic func seriesObj() -> DicomSeries! {
        self.warnIfNotOnMainThread()
        if let image = self.listedImage(at: Int(self.horos_curImage)) { return image.series }
        let index = self.indexOfShownPix()
        if index != NSNotFound {
            return self.listedImage(at: index)?.series
        }
        return self.curDCM?.seriesObj()
    }

    @objc(studyObj)
    public dynamic func studyObj() -> DicomStudy! {
        self.warnIfNotOnMainThread()
        if let image = self.listedImage(at: Int(self.horos_curImage)) { return image.series?.study }
        let index = self.indexOfShownPix()
        if index != NSNotFound {
            return self.listedImage(at: index)?.series?.study
        }
        return self.curDCM?.studyObj()
    }

    /// The index of the shown DCMPix in the view's list, as Objective-C
    /// answered it: 0 when there is no list, NSNotFound when it is not in it.
    private func indexOfShownPix() -> Int {
        guard let list = self.horos_dcmPixList else { return 0 }
        guard let pix = self.curDCM else { return NSNotFound }
        return list.index(of: pix)
    }

    /// The database image at `index` of the files of the view; nil when they end
    /// before it: a study deleted while it is shown has pixels and no files. The
    /// list may be a Swift array, which ends the application when read past its
    /// end instead of raising.
    private func listedImage(at index: Int) -> DicomImage? {
        let files = self.horos_dcmFilesList
        return SeriesDisplay.listedIndex(index, count: files?.count ?? 0).flatMap { files?.object(at: $0) as? DicomImage }
    }

    private func warnIfNotOnMainThread() {
        #if DEBUG
        if !Thread.isMainThread {
            NSLog("******************* warning this object should be used only on the main thread. Create your own Context !")
        }
        #endif
    }
}
