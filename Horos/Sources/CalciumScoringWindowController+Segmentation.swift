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
import IsiXROI

// The region growing of the calcium scoring window: a click grows a ROI between
// the lower and upper thresholds from the seed, on the current image, through
// ITKSegmentation3D. Only a confirmed result can replace a scored lesion.
extension CalciumScoringWindowController {

    /// The name of the ROI a preview grows.
    static var previewName: String { NSLocalizedString("Segmentation Preview", comment: "") }

    @IBAction @objc(preview:)
    func preview(_ sender: Any!) {
        computeROIs(withName: Self.previewName, addROIs: false)
    }

    @IBAction @objc(compute:)
    func compute(_ sender: Any!) {
        computeROIs(withName: roiName, addROIs: true)
    }

    /// Takes the previews off every image and time point, by their name and
    /// the mark this window gives its masks: an undo or a redo puts a copy in
    /// place of the one it grew.
    func discardPreview() {
        guard let viewer else { return }
        let name = Self.previewName, lesions: NSMutableSet = rois
        let isPreview: (ROI) -> Bool = {
            $0.type == .tPlain && $0.displayCalciumScoring && !$0.locked && $0.name == name && !lesions.contains($0)
        }
        let timePoints = (0..<Int(viewer.horos_maxMovieIndex)).filter { timePoint in
            ViewerROISlices(viewer, movie: timePoint)?.all.contains { $0.contains(where: isPreview) } ?? false
        }
        guard !timePoints.isEmpty else { return }
        viewer.imageView()?.stopROIEditingForce(true)
        for timePoint in timePoints {
            ViewerROIEdits.remove(from: viewer, movie: timePoint, matching: isPreview)
        }
        viewer.imageView()?.needsDisplay = true
    }

    /// Grows one mask from the seed and either previews or scores that mask.
    @objc(computeROIsWithName:addROIs:)
    func computeROIs(withName name: String!, addROIs: Bool) {
        guard let viewer else { return }
        discardPreview()

        if startingPoint.x == 0 && startingPoint.y == 0 {
            return
        }

        if addROIs {
            // A lesion that came in without this window hearing of it, saved
            // on the time point shown among them, is replaced as one of its own.
            readROIs(adding: Int32(viewer.curMovieIndex()))
        }
        defer { if addROIs { updateTotals() } }

        let slice = Int(viewer.imageView()?.curImage ?? 0)

        if let itk = ITKSegmentation3D(viewer.pixList(), viewer.volumePtr(), slice) {
            // A click that marks nothing leaves no undo step, and pushes no other out.
            if addROIs { ViewerUndoQueue.gestureBegan(in: viewer, drawing: nil) }
            defer { if addROIs { ViewerUndoQueue.gestureEnded(in: viewer, drawing: nil) } }
            NSLog("Lower Threshold: %d", lowerThreshold)
            let parametersArray = [NSNumber(value: lowerThreshold), NSNumber(value: upperThreshold)]

            let temporaryName = UUID().uuidString

            itk.regionGrowing3D(viewer,
                                nil,
                                slice,
                                startingPoint,
                                1, // threshold upper and lower limits type
                                parametersArray, // parameter values
                                false, // next four are used for setting pixels
                                0,
                                false,
                                0,
                                ToolMode(rawValue: 0)!, // Brush ROI
                                1,
                                temporaryName,
                                false)

            guard let roi = grownROI(named: temporaryName, in: viewer, committing: addROIs) else { return }
            roi.name = name
            roi.displayCalciumScoring = true
            if addROIs {
                rois.add(roi)
                let vesselNames = Self.defaultVesselNames
                let colour = CalciumScoringColor.color(roiName: Self.vessel(of: roi), leftCoronary: vesselNames[0],
                                                       leftAnteriorDescending: vesselNames[1], leftCircumflex: vesselNames[2],
                                                       rightCoronary: vesselNames[3])
                roi.rgbcolor = RGBColor(red: colour.red, green: colour.green, blue: colour.blue)
            }
        }
    }

