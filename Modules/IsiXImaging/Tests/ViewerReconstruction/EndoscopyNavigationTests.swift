//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
@testable import IsiXImaging

@Suite struct EndoscopyNavigationTests {

    @Test func aPathPointBetweenTwoSlicesIsBlended() {
        let between = EndoscopyNavigation.slices(around: 12.5, count: 40)
        #expect(between.lower == 12 && between.upper == 13 && between.fraction == 0.5)
        let on = EndoscopyNavigation.slices(around: 7, count: 40)
        #expect(on.lower == 7 && on.fraction == 0)
        // Half a slice past the last one, as the centre of the last resampled voxel is; before the first; no stack.
        let past = EndoscopyNavigation.slices(around: 39.5, count: 40)
        #expect(past.lower == 39 && past.upper == 39 && past.fraction == 0)
        let before = EndoscopyNavigation.slices(around: -0.5, count: 40)
        #expect(before.lower == 0 && before.fraction == 0)
        #expect(EndoscopyNavigation.slices(around: 3, count: 0) == (0, 0, 0))
        #expect(EndoscopyNavigation.slices(around: .nan, count: 40) == (0, 0, 0))
        #expect(EndoscopyNavigation.blend([0, 10, -4], [2, 20, -5], at: 0.5) == [1, 15, -4.5])
        #expect(EndoscopyNavigation.blend([0, 10, -4], [2, 20, -5], at: 0) == [0, 10, -4])
    }

