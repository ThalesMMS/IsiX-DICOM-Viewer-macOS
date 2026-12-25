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
@testable import IsiXImaging

/// The parsing of the formats that are not DICOM on its own. The comparison with
/// the Objective-C reading it replaced is tests/test-dcmpix-non-dicom-formats.py.
struct NonDICOMFormatsTests {
    private func analyzeHeader(datatype: Int16, width: Int16, height: Int16, bigEndian: Bool) -> Data {
        var data = Data(count: 348)
        func put16(_ value: Int16, _ offset: Int) {
            let v = bigEndian ? UInt16(bitPattern: value).bigEndian : UInt16(bitPattern: value).littleEndian
            withUnsafeBytes(of: v) { data.replaceSubrange(offset..<offset + 2, with: $0) }
        }
        func putFloat(_ value: Float, _ offset: Int) {
            let v = bigEndian ? value.bitPattern.bigEndian : value.bitPattern.littleEndian
            withUnsafeBytes(of: v) { data.replaceSubrange(offset..<offset + 4, with: $0) }
        }
        put16(4, 40)
        put16(width, 42)
        put16(height, 44)
        put16(datatype, 70)
        putFloat(0.75, 80)
        putFloat(1.25, 84)
        putFloat(3, 88)
        return data
    }

    @Test func anAnalyzeHeaderInTheOtherByteOrderIsSwapped() throws {
        let header = try #require(AnalyzeHeader(analyzeHeader(datatype: 4, width: 3, height: 2, bigEndian: true)))
        #expect(header.swapsBytes && header.width == 3 && header.height == 2 && header.datatype == 4)
        #expect(header.pixelSpacingX == 0.75 && header.pixelSpacingY == 1.25 && header.sliceThickness == 3)
        #expect(AnalyzeHeader(Data(count: 100)) == nil)
    }

    /// `values` as the voxels of an `.img`.
    private func voxels<T: FixedWidthInteger>(_ values: [T], bigEndian: Bool) -> Data {
        values.reduce(into: Data()) { data, value in
            withUnsafeBytes(of: bigEndian ? value.bigEndian : value.littleEndian) { data.append(contentsOf: $0) }
        }
    }

    @Test(arguments: [false, true]) func anAnalyzeFrameHasTheValuesOfItsFile(bigEndian: Bool) throws {
        func frame(_ number: Int, _ datatype: Int16, _ image: Data) throws -> AnalyzeImage.Frame {
            let header = try #require(AnalyzeHeader(analyzeHeader(datatype: datatype, width: 2, height: 2, bigEndian: bigEndian)))
            return AnalyzeImage.frame(number, of: image, header: header, name: "a.hdr")
        }
        // Integers of 32 bits past those of 16, which they were cut to.
        let integers = voxels([1, 2, 3, 4, 40_000, 70_000, -5, -16_000_000] as [Int32], bigEndian: bigEndian)
        #expect(try frame(1, 8, integers).pixels == [40_000, 70_000, -5, -16_000_000])
        let short = try frame(2, 8, integers)
        #expect(short.pixels == nil && short.messages == ["---- Analyze: a.hdr is shorter than frame 2 needs"])
        // Doubles, which were an image of zeros.
        let doubles = voxels([9, 9, 9, 9, 1.5, -2.5, 1e-3, 123_456.75].map(\Double.bitPattern), bigEndian: bigEndian)
        let read = try frame(1, 64, doubles)
        #expect(read.pixels == [1.5, -2.5, 1e-3, 123_456.75] && read.messages.isEmpty)
        #expect(try frame(0, 4, voxels([-30_000, 32_767, 0, 1] as [Int16], bigEndian: bigEndian)).pixels == [-30_000, 32_767, 0, 1])
        #expect(try frame(0, 2, Data([0, 127, 128, 255])).pixels == [0, 127, 128, 255])
    }

    @Test func anAnalyzeFrameOfAnotherDatatypeIsNotShown() throws {
        // A bit, complex, RGB and a datatype there is not.
        for datatype: Int16 in [1, 32, 128, 999] {
            let header = try #require(AnalyzeHeader(analyzeHeader(datatype: datatype, width: 2, height: 1, bigEndian: false)))
            let frame = AnalyzeImage.frame(0, of: Data(count: 64), header: header, name: "a.hdr")
            #expect(frame.pixels == nil && frame.messages == ["---- Analyze: a.hdr holds datatype \(datatype), which is not shown"])
        }
    }

    @Test func anAnalyzeMapWithVoxelsThatAreNotFiniteHasAWindow() throws {
        let header = try #require(AnalyzeHeader(analyzeHeader(datatype: 16, width: 3, height: 2, bigEndian: false)))
        let image = voxels([1, .nan, 3, 4, .infinity, -.infinity].map(\Float.bitPattern), bigEndian: false)
        var pixels = try #require(AnalyzeImage.frame(0, of: image, header: header, name: "a.hdr").pixels)
        #expect(pixels[0] == 1 && pixels[1].isNaN && pixels[2...3] == [3, 4])
        // As the viewer takes them.
        let measured = try #require(QuantitativeFrame.fillingHoles(in: &pixels, width: 3, height: 2))
        #expect(pixels == [1, 1, 3, 4, 1, 1] && measured.reading(x: 1, y: 0) == .missing)
        let window = ImageWindow.full(pixels, count: 6, isRGB: false)
        #expect(window.level == 2.5 && window.width == 3)
    }

