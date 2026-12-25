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

import Cocoa
import IsiXImaging
import IsiXDICOMFile
import IsiXPreferences

// The series a DCMView shows and the image on screen: the lists of pixels,
// files and ROIs it is given, the index that picks the image, and what follows
// the choice (the image's ROIs, its window, its presentation state, the age
// shown). The rules that need neither the view nor AppKit are IsiXImaging's
// SeriesDisplay.

extension DCMView {

    // MARK: - The image shown

    /// The image at the index, clamped to the series, with the window, zoom and
    /// pan of the image or the series reset; -1 or no series clears the view.
    @objc(setIndexWithReset::)
    public dynamic func setIndexWithReset(_ index: Int, _ sizeToFit: Bool) {
        if let dcmPixList = self.horos_dcmPixList, index >= 0, dcmPixList.count > 0,
           let curDCM = dcmPixList.object(at: Int(Int16(clamping: SeriesDisplay.clampedIndex(index, count: dcmPixList.count)))) as? DCMPix { // an entry that is not an image shows none
            self.window?.acceptsMouseMovedEvents = true

            self.horos_curROI = nil

            self.stackNavigation.current = SeriesDisplay.clampedIndex(index, count: dcmPixList.count)

            self.curDCM = curDCM

            self.horos_curRoiList = self.listedROIs()

            for case let r as ROI in self.horos_curRoiList {
                r.curView = self
                r.recompute()
                // Unselect previous ROIs
                r.roImode = Int(ROI_sleep)
            }

            var state = self.windowLevelState
            state.mirror(level: curDCM.wl, width: curDCM.ww, suvConverted: curDCM.suvConverted) { self.windowSUVFactor() }
            self.windowLevelState = state

            self.viewport.origin.x = 0
            self.viewport.origin.y = 0
            self.viewport.scale = 1

            // get Presentation State info from series Object
            self.updatePresentationStateFromSeries()

            curDCM.checkImageAvailble(self.windowLevelState.width, self.windowLevelState.level)

            if sizeToFit && self.is2DViewer() == false {
                self.scaleToFit()
            }

            self.loadTextures()
            self.needsDisplay = true

            self.updateYearOld()

            if self.is2DViewer() { ViewerThickSlab.imageChanged(in: self) }
        } else {
            self.curDCM = nil
            self.stackNavigation.current = -1
            self.horos_curRoiList = nil
            self.horos_curROI = nil
            self.loadTextures()
        }
    }

    /// The pixels, files and ROI lists of a series. A new pixel list cancels a
    /// pending length and the slab scroll's remainder, and decides whether the
    /// series is a volume; with reset, the first image is shown and the series'
    /// presentation state restored.
    @objc(setPixels:files:rois:firstImage:level:reset:)
    public dynamic func setPixels(_ pixels: NSMutableArray!, files: NSArray!, rois: NSMutableArray!, firstImage: Int, level: CChar, reset: Bool) {
        self.horosDiscardScrollPreview()
        self.planarHostState.lensRenderer = nil

        // The caller's array itself, not a bridged copy: the view lists the
        // files the viewer lists, as the instance variable did.
        inputLogException(HorosObjCException.caught {
            if self.is2DViewer() {
                let preferences = PreferencesSource.process.preferences
                self.horos_currentToolRight = ToolMode(rawValue: Int16(truncatingIfNeeded: preferences[ViewerPreferences.defaultRightTool])) ?? .tWL

                if preferences[ViewerPreferences.restoresLeftMouseTool] {
                    self.horos_currentTool = ToolMode(rawValue: Int16(truncatingIfNeeded: preferences[ViewerPreferences.defaultLeftTool])) ?? .tWL
                }
            }

            self.curDCM = nil

            self.horos_volumicData = -1

            self.horos_cleanedOutDcmPixArray = nil
            self.horos_syncPlanes = nil

            if self.horos_dcmPixList !== pixels {
                if let viewer = self.windowController() as? ViewerController, viewer.imageView() === self {
                    viewer.imageViewsState.mammographyCAD.changingSeries(to: (files?.firstObject as? DicomImage)?.series)
                }
                self.cancelLengthPlacement()
                self.stackNavigation.forgetSlabScroll()
                self.horos_dcmPixList = pixels

                self.horos_volumicSeries = true

                if let files, files.count > 0 {
                    let sopClassUID = (files.object(at: 0) as? DicomImage)?.series?.seriesSOPClassUID
                    if !(DICOMSOPClass.isImageStorage(sopClassUID) || DICOMSOPClass.isRadiotherapy(sopClassUID)
                         || DICOMSOPClass.isStructuredReport(sopClassUID) || sopClassUID == nil) {
                        NSLog("*** DCMView ! ****** It's not a DICOM image ? SOP Class UID: %@", sopClassUID ?? "")
                    }
                }

                if self.horos_stringID != "previewDatabase" {
                    let list = self.horos_dcmPixList
                    let first = list?.firstObject as? DCMPix, last = list?.lastObject as? DCMPix
                    self.horos_volumicSeries = SeriesDisplay.isVolume(count: list?.count ?? 0,
                                                                      firstSliceLocation: first?.sliceLocation ?? 0,
                                                                      lastSliceLocation: last?.sliceLocation ?? 0)
                }
            }

            if self.horos_dcmFilesList !== files {
                self.horos_dcmFilesList = files
            }

            self.horos_flippedData = false

            if self.horos_dcmRoiList !== rois {
                self.horos_dcmRoiList = rois
            }

            self.horos_listType = level

            if self.horos_dcmPixList != nil {
                if reset {
                    self.setIndexWithReset(firstImage, true)
                    self.updatePresentationStateFromSeries()
                }
            }

            self.needsDisplay = true
        }, "-[DCMView setPixels:files:rois:firstImage:level:reset:]")
    }

