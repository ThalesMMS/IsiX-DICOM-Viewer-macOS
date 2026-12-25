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
import UniformTypeIdentifiers
import CoreData
import IsiXContracts
import IsiXPreferences
import IsiXROI

// The ROI storage and creation of the 2D viewer. ViewerController keeps the
// selectors plugins, menus and the other viewer files send, as façades; the
// work is done here by types of their own that receive the viewer as an
// argument and never keep it:
//
// - ViewerROIArchives reads and writes the ROIs of the images through the
//   ROIStoring port (IsiXContracts), whose app adapter is ViewerROIArchiveStore;
// - ViewerROICreation makes brushes from a mask and layers from a ROI with
//   ROIFromMask (IsiXROI);
// - ViewerROIEdits deletes, renames and selects ROIs by name, and erases or
//   restores the content of a ROI volume;
// - ViewerROINames holds the default names and builds the names a viewer
//   offers with ROINameCatalog (IsiXPreferences);
// - ViewerROIFiles imports and exports ROI files through the open and save panels.
//
// The ROI lists of the viewer are its own mutable arrays (ViewerROISlices),
// which plugins hold and change and the ROI code compares by identity.

/// `[controller windowWillClose]`, for the window controllers that answer it
/// (OSIWindowController and its subclasses, and the auxiliary windows of the
/// viewers); NO for the others. Their -windowWillClose: autoreleased them, so
/// a lookup by nib name made in that pass of the run loop does not reuse one:
/// a window shown again would outlive its controller.
func horosWindowControllerIsClosing(_ controller: NSWindowController?) -> Bool {
    let selector = NSSelectorFromString("windowWillClose")
    guard let controller, controller.responds(to: selector) else { return false }
    typealias Imp = @convention(c) (AnyObject, Selector) -> ObjCBool
    return unsafeBitCast(controller.method(for: selector), to: Imp.self)(controller, selector).boolValue
}

/// The paths of `urls` by importer, in the order they were chosen: JSON
/// interchange files, XML files, .rois_series archives, and the rest (.roi
/// archives), as the extension (in any case) names them.
fileprivate func roiImportGroups(_ urls: [URL]) -> (json: [String], xml: [String], series: [String], roi: [String]) {
    var groups: (json: [String], xml: [String], series: [String], roi: [String]) = ([], [], [], [])
    for url in urls {
        let path = url.path
        switch url.pathExtension.lowercased() {
        case "json": groups.json.append(path)
        case "xml": groups.xml.append(path)
        case "rois_series": groups.series.append(path)
        default: groups.roi.append(path)
        }
    }
    return groups
}

// MARK: - Storage

/// The ROIs of one time point and what saving them needs, copied from the
/// viewer when the save is asked: its images, slices, ROIs and the archives
/// they were loaded from, and the store of their archives.
@MainActor final class ViewerROISaveSnapshot {
    /// The image of each slice; nil where the file list holds something else.
    let fileList: [DicomImage?]
    let pixList: [DCMPix?]
    /// The ROIs of each slice, as they were.
    let roiList: [[ROI]]
    /// Each slice's ROIs as the viewer last read or saved them, archived;
    /// empty for none. What differs from it is what the viewer did.
    let copyRoiList: [Data]
    /// The volume lengths of the time point, and the anchor image of each one
    /// it has or had.
    let volumeLengths: [HorosVolumeLengthROI]
    let anchors: [ViewerVolumeLengths.Anchor]
    /// The volume lengths as they were last read or saved, by identifier.
    let storedLengths: [String: ViewerVolumeLengths.Edits]
    let store: ViewerROIArchiveStore

    init(fileList: [DicomImage?], pixList: [DCMPix?], roiList: [[ROI]], copyRoiList: [Data],
         volumeLengths: [HorosVolumeLengthROI], anchors: [ViewerVolumeLengths.Anchor], storedLengths: [String: ViewerVolumeLengths.Edits], store: ViewerROIArchiveStore) {
        self.fileList = fileList
        self.pixList = pixList
        self.roiList = roiList
        self.copyRoiList = copyRoiList
        self.volumeLengths = volumeLengths
        self.anchors = anchors
        self.storedLengths = storedLengths
        self.store = store
    }

    /// The database the ROIs are saved in.
    var database: DicomDatabase { store.database }
}

/// The ROIs of the viewer's images, read when a time point is loaded and
/// written when it is saved, through the `ROIStoring` port of the viewer's
/// process graph: an image's ROIs are one archive, its report, filed by SOP
/// Instance UID and frame. The ROIs of an image shown on every image of the
/// series (an alias) are stored with their own image only, and put back on
/// the other images of the same series when loaded. The volume lengths are
/// stored with the image they were drawn from (their anchor).
@MainActor enum ViewerROIArchives {

    /// The images of the time point `movieIndex`, by slice, and their database.
    private static func images(of viewer: ViewerController, movieIndex: Int) -> (images: [DicomImage?], database: DicomDatabase)? {
        guard let files = viewer.horos_fileList(at: movieIndex), let last = files.lastObject as? NSManagedObject,
              let database = DicomDatabase(for: last.managedObjectContext) else { return nil }
        return (files.map { $0 as? DicomImage }, database)
    }

    /// The store of the archives of `images` and of the volume lengths' anchors of `movieIndex`.
    private static func store(of viewer: ViewerController, movieIndex: Int, images: [DicomImage?],
                              database: DicomDatabase) -> ViewerROIArchiveStore {
        let anchors = viewer.volumeLengthState(forMovieIndex: movieIndex, create: false).map(volumeLengthAnchors) ?? []
        let store = viewer.sessionGraph.processGraph.roiArchives(of: images.compactMap { $0 } + anchors, in: database)
        ROISaveJob.finishPending(in: store)
        return store
    }

    /// The images the volume lengths of a time point were drawn from: its anchor and the anchor of each length.
    private static func volumeLengthAnchors(_ state: Any) -> [DicomImage] {
        guard let state = state as? [AnyHashable: Any] else { return [] }
        let anchors = (state["anchors"] as? [AnyHashable: Any])?.values.compactMap { $0 as? DicomImage } ?? []
        return anchors + [state["anchor"] as? DicomImage].compactMap { $0 }
    }

    /// The ROIs in the archive stored for `reference`: none when it has no
    /// archive, nil when the archive cannot be read.
    private static func storedROIs(of reference: ROIImageReference, in store: some ROIStoring) -> [ROI]? {
        guard let stored = store.storedArchive(of: reference) else { return [] }
        return RestrictedUnarchiver.unarchiveROIs(with: stored.archive)?.compactMap { $0 as? ROI }
    }

