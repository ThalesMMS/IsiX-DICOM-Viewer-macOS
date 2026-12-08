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
import simd
@testable import IsiXImaging

@Suite struct PlaneMeasurementShelfTests {

    /// A plane as a view makes it: Float cosines and origin, widened. The
    /// image's origin is a point of the plane through `position`.
    private func plane(row: SIMD3<Float>, column: SIMD3<Float>, at position: SIMD3<Float>, origin: SIMD3<Float>? = nil,
                       slab: Double = 1) -> PlaneInPatient {
        let r = simd_normalize(row), c = simd_normalize(column)
        let n = simd_normalize(simd_cross(r, c))
        let cosines = [r.x, r.y, r.z, c.x, c.y, c.z, n.x, n.y, n.z].map(Double.init)
        let corner = origin ?? position
        let o = corner + simd_dot(position - corner, n) * n
        return PlaneInPatient(cosines: cosines, imageOrigin: [o.x, o.y, o.z].map(Double.init), slabThickness: slab)!
    }

    private func axial(z: Float, slab: Double = 1) -> PlaneInPatient {
        return plane(row: SIMD3(1, 0, 0), column: SIMD3(0, 1, 0), at: SIMD3(12, -30, z), slab: slab)
    }

    /// `v` turned by `degrees` about `axis`, in Float as the camera turns it.
    private func turned(_ v: SIMD3<Float>, about axis: SIMD3<Float>, degrees: Float) -> SIMD3<Float> {
        return simd_quatf(angle: degrees * .pi / 180, axis: simd_normalize(axis)).act(v)
    }

    private let obliqueRow = simd_normalize(SIMD3<Float>(0.8, 0.5, -0.33))
    private var obliqueColumn: SIMD3<Float> {
        return simd_normalize(simd_cross(simd_normalize(SIMD3<Float>(0.2, -0.4, 0.9)), obliqueRow))
    }

    @Test func thePlaneItselfShowsWhatWasDrawnOnIt() {
        let drawn = axial(z: 40)
        #expect(axial(z: 40).shows(drawn))
        #expect(drawn.distance == 40)
        // Panning moves the camera inside the plane: the plane is the same.
        #expect(plane(row: SIMD3(1, 0, 0), column: SIMD3(0, 1, 0), at: SIMD3(-80, 55, 40)).shows(drawn))
    }

    @Test func toleranceIsHalfTheSlabOnScreen() {
        let drawn = axial(z: 40)
        #expect(axial(z: 40.99, slab: 2).shows(drawn))
        #expect(axial(z: 39.01, slab: 2).shows(drawn))
        #expect(!axial(z: 41.01, slab: 2).shows(drawn))
        #expect(!axial(z: 38.99, slab: 2).shows(drawn))
        // Half the thickness away is outside, as for the measurements a view keeps on screen.
        #expect(!axial(z: 41, slab: 2).shows(drawn))
        // A plane without thickness shows nothing; nor one whose thickness is not a number.
        #expect(!axial(z: 40, slab: 0).shows(drawn))
        #expect(!axial(z: 40, slab: .nan).shows(drawn))
    }

    @Test func aMeasurementLeavesWithItsPlaneAndComesBackWithIt() {
        var shelf = PlaneMeasurementShelf<String, Int>()
        shelf.show(1)
        shelf.keep("length", on: axial(z: 40))
        // Scrolled away: nothing comes back, and nothing is lost.
        #expect(shelf.take(shownOn: axial(z: 45)).isEmpty)
        #expect(shelf.entries.count == 1)
        // Back on the slice: it comes back, once.
        #expect(shelf.take(shownOn: axial(z: 40)).map(\.item) == ["length"])
        #expect(shelf.isEmpty)
        #expect(shelf.take(shownOn: axial(z: 40)).isEmpty)
    }

