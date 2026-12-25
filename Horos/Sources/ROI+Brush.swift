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
import IsiXROI

// A brush ROI's mask (ROIBrushMask in IsiXROI): its bytes, cut down to what is
// painted, merged with another brush's, widened, and resampled when the
// image's pixel spacing or origin change; and how the other ROIs follow those
// changes.
extension ROI {

    /// The brush's mask as the module's value. The bytes and the frame are
    /// the instance variables of the former plugin SDK, kept as fields of the
    /// ROI where a plugin reads them: this value is made from them, and what
    /// changes it is written back to them.
    var mask: ROIBrushMask {
        get {
            var mask = ROIBrushMask()
            mask.buffer = _textureBuffer
            mask.width = _textureWidth
            mask.height = _textureHeight
            mask.upLeftX = _textureUpLeftCornerX
            mask.upLeftY = _textureUpLeftCornerY
            mask.downRightX = _textureDownRightCornerX
            mask.downRightY = _textureDownRightCornerY
            return mask
        }
        set {
            _textureBuffer = newValue.buffer
            _textureWidth = newValue.width
            _textureHeight = newValue.height
            _textureUpLeftCornerX = newValue.upLeftX
            _textureUpLeftCornerY = newValue.upLeftY
            _textureDownRightCornerX = newValue.downRightX
            _textureDownRightCornerY = newValue.downRightY
        }
    }

    /// Forgets what was made from the mask: the outline of a selected brush.
    @objc public func textureBufferHasChanged() {
        if let outline = textureBufferSelected {
            free(outline)
            textureBufferSelected = nil
        }
    }

    /// Cuts a brush's mask down to its painted pixels. Answers whether
    /// nothing is painted; true for a ROI that is not a brush.
    @discardableResult
    @objc public func reduceTextureIfPossible() -> Bool {
        if _type != .tPlain { return true }
        let followed = brushReference?.made(mask, on: brushGrid) == true
        let result = mask.reduceIfPossible()
        if result.replaced {
            textureBufferHasChanged()
            // Empty borders cut off are no edit of the mask the image moves.
            if followed { brushReference?.trimmed(to: mask) }
        }
        return result.empty
    }

    /// Adds the pixels of brush `r` to this brush.
    @objc(mergeWithTexture:)
    public func merge(withTexture r: ROI!) {
        guard let r else { return }
        if _type != .tPlain { return }
        if r.type != .tPlain { return }
        if self === r { return }
        mask.merge(with: r.mask)
        textureBufferHasChanged()
        recompute()
    }

    /// Adds `margin` empty pixels around the mask.
    @objc(addMarginToBuffer:)
    public func addMargin(toBuffer margin: Int32) {
        mask.addMargin(margin)
        textureBufferHasChanged()
    }

    /// Takes `t`, `w` × `h` bytes allocated with malloc, as the mask.
    @objc(setTexture:width:height:)
    public func setTexture(_ t: UnsafeMutablePointer<UInt8>!, width w: Int32, height h: Int32) {
        if let old = mask.buffer { free(old) }
        mask.buffer = t
        mask.width = w
        mask.height = h
        textureBufferHasChanged()
    }

    /// A copy of `width` × `height` bytes with `margin` empty pixels around
    /// them, allocated with calloc.
    public class func addMargin(_ margin: Int32, buffer: UnsafeMutablePointer<UInt8>!, width: Int32, height: Int32) -> UnsafeMutablePointer<UInt8>! {
        ROIBrushMask.addingMargin(margin, to: buffer, width: width, height: height)
    }

    /// Paints a disc of `val` the size of the `width` × `width` buffer.
    public class func fillCircle(_ buf: UnsafeMutablePointer<UInt8>!, _ width: Int32, _ val: UInt8) {
        guard let buf else { return }
        ROIBrushMask.fillCircle(buf, width: width, value: val)
    }

    // MARK: Pixel spacing and origin

    /// The pixels the ROI is on.
    private var brushGrid: ROIBrushReference.Grid {
        ROIBrushReference.Grid(spacing: CGSize(width: _pixelSpacingX, height: _pixelSpacingY), origin: _imageOrigin,
                               centres: _pix?.originIsFirstPixelCentre ?? viewImage?.originIsFirstPixelCentre ?? true)
    }

