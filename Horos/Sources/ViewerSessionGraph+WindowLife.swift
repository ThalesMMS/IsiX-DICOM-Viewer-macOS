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
import IsiXPreferences

// The life of a 2D viewer's window, run by its graph: its title, updated
// while the series loads, and its closing (the viewer stops its loading,
// timers and bindings, leaves the register and releases itself). The window
// delegate's methods of the viewer (ViewerController+WindowLifecycle.swift)
// call these.

extension ViewerSessionGraph {

    // MARK: - Loaded

    /// The window loaded: the series' colour is reserved, the window stays
    /// out of a full-screen Space of its own, the subtraction controls are
    /// off, and the first series view and image view become the viewer's.
    func windowDidLoad() {
        guard let viewer else { return }

        // Keep independently tiled viewers in the database full-screen Space, and out
        // of one of their own: this window's full screen is fullScreenMenu:.
        FullScreenWindowSupport.declineNativeFullScreen(viewer.window)

        viewer.check(viewer.horos_subCtrlView, false)

        viewer.window?.initialFirstResponder = viewer.horos_imageView

        viewer.horos_keyImagePopUpButton?.selectItem(at: viewer.horos_displayOnlyKeyImages ? 1 : 0)

        // seriesView = [[... objectAtIndex: 0] retain] and the same for the
        // image view, which the viewer releases when it goes: nothing was
        // set before the window loaded.
        let series = viewer.horos_studyView?.seriesViews()?.object(at: 0) as? SeriesView
        viewer.horos_seriesView = series
        let image = series?.imageViews()?.object(at: 0) as? DCMView
        viewer.horos_imageView = image
    }

    // MARK: - Miniaturized, main, screen

