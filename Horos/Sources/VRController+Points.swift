/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork


import Cocoa

/// The 3D points of the VR window, which are the 2D viewer's point ROIs (a
/// point added in 3D becomes a ROI of its slice, a ROI added or removed in 2D
/// a point of the view), and the ROI volumes it shows, one list per time.
extension VRController {

    // MARK: - 3D points

    @objc(add2DPoint::::)
    @discardableResult
    public final func add2DPoint(_ x: Float, _ y: Float, _ z: Float, _ mm: UnsafeMutablePointer<Float>!) -> Bool {
        // The default colour: a ROI keeps its own when given (0, 1, 2).
        return add2DPoint(x, y, z, mm, RGBColor(red: 0, green: 1, blue: 2))
    }

    /// A point ROI of the 2D viewer for the point at voxel (x, y, z) of the
    /// window's volume, whose position in millimetres is `mm`; `rgb` its colour
    /// unless it is (0, 1, 2).
    /// Answers whether the point was added, as later headers of the plugin SDK declare it.
    @objc(add2DPoint:::::)
    @discardableResult
    public final func add2DPoint(_ x: Float, _ y: Float, _ z: Float, _ mm: UnsafeMutablePointer<Float>!, _ rgb: RGBColor) -> Bool {
        // find the slice where we want to add the point
        guard let viewer2D = viewer2DStorage, let (sliceNumber, image, pixel) = viewerPlace(x, y, z, mm, in: viewer2D) else { return false }
        // Create the new 2D Point ROI
        guard let new2DPointROI = ROI(type: .t2DPoint, Float(image.pixelSpacingX), Float(image.pixelSpacingY),
                                      DCMPix.originCorrected(accordingToOrientation: image)) else { return false }
        // The colour is of this point alone, not of the next ROI drawn.
        if rgb.red != 0 || rgb.green != 1 || rgb.blue != 2 { new2DPointROI.setColor(rgb, globally: false) }
        new2DPointROI.rect = NSRect(origin: pixel, size: .zero)
        viewer2D.imageView()?.roiSet(new2DPointROI)
        // add the 2D Point ROI to the ROI list
        (viewer2D.roiList()?[sliceNumber] as? NSMutableArray)?.add(new2DPointROI)
        // add the ROI to our list
        roi2DPointsArray?.add(new2DPointROI)
        sliceNumber2DPointsArray?.add(NSNumber(value: sliceNumber))
        x2DPointsArray?.add(NSNumber(value: mm?[0] ?? 0))
        y2DPointsArray?.add(NSNumber(value: mm?[1] ?? 0))
        z2DPointsArray?.add(NSNumber(value: mm?[2] ?? 0))
        // notify the change
        ROIEventEmitter.changed(new2DPointROI)
        return true
    }

    /// Where a point of the window goes among the images of `viewer2D`. The
    /// voxel (x, y, z) is an image and a pixel of it while the viewer shows the
    /// window's own slices. After a change of plane it shows others, where the
    /// same numbers are another place of the patient: the point then goes by
    /// its position in millimetres. Nil outside the viewer's images.
    private func viewerPlace(_ x: Float, _ y: Float, _ z: Float, _ mm: UnsafeMutablePointer<Float>?,
                             in viewer2D: ViewerController) -> (slice: Int, image: DCMPix, pixel: NSPoint)? {
        guard let images = viewer2D.pixList() as? [DCMPix], let first = images.first else { return nil }
        if horosViewerShowsSeries() {
            let slice = Int(Double(z) + 0.5)
            guard slice >= 0 && slice < images.count else { return nil }
            return (slice, first, NSPoint(x: CGFloat(x), y: CGFloat(y)))
        }
        guard let mm, let place = MPRSourcePoint.place(SIMD3(mm[0], mm[1], mm[2]), in: images),
              place.pixel.x >= 0, place.pixel.x < CGFloat(place.image.pwidth),
              place.pixel.y >= 0, place.pixel.y < CGFloat(place.image.pheight) else { return nil }
        return place
    }

