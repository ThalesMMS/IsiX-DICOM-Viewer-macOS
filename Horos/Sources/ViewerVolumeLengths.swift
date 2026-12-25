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

/// The key of the volume length states associated with a viewer.
private let volumeLengthStatesKey = IdentityToken()

/// The volumetric lengths of a 2D viewer: one object per identifier, exposed
/// (aliased) on every image of its time point, and the state of each time
/// point that anchors them for saving, {anchors: {identifier: DicomImage},
/// anchor: the first image of the time point}. Slice lists contain aliases
/// only; the retained source image remains the persistence anchor after a
/// reslice. The states are associated with the viewer; the viewer passes
/// itself to each call, and nothing here keeps it, so that the release of its
/// series, which its deallocation reaches, can clear them.
@MainActor enum ViewerVolumeLengths {

    /// The states of a viewer's time points, by index.
    final class States {
        var byMovie: [Int: NSMutableDictionary] = [:]
    }

    /// The ROIs of the archive at `path`: none when there is no path or no
    /// file. Unlike an absent archive, an unreadable archive must never be
    /// replaced by an empty list when a generated view saves its volume
    /// measurements: it raises NSInvalidUnarchiveOperationException.
    static func archiveROIs(atPath path: String?) -> [Any] {
        guard let path, !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return [] }
        let data = SRAnnotation.roi(fromDICOM: path)
        let rois: Any? = data != nil ? RestrictedUnarchiver.unarchiveROIs(with: data) : RestrictedUnarchiver.unarchiveROIs(withFile: path)
        guard let array = rois as? [Any] else {
            NSException(name: .invalidUnarchiveOperationException, reason: "The existing ROI archive could not be read.", userInfo: nil).raise()
            return []
        }
        return array
    }

    /// Forgets the states of the viewer. Reached from the release of its
    /// series, also while it is deallocated: it only clears an association.
    static func clear(_ viewer: ViewerController) {
        objc_setAssociatedObject(viewer, volumeLengthStatesKey.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Forgets the volume lengths the viewer read and does not show any more,
    /// without deleting them: kept among its anchors, a save takes them for
    /// deleted here and writes the archive without them.
    static func forgetHidden(in viewer: ViewerController) {
        for movieIndex in 0..<Int(viewer.horos_maxMovieIndex) {
            guard let state = state(of: viewer, movieIndex: movieIndex, create: false) else { continue }
            let shown = Set(lengths(of: viewer, movieIndex: movieIndex).compactMap(\.volumeIdentifier))
            for (identifier, _) in anchors(of: viewer, movieIndex: movieIndex) where !shown.contains(identifier) {
                (state.object(forKey: "anchors") as? NSMutableDictionary)?.removeObject(forKey: identifier)
            }
            state.setObject(stored(of: viewer, movieIndex: movieIndex).filter { shown.contains($0.key) }, forKey: "stored" as NSString)
        }
    }

    /// The state of the time point `movieIndex`, made when `create` asks for it.
    static func state(of viewer: ViewerController, movieIndex: Int, create: Bool) -> NSMutableDictionary? {
        if movieIndex < 0 || movieIndex >= Int(MAX4D) { return nil }
        var states = objc_getAssociatedObject(viewer, volumeLengthStatesKey.key) as? States
        if states == nil && create {
            let made = States()
            objc_setAssociatedObject(viewer, volumeLengthStatesKey.key, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            states = made
        }
        guard let states else { return nil }
        if let state = states.byMovie[movieIndex] { return state }
        guard create else { return nil }
        let made = NSMutableDictionary(object: NSMutableDictionary(), forKey: "anchors" as NSString)
        if let anchor = viewer.horos_fileList(at: movieIndex)?.firstObject as? DicomImage {
            made.setObject(anchor, forKey: "anchor" as NSString)
        }
        states.byMovie[movieIndex] = made
        return made
    }

    /// The volume lengths of the time point `movieIndex`, one per identifier.
    static func lengths(of viewer: ViewerController, movieIndex: Int) -> [HorosVolumeLengthROI] {
        if movieIndex < 0 || movieIndex >= Int(MAX4D) { return [] }
        var result: [HorosVolumeLengthROI] = []
        var seen = Set<String>()
        for slice in ViewerROISlices(viewer, movie: movieIndex)?.all ?? [] {
            for case let length as HorosVolumeLengthROI in slice {
                if let identifier = length.volumeIdentifier, !identifier.isEmpty, seen.insert(identifier).inserted {
                    result.append(length)
                }
            }
        }
        return result
    }

    /// Ties `roi` to its anchor image (`anchor`, the one it had, or the
    /// first image of the time point), which its payload names.
    static func register(_ roi: HorosVolumeLengthROI, movieIndex: Int, anchor: DicomImage?, in viewer: ViewerController) {
        guard let identifier = roi.volumeIdentifier, !identifier.isEmpty else { return }
        let state = state(of: viewer, movieIndex: movieIndex, create: true)
        let anchors = state?.object(forKey: "anchors") as? NSMutableDictionary
        let anchor = anchor ?? (anchors?.object(forKey: identifier) ?? state?.object(forKey: "anchor")) as? DicomImage
        guard let anchor else { return }
        anchors?.setObject(anchor, forKey: identifier as NSString)
        name(anchor, in: roi)
    }

    /// Writes in the payload of `roi` the image it is stored with.
    private static func name(_ anchor: DicomImage, in roi: HorosVolumeLengthROI) {
        // The payload is copied as a dictionary, as the archive keeps it.
        let payload = (roi.volumeLength as NSDictionary?)?.mutableCopy() as? NSMutableDictionary
        if let uid = anchor.sopInstanceUID(), !uid.isEmpty { payload?.setObject(uid, forKey: "storageSOPInstanceUID" as NSString) }
        payload?.setObject(anchor.frameID ?? NSNumber(value: 0), forKey: "storageFrame" as NSString)
        roi.volumeLength = payload as? [AnyHashable: Any]
    }

    /// Registers `roi`, just read from the archive of `anchor`, and notes how
    /// it was read, to tell later what this viewer did to it.
    ///
    /// The payload names the time point it was measured at, which is a place
    /// in the viewer of then and not of the image: the same image is another
    /// time point, or the only one, when the series is opened another way. The
    /// length goes with its image, to the time point the image has here.
    static func registerRead(_ roi: HorosVolumeLengthROI, movieIndex: Int, anchor: DicomImage, in viewer: ViewerController) {
        roi.volumeLength?["temporalIndex"] = NSNumber(value: movieIndex)
        viewer.register(roi, movieIndex: movieIndex, anchor: anchor)
        guard let identifier = roi.volumeIdentifier, !identifier.isEmpty else { return }
        noteStored([identifier: edits(of: roi)], movieIndex: movieIndex, in: viewer)
    }

    /// What tells two states of a volume length apart: its payload and what
    /// else is edited (ROI.editedContent). The time point is no edit: it
    /// follows the image. Empty for a length that was deleted. In what is kept
    /// of a length as it was read, "upToDate" is its payload as this viewer
    /// brought it up to date, when it did.
    typealias Edits = [String: NSObject]

    static func edits(of roi: HorosVolumeLengthROI) -> Edits {
        ["payload": payload(of: roi), "content": (roi.editedContent() ?? Data()) as NSObject]
    }

    private static func payload(of roi: HorosVolumeLengthROI) -> NSObject {
        (roi.volumeLength ?? [:]).filter { $0.key as? String != "temporalIndex" } as NSObject
    }

    /// Whether `roi` is as it was read (`read`), or with nothing done since
    /// but its positions brought up to date as it entered the viewer, which
    /// each viewer does again: that is no edit.
    static func isUntouched(_ roi: HorosVolumeLengthROI, since read: Edits) -> Bool {
        let now = edits(of: roi)
        return now["content"] == read["content"] && (now["payload"] == read["payload"] || now["payload"] == read["upToDate"])
    }

    /// The volume lengths of the time point `movieIndex` as this viewer last
    /// read or saved them, by identifier. Kept in the state, which a reslice
    /// and a copy of the series take with them.
    static func stored(of viewer: ViewerController, movieIndex: Int) -> [String: Edits] {
        state(of: viewer, movieIndex: movieIndex, create: false)?.object(forKey: "stored") as? [String: Edits] ?? [:]
    }

    static func noteStored(_ lengths: [String: Edits], movieIndex: Int, in viewer: ViewerController) {
        guard !lengths.isEmpty else { return }
        let all = stored(of: viewer, movieIndex: movieIndex).merging(lengths) { _, new in new }
        state(of: viewer, movieIndex: movieIndex, create: true)?.setObject(all, forKey: "stored" as NSString)
    }

    /// Puts `roi` (aliased) on every image of the time point `movieIndex`, in
    /// place of the volume lengths of the same identifier.
    static func attach(_ roi: HorosVolumeLengthROI, movieIndex: Int, in viewer: ViewerController) {
        guard movieIndex >= 0, movieIndex < Int(MAX4D), let identifier = roi.volumeIdentifier, !identifier.isEmpty else { return }
        roi.isAliased = true
        let former = payload(of: roi)
        roi.bringPositionsUpToDate(with: viewer.horos_pixList(at: movieIndex)?.firstObject as? DCMPix)
        let entered = payload(of: roi)
        if entered != former, var read = stored(of: viewer, movieIndex: movieIndex)[identifier], read["payload"] == former {
            read["upToDate"] = entered
            noteStored([identifier: read], movieIndex: movieIndex, in: viewer)
        }
        guard let slices = ViewerROISlices(viewer, movie: movieIndex) else { return }
        for index in 0..<slices.count {
            removeLengths(from: slices, at: index) { $0.volumeIdentifier == identifier }
            slices.list(at: index)?.add(roi)
        }
    }

    /// Removes from the ROIs of image `index`, from the last, the volume
    /// lengths `matching` asks for.
    private static func removeLengths(from slices: ViewerROISlices, at index: Int, matching: (HorosVolumeLengthROI) -> Bool) {
        guard let slice = slices.list(at: index) else { return }
        var i = slice.count - 1
        while i >= 0 {
            if let existing = slice.object(at: i) as? HorosVolumeLengthROI, matching(existing) {
                slice.removeObject(at: i)
            }
            i -= 1
        }
    }

    /// Registers one volumetric Length and exposes the same object on all
    /// images of the time point `movieIndex`. Does not add an undo entry.
    static func add(_ roi: HorosVolumeLengthROI, movieIndex: Int, in viewer: ViewerController) {
        guard movieIndex >= 0, movieIndex < Int(viewer.horos_maxMovieIndex), let identifier = roi.volumeIdentifier, !identifier.isEmpty else { return }
        viewer.register(roi, movieIndex: movieIndex, anchor: nil)
        viewer.attach(roi, movieIndex: movieIndex)
        let current = movieIndex == Int(viewer.horos_curMovieIndex)
        if current { roi.curView = viewer.horos_imageView }
        let slice = current ? Int(viewer.horos_imageView?.curImage ?? 0) : 0
        postViewerNotification(.OsirixAddROI, viewer, ["ROI": roi, "sliceNumber": NSNumber(value: slice)])
        viewer.horos_imageView?.needsDisplay = true
    }

    /// Puts back the volume lengths and the state a snapshot of the time
    /// point `movieIndex` holds ({state, rois}).
    static func restore(_ snapshot: [AnyHashable: Any]?, movieIndex: Int, in viewer: ViewerController) {
        if movieIndex < 0 || movieIndex >= Int(MAX4D) { return }
        let state = state(of: viewer, movieIndex: movieIndex, create: true)
        state?.removeAllObjects()
        if let saved = snapshot?["state"] as? [AnyHashable: Any] { state?.addEntries(from: saved) }
        state?.setObject((state?.object(forKey: "anchors") as? NSDictionary)?.mutableCopy() ?? NSMutableDictionary(), forKey: "anchors" as NSString)
        if let slices = ViewerROISlices(viewer, movie: movieIndex) {
            for index in 0..<slices.count { removeLengths(from: slices, at: index) { _ in true } }
        }
        for case let roi as HorosVolumeLengthROI in snapshot?["rois"] as? [Any] ?? [] {
            viewer.register(roi, movieIndex: movieIndex, anchor: nil)
            viewer.attach(roi, movieIndex: movieIndex)
        }
    }

    /// The identifier of a volume length and its anchor image.
    typealias Anchor = (identifier: String, image: DicomImage)

    /// The anchor of each volume length of the time point `movieIndex`, those
    /// deleted since they were read included, in the order the state keeps
    /// them, which is the order their archives are written in.
    static func anchors(of viewer: ViewerController, movieIndex: Int) -> [Anchor] {
        let anchors = state(of: viewer, movieIndex: movieIndex, create: false)?.object(forKey: "anchors") as? NSDictionary
        return anchors?.compactMap { entry in
            guard let identifier = entry.key as? String, let image = entry.value as? DicomImage else { return nil }
            return (identifier, image)
        } ?? []
    }

    /// Writes the volume lengths of the time point `movieIndex` as they are
    /// now; answers the paths written, in order.
    static func save(movieIndex: Int, anchorPaths: [AnyHashable: Any]?, in viewer: ViewerController) -> [String] {
        save(viewer.volumeLengthROIs(forMovieIndex: movieIndex) ?? [], anchors: anchors(of: viewer, movieIndex: movieIndex), anchorPaths: anchorPaths).written
    }

    /// Writes `current`, the volume lengths of a time point, in the ROI
    /// archive of each of their anchor images (the path of `anchorPaths`, or
    /// the study's), merged with what the archive held of other images;
    /// answers the paths written, in order, the anchor images whose archive
    /// could not be written, with its path, and the lengths as they are now
    /// stored, for `noteStored`.
    ///
    /// `stored` tells the lengths this viewer changed or deleted since it
    /// read them. One it did not is left as the archive has it, where another
    /// window of the series may have changed or deleted it; so is one deleted
    /// here that was changed there, that edit being the newer.
    static func save(_ current: [HorosVolumeLengthROI], anchors: [Anchor], stored: [String: Edits] = [:],
                     anchorPaths: [AnyHashable: Any]?) -> (written: [String], failed: [(anchor: DicomImage, path: String?)], stored: [String: Edits]) {
        let owners = Dictionary(anchors.map { ($0.identifier, $0.image) }) { first, _ in first }
        var written: [String] = []
        var failed: [(anchor: DicomImage, path: String?)] = []
        let shown = Dictionary(current.map { ($0.volumeIdentifier ?? "", $0) }) { first, _ in first }
        var nowStored: [String: Edits] = [:]
        var saved = Set<AnyHashable>()
        for anchor in anchors.map(\.image) {
            if !saved.insert(AnyHashable(anchor.objectID)).inserted { continue }
            let database = DicomDatabase(for: anchor.managedObjectContext)
            let study = anchor.series?.study
            let key = anchor.objectID as AnyHashable?
            var path = (key.flatMap { anchorPaths?[$0] } as? String) ?? study?.roiPath(forImage: anchor)
            let previous = ViewerController.volumeLengthArchiveROIs(atPath: path)
            let isStored = path.map { FileManager.default.fileExists(atPath: $0) } ?? false
            var combined: [Any] = []
            var left = Set<String>()
            for case let roi as ROI in previous {
                guard let length = roi as? HorosVolumeLengthROI, let identifier = length.volumeIdentifier,
                      owners[identifier]?.objectID == anchor.objectID else {
                    combined.append(roi)
                    continue
                }
                guard let read = stored[identifier] else { continue }
                name(anchor, in: length)
                let isLeft = shown[identifier].map { isUntouched($0, since: read) } ?? !isUntouched(length, since: read)
                if isLeft {
                    combined.append(length)
                    left.insert(identifier)
                }
            }
            let there = Set(previous.compactMap { ($0 as? HorosVolumeLengthROI)?.volumeIdentifier })
            var settled: [String: Edits] = [:]
            for identifier in owners.keys where owners[identifier]?.objectID == anchor.objectID && !left.contains(identifier) {
                settled[identifier] = shown[identifier].map(edits) ?? [:]
            }
            for roi in current {
                if let identifier = roi.volumeIdentifier, owners[identifier]?.objectID == anchor.objectID, !left.contains(identifier) {
                    // Deleted by another window, and not touched here.
                    if isStored, !there.contains(identifier), let read = stored[identifier], isUntouched(roi, since: read) { continue }
                    combined.append(roi)
                }
            }
            // Through the former SDK class method, which a plugin may replace.
            if ViewerController.areROIsArraysIdentical(previous as NSArray, with: combined as NSArray) {
                nowStored.merge(settled) { _, new in new }
                continue
            }
            if path == nil || path?.isEmpty == true || !FileManager.default.fileExists(atPath: path ?? "") {
                path = database?.uniquePathForNewDataFile(withExtension: "dcm")
            } else {
                // A report only linked where it was is not written over: a copy of it is.
                let own = path.flatMap { try? study?.roiFile(toWriteOver: $0) }
                // Without the change, it says it is of a study merged into this one, which indexing it would bring back.
                // One that cannot be opened, of the former ROIs folder perhaps, is not replaced: it may hold ROIs.
                guard let own, FileManager.default.isReadableFile(atPath: own), StudyMergeContents.archiveFile(own, ofStudyWithUID: study?.studyInstanceUID) != nil else {
                    NSLog("Volume Length: could not save the ROI archive.")
                    failed.append((anchor, own))
                    continue
                }
                path = own
            }
            let annotation = SRAnnotation(rois: combined, path: path, forImage: anchor)
            if let seriesUID = study?.roiSRSeries()?.seriesDICOMUID, !seriesUID.isEmpty {
                annotation?.setSeriesInstanceUID(seriesUID)
            }
            if annotation?.writeToFile(atPath: path) == true {
                if let path { written.append(path) }
                nowStored.merge(settled) { _, new in new }
            } else {
                NSLog("Volume Length: could not save the ROI archive.")
                failed.append((anchor, path))
            }
        }
        return (written, failed, nowStored)
    }
}