    /// Reads the ROIs of the time point `movieIndex` into its slices, when the
    /// ROIs are saved: those of each image that is no reslice, then the
    /// volume lengths, read from their anchor in a reslice.
    static func load(_ viewer: ViewerController, movieIndex: Int) {
        guard viewer.sessionGraph.preferences[ROINameCatalog.savesROIs],
              let (images, database) = images(of: viewer, movieIndex: movieIndex) else { return }
        N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
            let store = store(of: viewer, movieIndex: movieIndex, images: images, database: database)
            let pixList = (viewer.horos_pixList(at: movieIndex) as? [Any] ?? []).map { $0 as? DCMPix }
            let copies = viewer.horos_copyRoiList(at: movieIndex)
            guard let slices = ViewerROISlices(viewer, movie: movieIndex) else { return }
            for (i, image) in images.enumerated() where !isReslice(pixList, i) {
                let reference = image.map(ViewerROIArchiveStore.reference(of:))
                let stored = reference.flatMap(store.storedArchive(of:))
                if i < (copies?.count ?? 0) {
                    copies?.replaceObject(at: i, with: (stored?.archive ?? Data()) as NSData)
                }
                guard let stored else { continue }
                guard let archived = RestrictedUnarchiver.unarchiveROIs(with: stored.archive) else {
                    NSLog("failed to read a ROI")
                    continue
                }
                // An archive may hold something else than ROIs (the restricted
                // unarchiver accepts strings and numbers): it is left out.
                let rois = archived.compactMap { $0 as? ROI }
                GantryTiltROIs.read(rois, on: i < pixList.count ? pixList[i] : nil)
                slices.list(at: i)?.addObjects(from: rois)
                for roi in rois {
                    if let length = roi as? HorosVolumeLengthROI {
                        if let image { ViewerVolumeLengths.registerRead(length, movieIndex: movieIndex, anchor: image, in: viewer) }
                    } else if !roi.isAliased, pixList.indices.contains(i) {
                        // An off-screen ROI cannot use the view's current
                        // image as a fallback when restoring its archive.
                        roi.pix = pixList[i]
                    }
                    if roi.isAliased {
                        roi.originalIndexForAlias = Int32(i)
                        // Put back on the other images of the same series.
                        for x in pixList.indices where x != i && (x < images.count ? images[x]?.series : nil) === image?.series {
                            slices.list(at: x)?.add(roi)
                        }
                    }
                }
                for roi in rois {
                    viewer.horos_imageView?.roiSet(roi)
                }
            }
            for length in viewer.volumeLengthROIs(forMovieIndex: movieIndex) ?? [] {
                viewer.attach(length, movieIndex: movieIndex)
            }
            guard isReslice(pixList, 0) else { return }
            // A reslice has no ROIs of its own: its volume lengths are read
            // from the image they were drawn from.
            guard let anchor = viewer.volumeLengthState(forMovieIndex: movieIndex, create: true)?["anchor"] as? DicomImage else { return }
            guard let stored = storedROIs(of: ViewerROIArchiveStore.reference(of: anchor), in: store) else {
                NSLog("*** load ROI exception: %@", "The existing ROI archive could not be read.")
                return
            }
            for case let length as HorosVolumeLengthROI in stored {
                ViewerVolumeLengths.registerRead(length, movieIndex: movieIndex, anchor: anchor, in: viewer)
                viewer.attach(length, movieIndex: movieIndex)
            }
        }
    }

    /// Whether slice `i` is a reslice, which has no ROIs of its own to store.
    private static func isReslice(_ pixList: [DCMPix?], _ i: Int) -> Bool {
        i < pixList.count && (pixList[i]?.generated ?? false)
    }

    /// Writes the ROIs of the time point `movieIndex` that changed, when the
    /// ROIs are saved. `later`: the viewer keeps going with other slices (a
    /// plane change, another series), so the ROIs are written a few images at
    /// a time on the main thread, from a copy of the lists, instead of all at
    /// once: thousands of brushes took more than a second. A series with
    /// volume lengths is saved at once.
    ///
    /// Answers the images whose ROIs could not be written, and why. Those of
    /// a save made `later` are told to the user by ROISaveJob, which keeps the
    /// ROIs until then: nothing is answered for them.
    ///
    /// After a save at once the viewer still shows the series: its ROIs as
    /// they were saved become what its next save compares them with. Compared
    /// with what the series was opened with, a ROI saved and then deleted
    /// looked unchanged, and the file kept it.
    @discardableResult
    static func save(_ viewer: ViewerController, movieIndex: Int, later: Bool) -> [ROIImageReference: ROIArchiveFailure] {
        guard viewer.sessionGraph.preferences[ROINameCatalog.savesROIs],
              let (images, database) = images(of: viewer, movieIndex: movieIndex) else { return [:] }
        var failures: [ROIImageReference: ROIArchiveFailure] = [:]
        N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
            let snapshot = snapshot(of: viewer, movieIndex: movieIndex, images: images, database: database)
            if later && snapshot.anchors.isEmpty {
                ROISaveJob(snapshot: snapshot).start()
                return
            }
            let saved = write(snapshot)
            note(saved, movieIndex: movieIndex, in: viewer)
            if later {
                ROISaveJob.keep(snapshot, failures: saved.failures)
            } else {
                failures = saved.failures
            }
        }
        return failures
    }

    /// The ROIs of the time point `movieIndex` and what saving them needs, as they are now.
    private static func snapshot(of viewer: ViewerController, movieIndex: Int, images: [DicomImage?], database: DicomDatabase) -> ViewerROISaveSnapshot {
        // First: a save under way is finished here, and writes in the list of archives read next.
        let store = store(of: viewer, movieIndex: movieIndex, images: images, database: database)
        return ViewerROISaveSnapshot(fileList: images, pixList: (viewer.horos_pixList(at: movieIndex) as? [Any] ?? []).map { $0 as? DCMPix },
                                     roiList: ViewerROISlices(viewer, movie: movieIndex)?.all ?? [],
                                     copyRoiList: (viewer.horos_copyRoiList(at: movieIndex) as? [Any] ?? []).map { $0 as? Data ?? Data() },
                                     volumeLengths: viewer.volumeLengthROIs(forMovieIndex: movieIndex) ?? [],
                                     anchors: ViewerVolumeLengths.anchors(of: viewer, movieIndex: movieIndex),
                                     storedLengths: ViewerVolumeLengths.stored(of: viewer, movieIndex: movieIndex), store: store)
    }

    /// The next save compares the ROIs of `viewer` with those of `saved`.
    private static func note(_ saved: Written, movieIndex: Int, in viewer: ViewerController) {
        // The viewer's own list, which plugins may hold: changed in place, never replaced.
        let copies = viewer.horos_copyRoiList(at: movieIndex)
        for (i, archive) in saved.archives where i < (copies?.count ?? 0) {
            copies?.replaceObject(at: i, with: archive as NSData)
        }
        ViewerVolumeLengths.noteStored(saved.lengths, movieIndex: movieIndex, in: viewer)
    }

    /// Writes the ROIs of the time point `movieIndex` that changed while the
    /// viewer goes on showing them (ViewerROIAutosave): a few images at a time
    /// and none while `isBusy`, or at once for a series with volume lengths.
    /// Nothing is announced or asked; `ended` is given the last file added to
    /// the database, if any was.
    static func saveWhileShown(_ viewer: ViewerController, movieIndex: Int, isBusy: @escaping () -> Bool,
                               ended: @escaping (_ path: String, _ database: DicomDatabase) -> Void) {
        guard viewer.sessionGraph.preferences[ROINameCatalog.savesROIs],
              let (images, database) = images(of: viewer, movieIndex: movieIndex) else { return }
        N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
            let snapshot = snapshot(of: viewer, movieIndex: movieIndex, images: images, database: database)
            guard snapshot.anchors.isEmpty else {
                let saved = write(snapshot, quietly: true)
                note(saved, movieIndex: movieIndex, in: viewer)
                if let path = saved.paths.last { ended(path, database) }
                return
            }
            guard let copies = viewer.horos_copyRoiList(at: movieIndex) else { return }
            let watcher = ROISaveJob.Watcher(isBusy: isBusy, saved: { [weak viewer] i, archive in
                if let viewer { note(archive, ofSlice: i, of: snapshot, movieIndex: movieIndex, in: viewer, list: copies) }
            }, ended: { path in
                if let path { ended(path, database) }
            })
            ROISaveJob(snapshot: snapshot, for: watcher).start()
        }
    }

    /// The next save compares with `archive` the ROIs of the image slice `i`
    /// of `snapshot` had, wherever that is now: the stack may have been turned
    /// over since. Nothing once the viewer left the series, whose list of
    /// archives was `list`.
    private static func note(_ archive: Data, ofSlice i: Int, of snapshot: ViewerROISaveSnapshot, movieIndex: Int, in viewer: ViewerController, list: AnyObject) {
        guard let copies = viewer.horos_copyRoiList(at: movieIndex), copies === list,
              let files = viewer.horos_fileList(at: movieIndex), let image = snapshot.fileList[i] else { return }
        let slice = i < files.count && files.object(at: i) as AnyObject === image ? i : files.indexOfObjectIdentical(to: image)
        if slice < copies.count { copies.replaceObject(at: slice, with: archive as NSData) }
    }

    /// Whether `body` ended without an exception, which is logged: that of a
    /// data folder that cannot be made, or of a database that refuses the files.
    static func completes(_ body: () -> Void) -> Bool {
        guard let raised = HorosObjCException.caught(body) else { return true }
        NSLog("saveROI failed: %@", raised)
        return false
    }

    /// What a save wrote: the ROIs of each slice and the volume lengths, as
    /// they are to be compared next, the files, and the images whose ROIs
    /// could not be written.
    typealias Written = (archives: [Int: Data], lengths: [String: ViewerVolumeLengths.Edits], paths: [String], failures: [ROIImageReference: ROIArchiveFailure])

    /// Writes and indexes the ROIs of the snapshot that changed, of every
    /// image or only of `images`, then its volume lengths; `quietly`, without
    /// the notification of the index.
    static func write(_ snapshot: ViewerROISaveSnapshot, only images: Set<ROIImageReference>? = nil, quietly: Bool = false) -> Written {
        let store = snapshot.store
        store.forgetReports()
        var written: [String] = []
        var writtenImages: Set<ROIImageReference> = []
        var archives: [Int: Data] = [:], storedLengths: [String: ViewerVolumeLengths.Edits] = [:]
        var anchorPaths: [AnyHashable: Any] = [:]
        var failures: [ROIImageReference: ROIArchiveFailure] = [:]
        for (i, image) in snapshot.fileList.enumerated() {
            guard let image else { continue }
            let reference = ViewerROIArchiveStore.reference(of: image)
            if let images, !images.contains(reference) { continue }
            switch archiveROIs(of: i, in: snapshot) {
            case .unchanged: break
            case let .written(path, archive):
                archives[i] = archive
                guard let path else { continue }
                written.append(path)
                writtenImages.insert(reference)
                if let key = image.objectID as AnyHashable? { anchorPaths[key] = path }
            case let .failed(failure): failures[reference] = failure
            }
        }
        // The archive of every anchor not written here is read before the
        // volume lengths are: one that cannot be is never replaced by them
        // alone, and is left out, so that those of the other images are saved.
        // The lengths nobody changed are neither written nor at risk.
        let edited = editedAnchors(in: snapshot)
        let unreadable = Set(snapshot.anchors.map(\.image).filter { anchor in
            (anchor.objectID as AnyHashable?).flatMap { anchorPaths[$0] } == nil && storedROIs(of: ViewerROIArchiveStore.reference(of: anchor), in: store) == nil
        }.map(ViewerROIArchiveStore.reference(of:)))
        let anchors = snapshot.anchors.filter { !unreadable.contains(ViewerROIArchiveStore.reference(of: $0.image)) }
        // The volume lengths add the files they write to the list. The
        // exception of a data folder that cannot be made is a failure of
        // theirs: past here, it would take those of the images with it.
        let completed = completes {
            let lengths = ViewerVolumeLengths.save(snapshot.volumeLengths, anchors: anchors, stored: snapshot.storedLengths, anchorPaths: anchorPaths)
            storedLengths = lengths.stored
            written += lengths.written.filter { !written.contains($0) }
            for (anchor, path) in lengths.failed {
                failures[ViewerROIArchiveStore.reference(of: anchor)] = ViewerROIArchiveStore.failure(of: anchor, at: path)
            }
        }
        if !completed {
            for anchor in edited { failures[ViewerROIArchiveStore.reference(of: anchor)] = ViewerROIArchiveStore.failure(of: anchor, at: nil) }
        }
        if !unreadable.isEmpty {
            NSLog("-[ViewerController saveROI:]: %@", "The existing ROI archive could not be read.")
            for reference in edited.map(ViewerROIArchiveStore.reference(of:)) where unreadable.contains(reference) { failures[reference] = .unreadableArchive }
        }
        if !completes({ store.index(written, quietly: quietly) }) {
            for reference in writtenImages { failures[reference] = .notWritten }
            for anchor in edited { failures[ViewerROIArchiveStore.reference(of: anchor)] = .notWritten }
            (archives, storedLengths, written) = ([:], [:], [])
        }
        return (archives, storedLengths, written, failures)
    }

    /// The anchor images of the volume lengths that were drawn, changed or
    /// deleted since they were read or last saved.
    private static func editedAnchors(in snapshot: ViewerROISaveSnapshot) -> [DicomImage] {
        let shown = Dictionary(snapshot.volumeLengths.map { ($0.volumeIdentifier ?? "", $0) }) { first, _ in first }
        return snapshot.anchors.filter { identifier, _ in
            // Kept empty for a length that was deleted, once that is saved.
            let read = snapshot.storedLengths[identifier].flatMap { $0.isEmpty ? nil : $0 }
            guard let roi = shown[identifier], let read else { return shown[identifier] != nil || read != nil }
            return !ViewerVolumeLengths.isUntouched(roi, since: read)
        }.map(\.image)
    }

    /// Writes the ROIs of slice `i` of the snapshot as the report of its
    /// image, when they changed since they were loaded or last saved. The
    /// marks of an applied presentation state are of the view, and left out.
    /// The ROIs shown on every image are stored with their own image only, and
    /// the volume lengths with their anchor: these have a save of their own,
    /// so they are no change here and those already stored stay, shown by
    /// this viewer or not. An exception, such as that of a data folder that
    /// cannot be made, is a failure of this image and not of the ones after it.
    /// ROIs nobody changed are not at risk: those of a file of the former ROIs
    /// folder that cannot be put in a report yet are still in that file.
    static func archiveROIs(of i: Int, in snapshot: ViewerROISaveSnapshot) -> ROIArchiveOutcome {
        guard i < snapshot.pixList.count, snapshot.pixList[i]?.generated != true,
              i < snapshot.fileList.count, let image = snapshot.fileList[i] else { return .unchanged }
        var outcome = ROIArchiveOutcome.unchanged, isChanged = true
        let completed = GantryTiltROIs.inFilePixels(i < snapshot.roiList.count ? snapshot.roiList[i] : [], of: snapshot.pixList[i]) {
            completes { autoreleasepool { outcome = archive(slice: i, of: image, in: snapshot, isChanged: &isChanged) } }
        }
        if !completed {
            outcome = .failed(ViewerROIArchiveStore.failure(of: image, at: nil))
        }
        if case .failed = outcome, !isChanged { return .unchanged }
        return outcome
    }

    /// `isChanged` is false once the ROIs are known to be as they were read or last saved.
    private static func archive(slice i: Int, of image: DicomImage, in snapshot: ViewerROISaveSnapshot, isChanged: inout Bool) -> ROIArchiveOutcome {
        let store = snapshot.store
        let reference = ViewerROIArchiveStore.reference(of: image)
        // A ROI shown on every image is archived with its own, and goes back to the one it is on.
        var elsewhere: [(roi: ROI, pix: DCMPix?)] = []
        defer { for (roi, pix) in elsewhere { roi.pix = pix } }
        let rois = (i < snapshot.roiList.count ? snapshot.roiList[i] : []).filter { roi in
            if roi is HorosVolumeLengthROI || roi.isPresentationAnnotation || (roi.isAliased && Int32(i) != roi.originalIndexForAlias) { return false }
            if roi.isAliased { elsewhere.append((roi, roi.pix)) }
            roi.pix = snapshot.pixList[i]
            return true
        }
        let loaded = i < snapshot.copyRoiList.count ? snapshot.copyRoiList[i] : Data()
        let read = planar(RestrictedUnarchiver.unarchiveROIs(with: loaded).map { Array($0) } ?? [])
        let unchanged = unedited(read, rois)
        isChanged = !unchanged
        // No file is asked for an image that never had a ROI.
        if unchanged && rois.isEmpty { return .unchanged }
        guard let destination = store.destination(of: reference) else { return .failed(ViewerROIArchiveStore.failure(of: image, at: nil)) }
        guard destination.needsWriting(roiCount: rois.count, unchanged: { unchanged }) else { return .unchanged }
        // What is stored now may not be what this viewer read: another window
        // of the series, or a report received since, wrote it.
        let stored = store.storedArchive(of: reference)
        // A file of the former ROIs folder without an archive is one that could not be read: the report would replace it.
        let isNew = stored == nil && !destination.exists && !destination.replacesFormerFile
        let held = isNew ? [] : RestrictedUnarchiver.unarchiveROIs(with: stored?.archive).map { $0.compactMap { $0 as? ROI } }
        guard let held else {
            NSLog("saveROI failed: %@", "The existing ROI archive could not be read.")
            return .failed(.unreadableArchive)
        }
        let others = planar(held)
        // Without a file there is nothing to merge with: the viewer's ROIs are all there is.
        let merged = stored == nil || identical(read, others) ? rois : merge(rois, readAs: read, into: others)
        do {
            let shown = try archived(rois)
            if stored != nil, !destination.replacesFormerFile, merged.elementsEqual(others, by: ===) {
                return .written(path: nil, archive: shown)
            }
            let path = try store.write(archived(merged + held.filter { $0 is HorosVolumeLengthROI }), to: destination, of: reference)
            return .written(path: destination.isIndexed ? path : nil, archive: shown)
        } catch {
            NSLog("saveROI failed: %@", "\(error)")
            return .failed(error as? ROIArchiveFailure ?? .notWritten)
        }
    }

    /// What a report carries: the typedstream of the array, as released versions read it.
    private static func archived(_ rois: [ROI]) throws -> Data {
        try HistoricalArchive.archivedData(withRootObject: NSArray(array: rois))
    }

    /// The ROIs of `rois` that are stored with the image they are on: all but the volume lengths.
    private static func planar(_ rois: [Any]) -> [ROI] {
        rois.compactMap { $0 as? ROI }.filter { !($0 is HorosVolumeLengthROI) }
    }

    /// What the viewer did to the ROIs it read as `loaded`, now `rois`, applied to those stored since.
    private static func merge(_ rois: [ROI], readAs loaded: [ROI], into stored: [ROI]) -> [ROI] {
        func entries(_ list: [ROI]) -> [ROIArchiveMerge.Entry] {
            list.map { .init(archive: $0.data ?? Data(), content: $0.editedContent() ?? Data(), identifier: $0.persistentID) }
        }
        return ROIArchiveMerge.merged(loaded: entries(loaded), current: entries(rois), stored: entries(stored)).map { source in
            switch source {
            case let .stored(index): stored[index]
            case let .current(index): rois[index]
            }
        }
    }

    /// The archive the next save compares `rois` with, `stored` being the one
    /// their image has now: their own when it holds everything done to them
    /// since they were read as `read`, else `read`.
    static func comparison(of rois: [ROI], read: Data, stored: Data) -> Data {
        func list(_ archive: Data) -> [ROI] { planar(RestrictedUnarchiver.unarchiveROIs(with: archive).map { Array($0) } ?? []) }
        let held = list(stored)
        guard merge(rois, readAs: list(read), into: held).elementsEqual(held, by: ===),
              let own = try? archived(rois) else { return read }
        return own
    }

    /// Whether nobody changed the ROIs read as `read`, now `rois`. Showing a
    /// ROI writes in its archive (ROI.editedContent), which is no edit: saved
    /// for that, a report nobody edited took the date of the newest one, and
    /// stood for it wherever it was sent. An identifier given since is saved:
    /// what asked for it finds the ROI by it later.
    private static func unedited(_ read: [ROI], _ rois: [ROI]) -> Bool {
        guard read.count == rois.count else { return false }
        return zip(read, rois).allSatisfy { read, roi in
            if identical([read], [roi]) { return true }
            guard read.persistentID == roi.persistentID, let content = roi.editedContent() else { return false }
            return content == read.editedContent()
        }
    }

    /// Whether two lists of ROIs are the same, ROI by ROI, in their persisted
    /// form: ROI.data, the archive every encoded field is part of.
    nonisolated static func identical(_ saved: [Any], _ current: [Any]) -> Bool {
        guard saved.count == current.count else { return false }
        return zip(saved, current).allSatisfy { saved, current in
            guard let data = (current as? ROI)?.data else { return false }
            return data == (saved as? ROI)?.data
        }
    }
}

