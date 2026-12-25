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

// The gantry tilt correction of the 2D viewer's series is implemented in
// Swift: a Swift extension of ViewerController, which stays Objective-C, with
// the same selector (+correctGangtryTilt:). GantryTiltSlices reorients each
// slice onto the plane of its time point's middle slice with ITKTransform, by the
// parameters GantryTiltCorrection of the IsiXImaging module computes, and
// moves it onto that plane.

/// The slices of a tilted series, brought onto the plane of their middle one,
/// on the main actor, where ITKTransform reorients them. A 4D series is
/// corrected whole: every time point on the plane of its slice of the same
/// index, so that the anatomy stays in place as the time points play.
@MainActor struct GantryTiltSlices {

    /// The slices of each time point.
    let phases: [[DCMPix]]

    init(slices: [DCMPix]) { phases = [slices] }
    init(phases: [[DCMPix]]) { self.phases = phases }

    /// Reorients every slice but the middle one of its time point onto its
    /// plane, calling `progress` after each slice, then clears their
    /// intervals. False, with nothing changed in any time point, when the
    /// slices of one do not all have its middle slice's orientation, a slice is
    /// in colour or a slice cannot be reoriented: the new pixels are all made
    /// before any is put in place. The plane is that of slice `modelIndex` for
    /// a stack corrected as another was, whose middle slice may be another by now.
    func correct(onto modelIndex: Int? = nil, progress: () -> Void) -> Bool {
        guard let first = phases.first, phases.allSatisfy({ !$0.isEmpty }) else { return false }
        let index = modelIndex ?? first.count / 2
        let models = phases.map { $0[min(max(index, 0), $0.count - 1)] }

        for (slices, model) in zip(phases, models) {
            let orientation = Self.orientation(of: model)
            for p in slices where !GantryTiltCorrection.hasModelOrientation(Self.orientation(of: p), model: orientation) {
                HorosAlertPanel.runInformational(title: NSLocalizedString("Error!", comment: ""),
                                                 message: NSLocalizedString("These slices have not the same orientation. Gantry Tilt Correction cannot be applied to this dataset.", comment: ""),
                                                 defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                return false
            }
        }

        var made: [(slice: DCMPix, model: DCMPix, pixels: UnsafeMutablePointer<Float>, size: Int)] = []
        defer { for result in made { free(result.pixels) } }
        for (slices, model) in zip(phases, models) {
            let vectorModel = Self.orientation(of: model)
            for p in slices {
                // A colour is known once the pixels are read, and is no value to interpolate.
                if p.fImage != nil, p.isRGB {
                    HorosAlertPanel.runInformational(title: NSLocalizedString("Error!", comment: ""),
                                                     message: NSLocalizedString("Color images cannot be resampled to another orientation.", comment: ""),
                                                     defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                    return false
                }
                if p !== model {
                    var matrix = GantryTiltCorrection.parameters(sensor: Self.orientation(of: p), model: vectorModel,
                                                                 offset: GantryTiltCorrection.frameTranslation(offset: Self.offset(of: p, from: model), model: vectorModel))
                    var size = 0
                    guard let resultBuff = ITKTransform.reorient2Dimage(&matrix, firstObject: model, firstObjectOriginal: p, length: &size) else {
                        HorosAlertPanel.runInformational(title: NSLocalizedString("Error!", comment: ""), message: NSLocalizedString("Not Enough Memory", comment: ""),
                                                         defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                        return false
                    }
                    made.append((p, model, resultBuff, size))
                }
                progress()
            }
        }

        for (p, model, pixels, size) in made {
            memcpy(p.fImage, pixels, size)
            p.pixelsWereEdited()

            // Project the 3D point on the plane : dot product of normal plane vector (vectorModel) and distance between point and plane origin
            let vectorModel = Self.orientation(of: model), offset = Self.offset(of: p, from: model)
            let origin = [model.originX, model.originY, model.originZ]
            var outputOrigin = GantryTiltCorrection.projectedOrigin(modelOrigin: origin, model: vectorModel, offset: offset)
            // The content moved in the plane as the origin did; the overlays go with it, and the ROIs (GantryTiltROIs).
            let shift = GantryTiltCorrection.pixelShift(offset: offset, model: vectorModel, spacingX: p.pixelSpacingX, spacingY: p.pixelSpacingY)
            p.overlayLayer = p.overlayLayer?.moved(x: Int(shift.dx.rounded()), y: Int(shift.dy.rounded()))
            p.gantryTiltShift = CGVector(dx: p.gantryTiltShift.dx + shift.dx, dy: p.gantryTiltShift.dy + shift.dy)
            p.setOriginDouble(&outputOrigin)
        }

        for p in phases.joined() {
            p.sliceInterval = 0
        }
        return true
    }

    private static func orientation(of pix: DCMPix) -> [Double] {
        var vectors = [Double](repeating: 0, count: 9)
        pix.orientationDouble(&vectors)
        return vectors
    }

    private static func offset(of pix: DCMPix, from model: DCMPix) -> [Double] {
        [pix.originX - model.originX, pix.originY - model.originY, pix.originZ - model.originZ]
    }
}

/// The correction of the series a viewer shows, with its progress window.
/// It is a type of its own so that the viewer's class only asks for it.
@MainActor enum ViewerGantryTiltCorrection {

    /// Brings every slice of the viewer's series onto the plane of the middle
    /// slice of its time point, whichever is shown, when they all have its
    /// orientation, with their ROIs, and records the degrees the series was
    /// corrected by.
    static func run(on viewerController: ViewerController) {
        // The 3D windows are given every time point, under one mark.
        let slices = GantryTiltSlices(phases: (0..<viewerController.horos_movieCount).map { viewerController.horos_pixArray($0) })

        let w = viewerController.startWaitProgressWindow(NSLocalizedString("Gantry Tilt Correction", comment: ""), slices.phases.joined().count)

        let rois = GantryTiltROIs(of: viewerController)
        var corrected = false
        let exception = HorosObjCException.caught {
            // The 3D views opened from this viewer say so.
            if slices.correct(progress: { viewerController.waitIncrement(by: w, 1) }) {
                GantryTiltPolicy.setCorrected(degrees: viewerController.horos_titledGantryDegrees, for: viewerController)
                rois.follow()
                corrected = true
            }
        }
        if let exception {
            _N2LogExceptionImpl(exception, false, "+[ViewerController correctGangtryTilt:]")
        }

        viewerController.endWaitWindow(w)

        // The corrected slices are left without their interval, to be worked
        // out again from their new origins. A 3D window made right after the
        // correction found none and took the slice thickness for it.
        if corrected { _ = viewerController.computeInterval() }

        // We modified the view: OsiriX please update the display!
        viewerController.needsDisplayUpdate()
    }
}

public extension ViewerController {

    /// Corrects the gantry tilt of the series `viewerController` shows.
    @objc(correctGangtryTilt:)
    class func correctGangtryTilt(_ viewerController: ViewerController!) {
        ViewerGantryTiltCorrection.run(on: viewerController)
    }
}
