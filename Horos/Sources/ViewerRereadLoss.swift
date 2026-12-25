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

/// What a viewer loses when a command that is not Revert Series reads its
/// images again from their files: the changes that are only in memory.
@MainActor enum ViewerRereadLoss {

    /// Whether an image shown was changed by hand: its pixels (a filter, a fill,
    /// arithmetic), its scale, its place, or what its SUV is computed with. A
    /// conversion to SUV with the values of the file is not one: it is made
    /// again. Nothing is lost in a series that is not read again, one made by
    /// post processing other than a change of plane.
    static func isPossible(in viewer: ViewerController) -> Bool {
        let shown = viewer.horos_pixList(at: 0)
        if viewer.horos_postprocessed, shown == nil || viewer.geometryState.planeChangedSeries !== shown { return false }
        if ViewerStackArrangement(viewer: viewer).hasManualPositions { return true }
        return (0..<viewer.horos_movieCount).contains { time in
            viewer.horos_pixArray(time).contains { $0.hasChangesOnlyInMemory }
        }
    }

    /// The slices of a change of plane are copies of the first one shown before,
    /// and its flips and turns write in them. Each says instead whether what it
    /// was made of had changes, whichever slices these were in.
    static func note(_ hadChanges: Bool, in viewer: ViewerController) {
        for time in 0..<viewer.horos_movieCount {
            for pix in viewer.horos_pixArray(time) { pix.hasEditedPixels = hadChanges }
        }
    }

    /// Whether the command `title` may read the images of `viewer` again: the
    /// user is asked when that loses something.
    static func isAccepted(in viewer: ViewerController, title: String) -> Bool {
        guard isPossible(in: viewer) else { return true }
        let message = NSLocalizedString("The images will be read again from their files. The changes made to them in this window (calibration, SUV corrections, filters, edited pixels) will be lost.",
                                        comment: "Before Use VOI LUT, in a series the user changed")
        return HorosAlertPanel.run(title: title, message: message, defaultButton: NSLocalizedString("Continue", comment: ""),
                                   alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil) == HorosAlertPanel.defaultResponse
    }
}

extension DCMPix {
    fileprivate var hasChangesOnlyInMemory: Bool {
        hasEditedPixels || measurementScaleSource == .manual || movedInPanel != .zero
            || suvEdited || acquisitionTimeIsGiven || injectionTimeIsGiven
    }
}
