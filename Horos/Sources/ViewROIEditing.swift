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
import UniformTypeIdentifiers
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

    // MARK: - Thickness

    /// Makes the lines of the selected ROIs of the image thicker or thinner,
    /// as one undo step unless each is at the end of the range already.
    static func changeThickness(by change: Float, in view: DCMView) {
        let selected = (view.horos_curRoiList ?? []).compactMap { $0 as? ROI }.filter { $0.roImode == Int(ROI_selected) }
        if selected.contains(where: { (1...20).contains($0.thickness + change) }) {
            (view.windowController() as? OSIWindowController)?.add(toUndoQueue: "roi")
        }
        for roi in selected { roi.thickness += change }
        view.display()
    }

    // MARK: - Selection

    /// The selected ROIs of the series `viewer` shows, when images other than
    /// the one of `view` have some; nil when only that one does.
    static func selectionPastTheImage(of view: DCMView, in viewer: ViewerController?) -> ROICommandReach<ROI>? {
        guard let viewer, view.is2DViewer() else { return nil }
        let reach = ViewerROISelection.reach(in: viewer, shown: Int(view.curImage)) { $0.roImode == Int(ROI_selected) }
        return reach.goesPastTheImage ? reach : nil
    }

    /// Asks where to save the selected ROIs: those of the image of `view` as
    /// a .roi file or, when other images of the series have some, all of them
    /// with their images.
    static func saveSelected(of view: DCMView, in viewer: ViewerController?) {
        if let viewer, let reach = selectionPastTheImage(of: view, in: viewer) {
            return ViewerROIFiles.chooseAndSaveSelected(reach, of: viewer)
        }
        let selected = rois(view.horos_curRoiList).filter { $0.roImode == Int(ROI_selected) }
        guard let first = selected.first else {
            HorosAlertPanel.runCritical(title: NSLocalizedString("ROIs Save Error", comment: ""),
                                        message: NSLocalizedString("No ROI(s) selected to save!", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }
        let panel = NSSavePanel()
        panel.canSelectHiddenExtension = false
        panel.allowedContentTypes = [UTType(filenameExtension: "roi")!]
        panel.nameFieldStringValue = first.name ?? ""
        panel.begin { result in
            // Compatibility: .roi is a typedstream shared with released Horos/OsiriX.
            guard result == .OK, let path = panel.url?.path else { return }
            ViewerROIInterchange.saveArchive(NSMutableArray(array: selected), toFile: path)
        }
    }

    // MARK: - ROIs and points

    /// All views receive removal notices. A temporary ROI released by a
    /// drawing plugin must not schedule another frame in this or a peer view.
    static var drawingDepth = 0

    /// A plugin can release the last reference inside removeObjects(at:).
    /// Even an address comparison would retain elements while iterating the
    /// changing list. Let the next draw read it, even when it is now empty.
    nonisolated static func invalidateAfterRemoval(_ view: DCMView) {
        @MainActor func invalidate(_ view: DCMView) {
            guard drawingDepth == 0 else { return }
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

    /// The images the ROIs of an XML file can go on: every time point of a
    /// 2D viewer, the images of the view elsewhere.
    @MainActor struct XMLImages {
        private let movies: [[ROIXMLPlacement.Image?]]
        private let movie: Int
        private let flipped: Bool

        /// `viewer` is the 2D viewer of `view`. The images are read by name
        /// only for `entries` that name theirs.
        init(of view: DCMView, in viewer: ViewerController?, for entries: [[AnyHashable: Any]]) {
            let lists = viewer.map { viewer in (0..<max(Int(viewer.maxMovieIndex()), 1)).map { viewer.pixList($0) as? [Any] } }
                ?? [view.horos_dcmPixList as? [Any]]
            let named = entries.contains { $0[ROIXMLPlacement.instanceKey] != nil }
            movies = lists.map { list in (list ?? []).map { named ? Self.image(of: $0 as? DCMPix) : nil } }
            movie = Int(viewer?.curMovieIndex() ?? 0)
            flipped = view.horos_flippedData
        }

        static func image(of pix: DCMPix?) -> ROIXMLPlacement.Image? {
            guard let pix, let uid = pix.imageObj()?.sopInstanceUID(), !uid.isEmpty else { return nil }
            return ROIXMLPlacement.Image(sopInstanceUID: uid, frame: pix.frameNo)
        }

        func destination(of entry: [AnyHashable: Any]) -> ROIXMLPlacement.Destination {
            let image = (entry[ROIXMLPlacement.instanceKey] as? String).map {
                ROIXMLPlacement.Image(sopInstanceUID: $0, frame: ViewerROIInterchange.integerValue(entry[ROIXMLPlacement.frameKey]))
            }
            return ROIXMLPlacement.destination(number: entry[ROIXMLPlacement.sliceKey].map(ViewerROIInterchange.integerValue), image: image,
                                               movies: movies, movie: movie, flipped: flipped)
        }
    }

    /// Why none of the ROIs of an XML file is read.
    enum XMLRefusal {
        /// It cannot be read, or is not a property list.
        case unreadable
        /// No entry has points.
        case noROIs
        /// It has a ROI of an image that is not here: it is of another series.
        case otherSeries

        @MainActor var error: NSError {
            switch self {
            case .unreadable:
                return ViewerROIInterchange.importError(ROIArchiveKind.unknown.rawValue, NSLocalizedString("The file could not be read as a ROI file in XML format.", comment: "A ROI file that was not imported"))
            case .noROIs:
                return ViewerROIInterchange.importError(ROIArchiveKind.empty.rawValue, NSLocalizedString("The file contains no ROIs.", comment: "A ROI file that was not imported"))
            case .otherSeries:
                return ViewerROIInterchange.importError(ROIAssociationStatus.missingReference.rawValue, NSLocalizedString("The file holds ROIs of images that are not in this series.", comment: "A ROI file that was not imported"))
            }
        }
    }

    /// The entries of the XML `files`, each with the image it goes on, and
    /// the files refused, none of whose entries is read.
    static func placedXML(ofFiles files: [Any], in view: DCMView, viewer: ViewerController?)
        -> (ready: [(entry: [AnyHashable: Any], destination: ROIXMLPlacement.Destination)], refused: [(file: String, reason: XMLRefusal)]) {
        var ready: [(entry: [AnyHashable: Any], destination: ROIXMLPlacement.Destination)] = [], refused: [(file: String, reason: XMLRefusal)] = []
        for case let file as String in files {
            guard let xml = propertyList(atPath: file) else {
                refused.append((file, .unreadable))
                continue
            }
            let entries = (xml["ROI array"] as? [Any])?.compactMap { $0 as? [AnyHashable: Any] } ?? [xml]
            guard entries.contains(where: { ($0["ROIPoints"] as? [Any])?.isEmpty == false }) else {
                refused.append((file, .noROIs))
                continue
            }
            let images = XMLImages(of: view, in: viewer, for: entries)
            let placed = entries.map { (entry: $0, destination: images.destination(of: $0)) }
            if placed.contains(where: { $0.destination == .missing }) { refused.append((file, .otherSeries)) } else { ready += placed }
        }
        return (ready, refused)
    }

    static func presentRefusedXML(_ files: [(file: String, reason: XMLRefusal)]) {
        for (file, reason) in files { ViewerROIInterchange.presentImportError(forPath: file, error: reason.error) }
    }

    /// The ROI an entry of an XML file describes, on `pix`, of the kind the
    /// file gives or its points tell; nil without points.
    static func roi(fromXML xml: [AnyHashable: Any], on pix: DCMPix?) -> ROI? {
        let vertices = (xml["ROIPoints"] as? [Any] ?? []).map { NSPointFromString($0 as? String ?? "") }
        guard let first = vertices.first else { return nil }
        let shape = ROIEditing.xmlShape(type: xml[ROIEditing.xmlTypeKey] as? String, points: vertices)

        let type: ToolMode
        switch shape {
        case .length: type = .tMesure
        case .point: type = .t2DPoint
        case .polygon: type = .tCPolygon
        case .rectangle: type = .tROI
        case .oval: type = .tOval
        case .kind(let name):
            let kind = ROIInterchangeType.from(name: name) ?? .closedPolygon
            type = ToolMode(rawValue: .init(truncatingIfNeeded: kind.rawValue)) ?? .tCPolygon
        }

        guard let roi = ROI(type: type, Float(pix?.pixelSpacingX ?? 0), Float(pix?.pixelSpacingY ?? 0),
                            DCMPix.originCorrected(accordingToOrientation: pix)) else { return nil }
        roi.name = xml["Name"] as? String
        roi.comments = xml["Comments"] as? String

        // The contour of a mask, and a polygon of a file without the key, are
        // smoothed as the preference says.
        if shape != .polygon, let smoothed = xml[ROIEditing.xmlSmoothedKey] as? Bool { roi.isSpline = smoothed }

        switch shape {
        case .rectangle(let frame), .oval(let frame): roi.rect = frame
        case .point: roi.rect = NSRect(origin: first, size: .zero)
        default: break
        }
        roi.points = ViewerROIInterchange.myPoints(vertices)
        return roi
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
                roi.editByHand()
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

    /// The names a ROI drawn in `view` cannot take: those of its series in a
    /// 2D viewer. The planes of a 3D MPR or of a curved MPR are not in a
    /// series' lists: there it is those of the three planes, and of the
    /// sections across the path of a curved MPR, the ROIs that wait for their
    /// plane to come back included. In an orthogonal MPR, and in
    /// the endoscopy window, it is those of its three views, on any slice or
    /// plane, and in the PET-CT window those of its three rows, on the
    /// slices of the series it leaves out too.
    static func namesInUse(around view: DCMView) -> [String] {
        var held = (view.horos_dcmRoiList ?? []).flatMap { rois($0) } + rois(view.curRoiList)
        switch view.window?.windowController {
        case let controller as MPRController:
            for plane in [controller.mprView1, controller.mprView2, controller.mprView3].compactMap({ $0 }) {
                held += rois(plane.curRoiList) + plane.planeROIs.waiting
            }
        case let controller as CPRController:
            for plane in [controller.mprView1, controller.mprView2, controller.mprView3].compactMap({ $0 }) {
                held += rois(plane.curRoiList) + plane.planeROIs.waiting
            }
            for section in [controller.topTransverseView, controller.middleTransverseView, controller.bottomTransverseView].compactMap({ $0 }) {
                held += rois(section.curRoiList) + section.planeROIs.waiting
            }
        case let window as OrthogonalMPRViewer:
            held += roisHeld(by: [window.controller])
        case let window as EndoscopyViewer:
            held += roisHeld(by: [window.mprController])
        case let window as OrthogonalMPRPETCTViewer:
            held += roisHeld(by: [window.CTController, window.PETCTController, window.PETController])
        default: break
        }
        return held.compactMap(\.name)
    }

    private static func roisHeld(by rows: [OrthogonalMPRController?]) -> [ROI] {
        let views = rows.flatMap { [$0?.originalView(), $0?.xReslicedView(), $0?.yReslicedView()] }.compactMap { $0 }
        let leftOut: [ROI] = rows.compactMap { $0?.roiListsOfSeries }.flatMap { lists in lists.flatMap { rois($0) } }
        return leftOut + views.flatMap { view in (view.horos_dcmRoiList ?? []).flatMap { rois($0) } + rois(view.curRoiList) + view.planeROIs.waiting }
    }

    /// When the last drawing ended, in the clock of the events (seconds since
    /// the system started), until the first click of another gesture.
    static var drawingEnded: TimeInterval?

    /// The number of the click among those of one gesture, as a ROI tool
    /// counts it. A drawing that its first click completed takes the second
    /// one too: a double-click on the last point ends an angle or an axis, as
    /// it ends a polygon, and does not open the window of the new ROI.
    ///
    /// The time tells the gesture: the first click on a window that is not the
    /// key one only activates it, and the view is given the second one alone.
    static func clickCount(_ count: Int, at time: TimeInterval? = nil) -> Int {
        if count <= 1 { drawingEnded = nil }
        guard let drawingEnded else { return count }
        let now = time ?? NSApp?.currentEvent?.timestamp ?? ProcessInfo.processInfo.systemUptime
        return now - drawingEnded <= NSEvent.doubleClickInterval * Double(count - 1) ? 1 : count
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