    /// The point ROI within a pixel (and a slice interval) of the position in
    /// millimetres (x, y, z), scaled by the view's factor, the nearest of them,
    /// removed from its slice; the view's point goes when the removal is notified back.
    @objc(remove2DPoint:::)
    public final func remove2DPoint(_ x: Float, _ y: Float, _ z: Float) {
        guard let viewer2D = viewer2DStorage, let firstDCMPix = viewer2D.pixList()?.object(at: 0) as? DCMPix,
              let points = roi2DPointsArray else { return }
        let factor = factor()
        let x = x / factor, y = y / factor, z = z / factor
        NSLog("%f %f %f", x, y, z)
        // A stack shown from its other end has a negative interval, one of two images none.
        let depth = max(abs(firstDCMPix.sliceInterval), firstDCMPix.pixelSpacingX)
        var found: Int?, nearest = Double.infinity
        for index in 0..<points.count {
            let sx = (x2DPointsArray?.object(at: index) as? NSNumber)?.floatValue ?? 0
            let sy = (y2DPointsArray?.object(at: index) as? NSNumber)?.floatValue ?? 0
            let sz = (z2DPointsArray?.object(at: index) as? NSNumber)?.floatValue ?? 0
            NSLog("%f %f %f", sx, sy, sz)
            // float against double, compared in double as before.
            let (dx, dy, dz) = (Double(x), Double(y), Double(z))
            if dx < Double(sx) + firstDCMPix.pixelSpacingX && dx > Double(sx) - firstDCMPix.pixelSpacingX
                && dy < Double(sy) + firstDCMPix.pixelSpacingY && dy > Double(sy) - firstDCMPix.pixelSpacingY
                && dz < Double(sz) + depth && dz > Double(sz) - depth {
                let offset = SIMD3(dx - Double(sx), dy - Double(sy), dz - Double(sz)), distance = (offset * offset).sum()
                if distance < nearest { (found, nearest) = (index, distance) }
            }
        }
        guard let index = found, let point = points.object(at: index) as? ROI else { return }
        // remove 2D Point on 2D viewer2D, from the slice that has it now: slices
        // added, removed or turned over since are not where they were recorded
        for movie in 0..<max(viewer2D.horos_movieCount, 0) {
            for list in viewer2D.horos_roiList(at: movie) ?? [] { (list as? NSMutableArray)?.removeObject(identicalTo: point) }
        }
        // notify; our lists lose it through -remove3DPoint:
        NotificationCenter.default.post(name: .OsirixRemoveROI, object: point, userInfo: nil)
        NotificationCenter.default.post(name: .OsirixUpdateView, object: nil, userInfo: nil)
    }

    /// The view's point of a ROI and its place in the lists: `slice`, the image
    /// of the 2D viewer it is on. The ROI's own image comes second, being the
    /// one on screen for a ROI that has not been shown yet.
    private func addPoint(of roi: ROI, in viewer2D: ViewerController, slice: Int) {
        let pix = viewer2D.pixList()?.object(at: slice) as? DCMPix ?? roi.pix
        var location = [Float](repeating: 0, count: 3)
        let point = roi.points?.object(at: 0) as? MyPoint
        pix?.convertX(point?.x ?? 0, pixY: point?.y ?? 0, toDICOMCoords: &location, pixelCenter: true)
        let x = Double(location[0]), y = Double(location[1]), z = Double(location[2])
        // add the 3D Point to the view
        vrView?.add3DPoint(x, y, z, roi.thickness, Float(Double(roi.rgbcolor.red) / 65535.0),
                           Float(Double(roi.rgbcolor.green) / 65535.0), Float(Double(roi.rgbcolor.blue) / 65535.0))
        vrView?.needsDisplay = true
        // add the 2D Point to our list
        roi2DPointsArray?.add(roi)
        sliceNumber2DPointsArray?.add(NSNumber(value: slice))
        x2DPointsArray?.add(NSNumber(value: Float(x)))
        y2DPointsArray?.add(NSNumber(value: Float(y)))
        z2DPointsArray?.add(NSNumber(value: Float(z)))
    }

    /// The view's points brought in line with the 2D viewer's point ROIs: the
    /// ones whose ROI is gone are removed, the ROIs not shown are added.
    public final func refresh3DPoints() {
        guard let viewer2D = viewer2DStorage else {
            for case let roi as ROI in (roi2DPointsArray?.copy() as? NSArray) ?? NSArray() { remove3DPointROI(roi) }
            return
        }
        let roiLists = (viewer2D.roiList() as NSArray?) ?? NSArray()
        var roisToBeRemoved: [ROI] = []
        for case let r as ROI in roi2DPointsArray ?? NSMutableArray() {
            let found = roiLists.contains { ($0 as? NSArray)?.contains(r) ?? false }
            if !found { roisToBeRemoved.append(r) }
        }
        for r in roisToBeRemoved { remove3DPointROI(r) }

        // Add all non-displayed points
        for (slice, list) in roiLists.enumerated() {
            for case let r as ROI in (list as? [Any]) ?? [] where r.type == .t2DPoint {
                if roi2DPointsArray?.contains(r) == false {
                    addPoint(of: r, in: viewer2D, slice: slice)
                }
            }
        }
    }

