//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXROI

// 2D Viewer > Duplicate Series: a new viewer with a copy of every time point
// of the series, of its ROIs and of its window level, so that the copy can be
// processed while the original stays as it is. The pixels are copied by
// -copyViewerWindow (-horosDuplicatedViewerWindow), which opens the new viewer
// without ROIs; this gives it copies of the ROIs the original shows now, saved
// or not, and the original's window. The new viewer shows the images of the
// files as the original does: what is measured in it is saved with them, merged
// with what the original saves (ViewerROIArchives). The menu item is
// ViewerStudyCommands'.

/// A copy of a 2D viewer's series in a new viewer, with its ROIs and window.
@MainActor struct ViewerSeriesDuplicate {
    let source: ViewerController

    /// Whether there is a series to duplicate.
    var isPossible: Bool {
        !source.windowWillClose() && (source.horos_pixList(at: 0)?.count ?? 0) > 0
    }

    /// Opens the copy; nil when there is nothing to copy or not enough memory.
    @discardableResult
    func open() -> ViewerController? {
        guard isPossible else { return nil }

        // The pixels are copied as they are: every image read first, and a ROI
        // being drawn finished, so that the copies have all of it.
        source.checkEverythingLoaded()
        source.horos_imageView?.stopROIEditingForce(true)
        // The two viewers start from the same reports: each then saves what was
        // done in it, and not what both had.
        for movie in 0..<max(Int(source.horos_maxMovieIndex), 0) { source.saveROI(movie) }

        var level: Float = 0, width: Float = 0
        source.horos_imageView?.getWLWW(&level, &width)
        let presetName = source.curWLWWMenu()
        let lengths = volumeLengthSnapshots()

        guard let copy = source.horosDuplicatedViewerWindow() else { return nil }
        copy.imageViewsState.isMask = source.imageViewsState.isMask

        let movies = min(Int(source.horos_maxMovieIndex), Int(copy.horos_maxMovieIndex))
        for movie in 0..<max(movies, 0) {
            Self.keepMeasurements(of: source.horos_pixArray(movie), in: copy.horos_pixArray(movie))
            copyROIs(ofMovie: movie, into: copy)
            if movie < lengths.count {
                copy.restoreVolumeLengthSnapshot(lengths[movie], movieIndex: movie)
            }
        }

        if let view = copy.horos_imageView {
            view.roiSet()
            view.setWLWW(level, width)
            view.setIndex(view.curImage)
        }
        copy.setCurWLWWMenu(presetName)
        copy.window?.makeKeyAndOrderFront(nil)
        return copy
    }

    /// The slices of the copy have the pixels of the original's, so what the
    /// file says these measure (a Real World Value Mapping, the missing samples
    /// of a floating point frame), its Image Type and its DICOM overlays hold for
    /// them: for each at the place of its own. So does what each is of: a
    /// slice of a file, whose ROIs are saved with it, or a reslice, which has
    /// none of its own. A copy is marked as a reslice otherwise.
    static func keepMeasurements(of originals: [DCMPix], in copies: [DCMPix]) {
        guard originals.count == copies.count else { return }
        for (original, copy) in zip(originals, copies)
        where original.originX == copy.originX && original.originY == copy.originY && original.originZ == copy.originZ {
            copy.quantitativeFrame = original.quantitativeFrame
            copy.overlayLayer = original.overlayLayer
            copy.imageType = original.imageType
            copy.horos_generated = original.horos_generated
        }
    }

    /// The volume lengths of each time point, copied, with the state that
    /// anchors them to their images, as -restoreVolumeLengthSnapshot:movieIndex:
    /// takes them: the copy shows the same images, so the anchors hold.
    private func volumeLengthSnapshots() -> [[AnyHashable: Any]] {
        (0..<max(Int(source.horos_maxMovieIndex), 0)).map { movie in
            let rois = (source.volumeLengthROIs(forMovieIndex: movie) ?? []).compactMap { roi in
                let length = roi.copy() as? HorosVolumeLengthROI
                length?._hidden = roi._hidden
                return length
            }
            let state = source.volumeLengthState(forMovieIndex: movie, create: true)?.copy() ?? [AnyHashable: Any]()
            return ["rois": rois, "state": state]
        }
    }

    /// Puts in each image of time point `movie` of `copy` copies of the ROIs
    /// of the same image of the source, in place of the ones it read from the
    /// database. A ROI shown on every image stays one ROI; the volume lengths,
    /// which the viewer keeps with their anchor, are restored apart.
    private func copyROIs(ofMovie movie: Int, into copy: ViewerController) {
        guard let from = ViewerROISlices(source, movie: movie), let to = ViewerROISlices(copy, movie: movie) else { return }

        // What the new viewer read from the database and kept: the locked
        // ROIs, which -copyViewerWindow does not delete.
        for index in 0..<to.count {
            guard let list = to.list(at: index) else { continue }
            for roi in to.rois(at: index).reversed() where !(roi is HorosVolumeLengthROI) {
                ViewerROIEdits.post(.OsirixRemoveROI, roi)
                list.remove(roi)
            }
        }

        let copies = ROISliceListCopy.copy(from.all) { roi in
            roi is HorosVolumeLengthROI ? nil : Self.twin(of: roi)
        }
        let pixels = copy.horos_pixList(at: movie)
        for (index, rois) in copies.enumerated() where index < to.count {
            guard let list = to.list(at: index) else { continue }
            let pix = index < (pixels?.count ?? 0) ? pixels?.object(at: index) as? DCMPix : nil
            for roi in rois {
                // A ROI shown on every image takes the first image it is on.
                if roi.pix == nil { roi.pix = pix }
                roi.curView = copy.horos_imageView
                list.add(roi)
            }
        }

        // The archives the ROIs of the source were read from or saved in are
        // what the copy's next save compares its own with.
        if let read = source.horos_copyRoiList(at: movie), let own = copy.horos_copyRoiList(at: movie) {
            for index in 0..<min(read.count, own.count) { own.replaceObject(at: index, with: read.object(at: index)) }
        }
    }

    /// A copy of `roi` that is the same ROI of the same image, as if the new
    /// viewer had read it from the report: unlike a pasted one it has the
    /// identifier other ROIs and windows know it by and, until it is edited,
    /// nothing in it for a save to write.
    static func twin(of roi: ROI) -> ROI? {
        guard let twin = roi.undoCopy() else { return nil }
        twin.persistentID = roi.persistentID
        twin.tiltedPlace = roi.tiltedPlace
        twin._hidden = roi._hidden
        return twin
    }
}
