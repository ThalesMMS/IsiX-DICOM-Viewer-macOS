//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXPreferences

/// The ROIs drawn on images that were computed from a series: another plane, a
/// resampling, the times of a 4D series in either. They are in the geometry of
/// no file of the study, so the database does not keep them (ViewerROIArchives),
/// and they went without a word with the window, its series or its plane. The
/// user is asked first, once for everything one command closes, and can stay.
@MainActor enum ViewerUnstoredROIs {

    /// A command already asked about what it does now.
    private static var isAccepted = false

    /// Whether `viewers` may leave the images they show: nothing on them is
    /// lost, or the user accepts it. For a change of plane the brushes are not
    /// counted: BrushReslice carries them to the new slices.
    static func allowsLeaving(_ viewers: [ViewerController], changingPlane: Bool = false) -> Bool {
        if isAccepted { return true }
        let count = viewers.reduce(0) { $0 + Self.count(in: $1, changingPlane: changingPlane) }
        if count == 0 { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("The ROIs drawn on these images will not be saved.", comment: "Before a viewer that shows another plane of a series, or resampled images, closes or changes")
        alert.informativeText = String(format: NSLocalizedString("%ld ROI(s) were drawn on images computed from a series, such as another plane or a resampling, which are in no file of the study. If you continue, they are lost.",
                                                                 comment: "Before a viewer that shows another plane of a series, or resampled images, closes or changes"), count)
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Continue", comment: ""))
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Runs `change`, whose loss was accepted, without asking again.
    static func leavingAsAccepted(_ change: () -> Void) {
        let former = isAccepted
        isAccepted = true
        defer { isAccepted = former }
        change()
    }

    /// The ROIs of `viewer` that go with its images. Not the marks of a
    /// presentation state, nor the lengths across slices, which are saved with
    /// the image they were drawn from, nor what the images were given of what
    /// the files have: untouched copies, and brushes as BrushReslice made them.
    /// None when the ROIs are not saved by preference: the user knows it.
    static func count(in viewer: ViewerController, changingPlane: Bool) -> Int {
        guard viewer.sessionGraph.preferences[ROINameCatalog.savesROIs] else { return 0 }
        // One on every image is one ROI.
        var drawn: Set<ObjectIdentifier> = []
        var hasBrushes = false
        for movie in 0..<max(Int(viewer.horos_maxMovieIndex), 0) {
            let slices = viewer.horos_pixArray(movie)
            for (index, rois) in (viewer.horos_roiList(at: movie) ?? []).enumerated() where index < slices.count && slices[index].generated {
                for case let roi as ROI in rois as? [Any] ?? [] {
                    if roi is HorosVolumeLengthROI || roi.isPresentationAnnotation || ViewerROIAutosave.isUntouchedCopy(roi, in: viewer) { continue }
                    if roi.type == .tPlain { hasBrushes = true } else { drawn.insert(ObjectIdentifier(roi)) }
                }
            }
        }
        return drawn.count + (hasBrushes && !changingPlane ? BrushReslice.unstoredCount(in: viewer) : 0)
    }
}