    @Test func aMeasurementStaysOnThePlaneItWasFirstDrawnOn() {
        var shelf = PlaneMeasurementShelf<String, Int>()
        shelf.show(1)
        let drawn = axial(z: 40)
        shelf.keep("length", on: drawn)
        // The wheel brings the plane back 0.4 mm short: it shows the length, which then leaves from there.
        let near = plane(row: SIMD3(1, 0, 0), column: SIMD3(0, 1, 0), at: SIMD3(30, 5, 40.4), origin: SIMD3(-70, -90, 40.4))
        let back = shelf.take(shownOn: near)
        #expect(back.count == 1)
        shelf.keep("length", on: near, firstOn: back[0].plane)
        // Kept with the image it leaves, where it was drawn: 0.4 mm on the other side still shows it.
        #expect(shelf.entries[0].plane.distance == 40 && shelf.entries[0].plane.depth == near.depth)
        #expect(shelf.entries[0].plane.inPlane(SIMD3(1, 2, 3)) == near.inPlane(SIMD3(1, 2, 3)))
        #expect(axial(z: 39.6).shows(shelf.entries[0].plane))
        #expect(!axial(z: 39.6).shows(near))
        // Carried further than half a slab by a thick slab since, it belongs to the plane it leaves.
        shelf.removeAll()
        let far = axial(z: 43)
        shelf.keep("length", on: far, firstOn: drawn)
        #expect(shelf.entries[0].plane == far)
        shelf.keep("oval", on: far)
        #expect(shelf.entries[1].plane == far)
    }

    @Test func eachPlaneGetsItsOwnInTheOrderTheyWereKept() {
        var shelf = PlaneMeasurementShelf<String, Int>()
        shelf.show(1)
        shelf.keep("a", on: axial(z: 10))
        shelf.keep("b", on: axial(z: 20))
        shelf.keep("c", on: axial(z: 10.2))
        #expect(shelf.take(shownOn: axial(z: 10)).map(\.item) == ["a", "c"])
        #expect(shelf.entries.map(\.item) == ["b"])
    }

    @Test func aPlaneTurnedAwayAndBackShowsItAgain() {
        let row = SIMD3<Float>(1, 0, 0), column = SIMD3<Float>(0, 1, 0), at = SIMD3<Float>(0, 0, 25)
        let drawn = plane(row: row, column: column, at: at)
        let away = plane(row: row, column: turned(column, about: row, degrees: 10), at: at)
        #expect(!away.shows(drawn))
        // A tenth of a degree is another plane too.
        #expect(!plane(row: row, column: turned(column, about: row, degrees: 0.1), at: at).shows(drawn))
        // Back by the opposite turn, in Float: not the same bits, the same plane.
        let back = plane(row: row, column: turned(turned(column, about: row, degrees: 10), about: row, degrees: -10), at: at)
        #expect(back.shows(drawn))

        var shelf = PlaneMeasurementShelf<String, Int>()
        shelf.show(1)
        shelf.keep("oval", on: drawn)
        #expect(shelf.take(shownOn: away).isEmpty)
        #expect(shelf.take(shownOn: back).map(\.item) == ["oval"])
    }

    @Test func obliquePlanesMatchWithinFloatNoise() {
        let at = SIMD3<Float>(-143.25, 87.5, -612.75)
        let drawn = plane(row: obliqueRow, column: obliqueColumn, at: at)
        let normal = simd_normalize(simd_cross(obliqueRow, obliqueColumn))
        // The same plane through other arithmetic: turned about an oblique axis and back.
        let axis = SIMD3<Float>(0.3, 0.9, 0.1)
        let row = turned(turned(obliqueRow, about: axis, degrees: 37), about: axis, degrees: -37)
        let column = turned(turned(obliqueColumn, about: axis, degrees: 37), about: axis, degrees: -37)
        #expect(plane(row: row, column: column, at: at).shows(drawn))
        #expect(plane(row: row, column: column, at: at + 0.4 * normal).shows(drawn))
        #expect(plane(row: row, column: column, at: at - 0.4 * normal).shows(drawn))
        #expect(!plane(row: row, column: column, at: at + 0.6 * normal).shows(drawn))
        // Moved inside the plane, far: still the plane.
        #expect(plane(row: row, column: column, at: at + 300 * obliqueRow - 200 * obliqueColumn).shows(drawn))
        #expect(!plane(row: row, column: turned(column, about: row, degrees: 2), at: at).shows(drawn))
    }

