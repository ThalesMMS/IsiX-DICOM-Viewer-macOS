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
import CoreData
import ObjectiveC
import IsiXImaging
import IsiXPreferences

/// The renderer owns the old volume until it closes. Track those exact
/// source rows and decoded revisions, independently of the 2D selection.
@MainActor final class ReconstructionSourceMonitor: NSObject {
    private weak var window: NSWindow?

    private struct Source {
        let series: DicomSeries
        let studyUID: String
        let seriesUID: String
        let originalRows: Set<NSManagedObjectID>
        var frames: Set<NSManagedObjectID> = []
        var revisions: [String: FileRevision] = [:]
        var tracked = false
    }

    private var sources: [NSManagedObjectID: Source] = [:]
    private var status = ReconstructionSourceStatus.local
    private var scheduled = false
    private var verification: Task<Void, Never>?

    init(window: NSWindow?, primary: ViewerController, fusion: ViewerController? = nil) {
        super.init()
        guard let window else { return }
        self.window = window
        for owner in [primary, fusion].compactMap({ $0 }) {
            for time in 0..<Int(owner.horos_maxMovieIndex) {
                guard let files = owner.horos_fileList(at: time) else { continue }
                let pixels = owner.horos_pixList(at: time)
                for (i, item) in files.enumerated() {
                    guard let image = item as? DicomImage, let series = image.series,
                          let studyUID = series.study?.studyInstanceUID, let uid = series.seriesDICOMUID else { continue }
                    let id = series.objectID
                    if sources[id] == nil {
                        let rows = Set(series.images?.compactMap { ($0 as? DicomImage)?.objectID } ?? [])
                        sources[id] = Source(series: series, studyUID: studyUID, seriesUID: uid, originalRows: rows)
                    }
                    sources[id]?.frames.insert(image.objectID)
                    if let pixels, i < pixels.count, let pix = pixels[i] as? DCMPix,
                       let loaded = pix.loadedFileRevision() as? FileRevision {
                        sources[id]?.revisions[loaded.path] = loaded
                    }
                }
            }
        }
        guard !sources.isEmpty else { return }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(close), name: NSWindow.willCloseNotification, object: window)
        center.addObserver(self, selector: #selector(changed), name: RetrieveViewing.stateDidChangeNotification, object: nil)
        for context in Set(sources.values.compactMap({ $0.series.managedObjectContext })) {
            center.addObserver(self, selector: #selector(changed), name: .NSManagedObjectContextObjectsDidChange, object: context)
        }
        update()
    }

    @objc private func close(_ note: Notification) {
        NotificationCenter.default.removeObserver(self)
        verification?.cancel()
        window = nil
        sources.removeAll()
    }

    @objc private func changed(_ note: Notification) {
        guard !scheduled, status != .stale else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            self?.scheduled = false
            self?.update()
        }
    }

    private func display(_ next: ReconstructionSourceStatus) {
        guard status != next, status != .stale else { return }
        status = next
        window?.subtitle = next.message
    }

    private func update() {
        guard window != nil, status != .stale else { return }
        var next = ReconstructionSourceStatus.local
        var revisions: [String: FileRevision] = [:]
        for (id, source) in sources {
            let state = RetrieveViewing.shared.state(studyUID: source.studyUID, seriesUID: source.seriesUID)
            // Followed from a double click, its state answers for the volume to
            // the end. A transfer nobody double-clicked leaves none once it has
            // ended whole: the volume is then judged by its rows, as a local one.
            let tracked = source.tracked || state?.opensViewer == true
            if !source.tracked && tracked { sources[id]?.tracked = true }
            guard !source.series.isDeleted, source.series.managedObjectContext != nil else { display(.stale); return }
            let current = Set(source.series.images?.compactMap { ($0 as? DicomImage)?.objectID } ?? [])
            // A local 3D view can legitimately show a subseries selected at
            // opening. Its source rows must still be the same as at opening.
            let required = tracked ? source.frames : source.originalRows
            let changed = required != current || source.series.seriesDICOMUID != source.seriesUID ||
                source.series.study?.studyInstanceUID != source.studyUID
            next = max(next, .status(state, changed: changed, wasTracked: tracked))
            revisions.merge(source.revisions) { first, _ in first }
        }
        verification?.cancel()
        display(next)
        guard status != .stale, !revisions.isEmpty else { return }
        verification = Task.detached(priority: .utility) { [weak self, revisions] in
            for revision in revisions.values {
                guard !Task.isCancelled else { return }
                if !revision.matchesDisk() {
                    await MainActor.run { [weak self] in
                        guard !Task.isCancelled, self?.window != nil else { return }
                        self?.display(.stale)
                    }
                    return
                }
            }
        }
    }

