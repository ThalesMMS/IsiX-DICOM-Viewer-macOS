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
@testable import IsiXSegmentation

// The rules around ITK's region growing, resampling and VTK's outline, with
// values worked out by hand. The comparison with the Objective-C++ the module
// replaced, through ITK and VTK, runs outside the package, in tests/.
@Suite struct ITKRulesTests {

    @Test func aVolumeImportsWholeOrOneSlice() {
        let whole = VolumeImportGeometry.of(width: 4, height: 3, sliceCount: 5, originX: 0.1, originY: -2, originZ: 7,
                                            pixelSpacingX: 0.7, pixelSpacingY: 0.8, sliceInterval: 1.25, slice: -1, halve: false)
        #expect(whole.width == 4 && whole.height == 3 && whole.depth == 5 && whole.voxelOffset == 0 && !whole.halved)
        // Through single precision.
        #expect(whole.origin == [Double(Float(0.1)), -2, 7])
        #expect(whole.spacing == [Double(Float(0.7)), Double(Float(0.8)), 1.25])

        let one = VolumeImportGeometry.of(width: 4, height: 3, sliceCount: 5, originX: 0, originY: 0, originZ: 0,
                                          pixelSpacingX: 1, pixelSpacingY: 1, sliceInterval: 0, slice: 2, halve: true)
        #expect(one.depth == 1 && one.voxelOffset == 24 && !one.halved)
        #expect(one.spacing[2] == Double(Float(0.1)))

        let tilted = VolumeImportGeometry.of(width: 4, height: 3, sliceCount: 2, originX: 0, originY: 0, originZ: 0,
                                             pixelSpacingX: 1, pixelSpacingY: 1, sliceInterval: 2, slice: -2, halve: false)
        #expect(tilted.depth == 2 && tilted.spacing[2] == 1000)

        let halved = VolumeImportGeometry.of(width: 5, height: 4, sliceCount: 4, originX: 0, originY: 0, originZ: 0,
                                             pixelSpacingX: 1, pixelSpacingY: 0.5, sliceInterval: 2, slice: -1, halve: true)
        #expect(halved.halved && halved.width == 2 && halved.height == 2 && halved.depth == 2 && halved.spacing == [2, 1, 4])
        let voxels = (0 ..< 80).map(Float.init)
        let picked = voxels.withUnsafeBufferPointer { VolumeImportGeometry.halvedVoxels($0.baseAddress!, width: 5, height: 4, depth: 4) }
        // Odd x (1, 3), odd y (1, 3), odd z (1, 3).
        #expect(picked == [26, 28, 36, 38, 66, 68, 76, 78])
    }

    @Test func imagesOfSeveralMatricesImportOneAtATime() {
        func slice(_ width: Int, _ height: Int, z: Double, at offset: Int?) -> VolumeImportGeometry.Slice {
            .init(width: width, height: height, originX: Double(width), originY: 2, originZ: z,
                  pixelSpacingX: 100 / Double(width), pixelSpacingY: 0.5, sliceInterval: 3, voxelOffset: offset)
        }
        // A larger localizer before the slices and one after them.
        let mixed = [slice(8, 7, z: 0, at: 0), slice(4, 5, z: 10, at: 56), slice(4, 5, z: 13, at: 76), slice(8, 7, z: 0, at: 96)]
        for whole in [-1, -2] {
            #expect(VolumeImportGeometry.of(slices: mixed, slice: whole, halve: false) == nil)
            #expect(VolumeImportGeometry.of(slices: mixed, slice: whole, halve: true) == nil)
        }
        #expect(VolumeImportGeometry.of(slices: mixed, slice: 2, halve: false)
                == VolumeImportGeometry(width: 4, height: 5, depth: 1, origin: [4, 2, 13], spacing: [25, 0.5, 3], voxelOffset: 76, halved: false))
        #expect(VolumeImportGeometry.of(slices: mixed, slice: 3, halve: false)?.voxelOffset == 96)
        // An image without voxels, and one the series does not have.
        #expect(VolumeImportGeometry.of(slices: [mixed[0], slice(4, 5, z: 10, at: nil)], slice: 1, halve: false) == nil)
        #expect(VolumeImportGeometry.of(slices: mixed, slice: 4, halve: false) == nil)
        #expect(VolumeImportGeometry.of(slices: [], slice: 0, halve: false) == nil)

