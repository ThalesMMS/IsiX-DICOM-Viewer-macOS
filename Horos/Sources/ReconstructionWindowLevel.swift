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
import IsiXImaging
import IsiXPreferences

/// A plane of the 3D MPR or of the curved MPR and its two windows: its own,
/// which shows the projection resliced for it, and its camera's, which goes to
/// the hidden 3D view and from there to the 16-bit DICOM export and, in volume
/// rendering, to the volume.
@MainActor
protocol ReconstructionWindowedPlane: AnyObject {
    var camera: Camera! { get }
    var vrView: (NSView & HorosMPRVRViewMessages)! { get }
    var curWL: Float { get }
    var curWW: Float { get }
    func setWLWW(_ wl: Float, _ ww: Float)
    func restoreCamera()
    func updateViewMPR()
}

extension MPRDCMView: ReconstructionWindowedPlane {}
extension CPRMPRDCMView: ReconstructionWindowedPlane {}

// The hot keys of the window levels. In volume rendering the key gives its
// window to the volume, as the menu does, and not to the finished picture the
// plane shows; in the projections the view windows its image, and the key's
// event hands the window on to the other planes.
extension MPRDCMView {
    public override dynamic func actionForHotKey(_ hotKey: NSString!) -> Bool {
        guard let window = horosMPRWindowController, window.clippingRangeMode == 0,
              let name = ReconstructionWindowLevel.name(ofHotKey: hotKey) else { return super.actionForHotKey(hotKey) }
        window.applyWindow(named: name)
        announceWindowLevelPreset(name, from: self)
        return true
    }
}

extension CPRMPRDCMView {
    public override dynamic func actionForHotKey(_ hotKey: NSString!) -> Bool {
        guard let window = windowControllerIvar, window.clippingRangeMode == 0,
              let name = ReconstructionWindowLevel.name(ofHotKey: hotKey) else { return super.actionForHotKey(hotKey) }
        window.applyWindow(named: name)
        announceWindowLevelPreset(name, from: self)
        return true
    }
}

/// The window level of the three planes of a 3D MPR or curved MPR window.
///
/// The WL/WW menu gave its window to the planes alone, and a 16-bit export
/// wrote the one their cameras still had, of before the choice. In volume
/// rendering it windowed the finished pictures, which turned grey, and any key
/// typed in a plane gave the 128/256 they are shown at to the volume.
@MainActor
enum ReconstructionWindowLevel {

    /// Whether a name of the menu is a stored preset, which a choice with Shift deletes.
    static func isPreset(_ name: String?) -> Bool {
        name != NSLocalizedString("Default WL & WW", comment: "") && name != NSLocalizedString("Full dynamic", comment: "")
    }

    /// The level and the width of a name of the menu, for the series that
    /// begins with `first`; 0 and 0 for an automatic window.
    static func window(named name: String?, of first: DCMPix?, in store: any PreferenceStore) -> (level: Float, width: Float) {
        if name == NSLocalizedString("Default WL & WW", comment: "") { return (first?.savedWL ?? 0, first?.savedWW ?? 0) }
        guard isPreset(name) else { return (0, 0) }
        let preset = ReconstructionPreferences.preset(name, of: ImagePresetPreferences.windowLevelPresets, in: store)
        return (Float(preset?.level ?? 0), Float(preset?.width ?? 0))
    }

    /// Gives the picture of a plane the window of the file that the menu's Default WL & WW gives, that of `first`:
    /// the hot key of the default and the name of a window on screen read it from the picture.
    static func giveDefaultWindow(of first: DCMPix?, to picture: DCMPix?) {
        picture?.savedWL = first?.savedWL ?? 0
        picture?.savedWW = first?.savedWW ?? 0
    }

    /// The name in the menu of the window level a hot key gives; nil for a key of anything else, or of a preset there is not.
    static func name(ofHotKey hotKey: NSString?) -> String? {
        guard let hotKey, let action = DCMView.hotKeyMap?.action(forTyped: hotKey as String),
              let command = ViewerKeyCommand.HotKey(action: action) else { return nil }
        switch command {
        case .defaultWindowLevel: return NSLocalizedString("Default WL & WW", comment: "")
        case .fullDynamic: return NSLocalizedString("Full dynamic", comment: "")
        case .windowLevelPreset(let index):
            guard let preset = DCMViewSettings.windowLevelPresets().hotKeyPreset(index), preset.window != nil else { return nil }
            return preset.name
        default: return nil
        }
    }

    /// Gives `window` to what `planes` show: to each projection, or, in volume
    /// rendering, to the volume, which draws the three again. The pictures it
    /// gives stay at the window that shows them as they are.
    static func apply(_ window: (level: Float, width: Float), inVolumeRendering: Bool, to planes: [(any ReconstructionWindowedPlane)?]) {
        guard inVolumeRendering else { return show(level: window.level, width: window.width, in: planes) }
        guard let volume = planes.compactMap({ $0?.vrView }).first else { return }
        volume.setWLWW(window.level, window.width)
        // Every camera has it before a plane is drawn: the planes share the
        // view, and each gives it its own.
        giveToCameras(of: planes, inVolumeRendering: true)
        for case let plane? in planes {
            plane.restoreCamera()
            plane.camera?.forceUpdate = true
            plane.updateViewMPR()
        }
    }

    /// Gives the cameras of `planes` the window of what they show: each its
    /// projection's or, in volume rendering, the one of the volume they share,
    /// an automatic one as the volume took it.
    static func giveToCameras(of planes: [(any ReconstructionWindowedPlane)?], inVolumeRendering: Bool) {
        guard inVolumeRendering else { return giveToCameras(of: planes) }
        guard let volume = planes.compactMap({ $0?.vrView }).first else { return }
        var level: Float = 0, width: Float = 0
        volume.getWLWW(&level, &width)
        for case let plane? in planes {
            plane.camera?.wl = level
            plane.camera?.ww = width
        }
    }

    /// Shows the projections of `planes` at a level and a width; 0 and 0 ask
    /// each for an automatic window, its own.
    static func show(level: Float, width: Float, in planes: [(any ReconstructionWindowedPlane)?]) {
        for plane in planes { plane?.setWLWW(level, width) }
        giveToCameras(of: planes)
    }

    /// Gives the window each plane shows its projection at to its camera. Not
    /// in volume rendering, where a plane is a finished picture and the window
    /// of its camera is the volume's.
    static func giveToCameras(of planes: [(any ReconstructionWindowedPlane)?]) {
        for case let plane? in planes {
            plane.camera?.wl = plane.curWL
            plane.camera?.ww = plane.curWW
        }
    }
}