    /// A ROI selected in 2D: the points are refreshed and, for a point ROI of
    /// the window's own viewer, its point added again. The selection of every
    /// viewer comes here, and a point of another exam has no place in the volume.
    @objc(add3DPoint:)
    public final func add3DPoint(_ note: Notification!) {
        refresh3DPoints()
        guard let addedROI = note?.object as? ROI else { return }
        if roi2DPointsArray?.contains(addedROI) == true { remove3DPoint(note) }
        if addedROI.type == .t2DPoint, let viewer2D = viewer2DStorage,
           let slice = viewer2D.roiList()?.enumerated().first(where: { ($0.element as? [ROI])?.contains { $0 === addedROI } ?? false }) {
            addPoint(of: addedROI, in: viewer2D, slice: slice.offset)
        }
    }

    @objc(remove3DPointROI:)
    public final func remove3DPointROI(_ removedROI: ROI!) {
        guard let points = roi2DPointsArray else { return }
        let index = points.indexOfObjectIdentical(to: removedROI as Any)
        guard index != NSNotFound else { return }
        // remove the 3D Point in the SR view
        vrView?.remove3DPoint(at: UInt32(index))
        vrView?.needsDisplay = true
        // remove 2D point in our list
        points.removeObject(at: index)
        sliceNumber2DPointsArray?.removeObject(at: index)
        x2DPointsArray?.removeObject(at: index)
        y2DPointsArray?.removeObject(at: index)
        z2DPointsArray?.removeObject(at: index)
    }

    @objc(remove3DPoint:)
    public final func remove3DPoint(_ note: Notification!) {
        guard let removedROI = note?.object as? ROI, removedROI.type == .t2DPoint else { return }
        remove3DPointROI(removedROI)
    }

    @objc(roi2DPointsArray)
    public final func roi2DPointsArrayValue() -> NSMutableArray? { roi2DPointsArray }

    @objc(sliceNumber2DPointsArray)
    public final func sliceNumber2DPointsArrayValue() -> NSMutableArray? { sliceNumber2DPointsArray }

    // MARK: - ROI volumes