    /// Recheck at the command boundary too. A notification may still be
    /// coalesced when the export menu is selected.
    func allowsVolumeOperation() -> Bool {
        update()
        if status.permitsWholeVolume {
            for source in sources.values {
                if source.revisions.values.contains(where: { !$0.matchesDisk() }) {
                    display(.stale)
                    break
                }
            }
        }
        guard status.permitsWholeVolume else {
            if let window, window.attachedSheet == nil {
                let alert = NSAlert()
                alert.messageText = status.message
                alert.informativeText = NSLocalizedString("This operation needs a complete, current volume. Reopen the reconstruction from the updated 2D viewer.", comment: "")
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
            return false
        }
        return true
    }
}

// What a 2D viewer does while its series is being retrieved, and whenever the
// database changes: the status it draws over a series still arriving, the
// redraw when the retrieve's state changes, and the refresh from the database.
// Images of its patient build its series list again; images of its series
// reload it, at most twice a second and on the image being looked at, unless
// the viewer shows something else than the series as its files have it; a
// patient's comparatives build the list again. Which of those a batch asks is
// IsiXImaging's DatabaseRefreshPlan. The viewer's selectors stay as façades in
// ViewerController+RetrieveAndView.swift and ViewerController+DatabaseRefresh.swift.

/// The progressive display of one viewer's series during a retrieve, and its
/// refresh from the database.
///
/// One per viewer, made on first use and kept by the viewer. It holds no
/// reference to the viewer: each call receives it.
@MainActor
final class ProgressiveRetrieveState {

    /// The refresh of every viewer at once (`static int
    /// avoidReentryRefreshDatabase` of the former -refreshDatabase:): a refresh
    /// that reloads a series opens it again, which posts what refreshes again.
    private static var refreshDepth = 0

    private let preferences: any PreferenceStore
    /// The reloads of the series as instances arrive, made on first use.
    private var coalescer: RefreshCoalescer?
    /// The refreshes put off while the operator drags, and the reload put off
    /// by the coalescer.
    private let laterRefreshes = DeferredCalls()
    /// The reload that waits for a 3D window to let go of the volume.
    private let heldReload = ReloadHeldForWindows()
    /// The slices of a part of the series the user asked for, while the viewer
    /// shows them.
    private weak var chosenPart: AnyObject?
    /// The series that got images the viewer does not show, since a reload
    /// would undo what the user made of it; empty when it shows them all.
    private var seriesHeldBack: Set<NSManagedObjectID> = []
    /// The slices and the number of times last looked at for those images.
    private weak var slicesLookedAt: AnyObject?
    private var timesLookedAt = 0

    private init(preferences: any PreferenceStore) {
        self.preferences = preferences
    }