    @Test func theSlabOnScreenDecidesNotTheOneDrawnOn() {
        // Drawn on a 20 mm slab: back where the slab's position is, whatever the thickness now.
        let thick = axial(z: 100, slab: 20)
        #expect(axial(z: 100.4, slab: 1).shows(thick))
        #expect(!axial(z: 100.6, slab: 1).shows(thick))
        #expect(!axial(z: 108, slab: 1).shows(thick))
        // Drawn on a thin plane 3 mm away: a 10 mm slab holds that plane.
        let thin = axial(z: 103, slab: 0.6)
        #expect(axial(z: 100, slab: 10).shows(thin))
        #expect(!axial(z: 100, slab: 5).shows(thin))
    }

    @Test func thePlaceIsTheImagesInMillimetres() {
        // The image's origin, at the middle of the slab, places the plane: a
        // thicker slab about the same middle is the same plane.
        let cosines: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        let thin = PlaneInPatient(cosines: cosines, imageOrigin: [-120, -90, 62.5], slabThickness: 1)!
        let thick = PlaneInPatient(cosines: cosines, imageOrigin: [-40, 10, 62.5], slabThickness: 13)!
        #expect(thin.place == 62.5 && thin.distance == 62.5 && thick.offset(of: thin) == 0)
        #expect(thick.shows(thin) && thin.shows(thick))
        // 0.3 and 0.45 mm away are inside half of a 1 mm slab, whatever the size of a pixel.
        for away in [0.2, 0.3, 0.45] {
            let near = PlaneInPatient(cosines: cosines, imageOrigin: [0, 0, 62.5 + away], slabThickness: 1)!
            #expect(near.shows(thin) && abs(near.offset(of: thin) + away) < 1e-9)
        }
        #expect(!PlaneInPatient(cosines: cosines, imageOrigin: [0, 0, 63.05], slabThickness: 1)!.shows(thin))
        // Seen from behind, the same place counts the other way.
        let behind = PlaneInPatient(cosines: [-1, 0, 0, 0, 1, 0, 0, 0, -1], imageOrigin: [0, 0, 62.8], slabThickness: 1)!
        #expect(abs(behind.place + 62.8) < 1e-9 && abs(behind.offset(of: thin) - 0.3) < 1e-9 && behind.shows(thin))
    }

    @Test func aPlaneSeenFromBehindIsTheSamePlaneMirrored() {
        let drawn = plane(row: SIMD3(1, 0, 0), column: SIMD3(0, 1, 0), at: SIMD3(0, 0, 40), origin: SIMD3(-100, -100, 40))
        let behind = plane(row: SIMD3(-1, 0, 0), column: SIMD3(0, 1, 0), at: SIMD3(0, 0, 40.2), origin: SIMD3(100, -100, 40.2))
        #expect(simd_dot(drawn.normal, behind.normal) < -0.99)
        #expect(behind.shows(drawn) && drawn.shows(behind))
        #expect(!behind.keepsAxes(of: drawn))

        let grid = PlanePixelGrid(origin: drawn.inPlane(SIMD3(-100, -100, 40)), spacing: SIMD2(0.5, 0.5))!
        let behindGrid = PlanePixelGrid(origin: behind.inPlane(SIMD3(100, -100, 40.2)), spacing: SIMD2(0.5, 0.5))!
        let map = PlaneReprojection(from: drawn, grid: grid, to: behind, grid: behindGrid)
        // Pixel (10, 30) is at x = -95, y = -85: 195 mm from the other image's left edge.
        let landed = map.pixel(SIMD2(10, 30))
        #expect(abs(landed.x - 390) < 1e-9 && abs(landed.y - 30) < 1e-9)
    }