// MARK: - Creation

/// The ROIs the viewer makes from a buffer: brushes from a mask of labels,
/// one per label and per image, and layer ROIs, an image over the current
/// one. The arithmetic is ROIFromMask's; each new ROI goes into the slice's
/// list and is announced, as a ROI drawn by hand.
@MainActor enum ViewerROICreation {

    /// The current image of the viewer and its slices.
    private static func currentImage(of viewer: ViewerController) -> (pix: DCMPix?, index: Int, depth: Int) {
        let index = Int(viewer.horos_imageView?.curImage ?? 0)
        let slices = viewer.pixList() as? [Any] ?? []
        return (index < slices.count ? slices[index] as? DCMPix : nil, index, slices.count)
    }

    /// The labels of `mask`: the current image's, or, for `fullStack`, those of
    /// every image of the series, one after the other.
    static func labels(of viewer: ViewerController, in mask: UnsafeMutablePointer<UInt8>?, fullStack: Bool) -> [UInt8] {
        let (pix, _, depth) = currentImage(of: viewer)
        guard let mask, let pix else { return [] }
        let count = pix.pwidth * pix.pheight * (fullStack ? depth : 1)
        return ROIFromMask.labels(in: UnsafeBufferPointer(start: mask, count: count))
    }

    /// The colour of the `index`-th label, as a ROI keeps it.
    static func colour(ofRegion index: Int) -> RGBColor {
        let colour = ROIFromMask.colour(ofRegion: index)
        return RGBColor(red: colour.red, green: colour.green, blue: colour.blue)
    }