    @Test func anAnalyzeFrameIsReadFromItsPlaceInTheFile() throws {
        let header = try #require(AnalyzeHeader(analyzeHeader(datatype: 4, width: 2, height: 1, bigEndian: false)))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).img")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([1, 0, 2, 0, 3, 0, 4, 0, 5, 0]).write(to: file)
        #expect(AnalyzeImage.frame(0, ofFileAt: file.path, header: header, name: "a.hdr").pixels == [1, 2])
        #expect(AnalyzeImage.frame(1, ofFileAt: file.path, header: header, name: "a.hdr").pixels == [3, 4])
        let short = AnalyzeImage.frame(2, ofFileAt: file.path, header: header, name: "a.hdr")
        #expect(short.pixels == nil && short.messages == ["---- Analyze: a.hdr is shorter than frame 2 needs"])
    }

    @Test func theFramesOfAStackGoThroughItsVolumes() {
        let stack = VolumeStack(dimensions: [4, 64, 64, 36, 200, 1, 1, 1])
        #expect(stack.slices == 36 && stack.volumes == 200 && stack.frames == 7_200 && stack.components == 1)
        #expect(stack.slice(ofFrame: 35) == 35 && stack.slice(ofFrame: 36) == 0 && stack.slice(ofFrame: 7_199) == 35)
        // A dimension out of use, null or negative is one; what a voxel holds makes no frames.
        #expect(VolumeStack(dimensions: [3, 4, 4, 5, 9, 9, 9, 9]) == VolumeStack(dimensions: [4, 4, 4, 5, 0, 1, 1, 1]))
        #expect(VolumeStack(dimensions: [4, 4, 4, -5, -3, 1, 1, 1]).frames == 1)
        let vectors = VolumeStack(dimensions: [5, 4, 4, 5, 1, 3, 1, 1])
        #expect(vectors.frames == 5 && vectors.components == 3)
        #expect(VolumeStack(dimensions: [7] + [Int16](repeating: .max, count: 7)).frames <= Int(Int32.max))
    }

    @Test func sliceLocationsStartAgainWithEachVolume() {
        let stack = VolumeStack(dimensions: [4, 4, 4, 3, 2, 1, 1, 1])
        #expect(stack.sliceLocations(interval: 2.5) == [0, 2.5, 5, 0, 2.5, 5])
        #expect(stack.sliceLocations(interval: 0) == [0, 1, 2, 0, 1, 2])
        #expect(stack.sliceLocations(interval: .nan) == [0, 1, 2, 0, 1, 2])
        #expect(stack.sliceLocations(interval: 2.5) { 10 - 3 * Double($0) } == [10, 7, 4, 10, 7, 4])
        // Slices that a location does not tell apart would be a volume each.
        #expect(stack.sliceLocations(interval: 2.5) { _ in 0 } == [0, 2.5, 5, 0, 2.5, 5])
        #expect(SeriesSplitting.movieGroups(sliceLocations: stack.sliceLocations(interval: 2.5)) == [[0, 1, 2], [3, 4, 5]])
    }

    @Test func anAnalyzeFloatFrameInEitherByteOrderHasTheSameValues() throws {
        let values: [Float] = [-1.5, 300.25, 0, 1e-3]
        var frames: [[Float]?] = []
        for bigEndian in [false, true] {
            let header = try #require(AnalyzeHeader(analyzeHeader(datatype: 16, width: 2, height: 2, bigEndian: bigEndian)))
            var image = Data()
            for value in values {
                let bits = bigEndian ? value.bitPattern.bigEndian : value.bitPattern.littleEndian
                withUnsafeBytes(of: bits) { image.append(contentsOf: $0) }
            }
            frames.append(AnalyzeImage.frame(0, of: image, header: header, name: "f.hdr").pixels)
        }
        #expect(frames == [values, values])
    }

