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

/// The geometry of the data set: the resampling ratio, the computed slice interval flag, the gantry tilt, the orientation vector and the original orientation, and the orientation tool.
final class ViewerGeometryState: @unchecked Sendable {
    /// The slices a change of plane made of a series read from its files,
    /// while the viewer shows them: Revert Series can then read the files
    /// again and change the plane again.
    weak var planeChangedSeries: AnyObject?
    /// The images the slices of a change of plane were made of.
    let planeChangeOriginals = PlaneChangeOriginals()
    /// Where the images stand along the normal of their slices, for the scale of the thick slab.
    let slabPositions = SlabPositions()
    /// The time points whose key images alone the viewer shows.
    let keyImagePhases = KeyImagePhases()
    /// The slab's thickness the user asked for, in millimetres, kept from a
    /// change of plane to the next so that going back gives the same slab;
    /// nil once the user picks another thickness.
    var slabRequestMillimetres: Double?
}

/// The images of each time point that the slices made by a change of plane
/// come from, while the viewer shows these slices: the viewer's list of images
/// then has the first one for every slice. What makes other slices of these (a
/// further change of plane, a sort, a resampling, a copy of the viewer) keeps them.
final class PlaneChangeOriginals {
    /// How the viewer showed the series of the files when it left their plane.
    struct FilesView {
        /// The orientation tool of the files' slices.
        let plane: Int32
        /// The image on screen, and its place among them: the frames of a file can be one image.
        let image: NSObject?, index: Int
        let scale: Float, origin: NSPoint
    }

    private weak var slices: AnyObject?
    private var images: [[NSObject]] = []
    private var filesView: FilesView?

    /// `images` are what `slices`, the slices of the first time point, were
    /// made of; nil when they are those of the files. `filesView` only when
    /// changes of plane alone made them: any other change is not in the files.
    func keep(_ images: [[NSObject]]?, of slices: AnyObject?, filesView: FilesView? = nil) {
        self.images = images ?? []
        self.filesView = images == nil ? nil : filesView
        self.slices = images == nil ? nil : slices
    }

    /// Nil when no change of plane made `slices`.
    func images(of slices: AnyObject?) -> [[NSObject]]? {
        guard let slices, slices === self.slices else { return nil }
        return images
    }

    /// Nil when something else than changes of plane made `slices`.
    func filesView(of slices: AnyObject?) -> FilesView? {
        images(of: slices) == nil ? nil : filesView
    }
}

extension ViewerController {
    var horos_resampleRatio: Float {
        get { _resampleRatio }
        set { _resampleRatio = newValue }
    }
    var horos_computeInterval: Bool {
        get { _computeInterval }
        set { _computeInterval = newValue }
    }
    var horos_titledGantry: Bool {
        get { _titledGantry }
        set { _titledGantry = newValue }
    }
    var horos_titledGantryDegrees: Float {
        get { _titledGantryDegrees }
        set { _titledGantryDegrees = newValue }
    }
    var horos_orientationVector: Int16 {
        get { _orientationVector }
        set { _orientationVector = newValue }
    }
    var horos_originalOrientation: Int16 {
        get { _originalOrientation }
        set { _originalOrientation = newValue }
    }
    var horos_currentOrientationTool: Int16 {
        get { _currentOrientationTool }
        set { _currentOrientationTool = newValue }
    }
}
