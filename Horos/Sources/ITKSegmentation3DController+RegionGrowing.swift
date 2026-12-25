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
import IsiXSegmentation
import IsiXPreferences

// The preview and the computation of the region growing window, through
// ITKSegmentation3D: from the seed, with the chosen algorithm and parameters,
// on the current image or the whole volume, in every time point when the
// growing propagates in 4D. A preview grows the "Segmentation Preview" ROI,
// unless a click grows the named ROI directly; a computation grows the named
// ROI, in the viewer or in a copy of it.
extension ITKSegmentation3DController {

    /// The name of the ROI a preview grows.
    static var previewName: String { NSLocalizedString("Segmentation Preview", comment: "") }

    func discardPreview() {
        guard let preview = currentPreview, let viewer = viewerController else { return }
        currentPreview = nil
        let name = Self.previewName
        for movie in 0 ..< Int(viewer.maxMovieIndex()) {
            ViewerROIEdits.remove(from: viewer, movie: movie) {
                preview.canDiscard($0, locked: $0.locked, name: $0.name, previewName: name)
            }
        }
        viewer.imageView()?.needsDisplay = true
    }

    /// Whether a computation grows in the whole volume.
    var growsWholeVolume: Bool {
        RegionGrowingRules.computeSlice(growingModeTag: growingMode?.selectedCell()?.tag ?? 0, currentImage: 0) == -1
    }

    /// Whether the viewer's series still has the image the seed was clicked on.
    func isStillThere(_ clicked: RegionGrowingClickedImage<DCMPix>) -> Bool {
        clicked.isStill { viewerController?.pixList($0) as? [DCMPix] ?? [] }
    }

    /// The slice the seed was clicked on, when a computation grows in the
    /// whole volume; nil for a seed a plug-in set, and for one image, where a
    /// computation, and so its preview, starts in the image shown. A seed of a
    /// series the viewer no longer shows as it was is forgotten: another click
    /// has to give one.
    private func seedSlice() -> Int? {
        guard let clickedImage, clickedImage.point == seed else { return nil }
        if isStillThere(clickedImage) { return growsWholeVolume ? clickedImage.slice : nil }
        self.clickedImage = nil
        seed = .zero
        for field in [startingPointPixelPosition, startingPointWorldPosition, startingPointValue] { field?.stringValue = "" }
        return nil
    }

    /// The values of the parameter fields, as text.
    private var parameterTexts: [String] {
        guard let params else { return [] }
        return (0 ..< params.numberOfRows).compactMap { params.cell(atRow: $0, column: 0)?.stringValue }
    }

    /// The parameters of `algorithm`, read from its fields as floats.
    private func parametersArray(_ algorithm: RegionGrowingAlgorithm) -> NSMutableArray {
        let parametersArray = NSMutableArray(capacity: algorithm.parameterCount)
        for i in 0 ..< algorithm.parameterCount {
            parametersArray.add(NSNumber(value: params?.cell(atRow: i, column: 0)?.floatValue ?? 0))
        }
        return parametersArray
    }

    /// The ROI type the preference names, as the filter takes it.
    private var growingRegionROIType: ToolMode {
        let raw = processGraph.preferences[VolumeRenderingPreferences.growingRegionROIType]
        return ToolMode(rawValue: ToolMode.RawValue(truncatingIfNeeded: raw))!
    }

    /// The resolution of the slider, as the filter takes it.
    private var growingResolution: Int {
        RegionGrowingRules.roiResolution(sliderMaxValue: roiResolution?.maxValue ?? 0, sliderValue: roiResolution?.intValue ?? 0)
    }