    /// Removal can arrive before a slice has been updated. Wait until the
    /// burst ends so an edit or an undo gives us a single coherent set.
    @objc final func sourceContourChanged(_ note: Notification) {
        guard !horos_windowWillClose, !horosViewerClosing else { return }
        if let roi = (note.userInfo?["ROI"] ?? note.object) as? ROI {
            guard roi.type == .tPlain || roi.type == .tPencil || roi.type == .tCPolygon else { return }
            editedContours.insert(ObjectIdentifier(roi))
        } else if note.name == .OsirixRecomputeROI || note.name == .OsirixROIChange {
            refreshAllContours = true
        }
        volumeRefresh?.cancel()
        volumeRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, !horos_windowWillClose, !horosViewerClosing,
                  horosViewerShowsSeries() else { return }
            rebuildROIVolumes(force: refreshAllContours)
        }
    }

    @objc(computeROIVolumes)
    public final func computeROIVolumes() {
        rebuildROIVolumes(force: true)
    }

    final func notifyVolumeManager() {
        NotificationCenter.default.post(name: ROIVolumeManagerController.volumesChanged, object: self)
    }

    /// A phase may have fewer structures, different names and a different
    /// order. Keep each actor with its own source contours.
    private func rebuildROIVolumes(force: Bool) {
        let edited = editedContours
        editedContours.removeAll()
        refreshAllContours = false
        var needsDisplay = false
        for m in 0..<Int(maxMovieIndex) {
            guard let list = roiVolumeLists[m] else { continue }
            let previous = list.compactMap { $0 as? ROIVolume }
            var groups = [String: [ROI]]()
            var names = [String]()
            if let source = viewer2DStorage, m < source.horos_movieCount {
                for roi in ViewerROIQueries.rois(in: source, movie: m, matching: {
                    $0.type == .tPlain || $0.type == .tPencil || $0.type == .tCPolygon
                }) {
                    guard let name = roi.name else { continue }
                    if groups[name] == nil { names.append(name) }
                    groups[name, default: []].append(roi)
                }
            }
            var updated = [ROIVolume]()
            for name in names {
                guard let contours = groups[name] else { continue }
                let old = previous.first { $0.name() as String == name }
                if !force, let old, old.matches(contours, excluding: edited) {
                    updated.append(old)
                    continue
                }
                let volume = ROIVolume(viewer: viewer2DStorage)
                volume.factor = factor()
                volume.sourceMovie = m
                volume.setROIList(contours)
                if let old { volume.setDisplayProperties(old.displayProperties()) }
                updated.append(volume)
            }
            guard !previous.elementsEqual(updated, by: { $0 === $1 }) else { continue }
            for item in previous where !updated.contains(where: { $0 === item }) {
                hideROIVolume(item)
            }
            list.setArray(updated)
            if m == Int(curMovieIndexStorage) {
                for item in updated where item.visible() && !previous.contains(where: { $0 === item }) {
                    displayROIVolume(item)
                }
                needsDisplay = true
            }
        }
        if needsDisplay {
            notifyVolumeManager()
            vrView?.needsDisplay = true
        }
    }

    public nonisolated override func roiVolumes() -> [Any]! {
        roiVolumeLists[Int(curMovieIndexStorage)].map { $0 as [AnyObject] }
    }

    /// The current time's volumes, the list itself.
    public nonisolated final func horosROIVolumeList() -> NSMutableArray? {
        roiVolumeLists[Int(curMovieIndexStorage)]
    }

    public override func displayROIVolume(_ v: Any!) {
        guard let volume = v as? ROIVolume, let actor = volume.roiVolumeActor().pointerValue,
              let renderer = vrView?.vtkRenderer() else { return }
        do {
            try IsiXVTKRendererProps.addProp(actor, toRenderer: renderer)
        } catch {
            NSLog("VRController: %@", error.localizedDescription)
        }
    }

    public override func hideROIVolume(_ v: Any!) {
        guard let volume = v as? ROIVolume, volume.isRoiVolumeActorComputed(), let actor = volume.roiVolumeActor().pointerValue,
              let renderer = vrView?.vtkRenderer() else { return }
        do {
            try IsiXVTKRendererProps.removeProp(actor, fromRenderer: renderer)
        } catch {
            NSLog("VRController: %@", error.localizedDescription)
        }
    }

    /// Every time's volumes hidden, and the visible ones of the current time shown.
    @objc(displayROIVolumes)
    public final func displayROIVolumes() {
        for m in 0..<Int(maxMovieIndex) {
            for volume in (roiVolumeLists[m] as? [Any]) ?? [] { hideROIVolume(volume) }
        }
        for item in roiVolumeLists[Int(curMovieIndexStorage)] ?? NSMutableArray() {
            if let volume = item as? ROIVolume, volume.visible() { displayROIVolume(volume) }
        }
    }

    @IBAction @objc(roiGetManager:)
    public final func roiGetManager(_ sender: Any!) {
        guard reconstructionSource?.allowsVolumeOperation() != false else { return }
        ROIVolumeManagerController.show(for: self)
    }

    /// A display property of a ROI volume changed: the volumes of the same
    /// name at the other times follow.
    @objc(updateROIVolume:)
    public final func updateROIVolume(_ notification: Notification!) {
        guard let changed = notification?.object as? ROIVolume,
              let key = notification?.userInfo?["key"] as? String,
              let value = changed.displayProperties()[key] as? NSObject else { return }
        let all = (0..<Int(maxMovieIndex)).flatMap { roiVolumeLists[$0] as? [ROIVolume] ?? [] }
        guard all.contains(where: { $0 === changed }) else { return }
        for other in all where other !== changed && other.name() == changed.name() {
            guard !value.isEqual(other.displayProperties()[key]) else { continue }
            switch (key, value) {
            case ("color", let color as NSColor): other.setColor(color)
            case ("red", let red as NSNumber): other.setRed(red.floatValue)
            case ("green", let green as NSNumber): other.setGreen(green.floatValue)
            case ("blue", let blue as NSNumber): other.setBlue(blue.floatValue)
            case ("opacity", let opacity as NSNumber): other.setOpacity(opacity.floatValue)
            case ("texture", let texture as NSNumber): other.setTexture(texture.boolValue)
            case ("visible", let visible as NSNumber): other.setVisible(visible.boolValue)
            default: break
            }
        }
    }
}
