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
import IsiXImaging
import IsiXPreferences

// The key images of the 2D viewer: the check box and the shortcut that mark
// the image shown, marking all images, none, or those with ROIs, the "next"
// and "previous key image" buttons (which move to another series of the study
// when this one has no further key image), showing only the key images, and
// the state of the check box. A series made by post processing has no key
// images. Where the buttons land and the state of the controls are
// IsiXImaging's KeyImageNavigation; ViewerKeyImages applies them to the viewer
// and reaches the database window through KeyImageBrowsing, taken from the
// viewer's graph. The viewer keeps the selectors of the former Objective-C
// methods as a façade.

/// What the key images ask of the database window: the shared database of a
/// file, saving the databases of the files marked, the series of a study or
/// the images of a series, and opening a series or images in a viewer.
@MainActor protocol KeyImageBrowsing {
    /// The shared database of another computer `file` is a row of, which the
    /// browser may not show; nil for a database of this computer.
    func remoteDatabase(of file: NSManagedObject?) -> RemoteDicomDatabase?
    /// Saves the database of each of `files`, once each.
    func saveDatabases(of files: [NSManagedObject])
    /// The children of a study (its series) or of a series (its images), in
    /// the browser's order.
    func children(of item: Any?) -> [Any]?
    /// Opens `series` in `viewer`.
    func load(_ series: NSManagedObject?, into viewer: ViewerController, keyImagesOnly: Bool)
    /// Opens `lists` in `viewer`: one series, or the time points of a 4D
    /// one (`movie`).
    func open(_ lists: [[Any]], movie: Bool, in viewer: ViewerController, keyImagesOnly: Bool)
}

/// The browser of the process graph, asked at each call, as the key images'
/// database window.
@MainActor struct BrowserKeyImages: KeyImageBrowsing {
    let processGraph: ProcessGraph

    private var browser: BrowserController? {
        processGraph.currentBrowser
    }

    /// The file's own database, not the one the browser shows: a change of
    /// mark the server is not told of is undone at the next update of the index.
    func remoteDatabase(of file: NSManagedObject?) -> RemoteDicomDatabase? {
        RemoteDicomDatabase.database(of: file)
    }

    /// The files' own databases, not the one the browser shows: a viewer of
    /// a study of another database keeps its marks unsaved otherwise, until
    /// some other save of that database.
    func saveDatabases(of files: [NSManagedObject]) {
        var saved = Set<ObjectIdentifier>()
        for file in files {
            guard let database = (file.managedObjectContext as? N2ManagedObjectContext)?.database,
                  saved.insert(ObjectIdentifier(database)).inserted else { continue }
            _ = database.save(nil)
        }
    }

    func children(of item: Any?) -> [Any]? {
        browser?.childrenArray(item)
    }

    func load(_ series: NSManagedObject?, into viewer: ViewerController, keyImagesOnly: Bool) {
        _ = browser?.loadSeries(series, viewer, true, keyImagesOnly: keyImagesOnly)
    }

    func open(_ lists: [[Any]], movie: Bool, in viewer: ViewerController, keyImagesOnly: Bool) {
        _ = browser?.openViewer(fromImages: lists, movie: movie, viewer: viewer, keyImagesOnly: keyImagesOnly)
    }

    /// The images of one series, which a viewer read before, in the order the
    /// database window gives them; nil when one of them left the series, or
    /// its file cannot be read where it was.
    func filesToReadAgain(_ images: [NSObject]) -> [DicomImage]? {
        let wanted = Set(images.map { ObjectIdentifier($0) })
        guard let series = (images.first as? DicomImage)?.series, !series.isDeleted else { return nil }
        let files = (children(of: series) ?? []).compactMap { $0 as? DicomImage }.filter { wanted.contains(ObjectIdentifier($0)) }
        guard !files.isEmpty, files.count == wanted.count else { return nil }
        let paths = Set(files.map { $0.completePath() ?? "" })
        return paths.allSatisfy { FileManager.default.fileExists(atPath: $0) } ? files : nil
    }