    /// Grows the preview from the seed, when previews are on or a click grows
    /// the ROI directly.
    @IBAction @objc(preview:)
    func preview(_ sender: Any!) {
        let preferences = processGraph.preferences
        preferences.set(RegionGrowingRules.roundedInterval(preferences[VolumeRenderingPreferences.growingRegionInterval]),
                        for: VolumeRenderingPreferences.growingRegionInterval)

        guard let viewer = viewerController else { return }

        discardPreview()

        if !RegionGrowingRules.previews(previewGrowingRegion: preferences[VolumeRenderingPreferences.previewGrowingRegion],
                                        directlyGenerate: preferences[VolumeRenderingPreferences.segmentationDirectlyGenerate]) { return }

        if !RegionGrowingRules.parametersProvided(parameterTexts) {
            return
        }

        let clickedSlice = seedSlice()
        if seed.x == 0 && seed.y == 0 {
            return
        }

        let direct = RegionGrowingRules.growsDirectly(fromViewerClick: (sender as AnyObject?) === viewer,
                                                      growingModeTag: growingMode?.selectedCell()?.tag ?? 0,
                                                      directlyGenerate: preferences[VolumeRenderingPreferences.segmentationDirectlyGenerate])
        let name = direct ? (newNameField?.stringValue ?? "") : Self.previewName
        if direct {
            viewer.add(toUndoQueue: "roi")
        } else {
            currentPreview = RegionGrowingPreview()
        }

        let previousMovieIndex = viewer.curMovieIndex()

        // Asked without correcting the series, which would move the image clicked.
        let volumic = viewer.isDataVolumicIn4D(false, checkEverythingLoaded: true, tryToCorrect: false)
        let slice = RegionGrowingRules.previewSlice(preview3D: preferences[VolumeRenderingPreferences.preview3DGrowingRegion], volumic: volumic,
                                                    currentImage: Int(viewer.imageView()?.curImage ?? 0))

        // The locked brush ROIs the merges leave out, told once.
        var locked: Set<ObjectIdentifier> = []
        for i in 0 ..< Int32(viewer.maxMovieIndex()) {
            if preferences[VolumeRenderingPreferences.growingRegionPropagateIn4D] {
                viewer.setMovieIndex(Int16(truncatingIfNeeded: i))
            }

            if i == Int32(viewer.curMovieIndex()), let itk = ITKSegmentation3D(viewer.pixList(), viewer.volumePtr(), slice) {
                // an array for the parameters
                let algorithm = selectedAlgorithm

                itk.preview = currentPreview
                let left = itk.growRegion(of: viewer,
                                          into: nil,
                                          slice: slice,
                                          from: seed,
                                          clickedSlice: clickedSlice,
                                          algorithm: algorithm.rawValue,
                                          parameters: parametersArray(algorithm) as? [Any],
                                          setIn: pixelsSet?.cell(withTag: 0)?.state == .on,
                                          inValue: pixelsValue?.cell(withTag: 0)?.floatValue ?? 0,
                                          roiType: growingRegionROIType,
                                          roiResolution: growingResolution,
                                          name: name,
                                          // previews never merge existing ROIs
                                          mergeWithExistingROIs: RegionGrowingRules.mergesExistingROIs(
                                           name: name, previewName: Self.previewName,
                                           preference: preferences[VolumeRenderingPreferences.mergeWithExistingROIs]))
                locked.formUnion(left)
            }
        }

        if preferences[VolumeRenderingPreferences.growingRegionPropagateIn4D] {
            viewer.setMovieIndex(previousMovieIndex)
        }
        if !locked.isEmpty { ViewerBrushROIs.tellNotMerged(locked.count) }
    }

    /// Whether `results`, a copy of `viewer`'s series, still has its time
    /// points and slices: a result of one goes to the same place of the other.
    private static func hasSameSlices(_ results: ViewerController, as viewer: ViewerController) -> Bool {
        results.maxMovieIndex() == viewer.maxMovieIndex() && (0 ..< Int(viewer.maxMovieIndex())).allSatisfy { movie in
            let ours = results.pixList(movie) as? [DCMPix] ?? [], theirs = viewer.pixList(movie) as? [DCMPix] ?? []
            return ours.count == theirs.count && ours.first?.pwidth == theirs.first?.pwidth && ours.first?.pheight == theirs.first?.pheight
        }
    }