    /// Adds a brush of the pixels of `label` in `mask` to the current image,
    /// or, for `fullStack`, to each image of the series that has some.
    static func addBrushes(to viewer: ViewerController, from mask: UnsafeMutablePointer<UInt8>?, label: UInt8,
                           colour: RGBColor, name: String?, fullStack: Bool) {
        let (pix, current, depth) = currentImage(of: viewer)
        guard let mask, let slices = ViewerROISlices(viewer, movie: Int(viewer.horos_curMovieIndex)) else { return }
        let width = pix?.pwidth ?? 0, height = pix?.pheight ?? 0
        for k in fullStack ? 0..<depth : 0..<1 {
            let slice = UnsafeBufferPointer(start: mask + k * width * height, count: width * height)
            guard let region = ROIFromMask.region(of: label, in: slice, width: width, height: height) else { continue }
            var texture = region.texture
            let image = fullStack ? viewer.pixList()?.object(at: k) as? DCMPix : pix
            let roi = texture.withUnsafeMutableBufferPointer { texture in
                ROI(texture: texture.baseAddress, textWidth: region.width, textHeight: region.height,
                    textName: ROIFromMask.name(name, label: label), positionX: region.x, positionY: region.y,
                    spacingX: Float(image?.pixelSpacingX ?? 0), spacingY: Float(image?.pixelSpacingY ?? 0),
                    imageOrigin: DCMPix.originCorrected(accordingToOrientation: image))
            }
            guard let roi else { continue }
            roi.rgbcolor = colour
            roi.pix = image   // measured on it before it is shown
            slices.list(at: fullStack ? k : current)?.add(roi)
            ViewerROIEdits.post(.OsirixROIChange, roi)
        }
    }

