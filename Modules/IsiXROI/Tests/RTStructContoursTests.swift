//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation
import Testing
@testable import IsiXROI

/// The geometry of RT STRUCT contours on its own. The comparison with the
/// Objective-C it replaced, ROI by ROI, is tests/test-dcmpix-annotations-documents-rtstruct.py.
struct RTStructContoursTests {
    @Test func planarOutlinesAndPointsAreRead() {
        for type in ["CLOSED_PLANAR", "INTERPOLATED_PLANAR", "POINT"] {
            #expect(RTStructContours.isSupported(type))
        }
        for type in ["OPEN_PLANAR", "OPEN_NONPLANAR", "", nil] as [String?] {
            #expect(!RTStructContours.isSupported(type))
        }
    }

    @Test func theDeclaredPointCountMustMatchTheCoordinates() {
        #expect(RTStructContours.pointCountMatches(declared: 2, coordinates: 6))
        #expect(!RTStructContours.pointCountMatches(declared: 2, coordinates: 7))
        #expect(!RTStructContours.pointCountMatches(declared: 3, coordinates: 6))
        #expect(!RTStructContours.pointCountMatches(declared: 0, coordinates: 0))
    }

    @Test func displayColoursBecomeSixteenBitComponents() {
        #expect(RTStructContours.colour(0) == 0)
        #expect(RTStructContours.colour(255) == 65279)
        #expect(RTStructContours.colour(128) == 32767)
        // Out of range, as the int the Objective-C made kept to 16 bits.
        #expect(RTStructContours.colour(-1) == 65281)
        #expect(RTStructContours.colour(.nan) == 0)
    }

    @Test func progressGoesFromTenToOneHundredPercent() {
        #expect(RTStructContours.progress(after: 0, of: 4) == Double(Float(10)) / 100)
        #expect(RTStructContours.progress(after: 2, of: 4) == Double(Float(55)) / 100)
        #expect(RTStructContours.progress(after: 4, of: 4) == 1)
    }

    @Test func aPlaneHoldsThePointsNearIt() throws {
        let plane = try #require(RTStructContours.Plane(position: [-40.5, -30.25, 10], orientation: [1, 0, 0, 0, 1, 0],
                                                         rowSpacing: 0.75, columnSpacing: 0.8, thickness: 2.5))
        #expect(plane.orientation[6...] == [0, 0, 1])
        #expect(plane.criterion == 1)
        #expect(plane.origin == CGPoint(x: -40.5, y: -30.25))
        #expect(plane.contains(0, 0, 10.9))
        #expect(!plane.contains(0, 0, 11.1))
        let points = plane.points([-32.5, -22.75, 10, -40.5, -30.25, 10], count: 2)
        #expect(points.count == 2)
        #expect(abs(points[0].x - 10.5) < 1e-5 && abs(points[0].y - 10.5) < 1e-5)
        #expect(points[1] == CGPoint(x: 0.5, y: 0.5))
    }

    @Test func theOriginOfARotatedPlaneIsTakenAlongItsRowsAndColumns() throws {
        let sagittal = try #require(RTStructContours.Plane(position: [-40, -120, 130], orientation: [0, 1, 0, 0, 0, -1],
                                                            rowSpacing: 0.5, columnSpacing: 0.5, thickness: 1))
        #expect(sagittal.origin == CGPoint(x: -120, y: -130))
        let coronal = try #require(RTStructContours.Plane(position: [-40, -120, 130], orientation: [1, 0, 0, 0, 0, -1],
                                                           rowSpacing: 0.5, columnSpacing: 0.5, thickness: 1))
        #expect(coronal.origin == CGPoint(x: -40, y: -130))
    }

    @Test func aPlaneWithoutThicknessOrPixelSizeIsTakenCareOf() {
        let thin = RTStructContours.Plane(position: [0, 0, 0], orientation: [1, 0, 0, 0, 1, 0], rowSpacing: 1, columnSpacing: 1, thickness: 0)
        #expect(thin?.criterion == 0.1)
        #expect(RTStructContours.Plane(position: [0, 0, 0], orientation: [1, 0, 0, 0, 1, 0], rowSpacing: 1, columnSpacing: 0, thickness: 1) == nil)
        #expect(RTStructContours.Plane(position: [0, 0], orientation: [1, 0, 0, 0, 1, 0], rowSpacing: 1, columnSpacing: 1, thickness: 1) == nil)
    }

    private func slice(_ index: Int, z: Float, series: String = "A", frame: String = "F") throws -> RTStructContours.Image {
        let plane = try #require(RTStructContours.Plane(position: [0, 0, z], orientation: [1, 0, 0, 0, 1, 0],
                                                       rowSpacing: 1, columnSpacing: 1, thickness: 5))
        return RTStructContours.Image(index: index, plane: plane, seriesUID: series, frameUID: frame, sopUID: String(index))
    }

    @Test func intersectingPlanesRequireAllVerticesRegardlessOfStartingPoint() throws {
        let oblique = try #require(RTStructContours.Plane(position: [1.33974596, 0, 5], orientation: [0.866025404, 0, 0.5, 0, 1, 0],
                                                         rowSpacing: 1, columnSpacing: 1, thickness: 5))
        let images = [try slice(1, z: 10),
                      RTStructContours.Image(index: 2, plane: oblique, seriesUID: "B", frameUID: "F", sopUID: "2")]
        #expect(oblique.contains(10, 10, 10))
        #expect(!oblique.contains(30, 10, 10))
        var square: [Float] = [10, 10, 10, 30, 10, 10, 30, 30, 10, 10, 30, 10]
        for _ in 0..<4 {
            let matches = RTStructContours.matchingImages(for: square, in: images, frameUID: "F", referencedSOPs: nil)
            #expect(matches.map(\.index) == [1])
            square = Array(square.dropFirst(3)) + square.prefix(3)
        }
    }

    @Test func overlappingSlicesChooseNearestPerSeriesForPointAndRoundedPolygon() throws {
        let images = try [slice(1, z: 9), slice(2, z: 10), slice(3, z: 11),
                          slice(4, z: 10.1, series: "B"), slice(5, z: 10, series: "C", frame: "G")]
        let polygon: [Float] = [10, 10, 9.9999, 30, 10, 10.0001, 30, 30, 10.0001, 10, 30, 9.9999]
        for coordinates in [polygon, [20, 20, 10]] {
            let matches = RTStructContours.matchingImages(for: coordinates, in: images.reversed(), frameUID: "F", referencedSOPs: nil)
            #expect(matches.map(\.index) == [2, 4])
        }
        for stack in [images, images.reversed()] {
            let midpoint = RTStructContours.matchingImages(for: [20, 20, 10.5], in: stack, frameUID: "F", referencedSOPs: nil)
            #expect(midpoint.map(\.index) == [2, 4])
        }
    }

    @Test func explicitReferencesArePreservedWithoutFallbackOrFrameLeakage() throws {
        let images = try [slice(1, z: 9), slice(2, z: 10), slice(3, z: 11), slice(4, z: 10, frame: "G")]
        let point: [Float] = [20, 20, 10]
        let matches = RTStructContours.matchingImages(for: point, in: images, frameUID: "F", referencedSOPs: ["1", "3", "4"])
        #expect(matches.map(\.index) == [1, 3])
        for references: Set<String> in [[], ["unknown"], ["4"]] {
            #expect(RTStructContours.matchingImages(for: point, in: images, frameUID: "F", referencedSOPs: references).isEmpty)
        }
    }
}
