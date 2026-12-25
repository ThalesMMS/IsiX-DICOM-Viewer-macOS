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

import AppKit
import IsiXROI

/// One brush filtered on another thread while the main thread waits;
/// each ROI is only touched by its own filter.
private struct ViewerBrushFiltering: @unchecked Sendable {
    let roi: ROI
    let filter: ITKBrushROIFilter
    let morphology: BrushROIOperations.Morphology?
    let radius: Int32

    func run() {
        switch morphology {
        case .close: filter.close(roi, withStructuringElementRadius: radius)
        case .open: filter.open(roi, withStructuringElementRadius: radius)
        case .dilate: filter.dilate(roi, withStructuringElementRadius: radius)
        case .erode: filter.erode(roi, withStructuringElementRadius: radius)
        case nil: break
        }
    }
}

/// The brush ROIs of a 2D viewer: the morphology filters (erode, dilate,
/// open, close) and their sheet, the conversions between brush and polygon
/// ROIs, and the merge of brushes. The filter a menu item asks for, the
/// brushes a merge takes, the regions of a brush and the polygon each becomes
/// are IsiXROI's BrushROIOperations; the masks are filtered by ITKBrushROIFilter. The
/// viewer passes itself to each call: nothing here keeps it.
@MainActor enum ViewerBrushROIs {

    /// Runs the morphology filter `action` (open, close, erode, dilate) of
    /// radius `radius` on the brush ROIs `rois`, side by side, under the ROI
    /// lock; announces a change of each when `sendNotification`.
    static func applyMorphology(_ rois: [Any], action: String?, radius: Int, sendNotification: Bool, in viewer: ViewerController) {
        NSLog("****** applyMorphology - START")

        viewer.horos_roiLock?.lock()

        if let exception = HorosObjCException.caught({
            let filter = ITKBrushROIFilter()
            let morphology = action.flatMap(BrushROIOperations.Morphology.init(rawValue:))
            let work = rois.compactMap { $0 as? ROI }.map {
                ViewerBrushFiltering(roi: $0, filter: filter, morphology: morphology, radius: Int32(truncatingIfNeeded: radius))
            }
            DispatchQueue.concurrentPerform(iterations: work.count) { work[$0].run() }
        }) {
            _N2LogExceptionImpl(exception, true, "-[ViewerController applyMorphology:action:radius:sendNotification:]")
        }

        viewer.horos_roiLock?.unlock()

        for case let roi as ROI in rois where roi.type == .tPlain { roi.editByHand() }

        if sendNotification {
            for roi in rois {
                ViewerROIEdits.post(.OsirixROIChange, roi)
            }
        }

        NSLog("****** applyMorphology - END")
    }

