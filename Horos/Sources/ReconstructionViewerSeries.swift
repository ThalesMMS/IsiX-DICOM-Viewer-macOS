//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// A field of the former class that was assigned, not retained.
struct Unretained<T: AnyObject> {
    unowned(unsafe) var object: T?
}

// The 3D MPR and the curved MPR keep the series of the 2D viewer that opened
// them without retaining it: the images, the files and the volume of every
// time point, and the first image. The viewer owns them and frees them as it
// is released, or as it shows another series once the reconstruction's window
// has closed, while the controller may live on. Cleared, the fields answer nil
// to whoever asks the controller for them afterwards, instead of freed memory.
// They stay unretained: retaining them would keep the volume alive as long as
// the controller.

extension MPRController {
    /// Forgets the 2D viewer's series, as the viewer is released or the window closes.
    func forgetViewerSeries() {
        for index in pixListStorage.indices {
            pixListStorage[index].object = nil
            filesListStorage[index].object = nil
            volumeDataStorage[index].object = nil
        }
        _originalPix = nil
        fileListOfOlderSDK = nil
    }

    /// Forgets the fused viewer and its series in the fields of the former interface.
    func forgetFusedSeries() {
        blendingControllerOfOlderSDK = nil
        blendingPixListOfOlderSDK = nil
        blendingVolumeDataOfOlderSDK = nil
    }
}

extension CPRController {
    /// Forgets the 2D viewer's series, as the viewer is released or the window closes.
    func forgetViewerSeries() {
        for index in pixListStorage.indices {
            pixListStorage[index].object = nil
            filesListStorage[index].object = nil
            volumeDataStorage[index].object = nil
        }
        _originalPix = nil
    }
}