        // Images of one matrix are placed as the first one, whatever each says.
        let volume = [slice(4, 5, z: 10, at: nil), slice(4, 5, z: 13, at: 7), slice(4, 5, z: 16, at: nil)]
        for (index, halve) in [(-1, false), (-1, true), (-2, false), (0, false), (1, false), (2, true)] {
            #expect(VolumeImportGeometry.of(slices: volume, slice: index, halve: halve)
                    == VolumeImportGeometry.of(width: 4, height: 5, sliceCount: 3, originX: 4, originY: 2, originZ: 10, pixelSpacingX: 25,
                                               pixelSpacingY: 0.5, sliceInterval: 3, slice: index, halve: halve))
        }
    }

    @Test func algorithmsChooseTheirFilter() {
        let values: [Float] = [100, 300, 2.9]
        let float: (Int) -> Float = { values[$0] }
        let integer: (Int) -> Int32 = { Int32(values[$0]) }
        #expect(RegionGrowingFilter.of(algorithm: 0, float: float, integer: integer, seedValue: { 250 })
                == .connectedThreshold(lower: 200, upper: 300))
        #expect(RegionGrowingFilter.of(algorithm: 1, float: float, integer: integer, seedValue: { 0 })
                == .connectedThreshold(lower: 100, upper: 300))
        #expect(RegionGrowingFilter.of(algorithm: 2, float: float, integer: integer, seedValue: { 0 })
                == .neighborhoodConnected(lower: 100, upper: 300, radius: 2))
        #expect(RegionGrowingFilter.of(algorithm: 3, float: float, integer: integer, seedValue: { 0 })
                == .confidenceConnected(multiplier: 100, iterations: 300, radius: 2))
        #expect(RegionGrowingFilter.of(algorithm: 4, float: float, integer: integer, seedValue: { 0 }) == nil)
        #expect(RegionGrowingFilter.seed(x: 12.9, y: -0.5, slice: -1, currentImage: 7) == (12, 0, 7))
        #expect(RegionGrowingFilter.seed(x: .nan, y: 3, slice: 4, currentImage: 7) == (0, 3, 0))
    }

    @Test func aSeedStaysOnTheImageClicked() {
        // Clicked on image 40, image 60 shown: the volume grows from 40, one slice in the image shown.
        #expect(RegionGrowingFilter.seedImage(slice: -1, clicked: 40, shown: 60) == 40)
        #expect(RegionGrowingFilter.seedImage(slice: 60, clicked: 40, shown: 60) == 60)
        // A seed whose image nobody gave, as the plug-ins' selector takes it.
        #expect(RegionGrowingFilter.seedImage(slice: -1, clicked: nil, shown: 60) == 60)
        let image = RegionGrowingFilter.seedImage(slice: -1, clicked: 40, shown: 60)
        #expect(RegionGrowingFilter.seed(x: 12.9, y: 7, slice: -1, currentImage: image) == (12, 7, 40))
    }

    @Test func aClickedImageIsForgottenWithItsSeries() throws {
        final class Image {}
        let first = (0..<4).map { _ in Image() }, second = (0..<4).map { _ in Image() }
        let clicked = try #require(RegionGrowingClickedImage(point: CGPoint(x: 3, y: 5), slice: 2, movie: 1, of: second))
        #expect(clicked.slice == 2 && clicked.point == CGPoint(x: 3, y: 5))
        #expect(clicked.isStill { [first, second][$0] })
        // Another series, the same images in another order, a slice less.
        #expect(!clicked.isStill { [second, first][$0] })
        #expect(!clicked.isStill { [first, Array(second.reversed())][$0] })
        #expect(!clicked.isStill { [first, Array(second.dropLast())][$0] })
        #expect(!clicked.isStill { _ in [] })
        #expect(RegionGrowingClickedImage(point: .zero, slice: 4, movie: 0, of: first) == nil)
    }

    @Test func resultsCoverTheirSlices() {
        #expect(RegionGrowingResult.slices(slice: -1, sliceCount: 3) == 0 ..< 3)
        #expect(RegionGrowingResult.slices(slice: 5, sliceCount: 9) == 5 ..< 6)
        #expect(RegionGrowingResult.maskPlane(slice: -1, resultSlice: 4) == 4)
        #expect(RegionGrowingResult.maskPlane(slice: 3, resultSlice: 3) == 0)
        #expect(RegionGrowingResult.previewColour == (43908, 58981, 38010))
        #expect(!RegionGrowingResult.mergesVolume(name: "Preview", previewName: "Preview", merge: true))
        #expect(RegionGrowingResult.mergesSlice(name: "Liver", previewName: "Preview", merge: true))
    }

    @Test func outlinesAreOrderedAndThinned() {
        #expect(ContourTracing.pointOrder(lineCount: 5) == [0, 2, 4, 3, 1])
        #expect(ContourTracing.pointOrder(lineCount: 6) == [0, 2, 4, 5, 3, 1])
        #expect(ContourTracing.pointOrder(lineCount: 0) == [])
        #expect(!ContourTracing.makesPolygon(lineCount: 3) && ContourTracing.makesPolygon(lineCount: 4))
        #expect(ContourTracing.resolution(pointCount: 250, numPoints: 100) == 3)
        #expect(ContourTracing.resolution(pointCount: 80, numPoints: 100) == 1)
        #expect(ContourTracing.resolution(pointCount: 250, numPoints: 0) == 1)
        #expect(ContourTracing.resolution(pointCount: 401, numPoints: 200, resolution: 5) == 5)
        // From the end: 9 and 8 go, then 6 and 5, 3 and 2, and 0 while more than three are left.
        #expect(ContourTracing.keptIndices(count: 10, resolution: 3) == [1, 4, 7])
        #expect(ContourTracing.keptIndices(count: 5, resolution: 4) == [0, 1, 2])
        #expect(ContourTracing.keptIndices(count: 5, resolution: 1) == [0, 1, 2, 3, 4])
        var mask = [UInt8](repeating: 255, count: 12)
        mask.withUnsafeMutableBufferPointer { ContourTracing.clearBorder($0.baseAddress!, width: 4, height: 3) }
        #expect(mask == [0, 0, 0, 0, 0, 255, 255, 0, 0, 0, 0, 0])
    }

    @Test func resamplingGridFollowsTheReference() {
        let axial = [1.0, 0, 0, 0, 1, 0, 0, 0, 1]
        let coronal = [1.0, 0, 0, 0, 0, -1, 0, 1, 0]
        #expect(AffineResampleGrid.rotated([1, 2, 3], by: coronal) == [1, -3, 2])
        let rescaled = AffineResampleGrid.grid(rescale: true, imageCount: 4, referenceOrigin: [1, 2, 3], referenceOrientation: axial,
                                               referenceWidth: 64, referenceHeight: 32, referenceSpacingX: 0.5, referenceSpacingY: 0.6,
                                               referenceInterval: 2, originalWidth: 16, originalHeight: 8,
                                               originalSpacingX: 1, originalSpacingY: 1.5)
        #expect(rescaled.origin == [1, 2, 3] && rescaled.spacing == [0.5, 0.6, 2] && rescaled.size == [64, 32, 4])
        #expect(rescaled.byteCount == 4 * 32 * 64 * 4)
        let kept = AffineResampleGrid.grid(rescale: false, imageCount: 1, referenceOrigin: [0, 0, 0], referenceOrientation: axial,
                                           referenceWidth: 64, referenceHeight: 32, referenceSpacingX: 0.5, referenceSpacingY: 0.6,
                                           referenceInterval: 2, originalWidth: 16, originalHeight: 8,
                                           originalSpacingX: 1, originalSpacingY: 1.5)
        // The reference goes 31.5 mm and 18.6 mm from its first pixel to its last.
        #expect(kept.spacing == [1, 1.5, 1] && kept.size == [33, 14, 1])
    }

    /// A PET of 168 x 4.07 mm on a coronal CT of the body, an MR of 180 mm on
    /// sagittal slices of 358 mm, and a moving series larger than the reference:
    /// at the moving series' pixels, the grid ends on the reference's last pixel
    /// or less than one pixel after it.
    @Test(arguments: [(512, 326, 0.977, 3.0, 168, 4.07), (512, 512, 0.7, 0.7, 256, 0.703125), (64, 64, 0.5, 0.5, 512, 0.977),
                      (100, 7, 0.1, 0.7, 40, 0.1), (1, 1, 0.5, 0.5, 16, 1)])
    func resamplingGridCoversTheReference(width: Int, height: Int, spacingX: Double, spacingY: Double, matrix: Int, spacing: Double) {
        let grid = AffineResampleGrid.grid(rescale: false, imageCount: 3, referenceOrigin: [-250, 10, 900],
                                           referenceOrientation: [1, 0, 0, 0, 0, -1, 0, 1, 0],
                                           referenceWidth: width, referenceHeight: height, referenceSpacingX: spacingX, referenceSpacingY: spacingY,
                                           referenceInterval: 2, originalWidth: matrix, originalHeight: matrix,
                                           originalSpacingX: spacing, originalSpacingY: spacing)
        #expect(grid.spacing == [spacing, spacing, 2] && grid.origin == [-250, -900, 10] && grid.size[2] == 3)
        for (pixels, reach) in [(grid.size[0], Double(width - 1) * spacingX), (grid.size[1], Double(height - 1) * spacingY)] {
            let end = Double(pixels - 1) * spacing
            #expect(end > reach - 0.002 * spacing && end < reach + spacing)
        }
        #expect(grid.byteCount == grid.size[0] * grid.size[1] * 3 * 4)
    }

    @Test func resamplingGridTooLargeToCount() {
        let grid = AffineResampleGrid(origin: [0, 0, 0], spacing: [1, 1, 1], size: [1 << 31, 1 << 31, 4])
        #expect(grid.byteCount == -1)
    }

    @Test func structuringElementsAreDiscs() {
        #expect(MorphologyKernel.side(radius: 1) == 3 && MorphologyKernel.side(radius: 4) == 9)
        #expect(MorphologyKernel.erosion(side: 3) == [0, 255, 0, 255, 255, 255, 0, 255, 0])
        #expect(MorphologyKernel.dilation(side: 3) == [255, 0, 255, 0, 0, 0, 255, 0, 255])
        // Radius 2: the 3 x 3 square inside the 5 x 5 window.
        let five = MorphologyKernel.erosion(side: 5)
        #expect(five.filter { $0 == 255 }.count == 9 && five[0] == 0 && five[12] == 255 && five[6] == 255)
        #expect(MorphologyKernel.erosion(side: 1) == [0])
    }
}
