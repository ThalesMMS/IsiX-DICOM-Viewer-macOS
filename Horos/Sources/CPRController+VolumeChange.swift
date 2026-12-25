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

extension CPRController {
    /// The voxels of the series were written in place (a conversion to SUV, a
    /// normalization, a filter, a fill). Those of the time shown are what the
    /// curved view, the three sections and the Stenosis tool read: all of them
    /// start again, together, where they are. The views do not observe the
    /// change, which is told of every series. The three planes are pictures of
    /// the voxels too, which their ROIs measure. They are made again once every
    /// time that changed is told, after the hidden renderer took the new range
    /// of the values.
    /// `maxMovieIndex` is the last time here, 0 for a series of one, not the
    /// number of times it is in the volume rendering window.
    @objc func volumeValuesChanged(_ note: Notification) {
        guard !horos_windowWillClose, let changed = note.object as AnyObject?,
              (0...Int(maxMovieIndex)).contains(where: { pixListStorage[$0].object === changed }) else { return }
        if pixListStorage[Int(curMovieIndex)].object === changed { reformVolumeShown() }
        if planesAwaited { return }
        planesAwaited = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.planesAwaited = false
            if self.horos_windowWillClose { return }
            // It can be told of another time after this window.
            self.hiddenVRController?.volumeValuesChanged(readsVolume: false)
            for view in [self.mprView1, self.mprView2, self.mprView3] {
                view?.restoreCamera()
                view?.camera?.forceUpdate = true
                view?.updateViewMPR()
            }
        }
    }
}