    /// Reads `files` into `viewer` as the thumbnails open a series, whatever
    /// keys are held: these are of the command that asked for it.
    func readAgain(_ files: [DicomImage], into viewer: ViewerController) {
        let former = BrowserController.horos_dontShowOpenSubSeries
        BrowserController.horos_dontShowOpenSubSeries = true
        defer { BrowserController.horos_dontShowOpenSubSeries = former }
        _ = browser?.openViewer(fromImages: [files], movie: false, viewer: viewer, keyImagesOnly: false, tryToFlipData: true)
    }
}

/// The images of each time point of a 4D series, kept while the viewer shows
/// only their key images, which are one list: all the images are then these
/// time points again. Another series shown in the viewer lets them go.
final class KeyImagePhases {
    private var phases: [[Any]] = []
    private var shown: Set<ObjectIdentifier> = []

    private static func identifiers(_ files: [Any]) -> Set<ObjectIdentifier> {
        Set(files.map { ObjectIdentifier($0 as AnyObject) })
    }

    /// `files` are the key images of `phases` the viewer now shows; no phases, nothing to keep.
    func keep(_ phases: [[Any]], showing files: [Any]) {
        self.phases = phases
        shown = phases.isEmpty ? [] : Self.identifiers(files)
    }

    /// The viewer shows `files`: those key images still, or another series.
    func seriesShown(_ files: [Any]) {
        if !phases.isEmpty, shown != Self.identifiers(files) { keep([], showing: []) }
    }

    /// The time points `files` are the key images of, without the images
    /// deleted from the database since; none when they are not.
    func phases(showing files: [Any]) -> [[Any]] {
        seriesShown(files)
        return phases.map { $0.filter { ($0 as? NSManagedObject).map { !$0.isDeleted && $0.managedObjectContext != nil } ?? true } }.filter { !$0.isEmpty }
    }
}

/// The key image actions of one 2D viewer, made for one call over its graph.
@MainActor struct ViewerKeyImages {
    /// Held strongly for the length of a call: the viewer's teardown, which
    /// its deinit runs, may move through its images, and forming an unowned or
    /// weak reference to an object being deallocated traps.
    let viewer: ViewerController
    let browser: any KeyImageBrowsing

    /// The key of the mark of a file, which the files the viewer shows answer
    /// by key whatever their class (a plugin's viewer may hold its own).
    private static let keyImageKey = "isKeyImage"

    /// The file `index` of frame `movie`.
    private func file(_ index: Int, movie: Int) -> NSManagedObject? {
        viewer.horos_fileList(at: movie)?.object(at: index) as? NSManagedObject
    }

    /// The file of the image shown.
    private var shownFile: NSManagedObject? {
        file(Int(viewer.horos_imageView?.curImage ?? 0), movie: Int(viewer.horos_curMovieIndex))
    }

    /// Whether `file` is marked as a key image.
    private static func isMarked(_ file: AnyObject?) -> Bool {
        (file?.value(forKey: keyImageKey) as? NSNumber)?.boolValue ?? false
    }

    /// Marks `files` as key images, or not, together: one annotations SR for
    /// each study. The shared database each is of is told before: it reads the
    /// mark to go back to, should the server not take this one, and marking
    /// saves the marks with the annotations SR it writes.
    private static func setMark(_ flag: NSNumber, of files: [NSManagedObject]) {
        DicomImage.setIsKey(flag, of: files.compactMap { $0 as? DicomImage })
        for file in files where !(file is DicomImage) { file.setValue(flag, forKey: keyImageKey) }
    }

    /// Whether file `index` of the frame shown is marked as a key image.
    func isKeyImageFile(_ index: Int) -> Bool {
        Self.isMarked(viewer.horos_fileList(at: Int(viewer.horos_curMovieIndex))?.object(at: index) as AnyObject?)
    }