    func windowDidMiniaturize() {
        guard let viewer else { return }
        if preferences[ViewerPreferences.autoTiling] {
            _ = NSApp.sendAction(#selector(AppController.tileWindows(_:)), to: nil, from: viewer)
        }

        if AppController.usetoolbarpanel() {
            viewer.horos_toolbarPanel?.window?.orderOut(viewer)
        }

        orderOutThumbnailsListPanelsShowingThisList()

        // One window fewer on screen: the others draw their frames again.
        ViewerWindowBorder.windowsChanged(among: registry.displayedViewers)
    }

    func windowDidDeminiaturize() {
        guard let viewer else { return }
        if preferences[ViewerPreferences.autoTiling] {
            _ = NSApp.sendAction(#selector(AppController.tileWindows(_:)), to: nil, from: viewer)
        }

        // Back from the Dock, the panel comes in the way it does for a viewer
        // that became the front one: by its own -orderBack:, which places it
        // on the viewer's screen and desktop before it shows and takes the
        // other viewers' panels of that screen out. Ordered front directly,
        // it showed where it had last been placed, above every other window.
        if AppController.usetoolbarpanel() && ToolbarPolicy.shouldKeepDetachedToolbarVisible(whenFullScreen: viewer.horos_FullScreenOn),
           !(viewer.horos_toolbarPanel?.window?.toolbar?.customizationPaletteIsRunning ?? false) {
            viewer.horos_toolbarPanel?.window?.orderBack(viewer)
        }

        orderOutThumbnailsListPanelsShowingThisList()

        // One window more on screen: all draw their frames again.
        ViewerWindowBorder.windowsChanged(among: registry.displayedViewers)
    }

    func windowDidResignMain() {
        guard let viewer else { return }
        ViewerController.clearFrontMost2DViewerCache()

        viewer.horos_imageView?.stopROIEditingForce(true)

        viewer.horos_imageView?.sendSyncMessage(0)

        viewer.autoHideMatrix()

        if AppController.usetoolbarpanel() {
            viewer.horos_toolbarPanel?.window?.orderOut(viewer)
        }

        viewer.horos_imageView?.needsDisplay = true
    }

    func windowDidChangeScreen() {
        guard let viewer else { return }
        ViewerController.clearFrontMost2DViewerCache()

        if viewer.horos_windowWillClose { return }

        if OSIWindowController.dontWindowDidChangeScreen() { return }

        ToolbarPanelController.checkForValidToolbar()

        viewer.redrawToolbar()
    }

    func windowDidBecomeMain() {
        guard let viewer else { return }
        ViewerController.clearFrontMost2DViewerCache()

        if registry.isClosingAllWindows { return }

        viewer.refreshToolbar()
        ViewerWindowCommands.shared.refreshTitles()
        viewer.updateNavigator()
        viewer.horos_imageView?.needsDisplay = true
        SeriesListIdentification.activeWindowChanged(among: registry.displayedViewers)
    }

    // MARK: - Title

    /// The title: patient (when the annotations show it), birth date and age,
    /// series and its number, the generated series' name, "SUV Converted" and
    /// the loading percentage (updated until loaded).
    func updateWindowTitle() {
        guard let viewer, !viewer.horos_windowWillClose else { return }
        let window = viewer.window

        var loading = ""

        let refreshTitle = #selector(ViewerController.setWindowTitle(_:))
        NSObject.cancelPreviousPerformRequests(withTarget: viewer, selector: refreshTitle, object: nil)
        let loadingThread = viewer.horos_loadingThread
        synchronized(loadingThread) {
            if let loadingThread, !loadingThread.isFinished {
                let percentage = (loadingThread.threadDictionary.object(forKey: "loadingPercentage") as? NSNumber)?.floatValue ?? 0
                if percentage != 1 {
                    loading = String(format: NSLocalizedString(" - %2.f%%", comment: ""), Double(percentage) * 100.0)
                    viewer.perform(refreshTitle, with: nil, afterDelay: 0.3)
                }
            }
        }

        if let files = viewer.horos_fileList(at: Int(viewer.horos_curMovieIndex)), files.count > 0 {
            if Self.isPlaceholder(files.object(at: 0) as? DicomImage) {
                window?.title = NSLocalizedString("No images", comment: "")
            } else {
                window?.title = (windowTitle(ofTime: Int(viewer.horos_curMovieIndex)) ?? "") + loading

                let thread = viewer.horos_loadingThread
                synchronized(thread) {
                    let loaded = thread.map { $0.isFinished || (($0.threadDictionary.object(forKey: "loadingPercentage") as? NSNumber)?.floatValue ?? 0) >= 1 } ?? true
                    if loaded, let srcFile = viewer.horos_imageView?.curDCM?.srcFile, FileManager.default.fileExists(atPath: srcFile) {
                        window?.representedFilename = srcFile
                    }
                }
            }
        } else {
            window?.title = "Viewer"
        }

        viewer.horos_imageView?.checkCursor() // <- To avoid a stupid bug between setTitle and NSTrackingArea.....
    }

    /// The title of the series of the time `time`, without the loading
    /// percentage; nil when it has no images.
    func windowTitle(ofTime time: Int) -> String? {
        guard let viewer, let files = viewer.horos_fileList(at: time), files.count > 0 else { return nil }
        let image = files.object(at: 0) as? DicomImage
        guard !Self.isPlaceholder(image) else { return nil }
        let study = image?.series?.study
        let seriesName = image?.series?.name ?? ""
        var title: String

        if AnnotationLevel.currentLevelShowsPatientName {
            let patient = describedObject(study?.name)
            if let bod = study?.dateOfBirth {
                title = "\(patient) - \(describedObject(UserDefaults.dateFormatter()?.string(from: bod))) (\(describedObject(study?.yearOld()))) - \(seriesName)"
            } else {
                title = "\(patient) - \(seriesName)"
            }
        } else {
            title = seriesName
        }

        if let number = image?.series?.id?.stringValue, !number.isEmpty {
            title += " (\(number))"
        }

        let pix = viewer.horos_pixList(at: time)?.object(at: 0) as? DCMPix
        if let pix, pix.generated, let generatedName = pix.generatedName, !generatedName.isEmpty {
            title += " - \(generatedName)"
        }

        // Of the time shown, the image shown says it.
        let sample = time == Int(viewer.horos_curMovieIndex) ? viewer.horos_imageView?.curDCM : pix
        if sample?.valuesAreSUV == true {
            title += NSLocalizedString(" (SUV Converted)", comment: "")
        }
        return title
    }

    /// The image of a viewer opened with none.
    private static func isPlaceholder(_ image: DicomImage?) -> Bool {
        (image?.completePath() as NSString?)?.lastPathComponent == "Empty.tif"
    }

    // MARK: - Closing

    /// The viewer closes: it stops editing, loading and drawing, leaves full
    /// screen, drops its bindings, observers and timers, tells the others
    /// (OsirixCloseViewerNotification), turns the series sync off when it was
    /// the last but one, releases its series and itself and leaves the
    /// register. The tiling of the remaining windows, which the window
    /// delegate schedules next, comes before `finishClosingWindow()`.
    func closeWindow() {
        guard let viewer else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: viewer, selector: #selector(ViewerController.setWindowTitle(_:)), object: nil)
        viewer.cancelOpeningScaleToFit()
        ViewerController.clearFrontMost2DViewerCache()

        OSIEnvironment.shared()?.removeViewerController(viewer)

        _ = viewer.window?.makeFirstResponder(nil)

        viewer.horos_previewMatrixScrollView?.postsBoundsChangedNotifications = false
        viewer.horos_splitView?.subviews.first?.postsFrameChangedNotifications = false

        // Each viewer owns its own load. The other viewer in a fusion
        // still needs its pending result when this window closes.
        viewer.horosSeriesLoad.close()

        viewer.window?.acceptsMouseMovedEvents = false

        viewer.horos_imageView?.stopROIEditingForce(true)

        if viewer.horos_FullScreenOn { viewer.fullScreenMenu(viewer) }

        viewer.maskSubtraction.seriesLeaves()

        // Every view of the tiling stops drawing here, not only the first: each
        // shows pixels of the volume that -finalizeSeriesViewing releases below,
        // and a view drawn after that copies it. With a 3D MPR open on the
        // viewer, which closes on OsirixCloseViewerNotification, such a frame
        // follows the close.
        for case let view as DCMView in (viewer.horos_seriesView?.imageViews() ?? []) {
            view.drawing = false
        }
        viewer.horos_imageView?.drawing = false

        viewer.horos_windowWillClose = true
        registry.viewerWillClose(viewer)

        // Viewer.xib binds controls to File's Owner. AppKit's Autounbinder does
        // not retain self; after this extra release its dealloc over-releases.
        ViewerBindingTeardown.unbindFileOwnerBindings(on: viewer)
        HorosDetachAutounbinder(viewer)
        viewer.unbind(NSBindingName("flagListPODComparatives"))
        viewer.flagListPODComparatives = nil
        NSLog("ViewerBindingTeardown: File's Owner bindings dropped before close")

        NotificationCenter.default.removeObserver(viewer)

        viewer.horos_highLightedTimer?.invalidate()
        viewer.horos_highLightedTimer = nil

        if let movieTimer = viewer.horos_movieTimer {
            movieTimer.invalidate()
            viewer.horos_movieTimer = nil
        }

        if let timer = viewer.horos_timer {
            timer.invalidate()
            viewer.horos_timer = nil
        }

        if let t12BitTimer = viewer.horos_t12BitTimer {
            t12BitTimer.invalidate()
            viewer.horos_t12BitTimer = nil
        }

        // The object is the viewer, which the plugins compare.
        NotificationCenter.default.post(name: NSNotification.Name.OsirixCloseViewer, object: viewer, userInfo: nil)

        // The viewers the notification did not reach, or whose fusion it did
        // not end: this one is released when this pass of the run loop ends.
        ViewerFusion.forget(viewer, among: registry.aliveViewers)

        if ViewerController.horos_SYNCSERIES() {
            let others = NSApp.windows.filter { $0.windowController is ViewerController && $0.windowController !== viewer }.count
            if others <= 1 {
                viewer.syncSeries(viewer)
            }
        }

        viewer.horos_toolbarPanel?.close()
        viewer.horos_toolbarPanel = nil

        viewer.finalizeSeriesViewing()

        // [self autorelease]: the viewer releases the reference it was opened
        // with once this pass of the run loop ends.
        _ = Unmanaged.passUnretained(viewer).autorelease()

        if registry.unregister(viewer) == 0 {
            AppController.setUSETOOLBARPANEL(false)

            for i in 0..<ViewerWindowArranger.maximumScreens {
                AppControllerCAPIThumbnailsListPanel(i)?.window?.orderOut(viewer)
            }

            WindowLayoutManager.shared()?.setCurrentHangingProtocolForModality(nil, description: nil)
        }

        // One window fewer on screen: the others draw their frames again,
        // unless they are all closing.
        ViewerWindowBorder.windowClosed(viewer, remaining: registry.isClosingAllWindows ? [] : registry.displayedViewers)
    }

    /// The end of the closing, after the remaining windows' tiling is
    /// scheduled: the floating series lists let this viewer's list go.
    func finishClosingWindow() {
        guard let viewer else { return }
        if preferences[ViewerPreferences.useFloatingThumbnailsList] {
            viewer.horos_previewMatrix?.renewRows(0, columns: 0)

            for i in 0..<ViewerWindowArranger.maximumScreens {
                AppControllerCAPIThumbnailsListPanel(i)?.thumbnailsListWillClose(viewer.horos_previewMatrixScrollView)
            }
        }

        NSCursor.arrow.set()
    }

    /// Hides the floating thumbnails list panels that show this viewer's list.
    func orderOutThumbnailsListPanelsShowingThisList() {
        guard let viewer, preferences[ViewerPreferences.useFloatingThumbnailsList] else { return }
        for i in 0..<ViewerWindowArranger.maximumScreens {
            if let panel = AppControllerCAPIThumbnailsListPanel(i), panel.thumbnailsView === viewer.horos_previewMatrixScrollView {
                panel.window?.orderOut(viewer)
            }
        }
    }

}

/// An object as %@ prints it: its description, "(null)" for none.
fileprivate func describedObject(_ object: Any?) -> String {
    guard let object else { return "(null)" }
    return (object as AnyObject).description
}

/// @synchronized(object): nothing is locked for nil.
fileprivate func synchronized(_ object: AnyObject?, _ body: () -> Void) {
    guard let object else { return body() }
    objc_sync_enter(object)
    defer { objc_sync_exit(object) }
    body()
}
