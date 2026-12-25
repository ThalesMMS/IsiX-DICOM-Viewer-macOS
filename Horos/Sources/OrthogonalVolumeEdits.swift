//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Cocoa

/// The rows of an orthogonal MPR window whose volume was edited since they
/// were last resliced.
///
/// A fill, a filter or an inversion in the 2D viewer, scissors and the bone
/// removal write into the pixels the rows cut, and OsirixUpdateVolumeData tells
/// of it by the list of the 2D viewer. What a row keeps of the former pixels is
/// dropped at once, and the rows are resliced in the next turn of the run loop,
/// once for all the edits told until then.
@MainActor final class OrthogonalVolumeEdits {
    private var edited: [OrthogonalMPRController] = []

    /// `note` tells of an edit: `reslice` is given the `rows` that cut the list
    /// it names, for the time they show. A window that shows nothing yet will
    /// open on the new pixels.
    func take(_ note: Notification, rows: [(row: OrthogonalMPRController?, list: AnyObject?)],
              reslice: @escaping @MainActor @Sendable ([OrthogonalMPRController]) -> Void) {
        guard let list = note.object as AnyObject? else { return }
        let isPending = !edited.isEmpty
        for case let (row?, images?) in rows where images === list && row.originalView()?.pixList() != nil {
            row.forgetFormerPixels(editedIn: images as? [DCMPix] ?? [])
            if !edited.contains(where: { $0 === row }) { edited.append(row) }
        }
        guard !isPending, !edited.isEmpty else { return }
        onMainRunLoop { [self] in
            let rows = edited
            edited = []
            reslice(rows)
        }
    }
}

extension OrthogonalMPRViewer {
    @objc(volumeDataChanged:)
    func volumeDataChanged(_ note: Notification) {
        volumeEdits.take(note, rows: [(controller, viewer()?.pixList(Int(curMovieIndex())))]) { [weak self] rows in
            guard let self, !self.horos_windowWillClose else { return }
            rows.forEach { $0.refreshViews() }
        }
    }
}

extension OrthogonalMPRPETCTViewer {
    @objc(volumeDataChanged:)
    func volumeDataChanged(_ note: Notification) {
        let time = Int(curMovieIndex())
        volumeEdits.take(note, rows: [(CTController, viewer()?.pixList(time)), (PETController, blendingViewerController?.pixList(time))]) { [weak self] rows in
            guard let self, !self.horos_windowWillClose else { return }
            rows.forEach { $0.refreshViews() }
            // The fused row reslices nothing: it shows the images of the two others.
            self.PETCTController?.refreshViews()
        }
    }
}