    /// Grows the named ROI from the seed, in the viewer or in a copy of it
    /// whose computed time points are filled with the outside value, for undo
    /// in the viewer.
    @IBAction @objc(compute:)
    func compute(_ sender: Any!) {
        if !RegionGrowingRules.parametersProvided(parameterTexts) {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Segmentation Error", comment: ""),
                                            message: NSLocalizedString("Please provide a value for each parameter.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }

        let clickedSlice = seedSlice()
        if seed.x == 0 && seed.y == 0 {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Segmentation Error", comment: ""),
                                            message: NSLocalizedString("Select a starting point by clicking in the image.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }

        guard let viewer = viewerController else { return }
        let preferences = processGraph.preferences

        discardPreview()

        viewer.add(toUndoQueue: "roi")

        if let results = resultsViewer, !Self.hasSameSlices(results, as: viewer) { resultsViewer = nil }

        let previousMovieIndex = viewer.curMovieIndex()

        let slice = RegionGrowingRules.computeSlice(growingModeTag: growingMode?.selectedCell()?.tag ?? 0,
                                                    currentImage: Int(viewer.imageView()?.curImage ?? 0))

        // The locked brush ROIs the merges leave out, told once.
        var locked: Set<ObjectIdentifier> = []
        for i in 0 ..< Int32(viewer.maxMovieIndex()) {
            if preferences[VolumeRenderingPreferences.growingRegionPropagateIn4D] {
                viewer.setMovieIndex(Int16(truncatingIfNeeded: i))
            }

            if i == Int32(viewer.curMovieIndex()), let itk = ITKSegmentation3D(viewer.pixList(), viewer.volumePtr(), slice) {
                var v: ViewerController?

                if outputResult?.selectedCell()?.tag == 1 {
                    if resultsViewer == nil {
                        let currentImageIndex = Int(viewer.imageView()?.curImage ?? 0)
                        resultsViewer = duplicateCurrent2DViewerWindow()
                        resultMovies = []
                        viewer.imageView()?.setIndex(currentImageIndex)
                    }

                    // The first result of a time point: fill it with the outside value.
                    let movie = Int(viewer.curMovieIndex())
                    if let resultsViewer, resultMovies.insert(movie).inserted, pixelsSet?.cell(withTag: 1)?.state == .on {
                        let value = pixelsValue?.cell(withTag: 1)?.floatValue ?? 0
                        for case let curPix as DCMPix in resultsViewer.pixList(movie) ?? NSMutableArray() {
                            curPix.fImage?.update(repeating: value, count: curPix.pwidth * curPix.pheight)
                        }
                    }

                    v = resultsViewer
                }

                // an array for the parameters
                let algorithm = selectedAlgorithm

                let left = itk.growRegion(of: viewer,
                                          into: v,
                                          slice: slice,
                                          from: seed,
                                          clickedSlice: clickedSlice,
                                          algorithm: algorithm.rawValue,
                                          parameters: parametersArray(algorithm) as? [Any],
                                          setIn: pixelsSet?.cell(withTag: 0)?.state == .on,
                                          inValue: pixelsValue?.cell(withTag: 0)?.floatValue ?? 0,
                                          roiType: growingRegionROIType,
                                          roiResolution: growingResolution,
                                          name: newNameField?.stringValue ?? "",
                                          mergeWithExistingROIs: preferences[VolumeRenderingPreferences.mergeWithExistingROIs])
                locked.formUnion(left)
            }
        }

        if preferences[VolumeRenderingPreferences.growingRegionPropagateIn4D] {
            viewer.setMovieIndex(previousMovieIndex)
        }

        if outputResult?.selectedCell()?.tag == 1, let results = resultsViewer {
            var wl: Float = 0, ww: Float = 0

            // The time point on screen in the viewer, which holds a result.
            if results.curMovieIndex() != viewer.curMovieIndex() { results.setMovieIndex(viewer.curMovieIndex()) }
            results.needsDisplayUpdate()
            viewer.imageView()?.getWLWW(&wl, &ww)
            results.imageView()?.setWLWW(wl, ww)
        }

        viewer.window?.makeKeyAndOrderFront(self) // For easier undo/redo on ViewerController
        if !locked.isEmpty { ViewerBrushROIs.tellNotMerged(locked.count) }
    }

    /// A new viewer of a copy of the series, the window of the results. It is
    /// -copyViewerWindow's viewer, taken through the method's body: the copy
    /// family's name would make Swift release a viewer that keeps itself.
    @objc(duplicateCurrent2DViewerWindow)
    func duplicateCurrent2DViewerWindow() -> ViewerController? {
        return viewerController?.horosDuplicatedViewerWindow()
    }
}