    /// A layer ROI of `image` on the current image, selected.
    static func addLayer(to viewer: ViewerController, image: NSImage?, referenceFilePath path: String?,
                         layerPixelSpacingX: Float, layerPixelSpacingY: Float) -> ROI? {
        let pix = currentImage(of: viewer).pix
        guard let roi = ROI(type: .tLayerROI, Float(pix?.pixelSpacingX ?? 0), Float(pix?.pixelSpacingY ?? 0),
                            DCMPix.originCorrected(accordingToOrientation: pix)) else { return nil }
        roi.layerPixelSpacingX = layerPixelSpacingX
        roi.layerPixelSpacingY = layerPixelSpacingY
        roi.layerReferenceFilePath = path
        roi.layerImage = image
        ViewerROISlices(viewer, movie: Int(viewer.horos_curMovieIndex))?.list(at: currentImage(of: viewer).index)?.add(roi)
        ViewerROIEdits.post(.OsirixROIChange, roi)
        viewer.select(roi, deselectingOther: true)
        return roi
    }

    /// A layer ROI of the values inside `roi`, drawn through the window of
    /// the image, beside the ROI and selected; nil for a ROI without an area
    /// (a text, a length, an arrow, a point) or without values.
    static func layer(from roi: ROI?, in viewer: ViewerController) -> ROI? {
        guard let roi, ![ToolMode.tText, .tMesure, .tArrow, .t2DPoint].contains(roi.type) else { return nil }
        var count = 0
        var locations: UnsafeMutablePointer<Float>? = nil
        let values = roi.curView?.curDCM?.getROIValue(&count, roi, &locations)
        defer {
            free(values)
            free(locations)
        }
        // A spline of two points or fewer has no value at all.
        guard let values, let locations, count > 0,
              let layer = ROIFromMask.Layer(locations: locations, count: count) else { return nil }
        NSLog("imageWidth : %d, imageHeight: %d", layer.width, layer.height)
        // A picture that cannot be made (a size out of range) has no layer.
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(layer.width), pixelsHigh: Int(layer.height),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .calibratedRGB, bytesPerRow: Int(layer.width &* 4), bitsPerPixel: 32),
              let pixels = bitmap.bitmapData else { return nil }
        var windowLevel: Float = 0, windowWidth: Float = 0
        viewer.horos_imageView?.getWLWW(&windowLevel, &windowWidth)
        let pix = viewer.horos_imageView?.curDCM
        layer.draw(values: values, locations: locations, count: count, windowLevel: windowLevel, windowWidth: windowWidth,
                   isRGB: pix?.isRGB ?? false, into: pixels, bytesPerRow: Int32(truncatingIfNeeded: bitmap.bytesPerRow))
        let image = NSImage()
        image.addRepresentation(bitmap)
        NSLog("image: %f, %f", image.size.width, image.size.height)
        NSLog("pixelSpacing: %f, %f", pix?.pixelSpacingX ?? 0, pix?.pixelSpacingY ?? 0)
        guard let newROI = viewer.addLayerRoiToCurrentSlice(with: image, referenceFilePath: "none",
                                                            layerPixelSpacingX: Float(pix?.pixelSpacingX ?? 0),
                                                            layerPixelSpacingY: Float(pix?.pixelSpacingY ?? 0)) else { return nil }
        newROI.name = "\(roi.name ?? "(null)") \(NSLocalizedString("Layer", comment: ""))"
        newROI.isLayerOpacityConstant = false
        newROI.canColorizeLayer = true
        // Beside the ROI: its lower right corner 10 pixels right of and above
        // that of the values.
        let corner = newROI.lowerRightPoint()
        let dx = Float(CGFloat(layer.maxX) - corner.x + 10), dy = Float(CGFloat(layer.maxY) - corner.y - 10)
        for case let point as MyPoint in newROI.points as? [Any] ?? [] {
            point.move(dx, dy)
        }
        viewer.select(newROI, deselectingOther: true)
        return newROI
    }
}

// MARK: - Edits by name

/// What the viewer does to its ROIs by name: delete and rename them in every
/// image of the current time point, delete the ROIs a morphing generated,
/// select them all, and erase or restore the pixels of a ROI volume.
@MainActor enum ViewerROIEdits {

    /// Announces a change of `roi` to the views, windows and plugins.
    static func post(_ name: NSNotification.Name, _ roi: Any?) {
        NotificationCenter.default.post(name: name, object: roi, userInfo: nil)
    }

    /// Removes from every image of time point `movie`, the current one unless
    /// given, the ROIs `matching` asks for, each announced first; returns how many.
    @discardableResult
    static func remove(from viewer: ViewerController, movie: Int? = nil, matching: (ROI) -> Bool) -> Int {
        guard let slices = ViewerROISlices(viewer, movie: movie ?? Int(viewer.horos_curMovieIndex)) else { return 0 }
        var removed = 0
        for index in 0..<slices.count {
            guard let list = slices.list(at: index) else { continue }
            var i = 0
            while i < list.count {
                guard let roi = list.object(at: i) as? ROI, matching(roi) else {
                    i += 1
                    continue
                }
                post(.OsirixRemoveROI, roi)
                list.remove(roi)
                removed += 1
            }
        }
        return removed
    }

    /// Takes its unlocked ROIs off `viewer`, just made from the images of
    /// another, which has none of its own (`sender` as -roiDeleteAll: takes it).
    /// The volume lengths it read as it opened are still the original's, which
    /// may close first: they are forgotten here, not deleted from the database.
    static func startWithoutROIs(_ viewer: ViewerController, sender: Any?) {
        viewer.roiDeleteAll(sender)
        ViewerVolumeLengths.forgetHidden(in: viewer)
    }

    /// Renames the ROIs called `name` in every image of the current time point.
    static func rename(_ name: String?, to newName: String?, in viewer: ViewerController) {
        guard let slices = ViewerROISlices(viewer, movie: Int(viewer.horos_curMovieIndex)) else { return }
        for index in 0..<slices.count {
            for roi in slices.rois(at: index) where name != nil && roi.name == name {
                roi.name = newName
                post(.OsirixROIChange, roi)
            }
        }
    }