    /// The origin of the image the ROI is on, counted `offset` mm from where
    /// it was: the ROI stays on its pixels, and a brush keeps its edited mask.
    final func moveImageOrigin(by offset: NSPoint) {
        _imageOrigin.x += offset.x
        _imageOrigin.y += offset.y
        brushReference?.moveOrigin(by: offset)
    }

    /// Goes from a picture of the curved path to the next one, which `next` is,
    /// as far in mm from the middle of the height, where the vessel is. The
    /// height a picture covers changes with the shape of its view, and the
    /// origins of both are at the top: placed by them, the ROI left the vessel.
    final func followPath(from previous: DCMPix?, to next: DCMPix?) {
        pix = next
        guard let next else { return }
        if let previous {
            moveImageOrigin(by: NSPoint(x: 0, y: ROIPlanarGeometry.middleShift(
                height: previous.pheight, spacing: CGFloat(previous.pixelSpacingY),
                newHeight: next.pheight, newSpacing: CGFloat(next.pixelSpacingY), centres: brushGrid.centres)))
        }
        setOriginAndSpacing(Float(next.pixelSpacingX), Float(next.pixelSpacingY), NSPoint(x: next.originX, y: next.originY), false, false)
    }

    /// Where the ROI lies, by the coordinates its type moves by (-roiMove:).
    var pixelPlace: ROIPixelPlace {
        get {
            switch _type {
            case .tOval, .tText, .t2DPoint, .tROI:
                return ROIPixelPlace(rectOrigin: _rect.origin, imageOrigin: _imageOrigin)
            case .tPlain:
                return ROIPixelPlace(brushCorners: SIMD4(_textureUpLeftCornerX, _textureUpLeftCornerY, _textureDownRightCornerX, _textureDownRightCornerY),
                                     imageOrigin: _imageOrigin)
            default:
                return ROIPixelPlace(points: (0..<_points.count).map { myPoint($0).point }, imageOrigin: _imageOrigin)
            }
        }
        set {
            if let origin = newValue.rectOrigin { _rect.origin = origin }
            if let corners = newValue.brushCorners {
                (_textureUpLeftCornerX, _textureUpLeftCornerY) = (corners[0], corners[1])
                (_textureDownRightCornerX, _textureDownRightCornerY) = (corners[2], corners[3])
            }
            for (index, point) in newValue.points.enumerated() where index < _points.count { myPoint(index).point = point }
            _imageOrigin = newValue.imageOrigin
        }
    }

    /// The content of the image moved, and the ROI was put where it went: no
    /// edit, but what it measures and what it draws are made again.
    func pixelsMoved() {
        brushReference = nil
        recompute()
        postChange()
    }

    /// Takes `pix`, the image whose list the ROI goes in, with its pixel size
    /// and origin, and stays on its pixels: a ROI is made for the image a
    /// viewer shows, which can be another one of the series. A paste and a
    /// .roi file place a ROI by them, and it is measured on its image before
    /// that image is shown.
    final func takePixels(of pix: DCMPix) {
        self.pix = pix
        // Through floats, as the initializers and a paste take them.
        pixelSpacingX = Double(Float(pix.pixelSpacingX))
        pixelSpacingY = Double(Float(pix.pixelSpacingY))
        imageOrigin = DCMPix.originCorrected(accordingToOrientation: pix)
    }

    @objc(setOriginAndSpacing::)
    public func setOriginAndSpacing(_ ipixelSpacing: Float, _ iimageOrigin: NSPoint) {
        setOriginAndSpacing(ipixelSpacing, ipixelSpacing, iimageOrigin)
    }

    @objc(setOriginAndSpacing:::)
    public func setOriginAndSpacing(_ ipixelSpacingx: Float, _ ipixelSpacingy: Float, _ iimageOrigin: NSPoint) {
        setOriginAndSpacing(ipixelSpacingx, ipixelSpacingy, iimageOrigin, true)
    }

    @objc(setOriginAndSpacing::::)
    public func setOriginAndSpacing(_ ipixelSpacingx: Float, _ ipixelSpacingy: Float, _ iimageOrigin: NSPoint, _ sendNotification: Bool) {
        setOriginAndSpacing(ipixelSpacingx, ipixelSpacingy, iimageOrigin, sendNotification, true)
    }

