//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXImaging
import IsiXPreferences

/// The slab of a reconstruction window and the cameras of its three planes,
/// which are at the start of it.
enum ReconstructionSlab {

    /// `thickness`, in the window's units, in those of the cameras.
    static func inCameraUnits(_ thickness: Float, _ preferences: any PreferenceStore) -> Double {
        return Double(thickness) * Double(preferences[VolumeRenderingPreferences.superSampling])
    }

    /// Moves `camera`, of a slab of `thickness`, to the start of one of
    /// `newThickness` (camera units) with the same middle: along its own
    /// direction, with what it aims at.
    static func keepMiddle(of camera: Camera?, from thickness: Double, to newThickness: Double) {
        guard thickness != newThickness, let camera, let position = camera.position, let aim = camera.focalPoint else { return }
        let start = SIMD3(Double(position.x), Double(position.y), Double(position.z)), end = SIMD3(Double(aim.x), Double(aim.y), Double(aim.z))
        let moved = MPRPlaneRules.slabStart(start, along: end - start, thickness: thickness, becoming: newThickness), movedAim = end + (moved - start)
        camera.position = Point3D.point(withX: Float(moved.x), y: Float(moved.y), z: Float(moved.z))
        camera.focalPoint = Point3D.point(withX: Float(movedAim.x), y: Float(movedAim.y), z: Float(movedAim.z))
    }
}