    /// Selects every ROI of the current time point, or none.
    static func selectAll(_ select: Bool, in viewer: ViewerController, recordUndo: Bool = true) {
        if recordUndo { viewer.add(toUndoQueue: "roi") }
        guard let slices = ViewerROISlices(viewer, movie: Int(viewer.horos_curMovieIndex)) else { return }
        for index in 0..<slices.count {
            for roi in slices.rois(at: index) {
                roi.roImode = select ? ROI_selected : ROI_sleep
            }
        }
        viewer.horos_imageView?.needsDisplay = true
    }

    /// Deletes the unlocked ROIs called `name`, as one undo step.
    static func deleteUnlocked(named name: String?, in viewer: ViewerController) {
        viewer.add(toUndoQueue: "roi")
        remove(from: viewer) { name != nil && $0.name == name && !$0.locked }
        viewer.imageView()?.needsDisplay = true
    }

    /// Deletes unlocked generated ROIs of one name or all names as one undo step.
    static func deleteGenerated(named name: String?, in viewer: ViewerController) -> Int32 {
        for movie in 0..<Int(viewer.horos_maxMovieIndex) {
            viewer.saveROI(movie)
        }
        viewer.add(toUndoQueue: "roi")
        viewer.horos_imageView?.stopROIEditingForce(true)
        let removed = remove(from: viewer) {
            !$0.locked && $0.comments == "morphing generated" && (name == nil || $0.name == name)
        }
        viewer.horos_imageView?.setIndex(viewer.horos_imageView?.curImage ?? 0)
        return Int32(removed)
    }

    // MARK: Volume content

