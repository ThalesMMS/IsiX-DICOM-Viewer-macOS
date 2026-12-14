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
import IsiXROI

/// What DCMView's ROI editing reads of its ROIs for IsiXROI's rules, and
/// what it does with their answers to the ROIs, which stay the app's: the
/// ROIs of a list, their points, their modes as a ROIEditingSession, the
/// view's geometry for the ROI selector, the repulsor's edits applied, and
/// the endpoints of the two-click Length.
@MainActor
enum ViewROIEditing {

    /// With this preference, the image of a ROI added in a 2D viewer becomes a key image.
    static let markROIImageAsKeyImage = PreferenceKey<Bool>("markROIImageAsKeyImage")

    static var marksROIImageAsKeyImage: Bool {
        PreferencesSource.process.preferences[markROIImageAsKeyImage]
    }

    // MARK: - ROIs and points

    /// A plugin can release the last reference inside removeObjects(at:).
    /// Even an address comparison would retain elements while iterating the
    /// changing list. Let the next draw read it, even when it is now empty.
    nonisolated static func invalidateAfterRemoval(_ view: DCMView) {
        @MainActor func invalidate(_ view: DCMView) {
            if view.horos_curRoiList != nil && !view.needsDisplay { view.needsDisplay = true }
        }

        if Thread.isMainThread {
            MainActor.assumeIsolated { invalidate(view) }
        } else {
            DispatchQueue.main.async { [weak view] in
                if let view { invalidate(view) }
            }
        }
    }

    /// The ROIs of a list (an image's list, a copy of it, a selection), in order.
    static func rois(_ list: Any?) -> [ROI] {
        ((list as AnyObject?) as? [AnyObject])?.compactMap { $0 as? ROI } ?? []
    }

    /// A point of a ROI's list of points.
    static func point(_ object: Any) -> CGPoint {
        (object as? MyPoint)?.point ?? .zero
    }

    /// The points of a list of points (a ROI's points, its spline).
    static func points(_ list: Any?) -> [CGPoint] {
        ((list as AnyObject?) as? [AnyObject])?.map(point) ?? []
    }

    /// The ROIs, as the editing rules see them.
    static func session(_ rois: [ROI]) -> ROIEditingSession {
        ROIEditingSession(items: rois.map {
            ROIEditingSession.Item(mode: $0.roImode, hidden: $0.hidden, locked: $0.locked, selectable: $0.selectable)
        })
    }

    /// The dictionary a property list file holds, as
    /// -[NSDictionary initWithContentsOfFile:] read it: nil when the file is
    /// not a property list or its root not a dictionary.
    static func propertyList(atPath path: String) -> [AnyHashable: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [AnyHashable: Any]
    }

    // MARK: - ROI selector

    /// The view's geometry, so that the selector touches a ROI where the
    /// view draws it: lineIntersectsRect and +[DCMPix IsPoint:inPolygon:size:],
    /// as the selector asked them, and the crossing of two segments that
    /// +[DCMView intersectionBetweenTwoLinesA1:A2:B1:B2:result:] answers from
    /// IsiXImaging's LineGeometry (the class method is the view's, isolated to
    /// the main actor). lineIntersectsRect is also a function of the former
    /// plugin SDK, which this call keeps in the application.
    struct SelectorGeometry: ROISelectorGeometry {
        func segment(from start: CGPoint, to end: CGPoint, intersects rect: CGRect) -> Bool {
            lineIntersectsRect(start, end, rect)
        }

