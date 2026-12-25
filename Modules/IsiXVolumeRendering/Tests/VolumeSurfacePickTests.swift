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
import Testing
@testable import IsiXVolumeRendering

/// The voxel a click of the 3D view lands on, in synthetic volumes placed in
/// the patient as the view places them, from cameras as the view has them.
struct VolumeSurfacePickTests {

    typealias Vector = SIMD3<Double>

    static func dot(_ a: Vector, _ b: Vector) -> Double { (a * b).sum() }

    /// A stack of `size` voxels whose middle is at `centre` in the patient.
    struct Phantom {
        static let centre = Vector(12, -35, 240)
        let axes: [Vector]
        let stack: VolumeSurfacePick.Stack

        init(_ cosines: [Double], size: [Int] = [60, 60, 60], spacing: [Double] = [2, 2, 2], flipped: Bool = false,
             crop: [Float] = []) {
            axes = (0..<3).map { Vector(cosines[3 * $0], cosines[3 * $0 + 1], cosines[3 * $0 + 2]) }
            let first = zip(size, spacing).map { -Double($0 - 1) / 2 * $1 }
            let position = zip(axes, first).map { dot(Self.centre, $0) + $1 }
            stack = VolumeSurfacePick.Stack(cosines: cosines.map(Float.init), spacing: spacing, size: size, position: position,
                                            flipped: flipped, croppingPlanes: crop)
        }

        /// The place in the patient of a voxel of the volume.
        func place(_ voxel: [Int]) -> Vector {
            (0..<3).reduce(Vector()) { $0 + axes[$1] * (stack.position[$1] + Double(voxel[$1]) * stack.spacing[$1]) }
        }

        func ray(_ view: View, across: Double = 0, up: Double = 0) -> (start: [Float], end: [Float]) {
            let target = Self.centre + across * view.right + up * view.up
            var camera = Self.centre + 500 * view.normal, world: Vector
            if view.perspective {
                world = camera + (target - camera) * 0.3
            } else {
                world = target + 400 * view.normal
                camera = world + view.normal
            }
            let end = camera + 5000 * (world - camera)
            return ((0..<3).map { Float(camera[$0]) }, (0..<3).map { Float(end[$0]) })
        }

        func pick(_ view: View, across: Double = 0, up: Double = 0) -> VolumeSurfacePick {
            let line = ray(view, across: across, up: up)
            return VolumeSurfacePick(stack: stack, viewNormal: (0..<3).map { view.normal[$0] }, from: line.start, to: line.end)
        }

        func hit(_ view: View, across: Double = 0, up: Double = 0, maximumIntensity: Bool = false, minValue: Float = 0,
                 sample: ([Int]) -> VolumeSurfacePick.Sample?) -> VolumeSurfacePick.Hit? {
            pick(view, across: across, up: up)
                .hit(maximumIntensity: maximumIntensity, maxOpacity: 1.1, minValue: minValue, opacityScale: 1, toPatient: { point in
                    let p = (0..<3).reduce(Vector()) { $0 + Double(point[$1]) * axes[$1] }
                    return (0..<3).map { Float(p[$0]) }
                }, toVolume: { point in
                    let p = Vector(Double(point[0]), Double(point[1]), Double(point[2]))
                    return axes.map { Float(dot(p, $0)) }
                }, sample: sample)
        }
    }

    /// A view of the patient: `normal` goes from the patient to the camera.
    struct View {
        let name: String, normal: Vector, up: Vector, perspective: Bool
        var right: Vector {
            Vector(up.y * normal.z - up.z * normal.y, up.z * normal.x - up.x * normal.z, up.x * normal.y - up.y * normal.x)
        }

        init(_ name: String, _ towards: Vector, tilt degrees: Double = 0, perspective: Bool = false) {
            let angle = degrees * .pi / 180, head = Vector(0, 0, 1)
            self.name = "\(name) \(degrees) \(perspective ? "perspective" : "parallel")"
            normal = towards * cos(angle) + head * sin(angle)
            up = head * cos(angle) - towards * sin(angle)
            self.perspective = perspective
        }
    }

    static let anterior = View("anterior", Vector(0, -1, 0))
    static let orientations: [(name: String, cosines: [Double])] = [
        ("supine", [1, 0, 0, 0, 1, 0, 0, 0, 1]), ("prone", [-1, 0, 0, 0, -1, 0, 0, 0, 1]),
        ("coronal", [1, 0, 0, 0, 0, -1, 0, 1, 0]), ("sagittal", [0, 1, 0, 0, 0, -1, -1, 0, 0]),
    ]
    static let views = [("anterior", Vector(0, -1, 0)), ("posterior", Vector(0, 1, 0)), ("left", Vector(1, 0, 0)), ("right", Vector(-1, 0, 0))]
        .flatMap { side in
            [0.0, 10, -10].flatMap { tilt in [false, true].map { View(side.0, side.1, tilt: tilt, perspective: $0) } }
        }

    // MARK: - The side the ray enters

