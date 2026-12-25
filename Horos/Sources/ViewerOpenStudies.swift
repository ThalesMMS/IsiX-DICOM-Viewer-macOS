//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import IsiXDatabase
import ObjectiveC

/// The studies of the images a 2D viewer shows, one hold of `OpenStudies` for
/// each movie frame, which keep the automatic cleanup from deleting them.
///
/// They follow the lists of images of the viewer, and the 3D windows need none of
/// their own: they close when the viewer lets go of the images they show, or keep
/// them in a `PreviousSeriesHold`, and these holds with them.
@MainActor final class ViewerOpenStudies {
    private static let key = IdentityToken()

    private var holds: [Int: OpenStudies.Hold] = [:]

    /// The holds of `viewer`, by movie frame.
    static func holds(of viewer: ViewerController) -> [Int: OpenStudies.Hold] {
        existing(of: viewer)?.holds ?? [:]
    }

    /// Movie frame `index` of `viewer` shows `files`, or nothing any more.
    static func show(_ files: (some Sequence)?, at index: Int, in viewer: ViewerController) {
        guard let files else {
            existing(of: viewer)?.holds[index] = nil
            return
        }
        // The images come series by series: the study is asked for when the series changes.
        var studies: Set<String> = [], last: DicomSeries?
        for case let image as DicomImage in files {
            guard let series = image.series, series !== last else { continue }
            last = series
            if let study = series.study?.studyInstanceUID as String? { studies.insert(study) }
        }
        let shown = existing(of: viewer) ?? ViewerOpenStudies()
        shown.holds[index] = OpenStudies.shared.hold(studies)
        objc_setAssociatedObject(viewer, key.key, shown, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private static func existing(of viewer: ViewerController) -> ViewerOpenStudies? {
        objc_getAssociatedObject(viewer, key.key) as? ViewerOpenStudies
    }
}