    /// Gives the strip above the image the key images of the frame shown,
    /// which it marks: read after the viewer marks or unmarks an image, and
    /// when the strip asks (a series just loaded, another frame shown, a
    /// change of the database), not at each image shown. A post processed
    /// series has no key images of its own, and one that shows only key
    /// images needs no marks.
    func refreshStrip() {
        guard let slider = viewer.horos_slider as? ImageNavigationSlider else { return }
        let frame = Int(viewer.horos_curMovieIndex)
        slider.keyImagesFrame = frame
        if viewer.horos_postprocessed || viewer.horos_displayOnlyKeyImages {
            slider.keyImages = IndexSet()
            return
        }
        let files = viewer.horos_fileList(at: frame)
        slider.keyImages = KeyImageNavigation.keyImages(count: files?.count ?? 0) { Self.isMarked(files?.object(at: $0) as AnyObject?) }
    }

    /// The check box: marks the image shown as its state says.
    func checkBoxChanged(_ sender: Any?) {
        guard !viewer.horos_postprocessed else { return }

        let flag = NSNumber(value: Self.objcBool(ViewerSender.state(sender)))
        let file = shownFile
        browser.remoteDatabase(of: file)?.object(file, setValue: flag, forKey: Self.keyImageKey)
        Self.setMark(flag, of: file.map { [$0] } ?? [])

        viewer.willChangeValue(forKey: "KeyImageCounter")
        viewer.didChangeValue(forKey: "KeyImageCounter")

        viewer.buildMatrixPreview(false)

        viewer.horos_imageView?.needsDisplay = true

        browser.saveDatabases(of: file.map { [$0] } ?? [])
        refreshStrip()
    }

    /// The "next" (tag 0) and "previous" key image buttons: the next key
    /// image of the series shown, or else the first one of the next series of
    /// the study that has key images (beeping when there is none).
    func findNextPrevious(_ sender: Any?) {
        if viewer.horos_postprocessed {
            alertPostProcessed()
            return
        }

        viewer.checkEverythingLoaded()

        let isPrevious = Self.objcBool(ViewerSender.tag(sender))
        let movie = Int(viewer.horos_curMovieIndex)
        if let index = KeyImageNavigation.nextInSeries(from: Int(viewer.horos_imageView?.curImage ?? 0), count: viewer.horos_fileList(at: movie)?.count ?? 0,
                                                       isPrevious: isPrevious, flipped: viewer.horos_imageView?.flippedData ?? false,
                                                       isKey: isKeyImageFile) {
            show(keyImage: index, movingOthers: true)
            return
        }

        // Nothing found: the next (or previous) series of the study.
        let seriesObject = viewer.horos_imageView?.seriesObj()
        let seriesArray = browser.children(of: seriesObject?.value(forKey: "study")) ?? []
        let nextSeries = !isPrevious
        let position = seriesArray.firstIndex { ($0 as AnyObject) === seriesObject }
        for i in KeyImageNavigation.seriesToSearch(from: position, count: seriesArray.count, nextSeries: nextSeries) {
            let candidate = seriesArray[i]
            if ((candidate as? DicomSeries)?.keyImages()?.count ?? 0) > 0 {
                let shownFiles = viewer.horos_fileList(at: 0)
                browser.load(candidate as? NSManagedObject, into: viewer, keyImagesOnly: viewer.horos_displayOnlyKeyImages)
                // The viewer kept its series, and has said why: it stays on its image.
                if let shownFiles, viewer.horos_fileList(at: 0) === shownFiles { return }

                viewer.showCurrentThumbnail(viewer)
                viewer.updateNavigator()

                let count = viewer.horos_fileList(at: Int(viewer.horos_curMovieIndex))?.count ?? 0
                if let index = KeyImageNavigation.landing(count: count, nextSeries: nextSeries, flipped: viewer.horos_imageView?.flippedData ?? false,
                                                          isKey: isKeyImageFile) {
                    show(keyImage: index)
                    return
                }
            }
        }

        NSSound.beep()
    }

