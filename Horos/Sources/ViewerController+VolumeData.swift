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

import Foundation
import IsiXImaging

// The viewer's volume data: the float buffer of each 4D frame that the 3D
// viewers read, the release of the 8-bit images before one of them opens, and
// the refresh of the window level and the ROIs after a volume changed in
// place. The selectors are those of the former Objective-C methods; the work
// is ViewerVolumeData's, below.

public extension ViewerController {

    /// Frees the 8-bit image of every slice but the one shown, then computes
    /// the one shown again.
    @objc(clear8bitRepresentations)
    func clear8bitRepresentations() {
        ViewerVolumeData.clear8bitRepresentations(of: self)
    }

    /// The float buffer of the frame shown.
    @objc(volumePtr)
    func volumePtr() -> UnsafeMutablePointer<Float>? {
        ViewerVolumeData.floatBuffer(of: horos_volumeData(at: Int(horos_curMovieIndex)))
    }

    /// The float buffer of frame `i`, wrapped into the frames there are.
    @objc(volumePtr:)
    func volumePtr(_ i: Int) -> UnsafeMutablePointer<Float>? {
        ViewerVolumeData.floatBuffer(of: horos_volumeData(at: FourDSeriesGuard.wrappedIndex(i, count: Int(horos_maxMovieIndex))))
    }

    /// The volume data of the frame shown.
    @objc(volumeData)
    func volumeData() -> NSData! {
        horos_volumeData(at: Int(horos_curMovieIndex)) as? NSData
    }

    /// The volume data of frame `i`, wrapped into the frames there are.
    @objc(volumeData:)
    func volumeData(_ i: Int) -> NSData! {
        horos_volumeData(at: FourDSeriesGuard.wrappedIndex(i, count: Int(horos_maxMovieIndex))) as? NSData
    }

    /// OsirixUpdateVolumeDataNotification for the slices shown.
    @objc(updateVolumeData:)
    func updateVolumeData(_ note: Notification!) {
        ViewerVolumeData.volumeChanged(note, viewer: self)
    }
}
/// The volume data of a 2D viewer: the float buffer of each 4D frame that
/// the 3D viewers read, a copy of a frame's volume, the release of the 8-bit
/// images before a 3D viewer opens, and the refresh of the window level and
/// the ROIs after a volume changed in place. The viewer's selectors stay as
/// façades in ViewerController+VolumeData.swift and +RetrieveAndView.swift.
@MainActor
enum ViewerVolumeData {

    /// The bytes of `data` as floats; nil without data.
    nonisolated static func floatBuffer(of data: NSObject?) -> UnsafeMutablePointer<Float>? {
        guard let data = data as? NSData, data.length > 0 else { return nil }
        return UnsafeMutableRawPointer(mutating: data.bytes).assumingMemoryBound(to: Float.self)
    }

    /// Frees the 8-bit image of every slice but the one shown (about a quarter
    /// of the memory of a series), then computes the one shown again.
    static func clear8bitRepresentations(of viewer: ViewerController) {
        for movieIndex in 0..<Int(viewer.horos_maxMovieIndex) {
            for case let pix as DCMPix in viewer.horos_pixList(at: movieIndex) ?? [] where pix !== viewer.horos_imageView?.curDCM {
                pix.kill8bitsImage()
            }
        }
        viewer.updateImage(viewer)
    }

    /// OsirixUpdateVolumeDataNotification for the slices `viewer` shows: every
    /// slice of every frame takes the window level again and every ROI is
    /// measured again. A notice that names the images that changed has only
    /// these drawn again: their ROIs were told when they were written.
    static func volumeChanged(_ note: Notification?, viewer: ViewerController) {
        let changed = note?.object as AnyObject?
        guard changed === viewer.horos_pixList(at: Int(viewer.horos_curMovieIndex)) else { return }
        if note?.userInfo?[VRController.horosReadFromFilesKey] != nil {
            ViewerUndoQueue.discardPixels(in: viewer)
        }

        if let images = note?.userInfo?[ViewerWrittenImages.key] as? [DCMPix] {
            ViewerWrittenImages.redraw(images, in: viewer)
            return
        }

        var wl: Float = 0, ww: Float = 0
        viewer.horos_imageView?.getWLWW(&wl, &ww)

        for movieIndex in 0..<Int(viewer.horos_maxMovieIndex) {
            for case let pix as DCMPix in viewer.horos_pixList(at: movieIndex) ?? [] {
                pix.changeWLWW(wl, ww)
            }
            for case let rois as [Any] in viewer.horos_roiList(at: movieIndex) ?? [] {
                for case let roi as ROI in rois {
                    roi.recompute()
                }
            }
        }

        viewer.horos_imageView?.setWLWW(wl, ww)
    }