    @Test func aPointIsFoundAgainThroughItsPlaceInThePatient() {
        let at = SIMD3<Float>(20, -35, 410), corner = SIMD3<Float>(-60, 15, 410)
        let drawn = plane(row: obliqueRow, column: obliqueColumn, at: at, origin: corner)
        let normal = simd_normalize(simd_cross(obliqueRow, obliqueColumn))
        // The plane comes back rolled by 30 degrees, panned and at another zoom.
        let row = turned(obliqueRow, about: normal, degrees: 30), column = turned(obliqueColumn, about: normal, degrees: 30)
        let otherCorner = corner + 14 * obliqueRow - 9 * obliqueColumn
        let shown = plane(row: row, column: column, at: at + 0.1 * normal, origin: otherCorner)
        #expect(shown.shows(drawn))
        #expect(!shown.keepsAxes(of: drawn))

        func grid(_ p: PlaneInPatient, _ c: SIMD3<Float>, _ spacing: Double) -> PlanePixelGrid {
            return PlanePixelGrid(origin: p.inPlane(SIMD3<Double>(c)), spacing: SIMD2(spacing, spacing))!
        }
        let map = PlaneReprojection(from: drawn, grid: grid(drawn, corner, 0.4), to: shown, grid: grid(shown, otherCorner, 0.25))
        for pixel in [SIMD2<Double>(0, 0), SIMD2(120, 40), SIMD2(33.5, 256)] {
            let landed = map.pixel(pixel)
            let again = shown.patient(grid(shown, otherCorner, 0.25).inPlane(landed))
            // The same point of the patient, but for the planes' distance along the normal.
            let apart = again - map.patient(pixel)
            #expect(simd_length(apart - simd_dot(apart, shown.normal) * shown.normal) < 1e-4)
        }
        // A length keeps its size in mm: 100 pixels of 0.4 mm are 160 pixels of 0.25 mm.
        #expect(abs(simd_distance(map.pixel(SIMD2(10, 10)), map.pixel(SIMD2(110, 10))) - 160) < 1e-3)
    }

    @Test func imagesOfTheSameAxesOnlyMoveAndScale() {
        let corner = SIMD3<Float>(-100, -80, 40)
        let drawn = plane(row: SIMD3(1, 0, 0), column: SIMD3(0, 1, 0), at: SIMD3(0, 0, 40), origin: corner)
        let shown = plane(row: SIMD3(1, 0, 0), column: SIMD3(0, 1, 0), at: SIMD3(5, 5, 40.3), origin: SIMD3(-70, -60, 40.3))
        #expect(shown.keepsAxes(of: drawn))
        #expect(shown.inPlaneShift(of: drawn) == SIMD2(0, 0))
        let map = PlaneReprojection(from: drawn, grid: PlanePixelGrid(origin: SIMD2(-100, -80), spacing: SIMD2(0.5, 0.5))!,
                                    to: shown, grid: PlanePixelGrid(origin: SIMD2(-70, -60), spacing: SIMD2(0.25, 0.25))!)
        // Pixel (100, 60) is at (-50, -50) mm: 20 and 10 mm inside the other image.
        #expect(map.pixel(SIMD2(100, 60)) == SIMD2(80, 40))
        #expect(map.lands([SIMD2(0, 0), SIMD2(100, 60)], inWidth: 512, height: 512))
        #expect(!map.lands([SIMD2(0, 0), SIMD2(20, 20)], inWidth: 512, height: 512))
        #expect(!map.lands([], inWidth: 512, height: 512))
        // A turn of the rows too small to see keeps the axes; a visible one does not.
        let barely = plane(row: SIMD3(1, 0.0001, 0), column: SIMD3(-0.0001, 1, 0), at: SIMD3(0, 0, 40))
        let rolled = plane(row: SIMD3(1, 0.01, 0), column: SIMD3(-0.01, 1, 0), at: SIMD3(0, 0, 40))
        #expect(barely.keepsAxes(of: drawn) && !rolled.keepsAxes(of: drawn))
    }

