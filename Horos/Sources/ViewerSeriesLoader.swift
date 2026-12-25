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

import AppKit
import IsiXImaging
import IsiXPreferences

// Opening lists of database images in viewers, apart from the browser
// window: the key images of the lists, the memory check (with thinning when
// it does not fit), the pre-flip of series stored head first, reading the
// images, and a 2D viewer per list or one 4D viewer for all of them. The
// browser's -openViewerFromImages:… sends here; the rules are in
// IsiXImaging (ViewerOpeningRules.swift).

extension ViewerOpeningRequest {
    /// What is asked now: the command under way in the browser and the key of the last event.
    @MainActor init(of browser: BrowserController) {
        self.init(subSelection: browser.horos_openSubSeriesFlag, reparsed: browser.horos_openReparsedSeriesFlag,
                  option: NSApplication.shared.currentEvent?.modifierFlags.contains(.option) ?? false)
    }
}

/// `[[ViewerController alloc] initWithPix: f withFiles: d withVolume: v]`,
/// given the volume itself (Swift would pass the NSData parameter a copy).
/// The viewer keeps the reference of the allocation, as the former code
/// left it: it is released when its window closes.
@MainActor func allocateViewer(_ f: NSMutableArray, _ d: NSMutableArray, _ v: NSData?) -> ViewerController? {
    typealias Initializer = @convention(c) (AnyObject, Selector, NSMutableArray?, NSMutableArray?, NSData?) -> Unmanaged<AnyObject>?
    let selector = NSSelectorFromString("initWithPix:withFiles:withVolume:")
    guard let implementation = class_getMethodImplementation(ViewerController.self, selector),
          let allocated = (ViewerController.self as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() else { return nil }
    let made = unsafeBitCast(implementation, to: Initializer.self)(allocated, selector, f, d, v)
    return made?.takeUnretainedValue() as? ViewerController
}

/// `[viewer changeImageData: f :d :v :b]`, with the NSData object itself.
@MainActor func changeViewerImageData(_ viewer: ViewerController, _ f: NSMutableArray, _ d: NSMutableArray, _ v: NSData?, _ b: Bool) {
    typealias Send = @convention(c) (AnyObject, Selector, NSMutableArray?, NSMutableArray?, NSData?, ObjCBool) -> Void
    let selector = NSSelectorFromString("changeImageData::::")
    unsafeBitCast(viewer.method(for: selector), to: Send.self)(viewer, selector, f, d, v, ObjCBool(b))
}

/// `[viewer addMovieSerie: f :d :v]`, with the NSData object itself.
@MainActor func addViewerMovieSeries(_ viewer: ViewerController, _ f: NSMutableArray, _ d: NSMutableArray, _ v: NSData?) {
    typealias Send = @convention(c) (AnyObject, Selector, NSMutableArray?, NSMutableArray?, NSData?) -> Void
    let selector = NSSelectorFromString("addMovieSerie:::")
    unsafeBitCast(viewer.method(for: selector), to: Send.self)(viewer, selector, f, d, v)
}

/// What memory reads of a database image.
nonisolated func memoryImage(_ image: Any?) -> MemoryImage {
    let object = image as AnyObject?
    func value(_ key: String) -> NSNumber? { object?.value(forKey: key) as? NSNumber }
    return MemoryImage(width: value("width")?.int64Value ?? 0, height: value("height")?.int64Value ?? 0,
                       frames: value("numberOfFrames")?.int64Value ?? 0, series: value("numberOfSeries")?.int64Value ?? 0,
                       frameID: value("frameID")?.intValue)
}

@MainActor
final class ViewerSeriesLoader {

    private unowned let browser: BrowserController

    init(browser: BrowserController) {
        self.browser = browser
    }

    /// What the memory of the Mac leaves for the volumes about to open, with
    /// the volumes of the open viewers counted, each once: `replaced` gives its
    /// own back when it takes the new series.
    static func memoryBudget(replacing replaced: ViewerController?) -> ViewerMemoryBudget {
        var volumes: [ObjectIdentifier: UInt64] = [:]
        for case let viewer as ViewerController in ViewerController.get2DViewers() ?? [] where viewer !== replaced {
            for frame in 0..<max(Int(viewer.horos_maxMovieIndex), 0) {
                guard let volume = viewer.horos_volumeData(at: frame) as? NSData else { continue }
                volumes[ObjectIdentifier(volume)] = UInt64(volume.length)
            }
        }
        return ViewerMemoryBudget(physicalMemory: ProcessInfo.processInfo.physicalMemory, occupied: volumes.values.reduce(0, +))
    }

    /// Whether `viewer` shows the series of the `lists` already. It then takes
    /// them again as their images arrive, up to twice a second, or for its key
    /// images and back: the user let that series open, and is not asked again.
    private static func shows(_ lists: [[Any]], in viewer: ViewerController?) -> Bool {
        guard let viewer else { return false }
        let shown = Set((0..<max(Int(viewer.horos_maxMovieIndex), 1)).compactMap { time in
            (viewer.horos_fileList(at: time)?.firstObject as? DicomImage)?.series?.objectID
        })
        return lists.allSatisfy { list in
            guard let series = (list.first as? DicomImage)?.series?.objectID else { return false }
            return shown.contains(series)
        }
    }

    /// -computeEnoughMemory:: — whether the lists fit, with a probe of each
    /// held at once, and in the `budget` if there is one, and the megabytes
    /// they need.
    nonisolated static func enoughMemory(for lists: [[Any]], within budget: ViewerMemoryBudget? = nil,
                                         requiredMegabytes: UnsafeMutablePointer<UInt>?) -> Bool {
        requiredMegabytes?.pointee = 0
        if lists.isEmpty { return true }
        let thread = Thread.current
        var probes: [UnsafeMutableRawPointer] = []
        var counting = 0, inOperation = false
        var start = Date.timeIntervalSinceReferenceDate
        var result: (enough: Bool, requiredMegabytes: UInt) = (false, 0)
        // An image that cannot be read raises: the probes are freed and the
        // operation left before the exception goes on, as @finally did.
        let exception = HorosObjCException.caught {
            result = ViewerMemory.enoughMemory(
                imageCounts: lists.map(\.count), within: budget, image: { memoryImage(lists[$0][$1]) },
                allocate: { bytes in
                    guard let probe = malloc(Int(bytes)) else { return false }
                    probes.append(probe)
                    return true
                },
                willCount: { count in
                    counting = count
                    thread.enterOperation()
                    inOperation = true
                    thread.status = NSLocalizedString("Evaluating amount of memory needed...", comment: "")
                    start = Date.timeIntervalSinceReferenceDate
                },
                counted: { index in
                    if Date.timeIntervalSinceReferenceDate - start > 0.5 || index == counting - 1 {
                        thread.progress = Double(index + 1) / Double(counting)
                        start = Date.timeIntervalSinceReferenceDate
                    }
                },
                didCount: {
                    inOperation = false
                    thread.exitOperation()
                })
        }
        probes.forEach { free($0) }
        if inOperation { thread.exitOperation() }
        if let exception { exception.raise() }
        requiredMegabytes?.pointee = result.requiredMegabytes
        return result.enough
    }

    /// Whether the sub-series sheet can show: not over a full-screen window,
    /// nor twice.
    private var canShowSubSeriesSheet: Bool {
        [NSApp.mainWindow, NSApp.keyWindow].allSatisfy { ($0?.level.rawValue ?? 0) <= NSWindow.Level.modalPanel.rawValue }
            && !browser.horos_subSeriesWindowIsOn && browser.horos_subSeriesWindow != nil
    }

    /// -openViewerFromImages:movie:viewer:keyImagesOnly:tryToFlipData:. An
    /// opening that waited gives the `request` it took before.
    func open(_ toOpenArray: [[Any]], movie movieViewer: Bool, viewer: ViewerController?, keyImagesOnly keyImages: Bool,
              tryToFlipData: Bool, request: ViewerOpeningRequest? = nil) -> ViewerController? {
        if toOpenArray.isEmpty { return nil }
        var toOpenArray = toOpenArray
        let preferences = PreferencesSource.process.preferences
        // The list of series is not hidden while the images load: off for this
        // process (TemporaryPreferenceHolds), from the first question answered
        // to the end, which every way out of the loading below reaches.
        var listStays: TemporaryPreferenceHolds.Hold?

        var preFlippedData = false
        var movieController: ViewerController?
        var createdViewer = viewer
        let previousStudy = viewer?.currentStudy()
        var blocks: [UInt] = []
        var stop = false

        var wait: ThreadModalForWindowController?
        Thread.current.enterOperation()
        if browser.database?.hasPotentiallySlowDataAccess ?? false {
            Thread.current.name = NSLocalizedString("Loading series data...", comment: "")
            Thread.current.status = NSLocalizedString("Evaluating amount of memory needed...", comment: "")
            wait = ThreadModalForWindowController(thread: Thread.current, window: nil)
        }

        let exception = HorosObjCException.caught {
            //  (1) keyImages
            if keyImages {
                var keyImagesToOpenArray: [[Any]] = []
                if let exception = HorosObjCException.caught({
                    for loadList in toOpenArray {
                        let keyImagesArray = loadList.filter { (($0 as? DicomImage)?.value(forKey: "isKeyImage") as? NSNumber)?.boolValue == true }
                        if !keyImagesArray.isEmpty { keyImagesToOpenArray.append(keyImagesArray) }
                    }
                }) {
                    BrowserObjC.log(exception, "-[BrowserController openViewerFromImages:movie:viewer:keyImagesOnly:tryToFlipData:]")
                }
                if !keyImagesToOpenArray.isEmpty {
                    toOpenArray = keyImagesToOpenArray
                } else if HorosAlertPanel.runInformational(title: NSLocalizedString("Key Images", comment: ""),
                                                           message: NSLocalizedString("No key images in these images.", comment: ""),
                                                           defaultButton: NSLocalizedString("All Images", comment: ""),
                                                           alternateButton: NSLocalizedString("Cancel", comment: ""),
                                                           otherButton: nil) == HorosAlertPanel.alternateResponse {
                    stop = true
                    return
                }
            }

            // A viewer whose volume another window uses keeps its series: asked
            // before anything is read, reversed or added to it.
            if let viewer {
                let asked = toOpenArray.lazy.compactMap { $0.first as? DicomImage }.first?.series
                if !viewer.horosSeriesLoad.accepts(asked) {
                    viewer.horosSeriesLoad.tellSeriesStays()
                    stop = true
                    return
                }
                // The viewers of another patient close with the change of series.
                let patient = SeriesLoadRules.Patient(asked?.study)
                let others = !preferences[ViewerPreferences.onlyDisplayImagesOfSamePatient] ? [] : viewer.sessionGraph.registry.displayedViewers.filter {
                    $0 !== viewer && SeriesLoadRules.Patient(($0.fileList()?.firstObject as? DicomImage)?.series?.study).isAnother(than: patient)
                }
                if !ViewerUnstoredROIs.allowsLeaving([viewer] + others) {
                    stop = true
                    return
                }
            }

            listStays = TemporaryPreferenceHolds.standard.hold(ViewerPreferences.autoHidesMatrix, at: false)

            // What is opened, before the user or the memory leaves images out.
            let offered = toOpenArray
            // nil once the user chose what to open, knowing whether it fits.
            let limit = ViewerSeriesLoader.memoryBudget(replacing: viewer)
            var budget: ViewerMemoryBudget? = ViewerSeriesLoader.shows(toOpenArray, in: viewer) ? nil : limit
            if !BrowserController.horos_dontShowOpenSubSeries {
                // Where the sheet cannot show, a selection that does not fit
                // is asked about below.
                if (request ?? ViewerOpeningRequest(of: browser)).choosesImages
                    || (canShowSubSeriesSheet
                        && !ViewerSeriesLoader.enoughMemory(for: toOpenArray, within: budget, requiredMegabytes: nil)) {
                    browser.viewerOpener.subSeriesBudget = limit
                    defer { browser.viewerOpener.subSeriesBudget = nil }
                    guard let subSeries = browser.openSubSeries(toOpenArray as [Any]) as? [[Any]] else {
                        stop = true
                        return
                    }
                    toOpenArray = subSeries
                    budget = nil
                }
            }

            for list in toOpenArray where !list.isEmpty && !(list.last is DicomImage) {
                _ = HorosAlertPanel.runInformational(title: NSLocalizedString("Loading", comment: ""),
                                                     message: NSLocalizedString("Failed to load the series.", comment: ""),
                                                     defaultButton: NSLocalizedString("All Images", comment: ""),
                                                     alternateButton: NSLocalizedString("OK", comment: ""), otherButton: nil)
                stop = true
                return
            }

            //  (2) Compute Required Memory
            let lists = toOpenArray
            @MainActor func plan(within budget: ViewerMemoryBudget?) -> Result<ViewerMemoryPlan, ViewerMemoryFailure> {
                var retrying = false
                // The blocks of a pass are held together, as the volumes will be.
                var probes: [UnsafeMutableRawPointer] = []
                var planned: Result<ViewerMemoryPlan, ViewerMemoryFailure> = .failure(.notEnoughMemory)
                let planException = HorosObjCException.caught { planned = ViewerMemory.plan(
                    imageCounts: lists.map(\.count), within: budget, image: { memoryImage(lists[$0][$1]) },
                    visit: { list in
                        let first = lists[list].first as AnyObject?
                        first?.setValue(Date(), forKeyPath: "series.dateOpened")
                        first?.setValue(Date(), forKeyPath: "series.study.dateOpened")
                    },
                    allocate: { block in
                        defer { retrying = false }
                        guard let probe = malloc(Int(block) * MemoryLayout<Float>.size + 4096) else {
                            if retrying { NSLog("Failed to allocate memory for: %lu Mb", (block * UInt(MemoryLayout<Float>.size)) / (1024 * 1024)) }
                            return false
                        }
                        probes.append(probe)
                        return true
                    },
                    purge: {
                        // Try to find the memory...
                        self.freeMemoryForOpening()
                        retrying = true
                    },
                    passEnded: {
                        probes.forEach { free($0) }
                        probes.removeAll()
                    }) }
                probes.forEach { free($0) }
                if let planException { planException.raise() }
                return planned
            }
            var planned = plan(within: budget)

            // What does not fit is thinned only if the user agrees. Past the
            // budget it can also open whole, as macOS compresses and swaps:
            // then only an allocation that fails thins it.
            var result = HorosAlertPanel.defaultResponse
            asking: while true {
                switch planned {
                case .success(let thinned) where thinned.subSampling != 1:
                    NSLog("Test memory failed -> sub-sampling")
                    for window in NSApp.windows where window.isMiniaturized {
                        window.deminiaturize(self)
                    }
                    result = HorosAlertPanel.runInformational(title: NSLocalizedString("Memory", comment: ""),
                                                              message: String(format: NSLocalizedString("There is not enough memory to load all selected images. Load a subset containing 1 in every %ld images?", comment: ""), thinned.subSampling),
                                                              defaultButton: NSLocalizedString("OK", comment: ""),
                                                              alternateButton: NSLocalizedString("Cancel", comment: ""),
                                                              otherButton: budget == nil ? nil : NSLocalizedString("Open Anyway", comment: ""))
                    guard budget != nil, result == HorosAlertPanel.otherResponse else { break asking }
                case .failure(.notEnoughMemory) where budget != nil:
                    guard HorosAlertPanel.runInformational(title: NSLocalizedString("Memory", comment: ""),
                                                           message: NSLocalizedString("Not enough memory to open the selected images.", comment: ""),
                                                           defaultButton: NSLocalizedString("Cancel", comment: ""),
                                                           alternateButton: NSLocalizedString("Open Anyway", comment: ""),
                                                           otherButton: nil) == HorosAlertPanel.alternateResponse else {
                        stop = true
                        return
                    }
                default:
                    break asking
                }
                result = HorosAlertPanel.defaultResponse
                budget = nil
                planned = plan(within: nil)
            }

            let memory: ViewerMemoryPlan
            switch planned {
            case .success(let planned):
                memory = planned
            case .failure(.unsafeDimensions):
                _ = HorosAlertPanel.runInformational(title: NSLocalizedString("Opening Error", comment: ""),
                                                     message: NSLocalizedString("The selected image dimensions cannot be loaded safely.", comment: ""),
                                                     defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                stop = true
                return
            case .failure(.notEnoughMemory):
                _ = HorosAlertPanel.runInformational(title: NSLocalizedString("Memory", comment: ""),
                                                     message: NSLocalizedString("Not enough memory to open the selected images.", comment: ""),
                                                     defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                stop = true
                return
            }
            toOpenArray = zip(memory.listIndices, memory.imageIndices).map { list, images in images.map { lists[list][$0] } }
            blocks = memory.blocks

            //  (3) Load Images (memory allocation)
            var notEnoughMemory = false
            if result == HorosAlertPanel.defaultResponse {
                if movieViewer {
                    NSLog("4D Viewer TOTAL: %lu Mb", (memory.total * UInt(MemoryLayout<Float>.size)) / (1024 * 1024))
                    var tests: [UnsafeMutableRawPointer?] = []
                    for block in blocks {
                        let test = malloc(Int(block) * MemoryLayout<Float>.size)
                        NSLog("4D Viewer: I will try to allocate: %lu Mb", (block * UInt(MemoryLayout<Float>.size)) / (1024 * 1024))
                        if test == nil { notEnoughMemory = true }
                        tests.append(test)
                    }
                    tests.forEach { free($0) }
                    if notEnoughMemory {
                        _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Memory", comment: ""),
                                                        message: NSLocalizedString("Not enough memory to open the selected images.", comment: ""),
                                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                    }
                }
            } else {
                notEnoughMemory = true
            }

            //  (4) Load Images loop
            if !notEnoughMemory {
                // Pre-flip data?
                var resortedToOpenArray: [[Any]] = []
                var isFlippedData: [Bool] = []
                for list in toOpenArray {
                    var list = list
                    var flipped = false
                    if tryToFlipData && list.count > 2 {
                        if let exception = HorosObjCException.caught({
                            // The direction of the whole stack, from slice 1 to
                            // the last: the step from slice 1 to 2 rises in a
                            // stack whose first slices share an acquisition
                            // time and were sorted by location. Slice 0 is left
                            // out, as it always was: it can be a scout.
                            let p1 = self.singleImagePix(list[1])
                            let p2 = self.singleImagePix(list[list.count - 1])
                            if let p1, let p2, ViewerController.computeInterval(for: p1, and: p2) < 0 {
                                // Inverse the array
                                list.reverse()
                                preFlippedData = true
                                flipped = true
                            }
                        }) {
                            BrowserObjC.log(exception, stack: true, "-[BrowserController openViewerFromImages:movie:viewer:keyImagesOnly:tryToFlipData:]")
                        }
                    }
                    resortedToOpenArray.append(list)
                    isFlippedData.append(flipped)
                }
                if preFlippedData { toOpenArray = resortedToOpenArray }

                for (x, loadList) in toOpenArray.enumerated() {
                    // The sizes each image is told, read once: the volume holds
                    // at least what they take, whatever the plan counted before
                    // a size was corrected in the database.
                    let sizes = loadList.map { memoryImage($0) }
                    guard let lent = ViewerMemory.lentPixels(of: sizes) else { continue }
                    let block = max(x < blocks.count ? Int(blocks[x]) : 0, lent)
                    // Pages of its own, handed back to the system the moment the
                    // volume is released. A block of this size freed to the
                    // allocator stays charged to the application for a good while,
                    // and a series reloaded as it arrives frees one with every
                    // reload: some hundred slices kept gigabytes of freed memory.
                    let length = block * MemoryLayout<Float>.size
                    var address: vm_address_t = 0
                    guard vm_allocate(mach_task_self_, &address, vm_size_t(max(length, 1)), VM_FLAGS_ANYWHERE) == KERN_SUCCESS,
                          let pages = UnsafeMutableRawPointer(bitPattern: address) else { continue }
                    let volume = pages.assumingMemoryBound(to: Float.self)
                    let volumeData = NSData(bytesNoCopy: pages, length: length, deallocator: releaseVolumePages)
                    guard self.load(loadList, sizes: sizes, into: volume, volumeData: volumeData, movie: movieViewer,
                                    viewer: viewer, flipped: isFlippedData[x], isPart: Self.isPart(loadList, of: offered),
                                    created: &createdViewer, movieController: &movieController) else {
                        // The viewer kept its series: the other lists are not for it either.
                        stop = true
                        return
                    }
                }
            }

            //  (5) movieController activation
            if let movieController {
                NSLog("openViewerFromImages-movieController activation")
                movieController.showWindowTransition()
                movieController.startLoadImageThread()
            }
        }
        if let exception {
            BrowserObjC.log(exception, stack: true, "-[BrowserController openViewerFromImages:movie:viewer:keyImagesOnly:tryToFlipData:]")
            _ = HorosAlertPanel.run(title: NSLocalizedString("Opening Error", comment: ""),
                                    message: String(format: NSLocalizedString("Opening Error : %@\r\r%@", comment: ""), exception, exception.printStackTrace() ?? ""),
                                    defaultButton: nil, alternateButton: nil, otherButton: nil)
        }
        TemporaryPreferenceHolds.standard.release(listStays)
        wait?.invalidate()
        Thread.current.exitOperation()
        if stop { return nil }

        if let movieController { createdViewer = movieController }

        browser.database?.save() // To save 'dateOpened' field, and allow independentContext to see it
        // The list shows the studies opened as opened from now on.
        StudyOpeningCommands.redrawRows(of: toOpenArray.compactMap { ($0.first as? DicomImage)?.series?.study },
                                        in: browser.horos_databaseOutline)

        if preferences[ViewerPreferences.autoTiling], let viewer, preferences[ViewerPreferences.tileWindowsOrderByStudyDate],
           !BrowserObjC.literallyEqual(previousStudy?.studyInstanceUID, viewer.currentStudy()?.studyInstanceUID) {
            // Keep current row/column
            let tiling = ViewerTiling.rowsAndColumns(preferences[ViewerPreferences.lastWindowsTilingRowsColumns])
            let d = tiling.map { ["rows": NSNumber(value: $0.rows), "columns": NSNumber(value: $0.columns)] as NSDictionary }
            PreferencesSource.process.processGraph.windowArranger.tileWindows(sender: d)
        }

        return createdViewer
    }

    /// Whether `list` is one of the `offered` ones with images left out, by the
    /// sub-series sheet or for the memory: no image is in two of them.
    private static func isPart(_ list: [Any], of offered: [[Any]]) -> Bool {
        guard let first = list.first as AnyObject? else { return false }
        return offered.contains { $0.count > list.count && $0.contains { $0 as AnyObject === first } }
    }

    /// The first image of a file, for the pre-flip test.
    private func singleImagePix(_ image: Any) -> DCMPix? {
        let o = image as AnyObject
        return DCMPix(path: o.value(forKey: "completePath") as? String, 0, 1, nil, Int(BrowserObjC.intValue(o.value(forKey: "frameID"))),
                      Int(BrowserObjC.intValue(o.value(forKeyPath: "series.id"))), isBonjour: RemoteDicomDatabase.database(of: o as? NSManagedObject) != nil,
                      imageObj: o as? NSManagedObject)
    }

    /// Makes room before trying an allocation again: the string textures and
    /// the 8-bit images of the preview.
    private func freeMemoryForOpening() {
        DCMView.purgeStringTextureCache()
        _ = HorosObjCException.caught {
            HorosObjCException.synchronized(self.browser.horos_previewPixThumbnails) {
                for case let pix as DCMPix in self.browser.horos_previewPix ?? [] {
                    pix.kill8bitsImage()
                    pix.revert(false)
                }
            }
        }
    }

    /// Tells `pix` the size its place in the volume was reserved with, which
    /// is the most it reads into it, and answers the pixels of that place.
    private static func lend(_ size: MemoryImage, to pix: DCMPix) -> Int {
        let width = max(size.width, 0), height = max(size.height, 0)
        pix.horos_savedWidthInDB = Int32(clamping: width)
        pix.horos_savedHeightInDB = Int32(clamping: height)
        return Int(width * height)
    }

    /// Reads the images of one list into `volume` and shows them: in the
    /// viewer given or a new 2D viewer, or as a time of the 4D viewer. A viewer
    /// of a list that `isPart` of the images asked for keeps it when others
    /// arrive. False when the viewer given kept the series it shows, which
    /// nothing changed.
    private func load(_ loadList: [Any], sizes: [MemoryImage], into volume: UnsafeMutablePointer<Float>, volumeData: NSData, movie movieViewer: Bool,
                      viewer: ViewerController?, flipped: Bool, isPart: Bool, created createdViewer: inout ViewerController?,
                      movieController: inout ViewerController?) -> Bool {
        var mem = 0, taken = true
        let formerPix = viewer?.horos_pixList(at: 0)

        if let first = loadList.first as AnyObject? {
            WindowLayoutManager.shared()?.setCurrentHangingProtocolForModality(first.value(forKeyPath: "series.study.modality") as? String,
                                                                               description: first.value(forKeyPath: "series.study.studyName") as? String)
        }

        // Why viewerPix[0] (fixed value) within the loop? Because it's not a 4D volume!
        let viewerPix = NSMutableArray()
        let correspondingObjects = NSMutableArray()
        var missingFileReason: String?

        // Each image's own database says whether its file is a shared
        // database's: the list need not be rows of the database the browser
        // shows (a plugin's, the series menu of a viewer of another database).
        func isShared(_ image: AnyObject) -> Bool { RemoteDicomDatabase.database(of: image as? NSManagedObject) != nil }

        // Use the same snapshot as the volume allocation. Each decoded
        // image keeps its source row, even when another list expands a file.
        let fileFrames = sizes.first?.wholeFileFrames(inListOf: sizes.count)
        let count = fileFrames.map { Int(max($0, 1)) } ?? loadList.count
        for i in 0..<count {
            let row = fileFrames == nil ? i : 0
            let curFile = loadList[row] as AnyObject
            let frame = fileFrames == nil ? (sizes[row].frameID ?? 0) : i
            if let dcmPix = DCMPix(path: curFile.value(forKey: "completePath") as? String, i, count, volume + mem, frame,
                                   Int(BrowserObjC.intValue(curFile.value(forKeyPath: "series.id"))), isBonjour: isShared(curFile),
                                   imageObj: curFile as? NSManagedObject) {
                mem += Self.lend(sizes[row], to: dcmPix)
                viewerPix.add(dcmPix)
                correspondingObjects.add(curFile)
            } else {
                // A linked image may be on a disconnected volume.
                let reason = MissingFileReason.reason(forPath: curFile.value(forKey: "completePath") as? String,
                                                      inDatabaseFolder: (curFile.value(forKey: "inDatabaseFolder") as? NSNumber)?.boolValue ?? false)
                NSLog("---- %@", reason)
                if missingFileReason == nil { missingFileReason = reason }
            }
        }

        if viewerPix.count != count {
            for (i, pix) in viewerPix.enumerated() {
                (pix as? DCMPix)?.id = i
                (pix as? DCMPix)?.tot = viewerPix.count
            }
            if viewerPix.count == 0 {
                _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Files not available (readable)", comment: ""),
                                                message: String(format: NSLocalizedString("No files available (readable) in this series.\r\r%@", comment: ""), missingFileReason ?? ""),
                                                defaultButton: NSLocalizedString("Continue", comment: ""), alternateButton: nil, otherButton: nil)
            } else {
                _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Not all files available (readable)", comment: ""),
                                                message: String(format: NSLocalizedString("Not all files are available (readable) in this series.\r%@ are missing.\r\r%@", comment: ""),
                                                                BrowserObjC.singularPlural(count - viewerPix.count, NSLocalizedString("file", comment: ""), NSLocalizedString("files", comment: "")),
                                                                missingFileReason ?? ""),
                                                defaultButton: NSLocalizedString("Continue", comment: ""), alternateButton: nil, otherButton: nil)
            }
        }

        // Opening the images of viewerPix in the adequate viewer.
        DCMView.setDontListenToSyncMessage(true)
        // The images open without their settings going to the other viewers:
        // "COPYSETTINGS" is off for this process meanwhile (TemporaryPreferenceWork).
        // Switched on while opening (by a fusion, which chooses it), it stays on:
        // a choice ends what the work held of the key.
        TemporaryPreferenceWork.during(ViewerPreferences.copySettings, at: false) {
            if viewerPix.count > 0 {
                if !movieViewer {
                    if let viewer {
                        ViewerImageViews.givingFiles(to: viewer) {
                            viewer.horosSeriesLoad.givingList(reversed: flipped) {
                                changeViewerImageData(viewer, viewerPix, correspondingObjects, volumeData, false)
                            }
                        }
                        taken = viewer.horos_pixList(at: 0) !== formerPix
                        guard taken else { return }
                        viewer.startLoadImageThread()
                        if flipped { viewer.flipDataSeries(browser) }
                    } else {
                        createdViewer = allocateViewer(viewerPix, correspondingObjects, volumeData)
                        createdViewer?.showWindowTransition()
                        createdViewer?.startLoadImageThread()
                        if flipped { createdViewer?.flipDataSeries(browser) }
                        createdViewer?.horosSeriesLoad.goLevelWithLockedViewer()
                    }
                } else if let movieController {
                    addViewerMovieSeries(movieController, viewerPix, correspondingObjects, volumeData)
                } else if let viewer {
                    ViewerImageViews.givingFiles(to: viewer) {
                        changeViewerImageData(viewer, viewerPix, correspondingObjects, volumeData, false)
                    }
                    taken = viewer.horos_pixList(at: 0) !== formerPix
                    guard taken else { return }
                    movieController = viewer
                } else {
                    movieController = allocateViewer(viewerPix, correspondingObjects, volumeData)
                    movieController?.horosSeriesLoad.goLevelWithLockedViewer()
                }
                if isPart, let shown = movieViewer ? movieController : createdViewer {
                    ProgressiveRetrieveState.of(shown).keepsPartShown(in: shown)
                }
            }
        }
        DCMView.setDontListenToSyncMessage(false)
        return taken
    }
}

/// Hands the pages of a viewer's volume back to the system. The data calls it
/// on whichever thread drops its last reference.
private func releaseVolumePages(_ pages: UnsafeMutableRawPointer, _ length: Int) {
    vm_deallocate(mach_task_self_, vm_address_t(bitPattern: pages), vm_size_t(max(length, 1)))
}