    @objc(setDCM::::::)
    public dynamic func setDCM(_ c: NSMutableArray!, _ d: NSArray!, _ e: NSMutableArray!, _ firstImage: Int, _ type: CChar, _ reset: Bool) {
        self.setPixels(c, files: d, rois: e, firstImage: firstImage, level: type, reset: reset)
    }

    /// The image at the index, clamped to the series: its ROIs, its window
    /// (that of the view, unless the series keeps each image's own), the age
    /// shown, the mouse values, the tiles.
    @objc(setIndex:)
    public dynamic func setIndex(_ index: Int) {
        inputLogException(HorosObjCException.caught {
            let carried = ViewROIEditing.stopEditing(self, beforeShowing: index)

            self.window?.acceptsMouseMovedEvents = true

            if let dcmPixList = self.horos_dcmPixList, index > -1, dcmPixList.count > 0,
               let pix = dcmPixList.object(at: Int(Int16(clamping: SeriesDisplay.clampedIndex(index, count: dcmPixList.count)))) as? DCMPix {
                let firstPath = ((self.horos_dcmFilesList?.firstObject as? DicomImage)?.completePath() as NSString?)?.lastPathComponent
                self.horos_noScale = firstPath == "Empty.tif"

                self.stackNavigation.current = SeriesDisplay.clampedIndex(index, count: dcmPixList.count)

                // The former image is released after the new one is loaded, which
                // keeps the cached group of a multi-frame image.
                let formerPix = self.curDCM
                self.curDCM = pix
                pix.checkLoad()

                withExtendedLifetime(formerPix) {}

                self.horos_curRoiList = self.listedROIs()

                var keepIt = false
                for case let r as ROI in self.horos_curRoiList {
                    r.curView = self
                    r.recompute()
                    if self.horos_curROI === r { keepIt = true }
                }

                ViewROIEditing.settleCurrentROI(self, kept: keepIt, carried: carried)

                var done = false

                if self.is2DViewer() {
                    if self.horos_curImage >= 0 && self.horos_COPYSETTINGSINSERIES == false {
                        self.applyWindowLevelOfImage()

                        self.updatePresentationState(fromSeriesOnlyImageLevel: true)

                        done = true
                    }

                    ViewerThickSlab.imageChanged(in: self)
                }

                if done == false {
                    self.applyWindowLevelOfImage()
                }

                self.loadTextures()

                self.updateYearOld()

                NotificationCenter.default.post(name: .OsirixDCMViewIndexChanged, object: self)
            } else {
                self.curDCM = nil
                self.stackNavigation.current = -1
                self.horos_curRoiList = nil
                self.horos_curROI = nil
                self.loadTextures()
            }

            self.mouseMovedEvent(NSApplication.shared.currentEvent)

            self.updateTilingViews()
        }, "-[DCMView setIndex:]")
        // Outside the guard: what an image change calls (a ROI, an observer of its notification) can raise, and the
        // view went on showing the former image, every image a player stepped to, until something else displayed it.
        self.needsDisplay = true
    }