    /// Erase Content rewrites the pixel data of every image of the series that
    /// contains a ROI with the selected name. Undo only tracks ROI objects, so
    /// the user is warned once (with an opt-out) that the pixels can only be
    /// brought back with ROI Volume > Restore Content.
    static func confirmErase(named name: String?, in viewer: ViewerController) -> Bool {
        let preferences = viewer.sessionGraph.preferences
        if preferences[ROINameCatalog.skipsEraseContentWarning] {
            return true
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(format: NSLocalizedString("Erase the content of ROI \u{201c}%@\u{201d} in the whole series?", comment: ""),
                                   (name ?? "(null)") as NSString)
        alert.informativeText = NSLocalizedString("The pixels inside every ROI with this name will be replaced in memory, on all images of the series. Undo does not revert pixel data: use ROI Volume > Restore Content to reload the original pixels from disk.", comment: "")
        alert.addButton(withTitle: NSLocalizedString("Erase", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = NSLocalizedString("Do not ask again", comment: "")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        if alert.suppressionButton?.state == .on {
            preferences.set(true, for: ROINameCatalog.skipsEraseContentWarning)
        }
        return true
    }

    /// Erases (`restore` false) or restores the content of the selected ROI's
    /// volume in every image of the series, then measures every ROI again.
    static func eraseOrRestoreVolume(restore: Bool, in viewer: ViewerController) {
        for movie in 0..<Int(viewer.horos_maxMovieIndex) {
            viewer.saveROI(movie)
        }
        _ = viewer.computeInterval()
        guard let selected = viewer.selectedROI() else {
            HorosAlertPanel.runCritical(title: NSLocalizedString("ROIs Volume Error", comment: ""), message: NSLocalizedString("Select a ROI.", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }
        if !restore && viewer.confirmROIVolumeErase(forName: selected.name) == false {
            return
        }
        var error: NSString? = nil
        _ = viewer.computeVolume(selected, points: nil, generateMissingROIs: true, generatedROIs: nil, computeData: nil, error: &error)
        if let error {
            HorosAlertPanel.runCritical(title: NSLocalizedString("ROIs Volume Error", comment: ""), message: error as String, defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }
        let current = Int(viewer.horos_curMovieIndex)
        if restore {
            viewer.roiSetPixels(selected, 0, false, false, -Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude, 0, true)
        } else {
            let minimum = (viewer.horos_pixList(at: current)?.firstObject as? DCMPix)?.minValueOfSeries ?? 0
            viewer.roiSetPixels(selected, 0, false, false, -Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude, minimum, false)
        }
        // The window level again, then every ROI measured again.
        var level: Float = 0, width: Float = 0
        viewer.horos_imageView?.getWLWW(&level, &width)
        viewer.horos_imageView?.setWLWW(level, width)
        for movie in 0..<Int(viewer.horos_maxMovieIndex) {
            let slices = ViewerROISlices(viewer, movie: movie)
            for (index, pix) in (viewer.horos_pixList(at: movie) as? [Any] ?? []).enumerated() {
                for roi in slices?.rois(at: index) ?? [] { roi.recompute() }
                (pix as? DCMPix)?.changeWLWW(level, width)
            }
        }
        post(.OsirixUpdateVolumeData, viewer.horos_pixList(at: current))
    }
}

// MARK: - Names

/// The names of ROIs a viewer offers in its menus: the default names every
/// viewer shares, which plugins may replace, then those of its own ROIs.
@MainActor enum ViewerROINames {
    /// The default names as they were given, the object plugins set and read
    /// back (the plugin manager gives a mutable array, which plugins may change).
    static var defaults: NSArray? = nil

    /// The names `viewer` offers now, published in its state.
    static func names(of viewer: ViewerController) -> [String] {
        var found: [String?] = []
        for movie in 0..<Int(viewer.horos_maxMovieIndex) {
            guard let slices = ViewerROISlices(viewer, movie: movie) else { continue }
            for index in 0..<min(slices.count, viewer.horos_pixList(at: movie)?.count ?? 0) {
                found += slices.rois(at: index).map(\.name)
            }
        }
        let names = ROINameCatalog.names(defaults: (defaults as? [Any] ?? []).compactMap { $0 as? String }, found: found)
        viewer.horos_ROINamesArray = names
        return names
    }

    /// What tells the series `viewer` shows from another's, for the title of
    /// a window about its ROIs, whose names repeat from one series to the
    /// next: the study's description and date, the series' name and number.
    static func seriesTitle(of viewer: ViewerController) -> String {
        let series = (viewer.horos_fileList(at: Int(viewer.horos_curMovieIndex))?.firstObject as? DicomImage)?.series
        let date = series?.study?.date.flatMap { UserDefaults.dateFormatter()?.string(from: $0) }
        let title = [series?.study?.studyName, date, series?.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " - ")
        guard let number = series?.id?.stringValue, !number.isEmpty else { return title }
        return title + " (\(number))"
    }
}

// MARK: - Files

/// The ROI files the viewer imports and exports through its panels.
@MainActor enum ViewerROIFiles {

    /// Asks for ROI files and imports them.
    static func chooseAndLoad(into viewer: ViewerController) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "roi")!, UTType(filenameExtension: "rois_series")!, UTType(filenameExtension: "xml")!, UTType(filenameExtension: "json")!]
        panel.begin { result in
            if result == .OK { load(panel.urls, into: viewer) }
        }
    }

    /// Imports the files chosen, each by the importer of its own extension:
    /// the JSON interchange files, the XML files, each .rois_series archive,
    /// and the .roi archives together.
    static func load(_ urls: [URL], into viewer: ViewerController) {
        let groups = roiImportGroups(urls)
        for path in groups.json {
            viewer.roiLoadFromInterchangeFile(path)
        }
        if !groups.xml.isEmpty {
            viewer.horos_imageView?.roiLoad(fromXMLFiles: groups.xml)
        }
        for path in groups.series {
            viewer.roiLoad(fromSeries: path)
        }
        if !groups.roi.isEmpty {
            do {
                try viewer.importROIFiles(groups.roi)
            } catch {
                viewer.presentROIImportError(forPath: groups.roi.last ?? "", error: error)
            }
        }
    }

    /// Imports a .rois_series archive; a nil path reaches the importer as an empty one.
    static func loadSeries(_ path: String?, into viewer: ViewerController) {
        do {
            try viewer.importROIArchive(fromPath: path ?? "")
        } catch {
            viewer.presentROIImportError(forPath: path ?? "", error: error)
        }
    }

    /// Asks where to save the ROIs of every image of every time point as a
    /// .rois_series archive, or says there are none.
    static func chooseAndSaveSeries(of viewer: ViewerController) {
        var perMovie: [[[ROI]]] = []
        for movie in 0..<Int(viewer.horos_maxMovieIndex) {
            let slices = ViewerROISlices(viewer, movie: movie)
            perMovie.append((0..<(viewer.horos_pixList(at: movie)?.count ?? 0)).map { slices?.rois(at: $0) ?? [] })
        }
        guard perMovie.contains(where: { $0.contains { !$0.isEmpty } }) else {
            HorosAlertPanel.runCritical(title: NSLocalizedString("ROIs Save Error", comment: ""), message: NSLocalizedString("No ROIs in this series!", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }
        chooseAndSave(perMovie, of: viewer)
    }

    /// Asks where to save the selected ROIs, `reach`, when images that are not
    /// shown have some: a .rois_series archive, whose lists put each ROI back
    /// on its image. A .roi file would not say which one that is.
    static func chooseAndSaveSelected(_ reach: ROICommandReach<ROI>, of viewer: ViewerController) {
        chooseAndSave(selection(reach, of: viewer), of: viewer, message: ViewerROISelection.seriesTitle(reach))
    }

    /// The ROIs of `reach` on their images: empty lists for the other images
    /// and time points, which the importer counts.
    static func selection(_ reach: ROICommandReach<ROI>, of viewer: ViewerController) -> [[[ROI]]] {
        let chosen = Set(reach.series.map(ObjectIdentifier.init))
        return (0..<Int(viewer.horos_maxMovieIndex)).map { movie in
            let slices = movie == Int(viewer.horos_curMovieIndex) ? ViewerROISlices(viewer, movie: movie) : nil
            return (0..<(viewer.horos_pixList(at: movie)?.count ?? 0)).map { slices?.rois(at: $0).filter { chosen.contains(ObjectIdentifier($0)) } ?? [] }
        }
    }

    private static func chooseAndSave(_ perMovie: [[[ROI]]], of viewer: ViewerController, message: String? = nil) {
        let panel = NSSavePanel()
        if let message { panel.message = message }
        panel.canSelectHiddenExtension = false
        panel.allowedContentTypes = [UTType(filenameExtension: "rois_series")!]
        panel.nameFieldStringValue = (viewer.fileList()?.firstObject as? DicomImage)?.series?.name ?? ""
        panel.begin { result in
            // Compatibility: .rois_series is the typedstream of arrays of
            // mutable arrays that released Horos/OsiriX and the restricted
            // ROI importer read, not a keyed archive.
            guard result == .OK, let path = panel.url?.path else { return }
            let archive = NSMutableArray(array: perMovie.map { movie in NSMutableArray(array: movie.map { NSMutableArray(array: $0) }) })
            ViewerROIInterchange.saveArchive(archive, toFile: path)
        }
    }
}

// MARK: - The selectors

public extension ViewerController {

    @objc(defaultROINames)
    class func defaultROINames() -> NSArray! {
        ViewerROINames.defaults
    }

    @objc(setDefaultROINames:)
    class func setDefaultROINames(_ rn: NSArray!) {
        ViewerROINames.defaults = rn
    }

    @objc(loadROI:)
    func loadROI(_ mIndex: Int) {
        ViewerROIArchives.load(self, movieIndex: mIndex)
    }

    @objc(areROIsArraysIdentical:with:)
    class func areROIsArraysIdentical(_ copy: NSArray!, with roisArray: NSArray!) -> Bool {
        ViewerROIArchives.identical(copy as? [Any] ?? [], roisArray as? [Any] ?? [])
    }

    @objc(flipROIHorizontally:)
    @IBAction func flipROIHorizontally(_ sender: Any!) {
        for case let roi as ROI in selectedROIs() as? [Any] ?? [] { roi.flipVertically(false) }
    }

    @objc(flipROIVertically:)
    @IBAction func flipROIVertically(_ sender: Any!) {
        for case let roi as ROI in selectedROIs() as? [Any] ?? [] { roi.flipVertically(true) }
    }

    @objc(saveROI:)
    func saveROI(_ mIndex: Int) {
        saveROI(mIndex, later: false)
    }

    /// The type of what a save copies from the viewer, as ROISaveJob names it.
    internal typealias ROISaveSnapshot = ViewerROISaveSnapshot

    @objc(saveROI:later:)
    func saveROI(_ mIndex: Int, later: Bool) {
        ViewerROIArchives.save(self, movieIndex: mIndex, later: later)
    }

    /// Writes the ROIs of slice `i` of the snapshot, when they changed.
    internal static func archiveROIs(of i: Int, in snapshot: ROISaveSnapshot) -> ROIArchiveOutcome {
        ViewerROIArchives.archiveROIs(of: i, in: snapshot)
    }

    // -newROI: stays in ViewerController.m (a "new" method returning an
    // object it does not own).

    @objc(containsROI:)
    func contains(_ roi: ROI!) -> Bool {
        guard let roi, let slices = ViewerROISlices(self, movie: Int(horos_curMovieIndex)) else { return false }
        return (0..<slices.count).contains { slices.rois(at: $0).contains { $0 === roi } }
    }

    @objc(generateROINamesArray)
    func generateROINamesArray() -> NSMutableArray! {
        NSMutableArray(array: ViewerROINames.names(of: self))
    }

    @objc(imageForROI:)
    func image(forROI i: ToolMode) -> NSImage! {
        let names: [ToolMode: String] = [
            .tWL: "WLWW", .tZoom: "Zoom", .tTranslate: "Move", .tRotate: "Rotate", .tNext: "Stack", .tMesure: "Length",
            .tAngle: "Angle", .tROI: "Rectangle", .tOval: "Oval", .tText: "Text", .tArrow: "Arrow",
            .tOPolygon: "Opened Polygon", .tCPolygon: "Closed Polygon", .tPencil: "Pencil", .t2DPoint: "Point",
            .tPlain: "Brush", .tRepulsor: "Repulsor", .tROISelector: "ROISelector", .tAxis: "Axis",
            .tDynAngle: "DynamicAngle", .tTAGT: "PerpendicularLines",
        ]
        return i == .tStructureBrush ? ViewerStructureCommand.brushIcon : names[i].flatMap { NSImage(named: $0) }
    }

    /// Shows the ROI manager window, which lists this viewer's ROIs from then on, or opens one.
    @objc(roiGetManager:)
    @IBAction func roiGetManager(_ sender: Any!) {
        let open = NSApp.windows.compactMap { $0.windowController as? ROIManagerController }.filter { !horosWindowControllerIsClosing($0) }
        for manager in open {
            manager.list(self)
            manager.window?.makeKeyAndOrderFront(self)
        }
        guard open.isEmpty else { return }
        // The manager releases itself when its window closes (-windowWillClose:).
        let manager = Unmanaged.passRetained(ROIManagerController(viewer: self)).takeUnretainedValue()
        manager.showWindow(self)
        manager.window?.makeKeyAndOrderFront(self)
    }

    @objc(addRoiFromFullStackBuffer:)
    func addRoi(fromFullStackBuffer buff: UnsafeMutablePointer<UInt8>!) {
        addRoi(fromFullStackBuffer: buff, withName: "")
    }

    @objc(addPlainRoiToCurrentSliceFromBuffer:)
    func addPlainRoiToCurrentSlice(fromBuffer buff: UnsafeMutablePointer<UInt8>!) {
        addPlainRoiToCurrentSlice(fromBuffer: buff, withName: "")
    }

    @objc(addPlainRoiToCurrentSliceFromBuffer:withName:)
    func addPlainRoiToCurrentSlice(fromBuffer buff: UnsafeMutablePointer<UInt8>!, withName name: String!) {
        for (index, label) in ViewerROICreation.labels(of: self, in: buff, fullStack: false).enumerated() {
            addPlainRoiToCurrentSlice(fromBuffer: buff, forSpecificValue: label, with: ViewerROICreation.colour(ofRegion: index), withName: name)
        }
    }

    @objc(addPlainRoiToCurrentSliceFromBuffer:forSpecificValue:withColor:withName:)
    func addPlainRoiToCurrentSlice(fromBuffer buff: UnsafeMutablePointer<UInt8>!, forSpecificValue value: UInt8, with aColor: RGBColor, withName name: String!) {
        ViewerROICreation.addBrushes(to: self, from: buff, label: value, colour: aColor, name: name, fullStack: false)
    }

    @objc(addRoiFromFullStackBuffer:withName:)
    func addRoi(fromFullStackBuffer buff: UnsafeMutablePointer<UInt8>!, withName name: String!) {
        for (index, label) in ViewerROICreation.labels(of: self, in: buff, fullStack: true).enumerated() {
            addRoi(fromFullStackBuffer: buff, forSpecificValue: label, with: ViewerROICreation.colour(ofRegion: index), withName: name)
        }
    }

    @objc(addRoiFromFullStackBuffer:forSpecificValue:withColor:)
    func addRoi(fromFullStackBuffer buff: UnsafeMutablePointer<UInt8>!, forSpecificValue value: UInt8, with aColor: RGBColor) {
        addRoi(fromFullStackBuffer: buff, forSpecificValue: value, with: aColor, withName: "")
    }

    @objc(addRoiFromFullStackBuffer:forSpecificValue:withColor:withName:)
    func addRoi(fromFullStackBuffer buff: UnsafeMutablePointer<UInt8>!, forSpecificValue value: UInt8, with aColor: RGBColor, withName name: String!) {
        ViewerROICreation.addBrushes(to: self, from: buff, label: value, colour: aColor, name: name, fullStack: true)
    }

    @objc(addLayerRoiToCurrentSliceWithImage:referenceFilePath:layerPixelSpacingX:layerPixelSpacingY:)
    func addLayerRoiToCurrentSlice(with image: NSImage!, referenceFilePath path: String!, layerPixelSpacingX: Float, layerPixelSpacingY: Float) -> ROI! {
        ViewerROICreation.addLayer(to: self, image: image, referenceFilePath: path,
                                   layerPixelSpacingX: layerPixelSpacingX, layerPixelSpacingY: layerPixelSpacingY)
    }

    @objc(createLayerROIFromROI:)
    func createLayerROI(from roi: ROI!) -> ROI! {
        ViewerROICreation.layer(from: roi, in: self)
    }

    @objc(createLayerROIFromSelectedROI)
    func createLayerROIFromSelectedROI() {
        _ = createLayerROI(from: selectedROI())
    }

    @objc(createLayerROIFromSelectedROI:)
    @IBAction func createLayerROIFromSelectedROI(_ sender: Any!) {
        createLayerROIFromSelectedROI()
    }

    @objc(deleteROI:)
    func delete(_ roi: ROI!) {
        horos_imageView?.stopROIEditingForce(true)
        ViewerROIEdits.remove(from: self) { $0 === roi }
    }

    @objc(deleteSeriesROIwithName:)
    func deleteSeriesROIwithName(_ name: String!) {
        horos_imageView?.stopROIEditingForce(true)
        ViewerROIEdits.remove(from: self) { name != nil && $0.name == name }
    }

    @objc(renameSeriesROIwithName:newName:)
    func renameSeriesROIwithName(_ name: String!, newName newString: String!) {
        ViewerROIEdits.rename(name, to: newString, in: self)
    }

    @objc(roiLoadFromSeries:)
    func roiLoad(fromSeries filename: String!) {
        ViewerROIFiles.loadSeries(filename, into: self)
    }

    @objc(roiLoadFromFiles:)
    @IBAction func roiLoadFromFiles(_ sender: Any!) {
        ViewerROIFiles.chooseAndLoad(into: self)
    }

    @objc(roiSaveSeries:)
    @IBAction func roiSaveSeries(_ sender: Any!) {
        ViewerROIFiles.chooseAndSaveSeries(of: self)
    }

    @objc(roiSelectDeselectAll:)
    @IBAction func roiSelectDeselectAll(_ sender: Any!) {
        ViewerROIEdits.selectAll(ViewerSender.tag(sender) != 0, in: self)
    }

    @objc(confirmROIVolumeEraseForName:)
    func confirmROIVolumeErase(forName name: String!) -> Bool {
        ViewerROIEdits.confirmErase(named: name, in: self)
    }

    @objc(roiVolumeEraseRestore:)
    @IBAction func roiVolumeEraseRestore(_ sender: Any!) {
        ViewerROIEdits.eraseOrRestoreVolume(restore: ViewerSender.tag(sender) != 0, in: self)
    }

    @objc(roiIntDeleteAllROIsWithSameName:)
    func roiIntDeleteAllROIs(withSameName name: String!) {
        ViewerROIEdits.deleteUnlocked(named: name, in: self)
    }

    @objc(roiDeleteAllROIsWithSameName:)
    @IBAction func roiDeleteAllROIsWithSameName(_ sender: Any!) {
        guard let selected = selectedROI() else {
            HorosAlertPanel.runCritical(title: NSLocalizedString("ROIs Error", comment: ""), message: NSLocalizedString("Select a ROI to delete all ROIs with the same name.", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }
        roiIntDeleteAllROIs(withSameName: selected.name)
    }

    @objc(roiDeleteWithName:)
    func roiDelete(withName name: String!) {
        roiIntDeleteAllROIs(withSameName: name)
    }

    @objc(roiIntDeleteGeneratedROIsForName:)
    func roiIntDeleteGeneratedROIs(forName name: String!) -> Int32 {
        ViewerROIEdits.deleteGenerated(named: name, in: self)
    }

    @objc(roiDeleteGeneratedROIsForName:)
    func roiDeleteGeneratedROIs(forName name: String!) {
        _ = roiIntDeleteGeneratedROIs(forName: name)
    }

    @objc(roiDeleteGeneratedROIs:)
    @IBAction func roiDeleteGeneratedROIs(_ sender: Any!) {
        roiDeleteGeneratedROIs(forName: nil)
    }
}