    /// The "all images" / "key images only" popup: reopens the series with
    /// all its images, or only with its key images (an alert, and back to all
    /// images, when it has none). A 4D series shows the key images of all its
    /// time points, and comes back with its time points. The next series
    /// opens as the viewer shows this one, so the choice is kept once it is
    /// shown: a viewer that keeps its images, because another window uses them
    /// or the user cancelled, goes back to the choice it had.
    func displayButtonChanged() {
        if viewer.horos_postprocessed {
            alertPostProcessed()
            return
        }

        let series = shownFile?.value(forKey: "series")

        viewer.checkEverythingLoaded()

        let onlyKeyImages = Self.objcBool(viewer.horos_keyImagePopUpButton?.indexOfSelectedItem ?? 0)
        guard let series else { return showsOnlyKeyImages(viewer.horos_displayOnlyKeyImages) }

        let shownFiles = viewer.horos_fileList(at: 0)
        let movies = Int(viewer.horos_maxMovieIndex)
        let phases = movies > 1 ? (0..<movies).map { rows(at: $0) }
            : viewer.geometryState.keyImagePhases.phases(showing: rows(at: 0))
        let opening = KeyImageNavigation.opening(onlyKeyImages: onlyKeyImages, phases: phases, series: browser.children(of: series) ?? [],
                                                 isKey: { Self.isMarked($0 as AnyObject) })
        if opening.lists.isEmpty {
            HorosAlertPanel.run(title: NSLocalizedString("Key Images", comment: ""),
                                message: NSLocalizedString("No key images have been selected in this series.", comment: ""),
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
            return showsOnlyKeyImages(false)
        }

        browser.open(opening.lists, movie: opening.isMovie, in: viewer, keyImagesOnly: onlyKeyImages)
        if let shownFiles, viewer.horos_fileList(at: 0) === shownFiles {
            showsOnlyKeyImages(viewer.horos_displayOnlyKeyImages)
        } else if phases.count > 1 {
            // The series that opened says whether it is of key images alone,
            // from the first time point or by the images of one series.
            viewer.geometryState.keyImagePhases.keep(opening.phasesToKeep, showing: rows(at: 0))
            showsOnlyKeyImages(onlyKeyImages)
        }
    }

    /// The images of a time point, each once: the list has the one row of a
    /// file read whole for each of its frames.
    private func rows(at movie: Int) -> [Any] {
        var seen: Set<ObjectIdentifier> = []
        return (viewer.horos_fileList(at: movie) as? [Any] ?? []).filter { seen.insert(ObjectIdentifier($0 as AnyObject)).inserted }
    }

    /// Has the viewer show key images alone, or not, with the popup and the
    /// marks of the strip that go with it.
    private func showsOnlyKeyImages(_ only: Bool) {
        viewer.horos_displayOnlyKeyImages = only
        viewer.horos_keyImagePopUpButton?.selectItem(at: only ? 1 : 0)
        refreshStrip()
    }

    /// Marks as key images the images that have ROIs, in every frame.
    func markImagesWithROIs() {
        if viewer.horos_postprocessed {
            alertPostProcessed()
            return
        }

        let yes = NSNumber(value: true)
        let files = filesWithROIs()
        for file in files {
            browser.remoteDatabase(of: file)?.object(file, setValue: yes, forKey: Self.keyImageKey)
        }

        Self.setMark(yes, of: files)

        viewer.buildMatrixPreview(false)
        viewer.horos_imageView?.needsDisplay = true
        browser.saveDatabases(of: files)

        adjustControls()
        refreshStrip()
    }

    /// The key image shortcut: toggles the check box and applies it.
    func toggle() {
        if viewer.horos_postprocessed {
            alertPostProcessed()
            return
        }

        guard let check = viewer.keyImageCheck else {
            checkBoxChanged(nil)
            return
        }
        check.state = KeyImageNavigation.toggled(isChecked: check.state.rawValue != 0) ? .on : .off
        checkBoxChanged(check)
    }

    /// The check box and the popup for the image shown.
    func adjustControls() {
        let controls = KeyImageNavigation.controls(postprocessed: viewer.horos_postprocessed, current: Int(viewer.horos_imageView?.curImage ?? 0),
                                                   isKey: isKeyImageFile)
        viewer.keyImageCheck?.isEnabled = controls.isEnabled
        viewer.horos_keyImagePopUpButton?.isEnabled = controls.isEnabled
        if let checked = controls.isChecked {
            viewer.keyImageCheck?.state = checked ? .on : .off
        }
        // The strip's marks run with the strip, flipped with the data, and
        // are those of the frame shown.
        if let slider = viewer.horos_slider as? ImageNavigationSlider {
            slider.flippedData = viewer.horos_imageView?.flippedData ?? false
            if slider.keyImagesFrame != Int(viewer.horos_curMovieIndex) { refreshStrip() }
        }
    }

    /// Marks or unmarks every image of every frame, then refreshes the
    /// thumbnails, the view, the database and the check box. Asks before it
    /// replaces a choice of images made by hand, which nothing brings back.
    func markEveryImage(asKeyImage key: Bool) {
        if viewer.horos_postprocessed {
            alertPostProcessed()
            return
        }

        let value = NSNumber(value: key)
        let files = everyFile()
        guard confirmsReplacingMarks(of: files, with: key) else { return }
        for file in files {
            browser.remoteDatabase(of: file)?.object(file, setValue: value, forKey: Self.keyImageKey)
        }

        Self.setMark(value, of: files)

        viewer.willChangeValue(forKey: "KeyImageCounter")
        viewer.didChangeValue(forKey: "KeyImageCounter")

        viewer.buildMatrixPreview(false)
        viewer.horos_imageView?.needsDisplay = true
        browser.saveDatabases(of: files)

        adjustControls()
        refreshStrip()
    }

    /// "Do not ask again" of the question below.
    private static let skipsReplacingMarksQuestion = PreferenceKey<Bool>("KeyImagesMarkAllSkipWarning")

    /// Whether to mark or unmark all of `files`: asked when some of them are
    /// key images and not all, unless the user no longer wants the question.
    private func confirmsReplacingMarks(of files: [NSManagedObject], with key: Bool) -> Bool {
        let preferences = viewer.sessionGraph.preferences
        guard let marked = KeyImageNavigation.marksLost(markingAll: [files], isKey: { Self.isMarked($0) }),
              !preferences[Self.skipsReplacingMarksQuestion] else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = key ? NSLocalizedString("Mark all images of this series as key images?", comment: "Title of the question before every image of the series becomes a key image")
            : NSLocalizedString("Unmark all key images of this series?", comment: "Title of the question before no image of the series is a key image any more")
        alert.informativeText = String(format: NSLocalizedString("%ld of %ld images are key images. This selection will be replaced, and Undo does not bring it back.", comment: "Key images: the number marked by hand, then the number of images of the series"),
                                       marked, files.count)
        alert.addButton(withTitle: key ? NSLocalizedString("Mark All", comment: "Button: every image of the series becomes a key image")
            : NSLocalizedString("Unmark All", comment: "Button: no image of the series is a key image any more"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = NSLocalizedString("Do not ask again", comment: "")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        if alert.suppressionButton?.state == .on {
            preferences.set(true, for: Self.skipsReplacingMarksQuestion)
        }
        return true
    }

    /// A value read as Objective-C's BOOL reads it: any non-zero value on
    /// arm64, the low byte on x86_64.
    static func objcBool(_ value: Int) -> Bool {
        #if arch(x86_64)
        return Int8(truncatingIfNeeded: value) != 0
        #else
        return value != 0
        #endif
    }

    /// Shows image `index` of the series and synchronizes the other viewers.
    /// Within the series shown (`movingOthers`), those that follow by relative
    /// index are told how far this one moved, and go as far; the place of an
    /// image in a series just loaded is no move from the one before it.
    private func show(keyImage index: Int, movingOthers: Bool = false) {
        let previous = Int(viewer.horos_imageView?.curImage ?? 0)
        viewer.horos_imageView?.setIndex(Int(truncatingIfNeeded: index))
        viewer.horos_imageView?.sendSyncMessage(movingOthers ? Int(viewer.horos_imageView?.curImage ?? 0) - previous : 0)
        viewer.adjustSlider()
        viewer.horos_imageView?.displayIfNeeded()
    }

    private func alertPostProcessed() {
        HorosAlertPanel.run(title: NSLocalizedString("Key Images", comment: ""),
                            message: NSLocalizedString("This dataset has been post processed (reslicing, MPR, ...). You cannot create/modify/search key images. Revert to the original series or create a secondary capture series to do this.", comment: ""),
                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    /// Every file of every frame, in order.
    private func everyFile() -> [NSManagedObject] {
        (0..<Int(viewer.horos_maxMovieIndex)).flatMap { x in
            (viewer.horos_fileList(at: x) ?? []).compactMap { $0 as? NSManagedObject }
        }
    }

    /// The files whose image has ROIs, in every frame.
    private func filesWithROIs() -> [NSManagedObject] {
        var files: [NSManagedObject] = []
        for x in 0..<Int(viewer.horos_maxMovieIndex) {
            guard let list = viewer.horos_fileList(at: x) else { continue }
            for i in 0..<list.count {
                if let file = list.object(at: i) as? NSManagedObject, ((viewer.horos_roiList(at: x)?.object(at: i) as? [Any])?.count ?? 0) > 0 {
                    files.append(file)
                }
            }
        }
        return files
    }
}

extension ViewerController {

    /// The key image actions of the viewer, over its graph.
    var keyImageActions: ViewerKeyImages {
        ViewerKeyImages(viewer: self, browser: BrowserKeyImages(processGraph: sessionGraph.processGraph))
    }
}

public extension ViewerController {

    /// The key image check box: marks the image shown as its state says.
    @objc(keyImageCheckBox:)
    func keyImageCheckBox(_ sender: Any!) {
        keyImageActions.checkBoxChanged(sender)
    }

    /// The "next" (tag 0) and "previous" key image buttons.
    @objc(findNextPreviousKeyImage:)
    func findNextPreviousKeyImage(_ sender: Any!) {
        keyImageActions.findNextPrevious(sender)
    }

    /// The "all images" / "key images only" popup.
    @objc(keyImageDisplayButton:)
    func keyImageDisplayButton(_ sender: Any!) {
        keyImageActions.displayButtonChanged()
    }

    /// Marks as key images the images that have ROIs, in every frame.
    @objc(setROIsImagesKeyImages:)
    func setROIsImagesKeyImages(_ sender: Any!) {
        keyImageActions.markImagesWithROIs()
    }

    /// Unmarks every image of every frame.
    @objc(setAllNonKeyImages:)
    func setAllNonKeyImages(_ sender: Any!) {
        keyImageActions.markEveryImage(asKeyImage: false)
    }

    /// Marks every image of every frame.
    @objc(setAllKeyImages:)
    func setAllKeyImages(_ sender: Any!) {
        keyImageActions.markEveryImage(asKeyImage: true)
    }

    /// The key image shortcut: toggles the check box and applies it.
    @objc(setKeyImage:)
    func setKeyImage(_ sender: Any!) {
        keyImageActions.toggle()
    }

    /// The check box and the popup: disabled for a post processed series,
    /// otherwise enabled, the box showing whether the image shown is a key
    /// image.
    @objc(adjustKeyImage)
    func adjustKeyImage() {
        keyImageActions.adjustControls()
    }

    /// Whether image `index` of the frame shown is a key image (never in a
    /// post processed series).
    @objc(isKeyImage:)
    func isKeyImage(_ index: Int32) -> Bool {
        if horos_postprocessed { return false }
        return keyImageActions.isKeyImageFile(Int(index))
    }

    @objc(displayOnlyKeyImages)
    func displayOnlyKeyImages() -> Bool {
        horos_displayOnlyKeyImages
    }
}