    /// Takes the pixel spacing and origin of the image the ROI is now on. A
    /// ROI that had both keeps its place in the patient: its points, rectangle
    /// or mask move and scale to the new pixels. With `inImageCheck`, a ROI
    /// that would leave the image is not moved: it then stays on the pixels
    /// it was on, over another place of the patient. The views of a
    /// reconstructed plane, whose image moves under the ROIs, ask without it.
    @objc(setOriginAndSpacing:::::)
    public func setOriginAndSpacing(_ ipixelSpacingx: Float, _ ipixelSpacingy: Float, _ iimageOrigin: NSPoint, _ sendNotification: Bool,
                                    _ inImageCheck: Bool) {
        if ipixelSpacingx == 0 { return }
        if ipixelSpacingy == 0 { return }

        if _pixelSpacingY != 0 && _pixelSpacingX != 0 {
            var change = false
            if _pixelSpacingX != Double(ipixelSpacingx) { change = true }
            if _pixelSpacingY != Double(ipixelSpacingy) { change = true }
            if _imageOrigin.x != iimageOrigin.x || _imageOrigin.y != iimageOrigin.y { change = true }
            if !change { return }

            let ratioX = _pixelSpacingX / Double(ipixelSpacingx), ratioY = _pixelSpacingY / Double(ipixelSpacingy)
            let offset = ROIPlanarGeometry.translation(
                from: _imageOrigin, spacing: CGSize(width: _pixelSpacingX, height: _pixelSpacingY),
                to: iimageOrigin, newSpacing: CGSize(width: Double(ipixelSpacingx), height: Double(ipixelSpacingy)),
                centres: brushGrid.centres)
            // Following the image is not an edit: the move is made as if the ROI
            // were selected and free, whatever its mode and its lock.
            let modeSaved = mode, lockSaved = _locked
            mode = ROI_selected
            _locked = false

            if _type == .tPlain, mask.width > 0, mask.height > 0, mask.buffer != nil {
                // Made from the mask as it was last edited, not from the one on
                // screen, whose rounding would add to the next one's.
                let grid = brushGrid
                if brushReference?.made(mask, on: grid) != true { brushReference = ROIBrushReference(mask, on: grid) }
                let next = ROIBrushReference.Grid(spacing: CGSize(width: Double(ipixelSpacingx), height: Double(ipixelSpacingy)),
                                                  origin: iimageOrigin, centres: grid.centres)
                guard let followed = brushReference?.mask(on: next) else {
                    mode = modeSaved
                    _locked = lockSaved
                    return
                }
                if let old = mask.buffer { free(old) }
                mask = followed
                textureBufferHasChanged()
                // Keep the move notification as well as the spacing change.
                if sendNotification {
                    forgetStatistics()
                    postChange()
                }
            } else if _type != .tPlain {
                roiMove(offset, sendNotification)

                if let pix = _pix, inImageCheck {
                    let imRect = NSRect(x: 0, y: 0, width: CGFloat(pix.pwidth), height: CGFloat(pix.pheight))
                    func inImage(_ x: Double, _ y: Double) -> Bool { ROI.pointInRect(NSPoint(x: x * ratioX, y: y * ratioY), imRect) }
                    // A text has no points: it is where its rectangle starts.
                    let kept = _type == .tText ? inImage(_rect.origin.x, _rect.origin.y)
                        : self.points.contains(where: { ($0 as? MyPoint).map { inImage(Double($0.x), Double($0.y)) } ?? false })
                    if !kept { roiMove(NSPoint(x: -offset.x, y: -offset.y), sendNotification) }
                }

                _rect.origin.x *= CGFloat(ratioX)
                _rect.origin.y *= CGFloat(ratioY)
                _rect.size.width *= CGFloat(ratioX)
                _rect.size.height *= CGFloat(ratioY)

                for i in 0..<_points.count {
                    var aPoint = myPoint(i).point
                    aPoint.x *= CGFloat(ratioX)
                    aPoint.y *= CGFloat(ratioY)
                    myPoint(i).point = aPoint
                }
            }
            mode = modeSaved
            _locked = lockSaved
        }

        _pixelSpacingX = Double(ipixelSpacingx)
        _pixelSpacingY = Double(ipixelSpacingy)
        _imageOrigin = iimageOrigin

        if sendNotification {
            rtotal = -1
            Brtotal = -1
            postChange(nil)
        }
    }
}