    /// A copy of movie frame `movieIndex` of `viewer`: its volume, in a
    /// buffer of its own the data frees, and a copy of each slice pointing
    /// into it. Nil when the buffer cannot be allocated. The slices may have
    /// different matrices, and one may be smaller than the place the loader
    /// kept for it: each is copied from its own pixels, to where the ones
    /// before it end. The copy is what a plugin, the region growing and the
    /// mask series write their own values in, so its slices do not go on
    /// answering what the file says the original's measure, nor its Image
    /// Type, by which MR series share a window; Duplicate Series, which copies
    /// to show the same values, gives them both back.
    static func copy(movieIndex: Int, of viewer: ViewerController) -> (volume: NSData, pixels: NSMutableArray)? {
        let slices = viewer.pixList(movieIndex)?.compactMap { $0 as? DCMPix } ?? []

        // Each pixel contains either a 32-bit float or a 32-bit ARGB value.
        let storage = SliceStorage(matrices: slices.map { (width: $0.pwidth, height: $0.pheight) })
        guard let buffer = malloc(storage.length) else { return nil }
        // An NSData object controls the new buffer.
        let volume = NSData(bytesNoCopy: buffer, length: storage.length, freeWhenDone: true)

        let pixels = NSMutableArray()
        for (index, pix) in slices.enumerated() {
            guard let copy = pix.copy() as? DCMPix else {
                NSException(name: .invalidArgumentException, reason: "*** -[__NSArrayM insertObject:atIndex:]: object cannot be nil",
                            userInfo: nil).raise()
                continue
            }
            let place = buffer + storage.offsets[index]
            if let source = pix.fImage {
                memcpy(place, source, storage.sizes[index])
            } else {
                // The file of the slice could not be read.
                memset(place, 0, storage.sizes[index])
            }
            copy.fImage = place.assumingMemoryBound(to: Float.self)
            copy.imageType = nil
            pixels.add(copy)
        }
        return (volume, pixels)
    }
}

/// The images of a viewer whose pixels a plugin writes in place, one at a time.
@MainActor enum ViewerWrittenImages {
    /// In OsirixUpdateVolumeData, the images whose pixels changed, when no
    /// other of the time did: the viewer then goes through these alone.
    static let key = "IsiXChangedImages"

    /// The images written in a viewer that nobody was told of yet, by time.
    private struct Untold {
        weak var viewer: ViewerController?
        var times: [Int: [ObjectIdentifier: DCMPix]] = [:]
    }
    private static var untold: [ObjectIdentifier: Untold] = [:]

    /// The pixels of `image`, of the viewer's time `time`, were written in
    /// place. Its range is measured again and `rois`, those on it, forget what
    /// they measured, now. A plugin writes a series image by image: the viewer
    /// and the windows that read the volume are told in the next turn of the
    /// run loop, once for all the images written until then.
    static func wrote(_ image: DCMPix, at time: Int, rois: [ROI], in viewer: ViewerController) {
        image.pixelsWereEdited()
        image.computePixMinPixMax()
        image.needToCompute8bitRepresentation = true
        rois.forEach { $0.recompute() }
        if untold.isEmpty { onMainRunLoop { tell() } }
        let id = ObjectIdentifier(viewer)
        // The address of a viewer that is gone may be another's.
        if untold[id]?.viewer !== viewer { untold[id] = Untold(viewer: viewer) }
        untold[id]?.times[time, default: [:]][ObjectIdentifier(image)] = image
    }

    /// Tells of the images written and not told of yet: one notice for each
    /// time of a viewer. Nothing when there are none. Called before the volume
    /// is read off the main actor too, which a later notice would make stale.
    static func tell() {
        let viewers = untold.values
        untold = [:]
        for entry in viewers {
            guard let viewer = entry.viewer, !viewer.windowWillClose() else { continue }
            for (time, images) in entry.times.sorted(by: { $0.key < $1.key }) {
                viewer.horos_pixArray(time).forEach { $0.forgetRangeOfSeries() }
                postViewerNotification(.OsirixUpdateVolumeData, viewer.horos_pixList(at: time), [key: Array(images.values)])
            }
        }
    }

    /// Draws again the views of `viewer` that show one of `images`, by itself
    /// or in what is made of several images: a slab, a subtraction. The other
    /// images keep their window and their picture.
    static func redraw(_ images: [DCMPix], in viewer: ViewerController) {
        let changed = Set(images.map(ObjectIdentifier.init))
        for case let view as DCMView in viewer.horos_seriesView?.imageViews() ?? [] {
            guard let shown = view.curDCM else { continue }
            if !changed.contains(ObjectIdentifier(shown)) {
                guard shown.stack > 1 || shown.subtractedfImage != nil else { continue }
                // Its ROIs measure the slab.
                for case let roi as ROI in view.curRoiList ?? [] { roi.recompute() }
            }
            var level: Float = 0, width: Float = 0
            view.getWLWW(&level, &width)
            view.setWLWW(level, width)
        }
    }
}
