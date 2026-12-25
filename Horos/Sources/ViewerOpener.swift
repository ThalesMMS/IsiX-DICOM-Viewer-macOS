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
import IsiXDatabase
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXImaging
import IsiXPreferences

// Opening viewers from the database window: the selection's series and
// images, a study by its hanging protocol or by the workspace saved with it,
// the comparative studies a protocol asks for, the series an external
// application opens (MPEG-2, PDF and SR reports, RTSTRUCT), the 3D/4D and
// sub-series sheets, the presentation states and the placeholders of the
// series a node left out. BrowserController keeps the selectors the nib, the
// menus, the delegates and the plugins send, and hands their work here.
// Loading the images is ViewerSeriesLoader's; the windows are arranged by the
// process's ViewerWindowArranger; the rules that need neither AppKit nor the
// database are in IsiXImaging (ViewerOpeningRules.swift) and IsiXDatabase.

/// `[value boolValue]` of a number or a string read from a hanging protocol
/// or a saved workspace; NO for nil and the rest.
nonisolated private func plistBool(_ value: Any?) -> Bool {
    if let number = value as? NSNumber { return number.boolValue }
    if let string = value as? NSString { return string.boolValue }
    return false
}

/// `[value intValue]`, 0 for nil and the rest.
nonisolated private func plistInt(_ value: Any?) -> Int32 {
    if let number = value as? NSNumber { return number.int32Value }
    if let string = value as? NSString { return string.intValue }
    return 0
}

/// `[value integerValue]`, 0 for nil and the rest.
nonisolated private func plistInteger(_ value: Any?) -> Int {
    if let number = value as? NSNumber { return number.intValue }
    if let string = value as? NSString { return string.integerValue }
    return 0
}

/// `[value floatValue]`, 0 for nil and the rest.
nonisolated private func plistFloat(_ value: Any?) -> Float {
    if let number = value as? NSNumber { return number.floatValue }
    if let string = value as? NSString { return string.floatValue }
    return 0
}

/// `[a isEqualToString: b]` of two values read as strings: never for nil
/// or for anything but a string.
nonisolated private func sameString(_ a: Any?, _ b: Any?) -> Bool {
    BrowserObjC.literallyEqual(a as? String, b as? String)
}

/// A `%@` argument: the object, or "(null)" as Objective-C printed nil.
nonisolated private func formatArgument(_ object: Any?) -> CVarArg {
    if let object = object as? NSObject { return object }
    if let object { return String(describing: object) as NSString }
    return "(null)" as NSString
}

/// `[object autorelease]`: the wait windows closed stay alive until the
/// current pool drains, as they did.
nonisolated private func autoreleaseLater(_ object: AnyObject?) {
    if let object {
        _ = Unmanaged.passUnretained(object).retain().autorelease()
    }
}

/// `[array objectAtIndex: index]`: NSRangeException past the end, as the
/// former code raised (and caught).
nonisolated private func element(_ array: [Any], _ index: Int) -> Any {
    (array as AnyObject).object(at: index) as Any
}

/// What the 3D/4D sheet chose.
enum SubSeriesChoice {
    /// Nothing is opened.
    case cancel
    /// The whole series, as selected.
    case entire
    /// These lists, in 2D viewers or the 4D player.
    case open([[Any]], movie: Bool)
    /// The sheet opened the viewers itself.
    case opened
}

/// Which studies a hanging protocol opens beside the current one.
private struct ComparativeOpeningRules: Sendable {
    let limit: UInt
    let sameModality: Bool
    let sameDescription: Bool
    let defaultProtocol: Bool
    let description: String

    init(_ options: [AnyHashable: Any]) {
        limit = UInt(bitPattern: Int(plistInt(options["NumberOfComparativeToDisplay"])))
        sameModality = plistBool(options["PreviousStudySameModality"])
        sameDescription = plistBool(options["PreviousStudySameDescription"])
        defaultProtocol = plistBool(options["isDefaultProtocolForModality"])
        description = options["Study Description"] as? String ?? ""
    }

    func includes(modality: String?, name: String?, beside current: DicomStudy) -> Bool {
        if sameModality && !StudyModalities.same(modality, current.modality) { return false }
        if !sameDescription { return true }
        if defaultProtocol { return sameString(name, current.studyName) }
        return (name as NSString?)?.range(of: description, options: [.caseInsensitive, .literal]).location != NSNotFound
    }

    /// The studies of the patient's history, local or of a node, to open beside
    /// `current`, in the order of `HangingComparatives`: the exam just before
    /// it first.
    func choose(from history: [Any], beside current: DicomStudy) -> [Any] {
        let candidates = history.filter { candidate in
            if let local = candidate as? DicomStudy {
                return !sameString(local.studyInstanceUID, current.studyInstanceUID)
                    && includes(modality: local.modality, name: local.studyName, beside: current)
            }
            guard let node = candidate as? DCMTKStudyQueryNode else { return false }
            return !sameString(node.studyInstanceUID(), current.studyInstanceUID)
                && includes(modality: node.modality(), name: node.studyName(), beside: current)
        }
        let dates = candidates.map { candidate -> Date? in
            if let local = candidate as? DicomStudy { return local.date }
            return (candidate as? DCMTKStudyQueryNode)?.date() as Date?
        }
        return HangingComparatives.choose(from: dates, beside: current.date, limit: limit).map { candidates[$0] }
    }
}

/// The opening of viewers from one database window, on the main actor with
/// the window's views and sheets. The browser makes it once and keeps it.
@MainActor final class ViewerOpener {

    let browser: BrowserController
    let processGraph: ProcessGraph
    let preferences: any PreferenceStore

    /// The lists the sub-series sheet keeps open: the sub-series of the
    /// series being opened.
    private var subSeriesLists: [Any]?
    /// What the images kept in the sheet may take, set while it shows.
    var subSeriesBudget: ViewerMemoryBudget?
    /// How many of the series being opened a viewer took from its own lists
    /// and steps (the thumbnails, the series menu, the next and previous
    /// series, the key images): its window keeps the study it was opened with.
    var viewerNavigations = 0
    /// The command of the database window under way, and the one of the last
    /// study asked for, which may open after its command has returned.
    var command: OpeningCommand?, studyCommand: OpeningCommand?
    private var comparativeOpening: ComparativeOpening?
    private var metadataOpening: (id: UUID, task: Task<Void, Never>)?
    /// Whether a study waits to open, for its comparatives or its headers.
    var isWaitingToOpen: Bool { comparativeOpening != nil || metadataOpening != nil }
    /// The studies opened together, and their command, until the last opens.
    var studyQueue: (studies: StudyOpeningQueue<Any>, command: OpeningCommand?)?
    /// The study whose saved workspace waits for studies asked of a node.
    private var workspaceOpening: (wait: StudyOpeningWait, study: NSManagedObjectID)?

    /// What the status line of the database window says, in front of the
    /// rest, while the opening of a study waits for studies of a node: which
    /// study is opening, what it waits for and how to open it without them.
    /// nil when no opening waits.
    private(set) var openingNotice: String? {
        didSet {
            if openingNotice != oldValue { browser.studyList.showDescription() }
        }
    }

    /// The notice of the opening that waits, with the row that was selected
    /// when it was asked for. The study opens only if that row still is, so
    /// the notice shows only while it is; it goes with the wait.
    private var waitingNotice: (text: String, row: NSManagedObjectID?)? {
        didSet { showWaitingNotice() }
    }
    private var waitingNoticeObserver: NSObjectProtocol?