    @Test func theNIfTIPlacementFollowsTheAxes() {
        // Identity: i left to right, j posterior to anterior: axial, both flipped.
        let axial = NIfTIImage.placement(i: NIfTIImage.leftToRight, j: NIfTIImage.posteriorToAnterior)
        #expect(axial == .init(stackAxis: 2, turns: 0, secondRowFromThird: false, flipsColumns: true, flipsRows: true))
        let sagittal = NIfTIImage.placement(i: NIfTIImage.anteriorToPosterior, j: NIfTIImage.superiorToInferior)
        #expect(sagittal.stackAxis == 0 && sagittal.turns == 2 && sagittal.flipsRows && !sagittal.flipsColumns)
        let coronal = NIfTIImage.placement(i: NIfTIImage.rightToLeft, j: NIfTIImage.inferiorToSuperior)
        #expect(coronal.stackAxis == 1 && coronal.secondRowFromThird && !coronal.flipsColumns && !coronal.flipsRows)
        #expect(NIfTIImage.placement(i: 0, j: 0) == .init(stackAxis: nil, turns: 0, secondRowFromThird: false,
                                                          flipsColumns: false, flipsRows: false))
    }

    @Test func nIfTIScaleAppliesOnlyToScalarDisplayValues() {
        let raw: [Int16] = [0, 512, 1024, 1500]
        var values = [Float](repeating: 0, count: raw.count)
        raw.withUnsafeBytes { bytes in
            let samples = bytes.baseAddress!
            #expect(NIfTIImage.scaledFloats(samples, datatype: 4, count: 4, slope: 2, intercept: -1024, into: &values))
            #expect(values == [-1024, 0, 1024, 1976])
            #expect(NIfTIImage.scaledFloats(samples, datatype: 4, count: 4, slope: 0, intercept: -1024, into: &values))
            #expect(values == [0, 512, 1024, 1500])
            #expect(NIfTIImage.floats(samples, datatype: 4, count: 4, into: &values))
            #expect(values == [0, 512, 1024, 1500])
            #expect(!NIfTIImage.scaledFloats(samples, datatype: 128, count: 1, slope: 2, intercept: -1024, into: &values))
        }
        let floating: [Float] = [0, 512, 1024, 1500]
        #expect(NIfTIImage.scaledFloats(floating, datatype: 16, count: 4, slope: -0.5, intercept: 10, into: &values))
        #expect(values == [10, -246, -502, -740])
        let wide: [Int32] = [16777217, 16777218, 16777219, 16777220]
        #expect(NIfTIImage.scaledFloats(wide, datatype: 8, count: 4, slope: 1, intercept: -16777216, into: &values))
        #expect(values == [1, 2, 3, 4])
    }

    @Test func nIfTIUsesOnlySpatialUnitsAndKeepsAnUnknownPosition() {
        let spacing = SIMD3<Float>(0.75, 1.25, 2.5)
        for (units, multiplier): (Int32, Float) in [(9, 0.001), (10, 1), (11, 1000), (0, 1), (16, 1)] {
            let geometry = NIfTIImage.geometry(pixdim: spacing * multiplier, units: units, frame: 2, qform: nil, sform: nil)
            #expect(abs(geometry.spacing.x - 0.75) < 0.000001)
            #expect(abs(geometry.spacing.y - 1.25) < 0.000001)
            #expect(abs(geometry.spacing.z - 2.5) < 0.000001)
            #expect(geometry.interval == geometry.spacing.z)
            #expect(geometry.origin == nil && geometry.orientation == nil)
        }
    }

    @Test func nIfTIQformPreservesTranslationAndNegativeSliceDirection() {
        let q: [Float] = [-750, 0, 0, 3000, 0, -1250, 0, -4000, 0, 0, -2500, 5000]
        let s: [Float] = [750, 0, 0, 0, 0, 1250, 0, 0, 0, 0, 2500, 0]
        for frame in 0..<3 {
            let geometry = NIfTIImage.geometry(pixdim: .zero, units: 11, frame: frame, qform: q, sform: s)
            #expect(geometry.spacing == SIMD3(0.75, 1.25, 2.5))
            #expect(geometry.origin == SIMD3(-3, 4, 5 - 2.5 * Double(frame)))
            #expect(geometry.orientation == [1, 0, 0, 0, 1, 0])
            #expect(geometry.interval == -2.5)
        }
    }

    @Test func nIfTISformPreservesObliquePlanesAndFullFrameStep() throws {
        let s: [Float] = [-0.75, 0, 0, 8, 0, -1, 1.5, -6, 0, 0.75, 2, 10]
        let badQ = [Float](repeating: 0, count: 12)
        let geometry = NIfTIImage.geometry(pixdim: .zero, units: 2, frame: 2, qform: badQ, sform: s)
        #expect(geometry.spacing == SIMD3(0.75, 1.25, 2.5))
        #expect(geometry.origin == SIMD3(-8, 3, 14))
        let orientation = try #require(geometry.orientation)
        #expect(orientation == [1, 0, 0, 0, 0.8, 0.6])
        #expect(abs(geometry.interval - 2.5) < 0.000001)
    }

    @Test func nIfTIVoxelsBecomeFloatsOrColour() {
        let values: [UInt16] = [0, 40_000, 65_535]
        var floats = [Float](repeating: 0, count: 3)
        #expect(values.withUnsafeBytes { NIfTIImage.floats($0.baseAddress!, datatype: 512, count: 3, into: &floats) })
        #expect(floats == [0, 40_000, 65_535])
        #expect(!values.withUnsafeBytes { NIfTIImage.floats($0.baseAddress!, datatype: 32, count: 1, into: &floats) })
        let rgb: [UInt8] = [1, 2, 3, 4, 5, 6]
        var argb = [UInt8](repeating: 9, count: 8)
        NIfTIImage.argb(rgb, count: 2, into: &argb)
        #expect(argb == [0, 1, 2, 3, 0, 4, 5, 6])
        #expect(NIfTIImage.isNIfTI(magic: (110, 43, 49, 0)) && !NIfTIImage.isNIfTI(magic: (0, 0, 0, 0)))
        #expect(!NIfTIImage.dataFileHoldsVoxels(fileSize: 351, offset: 352, voxels: 0, bytesPerVoxel: 2))
        #expect(NIfTIImage.dataFileHoldsVoxels(fileSize: 362, offset: 352, voxels: 5, bytesPerVoxel: 2))
    }

    @Test func bioradNotesGiveTheSpacingAndEachNoteIsReadOnce() {
        var file = Data(count: 76)
        file.replaceSubrange(0..<6, with: [2, 0, 1, 0, 1, 0])
        file.replaceSubrange(14..<16, with: [1, 0])
        file.append(contentsOf: [10, 20])
        for text in ["AXIS_2 001 0 2.5e-01 microns", "Z_CORRECT_FACTOR = 0.5 0"] {
            file.append(Data(count: 16))
            file.append(text.data(using: .isoLatin1)!.padded(to: 80))
        }
        let bytes = NonDICOMFileBytes(file)
        let pic = BioradImage(header: bytes)
        #expect(pic.width == 2 && pic.height == 1 && pic.bytesPerPixel == 1)
        #expect(pic.samples(bytes, frame: 0, width: 2, height: 1) == [10, 20])
        let notes = pic.notes(bytes, width: 2, height: 1)
        #expect(notes.pixelSpacingX == 0.25 && notes.zCorrection == Double(Float(0.5)))
        #expect(notes.messages == ["Set zCorrection factor = 0.500000"])
    }

    @Test func bioradSixteenBitSamplesAreUnsigned() {
        var file = Data(count: 76)
        file.replaceSubrange(0..<6, with: [2, 0, 1, 0, 1, 0])
        file.append(contentsOf: [0x40, 0x9C, 0xFF, 0xFF])  // 40 000 and 65 535, little endian
        let bytes = NonDICOMFileBytes(file)
        let pic = BioradImage(header: bytes)
        #expect(pic.bytesPerPixel == 2)
        #expect(pic.samples(bytes, frame: 0, width: 2, height: 1) == [40_000, 65_535])
    }

    @Test func tiffColourOfGreyPixelsTurnsBackIntoGrey() throws {
        let rgba: [UInt8] = [7, 7, 7, 255, 9, 9, 9, 255]
        let grey = try #require(TIFFSamples(columns: 2, rows: 1, orientation: 1, bits: 8, sampleFormat: 1,
                                            samples: 4, planar: 1, photometric: 2))
        var values = [Float](repeating: 0, count: 2)
        let rgb = grey.convert(rgba, into: &values, width: 2, height: 1)
        #expect(!rgb && values == [7, 9])
    }

    @Test func tiffFloatsAreTheValuesOfTheFile() throws {
        let floats: [Float] = [-1, 1, 3, 0, 2, -1]
        let page = try #require(TIFFSamples(columns: 3, rows: 2, orientation: 2, bits: 32, sampleFormat: 3,
                                            samples: 1, planar: 1, photometric: 1))
        var values = [Float](repeating: 0, count: 4)
        let rgb = page.convert(floats, into: &values, width: 2, height: 2)
        #expect(!rgb && values == [3, 1, -1, 2])

        // Negative values, small fractions and a constant page, in every orientation.
        let places = [[0, 1, 2, 3, 4, 5], [2, 1, 0, 5, 4, 3], [5, 4, 3, 2, 1, 0], [3, 4, 5, 0, 1, 2],
                      [0, 3, 1, 4, 2, 5], [3, 0, 4, 1, 5, 2], [5, 2, 4, 1, 3, 0], [2, 5, 1, 4, 0, 3]]
        for written: [Float] in [[-1024, 0, 60, 3071, -0.5, 1e6], [0, 0.0008, 0.0030, 0.0012, 1e-7, -0.0008],
                                 [5, 5, 5, 5, 5, 5]] {
            for (index, order) in places.enumerated() {
                let page = try #require(TIFFSamples(columns: 3, rows: 2, orientation: UInt16(index + 1), bits: 32,
                                                    sampleFormat: 3, samples: 1, planar: 1, photometric: 1))
                var values = [Float](repeating: -9, count: 6)
                let rgb = page.convert(written, into: &values, width: page.width, height: page.height)
                #expect(!rgb && values == order.map { written[$0] })
            }
        }
    }

    @Test func tiffFloatsThatAreNoNumberLeaveAFiniteWindow() throws {
        let written: [Float] = [-2, .nan, 0.25, .infinity, 6, -.infinity]
        let page = try #require(TIFFSamples(columns: 6, rows: 1, orientation: 1, bits: 32, sampleFormat: 3,
                                            samples: 1, planar: 1, photometric: 1))
        var values = [Float](repeating: -9, count: 6)
        let rgb = page.convert(written, into: &values, width: 6, height: 1)
        #expect(!rgb && values == [-2, 0, 0.25, 0, 6, 0])
        let window = ImageWindow.full(values, count: 6, isRGB: false)
        #expect(window.level == 2 && window.width == 8)
    }

    @Test func tiffOrientationAppliesToSignedSamples() throws {
        let bytes: [Int8] = [-128, -1, 0, 1, 64, 127]
        let expected: [[Float]] = [
            [-128, -1, 0, 1, 64, 127], [0, -1, -128, 127, 64, 1],
            [127, 64, 1, 0, -1, -128], [1, 64, 127, -128, -1, 0],
            [-128, 1, -1, 64, 0, 127], [1, -128, 64, -1, 127, 0],
            [127, 0, 64, -1, 1, -128], [0, 127, -1, 64, -128, 1],
        ]
        for (index, pixels) in expected.enumerated() {
            let page = try #require(TIFFSamples(columns: 3, rows: 2, orientation: UInt16(index + 1), bits: 8,
                                                sampleFormat: 2, samples: 1, planar: 1, photometric: 1))
            #expect(page.width == (index < 4 ? 3 : 2))
            #expect(page.height == (index < 4 ? 2 : 3))
            var values = [Float](repeating: 0, count: 6)
            let rgb = page.convert(bytes, into: &values, width: page.width, height: page.height)
            #expect(!rgb && values == pixels)
        }
    }

    @Test func aChannelOfACompressedLSMPageIsTheOneOfItsPlaneOrOfItsPixels() throws {
        // 3 x 2 pixels of 16 bits, three channels in each pixel.
        let raster: [UInt16] = (0..<18).map { UInt16(1000 * ($0 % 3) + $0 / 3) }
        for channel in 0..<3 {
            let page = try #require(LSMImage.CompressedPage(columns: 3, rows: 2, bits: 16, samples: 3, planar: 1,
                                                            channel: channel, datatype: 2))
            #expect(page.plane == 0 && page.planeBytes == 36)
            let samples = try #require(page.samples(raster, width: 3, height: 2))
            guard case .samples(let shorts) = LSMImage.pixels(NonDICOMFileBytes(samples), datatype: 2, at: 0, count: 6) else {
                Issue.record("16 bits are not samples")
                return
            }
            #expect(shorts == (0..<6).map { UInt16(1000 * channel + $0) })
        }
        // A plane a channel; the place of a volume takes the start of each row.
        let page = try #require(LSMImage.CompressedPage(columns: 3, rows: 2, bits: 8, samples: 2, planar: 2, channel: 1, datatype: 1))
        #expect(page.plane == 1 && page.planeBytes == 6)
        let plane: [UInt8] = [1, 2, 3, 4, 5, 6]
        #expect(page.samples(plane, width: 2, height: 2) == Data([1, 2, 4, 5]))
        #expect(page.samples(plane, width: 4, height: 2) == nil && page.samples(plane, width: 3, height: 3) == nil)
    }

    @Test func anArrangementOfACompressedLSMThatIsNotReadIsRefused() {
        func page(bits: UInt16 = 8, samples: UInt16 = 3, planar: UInt16 = 2, channel: Int = 0, datatype: Int32 = 1,
                  columns: UInt32 = 3) -> LSMImage.CompressedPage? {
            LSMImage.CompressedPage(columns: columns, rows: 2, bits: bits, samples: samples, planar: planar, channel: channel,
                                    datatype: datatype)
        }
        #expect(page() != nil && page(bits: 32, datatype: 5) != nil)
        #expect(page(bits: 16) == nil && page(bits: 8, datatype: 2) == nil && page(bits: 12, datatype: 2) == nil)
        #expect(page(channel: 3) == nil && page(channel: -1) == nil && page(planar: 3) == nil && page(columns: 0) == nil)
        var layout = LSMImage.Layout()
        #expect(!layout.isCompressed)
        layout.compression = 1
        #expect(!layout.isCompressed)
        layout.compression = 5
        #expect(layout.isCompressed)
    }

    /// A picture of `values`, big-endian as a PNG has them, `width` pixels a row.
    private func picture(_ values: [UInt16], width: Int, channels: Int = 1, alpha: CGImageAlphaInfo = .none,
                         space: CFString = CGColorSpace.genericGrayGamma2_2) throws -> CGImage {
        let data = values.map(\.bigEndian).withUnsafeBytes { Data($0) }
        let space = try #require(CGColorSpace(name: space)), provider = try #require(CGDataProvider(data: data as CFData))
        return try #require(CGImage(width: width, height: values.count / channels / width, bitsPerComponent: 16,
                                    bitsPerPixel: 16 * channels, bytesPerRow: 2 * channels * width,
                                    space: space,
                                    bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue | CGBitmapInfo.byteOrder16Big.rawValue),
                                    provider: provider, decode: nil,
                                    shouldInterpolate: true, intent: .defaultIntent))
    }

    @Test func aDeepGreyPictureKeepsEveryValueOfItsFile() throws {
        let written = (0..<4096).map { UInt16($0) }
        for space in [CGColorSpace.genericGrayGamma2_2, CGColorSpace.linearGray] {
            // 61 columns: rows that the context may pad. The last values are of the high range.
            let values = Array(written.prefix(61 * 67)) + (0..<61).map { UInt16(65_535 - $0) }
            for (samples, width) in [(written, 64), (values, 61)] {
                let image = try picture(samples, width: width, space: space)
                #expect(GreyImages.isDeep(image))
                var read = [Float](repeating: -1, count: samples.count)
                let drawn = GreyImages.draw(image, width: width, height: samples.count / width, into: &read)
                #expect(drawn && read == samples.map(Float.init))
            }
        }
        // At 8 bits a component 17 tones were left of the 4096.
        var argb = [UInt8](repeating: 0, count: 4096 * 4)
        let image = try picture(written, width: 64)
        #expect(argb.withUnsafeMutableBytes { ARGBImages.draw(image, width: 64, height: 64, into: $0.baseAddress!) })
        #expect(Set(stride(from: 1, to: argb.count, by: 4).map { argb[$0] }).count == 17)
    }

    @Test func onlyAnOpaqueGreyPictureOfMoreThanEightBitsIsDeep() throws {
        let transparent = try picture([1, 65_535, 2, 65_535], width: 2, channels: 2, alpha: .last)
        let colour = try picture([1, 2, 3, 4, 5, 6], width: 2, channels: 3, space: CGColorSpace.sRGB)
        let bytes = try #require(CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 2,
                                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.makeImage())
        #expect(!GreyImages.isDeep(transparent) && !GreyImages.isDeep(colour) && !GreyImages.isDeep(bytes))
        let grey = try picture([1, 2], width: 2)
        var untouched: [Float] = [9, 9]
        #expect(!GreyImages.draw(grey, width: 0, height: 1, into: &untouched) && untouched == [9, 9])
    }

    @Test func ybrFullBecomesRGBAndAPlanarKindOtherThanFullIsRefused() throws {
        let ybr: [UInt8] = [235, 128, 128, 16, 128, 128]
        let rgb = try #require(YBRConversion.rgb(ybr, width: 2, height: 1, kind: YBRConversion.full, planar: 0))
        defer { free(rgb) }
        #expect(Array(UnsafeBufferPointer(start: rgb, count: 6)) == [255, 255, 255, 0, 0, 0])
        #expect(YBRConversion.rgb(ybr, width: 2, height: 1, kind: YBRConversion.partial422, planar: 1) == nil)
    }

    @Test func aReadPastTheEndCopiesWhatIsThere() {
        let file = NonDICOMFileBytes(Data([1, 2, 3]))
        var buffer: [UInt8] = [9, 9, 9, 9]
        #expect(buffer.withUnsafeMutableBytes { file.read($0.baseAddress!, at: 1, count: 4) } == 2)
        #expect(buffer == [2, 3, 9, 9])
        // As fread into a variable already holding the fallback: only the low byte is replaced.
        #expect(file.uint16(at: 2, fallback: 0x0102) == 0x0103)
    }

    /// `data` in a file, for the time of `body`.
    private func withFile<T>(_ data: Data, _ body: (String) throws -> T) throws -> T {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        return try body(file.path)
    }

    /// An LSM of 16 bits, 32 x 32 pixels: for each frame an image, a strip a
    /// channel, and a thumbnail, whose directory has no more than its type. The
    /// directories come first; sample i of a channel is 700 * frame + 100 * channel + i.
    private func lsm(frames: Int, channels: Int) -> Data {
        func put<T: FixedWidthInteger>(_ value: T, _ data: inout Data) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let image = 6 * 12 + 6, thumbnail = 12 + 6, strip = 32 * 32 * 2
        let tables = 8 + frames * (image + thumbnail), info = tables + frames * channels * 4, pixels = info + 64
        var data = Data("II*\0".utf8)
        put(UInt32(8), &data)
        for frame in 0..<frames {
            put(UInt16(6), &data)
            let table = channels == 1 ? pixels + frame * strip : tables + frame * channels * 4
            for (tag, count, value) in [(254, 1, 0), (256, 1, 32), (257, 1, 32), (259, 1, 1), (273, channels, table), (34412, 64, info)] {
                put(UInt16(tag), &data)
                put(UInt16(4), &data)
                put(UInt32(count), &data)
                put(UInt32(value), &data)
            }
            put(UInt32(data.count + 4), &data)
            put(UInt16(1), &data)
            for value in [254 | 4 << 16, 1, 1] { put(UInt32(value), &data) }
            put(UInt32(frame + 1 < frames ? data.count + 4 : 0), &data)
        }
        for index in 0..<frames * channels { put(UInt32(pixels + index * strip), &data) }
        data.append(Data(count: 28))
        put(UInt32(2), &data)
        data.append(Data(count: 8))
        for voxel in [0.25e-6, 0.5e-6, 2e-6] { put(voxel.bitPattern, &data) }
        for frame in 0..<frames {
            for channel in 0..<channels { for i in 0..<32 * 32 { put(Int16(700 * frame + 100 * channel + i), &data) } }
        }
        return data
    }

    /// The samples, the voxel and the layout of a frame, as the viewer reads them.
    private func read(_ file: NonDICOMFileBytes, frame: Int, channel: Int) -> (samples: [UInt16], info: LSMImage.Info, layout: LSMImage.Layout)? {
        let layout = LSMImage.layout(file, frame: frame, channel: channel)
        let info = LSMImage.info(file, at: Int(layout.lsmInfo))
        guard case .samples(let samples) = LSMImage.pixels(file, datatype: info.datatype, at: layout.imageOffset, count: 32 * 32) else { return nil }
        return (samples, info, layout)
    }

    @Test func aSliceOfAnLSMReadsItsDirectoriesAndItsStripAlone() throws {
        let data = lsm(frames: 40, channels: 3)
        try withFile(data) { path in
            for (frame, channel) in [(0, 0), (7, 1), (39, 2)] {
                let file = try #require(NonDICOMFileBytes(path: path))
                let slice = try #require(read(file, frame: frame, channel: channel))
                #expect(slice.samples == (0..<32 * 32).map { UInt16(700 * frame + 100 * channel + $0) })
                #expect(slice.info.voxelX == 0.25e-6 && slice.info.voxelY == 0.5e-6 && slice.info.voxelZ == 2e-6)
                #expect(slice.layout.width == 32 && slice.layout.height == 32 && !file.readFailed)
                // The directories up to the frame's, the first once more, the strip
                // table, four fields of the information block, and the strip.
                let directories = (frame + 1) * 78 + frame * 18 + 74
                #expect(file.bytesReadFromDisk == directories + 4 * (channel + 1) + 28 + 2048)
            }
        }
    }

    /// The samples of the format have no sign: past 32767 they are not negative.
    @Test func sixteenBitSamplesOfAnLSMAreUnsigned() throws {
        let values: [UInt16] = [0, 32767, 32768, 65535]
        func shown(_ pixels: LSMImage.Pixels) -> [Float]? {
            guard case .samples(let samples) = pixels else { return nil }
            var floats = [Float](repeating: -1, count: samples.count)
            NonDICOMSamples.floats(unsigned: samples, count: samples.count, into: &floats)
            return floats
        }
        // Not compressed: the first pixels of the strip, at the end of the file.
        var data = lsm(frames: 1, channels: 1)
        let strip = data.count - 32 * 32 * 2
        data.replaceSubrange(strip..<strip + 8, with: values.map(\.littleEndian).withUnsafeBytes { Data($0) })
        #expect(read(NonDICOMFileBytes(data), frame: 0, channel: 0)?.samples.prefix(5) == [0, 32767, 32768, 65535, 4])
        #expect(shown(LSMImage.pixels(NonDICOMFileBytes(data), datatype: 2, at: strip, count: 4)) == [0, 32767, 32768, 65535])

        // Compressed: the page once decoded, the values in the second of its two channels.
        let page = try #require(LSMImage.CompressedPage(columns: 2, rows: 2, bits: 16, samples: 2, planar: 1, channel: 1, datatype: 2))
        let channel = try #require(page.samples(values.flatMap { [7, $0.littleEndian] }, width: 2, height: 2))
        #expect(shown(LSMImage.pixels(NonDICOMFileBytes(channel), datatype: 2, at: 0, count: 4)) == [0, 32767, 32768, 65535])

        // Bytes and floats are what they were.
        #expect(shown(LSMImage.pixels(NonDICOMFileBytes(Data([0, 127, 128, 255])), datatype: 1, at: 0, count: 4)) == [0, 127, 128, 255])
        let numbers: [Float] = [-1.5, 40000]
        let stored = numbers.map(\.bitPattern.littleEndian).withUnsafeBytes { Data($0) }
        guard case .floats(let floats) = LSMImage.pixels(NonDICOMFileBytes(stored), datatype: 5, at: 0, count: 2) else {
            Issue.record("32 bits are not floats")
            return
        }
        #expect(floats == numbers)
    }

    @Test func anLSMCutShortReadsAsItsBytesInMemoryDo() throws {
        let data = lsm(frames: 3, channels: 1)
        for cut in [1, 1000, 2048, 3 * 2048, 3 * 2048 + 30] {
            let short = Data(data.dropLast(cut))
            try withFile(short) { path in
                let file = try #require(NonDICOMFileBytes(path: path))
                let disk = try #require(read(file, frame: 2, channel: 0))
                let memory = try #require(read(NonDICOMFileBytes(short), frame: 2, channel: 0))
                #expect(disk.samples == memory.samples && disk.layout.imageOffset == memory.layout.imageOffset)
                #expect(disk.info.voxelX == memory.info.voxelX && disk.info.voxelZ == memory.info.voxelZ)
                if cut == 1000 { #expect(disk.samples.prefix(524).last == 1923 && disk.samples.suffix(500).allSatisfy { $0 == 0 }) }
            }
        }
    }

    /// The offset, in the file `lsm` makes with one channel, of the place where
    /// the image directory of `frame` (or its thumbnail) says where the next one is.
    private func nextDirectory(after frame: Int, thumbnail: Bool) -> Int {
        8 + frame * (78 + 18) + (thumbnail ? 78 + 14 : 74)
    }

    private func pointing(_ data: Data, at place: Int, to position: Int32) -> Data {
        var changed = data
        withUnsafeBytes(of: position.littleEndian) { changed.replaceSubrange(place..<place + 4, with: $0) }
        return changed
    }

    /// Each of these made the reading go round without end, or gave the pixels of
    /// another frame or the bytes at the start of the file.
    @Test(.timeLimit(.minutes(1))) func aFrameThatAnLSMDoesNotHaveIsRefused() throws {
        let whole = lsm(frames: 3, channels: 1)
        let end = nextDirectory(after: 0, thumbnail: true)
        // The next directory past the end, negative, cut in its entries, in a
        // circle of a thumbnail alone, or back to the first image.
        let cases: [(String, Data, String)] = [
            ("past the end", pointing(whole, at: end, to: Int32(whole.count + 5000)), "the file ends"),
            ("negative", pointing(whole, at: end, to: -8), "the file ends"),
            ("cut in its entries", pointing(whole, at: end, to: Int32(whole.count)) + Data([4, 0, 254, 0]), "the file ends"),
            ("a thumbnail after itself", pointing(whole, at: end, to: Int32(8 + 78)), "in a circle"),
            ("back to the first image", pointing(whole, at: end, to: 8), "in a circle"),
            ("the last directory", pointing(whole, at: end, to: 0), "no frame 1"),
        ]
        for (name, data, reason) in cases {
            try withFile(data) { path in
                for file in [NonDICOMFileBytes(data), try #require(NonDICOMFileBytes(path: path))] {
                    let first = try #require(read(file, frame: 0, channel: 0))
                    #expect(first.layout.refusal == nil && first.layout.width == 32, "\(name)")
                    #expect(first.samples == (0..<32 * 32).map { UInt16($0) }, "\(name)")
                    let missing = LSMImage.layout(file, frame: 1, channel: 0)
                    #expect(missing.refusal?.contains(reason) == true, "\(name): \(missing.refusal ?? "read")")
                    #expect(missing.imageOffset == 0, "\(name)")
                }
            }
        }
        // An image directory that points to itself.
        let itself = pointing(whole, at: nextDirectory(after: 0, thumbnail: false), to: 8)
        #expect(LSMImage.layout(NonDICOMFileBytes(itself), frame: 0, channel: 0).refusal == nil)
        #expect(LSMImage.layout(NonDICOMFileBytes(itself), frame: 1, channel: 0).refusal?.contains("in a circle") == true)
        // The whole file: its last frame, and one more than it has.
        #expect(read(NonDICOMFileBytes(whole), frame: 2, channel: 0)?.samples.first == 1400)
        #expect(LSMImage.layout(NonDICOMFileBytes(whole), frame: 3, channel: 0).refusal?.contains("no frame 3") == true)
    }

    @Test func aFrameOfABioradFileReadsTheHeaderTheFrameAndTheNotesAlone() throws {
        var data = Data(count: 76)
        data.replaceSubrange(0..<6, with: [64, 0, 32, 0, 50, 0])
        data.replaceSubrange(14..<16, with: [1, 0])
        for frame in 0..<50 { data.append(Data(repeating: UInt8(frame), count: 64 * 32)) }
        for text in ["AXIS_2 001 0 2.5e-01 microns", "AXIS_3 001 0 5.0e-01 microns"] {
            data.append(Data(count: 16))
            data.append(text.data(using: .isoLatin1)!.padded(to: 80))
        }
        try withFile(data) { path in
            let file = try #require(NonDICOMFileBytes(path: path))
            let pic = BioradImage(header: file)
            #expect(pic.samples(file, frame: 31, width: 64, height: 32) == [UInt16](repeating: 31, count: 64 * 32))
            let notes = pic.notes(file, width: 64, height: 32)
            #expect(notes.pixelSpacingX == 0.25 && notes.pixelSpacingY == 0.5)
            #expect(file.bytesReadFromDisk == 8 + 64 * 32 + 2 * 96)
        }
    }

    @Test func bytesOfAFileAreThoseOfTheirPlaceAndADiskErrorIsTold() throws {
        try withFile(Data([1, 2, 3, 4, 5])) { path in
            let file = try #require(NonDICOMFileBytes(path: path))
            var buffer: [UInt8] = [9, 9, 9, 9]
            #expect(buffer.withUnsafeMutableBytes { file.read($0.baseAddress!, at: 3, count: 4) } == 2)
            #expect(buffer == [4, 5, 9, 9] && !file.readFailed && file.bytesReadFromDisk == 2)
            #expect(file.uint16(at: 5, fallback: 7) == 7 && file.uint16(at: -1, fallback: 7) == 7)
            let section = file.section(at: 1, count: 100)
            #expect(section.uint32(at: 0) == 0x0504_0302 && section.uint16(at: 4, fallback: 6) == 6)
            #expect(file.section(at: -2, count: 4).uint16(at: 0, fallback: 8) == 8)
            // No address to read into: the system refuses, as it does when a disk goes away.
            #expect(file.read(UnsafeMutableRawPointer(bitPattern: 8)!, at: 0, count: 4) == 0)
            #expect(file.readFailed)
        }
        #expect(NonDICOMFileBytes(path: "/nowhere/image.lsm") == nil && NonDICOMFileBytes(path: "/tmp") == nil)
    }

    /// A picture of two pixels: black ink, then nothing drawn at all.
    private func inkAndNothing() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return try #require(context.makeImage())
    }

    @Test func aPictureOnPaperShowsThePaperWhereNothingWasDrawn() throws {
        let image = try inkAndNothing()
        var argb = [UInt8](repeating: 7, count: 8)
        #expect(argb.withUnsafeMutableBytes { ARGBImages.draw(image, width: 2, height: 1, into: $0.baseAddress!, paper: .white) })
        #expect(argb == [255, 0, 0, 0, 255, 255, 255, 255])
    }

    @Test func aPictureWithoutPaperIsCopiedWithItsTransparency() throws {
        let image = try inkAndNothing()
        var argb = [UInt8](repeating: 7, count: 8)
        #expect(argb.withUnsafeMutableBytes { ARGBImages.draw(image, width: 2, height: 1, into: $0.baseAddress!) })
        #expect(argb == [255, 0, 0, 0, 0, 0, 0, 0])
    }
}

private extension Data {
    func padded(to count: Int) -> Data {
        var data = self.prefix(count)
        data.append(Data(count: count - data.count))
        return Data(data)
    }
}