    /// The mask just grown, after the lesions it replaces are deleted; nil, and
    /// no mask left, when nothing grew or a locked lesion is in its place.
    private func grownROI(named temporaryName: String, in viewer: ViewerController, committing: Bool) -> ROI? {
        let roiList = viewer.imageView()?.curRoiList as? [ROI] ?? []
        guard let newROI = roiList.last(where: { $0.name == temporaryName }),
              let pix = viewer.imageView()?.curDCM else { return nil }

        let newRoiRect = NSRect(x: CGFloat(newROI.textureUpLeftCornerX), y: CGFloat(newROI.textureUpLeftCornerY),
                                width: CGFloat(newROI.textureWidth), height: CGFloat(newROI.textureHeight))

        var locations: UnsafeMutablePointer<Float>?
        var numberOfValues = 0
        let newRoiValues = pix.getROIValue(&numberOfValues, newROI, &locations)
        defer {
            free(locations)
            free(newRoiValues)
        }

        // From a point under the threshold the mask grown has no pixel.
        guard numberOfValues > 0 else {
            viewer.delete(newROI)
            return nil
        }

        let replacements = CalciumScoringOverlap.replacements(
            among: roiList, committing: committing,
            belongsToScore: { $0 !== newROI && $0.type == .tPlain && rois.contains($0) },
            isLocked: { $0.locked }
        ) { r in
            let roiRect = NSRect(x: CGFloat(r.textureUpLeftCornerX), y: CGFloat(r.textureUpLeftCornerY),
                                 width: CGFloat(r.textureWidth), height: CGFloat(r.textureHeight))

            guard NSIntersectsRect(roiRect, newRoiRect) else { return false }

            var l: UnsafeMutablePointer<Float>?
            var n = 0
            let nRV = pix.getROIValue(&n, r, &l)

            let intersect = CalciumScoringOverlap.intersects(
                values: UnsafeBufferPointer(start: nRV, count: nRV == nil ? 0 : n),
                locations: UnsafeBufferPointer(start: l, count: l == nil ? 0 : n * 2),
                newValues: UnsafeBufferPointer(start: newRoiValues, count: newRoiValues == nil ? 0 : numberOfValues),
                newLocations: UnsafeBufferPointer(start: locations, count: locations == nil ? 0 : numberOfValues * 2))

            free(l)
            free(nRV)

            return intersect
        }

        guard let replacements else {
            viewer.delete(newROI)
            return nil
        }
        for r in replacements {
            viewer.delete(r)
        }

        return newROI
    }

    /// Has the columns of the tables in `view` show a dash for a value that is
    /// not known, on screen and in the report.
    static func showDashes(in view: NSView?) {
        guard let view else { return }
        for column in (view as? NSTableView)?.tableColumns ?? [] {
            ((column.dataCell as? NSCell)?.formatter as? NumberFormatter)?.attributedStringForNotANumber = NSAttributedString(string: "—")
        }
        view.subviews.forEach { showDashes(in: $0) }
    }

    /// Sums the score, mass and volume of each vessel's ROIs, at the lower
    /// threshold, into the table and the totals. A vessel of a lesion that has
    /// no row gets one, so that no lesion is left out of the total. The sums of
    /// a vessel with a lesion on a slice without thickness are not known.
    @objc(updateTotals)
    func updateTotals() {
        let lesions = Dictionary(grouping: rois.allObjects.compactMap { $0 as? ROI }) { Self.vessel(of: $0) }
        lesions.keys.sorted().forEach { addVessel($0) }
        let rows = (vessels as? [NSMutableDictionary]) ?? []
        let rowNames = rows.map { $0.object(forKey: "vesselName") as? String ?? "" }
        let threshold = lowerThreshold

        let result = CalciumScoreTotals.compute(rowNames: rowNames, totalName: NSLocalizedString("Total", comment: "")) { vesselName in
            (lesions[vesselName] ?? []).map { roi in
                roi.calciumThreshold = threshold
                guard roi.calciumSliceThickness != nil else { return .unknown }
                return CalciumScoreSums(score: roi.calciumScore(), mass: roi.calciumMass(), volume: roi.calciumVolume())
            }
        }

        for (row, sums) in zip(rows, result.rows) {
            guard let sums else { continue }
            row.setValue(NSNumber(value: sums.score), forKey: "score")
            row.setValue(NSNumber(value: sums.mass), forKey: "mass")
            row.setValue(NSNumber(value: sums.volume), forKey: "volume")
        }
        if let sums = result.total {
            let total = sums.isKnown ? sums : .zero
            totalCalciumScore = total.score
            totalCalciumMass = total.mass
            totalCalciumVolume = total.volume
        }
    }
}