    private func showWaitingNotice() {
        guard let waitingNotice else {
            if let waitingNoticeObserver { NotificationCenter.default.removeObserver(waitingNoticeObserver) }
            waitingNoticeObserver = nil
            openingNotice = nil
            return
        }
        if waitingNoticeObserver == nil, let outline = browser.horos_databaseOutline {
            // The list tells its selection on the main thread, as it changes.
            waitingNoticeObserver = NotificationCenter.default.addObserver(forName: NSOutlineView.selectionDidChangeNotification,
                                                                           object: outline, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.showWaitingNotice() }
            }
        }
        openingNotice = waitingNotice.row == selectedOpeningRowID ? waitingNotice.text : nil
    }

    /// What the thumbnails show after the series of the selected study.
    private(set) lazy var excludedSeriesCells = ExcludedSeriesCells(browser: browser)

    init(browser: BrowserController, processGraph: ProcessGraph, preferences: any PreferenceStore) {
        self.browser = browser
        self.processGraph = processGraph
        self.preferences = preferences
    }

    /// The database the browser shows now.
    var database: DicomDatabase? {
        browser.database
    }

    var arranger: ViewerWindowArranger {
        processGraph.windowArranger
    }

    // MARK: - Wait window

    /// "Opening...", shown while several viewers open.
    func showWaitWindow() {
        if browser.horos_waitOpeningWindow == nil { browser.horos_waitOpeningWindow = WaitRendering(NSLocalizedString("Opening...", comment: "")) }
        browser.horos_waitOpeningWindow?.showWindow(browser)
    }

    func closeWaitWindow() {
        browser.horos_waitOpeningWindow?.close()
        autoreleaseLater(browser.horos_waitOpeningWindow)
        browser.horos_waitOpeningWindow = nil
    }

    // MARK: - Windows

    /// Brings the 2D viewers to the front, unless the application holds that
    /// off while it places them.
    private func showViewers(makeKey: Bool) {
        guard let appController = processGraph.appController, !appController.checkAllWindowsAreVisibleIsOff else { return }
        arranger.bringViewersToFront(makeKey: makeKey)
    }

    /// Tiles the windows when "AUTOTILING" is on, through the responder chain
    /// as the toolbar does; otherwise brings them into view. The loading
    /// leaves the window of a new viewer out of the screen: whoever opens
    /// one outside the commands of this class ends with this.
    func tileOrShowViewers() {
        if preferences[ViewerPreferences.autoTiling] {
            NSApp.sendAction(NSSelectorFromString("tileWindows:"), to: nil, from: browser)
        } else {
            showViewers(makeKey: true)
        }
    }

    // MARK: - Loading

    /// Each list of images in a viewer of its own, or in `viewer`; the lists
    /// together in the 4D player for a movie. Images put in `viewer` are an
    /// opening the user asked for, which the frame of its window goes by,
    /// unless the viewer took them from its own lists (`viewerNavigations`).
    /// An opening that waited gives the `request` it took before: here and
    /// below, nil is one that goes on at once, whose sheets go by what is asked
    /// when they are due.
    @discardableResult
    func openViewer(_ lists: [[Any]], movie: Bool, viewer: ViewerController?, keyImagesOnly: Bool, tryToFlipData: Bool = false,
                    request: ViewerOpeningRequest? = nil) -> ViewerController? {
        let opened = ViewerSeriesLoader(browser: browser).open(lists, movie: movie, viewer: viewer, keyImagesOnly: keyImagesOnly,
                                                               tryToFlipData: tryToFlipData, request: request)
        if viewerNavigations == 0, let viewer { ViewerWindowBorder.reopened(viewer) }
        return opened
    }

    // MARK: - Selection

    /// The lists of images to open, as the selection gives them: the 4D
    /// player checks them (cutting one series into its times); a single
    /// series opened with Option or as "Reparsed Series" may be cut into
    /// sub-series, chosen in a sheet; any other single series held in
    /// several multi-frame files, a volume each, goes to the 4D player
    /// unasked, a file a time.
    /// open(lists:movie:viewer:) for -processOpenViewerDICOMFromArray:movie:viewer:,
    /// which later headers of the plugin SDK declare with an answer: whether a
    /// 2D viewer is on screen once it is done.
    func opened(lists: [[Any]], movie: Bool, viewer: ViewerController?) -> Bool {
        open(lists: lists, movie: movie, viewer: viewer)
        return ViewerController.numberOf2DViewer() > 0
    }

    func open(lists toOpenArrayIn: [[Any]], movie movieViewerIn: Bool, viewer: ViewerController?, request: ViewerOpeningRequest? = nil) {
        var toOpenArray: [[Any]]? = toOpenArrayIn, request = request
        var movieViewer = movieViewerIn
        var movieError = false, tryToFlipData = false

        if (toOpenArray?.count ?? 0) > 2 {
            showWaitWindow()
        }

        let reparsed = (request ?? ViewerOpeningRequest(of: browser)).cutsSeries
        if toOpenArray?.count == 1, movieViewer || !reparsed, let times = fileTimePoints(of: toOpenArray?[0] ?? []) {
            toOpenArray = times
            movieViewer = true
        }

        if movieViewer {
            // First check if all series contain the same number of images.
            if toOpenArray?.count == 1, let singleSeries = toOpenArray?[0] {
                // Just one thumbnail is selected: its times.
                let groups = SeriesSplitting.movieGroups(sliceLocations: singleSeries.map { ($0 as? DicomImage)?.sliceLocation?.floatValue ?? 0 })
                toOpenArray = groups.map { $0.map { singleSeries[$0] } }
            }
            switch MoviePlayerSelection.check(imageCounts: toOpenArray?.map(\.count) ?? [], maximum: Int(MAX4D)) {
            case .singleSeries:
                _ = HorosAlertPanel.runCritical(title: NSLocalizedString("4D Player", comment: "4D Player"),
                                                message: NSLocalizedString("To see an animated series, you have to select multiple series of the same area at different times: e.g. a cardiac CT", comment: ""),
                                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                movieError = true
            case .tooManySeries:
                _ = HorosAlertPanel.runCritical(title: NSLocalizedString("4D Player", comment: "4D Player"),
                                                message: String(format: NSLocalizedString("4D Player is limited to a maximum number of %d series.", comment: ""), Int32(MAX4D)),
                                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                movieError = true
            case .differentImageCounts:
                _ = HorosAlertPanel.runCritical(title: NSLocalizedString("4D Player", comment: "4D Player"),
                                                message: NSLocalizedString("In the current version, all series must contain the same number of images.", comment: "In the current version, all series must contain the same number of images."),
                                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                movieError = true
            case .accepted:
                break
            }
        } else {
            tryToFlipData = true

            if toOpenArray?.count == 1, let selected = toOpenArray?[0], reparsed {
                // Just one thumbnail is selected.
                let singleSeries = StudyListItem.sorted(selected, by: [NSSortDescriptor(key: "instanceNumber", ascending: true),
                                                                       NSSortDescriptor(key: "frameID", ascending: true)])
                let groups = SeriesSplitting.reparseGroups(
                    sliceLocations: singleSeries.map { ($0 as? DicomImage)?.sliceLocation?.floatValue ?? 0 },
                    comments: singleSeries.map { (($0 as? DicomImage)?.comment as NSString?)?.floatValue ?? 0 })
                let splittedSeries = groups.map { $0.map { singleSeries[$0] } }

                if splittedSeries.count > 1 {
                    closeWaitWindow()
                    request = request?.withoutOption
                    switch chooseSubSeries(splittedSeries, movie: movieViewer, viewer: viewer) {
                    case .cancel:
                        movieError = true
                    case .entire:
                        break
                    case .open(let lists, let movie):
                        toOpenArray = lists
                        movieViewer = movie
                    case .opened:
                        toOpenArray = nil
                    }
                }
            }
        }

        if !movieError, let toOpenArray {
            openViewer(toOpenArray, movie: movieViewer, viewer: viewer, keyImagesOnly: false, tryToFlipData: tryToFlipData, request: request)
        }
    }

    /// Opens the selected lines of the database: the images selected among
    /// the thumbnails of a series, or a list per series (a study opens its
    /// first image series); then tiles the windows, or brings them into view.
    /// `chosen` says that a hanging protocol chose the lines, whatever
    /// thumbnail is selected.
    func open(_ selectedLines: [Any]?, movie movieViewer: Bool, viewer: ViewerController?, tileWindows: Bool = true,
              protocol hangingProtocol: [AnyHashable: Any]? = nil, chosen: Bool = false, request: ViewerOpeningRequest? = nil) {
        guard let selectedLines, !selectedLines.isEmpty else { return }

        N2ManagedObjectContextPerformAndWait(database?.managedObjectContext) {
            if let e = HorosObjCException.caught({
                let selectedLine = selectedLines[0]
                let matrix = self.browser.horos_oMatrix
                var cells: [NSCell] = matrix?.selectedCells ?? []
                if cells.isEmpty, let first = matrix?.cells.first {
                    cells = [first]
                }

                let study = isRowType(selectedLine, "Series") ? rowValue(selectedLine, "study") : selectedLine as Any?
                if let studyID = (study as? NSManagedObject)?.objectID {
                    self.processGraph.applicationMenus.addRecentStudy(studyID)
                }

                if !chosen && cells.count > 1 && isRowType(selectedLine, "Series") {
                    // Open selected images only!
                    let curList = self.browser.childrenArray(selectedLine) ?? []
                    let selectedFilesList = ThumbnailCellTag.rows(tags: cells.map(\.tag), of: curList)
                    self.openViewer([selectedFilesList], movie: movieViewer, viewer: viewer, keyImagesOnly: false, request: request)
                } else {
                    // Open series: an array of the images of each series.
                    var toOpenArray: [[Any]] = []
                    // The thumbnails are those of the row selected in the list:
                    // they stand for the line to open only when it is of their
                    // study. A study opened while another row is selected (from
                    // a viewer, a menu or a plugin) opens by its own lines; the
                    // thumbnails opened the selected study in its place.
                    let matrixViewArray = self.browser.horos_matrixViewArray ?? []
                    let thumbnailsStudy = (matrixViewArray.first as? DicomSeries)?.study ?? (matrixViewArray.first as? DicomImage)?.series?.study
                    let ofThumbnails = Self.thumbnailsStand(forLineOf: (study as? NSManagedObject)?.objectID, thumbnailsOf: thumbnailsStudy?.objectID)
                    if Self.linesOpen(selectedLines.count, thumbnails: cells.count, standing: ofThumbnails, chosen: chosen) {
                        for line in selectedLines {
                            var curFile = line
                            var loadList: [Any]?
                            if isRowType(curFile, "Study") {
                                // Find the first series of images! Not a ROI series!
                                if let imageSeries = rowValue(curFile, "imageSeries") as? [Any], let first = imageSeries.first {
                                    curFile = first
                                    loadList = self.browser.childrenArray(curFile)
                                }
                            }
                            if isRowType(curFile, "Series") {
                                loadList = self.browser.childrenArray(curFile)
                            }
                            if let loadList { toOpenArray.append(loadList) }
                        }
                    } else {
                        // A placeholder of a series left out names no row.
                        for curFile in ThumbnailCellTag.rows(tags: cells.map(\.tag), of: matrixViewArray) {
                            var loadList: [Any]?
                            if isRowType(curFile, "Image") {
                                loadList = self.browser.childrenArray(selectedLine, onlyImages: true)
                            }
                            if isRowType(curFile, "Series") {
                                loadList = self.browser.childrenArray(curFile, onlyImages: true)
                            }
                            if let loadList { toOpenArray.append(loadList) }
                        }
                    }
                    self.open(lists: toOpenArray, movie: movieViewer, viewer: viewer, request: request)
                }
                self.closeViewersOfOtherPatients()

                if tileWindows {
                    let viewers = ViewerController.getDisplayed2DViewers() ?? []
                    if self.preferences[ViewerPreferences.autoTiling] {
                        self.arranger.tileWindows(hangingProtocol.flatMap { ViewerWindowArranger.request(from: $0) })
                        if viewers.count > 1 {
                            var keyViewer: ViewerController?
                            for case let v as ViewerController in viewers {
                                v.imageView()?.scaleToFit()
                                v.imageView()?.setOriginX(0, y: 0)
                                if v.window?.isKeyWindow ?? false { keyViewer = v }
                            }
                            keyViewer?.propagateSettings()
                            // The pans were put back after each fit, and no window may be the key one.
                            for case let v as ViewerController in viewers { ViewerFusedPair.frame(with: v, fresh: true, baseLeads: true) }
                        }
                    } else {
                        self.showViewers(makeKey: true)
                    }
                }
            }) {
                BrowserObjC.log(e, stack: true, "-[BrowserController viewerDICOMInt:dcmFile:viewer:tileWindows:protocol:]")
                _ = HorosAlertPanel.run(title: NSLocalizedString("Opening Error", comment: ""),
                                        message: String(format: NSLocalizedString("Opening Error : %@\r\r%@", comment: ""), e, e.printStackTrace() ?? ""),
                                        defaultButton: nil, alternateButton: nil, otherButton: nil)
            }
        }
    }

    /// Whether the thumbnails stand for a line to open: they are those of the
    /// study selected in the list, so they do unless the line is known to be
    /// of another study.
    nonisolated static func thumbnailsStand<Study: Equatable>(forLineOf lineStudy: Study?, thumbnailsOf thumbnailsStudy: Study?) -> Bool {
        guard let lineStudy, let thumbnailsStudy else { return true }
        return lineStudy == thumbnailsStudy
    }

    /// Whether the lines open by themselves, not the thumbnails selected: a
    /// protocol chose them, several are selected with one thumbnail, or the
    /// thumbnails are of another study.
    nonisolated static func linesOpen(_ lines: Int, thumbnails: Int, standing ofThumbnails: Bool, chosen: Bool) -> Bool {
        chosen || (thumbnails == 1 && lines > 1) || !ofThumbnails
    }

    // MARK: - Commands

    /// "Open Images": with Shift the selection merged in one viewer.
    func openImages(sender: Any?) {
        if NSApplication.shared.currentEvent?.modifierFlags.contains(.shift) ?? false {
            openMergedSelection(sender: sender)
        } else if browser.window?.firstResponder === browser.horos_databaseOutline {
            browser.newViewerDICOM(nil)
        } else {
            browser.newViewerDICOM(sender)
        }
    }

    /// Opens the selection: each selected study by its hanging protocol when
    /// the database list asks (no sender) with a study line and one
    /// thumbnail; otherwise the selected series, unless an external viewer
    /// opens them. Answers the line selected in the list.
    func openSelection(sender: Any?) -> AnyObject? {
        var item: AnyObject?
        N2ManagedObjectContextPerformAndWait(database?.managedObjectContext) {
            let outline = self.browser.horos_databaseOutline
            item = outline.flatMap { $0.item(atRow: $0.selectedRow) as AnyObject? }
            if let e = HorosObjCException.caught({
                if sender == nil && (self.browser.horos_oMatrix?.selectedCells.count ?? 0) == 1 && isRowType(item, "Study") {
                    let array = self.browser.databaseSelection() ?? []
                    // None opens with its saved layout: not the one that waits for it either.
                    if array.count > 1 { self.abandonWorkspaceOpening() }
                    self.openStudies(array)
                } else {
                    // A selected placeholder of a series left out names no
                    // row: nothing opens, as for a tag past the rows.
                    let matrixViewArray = self.browser.horos_matrixViewArray ?? []
                    let tag = self.browser.horos_oMatrix?.selectedCell()?.tag ?? 0
                    if let row = ThumbnailCellTag.rowIndex(tag: tag, count: matrixViewArray.count),
                       !self.isUsingExternalViewer(matrixViewArray[row] as? NSManagedObject) {
                        // To avoid loading the DCMPix in previewSliderAction
                        self.browser.horos_dontUpdatePreviewPane = true
                        self.asOneCommand { self.open(self.browser.databaseSelection(), movie: false, viewer: nil) }
                        self.browser.horos_dontUpdatePreviewPane = false
                        self.browser.previewSliderAction(nil)
                    }
                }
            }) {
                // An exception left the opening before the preview was let
                // go: held, it would show nothing more until the next launch.
                self.browser.horos_dontUpdatePreviewPane = false
                BrowserObjC.log(e, stack: true, "-[BrowserController newViewerDICOM:]")
            }
        }
        return item
    }

    /// The images of the selection, of the thumbnails or of the list. The
    /// browser's readers of the selection fill an NSMutableArray.
    func selectedImages(sender: Any?) -> [Any] {
        let images = NSMutableArray()
        if browser.isThumbnailMenuItem(sender) || browser.window?.firstResponder === browser.horos_oMatrix {
            _ = browser.files(forDatabaseMatrixSelection: images)
        } else {
            _ = browser.files(forDatabaseOutlineSelection: images)
        }
        return images as? [Any] ?? []
    }

    /// The selected images, all in one viewer.
    func openMergedSelection(sender: Any?) {
        asOneCommand { openViewer([selectedImages(sender: sender)], movie: false, viewer: nil, keyImagesOnly: false) }
        tileOrShowViewers()
    }

    // MARK: - Studies

    /// Opens a row of the study list: a series in a viewer, unless an
    /// external application opens it; a study by the workspace saved with it,
    /// then by its hanging protocol; a study of a node is retrieved first.
    func openStudy(_ item: NSManagedObject?, request: ViewerOpeningRequest? = nil) {
        // Asked again while its workspace waits for a node, the study is
        // opening already: starting over would ask the node for it twice.
        if let pending = workspaceOpening, pending.wait.isPending,
           ((item as AnyObject?) as? DicomStudy)?.objectID == pending.study {
            return
        }
        abandonWorkspaceOpening()
        cancelComparativeOpening()
        let outer = beginStudyCommand(item)
        defer { command = outer }
        // #ifndef  OSIRIX_LIGHT
        if let node = (item as AnyObject?) as? DCMTKStudyQueryNode {
            // Check to see if already in retrieving mode, if not download it
            browser.retrieveComparativeStudy(node, select: true, open: true)
            return
        }
        // #endif

        let cells = browser.horos_oMatrix?.selectedCells ?? []
        if cells.count > 1 {
            for c in browser.horos_oMatrix?.cells ?? [] {
                c.isHighlighted = false
            }

            browser.horos_oMatrix?.selectCell(cells[0])
        }

        if isRowType(item, "Series") {
            if !isUsingExternalViewer(item) {
                // DICOM & others
                open(item.map { [$0] } ?? [], movie: false, viewer: nil, request: request)
            }
        } else { // STUDY - Hanging Protocols - Windows State
            let currentStudy = item as? DicomStudy

            browser.checkIfLocalStudyHasMoreOrSameNumberOfImages(ofADistantStudy: currentStudy.map { [$0] } ?? [])

            if let studyID = currentStudy?.objectID {
                processGraph.applicationMenus.addRecentStudy(studyID)
            }

            if currentStudy?.windowsState != nil && preferences[ViewerPreferences.automaticWorkspaceLoad] {
                // Studies of the workspace that a node has to send are waited
                // for away from the main thread; the study opens after them.
                if let currentStudy, let database, waitForWorkspaceStudies(of: currentStudy, in: database, request: request) { return }
                // With nothing of it on screen the study opens as any other.
                if restoreWorkspace(of: currentStudy, request: request) { return }
            }

            openByHangingProtocol(currentStudy, request: request)
        }
    }

    /// The study by the hanging protocol of its modality and description,
    /// which prevails over the workspace when a study opens.
    private func openByHangingProtocol(_ currentStudy: DicomStudy?, request: ViewerOpeningRequest?) {
        WindowLayoutManager.shared()?.setCurrentHangingProtocolForModality(currentStudy?.modality, description: currentStudy?.studyName)

        let currentHangingProtocol = WindowLayoutManager.shared()?.currentHangingProtocol

        open(currentStudy, withProtocol: currentHangingProtocol as? [AnyHashable: Any], request: request)
    }

    /// The series of a study, opened by a hanging protocol: their order, the
    /// comparative studies, the number of windows, the synchronization, the
    /// propagation and the window of each viewer.
    func open(_ currentStudy: DicomStudy?, withProtocol currentHangingProtocol: [AnyHashable: Any]?, request: ViewerOpeningRequest? = nil) {
        abandonWorkspaceOpening()
        cancelComparativeOpening()
        if let currentStudy, let currentHangingProtocol, let database,
           plistBool(currentHangingProtocol["Comparative"]),
           !hasDisplayedSeries(from: browser.childrenArray(currentStudy) ?? []) {
            prepareComparativeOpening(currentStudy, in: database, options: currentHangingProtocol,
                                      request: request ?? ViewerOpeningRequest(of: browser))
        } else {
            openPrepared(currentStudy, withProtocol: currentHangingProtocol, comparatives: [], request: request)
        }
    }

    /// A protocol lays its windows out by tiling them, also for a person who
    /// does not have new windows tiled: "AUTOTILING" is on for this process
    /// while the study opens (TemporaryPreferenceWork). The Viewers pane, when
    /// it is open, stores the full-screen size of a viewer's window
    /// ("WINDOWSIZEVIEWER") as soon as it sees tiling on: the size stored
    /// before is put back when the study has opened, and nothing is written
    /// when the pane stored nothing.
    private func openPrepared(_ currentStudy: DicomStudy?, withProtocol currentHangingProtocol: [AnyHashable: Any]?,
                              comparatives studies: [DicomStudy], metadata: [NSManagedObjectID: HangingSeriesPlan.Values]? = nil,
                              request: ViewerOpeningRequest?) {
        // A search may have brought the study from another database than the one shown.
        if metadata == nil, let currentStudy, let database, let own = FederatedStudySearch.database(of: currentStudy, shown: database),
           own.isLocal(), Self.needsHeaders(currentHangingProtocol) {
            let id = UUID(), selected = selectedOpeningRowID, request = request ?? ViewerOpeningRequest(of: browser)
            let task = Task { [weak self] in
                let values = await Self.readMetadata([currentStudy] + studies)
                guard !Task.isCancelled else { return }
                onMainRunLoop { [weak self] in
                    guard let self, self.metadataOpening?.id == id else { return }
                    self.endingWait {
                        self.metadataOpening = nil
                        guard self.database === database, selected == self.selectedOpeningRowID,
                              !currentStudy.isDeleted, currentStudy.managedObjectContext === own.managedObjectContext,
                              !studies.contains(where: { $0.isDeleted }) else { return }
                        self.openPrepared(currentStudy, withProtocol: currentHangingProtocol, comparatives: studies, metadata: values,
                                          request: request)
                    }
                }
            }
            metadataOpening = (id, task)
            return
        }
        guard preferences[ViewerPreferences.autoTiling] != true else {
            return openTiled(currentStudy, withProtocol: currentHangingProtocol, comparatives: studies, metadata: metadata ?? [:], request: request)
        }
        StoredPreference(ViewerPreferences.viewerWindowSize).whileWorking {
            TemporaryPreferenceWork.during(ViewerPreferences.autoTiling, at: true) {
                openTiled(currentStudy, withProtocol: currentHangingProtocol, comparatives: studies, metadata: metadata ?? [:], request: request)
            }
        }
    }

    private static func needsHeaders(_ options: [AnyHashable: Any]?) -> Bool {
        let rules = options?[HangingSeriesPlan.preferenceKey] as? [HangingSeriesPlan.Values] ?? []
        return rules.contains { $0["plane"] != nil || $0["imageType"] != nil || $0["sequence"] != nil }
    }

    private static func readMetadata(_ studies: [DicomStudy]) async -> [NSManagedObjectID: HangingSeriesPlan.Values] {
        var result: [NSManagedObjectID: HangingSeriesPlan.Values] = [:]
        for study in studies where !study.isDeleted {
            for case let series as DicomSeries in study.imageSeries() ?? [] {
                guard !Task.isCancelled else { return [:] }
                result[series.objectID] = await MRThumbnailLabels.protocolMetadata(series)
            }
        }
        return result
    }

    private func plannedSeries(_ study: DicomStudy?, options: [AnyHashable: Any]?, studies: [DicomStudy],
                               metadata: [NSManagedObjectID: HangingSeriesPlan.Values]) -> [Any] {
        var available = study?.imageSeriesContainingPixels(true) as? [Any] ?? []
        if available.isEmpty { available = study?.imageSeries() as? [Any] ?? [] }
        return ViewerTiling.series(
            Self.ordered(available, by: options, metadata: metadata),
            comparatives: Self.comparativeSeries(of: studies, beside: study?.date, by: options, metadata: metadata),
            windowsTiling: plistInt(options?["WindowsTiling"]),
            rows: WindowLayoutManager.windowsRows(forHangingProtocol: options),
            columns: WindowLayoutManager.windowsColumns(forHangingProtocol: options),
            screens: arranger.viewerScreens().count,
            repeatSeries: plistBool(options?["RepeatSeriesIfNotEnoughSeries"]))
    }

    private func openTiled(_ currentStudy: DicomStudy?, withProtocol currentHangingProtocol: [AnyHashable: Any]?,
                           comparatives studies: [DicomStudy], metadata: [NSManagedObjectID: HangingSeriesPlan.Values],
                           request: ViewerOpeningRequest?) {
        let children = browser.childrenArray(currentStudy) ?? []
        let outer = command
        command = outer ?? studyCommand
        defer { command = outer }

        if !hasDisplayedSeries(from: children) {
            if let sync = currentHangingProtocol?["Sync"] {
                DCMView.setSyncro(Int16(plistBool(sync) ? syncroLOC : syncroOFF))
            }

            // Stored on purpose, and never put back: the protocol gives the
            // propagation of settings as the Propagate button does, and it stays
            // as the protocol left it. A choice, which ends what the work under
            // way held of the key.
            if let propagate = currentHangingProtocol?["Propagate"] {
                TemporaryPreferenceHolds.standard.choose(plistBool(propagate), for: ViewerPreferences.copySettings)
            }

            let planned = plannedSeries(currentStudy, options: currentHangingProtocol, studies: studies, metadata: metadata)
            open(Self.seriesLevel(planned), movie: false, viewer: nil, tileWindows: true, protocol: currentHangingProtocol,
                 chosen: HangingSeriesPlan.choosesSeries(currentHangingProtocol), request: request)
        } else {
            // The study asked for is shown already: its windows come forward,
            // and it is the study each of them goes by from now on.
            closeViewersOfOtherPatients(than: currentStudy)
            for case let v as ViewerController in ViewerController.getDisplayed2DViewers() ?? [] {
                v.window?.makeKeyAndOrderFront(browser)
                if (v.fileList()?.firstObject as? DicomImage)?.series?.study === currentStudy { ViewerWindowBorder.reopened(v) }
            }
        }

        // Apply WL/WW
        for case let v as ViewerController in ViewerController.getDisplayed2DViewers() ?? [] {
            guard let p = WindowLayoutManager.hangingProtocol(forModality: v.modality(), description: v.currentStudy()?.studyName) else { continue }
            if plistInt(p["WL"]) == 0 && plistInt(p["WW"]) == 0 { // Default
            } else if plistInt(p["WL"]) == 1 && plistInt(p["WW"]) == 1 { // Full
                v.imageView()?.setWLWW(0, 0)
            } else if p["WL"] != nil && p["WW"] != nil {
                v.imageView()?.setWLWW(plistFloat(p["WL"]), plistFloat(p["WW"]))
            }
        }
    }

    /// The series in the order of the protocol's SeriesOrder: for each term,
    /// the last series whose name holds it, then the series no term took.
    /// `role` is what the rules by role ask of these series.
    nonisolated static func ordered(_ series: [Any], by hangingProtocol: [AnyHashable: Any]?, role: String = "CURRENT",
                                    metadata: [NSManagedObjectID: HangingSeriesPlan.Values] = [:]) -> [Any] {
        let rules = hangingProtocol?[HangingSeriesPlan.preferenceKey] as? [HangingSeriesPlan.Values] ?? []
        if rules.isEmpty && hangingProtocol?["SeriesOrder"] == nil { return series }
        let candidates: [HangingSeriesPlan.Candidate] = series.map { item in
            let series = item as? DicomSeries
            var values = series.flatMap { metadata[$0.objectID] } ?? [:]
            values["role"] = role
            if let modality = series?.modality, !modality.isEmpty { values["modality"] = modality.uppercased() }
            return .init(uid: series?.seriesDICOMUID ?? "", source: series?.objectID.uriRepresentation().absoluteString ?? "",
                         name: series?.name, values: values)
        }
        let plan = HangingSeriesPlan(candidates, names: hangingProtocol?["SeriesOrder"] as? String,
                                     ignoreCase: plistBool(hangingProtocol?["SeriesOrderIgnoreCase"]), rules: rules)
        return plan.order.map { series[$0] }
    }

    /// The first NumberOfSeriesPerComparative image series of each
    /// comparative study (one when the protocol says none), in the protocol's
    /// order. Those of a study later than the one opened, of the date
    /// `opened`, are not the series of a prior study to the rules.
    nonisolated static func comparativeSeries(of studies: [Any], beside opened: Date? = nil, by hangingProtocol: [AnyHashable: Any]?,
                                              metadata: [NSManagedObjectID: HangingSeriesPlan.Values] = [:]) -> [Any] {
        // Even one series must honor SeriesOrder; missing legacy counts mean one.
        let n = max(1, plistInteger(hangingProtocol?["NumberOfSeriesPerComparative"]))
        var series: [Any] = []
        for study in studies {
            let study = study as? DicomStudy
            var available = study?.imageSeriesContainingPixels(true) as? [Any] ?? []
            if available.isEmpty { available = study?.imageSeries() as? [Any] ?? [] }
            let role = HangingComparatives.moment(of: study?.date, beside: opened) == .later ? "LATER" : "PRIOR"
            series += ordered(available, by: hangingProtocol, role: role, metadata: metadata).prefix(n)
        }
        return series
    }

    /// A study among the series to open stands for its first image series.
    nonisolated static func seriesLevel(_ items: [Any]) -> [Any] {
        items.map { item in
            guard let study = item as? DicomStudy else { return item }
            if let first = (study.imageSeriesContainingPixels(true) as? [Any])?.first {
                return first
            } else if let first = (study.imageSeries() as? [Any])?.first {
                return first
            }
            NSLog("---- no imageSeries in this study?: %@", study)
            return item
        }
    }

    var selectedOpeningRowID: NSManagedObjectID? {
        guard let outline = browser.horos_databaseOutline, outline.selectedRow >= 0 else { return nil }
        return (outline.item(atRow: outline.selectedRow) as? NSManagedObject)?.objectID
    }

    /// The notice of a study that is opening and waits for studies of a node.
    private func notice(ofOpening study: DicomStudy) -> String {
        String(format: NSLocalizedString("OPENING %@: waiting for studies from the PACS; cancel the retrieve in Activity to open without them. / ", comment: ""),
               study.name ?? "")
    }

    /// Ends the wait for the comparatives, however it ends: its notice goes
    /// with it.
    private func cancelComparativeOpening() {
        metadataOpening?.task.cancel()
        metadataOpening = nil
        guard let opening = comparativeOpening else { return }
        opening.deadline?.cancel()
        opening.work?.cancel()
        comparativeOpening = nil
        waitingNotice = nil
    }

    /// The comparatives of the study, looked for and retrieved on a thread of
    /// its own that Activity lists with its Cancel button; the study opens
    /// with those that are in the database when the thread ends, when it is
    /// cancelled there, or 30 seconds after a node was found to have some.
    /// While the nodes are asked (PACS On-Demand), the status line of the
    /// database window says so. Nothing opens if another opening took its
    /// place, or if the selection or the database changed meanwhile.
    ///
    /// The comparatives of a study that a search brought from another database
    /// than the one shown are those of its own database: the nodes send what
    /// they are asked for to the database shown, and are not asked.
    private func prepareComparativeOpening(_ study: DicomStudy, in database: DicomDatabase, options: [AnyHashable: Any],
                                           request: ViewerOpeningRequest) {
        let opening = ComparativeOpening()
        comparativeOpening = opening
        let selected = selectedOpeningRowID
        let own = FederatedStudySearch.database(of: study, shown: database) ?? database
        let asksNodes = own === database
        // Without the nodes the comparatives are local and found at once.
        if asksNodes, preferences[NetworkPreferences.searchesComparativeStudiesOnDICOMNodes], !database.isReadOnly, database.isLocal() {
            waitingNotice = (text: notice(ofOpening: study), row: selected)
        }
        let studyID = study.objectID
        let destination = Handed(value: own)
        let rules = ComparativeOpeningRules(options)
        let browser = self.browser
        let graph = processGraph

        // The wait ends in a task of the main actor, and opening a study may
        // show a sheet or an alert: a modal run from that task would serve
        // neither the main actor nor the main queue until it is answered. The
        // opening goes on from the main run loop instead; an opening replaced
        // before the run loop comes to it does not go on.
        let finish: @MainActor @Sendable () -> Void = { [weak self] in
            onMainRunLoop {
                guard let self, self.comparativeOpening === opening else { return }
                self.endingWait {
                    self.cancelComparativeOpening()
                    guard self.database === database, self.selectedOpeningRowID == selected,
                          let current = own.object(withID: studyID) as? DicomStudy, !current.isDeleted else { return }
                    let comparisons = opening.orderedIDs().compactMap { own.object(withID: $0) as? DicomStudy }
                    self.openPrepared(current, withProtocol: options, comparatives: comparisons, request: request)
                }
            }
        }

        opening.work = Task { [weak self] in
            _ = await ActivityThread.run(name: NSLocalizedString("Retrieving images...", comment: "")) {
                let thread = Handed(value: Thread.current)
                guard !thread.value.isCancelled else { return false }
                guard let worker = destination.value.privateQueueIndependentDatabase() as? DicomDatabase else { return true }
                var remote: [(Int, DCMTKStudyQueryNode)] = []
                worker.performBlockAndWait {
                    guard let current = worker.object(withID: studyID) as? DicomStudy else { return }
                    let history = PatientHistoryList.historyNow(of: studyID, in: worker, browser: browser,
                        search: graph.pacsOnDemand, preferences: graph.preferences, updatesTable: false, asksNodes: asksNodes) ?? []
                    guard !thread.value.isCancelled else { return }
                    for (position, study) in rules.choose(from: history, beside: current).enumerated() {
                        if let local = study as? DicomStudy {
                            opening.record(local.objectID, at: position)
                        } else if let node = study as? DCMTKStudyQueryNode {
                            remote.append((position, node))
                        }
                    }
                }
                if !remote.isEmpty && !thread.value.isCancelled {
                    Task { @MainActor in
                        guard opening.work?.isCancelled == false else { return }
                        opening.deadline = Task {
                            do { try await Task.sleep(for: .seconds(30)) } catch { return }
                            if !thread.value.isCancelled { finish() }
                        }
                    }
                    for (position, node) in remote {
                        guard !thread.value.isCancelled, graph.activeLocalDatabase === destination.value else { break }
                        browser.comparativeState.retrieves.retrieveNow(node, in: destination.value)
                        worker.performBlockAndWait {
                            guard !thread.value.isCancelled, let uid = node.studyInstanceUID() else { return }
                            let request = NSFetchRequest<DicomStudy>(entityName: "Study")
                            request.predicate = NSPredicate(format: "studyInstanceUID == %@", uid)
                            let matches = (try? worker.managedObjectContext.fetch(request))?.filter { local in
                                guard (local.imageSeriesContainingPixels(true)?.count ?? 0) > 0 else { return false }
                                if let expected = node.comparativeIdentity,
                                   let actual = PatientHistoryList.comparativeIdentity(of: local, in: worker) {
                                    if expected.hasDifferentIssuer(from: actual) { return false }
                                    if expected.corroborates(actual) { return true }
                                }
                                guard let key = node.patientUID(), let localKey = local.patientUID, !key.isEmpty, !localKey.isEmpty else { return false }
                                return key.caseInsensitiveCompare(localKey) == .orderedSame
                            } ?? []
                            if matches.count == 1 { opening.record(matches[0].objectID, at: position) }
                        }
                    }
                }
                return !thread.value.isCancelled
            }
            // A thread cancelled in Activity ends the wait, not the opening:
            // the study opens with the comparatives found so far. A cancelled
            // task is an opening that another one replaced.
            if !Task.isCancelled {
                finish()
            } else if self?.comparativeOpening === opening {
                self?.cancelComparativeOpening()
            }
        }
    }

    // MARK: - Workspaces

    /// The viewers of the workspace saved with the study, each a dictionary
    /// of its settings.
    private func savedWorkspaceViewers(of study: DicomStudy?) -> [[String: Any]] {
        let saved = study?.windowsState.flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) } as? [Any] ?? []
        return ViewerWorkspaceArchiver.viewers(saved.map { $0 as? [String: Any] ?? [:] }, savedWith: study)
    }

    /// The viewers of the workspace saved with the study, when it holds the
    /// study: their series fetched, opened, placed at their saved frames or
    /// tiled, with their window, zoom, pan, rotation and flips. The series
    /// that are not in the database of the study, which a search may have
    /// brought from another one than the one shown, are left out. True when
    /// the study opens in no other way: a layout saved on request is on screen,
    /// or the user keeps the viewers there are, for the ROIs drawn on them.
    @discardableResult
    private func restoreWorkspace(of currentStudy: DicomStudy?, request: ViewerOpeningRequest? = nil) -> Bool {
        let viewers = savedWorkspaceViewers(of: currentStudy)
        let explicit = viewers.contains(where: ViewerWorkspaceEntry.isExplicit)
        var incomplete = false
        defer {
            if incomplete {
                ViewerWorkspaceArchiver.protect(currentStudy)
                if let window = browser.window {
                    let alert = NSAlert()
                    alert.messageText = NSLocalizedString("Workspace partially restored", comment: "")
                    alert.informativeText = NSLocalizedString("Some saved images are missing or ambiguous. The saved layout was kept.", comment: "")
                    alert.beginSheetModal(for: window, completionHandler: nil)
                }
            }
        }

        // Check if this windowsState contains at least this study...
        guard let currentStudy, viewers.contains(where: { sameString(currentStudy.studyInstanceUID, $0["studyInstanceUID"]) }) else {
            incomplete = explicit
            return false
        }

        var seriesToOpen: [[Any]] = []
        var viewersToLoad: [[String: Any]] = []

        var propagateSettings: Any? = nil
        var syncSettings: Any? = nil
        var SYNCSERIES: Any? = nil
        var syncButtonBehaviorIsBetweenStudies: Any? = nil

        for dict in viewers {
            propagateSettings = dict["propagateSettings"]
            syncSettings = dict["syncSettings"]
            SYNCSERIES = dict["SYNCSERIES"]
            syncButtonBehaviorIsBetweenStudies = dict["SyncButtonBehaviorIsBetweenStudies"]

            // The series of the entry, one for each time of a 4D viewer.
            let exactPatient = dict["imageReference"] != nil
            var series: [DicomSeries] = []

            if let e = HorosObjCException.caught({
                N2ManagedObjectContextPerformAndWait(currentStudy.managedObjectContext) {
                    if let e = HorosObjCException.caught({
                        for uid in (dict["seriesInstanceUID"] as? String)?.components(separatedBy: "\\**\\") ?? [] {
                            if let one = ViewerWorkspaceArchiver.series(uid, of: dict, for: currentStudy, exactPatient: exactPatient) { series.append(one) }
                        }
                    }) {
                        BrowserObjC.log(e, stack: true, "-[BrowserController databaseOpenStudy:]")
                    }
                }
            }) {
                BrowserObjC.log(e, stack: true, "-[BrowserController databaseOpenStudy:]")
            }
            if !series.isEmpty {
                seriesToOpen.append(series)
                viewersToLoad.append(dict)
            }
        }

        // Validate before closing any windows. The loaded lists are checked
        // again after sorting and splitting into movie phases.
        var prepared: [[[Any]]] = []
        var available: [[String: Any]] = []
        var availableSeries: [[Any]] = []
        for (series, dict) in zip(seriesToOpen, viewersToLoad) {
            let lists = series.compactMap { browser.childrenArray($0) }
            guard ViewerWorkspaceArchiver.selection(dict, in: lists) != .unavailable else { continue }
            prepared.append(lists)
            available.append(dict)
            availableSeries.append(series)
        }
        viewersToLoad = available
        seriesToOpen = availableSeries
        incomplete = explicit && viewersToLoad.count != viewers.count
        guard !seriesToOpen.isEmpty && viewersToLoad.count == seriesToOpen.count else { return false }
        if !ViewerUnstoredROIs.allowsLeaving(processGraph.viewerRegistry.displayedViewers) {
            incomplete = false // Nothing was restored: the user keeps what is on screen.
            return true
        }
        if explicit { ViewerWorkspaceArchiver.protect(currentStudy) }
        ViewerController.closeAllWindows()

        if let syncSettings {
            DCMView.setSyncro(Int16(plistBool(syncSettings) ? syncroLOC : syncroOFF))
        }

        // Stored on purpose, and never put back: the saved layout brings the
        // propagation of settings it was saved with, as the Propagate button
        // would set it. A choice, which ends what the work under way held.
        if let propagateSettings {
            TemporaryPreferenceHolds.standard.choose(plistBool(propagateSettings), for: ViewerPreferences.copySettings)
        }

        showWaitWindow()

        processGraph.appController?.checkAllWindowsAreVisibleIsOff = true

        var loaded: [[String: Any]] = []
        for (i, lists) in prepared.enumerated() {
            let before = processGraph.viewerRegistry.displayedViewers.count
            // The first sheet answers the Option key.
            open(lists: lists, movie: plistBool(viewersToLoad[i]["4DData"]), viewer: nil, request: i == 0 ? request : request?.withoutOption)
            if processGraph.viewerRegistry.displayedViewers.count == before + 1 {
                loaded.append(viewersToLoad[i])
            } else {
                incomplete = true
            }
        }
        viewersToLoad = loaded

        let displayedViewers = ViewerController.getDisplayed2DViewers() as? [Any] ?? []
        let viewerScreens = arranger.viewerScreens()
        let destinations = ViewerWindowsState.restorationScreens(for: viewersToLoad, screens: NSScreen.screens,
                                                                 viewerScreens: viewerScreens)
        // Saved frames describe the whole workspace. Retile when a patient,
        // series, frame or destination screen is missing so that a lone
        // viewer can use the space previously reserved for its neighbors.
        let partialWorkspace = viewersToLoad.count != viewers.count ||
            viewersToLoad.contains { $0["window position"] == nil } || destinations == nil
        var validWindowsPosition = !partialWorkspace
        var transformsAfterTiling: [() -> Void] = [], viewersNotLocked: [ViewerController] = [], restored = 0
        for (i, dict) in viewersToLoad.enumerated() where i < displayedViewers.count {
            let v = displayedViewers[i] as? ViewerController

            // The same part of the screen it is restored on. A viewer that would
            // leave it, or that says no frame, has all the windows tiled.
            let windowPosition = dict["window position"] as? String
            let usable = destinations.map { ViewerWindowArranger.usefulRect(for: $0[i], showFloatingWindows: true) } ?? .zero
            let frame = ViewerWindowsState.restoredFrame(position: windowPosition, screen: dict["screen"] as? String, usable: usable)
            if frame.map({ ViewerWindowsState.fits($0, in: usable) }) != true { validWindowsPosition = false }

            let index = plistInt(dict["index"])
            let rows = plistInt(dict["rows"])
            let columns = plistInt(dict["columns"])
            var wl = plistFloat(dict["wl"])
            let ww = plistFloat(dict["ww"])
            let x = plistFloat(dict["x"])
            let y = plistFloat(dict["y"])
            let rotation = plistFloat(dict["rotation"])
            let scale = plistFloat(dict["scale"])

            if validWindowsPosition, let frame {
                v?.setWindowFrame(frame, showWindow: false)
            }

            v?.setImageRows(rows, columns: columns)

            // A workspace explicitly owns its saved zoom/pan. A series saved
            // without them, because its viewer showed slices derived from it,
            // opens as any other, on its first framing.
            let presented = ViewerWorkspaceEntry.hasPresentation(dict)
            if presented { v?.cancelOpeningScaleToFit() }
            for view in v?.seriesView()?.imageViews() ?? [] {
                (view as? DCMView)?.prepareForWorkspacePresentation()
            }

            if let v, dict["imageReference"] != nil {
                let phases = (0..<Int(v.maxMovieIndex())).map { (v.fileList($0) as? [Any]) ?? [] }
                guard case let .image(time, position) = ViewerWorkspaceArchiver.selection(dict, in: phases) else {
                    incomplete = true
                    validWindowsPosition = false
                    v.window?.close()
                    continue
                }
                if Int(v.horos_curMovieIndex) != time { v.setMovieIndex(Int16(time)) }
                // The file list is indexed in stack order. Do not send a
                // synchronization message that could move another saved view.
                v.imageView()?.setIndex(position)
                v.adjustSlider()
            } else if presented {
                v?.setImageIndex(Int(index))
            }
            restored += 1
            if presented {
                wl = v?.imageView()?.curDCM?.calibratedWindowLevel(forStoredLevel: wl) ?? 0
                let suvFactor = v?.imageView()?.curDCM?.appliedFactorPET2SUV() ?? 1
                v?.setWL(wl * suvFactor, ww: ww * suvFactor)
            }

            // The zoom and the pan follow the size of the window, as they do
            // when a person resizes it.
            let restoreTransform = { (size: NSSize?) in
                if !presented {
                    // Upright and fitted: a rotation made on the derived slices
                    // is kept with the series they were made from.
                    v?.setRotation(0)
                    v?.setOrigin(.zero)
                    v?.imageView()?.scaleToFit()
                } else {
                    let factor = size.map { ViewerWindowsState.presentationFactor(position: windowPosition, size: $0) } ?? 1
                    v?.setScaleValue(scale * factor)
                    v?.setRotation(rotation)
                    v?.setOrigin(NSMakePoint(CGFloat(x * factor), CGFloat(y * factor)))

                    // Older workspaces leave each absent flip as the series stored it.
                    if dict["xFlipped"] != nil {
                        v?.setXFlipped(plistBool(dict["xFlipped"]))
                    }
                    if dict["yFlipped"] != nil {
                        v?.setYFlipped(plistBool(dict["yFlipped"]))
                    }
                }
            }
            // Tiling the windows changes zoom and pan: they are then restored
            // again, for the size each viewer ends with.
            transformsAfterTiling.append { restoreTransform(v?.window?.frame.size) }
            if validWindowsPosition { restoreTransform(frame?.size) }

            if plistBool(dict["SyncButtonBehaviorIsBetweenStudies"]) {
                v?.imageView()?.syncRelativeDiff = plistFloat(dict["syncRelativeDiff"])
                if let v, dict["syncRelativeDiff"] == nil { viewersNotLocked.append(v) }
            }

            if let tiling = dict["LastWindowsTilingRowsColumns"], !partialWorkspace {
                preferences.set(tiling, forKey: ViewerPreferences.lastWindowsTilingRowsColumns.name)
            }
        }

        processGraph.appController?.checkAllWindowsAreVisibleIsOff = false
        showViewers(makeKey: false)

        if validWindowsPosition {
            for i in viewersToLoad.indices where i < displayedViewers.count {
                let v = displayedViewers[i] as? ViewerController

                if let window = v?.window, let screen = window.screen, viewerScreens.contains(screen) {
                    // Test if the window is completely contained in the screen, otherwise, we will TileWindows.
                    if !ViewerWindowsState.fits(window.frame, in: screen.visibleFrame) {
                        validWindowsPosition = false
                    }
                } else {
                    validWindowsPosition = false
                }
            }
        }

        if validWindowsPosition == false {
            var request: ViewerWindowArranger.Request? = nil
            let rw = partialWorkspace ? nil : preferences[ViewerPreferences.lastWindowsTilingRowsColumns] as NSString?
            if let rw, rw.length == 2 {
                request = ViewerWindowArranger.Request(rows: (rw.substring(with: NSMakeRange(0, 1)) as NSString).intValue,
                                                       columns: (rw.substring(with: NSMakeRange(1, 1)) as NSString).intValue)
            }
            arranger.tileWindows(request)
            for restore in transformsAfterTiling { restore() }
        }
        // Saved each for the size of its own window.
        for case let v as ViewerController in displayedViewers { ViewerFusedPair.frame(with: v, fresh: false, baseLeads: true, takesShown: true) }
        (displayedViewers.first as? ViewerController)?.window?.makeKeyAndOrderFront(browser)

        closeWaitWindow()

        //windowsStateApplied = YES; // Hanging Protocol has to prevail over window state when opening studies

        for v in displayedViewers.reversed() {
            (v as? ViewerController)?.buildMatrixPreview(true)
        }

        if plistBool(syncButtonBehaviorIsBetweenStudies) && plistBool(SYNCSERIES) {
            // In the planes the series open in: a saved offset does not say its own.
            ViewerSettingsPropagator.lockSeriesBetweenStudies(sync: processGraph.viewerSync, registry: processGraph.viewerRegistry,
                                                              except: viewersNotLocked)
        }

        ToolbarPanelController.checkForValidToolbar()

        (displayedViewers.last as? ViewerController)?.redrawToolbar()
        if explicit && !incomplete { ViewerWorkspaceArchiver.protect(currentStudy, false) }
        return restored > 0 && explicit
    }

    private func abandonWorkspaceOpening() {
        workspaceOpening?.wait.abandon()
        workspaceOpening = nil
        if studyQueue?.studies.givingWay() == nil { studyQueue = nil }
    }

    /// How long the opening of a study waits for the studies of its workspace
    /// that a node has to send.
    nonisolated static let workspaceStudiesPatience: Duration = .seconds(30)

    /// Whether the opening of the study has to wait: its saved workspace
    /// holds it, with studies that are not in the database, and the
    /// comparative search asks the nodes (PACS On-Demand). Those studies are
    /// then asked of the nodes and retrieved on a thread of their own, which
    /// Activity lists with its Cancel button, and the study opens, by its
    /// workspace then its hanging protocol, when they have arrived, when that
    /// thread is cancelled or when the patience runs out, with what is in the
    /// database by then. Meanwhile the status line of the database window
    /// says that the study is opening. Nothing opens if the selection or the
    /// database changed meanwhile.
    private func waitForWorkspaceStudies(of study: DicomStudy, in database: DicomDatabase, request: ViewerOpeningRequest?) -> Bool {
        guard preferences[NetworkPreferences.searchesComparativeStudiesOnDICOMNodes] else { return false }
        let viewers = savedWorkspaceViewers(of: study)
        guard viewers.contains(where: { sameString(study.studyInstanceUID, $0["studyInstanceUID"]) }) else { return false }
        // A search may have brought the study from another database than the one shown.
        let own = FederatedStudySearch.database(of: study, shown: database) ?? database

        var asked: [String] = []
        for uid in viewers.compactMap({ $0["studyInstanceUID"] as? String }) where !asked.contains(uid) {
            let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
            request.predicate = NSPredicate(format: "studyInstanceUID == %@", uid)
            if ((try? own.managedObjectContext?.count(for: request)) ?? 0) == 0 { asked.append(uid) }
        }
        let missing = asked
        guard !missing.isEmpty else { return false }

        let selected = selectedOpeningRowID
        let studyID = study.objectID
        let destination = Handed(value: own)
        let retrieves = browser.comparativeState.retrieves
        let graph = processGraph
        let notice = notice(ofOpening: study)
        let request = request ?? ViewerOpeningRequest(of: browser)
        let wait = StudyOpeningWait(activity: NSLocalizedString("Retrieving images...", comment: ""), limit: Self.workspaceStudiesPatience) {
            ViewerOpener.retrieveWorkspaceStudies(missing, into: destination.value, retrieves: retrieves, graph: graph)
        } waiting: { [weak self] waiting in
            self?.waitingNotice = waiting ? (text: notice, row: selected) : nil
        } then: { [weak self] in
            guard let self else { return }
            self.workspaceOpening = nil
            guard self.database === database, self.selectedOpeningRowID == selected,
                  let current = own.object(withID: studyID) as? DicomStudy, !current.isDeleted else { return }
            if self.restoreWorkspace(of: current, request: request) { return }
            self.openByHangingProtocol(current, request: request)
        }
        workspaceOpening = (wait, studyID)
        return true
    }

    /// On the calling thread, never the main one: each of `studyUIDs` is
    /// asked of the comparative nodes and, when one of them has it, retrieved
    /// into `database` and imported. A node may answer more than it was
    /// asked, so only the study asked for is retrieved. A study already on
    /// its way, from the history or from an opening that stopped waiting, is
    /// waited for instead of being asked for twice. A cancelled thread asks
    /// for nothing more.
    nonisolated static func retrieveWorkspaceStudies(_ studyUIDs: [String], into database: DicomDatabase,
                                                     retrieves: DistantStudyRetrieves, graph: ProcessGraph) {
        let servers = graph.pacsOnDemand.nodes.comparativeServers()
        guard !servers.isEmpty else { return }
        for uid in studyUIDs {
            guard !Thread.current.isCancelled, graph.activeLocalDatabase === database else { return }
            if retrieves.isRetrieving(studyInstanceUID: uid) {
                while retrieves.isRetrieving(studyInstanceUID: uid) && !Thread.current.isCancelled {
                    Thread.sleep(forTimeInterval: 0.2)
                }
                continue
            }
            let found = QueryController.queryStudies(forFilters: ["StudyInstanceUID": uid], servers: servers, showErrors: false) as? [Any] ?? []
            let node = found.compactMap { $0 as? DCMTKStudyQueryNode }.last { sameString($0.studyInstanceUID(), uid) }
            guard let node, !Thread.current.isCancelled else { continue }
            retrieves.retrieveNow(node, in: database)
        }
    }

    // MARK: - External viewer

    /// Whether the series is opened by another application, not in a
    /// viewer: an MPEG-2 file by VLC, a PDF or SR report by the default PDF
    /// viewer (when "openPDFwithPreview" asks), and an RTSTRUCT, whose ROIs
    /// are made on the images instead.
    func isUsingExternalViewer(_ item: NSManagedObject?) -> Bool {
        var r = false

        N2ManagedObjectContextPerformAndWait(database?.managedObjectContext) {
            guard isRowType(item, "Series") else { return }
            // Preserve the existing exception propagation after the queue work.
            let raised = HorosObjCException.caught {
                r = self.openExternally(item)
            }
            if let raised { raised.raise() }
        }

        return r
    }

    private func openExternally(_ item: NSManagedObject?) -> Bool {
        var r = false
        let images = browser.childrenArray(item, onlyImages: false) ?? []

        var im: DicomImage? = nil

        // An NSUInteger against an int: a negative slider value compares as a huge one.
        let sliderValue = Int(browser.horos_animationSlider?.intValue ?? 0)
        if UInt(images.count) > UInt(bitPattern: sliderValue) {
            im = images[sliderValue] as? DicomImage
        } else {
            im = (item as? DicomSeries)?.images?.first as? DicomImage
        }

        if sameString(im?.fileType(), "DICOMMPEG2") {
            let filePath = im?.completePath()
            // The player receives the entire instance, including its metadata.
            // A cancellation consumes the open command, too.
            guard HorosAlertPanel.runInformational(
                title: NSLocalizedString("MPEG-2 File", comment: ""),
                message: NSLocalizedString("Open this DICOM file in VLC on this Mac? VLC will receive the video and its metadata.", comment: ""),
                defaultButton: NSLocalizedString("Open", comment: ""),
                alternateButton: NSLocalizedString("Cancel", comment: ""),
                otherButton: nil) == HorosAlertPanel.defaultResponse else { return true }

            let reportFailure: @Sendable (Bool) -> Void = { opened in
                guard !opened else { return }
                onMainRunLoop {
                    HorosAlertPanel.run(title: NSLocalizedString("MPEG-2 File", comment: ""), message: NSLocalizedString("MPEG-2 DICOM files require the VLC application. Available for free here: http://www.videolan.org/vlc/", comment: ""), defaultButton: nil, alternateButton: nil, otherButton: nil)
                }
            }
            if let filePath {
                NSWorkspace.shared.openDocument(atPath: filePath, applicationIdentifiers: ["org.videolan.vlc"], completion: reportFailure)
            } else { reportFailure(false) }
            return true
        }

        // #ifndef OSIRIX_LIGHT

        let sopClassUID = im?.series?.seriesSOPClassUID
        if (sameString(im?.modality?.lowercased(), "pdf") || DICOMSOPClass.isPDF(sopClassUID) || DICOMSOPClass.isStructuredReport(sopClassUID)) && preferences[ViewerPreferences.openPDFwithPreview] {
            var path: String? = nil

            if DICOMSOPClass.isPDF(sopClassUID) {
                let dcmObject = im?.completePath().flatMap { DCMObject.object(contentsOfFile: $0) }

                if sameString(dcmObject?.attributeValue(withName: "SOPClassUID"), DICOMSOPClass.pdfStorageClassUID()) {
                    guard let pdfData = dcmObject?.attributeValue(withName: "EncapsulatedDocument") as? Data else { return false }
                    path = Self.writePDF(pdfData, title: dcmObject?.attributeValue(withName: "DocumentTitle") as? String, in: database?.tempDirPath())
                    if path == nil {
                        HorosAlertPanel.run(title: NSLocalizedString("Error", comment: ""), message: NSLocalizedString("The PDF could not be saved to open it in the PDF application. Check disk space and write access.", comment: "Opening a series that holds a PDF document"), defaultButton: nil, alternateButton: nil, otherButton: nil)
                        return false
                    }
                }
            } else if DICOMSOPClass.isStructuredReport(sopClassUID) {
                guard let report = StructuredReportRenderer.pdf(for: im?.completePathResolved()) else { return false }
                path = report
            } else {
                path = im?.completePath()
            }

            if let path, NSWorkspace.shared.open(URL(fileURLWithPath: path)) == false {
                r = false
            } else {
                r = true
            }
        }

        // RTSTRUCT
        if sameString(im?.modality?.lowercased(), "rtstruct") {
            let dcmObj = im?.completePathResolved().flatMap { DCMObject.object(contentsOfFile: $0) }

            let pix = HorosObjCException.synchronized(browser.horos_previewPixThumbnails) {
                browser.horos_previewPix?.object(at: 0) as? DCMPix  // Should only be one DCMPix associated w/ an RTSTRUCT
            }

            if RTStructInvitation.isAccepted(for: dcmObj, on: pix, asksFirst: true) {
                pix?.createROIs(fromRTSTRUCT: dcmObj)

                r = true
            }
        }

        // #endif
        return r
    }

    /// The PDF of a series as a file that another application opens, named by
    /// the title of the document (`ExportNaming.pdfFile`) in a new folder of
    /// `folder`: nothing already there is replaced. Nil when it cannot be written.
    nonisolated private static func writePDF(_ data: Data, title: String?, in folder: String?) -> String? {
        guard let folder else { return nil }
        let own = URL(fileURLWithPath: folder).appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = own.appendingPathComponent(ExportNaming.pdfFile(title: title), isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return file.path
        } catch {
            NSLog("The PDF of the series was not written: %@", error as NSError)
            try? FileManager.default.removeItem(at: own)
            return nil
        }
    }

    // MARK: - 3D/4D sheet

    /// The 3D/4D sheet for the sub-series of one series: a thumbnail per
    /// sub-series (3D) and, when they all have as many images, per time
    /// (4D).
    func chooseSubSeries(_ splittedSeries: [[Any]], movie movieViewer: Bool, viewer: ViewerController?) -> SubSeriesChoice {
        guard let subOpenWindow = browser.horos_subOpenWindow, let matrix3D = browser.horos_subOpenMatrix3D, let matrix4D = browser.horos_subOpenMatrix4D,
              let supOpenButtons = browser.horos_supOpenButtons else { return .cancel }

        matrix3D.renewRows(1, columns: splittedSeries.count)
        matrix3D.sizeToCells()
        matrix3D.target = browser
        matrix3D.action = #selector(BrowserController.selectSubSeriesAndOpen(_:))

        matrix4D.renewRows(1, columns: splittedSeries[0].count)
        matrix4D.sizeToCells()
        matrix4D.target = browser
        matrix4D.action = #selector(BrowserController.selectSubSeriesAndOpen(_:))

        let areData4D = SeriesSplitting.isFourD(groupSizes: splittedSeries.map(\.count))
        supOpenButtons.cell(withTag: 3)?.isEnabled = areData4D
        // "Re-Index in 4D in DB" has no outlet: its action tells it.
        for case let button as NSButton in subOpenWindow.contentView?.subviews ?? [] where button.action == #selector(BrowserController.reparseIn4D(_:)) {
            button.isEnabled = areData4D
        }

        func thumbnail(_ image: Any, title: String, in cell: NSCell?) {
            let image = image as? DicomImage
            // The image's own database says whether its file is a shared
            // database's: the images opened need not be the browser's rows.
            guard let dcmPix = DCMPix(path: image?.completePath(), 0, 1, nil, Int(image?.frameID?.int32Value ?? 0),
                                      Int(image?.series?.id?.int32Value ?? 0), isBonjour: RemoteDicomDatabase.database(of: image) != nil,
                                      imageObj: image) else { return }
            let img = dcmPix.generateThumbnailImage(withWW: image?.series?.windowWidth?.floatValue ?? 0,
                                                    wl: dcmPix.calibratedWindowLevel(forStoredLevel: image?.series?.windowLevel?.floatValue ?? 0))
            guard let cell = cell as? NSButtonCell else { return }
            cell.isTransparent = false
            cell.isEnabled = true
            cell.font = NSFont.systemFont(ofSize: 10)
            cell.imagePosition = .imageBelow
            cell.title = title
            cell.image = img
            cell.alternateImage = img
        }

        for (i, series) in splittedSeries.enumerated() {
            thumbnail(element(series, series.count / 2),
                      title: String(format: NSLocalizedString("%d/%d Images", comment: ""), Int32(i + 1), Int32(series.count)),
                      in: matrix3D.cell(atRow: 0, column: i))
        }
        if areData4D {
            // The sheet is used again: one without 4D left the matrix disabled,
            // and the "all 4D" commands act only when it is enabled.
            matrix4D.isEnabled = true
            for i in 0..<splittedSeries[0].count {
                thumbnail(splittedSeries[0][i], title: String(format: NSLocalizedString("%d/%d Images", comment: ""), Int32(i + 1), Int32(splittedSeries.count)),
                          in: matrix4D.cell(atRow: 0, column: i))
            }
        } else {
            matrix4D.renewRows(0, columns: 0)
            matrix4D.sizeToCells()
            matrix4D.isEnabled = false
        }

        NSApp.mainWindow?.beginSheet(subOpenWindow, completionHandler: nil)
        var result = NSApp.runModal(for: subOpenWindow).rawValue
        subOpenWindow.makeFirstResponder(nil)

        if result == 2 {
            supOpenButtons.selectCell(withTag: 2)
            if matrix3D.selectedColumn < 0 {
                result = matrix4D.selectedColumn < 0 ? 0 : 5
            }
        } else if result == 6 {
            NSLog("Open all 3D")
        } else if result == 7 {
            NSLog("Open all 4D")
        } else if result == 10 {
            NSLog("Reparse in 3D")
            reparse(groupCount: splittedSeries.count, from: splittedSeries) { splittedSeries[$0] }
            browser.refreshDatabase(browser)
            browser.refreshMatrix(browser)
            result = 0
        } else if result == 11 {
            NSLog("Reparse in 4D")
            if areData4D {
                reparse(groupCount: splittedSeries[0].count, from: splittedSeries) { i in splittedSeries.map { element($0, i) } }
                browser.refreshDatabase(browser)
                browser.refreshMatrix(browser)
            }
            result = 0
        } else {
            result = supOpenButtons.selectedTag()
        }

        subOpenWindow.sheetParent?.endSheet(subOpenWindow)
        subOpenWindow.orderOut(browser)

        switch result {
        case 0: // Cancel
            return .cancel
        case 2: // selected 3D
            return .open([splittedSeries[matrix3D.selectedColumn]], movie: movieViewer)
        case 3: // 4D Viewer
            return .open(splittedSeries, movie: true)
        case 5: // selected 4D
            return .open([splittedSeries.map { element($0, matrix4D.selectedColumn) }], movie: movieViewer)
        case 6:
            showWaitWindow()
            for array in splittedSeries {
                openViewer([array], movie: movieViewer, viewer: viewer, keyImagesOnly: false)
            }
            return .opened
        case 7:
            var openAllWindows = true
            if splittedSeries[0].count > 25 {
                openAllWindows = HorosAlertPanel.runInformational(
                    title: NSLocalizedString("Series Opening", comment: ""),
                    message: String(format: NSLocalizedString("Are you sure you want to open %d windows? It's a lot of windows for this screen...", comment: ""), Int32(splittedSeries[0].count)),
                    defaultButton: NSLocalizedString("Yes", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""),
                    otherButton: nil) == HorosAlertPanel.defaultResponse
            }
            if openAllWindows {
                showWaitWindow()
                for i in 0..<splittedSeries[0].count {
                    openViewer([splittedSeries.map { element($0, i) }], movie: movieViewer, viewer: viewer, keyImagesOnly: false)
                }
            }
            return .opened
        default: // 1: Entire
            return .entire
        }
    }

    /// "Reparse in 3D" / "Reparse in 4D": a new series of the study for each
    /// group, the images moved into it and the original series, once empty,
    /// deleted, as IsiXDatabase's SeriesReparse writes it; then a save.
    private func reparse(groupCount: Int, from splittedSeries: [[Any]], group: @escaping (Int) -> [Any]) {
        guard let database, let context = database.managedObjectContext else { return }
        N2ManagedObjectContextPerformAndWait(context) {
            if let e = HorosObjCException.caught({
                let groups = (0..<groupCount).map { group($0).compactMap { $0 as? NSManagedObject } }
                SeriesReparse.write(groups: groups, seriesOf: splittedSeries.last?.last as? NSManagedObject, in: context)
                _ = database.save(nil)
            }) {
                BrowserObjC.log(e, stack: true, "-[BrowserController processOpenViewerDICOMFromArray:movie:viewer:]")
            }
        }
    }

    // MARK: - Sub-series sheet

    /// The images of each list the sub-series sheet keeps, sorted as their
    /// series sorts its images.
    func keptImages(of toOpenArray: [Any]?) -> [Any] {
        var newArray: [Any] = []
        for loadList in toOpenArray ?? [] {
            let list = loadList as? [Any] ?? []
            let kept = SubSeriesSelection.indices(imageCount: list.count, from: browser.horos_subFrom, to: browser.horos_subTo, interval: browser.horos_subInterval)
            guard !kept.isEmpty else { continue }
            var imagesArray = kept.map { list[$0] }
            if let descriptors = ((imagesArray.last as? DicomImage)?.series as? DicomSeries)?.sortDescriptorsForImages() as? [NSSortDescriptor] {
                imagesArray = DicomSeries.fileByFile(StudyListItem.sorted(imagesArray, by: descriptors)) ?? imagesArray
            }
            newArray.append(imagesArray)
        }
        return newArray
    }

    /// Whether the images the sheet keeps fit in memory: smiles and OK, or
    /// errors and what to do. Past the memory of the Mac they still can open,
    /// compressed and swapped; what cannot be allocated cannot.
    func checkMemory() {
        var mem: UInt = 0
        let selection = keptImages(of: subSeriesLists)
        if selection.isEmpty {
            browser.horos_subSeriesOKButton?.isEnabled = false
            browser.horos_memoryMessage?.stringValue = NSLocalizedString("Select at least one image.", comment: "")
            return
        }
        let lists = selection.map { $0 as? [Any] ?? [] }
        let budget = subSeriesBudget ?? ViewerSeriesLoader.memoryBudget(replacing: nil)
        if ViewerSeriesLoader.enoughMemory(for: lists, within: budget, requiredMegabytes: &mem) {
            browser.horos_leftIcon?.image = NSImage(named: "smile")
            browser.horos_rightIcon?.image = NSImage(named: "smile")
            browser.horos_subSeriesOKButton?.isEnabled = true
            browser.horos_memoryMessage?.stringValue = NSLocalizedString("OK !", comment: "")
        } else {
            browser.horos_leftIcon?.image = NSImage(named: "error")
            browser.horos_rightIcon?.image = NSImage(named: "error")
            let opensAnyway = ViewerSeriesLoader.enoughMemory(for: lists, requiredMegabytes: nil)
            browser.horos_subSeriesOKButton?.isEnabled = opensAnyway
            browser.horos_memoryMessage?.stringValue = opensAnyway
                ? NSLocalizedString("Not enough memory. Select fewer images, or click OK to open them anyway.", comment: "")
                : NSLocalizedString("Not enough memory. Select fewer images and try again.", comment: "")
        }
    }

    /// `[sender intValue]`: a number from the bindings, or the control the
    /// sheet sends.
    private func senderIntValue(_ sender: Any?) -> Int32 {
        if let number = sender as? NSNumber { return number.int32Value }
        if let control = sender as? NSControl { return control.intValue }
        if let cell = sender as? NSCell { return cell.intValue }
        if let string = sender as? NSString { return string.intValue }
        return 0
    }

    func setSubInterval(_ sender: Any?) {
        browser.horos_subInterval = senderIntValue(sender)
        checkMemory()
    }

    func setSubFrom(_ sender: Any?) {
        browser.horos_subFrom = senderIntValue(sender)
        if database == nil { return }
        browser.horos_animationSlider?.intValue = browser.horos_subFrom - 1
        showSubSeriesBoundInPreview()
    }

    func setSubTo(_ sender: Any?) {
        browser.horos_subTo = senderIntValue(sender)
        if database == nil { return }
        browser.horos_animationSlider?.intValue = browser.horos_subTo - 1
        showSubSeriesBoundInPreview()
    }

    /// The preview shows the image a bound of the range was moved to.
    private func showSubSeriesBoundInPreview() {
        let copyDontUpdatePreviewPane = browser.horos_dontUpdatePreviewPane
        browser.horos_dontUpdatePreviewPane = false
        browser.previewSliderAction(nil)
        browser.horos_dontUpdatePreviewPane = copyDontUpdatePreviewPane
        checkMemory()
    }

    /// The sub-series sheet: the images kept of each list, or nil when it is
    /// cancelled or cannot be shown (another sheet, a full-screen window).
    func chooseSubSeriesRange(_ toOpenArray: [Any]?) -> [Any]? {
        browser.horos_waitOpeningWindow?.window?.orderOut(browser)
        let copySortSeriesBySliceLocation = preferences[DatabasePreferences.sortSeriesBySliceLocation]

        subSeriesLists = toOpenArray

        // To avoid the problem of displaying this sheet when the user is in fullscreen mode
        if (NSApp.mainWindow?.level.rawValue ?? 0) > NSWindow.Level.modalPanel.rawValue { NSSound.beep(); return nil }
        if (NSApp.keyWindow?.level.rawValue ?? 0) > NSWindow.Level.modalPanel.rawValue { NSSound.beep(); return nil }

        // The sheet's fields are bound to these keys of the browser: setting
        // them by key runs their setters, -setSubTo: and -setSubFrom:, and tells
        // the bindings. The range starts whole for the longest list too.
        let count = NSNumber(value: Int32((toOpenArray ?? []).map { ($0 as? [Any])?.count ?? 0 }.max() ?? 0))
        browser.setValue(count, forKey: "subTo")
        browser.setValue(count, forKey: "subMax")
        browser.setValue(NSNumber(value: Int32(1)), forKey: "subFrom")
        browser.setValue(NSNumber(value: Int32(1)), forKey: "subInterval")

        guard !browser.horos_subSeriesWindowIsOn, let subSeriesWindow = browser.horos_subSeriesWindow else { return nil }
        browser.horos_subSeriesWindowIsOn = true
        // The legacy nib puts this status inside a hidden memory-information
        // section. Keep selection feedback visible independently of that section.
        if let content = subSeriesWindow.contentView, let memoryMessage = browser.horos_memoryMessage, memoryMessage.superview !== content {
            memoryMessage.removeFromSuperview()
            content.addSubview(memoryMessage)
            memoryMessage.translatesAutoresizingMaskIntoConstraints = false
            memoryMessage.isHidden = false
            memoryMessage.textColor = .labelColor
            memoryMessage.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            memoryMessage.alignment = .left
            memoryMessage.cell?.wraps = true
            memoryMessage.cell?.isScrollable = false
            NSLayoutConstraint.activate([
                memoryMessage.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
                memoryMessage.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
                memoryMessage.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            ])
        }
        NSApp.mainWindow?.beginSheet(subSeriesWindow, completionHandler: nil)
        checkMemory()

        let result = NSApp.runModal(for: subSeriesWindow)
        subSeriesWindow.makeFirstResponder(nil)
        subSeriesWindow.sheetParent?.endSheet(subSeriesWindow)
        subSeriesWindow.orderOut(browser)
        browser.horos_waitOpeningWindow?.window?.orderBack(browser)
        browser.horos_subSeriesWindowIsOn = false

        let returnedArray = result == .stop ? keptImages(of: toOpenArray) : nil
        subSeriesLists = nil
        preferences.set(copySortSeriesBySliceLocation, for: DatabasePreferences.sortSeriesBySliceLocation)
        return returnedArray
    }

    // MARK: - Presentation states

    /// The missing references and the features the presentation state does
    /// not apply, logged and shown.
    func presentGSPSFlags(_ document: GSPSDocument?, missing: [GSPSImageReference]) {
        presentGSPSFlags([document].compactMap { $0 }, missing: missing, notices: [])
    }

    private func presentGSPSFlags(_ documents: [GSPSDocument], missing: [GSPSImageReference], notices: [String]) {
        var lines = notices
        for reference in missing {
            lines.append(String(format: NSLocalizedString("Missing referenced SOP Instance UID %@", comment: ""), reference.sopInstanceUID))
        }
        for line in lines {
            NSLog("GSPS: %@", line)
        }
        for feature in documents.flatMap(\.unsupported) where !lines.contains(feature.localized) {
            NSLog("GSPS: %@", feature.english)
            lines.append(feature.localized)
        }
        if lines.count == 0 {
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = NSLocalizedString("Grayscale Presentation State", comment: "")
        alert.informativeText = lines.joined(separator: "\n")
        alert.runModal()
    }

    /// If `series` is a Softcopy Presentation State, opens the referenced images
    /// (when they are in the same study) and applies the documented GSPS subset.
    /// A series may hold several states, one for each image marked, say: the
    /// images of all of them open, each with the most recent state that refers
    /// to it. A file that cannot be read keeps none of the others from it.
    /// `handled` when the series was handled as a presentation state, even if
    /// every reference is missing — in that case no empty viewer is opened.
    func openPresentationState(_ series: DicomSeries?, viewer: ViewerController?, keyImagesOnly keyImages: Bool) -> (handled: Bool, viewer: ViewerController?) {
        guard let series else {
            return (false, nil)
        }

        let sopClass = series.seriesSOPClassUID
        if GSPSDocument.isSoftcopyPresentationStateSOPClass(sopClass) == false
            && DICOMSOPClass.isPresentationState(sopClass) == false {
            return (false, nil)
        }

        var paths: [String] = [], documents: [GSPSDocument] = [], unreadable: [String] = []
        let sorted = (series.sortedImages() ?? []).compactMap { $0 as? DicomImage }
        for image in sorted.isEmpty ? (series.images ?? []).compactMap({ $0 as? DicomImage }) : sorted {
            let path = image.completePath()
            if let path, paths.contains(path) { continue }
            guard let document = GSPSDocument.document(contentsOfFile: path) else {
                unreadable.append((path as NSString?)?.lastPathComponent ?? image.sopInstanceUID() ?? "")
                continue
            }
            // Another copy of a state is not another state.
            if !document.sopInstanceUID.isEmpty, documents.contains(where: { $0.sopInstanceUID == document.sopInstanceUID }) { continue }
            documents.append(document)
            paths.append(path ?? "")
        }
        guard !documents.isEmpty else {
            NSLog("GSPS: series %@ looks like a presentation state but the file could not be read", formatArgument(series.name))
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = NSLocalizedString("Grayscale Presentation State", comment: "")
            alert.informativeText = NSLocalizedString("That series is a presentation state, but the file could not be read. The original images were not opened or changed.", comment: "")
            alert.runModal()
            return (true, nil)
        }

        for name in unreadable { NSLog("GSPS: %@ could not be read", name) }
        let notices = unreadable.isEmpty ? [] : [String(format: NSLocalizedString("Presentation states of this series that could not be read: %@", comment: "Opening a series of DICOM presentation states: the names of the files"), unreadable.joined(separator: ", "))]
        let referenced = documents.flatMap(\.referencedImages)
        let references = Dictionary(grouping: referenced, by: \.sopInstanceUID)
        var available: [String: [ClosedRange<Int>]] = [:]
        var found: [DicomImage] = []
        for case let image as DicomImage in (series.study?.images() as NSSet?) ?? NSSet() {
            if GSPSDocument.isSoftcopyPresentationStateSOPClass(image.series?.seriesSOPClassUID)
                || DICOMSOPClass.isPresentationState(image.series?.seriesSOPClassUID) {
                continue
            }

            guard let uid = image.sopInstanceUID(), let requested = references[uid] else { continue }
            // An indexed row represents one frame, including index zero.
            // Only an unindexed legacy row represents the whole file.
            let frames: ClosedRange<Int>
            if let index = image.frameID {
                guard let frame = PresentationStateOverlay.frameNumber(frameInFile: index.intValue) else { continue }
                frames = frame...frame
            } else {
                frames = 1...max(1, image.numberOfFrames?.intValue ?? 1)
            }
            guard requested.contains(where: { $0.frameNumbers.isEmpty || $0.frameNumbers.contains(where: frames.contains) }) else { continue }
            available[uid, default: []].append(frames)
            found.append(image)
        }

        if found.isEmpty {
            presentGSPSFlags(documents, missing: referenced, notices: notices)
            return (true, nil)
        }

        found = StudyListItem.sorted(found, by: [
            NSSortDescriptor(key: "instanceNumber", ascending: true),
            NSSortDescriptor(key: "frameID", ascending: true),
        ]).compactMap { $0 as? DicomImage }

        let opened = openViewer([found], movie: false, viewer: viewer, keyImagesOnly: keyImages, tryToFlipData: true)
        if let opened, documents.count > 1 || !notices.isEmpty {
            ViewerPresentationState.apply(documents, notices: notices, to: opened)
        } else if let opened {
            // The viewer's method is reached through the runtime by selector,
            // as the former file sent it; its result is not read.
            _ = opened.perform(NSSelectorFromString("applyGrayscaleSoftcopyPresentationStateFromPath:"), with: paths[0])
        } else {
            // A successful viewer reports missing references against its loaded pixels.
            let missing = referenced.filter { reference in
                guard let ranges = available[reference.sopInstanceUID] else { return true }
                return reference.frameNumbers.contains { frame in !ranges.contains { $0.contains(frame) } }
            }
            presentGSPSFlags(documents, missing: missing, notices: notices)
        }
        return (true, opened)
    }

    // MARK: - Thumbnails

    /// The row of `rows` (the browser's `matrixViewArray`) a thumbnail's cell
    /// names, nil for a cell that names none, as a placeholder.
    static func thumbnailRow(_ cell: NSCell, of rows: [Any]?) -> Any? {
        let rows = rows ?? []
        return ThumbnailCellTag.rowIndex(tag: cell.tag, count: rows.count).map { rows[$0] }
    }
}