    /// The state of `viewer`, made on first use and kept by the viewer.
    static func of(_ viewer: ViewerController) -> ProgressiveRetrieveState {
        if let existing = objc_getAssociatedObject(viewer, stateKey.key) as? ProgressiveRetrieveState { return existing }
        let made = ProgressiveRetrieveState(preferences: viewer.sessionGraph.preferences)
        objc_setAssociatedObject(viewer, stateKey.key, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    /// The reloads' coalescer; nil while the progressive display is off.
    func refreshCoalescer() -> RefreshCoalescer? {
        guard preferences[NetworkPreferences.progressiveRetrieveViewing] else { return nil }
        if coalescer == nil {
            coalescer = RefreshCoalescer.standard()
        }
        return coalescer
    }

    /// The retrieve's state of the series `viewer` shows; nil for a series
    /// nobody is retrieving.
    private func retrieveState(of viewer: ViewerController) -> RetrieveViewingState? {
        RetrieveViewing.shared.state(studyUID: viewer.currentStudy()?.studyInstanceUID ?? "",
                                     seriesUID: viewer.currentSeries()?.seriesDICOMUID ?? "")
    }

    /// What the image view draws while the series is still being received,
    /// or ended short or unverified, and that images arrived which it does not
    /// show. Empty otherwise for a series nobody is retrieving.
    func statusOverlay(of viewer: ViewerController) -> String {
        let status = retrieveState(of: viewer)?.overlayText(showing: {
            RetrieveViewing.uniqueInstanceCount(ofImages: (viewer.horos_fileList(at: Int(viewer.horos_curMovieIndex)) ?? []).compactMap { $0 as? NSObject })
        }) ?? ""
        guard holdsImagesBack(in: viewer) else { return status }
        let notice = NSLocalizedString("New images not shown: choose the series again",
                                       comment: "Over the image of a series still arriving, whose plane, pixels or selection of images the user changed")
        return status.isEmpty ? notice : status + " · " + notice
    }

    /// `viewer` shows a part of its series that the user asked for: the images
    /// that arrive do not put the whole series in its place.
    func keepsPartShown(in viewer: ViewerController) {
        chosenPart = viewer.horos_pixList(at: 0)
    }

    /// Whether a reload of the series would undo what the user made of it: a
    /// change of plane or another post processing, pixels written, the key
    /// images alone or a part of the series.
    private func keepsWhatItShows(_ viewer: ViewerController) -> Bool {
        if viewer.horos_postprocessed || viewer.horos_displayOnlyKeyImages { return true }
        if let chosenPart, chosenPart === viewer.horos_pixList(at: 0) { return true }
        return (0..<max(Int(viewer.horos_maxMovieIndex), 1)).contains { time in
            viewer.horos_pixArray(time).contains { $0.hasEditedPixels }
        }
    }

    /// The series shown at each time of `viewer`, once each.
    private func seriesShown(in viewer: ViewerController) -> [DicomSeries] {
        var found: Set<NSManagedObjectID> = []
        return (0..<max(Int(viewer.horos_maxMovieIndex), 1)).compactMap { time in
            (viewer.horos_fileList(at: time)?.firstObject as? DicomImage)?.series
        }.filter { found.insert($0.objectID).inserted }
    }

    /// Images of the series arrived and `viewer` keeps what it shows: it says
    /// so, and the list of series and the count of the retrieve follow them.
    private func holdBack(in viewer: ViewerController, rebuildSeriesList: Bool) {
        let series = seriesShown(in: viewer)
        seriesHeldBack = Set(series.map(\.objectID))
        // A batch can hold images the viewer already shows (files imported
        // again): holdsImagesBack looks for others.
        slicesLookedAt = nil
        if rebuildSeriesList { viewer.buildMatrixPreview(false) }
        for each in series {
            RetrieveViewing.shared.localCountChanged(studyUID: each.study?.studyInstanceUID ?? "", seriesUID: each.seriesDICOMUID ?? "",
                                                     localCount: RetrieveViewing.uniqueInstanceCount(ofStudyOrSeries: each))
        }
        viewer.horos_imageView?.needsDisplay = true
    }

    /// Whether images of the series `viewer` shows arrived and are not in it.
    /// Its lists are looked at once after a batch and each time they change:
    /// the slices of a change of plane all have the first file, and hold the
    /// others back still.
    @discardableResult
    func holdsImagesBack(in viewer: ViewerController) -> Bool {
        guard !seriesHeldBack.isEmpty else { return false }
        let slices = viewer.horos_pixList(at: 0), times = Int(viewer.horos_maxMovieIndex)
        if slices != nil && slices === slicesLookedAt && times == timesLookedAt { return true }
        guard let browser = viewer.sessionGraph.processGraph.currentBrowser else { return true }
        (slicesLookedAt, timesLookedAt) = (slices, times)

        let series = seriesShown(in: viewer)
        let shown = Set((0..<max(times, 1)).flatMap { time in
            (viewer.horos_fileList(at: time) ?? []).compactMap { ($0 as? DicomImage)?.objectID }
        })
        let showsAll = series.allSatisfy { each in
            (browser.childrenArray(each) ?? []).allSatisfy { image in (image as? DicomImage).map { shown.contains($0.objectID) } ?? true }
        }
        if showsAll || seriesHeldBack.isDisjoint(with: series.map(\.objectID)) { seriesHeldBack = [] }
        return !seriesHeldBack.isEmpty
    }

    /// Whether the series is still arriving, or ended short.
    func isReceivingPartialSeries(_ viewer: ViewerController) -> Bool {
        retrieveState(of: viewer)?.isPartial ?? false
    }

    /// The retrieve of the study `note` names changed state: the viewer
    /// showing that study redraws its status.
    func retrieveStateChanged(_ note: Notification?, viewer: ViewerController) {
        if (note?.object as? NSObject)?.isEqual(viewer.currentStudy()?.studyInstanceUID) ?? false {
            viewer.horos_imageView?.needsDisplay = true
        }
    }

    /// The comparatives of `patientUID` changed: the series list is built
    /// again when the viewer shows that patient (compared without case,
    /// diacritics or width; a nil patient compared as the same, as a message
    /// to nil answered NSOrderedSame).
    func comparativesChanged(patientUID: String?, viewer: ViewerController) {
        let files = viewer.horos_fileList(at: Int(viewer.horos_curMovieIndex))
        guard let firstObject = files?.firstObject as? DicomImage else { return }

        let same: Bool
        if let patientUID {
            guard let other = firstObject.series?.study?.patientUID else { return }
            same = (patientUID as NSString).compare(other, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
        } else {
            same = true
        }
        if same {
            viewer.buildMatrixPreview(false)
        }
    }

    /// Images arrived in the database (`newImages`, or nil for any change):
    /// `viewer` follows them, then `passOn` hands the change to the window
    /// controller. Nothing happens inside another viewer's refresh.
    func refresh(_ viewer: ViewerController, newImages: [Any]?, passOn: () -> Void) {
        if Self.refreshDepth > 0 {
            return
        }

        Self.refreshDepth += 1
        defer { Self.refreshDepth -= 1 }

        if let exception = HorosObjCException.caught({
            if self.refreshOnce(viewer, newImages: newImages) { passOn() }
        }) {
            _N2LogExceptionImpl(exception, false, "-[ViewerController refreshDatabase:]")
        }
    }

    /// The refresh itself; false when it is put off.
    private func refreshOnce(_ viewer: ViewerController, newImages: [Any]?) -> Bool {
        if viewer.horos_imageView?.mouseDragging ?? false {
            refreshLater(viewer, newImages: newImages, after: 0.1, replacing: false)
            return false
        }

        let movieIndex = Int(viewer.horos_curMovieIndex)
        let firstObject = viewer.horos_fileList(at: movieIndex)?.firstObject as? DicomImage
        let phaseCount = max(Int(viewer.horos_maxMovieIndex), 1)
        // A later batch may complete a phase other than the active one.
        let openSeries = Set((0..<phaseCount).compactMap { time in
            (viewer.horos_fileList(at: time)?.firstObject as? DicomImage)?.series?.objectID
        })
        let patient = firstObject?.series?.study?.patientUID

        let plan = DatabaseRefreshPlan.plan(
            newImages: newImages.map { $0.map { $0 as? DicomImage } },
            showsAnImage: firstObject != nil,
            isOfOpenSeries: { image in
                guard let id = image?.series?.objectID else { return false }
                return openSeries.contains(id)
            },
            isOfSamePatient: { image in
                guard let a = image?.series?.study?.patientUID, let patient else { return false }
                return (a as NSString).isEqual(to: patient)
            })

        if plan.rebuildSeriesList {
            viewer.buildMatrixPreview(false)
        }

        if plan.reloadSeries {
            // Instances of the open series arrived. Reload at most twice a
            // second and never later than two seconds after the first request,
            // and keep the operator on the image being looked at: the index is
            // meaningless when instances arrive out of order, the SOP instance
            // and frame are not.
            //
            // What the user made of the series is not undone: the images wait
            // to be asked for (Revert Series after a change of plane, or the
            // series chosen again).
            let keepsWhatItShows = keepsWhatItShows(viewer)
            // A 3D window on the volume keeps it as it is: the reload waits
            // for that window to close, however many batches arrive meanwhile.
            guard keepsWhatItShows || !viewer.horosSeriesLoad.volumeIsUsedByOtherWindows else {
                heldReload.hold { [weak viewer] in viewer?.refreshDatabase(newImages) }
                return true
            }
            heldReload.drop()
            // The viewer's coalescer, through its selector (-horosRefreshCoalescer),
            // as the former refresh asked it.
            let coalescer = viewer.horosRefreshCoalescer()
            let now = Date.timeIntervalSinceReferenceDate
            let wait = coalescer?.request(at: now) ?? 0
            if wait > 0 {
                refreshLater(viewer, newImages: newImages, after: wait, replacing: true)
                return false
            }
            guard !keepsWhatItShows else {
                coalescer?.applied(at: now)
                holdBack(in: viewer, rebuildSeriesList: !plan.rebuildSeriesList)
                return true
            }
            let curImage = Int(viewer.horos_imageView?.curImage ?? 0)
            let files = viewer.horos_fileList(at: movieIndex)
            let shown = curImage >= 0 && curImage < (files?.count ?? 0) ? files?.object(at: curImage) as? DicomImage : nil
            let shownSOP = shown?.sopInstanceUID() ?? ""
            let shownFrame = Int(shown?.frameID?.int32Value ?? 0)
            let shownIndex = curImage

            if let browser = viewer.sessionGraph.processGraph.currentBrowser {
                if phaseCount > 1 {
                    guard let movie = updatedMovie(viewer, phaseCount: phaseCount, browser: browser) else {
                        coalescer?.applied(at: Date.timeIntervalSinceReferenceDate)
                        return true
                    }
                    _ = browser.openViewer(fromImages: movie, movie: true, viewer: viewer, keyImagesOnly: false, tryToFlipData: false)
                } else {
                    let children = browser.childrenArray(firstObject?.series) ?? []
                    _ = browser.openViewer(fromImages: [children], movie: false, viewer: viewer, keyImagesOnly: false, tryToFlipData: true)
                }
            }
            coalescer?.applied(at: Date.timeIntervalSinceReferenceDate)

            // The same SOP can contribute different frames to several phases.
            let times = (0..<max(Int(viewer.horos_maxMovieIndex), 1)).map { time in (viewer.horos_fileList(at: time) ?? []).compactMap { $0 as? DicomImage } }
            let sops = times.map { $0.map { $0.sopInstanceUID() ?? "" } }
            let time = (shownSOP.isEmpty ? nil : times.indices.first { time in
                times[time].indices.contains { index in
                    ViewerWorkspaceEntry.ImageReference.matches(sop: shownSOP, frame: shownFrame,
                                                                candidate: sops[time][index],
                                                                candidateFrame: Int(times[time][index].frameID?.int32Value ?? 0))
                }
            }) ?? min(movieIndex, times.count - 1)
            if !shownSOP.isEmpty && !times[time].isEmpty {
                if time != Int(viewer.horos_curMovieIndex) { viewer.setMovieIndex(Int16(truncatingIfNeeded: time)) }
                let frames = times[time].map { $0.frameID ?? NSNumber(value: 0) }
                let restored = RetrieveViewing.index(ofSOPInstanceUID: shownSOP, frame: shownFrame, inSOPInstanceUIDs: sops[time], frames: frames, fallback: shownIndex)
                if restored != Int(viewer.horos_imageView?.curImage ?? 0) {
                    viewer.horos_imageView?.setIndex(Int(truncatingIfNeeded: restored))
                    viewer.adjustSlider()
                }
            }
            if openSeries.count > 1 {
                for rows in times {
                    guard let series = rows.first?.series else { continue }
                    RetrieveViewing.shared.localCountChanged(studyUID: series.study?.studyInstanceUID ?? "",
                                                             seriesUID: series.seriesDICOMUID ?? "",
                                                             localCount: RetrieveViewing.uniqueInstanceCount(ofImages: rows))
                }
            } else {
                RetrieveViewing.shared.localCountChanged(studyUID: viewer.currentStudy()?.studyInstanceUID ?? "",
                                                         seriesUID: viewer.currentSeries()?.seriesDICOMUID ?? "",
                                                         localCount: RetrieveViewing.uniqueInstanceCount(ofImages: times.flatMap { $0 }))
            }
        }
        return true
    }

    private struct Frame: Hashable {
        let sop: String
        let number: Int
    }

    /// The open movie can be a selection of series or the times of a single
    /// series. Reconstruct it in full before replacing any of its images.
    /// An unchanged batch or an incomplete phase leaves the window intact.
    private func updatedMovie(_ viewer: ViewerController, phaseCount: Int, browser: BrowserController) -> [[DicomImage]]? {
        var displayed: [[DicomImage]] = []
        var series: [DicomSeries] = []
        for time in 0..<phaseCount {
            guard let rows = viewer.horos_fileList(at: time) as? [DicomImage], let owner = rows.first?.series,
                  rows.allSatisfy({ $0.series?.objectID == owner.objectID }) else { return nil }
            displayed.append(rows)
            series.append(owner)
        }
        let distinct = Set(series.map { $0.objectID }).count
        var proposed: [[DicomImage]] = []
        if distinct == 1 {
            guard let rows = browser.childrenArray(series[0]) as? [DicomImage] else { return nil }
            if let times = browser.viewerOpener.fileTimePoints(of: rows) as? [[DicomImage]] {
                proposed = times
            } else {
                let groups = SeriesSplitting.movieGroups(sliceLocations: rows.map { $0.sliceLocation?.floatValue ?? 0 })
                proposed = groups.map { $0.map { rows[$0] } }
            }
        } else {
            guard distinct == phaseCount else { return nil }
            for owner in series {
                guard let rows = browser.childrenArray(owner) as? [DicomImage] else { return nil }
                proposed.append(rows)
            }
        }

        let sizes = proposed.map { $0.map {
            FourDSeriesSelection.ImageSize(columns: $0.width()?.intValue ?? 0, rows: $0.height()?.intValue ?? 0)
        } }
        guard FourDSeriesSelection.check(sizes, maximum: Int(MAX4D)) == .accepted,
              sizes[0][0].columns > 0, sizes[0][0].rows > 0 else { return nil }
        func frames(_ rows: [DicomImage]) -> [Frame] {
            rows.map { Frame(sop: $0.sopInstanceUID() ?? "", number: Int($0.frameID?.int32Value ?? 0)) }
        }
        let candidates = proposed.map(frames)
        guard !candidates.contains(where: { $0.contains(where: { $0.sop.isEmpty }) }),
              let order = DatabaseRefreshPlan.movieOrder(displayed: displayed.map(frames), proposed: candidates) else { return nil }
        return order.map { proposed[$0] }
    }

    /// Refreshes `viewer` again `delay` seconds later with the same images.
    /// The coalescer's reload replaces the one it put off before: each reload
    /// reads the whole series, and the coalescer never puts one off past its
    /// deadline. A freed viewer is not refreshed.
    private func refreshLater(_ viewer: ViewerController, newImages: [Any]?, after delay: TimeInterval, replacing: Bool) {
        let name = replacing ? "coalescedReload" : "afterDragging"
        if replacing { laterRefreshes.cancel(name) }
        laterRefreshes.perform(name, after: delay) { [weak viewer] in
            viewer?.refreshDatabase(newImages)
        }
    }
}

/// A reload asked again when a window closes: the volume it would replace is
/// in use, and nothing announces who lets go of it but the windows' closing.
/// Only the last reload held is kept, since each reads the whole series; it is
/// held again by whoever runs it when the volume is still in use.
@MainActor final class ReloadHeldForWindows: NSObject {
    private var reload: (@MainActor () -> Void)?
    private let later = DeferredCalls()

    func hold(_ reload: @escaping @MainActor () -> Void) {
        if self.reload == nil {
            NotificationCenter.default.addObserver(self, selector: #selector(windowCloses(_:)), name: NSWindow.willCloseNotification, object: nil)
        }
        self.reload = reload
    }

    func drop() {
        guard reload != nil else { return }
        NotificationCenter.default.removeObserver(self)
        later.cancel("reload")
        reload = nil
    }

    /// The window still closes here: its controller lets go a moment later.
    @objc private func windowCloses(_ note: Notification) {
        later.cancel("reload")
        later.perform("reload", after: 0.2) { [weak self] in
            guard let self, let reload = self.reload else { return }
            self.drop()
            reload()
        }
    }
}

private let stateKey = IdentityToken()