        func polygon(_ polygon: [CGPoint], contains point: CGPoint) -> Bool {
            var corners = polygon
            return corners.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return false }
                return DCMPix.isPoint(point, inPolygon: base, size: Int32(truncatingIfNeeded: buffer.count))
            }
        }

        func segment(_ a1: CGPoint, _ a2: CGPoint, crosses b1: CGPoint, _ b2: CGPoint) -> Bool {
            LineGeometry.intersection(a1: a1, a2: a2, b1: b1, b2: b2) != nil
        }
    }

    /// A ROI as the selector tests it.
    static func selectorShape(of roi: ROI, in region: ROISelectorRegion, scale: Float) -> ROISelectorRegion.Shape {
        let type = roi.type.rawValue
        switch region.shapeKind(type: type) {
        case .text: return .text(roi.rect, scale: scale)
        case .rectangle: return .rectangle(roi.rect)
        // An empty 2D point raises here, as -objectAtIndex: did.
        case .point: return .point(point(roi.points.object(at: 0)))
        case .contour: return .contour(points(roi.splinePoints()), closed: ROISelectorRegion.isClosed(type: type))
        }
    }

    // MARK: - Repulsor

    /// Pushes the points of `roi` out of the repulsor's circle: the edits
    /// made, in order, to the ROI's own points (or to a 2D point's rectangle).
    /// Each point pushed turns a Length into an open polygon, recomputes the
    /// ROI, forgets that it was generated by morphing, and announces the change.
    static func repulse(_ roi: ROI, with repulsor: ROIRepulsor) {
        let list = roi.points
        for edit in repulsor.edits(points: points(list), type: roi.type.rawValue) {
            switch edit {
            case .move(let index, let dx, let dy):
                (list?.object(at: index) as? MyPoint)?.move(dx, dy)
            case .moveRect(let dx, let dy):
                roi.rect = NSOffsetRect(roi.rect, CGFloat(dx), CGFloat(dy))
            case .remove(let index):
                list?.removeObject(at: index)
            case .insert(let point, let index):
                list?.insert(MyPoint(point: point), at: index)
            case .pushed:
                if roi.type == .tMesure {
                    roi.type = .tOPolygon
                }
                roi.recompute()
                if roi.commentsString?.isEqual(to: "morphing generated") ?? false {
                    roi.commentsString = ""
                }
                ROIEventEmitter.changed(roi)
            }
        }
    }

    /// The Viewers settings' choice: on, a click of the Length tool places an
    /// end of a measure; off, the tool measures only where it is dragged.
    static var twoClickLength: Bool {
        PreferencesSource.process.preferences[ViewerPreferences.twoClickLengthMeasurement]
    }

    // MARK: - Two-click Length

    /// An object compared as Objective-C compares it, with -isEqual:.
    struct ObjectValue: Equatable {
        let object: NSObject

        static func == (a: ObjectValue, b: ObjectValue) -> Bool {
            a.object.isEqual(b.object)
        }
    }

    typealias LengthPlacement = TwoClickLengthPlacement<ObjectValue>

    /// Whether the pending first point of a two-click Length waits for thin
    /// slices on the image shown: a slab takes the second point on the image
    /// of the first, and on any other image has to give way to thin slices.
    /// `firstImage` and `firstReference` are the first point's image index and reference.
    @MainActor static func lengthWaitsForThinSlices(firstImage: Any?, firstReference: Any?, image: Int, pix: DCMPix?) -> Bool {
        guard (pix?.stack ?? 0) > 1 else { return false }
        let sameImage = (firstImage as? NSObject)?.isEqual(NSNumber(value: image)) ?? false
        let sameReference = (firstReference as? NSObject)?.isEqual(HorosVolumeLengthROI.reference(for: pix)) ?? false
        return !(sameImage && sameReference)
    }

    /// An endpoint of the two-click Length, from the dictionary the view
    /// keeps for it: where it was clicked, on which image and time point,
    /// the image's reference, and the series and frame of reference when the
    /// image has patient geometry.
    static func lengthEndpoint(_ dictionary: [AnyHashable: Any]?) -> LengthPlacement.Endpoint? {
        guard let dictionary else { return nil }
        let patient: LengthPlacement.Patient?
        if let series = dictionary["series"] as? String, let frameOfReference = dictionary["frameOfReference"] as? String {
            patient = LengthPlacement.Patient(series: series, frameOfReference: frameOfReference)
        } else {
            patient = nil
        }
        return LengthPlacement.Endpoint(imagePoint: (dictionary["imagePoint"] as? NSValue)?.pointValue ?? .zero,
                                        imageIndex: (dictionary["imageIndex"] as? NSNumber)?.intValue ?? Int.min,
                                        temporalIndex: (dictionary["temporalIndex"] as? NSNumber)?.intValue ?? Int.min,
                                        reference: (dictionary["reference"] as? NSObject).map(ObjectValue.init),
                                        patient: patient,
                                        onSlab: (dictionary["onSlab"] as? NSNumber)?.boolValue ?? false)
    }

    // MARK: - Changing the image while drawing

    /// The edition stopped before `view` shows the image at `index`, except
    /// for the polygon or angle being drawn between two clicks when it goes
    /// with the image (ROIEditingSession.carriesDrawnROI): that one is taken
    /// off the list of the image it was drawn on and returned, for
    /// `settleCurrentROI(_:kept:carried:)` to put on the image shown.
    static func stopEditing(_ view: DCMView, beforeShowing index: Int) -> ROI? {
        if drawnROIStays(view, for: index) { return nil }
        let carried = drawnROILeavingImage(view, for: index)
        view.stopROIEditing()
        return carried
    }

    /// Whether `view` is about to show again the image it shows, with a
    /// polygon or angle being drawn on it between two clicks
    /// (ROIEditingSession.keepsDrawnROI): the edition goes on. A wheel event
    /// that turns no image shows the image again, and a trackpad gesture
    /// begins with one.
    private static func drawnROIStays(_ view: DCMView, for index: Int) -> Bool {
        guard let roi = view.horos_curROI, roi.roImode == Int(ROI_drawing), view.horos_drawingROI, view.is2DViewer(),
              let shown = view.curDCM, let pixList = view.horos_dcmPixList, pixList.count > 0, index > -1,
              let roiLists = view.horos_dcmRoiList, let list = view.horos_curRoiList,
              list.indexOfObjectIdentical(to: roi) != NSNotFound else { return false }

        let destination = SeriesDisplay.clampedIndex(index, count: pixList.count)
        guard let listed = SeriesDisplay.listedIndex(destination, count: roiLists.count),
              (roiLists.object(at: listed) as AnyObject) === list,
              (pixList.object(at: destination) as AnyObject) === shown else { return false }

        return ROIEditingSession.keepsDrawnROI(ROIEditingSession.DrawnROI(mode: roi.roImode, type: Int(roi.type.rawValue),
                                                                          aliased: roi.isAliased, betweenSlices: roi is HorosVolumeLengthROI))
    }

    /// Once the image's ROIs are listed: the current ROI is let go unless the
    /// image lists it, and the ROI carried from the former image goes on this
    /// one, still being drawn from the point the mouse is over.
    static func settleCurrentROI(_ view: DCMView, kept: Bool, carried: ROI?) {
        if !kept { view.horos_curROI = nil }
        guard let roi = carried, let list = view.horos_curRoiList, let pix = view.curDCM else { return }
        if list.indexOfObjectIdentical(to: roi) == NSNotFound {
            list.add(roi)
        }
        // In front of the image's ROIs, as when it was started.
        inputMessages(view.windowController())?.inputBringToFrontROI(roi)
        roi.pix = pix
        roi.curView = view
        roi.recompute()
        view.horos_curROI = roi
        view.horos_drawingROI = true
        noteDrawnAcrossImages(roi)
        ROIEventEmitter.changed(roi)
    }

    private static func drawnROILeavingImage(_ view: DCMView, for index: Int) -> ROI? {
        // Most image changes have no ROI being drawn: that is asked first.
        guard let roi = view.horos_curROI, roi.roImode == Int(ROI_drawing), view.is2DViewer(), let from = view.curDCM,
              let pixList = view.horos_dcmPixList, pixList.count > 0, index > -1,
              let roiLists = view.horos_dcmRoiList, let list = view.horos_curRoiList,
              roiLists.indexOfObjectIdentical(to: list) != NSNotFound,
              list.indexOfObjectIdentical(to: roi) != NSNotFound else { return nil }

        let destination = SeriesDisplay.clampedIndex(index, count: pixList.count)
        guard let listed = SeriesDisplay.listedIndex(destination, count: roiLists.count),
              (roiLists.object(at: listed) as AnyObject) !== list,
              let to = pixList.object(at: destination) as? DCMPix else { return nil }

        let drawn = ROIEditingSession.DrawnROI(mode: roi.roImode, type: Int(roi.type.rawValue),
                                               aliased: roi.isAliased, betweenSlices: roi is HorosVolumeLengthROI)
        let sameSeries = from.seriesObj()?.objectID == to.seriesObj()?.objectID
        guard ROIEditingSession.carriesDrawnROI(drawn, from: grid(of: from), to: grid(of: to), sameSeries: sameSeries) else {
            return nil
        }

        list.removeObject(identicalTo: roi)
        view.horos_curROI = nil
        return roi
    }

    private static func grid(of pix: DCMPix) -> ROIEditingSession.ImageGrid {
        var orientation = [Double](repeating: 0, count: 9)
        pix.orientationDouble(&orientation)
        let origin = DCMPix.originCorrected(accordingToOrientation: pix)
        return ROIEditingSession.ImageGrid(width: Int(pix.pwidth), height: Int(pix.pheight),
                                           spacingX: Double(pix.pixelSpacingX), spacingY: Double(pix.pixelSpacingY),
                                           originX: Double(origin.x), originY: Double(origin.y), orientation: orientation)
    }
}