    @Test func aPlaneLeaningWithinTheMarginShiftsThePointsByItsLean() {
        // 0.03 degrees about the rows, 500 mm from the patient's origin.
        let drawn = plane(row: SIMD3(1, 0, 0), column: SIMD3(0, 1, 0), at: SIMD3(0, 0, -500))
        let leaning = plane(row: SIMD3(1, 0, 0), column: turned(SIMD3(0, 1, 0), about: SIMD3(1, 0, 0), degrees: 0.03),
                            at: SIMD3(0, 0, -500))
        #expect(leaning.shows(drawn) && leaning.keepsAxes(of: drawn))
        let shift = leaning.inPlaneShift(of: drawn)
        #expect(abs(shift.x) < 1e-9 && abs(abs(shift.y) - 500 * sin(0.03 * Double.pi / 180)) < 1e-3)
    }

    @Test func anotherVolumeOrTimeEmptiesTheShelf() {
        struct Volume: Equatable { var series: Int, time: Int }
        var shelf = PlaneMeasurementShelf<String, Volume>()
        #expect(shelf.show(Volume(series: 1, time: 0)).isEmpty)
        shelf.keep("length", on: axial(z: 40))
        shelf.keep("oval", on: axial(z: 50))
        // The same volume again keeps them.
        #expect(shelf.show(Volume(series: 1, time: 0)).isEmpty)
        #expect(shelf.entries.count == 2)
        // Another time of the 4D series: they belong to the one they were drawn on.
        #expect(shelf.show(Volume(series: 1, time: 1)).map(\.item) == ["length", "oval"])
        #expect(shelf.isEmpty && shelf.volume == Volume(series: 1, time: 1))
        #expect(shelf.take(shownOn: axial(z: 40)).isEmpty)
        // Back to the first time: they do not come back.
        shelf.keep("angle", on: axial(z: 40))
        #expect(shelf.show(Volume(series: 2, time: 1)).map(\.item) == ["angle"])
        #expect(shelf.show(Volume(series: 1, time: 0)).isEmpty && shelf.isEmpty)
    }

    @Test func whatIsForgottenOrLeftDoesNotComeBack() {
        var shelf = PlaneMeasurementShelf<String, Int>()
        shelf.show(1)
        shelf.keep("put back by the export", on: axial(z: 40))
        shelf.keep("brush", on: axial(z: 40))
        shelf.keep("length", on: axial(z: 40))
        #expect(shelf.forget { $0 == "put back by the export" }.count == 1)
        // What cannot be placed on this image stays for a later one.
        #expect(shelf.take(shownOn: axial(z: 40)) { $0.item != "brush" }.map(\.item) == ["length"])
        #expect(shelf.entries.map(\.item) == ["brush"])
        #expect(shelf.removeAll().count == 1)
        #expect(shelf.isEmpty)
    }

    @Test func aPlaneThatIsNowhereIsNotMade() {
        let zero = [Double](repeating: 0, count: 9)
        #expect(PlaneInPatient(cosines: zero, imageOrigin: [0, 0, 0], slabThickness: 1) == nil)
        #expect(PlaneInPatient(cosines: [1, 0, 0, 0, 1, 0, 0, 0, .nan], imageOrigin: [0, 0, 0], slabThickness: 1) == nil)
        #expect(PlaneInPatient(cosines: [1, 0, 0, 0, 1, 0, 0, 0, 1], imageOrigin: [0, .infinity, 0], slabThickness: 1) == nil)
        #expect(PlaneInPatient(cosines: [1, 0, 0, 0, 1, 0], imageOrigin: [0, 0, 0], slabThickness: 1) == nil)
        // Cosines that are not quite of length 1 are taken for their direction.
        let long = PlaneInPatient(cosines: [2, 0, 0, 0, 3, 0, 0, 0, 4], imageOrigin: [1, 1, 7], slabThickness: 1)
        #expect(long?.normal == SIMD3(0, 0, 1) && long?.distance == 7 && long?.depth == 7)
        #expect(PlanePixelGrid(origin: SIMD2(0, 0), spacing: SIMD2(0, 1)) == nil)
        #expect(PlanePixelGrid(origin: SIMD2(.nan, 0), spacing: SIMD2(1, 1)) == nil)
    }
}
