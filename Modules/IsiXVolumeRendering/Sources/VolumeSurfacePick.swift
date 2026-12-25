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
import IsiXImaging

/// The voxel under a position of the 3D view: the ray through that position
/// crosses the volume's planes one by one, starting at the camera's side, and
/// stops at the surface that is seen there (the brightest voxel in a maximum
/// intensity projection). What the crop removes is not drawn, and does not
/// stop the ray either.
///
/// The volume has axes of its own - its columns, its rows and its slices, in
/// this order - which are those of the patient only in a supine axial series:
/// every choice here is made along the volume's axes, whose directions in the
/// patient are the series' cosines.
///
/// The arithmetic keeps the types of the view's former code: a float operand
/// of a double expression is widened, and the result stored as a float.
public struct VolumeSurfacePick {

    /// The volume as the view places it.
    public struct Stack: Sendable {
        /// The directions of the volume's axes in the patient: nine floats.
        public var cosines: [Float]
        /// The distance between voxels along each axis, in millimetres.
        public var spacing: [Double]
        /// The voxels along each axis: width, height and number of slices.
        public var size: [Int]
        /// The first voxel's place along the volume's axes, in millimetres.
        public var position: [Double]
        /// Whether the images are listed from the volume's last slice.
        public var flipped: Bool
        /// The crop as the renderer clips its rays (VolumeCropPlanes), in
        /// voxels of the volume, before the images are flipped.
        public var croppingPlanes: [Float]

        public init(cosines: [Float], spacing: [Double], size: [Int], position: [Double], flipped: Bool, croppingPlanes: [Float] = []) {
            self.cosines = cosines
            self.spacing = spacing
            self.size = size
            self.position = position
            self.flipped = flipped
            self.croppingPlanes = croppingPlanes
        }
    }

    /// What a voxel gives the ray: its value and, for volume rendering, the
    /// opacity the transfer function gives it, over a whole voxel.
    public struct Sample: Sendable {
        public var value: Float, opacity: Double

        public init(value: Float, opacity: Double) {
            self.value = value
            self.opacity = opacity
        }
    }

    public struct Hit: Equatable, Sendable {
        /// The column, the row and the image of the voxel.
        public var voxel: [Int]
        /// Where the ray crosses the voxel's plane, in the patient's millimetres.
        public var position: [Float]
        public var value: Float
    }

    public let stack: Stack
    /// The volume's axis whose planes the ray crosses: the closest to the view's.
    public let axis: Int
    /// Whether the ray meets the planes of `axis` from the first to the last.
    public let forward: Bool
    private let start: [Float], end: [Float]

    /// The ray from `start`, on the camera's side, to `end`, beyond the
    /// volume, both in the patient's millimetres, in a view of plane normal
    /// `viewNormal`.
    public init(stack: Stack, viewNormal: [Double], from start: [Float], to end: [Float]) {
        self.stack = stack
        self.start = start
        self.end = end
        axis = Self.axis(cosines: stack.cosines, viewNormal: viewNormal)
        forward = Self.advances(from: start, to: end, along: axis, of: stack)
    }

    static func axis(cosines o: [Float], viewNormal normal: [Double]) -> Int {
        func projected(_ a: Int) -> Double {
            abs((normal[1] * Double(o[a + 1])).addingProduct(normal[0], Double(o[a])).addingProduct(normal[2], Double(o[a + 2])))
        }
        let column = projected(0), row = projected(3), slice = projected(6)
        if column > row && column > slice { return 0 }
        return row > column && row > slice ? 1 : 2
    }

    /// The component of the ray along the volume's axis, not along the
    /// patient's axis of the same number: the two are opposite in a prone
    /// series and unrelated in a coronal, sagittal or oblique one.
    static func advances(from start: [Float], to end: [Float], along axis: Int, of stack: Stack) -> Bool {
        var along: Float = 0
        for i in 0..<3 { along += (end[i] - start[i]) * stack.cosines[3 * axis + i] }
        return stack.spacing[axis] < 0 ? along < 0 : along > 0
    }

    /// The first voxel of the ray whose opacities add up to `maxOpacity`, each
    /// counted `opacityScale` times, or the brightest one when
    /// `maximumIntensity`; of a value of at least `minValue` when it is not 0.
    /// Nil when the ray meets none.
    ///
    /// `toPatient` and `toVolume` take a point of the volume's axes to the
    /// patient's and back; `sample` gives the voxel at a column, a row and an
    /// image, or nil for one that is not there.
    public func hit(maximumIntensity: Bool, maxOpacity: Float, minValue: Float, opacityScale: Double,
                    toPatient: ([Float]) -> [Float], toVolume: ([Float]) -> [Float],
                    sample: ([Int]) -> Sample?) -> Hit? {
        let normal = Array(stack.cosines[(3 * axis)..<(3 * axis + 3)])
        let planes = stack.size[axis]
        var opacitySum: Float = 0
        var brightest: Hit?
        for p in 0..<max(planes, 0) {
            let n = forward ? p : planes - 1 - p
            var plane: [Float] = [0, 0, 0]
            plane[axis] = Float(Double(n) * stack.spacing[axis])
            for i in 0..<3 { plane[i] = Float(Double(plane[i]) + stack.position[i]) }

            var crossing: [Float] = [0, 0, 0]
            guard PlaneGeometry.segmentPlane(end, start, normal: normal, point: toPatient(plane), result: &crossing) != 0 else { continue }

            // The crossing in voxels of the volume.
            var place = toVolume(crossing)
            for i in 0..<3 {
                place[i] = Float(Double(place[i]) - stack.position[i])
                place[i] = Float(Double(place[i]) / stack.spacing[i])
            }

            // The number of this plane has not been through the patient's
            // millimetres and back, as the crossing has.
            var cropped = place
            cropped[axis] = Float(n)
            guard VolumeCropPlanes.keep(cropped, planes: stack.croppingPlanes) else { continue }

            var voxel = place.map { CConversion.long(Double($0) + 0.5) }
            if stack.flipped { voxel[2] = stack.size[2] - voxel[2] - 1 }
            guard (0..<3).allSatisfy({ voxel[$0] >= 0 && voxel[$0] < stack.size[$0] }), let met = sample(voxel) else { continue }

            if maximumIntensity {
                if met.value > brightest?.value ?? -Float.greatestFiniteMagnitude {
                    brightest = Hit(voxel: voxel, position: crossing, value: met.value)
                }
            } else {
                opacitySum = Float(Double(opacitySum).addingProduct(met.opacity, opacityScale))
                if opacitySum >= maxOpacity && (minValue == 0 || met.value >= minValue) {
                    return Hit(voxel: voxel, position: crossing, value: met.value)
                }
            }
        }
        guard let brightest, minValue == 0 || brightest.value >= minValue else { return nil }
        return brightest
    }
}

extension VolumeCropPlanes {
    /// Whether the crop leaves the point at `place`, in voxels of the volume
    /// as the renderer has it: on the kept side of every plane, or on it. The
    /// hundredth of a voxel is for the single precision of the planes.
    public static func keep(_ place: [Float], planes: [Float]) -> Bool {
        stride(from: 0, to: planes.count / 4 * 4, by: 4).allSatisfy { i in
            planes[i] * place[0] + planes[i + 1] * place[1] + planes[i + 2] * place[2] + planes[i + 3] >= -0.01
        }
    }
}