    /// The view's window applied to the new image when it differs from the
    /// image's own or the image has one to apply; else the image is only made
    /// available with it.
    private func applyWindowLevelOfImage() {
        guard let curDCM = self.curDCM else { return }
        let window = self.windowLevelState
        if window.width != curDCM.ww || window.level != curDCM.wl || curDCM.updateToApply() == true {
            self.reapplyWindowLevel()
        } else {
            curDCM.checkImageAvailble(window.width, window.level)
        }
    }

    /// The ROIs of the image shown: its entry in the series' list, or a list of
    /// its own when the series has none, or one shorter than the pixels (a
    /// plugin's, set or changed in place), which read past its end raises.
    private func listedROIs() -> NSMutableArray {
        let rois = self.horos_dcmRoiList, listed = SeriesDisplay.listedIndex(Int(self.horos_curImage), count: rois?.count ?? 0)
        return (listed.flatMap { rois?.object(at: $0) } as? NSMutableArray) ?? NSMutableArray(capacity: 0)
    }

    /// -mouseMoved: sent with the current event, which may be nil, as the
    /// Objective-C sent it.
    private func mouseMovedEvent(_ event: NSEvent?) {
        let send = unsafeBitCast(self.method(for: #selector(NSResponder.mouseMoved(with:))),
                                 to: (@convention(c) (AnyObject, Selector, NSEvent?) -> Void).self)
        send(self, #selector(NSResponder.mouseMoved(with:)), event)
    }

    /// The patient's age shown with the image, and at acquisition when different.
    private func updateYearOld() {
        // Fewer files than pixels (a file listed once for its frames): the first, of the same study.
        let files = self.horos_dcmFilesList, listed = SeriesDisplay.listedIndex(Int(self.horos_curImage), count: files?.count ?? 0)
        let study = ((listed.flatMap { files?.object(at: $0) } ?? files?.firstObject) as? DicomImage)?.series?.study
        let now = study?.yearOld()
        let acquisition = study?.yearOldAcquisition()
        self.yearOld = SeriesDisplay.ageText(now: now, atAcquisition: acquisition)
    }

    // MARK: - Notifications

    /// Another view shows a 3D point on this series: its image, and the mark.
    @objc(Display3DPoint:)
    public dynamic func display3DPoint(_ note: NSNotification!) {
        if self.horos_stringID == nil {
            let v = note?.object as AnyObject?

            if v === self.horos_dcmPixList {
                let userInfo = note?.userInfo
                let x = DCMViewSettings.intValue(userInfo?["x"])
                let y = DCMViewSettings.intValue(userInfo?["y"])
                let z = DCMViewSettings.intValue(userInfo?["z"])
                self.horos_display2DPoint.x = CGFloat(x)
                self.horos_display2DPoint.y = CGFloat(y)
                self.horos_display2DPointIndex = z

                self.setIndex(Int(truncatingIfNeeded: z))

                self.sendSyncMessage(0)
                self.needsDisplay = true
            }
        }
    }

    /// A tile of the same mosaic changed its image: this one takes its window,
    /// zoom and pan.
    @objc(updateCurrentImage:)
    public dynamic func updateCurrentImage(_ note: NSNotification!) {
        if self.horos_stringID == nil {
            let otherView = note?.object as? NSView
            let sameSuperview = otherView?.superview?.isEqual(self.superview) ?? false
            let notSelf = !(otherView?.isEqual(self) ?? false)

            if sameSuperview && notSelf {
                self.setImageParamatersFrom(otherView as? DCMView)
            }
        }
    }

    // MARK: - 12-bit LUT

    @objc(setIsLUT12Bit:)
    public dynamic func setIsLUT12Bit(_ boo: Bool) {
        for case let pix as DCMPix in (self.horos_dcmPixList ?? NSMutableArray()) {
            pix.isLUT12Bit = boo
        }
    }

    /// Whether every image of the series has its 12-bit LUT on.
    @objc(isLUT12Bit)
    public dynamic func isLUT12Bit() -> Bool {
        var is12Bit = true
        for case let pix as DCMPix in (self.horos_dcmPixList ?? NSMutableArray()) {
            is12Bit = is12Bit && pix.isLUT12Bit
        }
        return is12Bit
    }
}
