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
import simd
import Testing
import IsiXSegmentation

@Suite struct AortaProfileTests {
    typealias Point = SIMD3<Double>

    /// Analytic reference in physical coordinates, constructed independently
    /// of the centreline or contour code. The two limbs go up to z=0, where
    /// they join a circular arch of radius 23 mm in the sagittal plane.
    private func layer(arch: Bool = false, branch: Bool = false, angle: Double = 0,
                       reverse: Bool = false, gap: Bool = false, bulge: Bool = true,
                       eccentric: Bool = false) throws -> MaskLayer {
        let n = 97, nz = 75
        let key = MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "2", frameOfReferenceUID: "3", phase: 0)
        let h = reverse ? -1.25 : 1.25
        let origins = (0..<nz).map { Point(-48,-48, Double($0 - nz/2)*h) }
        let placement = MaskPlacement(orientation: [1,0,0,0,1,0], origins: origins,
                                      columnSpacing: 1, rowSpacing: 1)
        let c = cos(angle), s = sin(angle)
        var data = Data(count: n*n*nz)
        for k in 0..<nz {
            let z = origins[k].z
            if z < -40 || z > 40 || (gap && abs(z) < 2) { continue }
            for j in 0..<n {
                let b = Double(j-48)
                for i in 0..<n {
                    let a = Double(i-48)
                    let x = a*c - b*s, y = a*s + b*c
                    let offset = eccentric ? 2.5 : 0
                    let transverse = arch ? (z < 0 ? abs(y) - 23 : hypot(y,z)-23) : y
                    let position = arch ? (z < 0 ? 40 : 23*atan2(y,z)) : z
                    let radius = bulge ? 6 + 4 * exp(-position*position/100) : 6
                    let tube = hypot(x-offset,transverse) <= radius
                    let fork = branch && x > 0 && x < 34 && hypot(y,z-18) < 2.5
                    if tube || fork { data[(k*n+j)*n+i] = 1 }
                }
            }
        }
        let volume = try MaskLabelVolume(columns: n, rows: n, slices: nz, storage: .uint8(data))
        return try MaskLayer(name: "CTA", key: key, volume: volume, labels: [
            MaskLabel(value: 1, name: "Aorta", red: 1, green: 0, blue: 0)
        ], placement: placement)
    }

    @Test func referenceTubeArchAndRotation() throws {
        for (arch, angle, reverse, eccentric) in [(false,0.0,false,false),(false,0.0,true,true),
                                                 (true,0.0,false,false),(true,0.54,true,false)] {
            let result = try AortaProfile(layer: layer(arch: arch, angle: angle, reverse: reverse,
                                                     eccentric: eccentric), label: 1)
            let peak = try #require(result.peak)
            let cut = result.sections[peak]
            let expected = Point(eccentric ? 2.5 : 0, 0, arch ? 23 : 0)
            print("geometry", arch,angle,reverse,eccentric,"diameters",cut.longMM,cut.orthogonalMM,cut.equivalentMM,
                  "position",cut.centre,"offset",distance(cut.centre,expected),"review",result.sections.filter(\.needsReview).count,
                  "of",result.sections.count)
            #expect(distance(cut.centre, expected) < 4)
            #expect(abs(cut.equivalentMM-20) < 1.8)
            #expect(abs(cut.longMM-20) < 2)
            #expect(abs(cut.orthogonalMM-20) < 2.5)
            #expect(abs(dot(cut.right, cut.down)) < 0.0001)
            if arch { #expect(result.segment(at: peak) == .arch) }
            else { #expect(result.arch == nil) }
        }
    }

    /// An aorta of 16 mm in the sagittal plane, 2 mm voxels. The root is at
    /// y=-65 z=0, the arch goes up to z=72.5, the descending limb runs down
    /// y=0 and the abdominal one slopes forward from z=-130.
    private func thoracoabdominal(bifurcation: Double, stopsAt end: Double = -260) throws -> MaskLayer {
        let columns = 16, rows = 56, slices = 180
        let origins = (0..<slices).map { Point(-15, -91, Double($0)*2 - 274) }
        let placement = MaskPlacement(orientation: [1,0,0,0,1,0], origins: origins,
                                      columnSpacing: 2, rowSpacing: 2)
        var axis = [SIMD2<Double>(-65,0), SIMD2(-65,40)]
        for i in 1...16 {
            let a = Double(i) * Double.pi / 16
            axis.append(SIMD2(-32.5 - 32.5*cos(a), 40 + 32.5*sin(a)))
        }
        axis.append(SIMD2(0, max(end, -130)))
        if end < -130 { axis.append(SIMD2(bifurcation, end)) }
        var data = Data(count: columns*rows*slices)
        for k in 0..<slices {
            for j in 0..<rows {
                let p = SIMD2(-91 + 2*Double(j), origins[k].z)
                let away = zip(axis, axis.dropFirst()).map { a, b -> Double in
                    let t = max(0, min(1, dot(p-a, b-a)/length_squared(b-a)))
                    return distance(p, a + t*(b-a))
                }.min()!
                for i in 0..<columns where hypot(away, Double(2*i-15)) <= 8 { data[(k*rows+j)*columns+i] = 1 }
            }
        }
        let key = MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "2", frameOfReferenceUID: "3", phase: 0)
        let volume = try MaskLabelVolume(columns: columns, rows: rows, slices: slices, storage: .uint8(data))
        return try MaskLayer(name: "CTA", key: key, volume: volume, labels: [
            MaskLabel(value: 1, name: "Aorta", red: 1, green: 0, blue: 0)
        ], placement: placement)
    }

    @Test(arguments: [(-40.0,-260.0), (-70,-260), (-58,-60), (0,20)])
    func theProfileStartsAtTheRoot(bifurcation: Double, end: Double) throws {
        let result = try AortaProfile(layer: thoracoabdominal(bifurcation: bifurcation, stopsAt: end), label: 1)
        let first = result.sections[0].centre, last = result.sections[result.sections.count-1].centre
        #expect(distance(first, Point(0,-65,0)) < 12)
        #expect(abs(last.z - end) < 12)
        #expect(result.sections[0].distanceMM == 0)
        let arch = try #require(result.arch)
        #expect(result.sections[arch.lowerBound].centre.y < -32 && result.sections[arch.upperBound].centre.y > -33)
        let below = result.sections.indices.filter { result.sections[$0].centre.y > -5 && result.sections[$0].centre.z < 30 }
        let abdomen = result.sections.indices.filter { result.sections[$0].centre.z < -140 }
        #expect(!below.isEmpty)
        #expect(abdomen.isEmpty == (end > -140))
        for i in below + abdomen { #expect(result.segment(at: i) == .descending) }
    }

    @Test func reversingChangesTheNamesAndTheOriginOnly() throws {
        var review = try AortaProfile(layer: layer(arch: true), label: 1)
        let arch = try #require(review.arch)
        let last = review.sections.count - 1
        // Limits set by hand, so that both limbs have sections and differ in length.
        review.setArch(max(arch.lowerBound, 12)...min(arch.upperBound, last-6))
        review.setBoundary(.lumen)
        review.toggleRejection(5)
        let chosen = try #require(review.peak)
        review.setReference(chosen)
        #expect(review.reference == chosen)
        let before = review
        review.reverse()

        #expect(review.isReversed)
        #expect(review.reference == nil)
        #expect(review.boundary == .lumen)
        #expect(review.rejected == [last-5])
        #expect(review.peak == last-chosen)
        #expect(review.sections[0].distanceMM == 0)
        let total = before.sections[last].distanceMM
        for i in 0...last {
            let old = before.sections[i], new = review.sections[last-i]
            #expect(new.centre == old.centre && new.native == old.native)
            #expect(abs(new.distanceMM - (total - old.distanceMM)) < 1e-9)
            #expect(new.longMM == old.longMM && new.orthogonalMM == old.orthogonalMM && new.areaMM2 == old.areaMM2)
            #expect(new.needsReview == old.needsReview)
            #expect(distance(new.normal, -old.normal) < 1e-9)
            #expect(new.outline.count == old.outline.count)
            for (a, b) in zip(new.outline + new.calipers, old.outline + old.calipers) {
                #expect(distance(new.location(a), old.location(b)) < 1e-9)
            }
            let segment = before.segment(at: i)
            #expect(review.segment(at: last-i) == (segment == .ascending ? .descending : segment == .descending ? .ascending : .arch))
        }
        // The axis can still be corrected, and reversing again gives the same table.
        #expect(try review.correcting(last-chosen, offset: .zero).isReversed)
        review.reverse()
        #expect(!review.isReversed)
        #expect(review.arch == before.arch && review.peak == before.peak && review.rejected == before.rejected)
        #expect(zip(review.sections, before.sections).allSatisfy { abs($0.distanceMM - $1.distanceMM) < 1e-9 })
    }

    /// The central three source slices contribute one sampled section.
    /// On either side is a 20 mm plateau, with a narrower tube at both ends.
    private func plateau(radius: Int, reverse: Bool) throws -> MaskLayer {
        let n = 48, count = 65
        let origins = (0..<count).map { Point(-24, -24, Double(reverse ? 32 - $0 : $0 - 32)) }
        let placement = MaskPlacement(orientation: [1,0,0,0,1,0], origins: origins,
                                      columnSpacing: 1, rowSpacing: 1)
        var data = Data(count: n*n*count)
        for k in 2...62 {
            let z = abs(k-32)
            let r = z > 12 ? 6 : z <= 1 ? radius : 10
            for y in -r...r {
                for x in -r...r where x*x + y*y <= r*r {
                    data[(k*n+y+24)*n+x+24] = 1
                }
            }
        }
        let key = MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "2", frameOfReferenceUID: "3", phase: 0)
        let volume = try MaskLabelVolume(columns: n, rows: n, slices: count, storage: .uint8(data))
        return try MaskLayer(name: "CTA", key: key, volume: volume, labels: [
            MaskLabel(value: 1, name: "Aorta", red: 1, green: 0, blue: 0)
        ], placement: placement)
    }

    @Test(arguments: [4, 10, 16])
    func maximumSelectsTheSupportedDiameter(radius: Int) throws {
        var firstPosition: Point?
        for reverse in [false, true] {
            var profile = try AortaProfile(layer: plateau(radius: radius, reverse: reverse), label: 1)
            let middle = profile.sections.count / 2
            let centre = profile.sections[middle]
            #expect(!centre.needsReview)
            #expect(abs(centre.equivalentMM - Double(2*radius)) < 0.25)
            let chosen = try #require(profile.peak)
            let peak = profile.sections[chosen]
            #expect(!peak.needsReview)
            #expect(abs(peak.equivalentMM - 20.07) < 0.01)
            #expect(abs(chosen-middle) == (radius == 10 ? 0 : 1))
            if let firstPosition { #expect(distance(firstPosition, peak.centre) < 0.01) }
            firstPosition = peak.centre
            profile.toggleRejection(chosen)
            let next = try #require(profile.peak)
            #expect(next != chosen)
            #expect(abs(profile.sections[next].equivalentMM - 20.07) < 0.01)
            profile.toggleRejection(chosen)
            #expect(profile.peak == chosen)
        }
    }

    @Test func maximumNeedsThreeConsecutiveValidSections() throws {
        let profile = try AortaProfile(layer: layer(branch: true, bulge: false), label: 1)
        let cuts = profile.sections
        let branch = try #require(cuts.firstIndex { $0.needsReview && abs($0.centre.z-18) < 2 })
        for window in [1...3, (branch-1)...(branch+1), (cuts.count-4)...(cuts.count-2)] {
            var review = profile
            for i in cuts.indices where !window.contains(i) { review.toggleRejection(i) }
            #expect(review.peak == nil)
        }
        var review = profile
        for i in cuts.indices where !(2...4).contains(i) { review.toggleRejection(i) }
        let index = try #require(review.peak)
        #expect((2...4).contains(index))
        review.toggleRejection(3)
        #expect(review.peak == nil)
        review.toggleRejection(3)
        #expect(review.peak == index)
    }

    @Test func branchGapAndUnrelatedLabel() throws {
        let result = try AortaProfile(layer: layer(branch: true, bulge: false), label: 1)
        let peak = try #require(result.peak)
        print("branch", result.sections[peak].equivalentMM, result.sections.filter(\.needsReview).map { $0.centre.z })
        #expect(result.sections[peak].equivalentMM < 13)
        #expect(result.sections.contains { $0.centre.z > 32 })
        #expect(result.sections.contains { $0.centre.z < -32 })
        #expect(result.sections.contains { abs($0.centre.z-18) < 2 && $0.needsReview })
        #expect(throws: AortaProfile.Failure.self) { try AortaProfile(layer: layer(gap: true), label: 1) }
        let other = MaskLabel(value: 52, name: "Liver", red: 1, green: 1, blue: 1)
        #expect(!AortaProfile.matches(other))
    }

    @Test func obliqueReformatUsesTheSameCoordinatesAsCalipers() throws {
        let result = try AortaProfile(layer: layer(arch: true, angle: 0.54, reverse: true), label: 1)
        let index = try #require(result.peak)
        let section = result.sections[index]
        let samples = (0..<(97*97)).map { Float($0 % 97) }
        let data = samples.withUnsafeBufferPointer { pixels in
            result.image(at: index, side: 33, widthMM: 33, level: 50, window: 100) { _ in pixels }
        }
        let image = try #require(data)
        for (x,y) in [(16,16),(5,25),(28,12)] {
            let expected = section.centre.x + Double(x-16)*section.right.x + Double(y-16)*section.down.x
            #expect(abs(Double(image[33*y+x]) - (expected + 48)*2.55) < 0.51)
        }
        #expect(result.image(at: index, side: 33, widthMM: 33, level: 50, window: 100) { _ in nil } == nil)
    }

    @Test func cancelledScanDoesNotReplaceReview() async throws {
        let source = try layer(arch: true)
        let scan = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try AortaProfile(layer: source, label: 1)
        }
        await #expect(throws: CancellationError.self) { _ = try await scan.value }
    }

    @Test func revisionIsLocalAndReversible() throws {
        let source = try layer(arch: true)
        let bytes = source.volume.storage.data
        var review = try AortaProfile(layer: source, label: 1)
        let index = try #require(review.peak)
        review.setBoundary(.lumen)
        review.setReference(index)
        #expect(review.differenceMM(at: index) == 0)
        review.setBoundary(.outerWall)
        #expect(review.differenceMM(at: index) == nil)
        let old = review.sections[index]
        let adjusted = try review.correcting(index, offset: [1,0])
        #expect(abs(distance(adjusted.sections[index].centre, old.centre)-1) < 0.001)
        #expect(adjusted.sections[index].calipers != old.calipers)
        #expect(throws: AortaProfile.Failure.self) { try review.correcting(index, offset: [100,0]) }
        #expect(review.sections[index].centre == old.centre)
        review.toggleRejection(index)
        #expect(review.peak != index)
        #expect(source.volume.storage.data == bytes)
    }
}