    /// Says how many brushes a filter left as they are because they are locked.
    private static func tellLocked(_ count: Int) {
        _ = HorosAlertPanel.runInformational(title: NSLocalizedString("Brush ROIs", comment: ""),
                                             message: String(format: NSLocalizedString("Locked ROIs, not filtered: %d. Unlock them to filter them.", comment: "Brush ROI filters (erosion, dilatation, closing, opening): the number of ROIs"), count),
                                             defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    /// Ends the brush filter sheet; its OK button (tag 1) runs the filter on
    /// the selected brush ROI, or on every ROI of its name. The locked ones
    /// stay as they are, and an alert says how many did.
    static func endFilterSheet(_ sender: Any?, in viewer: ViewerController) {
        viewer.horos_brushROIFilterOptionsWindow?.orderOutAndEndSheet()

        guard ViewerSender.tag(sender) != 0 else { return }
        let selectedROI = viewer.selectedROI()

        let wait = WaitRendering(NSLocalizedString("Processing...", comment: ""))
        wait?.showWindow(viewer)
        let radius = Int(viewer.horos_structuringElementRadiusSlider?.intValue ?? 0)
        let chosen: [ROI]
        if (viewer.horos_brushROIFilterOptionsAllWithSameName?.state ?? .off) == .off {
            guard let selectedROI else {
                // [NSArray arrayWithObject: nil], as the Objective-C sent it.
                NSException(name: .invalidArgumentException,
                            reason: "*** -[NSArray initWithObjects:count:]: attempt to insert nil object from objects[0]", userInfo: nil).raise()
                return
            }
            chosen = [selectedROI]
        } else {
            chosen = (viewer.rois(withName: selectedROI?.name, in4D: true) as? [Any] ?? []).compactMap { $0 as? ROI }
        }
        viewer.applyMorphology(chosen.filter { !$0.locked }, action: viewer.horos_morphoFunction, radius: radius, sendNotification: true)
        wait?.close()
        // A ROI shown on several images is one.
        let locked = Set(chosen.filter { $0.locked && $0.type == .tPlain }.map { ObjectIdentifier($0) })
        if !locked.isEmpty { tellLocked(locked.count) }
    }

    /// Chooses the filter of the menu item (tag 0 erode, 1 dilate, 2 close,
    /// 3 open) and asks for its radius, for a selected brush ROI that is not locked.
    static func beginFilterSheet(_ sender: Any?, in viewer: ViewerController) {
        viewer.horosLoadViewerPanels()

        let selectedROI = viewer.selectedROI()

        viewer.horos_morphoFunction = BrushROIOperations.Morphology(tag: ViewerSender.tag(sender))?.rawValue

        if let selectedROI, selectedROI.type == .tPlain {
            guard !selectedROI.locked else { return tellLocked(1) }
            viewer.add(toUndoQueue: "roi")

            if let options = viewer.horos_brushROIFilterOptionsWindow {
                viewer.window?.beginSheet(options, completionHandler: nil)
            }
        } else {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Brush ROI Error", comment: ""),
                                            message: NSLocalizedString("Select a Brush ROI before to run the filter.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    /// Whether a ROI of `type` can become a brush.
    private static func outlinesArea(_ type: ToolMode) -> Bool {
        type == .tCPolygon || type == .tOPolygon || type == .tPencil || type == .tOval
    }

    /// A brush ROI of the area of a closed or open polygon, a pencil or an
    /// oval ROI (as a closed polygon), nil when it is empty. The ROI given is
    /// left as it is.
    static func brush(from selectedROI: ROI, in viewer: ViewerController) -> ROI? {
        guard outlinesArea(selectedROI.type) else { return nil }
        var outline = selectedROI
        if selectedROI.type == .tOval {
            guard let copy = selectedROI.copy() as? ROI else { return nil }
            // It is in no list: nothing is told of it when it goes.
            copy.isUnlistedCopy = true
            // A locked ROI takes no points.
            copy.locked = false
            let points = copy.points
            copy.type = .tCPolygon
            copy.points = points
            outline = copy
        }

        var s = NSSize.zero
        var o = NSPoint.zero
        guard let texture = DCMPix.mapFromPolygonROI(outline, size: &s, origin: &o) else { return nil }
        defer { free(texture) }
        let pix = viewer.horos_imageView?.curDCM
        let brush = ROI(texture: texture, textWidth: Int32(s.width), textHeight: Int32(s.height), textName: "",
                        positionX: Int32(o.x), positionY: Int32(o.y),
                        spacingX: Float(pix?.pixelSpacingX ?? 0), spacingY: Float(pix?.pixelSpacingY ?? 0),
                        imageOrigin: DCMPix.originCorrected(accordingToOrientation: pix))
        // NO means that the ROI is NOT empty.
        return brush?.reduceTextureIfPossible() == false ? brush : nil
    }

    /// A closed polygon of `numPoints` points along the contour of a brush ROI,
    /// without points when the brush has no contour.
    static func polygon(from selectedROI: ROI, numPoints: Int32, in viewer: ViewerController) -> ROI? {
        guard selectedROI.type == .tPlain else { return nil }
        let polygon = viewer.horosMakeROI(.tCPolygon)

        // The contour of a mask is open where it touches the edge: it is drawn with a pixel of margin.
        let mask = ROIBrushMask.addingMargin(1, to: selectedROI.textureBuffer, width: selectedROI.textureWidth, height: selectedROI.textureHeight)
        defer { free(mask) }
        let contour = ITKSegmentation3D.extractContour(mask, width: Int(selectedROI.textureWidth) + 2,
                                                       height: Int(selectedROI.textureHeight) + 2, numPoints: Int(numPoints)) as? [Any] ?? []
        let points = BrushROIOperations.polygonPoints(contour: contour.compactMap { ($0 as? MyPoint)?.point },
                                                      maskCorner: (selectedROI.textureUpLeftCornerX - 1, selectedROI.textureUpLeftCornerY - 1),
                                                      numPoints: Int(numPoints)) { ROI.pointBetweenPoint($0, and: $1, ratio: $2) }
        polygon?.points = ViewerROIInterchange.myPoints(points)
        return polygon
    }

    /// The separate regions of a brush, the largest first, each a brush of its
    /// own that is in no list; the ROI itself when it is of one region, or no
    /// brush.
    static func regions(of brush: ROI) -> [ROI] {
        guard brush.type == .tPlain else { return [brush] }
        let regions = BrushROIOperations.regions(of: brush.textureBuffer, width: Int(brush.textureWidth), height: Int(brush.textureHeight))
        guard regions.count > 1 else { return [brush] }
        return regions.compactMap { region in
            // A copy with the mask of the same size, which the region's pixels index.
            guard let part = brush.undoCopy(), let mask = part.textureBuffer else { return nil }
            part.isUnlistedCopy = true
            mask.update(repeating: 0, count: Int(part.textureWidth) * Int(part.textureHeight))
            for pixel in region { mask[pixel] = 0xFF }
            // The contour of a region is open where it touches the edge of the mask.
            part.addMargin(toBuffer: 1)
            _ = part.reduceTextureIfPossible()
            return part
        }
    }

    /// The closed polygons of 100 points along the regions of a brush ROI,
    /// one for each; none when a region has no contour, so that the brush is
    /// not replaced by less than it is. The plug-ins' conversion,
    /// -convertBrushROItoPolygon:numPoints:, answers one ROI, that of the
    /// largest region.
    private static func polygons(from brush: ROI, in viewer: ViewerController) -> [ROI] {
        let regions = regions(of: brush)
        let polygons = regions.compactMap { viewer.convertBrushROItoPolygon($0, numPoints: 100) }.filter { ($0.points?.count ?? 0) > 0 }
        guard polygons.count == regions.count else { return [] }
        // The colour tells that they belong together.
        if regions.count > 1 { for polygon in polygons { polygon.setColor(brush.rgbcolor, globally: false) } }
        return polygons
    }

    /// Whether the brushes among `rois` to be converted may lose their holes,
    /// which a polygon cannot represent: asked once, when any has one.
    private static func mayFillHoles(of rois: [ROI], in viewer: ViewerController) -> Bool {
        let pierced = rois.filter { roi in
            roi.type == .tPlain && !roi.locked && viewer.imageIndexOfROI(roi) >= 0
                && BrushROIOperations.hasHole(in: roi.textureBuffer, width: Int(roi.textureWidth), height: Int(roi.textureHeight))
        }
        if pierced.isEmpty { return true }
        return HorosAlertPanel.runInformational(title: NSLocalizedString("Convert Between Polygon / Brush ROIs", comment: ""),
                                                message: String(format: NSLocalizedString("Brush ROIs with holes: %d. A polygon cannot represent a hole: if you continue, the holes will be filled.", comment: "Convert Between Polygon / Brush ROIs: the number of ROIs"), pierced.count),
                                                defaultButton: NSLocalizedString("Continue", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil) == HorosAlertDefaultResponse
    }

    /// The index of the image of the current time point whose list holds
    /// `roi`, -1 when none does.
    static func imageIndex(of roi: ROI?, in viewer: ViewerController) -> Int32 {
        let movie = Int(viewer.horos_curMovieIndex)
        guard let slices = ViewerROISlices(viewer, movie: movie) else { return -1 }
        let imageCount = viewer.horos_pixList(at: movie)?.count ?? 0
        for x in 0..<imageCount where x < slices.count {
            if slices.rois(at: x).contains(where: { $0 === roi }) { return Int32(x) }
        }
        return -1
    }

    /// Merges the brush ROIs of `rois` into the last of them, announcing and
    /// then removing each of the others, and announces the change of the last.
    static func merge(_ rois: [Any], remove: (ROI) -> Void) {
        let brushes = rois.compactMap { $0 as? ROI }
        guard let plan = BrushROIOperations.mergePlan(isBrush: brushes.map { $0.type == .tPlain }) else { return }
        let target = brushes[plan.target]

        for index in plan.merged {
            target.merge(withTexture: brushes[index])
        }
        target.editByHand()

        for index in plan.merged {
            ViewerROIEdits.post(.OsirixRemoveROI, brushes[index])
            remove(brushes[index])
        }
        if !plan.merged.isEmpty { ViewerROIEdits.post(.OsirixROIChange, target) }
    }

    /// Merges the brush ROIs of `rois`, ROIs of the image whose list is
    /// `list`, except the locked ones, which stay as they are. The locked
    /// brushes left out of a merge; none when no brush was there to merge.
    @discardableResult
    static func mergeUnlocked(_ rois: [Any], of list: NSMutableArray?, in viewer: ViewerController) -> Set<ObjectIdentifier> {
        viewer.mergeBrushROI(nil, rois: rois.filter { ($0 as? ROI)?.locked != true }, roiList: list)
        let brushes = rois.compactMap { $0 as? ROI }.filter { $0.type == .tPlain }
        guard brushes.contains(where: { !$0.locked }) else { return [] }
        return Set(brushes.filter { $0.locked }.map { ObjectIdentifier($0) })
    }

    /// Merges the selected brush ROIs of the image shown that are not locked,
    /// and answers the locked ones left out. With two or more to merge, the
    /// ROIs as they are go in the undo queue first, unless the caller has
    /// recorded the state its whole work is undone to.
    @discardableResult
    static func mergeSelected(in viewer: ViewerController, recordsUndo: Bool = true) -> Set<ObjectIdentifier> {
        let selected = viewer.selectedROIs() as? [Any] ?? []
        let brushes = selected.compactMap { $0 as? ROI }.filter { $0.type == .tPlain && !$0.locked }
        if recordsUndo, brushes.count > 1 { viewer.add(toUndoQueue: "roi") }
        let slices = ViewerROISlices(viewer, movie: Int(viewer.horos_curMovieIndex))
        return mergeUnlocked(selected, of: slices?.list(at: Int(viewer.horos_imageView?.curImage ?? 0)), in: viewer)
    }

    /// Says how many brushes a merge left out because they are locked.
    static func tellNotMerged(_ count: Int) {
        _ = HorosAlertPanel.runInformational(title: NSLocalizedString("Brush ROIs", comment: ""),
                                             message: String(format: NSLocalizedString("Locked ROIs, not merged: %d. Unlock them to merge them.", comment: "Region growing merged with the existing brush ROIs: the number of ROIs left as they are"), count),
                                             defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    /// Turns the ROIs the "apply to" window chooses into brushes, or the
    /// brushes into polygons of 100 points, one for each region, as one undo
    /// step. The conversion replaces a ROI, so a locked one stays, and an alert
    /// says how many did.
    static func convertBrushPolygon(in viewer: ViewerController) {
        viewer.add(toUndoQueue: "roi")
        viewer.horos_imageView?.stopROIEditingForce(true)

        for movie in 0..<Int(viewer.horos_maxMovieIndex) {
            viewer.saveROI(movie)
        }

        let selectedROIs = (viewer.roiApplyWindow(viewer) as? [Any] ?? []).compactMap { $0 as? ROI }
        guard mayFillHoles(of: selectedROIs, in: viewer) else { return }
        let movie = Int(viewer.horos_curMovieIndex)
        let slices = ViewerROISlices(viewer, movie: movie), images = viewer.horos_pixList(at: movie)
        var locked: Set<ObjectIdentifier> = []

        for selectedROI in selectedROIs {
            let index = Int(viewer.imageIndexOfROI(selectedROI))
            guard index >= 0 else { continue }
            guard !selectedROI.locked else {
                if selectedROI.type == .tPlain || outlinesArea(selectedROI.type) { locked.insert(ObjectIdentifier(selectedROI)) }
                continue
            }

            let newROIs = selectedROI.type == .tPlain
                ? polygons(from: selectedROI, in: viewer)
                : [viewer.convertPolygonROItoBrush(selectedROI)].compactMap { $0 }
            guard !newROIs.isEmpty else { continue }

            // Add the new ROIs
            for newROI in newROIs {
                // Made for the image shown.
                if let pix = images?[index] as? DCMPix { newROI.takePixels(of: pix) }
                selectedROI.curView?.roiSet(newROI)
                slices?.list(at: index)?.add(newROI)
                newROI.roImode = Int(ROI_selected)
                newROI.name = selectedROI.name
                newROI.comments = selectedROI.comments
            }

            // Remove the old ROI
            ViewerROIEdits.post(.OsirixRemoveROI, selectedROI)
            slices?.list(at: index)?.remove(selectedROI)
        }

        if let view = viewer.horos_imageView {
            view.setIndex(view.curImage)
        }

        if !locked.isEmpty {
            _ = HorosAlertPanel.runInformational(title: NSLocalizedString("Convert Between Polygon / Brush ROIs", comment: ""),
                                                 message: String(format: NSLocalizedString("Locked ROIs, not converted: %d. Unlock them to convert them.", comment: "Convert Between Polygon / Brush ROIs: the number of ROIs"), locked.count),
                                                 defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }
}