    @Test func theCameraNeverLooksAwayFromWhereItIsSentNorAtItself() {
        let count = 40, last = Float(count - 1)
        let slices: [Float] = [0, 0.4, 1, 1.5, 5, 19.5, 34, last - 1, last - 0.4, last]
        for maximum in [Float(2), 6, 30] {
            for slice in slices {
                for direction in stride(from: Float(-1), through: 1, by: 0.05) {
                    let length = EndoscopyNavigation.focalLength(from: slice, along: direction, count: count, maximum: maximum)
                    #expect(length.isFinite && length >= 1 && length <= maximum, "\(length) from \(slice) along \(direction)")
                    // Far from the ends, what it was: the maximum.
                    let reached = slice + direction * maximum
                    if reached > 1.001 && reached < last - 0.001 { #expect(length == maximum) }
                    // The focal point, then the place the slices give it, on the side asked for.
                    let focal = Double(slice + direction * length)
                    let at = EndoscopyNavigation.slices(towards: EndoscopyNavigation.focalSlice(focal, from: Double(slice), count: count), count: count)
                    let way = Double(at.lower) + at.fraction - Double(slice)
                    #expect(abs(way - Double(direction * length)) < 1e-4, "\(way) from \(slice) along \(direction)")
                }
            }
        }
        #expect(EndoscopyNavigation.focalLength(from: 0, along: -1, count: count, maximum: 30) == 1)
        #expect(EndoscopyNavigation.focalLength(from: last, along: 1, count: count, maximum: 30) == 1)
        #expect(EndoscopyNavigation.focalLength(from: 5, along: -1, count: count, maximum: 30) == 5)
        #expect(EndoscopyNavigation.focalLength(from: 5, along: 0, count: count, maximum: 30) == 30)
        // The centre of the last resampled voxel, half a slice past the last slice.
        #expect(EndoscopyNavigation.focalLength(from: last + 0.5, along: 0.1, count: count, maximum: 30) == 1)
    }

    @Test func aCameraHeldToTheStackKeepsItsDirection() {
        // Inside, the focal point stays where it is, beyond the ends too.
        #expect(EndoscopyNavigation.focalSlice(12.5, from: 3, count: 40) == 12.5)
        #expect(EndoscopyNavigation.focalSlice(-1, from: 0, count: 40) == -1)
        #expect(EndoscopyNavigation.focalSlice(40.5, from: 39.5, count: 40) == 40.5)
        // Held from 39.5 to 39: a focal point a little below, or at the same height, would come out above.
        #expect(abs(EndoscopyNavigation.focalSlice(39.4, from: 39.5, count: 40) - 38.9) < 1e-9)
        #expect(EndoscopyNavigation.focalSlice(39.5, from: 39.5, count: 40) == 39)
        // A camera before the first slice, looking at a point of the path on it.
        #expect(EndoscopyNavigation.focalSlice(0, from: -1, count: 40) == 1)
        // The place past an end goes on by the last interval; inside, it is slices(around:)'s.
        #expect(EndoscopyNavigation.slices(towards: -1, count: 40) == (0, 1, -1))
        #expect(EndoscopyNavigation.slices(towards: 40, count: 40) == (38, 39, 2))
        #expect(EndoscopyNavigation.slices(towards: 12.5, count: 40) == (12, 13, 0.5))
        #expect(EndoscopyNavigation.slices(towards: 39, count: 40) == (39, 39, 0))
        #expect(EndoscopyNavigation.slices(towards: 3, count: 1) == (0, 0, 0))
        #expect(EndoscopyNavigation.blend([0, 10, -4], [2, 20, -5], at: 2) == [4, 30, -6])
        #expect(EndoscopyNavigation.blend([0, 10, -4], [2, 20, -5], at: -1) == [-2, 0, -3])
    }

    @Test func theCrossRowGivesTheSliceInBothOrders() {
        // Slice 3 of 10: its row is 6 with a positive sign (cross at 6.5), 3 otherwise (cross at 3.5).
        #expect(EndoscopyNavigation.slice(atCrossRow: 6.5, sliceCount: 10, sign: 1) == 3)
        #expect(EndoscopyNavigation.slice(atCrossRow: 3.5, sliceCount: 10, sign: -1) == 3)
        #expect(EndoscopyNavigation.slice(atCrossRow: 3.5, sliceCount: 10, sign: 0) == 3)
        // A shift down the rows goes to lower slices with a positive sign, to higher ones otherwise.
        #expect(EndoscopyNavigation.sliceDirection(ofRowShift: 4, sign: 1) == -4)
        #expect(EndoscopyNavigation.sliceDirection(ofRowShift: 4, sign: -1) == 4)
    }

    @Test func theFocalPointStandsWhereThePointerIsInAMirroredView() {
        let cross = (x: Float(110), y: Float(60)), width: Float = 512, height: Float = 256
        for (xMirrored, yMirrored) in [(false, false), (true, false), (false, true), (true, true)] {
            // The mirror is between the screen and the image, and is its own inverse.
            func mirrored(_ point: (x: Float, y: Float)) -> (x: Float, y: Float) {
                (xMirrored ? width - point.x : point.x, yMirrored ? height - point.y : point.y)
            }
            for (right, down) in [(30, -20), (-30, 20), (0, 0)] as [(Float, Float)] {
                // The handle is dragged on screen from where the cross is drawn.
                let drawn = mirrored(cross), pointer = mirrored((drawn.x + right, drawn.y + down))
                let shift = (x: EndoscopyNavigation.focalShift(cross: cross.x, focalPoint: Int(pointer.x)),
                             y: EndoscopyNavigation.focalShift(cross: cross.y, focalPoint: Int(pointer.y)))
                #expect(shift == (Int(xMirrored ? -right : right), Int(yMirrored ? -down : down)))
                #expect(EndoscopyNavigation.focalPoint(cross: cross.x, shift: shift.x) == Int(pointer.x))
                #expect(EndoscopyNavigation.focalPoint(cross: cross.y, shift: shift.y) == Int(pointer.y))
                // The cross moves: the camera looks the same way, move after move.
                var moved = shift.x
                for place in [Float(200), 90, 145] {
                    let focalPoint = EndoscopyNavigation.focalPoint(cross: place, shift: moved)
                    #expect(focalPoint - Int(place) == shift.x)
                    moved = EndoscopyNavigation.focalShift(cross: place, focalPoint: focalPoint)
                }
            }
        }
        // Between two pixels, cut as the views have cut them.
        #expect(EndoscopyNavigation.focalPoint(cross: 110.5, shift: 30) == 140)
        #expect(EndoscopyNavigation.focalPoint(cross: 10.5, shift: -30) == -19)
        #expect(EndoscopyNavigation.focalShift(cross: 110.5, focalPoint: 80) == -30)
        #expect(EndoscopyNavigation.focalPoint(cross: .nan, shift: 30) == 0)
        #expect(EndoscopyNavigation.focalPoint(cross: .infinity, shift: 30) == .max)
    }

    @Test func theFocalHandleStandsWhereTheCameraLooksAtAnyZoom() {
        // A shift of (12, -5) pixels: the handle at that place while it is shorter than 50 points on screen.
        for scale in [Float(1), 2, 0.5] where (Float(13) * scale) <= 50 {
            let handle = EndoscopyNavigation.focalHandle(shift: (12, -5), scale: scale, pixelAspect: 1, maximumLength: 50)
            #expect(abs(handle.x - 12) < 1e-4 && abs(handle.y + 5) < 1e-4)
        }
        // Longer than 50 points on screen: along the same direction, 50 points long.
        let capped = EndoscopyNavigation.focalHandle(shift: (120, -50), scale: 2, pixelAspect: 1, maximumLength: 50)
        #expect(abs((capped.x * capped.x + capped.y * capped.y).squareRoot() * 2 - 50) < 1e-3)
        #expect(abs(capped.y / capped.x - (-50.0 / 120.0)) < 1e-5)
        // Pixels taller than wide count for their height on screen.
        let tall = EndoscopyNavigation.focalHandle(shift: (0, 40), scale: 1, pixelAspect: 2, maximumLength: 50)
        #expect(abs(tall.y - 25) < 1e-4)
        #expect(EndoscopyNavigation.focalHandle(shift: (0, 0), scale: 2, pixelAspect: 1, maximumLength: 50) == (0, 0))
        #expect(EndoscopyNavigation.focalHandle(shift: (3, 4), scale: 0, pixelAspect: 1, maximumLength: 50) == (0, 0))
    }
}