    /// An opaque block of 40 mm in the middle of 120 mm, clicked at nine places.
    @Test func theSurfaceIsTheOneThatFacesTheCamera() throws {
        for orientation in Self.orientations {
            let phantom = Phantom(orientation.cosines)
            for view in Self.views {
                for across in [-15.0, 0, 15] {
                    for up in [-15.0, 0, 15] {
                        let hit = try #require(phantom.hit(view, across: across, up: up) { voxel in
                            let inside = voxel.allSatisfy { (20..<40).contains($0) }
                            return .init(value: inside ? 700 : -1000, opacity: inside ? 1 : 0)
                        }, "\(orientation.name) \(view.name)")
                        let voxel = phantom.place(hit.voxel) - Phantom.centre
                        #expect(Self.dot(voxel, view.normal) > 10, "\(orientation.name) \(view.name) \(across) \(up): \(voxel)")
                        for i in 0..<3 { #expect(abs(Double(hit.position[i]) - phantom.place(hit.voxel)[i]) < 1.1) }
                        #expect(hit.value == 700)
                    }
                }
            }
        }
    }

    /// The side used to be read on the patient's axis of the number of the
    /// volume's: right in a supine series only.
    @Test func thePatientAxisOfTheSameNumberGivesAnotherSide() {
        func former(_ pick: VolumeSurfacePick, _ line: (start: [Float], end: [Float])) -> Bool { line.start[pick.axis] - line.end[pick.axis] < 0 }
        for view in Self.views {
            let supine = Phantom(Self.orientations[0].cosines), prone = Phantom(Self.orientations[1].cosines)
            #expect(supine.pick(view).forward == former(supine.pick(view), supine.ray(view)), "\(view.name)")
            #expect(prone.pick(view).forward != former(prone.pick(view), prone.ray(view)), "\(view.name)")
        }
        let coronal = Phantom(Self.orientations[2].cosines)
        #expect(coronal.pick(Self.anterior).axis == 2 && coronal.pick(Self.anterior).forward)
        #expect(!former(coronal.pick(Self.anterior), coronal.ray(Self.anterior)))
    }

    /// The voxel, the position and the value of a supine series, as they were.
    @Test func aSupineSeriesKeepsItsVoxel() throws {
        let phantom = Phantom(Self.orientations[0].cosines, spacing: [2, 2, 3])
        let hit = try #require(phantom.hit(Self.anterior, across: 8.5, up: 6.3) { voxel in
            .init(value: Float(voxel[1]), opacity: voxel[1] >= 20 ? 0.4 : 0)
        })
        // Three rows of 0.4 pass 1.1; the first voxel is at 59 mm and 88.5 mm from the middle.
        #expect(hit.voxel == [34, 22, 32] && hit.value == 22)
        #expect(zip(hit.position, [20.5, -50, 246.3]).allSatisfy { abs($0 - $1) < 0.01 }, "\(hit.position)")
        #expect(phantom.hit(Self.anterior) { _ in .init(value: 1, opacity: 0.01) } == nil)
        #expect(phantom.hit(Self.anterior, across: 300) { _ in .init(value: 1, opacity: 1) } == nil)
        // At least `minValue`, once the opacity is there.
        #expect(phantom.hit(Self.anterior, minValue: 30) { .init(value: Float($0[1]), opacity: 1) }?.voxel[1] == 30)
        #expect(phantom.hit(Self.anterior, maximumIntensity: true) { .init(value: $0[1] == 41 ? 9 : 1, opacity: 0) }?.voxel[1] == 41)
        #expect(phantom.hit(Self.anterior, maximumIntensity: true, minValue: 10) { _ in .init(value: 9, opacity: 0) } == nil)
    }

    // MARK: - The crop

    /// Two opaque plates, of rows 10 to 14 and 40 to 44; the first is the brightest.
    static func plates(_ voxel: [Int]) -> VolumeSurfacePick.Sample {
        switch voxel[1] {
        case 10...14: return .init(value: 900, opacity: 1)
        case 40...44: return .init(value: 500, opacity: 1)
        default: return .init(value: -1000, opacity: 0)
        }
    }

    @Test func theCropTakesTheFrontPlateAwayFromTheRay() throws {
        let supine = Self.orientations[0].cosines
        for view in Self.views where view.name.hasPrefix("anterior") {
            for projection in [false, true] {
                let whole = try #require(Phantom(supine).hit(view, maximumIntensity: projection, sample: Self.plates))
                #expect(whole.value == 900 && (10...14).contains(whole.voxel[1]))
                // The box begins on row 25.
                let phantom = Phantom(supine, crop: [0, 1, 0, -25])
                let hit = try #require(phantom.hit(view, maximumIntensity: projection, sample: Self.plates))
                #expect(hit.value == 500 && (40...44).contains(hit.voxel[1]), "\(view.name): \(hit)")
                #expect((Double(hit.position[1]) - phantom.stack.position[1]) / 2 >= 25)
                // No plate in the box, then no box on the ray.
                let empty = Phantom(supine, crop: [0, 1, 0, -50]).hit(view, maximumIntensity: projection, sample: Self.plates)
                #expect(projection ? empty?.value == -1000 : empty == nil)
                #expect(Phantom(supine, crop: [0, 1, 0, -70]).hit(view, maximumIntensity: projection, sample: Self.plates) == nil)
            }
        }
        // The plate that starts on the plane itself is in the box.
        #expect(Phantom(supine, crop: [0, 1, 0, -40]).hit(Self.anterior, maximumIntensity: true, sample: Self.plates)?.voxel[1] == 40)
    }

    /// A box turned by 45 degrees leaves the front plate at the feet and takes it at the head.
    @Test func anObliqueCropIsMeasuredAlongItsOwnNormal() throws {
        let half = Float(0.5).squareRoot()
        // Kept where row - slice >= -20.
        let phantom = Phantom(Self.orientations[0].cosines, crop: [0, half, -half, 20 * half])
        let head = try #require(phantom.hit(Self.anterior, up: 30, sample: Self.plates))
        #expect(head.voxel[1] == 41)
        let feet = try #require(phantom.hit(Self.anterior, up: -30, sample: Self.plates))
        #expect(feet.voxel[1] == 11)
        #expect(VolumeCropPlanes.keep([5, 10, 30], planes: phantom.stack.croppingPlanes))
        #expect(!VolumeCropPlanes.keep([5, 10, 31], planes: phantom.stack.croppingPlanes))
        #expect(VolumeCropPlanes.keep([5, 10, 31], planes: []))
    }

    /// The planes are of the volume as it is drawn, not of the list of its images.
    @Test func theCropOfAFlippedStackIsOfTheVolume() throws {
        // From the head, the slices of the volume from 0 to 45 are left.
        let head = View("superior", Vector(0, 0, 1)), crop: [Float] = [0, 0, -1, 45]
        let straight = try #require(Phantom(Self.orientations[0].cosines, crop: crop).hit(head) { _ in .init(value: 1, opacity: 1) })
        let flipped = try #require(Phantom(Self.orientations[0].cosines, flipped: true, crop: crop).hit(head) { _ in .init(value: 1, opacity: 1) })
        #expect(straight.voxel[2] == 44 && flipped.voxel[2] == 59 - 44)
        #expect(straight.position == flipped.position)
    }

    // MARK: - A colour series

    /// A sphere of 20 voxels of radius on black, in the bytes an RGB image keeps.
    @Test func theSurfaceOfAColourSphereIsFound() throws {
        let phantom = Phantom(Self.orientations[0].cosines)
        for (colour, brightest) in [(SIMD3<UInt8>(255, 255, 255), 255), (SIMD3(200, 200, 200), 200), (SIMD3(20, 240, 0), 240)] {
            var buffer = [Float](repeating: 0, count: 60 * 60 * 60)
            buffer.withUnsafeMutableBytes { bytes in
                for z in 0..<60 { for y in 0..<60 { for x in 0..<60 {
                    let from = SIMD3(Double(x), Double(y), Double(z)) - 29.5
                    guard (from * from).sum() <= 400 else { continue }
                    let i = 4 * (x + 60 * (y + 60 * z))
                    for c in 0..<3 { bytes[i + 1 + c] = colour[c] }
                } } }
            }
            // Read as a value, white is not a number and nothing follows it.
            #expect(buffer[29 + 60 * (29 + 60 * 29)].isNaN == (brightest == 255))
            for view in Self.views {
                for projection in [false, true] {
                    let hit = try #require(phantom.hit(view, maximumIntensity: projection) { voxel in
                        let found = buffer.withUnsafeBytes {
                            VolumeColourVoxel(argb: $0.baseAddress!, at: voxel[0] + 60 * (voxel[1] + 60 * voxel[2]))
                        }
                        return .init(value: Float(found.brightest), opacity: found.opacity { min(1, max(0, $0 / 255)) })
                    }, "\(view.name)")
                    let from = phantom.place(hit.voxel) - Phantom.centre
                    // 40 mm of radius, of which the opacity takes a voxel or two.
                    #expect(Self.dot(from, view.normal) > 34 && Self.dot(from, from) < 42 * 42, "\(view.name) \(projection): \(from)")
                    #expect(hit.value == Float(brightest))
                }
            }
        }
    }

    @Test func aColourVoxelHasTheOpacityOfItsComponents() {
        let bytes: [UInt8] = [9, 255, 255, 255, 9, 0, 0, 0, 9, 255, 51, 0]
        let voxels = bytes.withUnsafeBytes { raw in (0..<3).map { VolumeColourVoxel(argb: raw.baseAddress!, at: $0) } }
        #expect(voxels.map { $0.opacity { $0 / 255 } } == [1, 0, (1 + 0.2 * 0.2) / 1.2])
        #expect(voxels.map(\.brightest) == [255, 0, 255])
        #expect(voxels[2].text == "R:255 G:51 B:0")
    }
}
