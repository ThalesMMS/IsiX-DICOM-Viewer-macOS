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
@testable import IsiXImaging

/// The frame loading on its own. The comparison with the Objective-C loading
/// it replaced, pixel by pixel, is tests/test-dcmpix-frame-loading.py.
struct FrameLoaderTests {
    private func load(_ bytes: [UInt8], layout: FrameLayout, dataset: FakeDataset,
                      external: UnsafeMutablePointer<Float>? = nil,
                      configure: (inout FrameLoader) -> Void = { _ in }) throws -> (FrameLoader, UnsafeMutablePointer<Float>?) {
        var photometry = FramePhotometry(bitsAllocated: layout.bitsAllocated, planarConfiguration: 0)
        try photometry.read(from: dataset, frameLength: bytes.count, width: layout.width, height: layout.height,
                            keepsNuclearMedicinePolarity: false, file: "/frames/test.dcm")
        var loader = FrameLoader(layout: layout, photometry: photometry, externalImage: external)
        configure(&loader)
        let image = bytes.withUnsafeBytes { loader.load($0) }
        return (loader, image)
    }

    private func words(_ values: [UInt16]) -> [UInt8] {
        values.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    }

    @Test func signExtensionMatchesTheScalarFormulaForEveryWidth() {
        var generator = SystemRandomNumberGenerator()
        for bits in 1..<16 {
            for count in [0, 1, 3, 4, 5, 63, 64, 67] {
                let source = (0..<count).map { _ in UInt16.random(in: .min ... .max, using: &generator) }
                var result = [Int16](repeating: 0x5555, count: count)
                source.withUnsafeBytes { from in
                    result.withUnsafeMutableBytes { to in
                        FrameSamples.unpack(from.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!, into: to.baseAddress ?? UnsafeMutableRawPointer(bitPattern: 1)!,
                                            count: count, bitsStored: bits, signed: true)
                    }
                }
                let shift = 16 - bits
                let expected = source.map { Int16(truncatingIfNeeded: Int32(Int16(bitPattern: $0 << UInt16(shift))) / Int32(1 << shift)) }
                #expect(result == expected, "\(bits) bits, \(count) samples")
                source.withUnsafeBytes { from in
                    result.withUnsafeMutableBytes { to in
                        guard let start = from.baseAddress, let destination = to.baseAddress else { return }
                        FrameSamples.unpack(start, into: destination, count: count, bitsStored: bits, signed: false)
                    }
                }
                #expect(result == source.map { Int16($0 & ((1 << bits) - 1)) })
            }
        }
    }

    @Test func widensBytesIntoTheLowByteOfEachWord() {
        let source: [UInt8] = [0, 1, 127, 128, 255]
        var words = [UInt16](repeating: 0, count: 6)
        source.withUnsafeBytes { from in
            words.withUnsafeMutableBytes { FrameSamples.widen(from.baseAddress!, into: $0.baseAddress!, count: 5) }
        }
        #expect(words == [0, 1, 127, 128, 255, 0])
    }

    @Test func photometryReadsAMissingInterpretationAsRGBUntilTheSamplesSayGrey() throws {
        var photometry = FramePhotometry(bitsAllocated: 16, planarConfiguration: 1)
        try photometry.read(from: FakeDataset([:]), frameLength: 10, width: 2, height: 2,
                            keepsNuclearMedicinePolarity: false, file: nil)
        #expect(photometry.isRGB && photometry.planarConfiguration == 0)
        try photometry.read(from: FakeDataset(["SamplesperPixel": 1]), frameLength: 10, width: 2, height: 2,
                            keepsNuclearMedicinePolarity: false, file: nil)
        #expect(!photometry.isRGB)
    }

    @Test func paletteColourIsEightBitColourWhenTheFrameCarriesThreeSamples() throws {
        var photometry = FramePhotometry(bitsAllocated: 16, planarConfiguration: 0)
        try photometry.read(from: FakeDataset(["PhotometricInterpretation": "PALETTE COLOR", "SamplesperPixel": 1]),
                            frameLength: 12, width: 2, height: 2, keepsNuclearMedicinePolarity: false, file: nil)
        #expect(photometry.isRGB && photometry.bitsAllocated == 8)
    }

    @Test func monochromeOneIsInvertedExceptForPETAndOpacityNM() throws {
        func inverts(_ modality: String, opacity: Bool) throws -> Bool {
            var photometry = FramePhotometry(bitsAllocated: 16, planarConfiguration: 0)
            try photometry.read(from: FakeDataset(["PhotometricInterpretation": "MONOCHROME1", "Modality": modality]),
                                frameLength: 8, width: 2, height: 2, keepsNuclearMedicinePolarity: opacity, file: nil)
            return photometry.inverts
        }
        #expect(try inverts("CR", opacity: false))
        #expect(try !inverts("PT", opacity: false))
        #expect(try inverts("NM", opacity: false))
        #expect(try !inverts("NM", opacity: true))
    }

    @Test func aNumberForAnInterpretationRaisesAsTheMessageDid() {
        var photometry = FramePhotometry(bitsAllocated: 16, planarConfiguration: 0)
        #expect(throws: AttributeReadException.self) {
            try photometry.read(from: FakeDataset(["PhotometricInterpretation": 7]), frameLength: 8, width: 2, height: 2,
                                keepsNuclearMedicinePolarity: false, file: nil)
        }
    }

    @Test func unsignedSamplesGoThroughTheModalityLUT() throws {
        let layout = FrameLayout(width: 2, height: 2, bitsAllocated: 16, bitsStored: 12, isSigned: false, slope: 2, offset: -1024)
        let (_, image) = try load(words([0, 1, 2048, 4095]), layout: layout, dataset: FakeDataset(["PhotometricInterpretation": "MONOCHROME2"]))
        defer { free(image) }
        #expect(Array(UnsafeBufferPointer(start: image, count: 4)) == [-1024, -1022, 3072, 7166])
    }

    @Test func unusedBitsAreRemovedBeforeTheVOIAndModalityLUTs() throws {
        let layout = FrameLayout(width: 2, height: 2, bitsAllocated: 16, bitsStored: 12, isSigned: false, slope: 1, offset: -1024)
        let input = words([0x0400, 0x8400, 0xF400, 0xF401])
        var seen: [UInt16] = []
        let (_, image) = try load(input, layout: layout, dataset: FakeDataset(["PhotometricInterpretation": "MONOCHROME2"])) {
            $0.voiLUT = { samples in
                seen = Array(UnsafeBufferPointer(start: samples, count: 4))
                return false
            }
        }
        defer { free(image) }
        #expect(seen == [1024, 1024, 1024, 1025])
        #expect(Array(UnsafeBufferPointer(start: image, count: 4)) == [0, 0, 0, 1])
        #expect(input == words([0x0400, 0x8400, 0xF400, 0xF401]))
    }

    /// The image and the measurements of a frame, both through `FrameLoad`.
    private func shownAndMeasured<Word: FixedWidthInteger>(_ frame: [Word], stored: Int16, highBit: Int?, signed: Bool,
                                                           syntax: String = "1.2.840.10008.1.2.1") throws -> [Float] {
        let map = FakeDataset(["DoubleFloatRealWorldValueFirstValueMapped": -1e12, "DoubleFloatRealWorldValueLastValueMapped": 1e12,
                               "RealWorldValueSlope": 1.0, "RealWorldValueIntercept": 0.0],
                              sequences: ["MeasurementUnitsCodeSequence": [FakeDataset(["CodingSchemeDesignator": "UCUM", "CodeValue": "1"])]])
        let object = FakeDataset(["PhotometricInterpretation": "MONOCHROME2", "SamplesperPixel": 1, "SamplesPerPixel": 1,
                                  "PixelRepresentation": signed ? 1 : 0], sequences: ["RealWorldValueMappingSequence": [map]])
        if let highBit { object.values["HighBit"] = [highBit] }
        let load = FrameLoad()
        load.setSamples(width: frame.count, height: 1, bitsAllocated: Int16(Word.bitWidth), bitsStored: stored, signed: signed)
        load.readHighBit(from: object, transferSyntax: syntax, isEncapsulated: syntax != "1.2.840.10008.1.2.1")
        let bytes = frame.withUnsafeBytes { NSData(bytes: $0.baseAddress, length: $0.count) }
        #expect(load.load(bytes, of: object, applyingVOILUT: nil))
        defer { free(load.image) }
        let shown = Array(UnsafeBufferPointer(start: load.image, count: frame.count))
        let measured = try #require(load.measurements(of: bytes, dataset: object, frame: 0))
        for (x, value) in shown.enumerated() {
            guard case let .measured(number, _) = measured.reading(x: x, y: 0) else {
                Issue.record("pixel \(x) has no value")
                continue
            }
            #expect(Float(number) == value, "pixel \(x)")
        }
        return shown
    }

    @Test func samplesStoredHighInTheirWordsAreBroughtDown() throws {
        let ramp: [UInt16] = [0, 100, 255, 256, 1000, 2047, 2048, 4095]
        let values = ramp.map(Float.init)
        #expect(try shownAndMeasured(ramp.map { $0 << 4 }, stored: 12, highBit: 15, signed: false) == values)
        // Bits below the field belong to no sample.
        #expect(try shownAndMeasured(ramp.map { $0 << 4 | 5 }, stored: 12, highBit: 15, signed: false) == values)
        #expect(try shownAndMeasured(ramp.map { $0 << 2 }, stored: 12, highBit: 13, signed: false) == values)
        #expect(try shownAndMeasured(ramp.map { $0 << 4 }, stored: 12, highBit: 15, signed: false, syntax: "1.2.840.10008.1.2.5") == values)
        let hounsfield: [Int16] = [-2048, -1024, -129, -1, 0, 100, 128, 2047]
        #expect(try shownAndMeasured(hounsfield.map { $0 << 4 }, stored: 12, highBit: 15, signed: true) == hounsfield.map(Float.init))
        #expect(try shownAndMeasured([0, 1, 31, 63].map { UInt8($0 << 2) }, stored: 6, highBit: 7, signed: false) == [0, 1, 31, 63])
        #expect(try shownAndMeasured([-524_288, -1, 0, 524_287].map { Int32($0 << 12) }, stored: 20, highBit: 31, signed: true)
                == [-524_288, -1, 0, 524_287])
        // A dark frame of the same series, whose words all fit in Bits Stored.
        #expect(try shownAndMeasured([0, 16, 32, 4080] as [UInt16], stored: 12, highBit: 15, signed: false) == [0, 1, 2, 255])
        #expect(try shownAndMeasured([-2, -1, 0, 3].map { Int16($0 << 4) }, stored: 12, highBit: 15, signed: true) == [-2, -1, 0, 3])
    }

    @Test func samplesThatBeginAtBitZeroStayWhereTheyAre() throws {
        let ramp: [UInt16] = [0, 100, 255, 256, 1000, 2047, 2048, 4095]
        let values = ramp.map(Float.init)
        // Declared high, stored low; signs extended over the word, or not.
        #expect(try shownAndMeasured(ramp, stored: 12, highBit: 15, signed: false) == values)
        let hounsfield: [Int16] = [-2048, -1024, -129, -1, 0, 100, 128, 2047]
        #expect(try shownAndMeasured(hounsfield, stored: 12, highBit: 15, signed: true) == hounsfield.map(Float.init))
        #expect(try shownAndMeasured(hounsfield.map { $0 & 0x0FFF }, stored: 12, highBit: 15, signed: true) == hounsfield.map(Float.init))
        // High Bit of today, absent, and out of what the word allows: the bits above are cut.
        for highBit in [11, nil, 10, 16, -1] {
            #expect(try shownAndMeasured([0x0400, 0x8400, 0xF400, 0xF401] as [UInt16], stored: 12, highBit: highBit, signed: false)
                    == [1024, 1024, 1024, 1025], "High Bit \(String(describing: highBit))")
        }
        // What a codec made begins at bit 0, whatever the object says.
        #expect(try shownAndMeasured([0x0400, 0x8400, 0xF400, 0xF401] as [UInt16], stored: 12, highBit: 15, signed: false,
                                     syntax: "1.2.840.10008.1.2.4.70") == [1024, 1024, 1024, 1025])
    }

    @Test func bytePixelsUseStoredWidthAndSignBeforeRescaling() throws {
        let dataset = FakeDataset(["PhotometricInterpretation": "MONOCHROME2"])
        var layout = FrameLayout(width: 2, height: 2, bitsAllocated: 8, bitsStored: 8, isSigned: true, slope: 2, offset: 1)
        var seen: [UInt16] = []
        let (_, signed) = try load([128, 255, 0, 127], layout: layout, dataset: dataset) {
            $0.voiLUT = { samples in
                seen = Array(UnsafeBufferPointer(start: samples, count: 4))
                return false
            }
        }
        defer { free(signed) }
        #expect(seen == [0xFF80, 0xFFFF, 0, 127])
        #expect(Array(UnsafeBufferPointer(start: signed, count: 4)) == [-255, -1, 1, 255])
        layout.bitsStored = 6
        let (short, partial) = try load([0xA0, 0x3F, 0xDF], layout: layout, dataset: dataset) {
            $0.voiLUT = { _ in Issue.record("A short frame reached the VOI LUT"); return false }
        }
        defer { free(partial) }
        #expect(short.shortFrame == ShortFrame(carried: 3, needed: 4))
        #expect(Array(UnsafeBufferPointer(start: partial, count: 4)) == [-63, -1, 63, 1])
        layout.isSigned = false
        let (_, unsigned) = try load([0xA0, 0x3F, 0xDF, 0xC0], layout: layout, dataset: dataset)
        defer { free(unsigned) }
        #expect(Array(UnsafeBufferPointer(start: unsigned, count: 4)) == [65, 127, 63, 1])
    }

    @Test func thirtyTwoBitPixelsRespectStoredIntegerFieldsAndPreserveLegacyFloats() throws {
        let dataset = FakeDataset(["PhotometricInterpretation": "MONOCHROME2"])
        var layout = FrameLayout(width: 2, height: 2, bitsAllocated: 32, bitsStored: 20, isSigned: true, slope: 1, offset: 0)
        let bytes = [UInt32(0xFFFFF), 0x80000, 0xFFF00000, 0xFFF7FFFF].withUnsafeBytes { Array($0) }
        let (_, signed) = try load(bytes, layout: layout, dataset: dataset) { $0.thirtyTwoBitWordsAreIntegers = true }
        defer { free(signed) }
        #expect(Array(UnsafeBufferPointer(start: signed, count: 4)) == [-1, -524288, 0, 524287])
        layout.isSigned = false
        let (_, unsigned) = try load(bytes, layout: layout, dataset: dataset) { $0.thirtyTwoBitWordsAreIntegers = true }
        defer { free(unsigned) }
        #expect(Array(UnsafeBufferPointer(start: unsigned, count: 4)) == [1048575, 524288, 0, 524287])
        let legacy: [Float] = [-7.5, 0, 4.5, 99]
        let (_, floats) = try load(legacy.withUnsafeBytes { Array($0) }, layout: layout, dataset: dataset)
        defer { free(floats) }
        #expect(Array(UnsafeBufferPointer(start: floats, count: 4)) == legacy)
    }

    @Test(arguments: ["MONOCHROME1", "MONOCHROME2"]) func onePixelForEachBitFromTheLeastSignificant(photometric: String) throws {
        // 5 x 3: the last bit of the second byte is padding, and set.
        let layout = FrameLayout(width: 5, height: 3, bitsAllocated: 1, bitsStored: 1, isSigned: false, slope: 1, offset: 0)
        let dataset = FakeDataset(["PhotometricInterpretation": photometric, "SamplesperPixel": 1])
        let (loader, image) = try load([0b0100_1101, 0b1000_0110], layout: layout, dataset: dataset)
        defer { free(image) }
        #expect(Array(UnsafeBufferPointer(start: image, count: 15)) == [1, 0, 1, 1, 0, 0, 1, 0, 0, 1, 1, 0, 0, 0, 0])
        #expect(loader.shortFrame == nil && loader.photometry.inverts == (photometric == "MONOCHROME1"))

        let (cut, black) = try load([0b0100_1101], layout: layout, dataset: dataset)
        defer { free(black) }
        #expect(Array(UnsafeBufferPointer(start: black, count: 15)) == [1, 0, 1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(cut.shortFrame == ShortFrame(carried: 1, needed: 2))
    }

    @Test func twelveBitSignedSamplesAreSignExtendedBeforeTheLUT() throws {
        let layout = FrameLayout(width: 2, height: 2, bitsAllocated: 16, bitsStored: 12, isSigned: true, slope: 1, offset: 0)
        let (_, image) = try load(words([0x0FFF, 0x0800, 0xF7FF, 0x0001]), layout: layout,
                                  dataset: FakeDataset(["PhotometricInterpretation": "MONOCHROME2"]))
        defer { free(image) }
        #expect(Array(UnsafeBufferPointer(start: image, count: 4)) == [-1, -2048, 2047, 1])
    }

    @Test func theVOILUTSeesTheSignExtendedSamples() throws {
        let layout = FrameLayout(width: 2, height: 1, bitsAllocated: 16, bitsStored: 12, isSigned: true, slope: 1, offset: 0)
        var seen: [UInt16] = []
        let (_, image) = try load(words([0x0FFF, 0x0002]), layout: layout, dataset: FakeDataset(["PhotometricInterpretation": "MONOCHROME2"])) {
            $0.voiLUT = { samples in
                seen = Array(UnsafeBufferPointer(start: samples, count: 2))
                samples[1] = 7
                return false
            }
        }
        defer { free(image) }
        #expect(seen == [0xFFFF, 2])
        #expect(Array(UnsafeBufferPointer(start: image, count: 2)) == [-1, 7])
    }

    /// What a table wrote is its output: unsigned, and past the modality LUT.
    @Test func theOutputOfAVOILUTIsNeitherSignedNorRescaled() throws {
        let layout = FrameLayout(width: 2, height: 1, bitsAllocated: 16, bitsStored: 16, isSigned: true, slope: 2, offset: -1024)
        let (_, image) = try load(words([0x0001, 0x0002]), layout: layout, dataset: FakeDataset(["PhotometricInterpretation": "MONOCHROME2"])) {
            $0.voiLUT = { samples in
                samples[0] = 40000
                samples[1] = 7
                return true
            }
        }
        defer { free(image) }
        #expect(Array(UnsafeBufferPointer(start: image, count: 2)) == [40000, 7])
    }

    /// A modality LUT that is a table comes first, on the stored values, and
    /// the VOI LUT is entered by its output, which is not rescaled.
    @Test func theOutputOfAModalityTableEntersTheVOILUT() throws {
        let layout = FrameLayout(width: 2, height: 2, bitsAllocated: 16, bitsStored: 12, isSigned: false, slope: 1, offset: 0)
        let stored = words([0, 1, 2048, 4095]), dataset = FakeDataset(["PhotometricInterpretation": "MONOCHROME2"])
        let modality = ModalityLUT(firstMapped: 0, entries: (0..<4096).map { $0 * 65535 / 4095 }, unit: "")
        let step = { (samples: UnsafeMutablePointer<UInt16>) in modality.apply(to: samples, count: 4, signed: false) }
        let (_, image) = try load(stored, layout: layout, dataset: dataset) { $0.modalityLUT = step }
        defer { free(image) }
        #expect(Array(UnsafeBufferPointer(start: image, count: 4)) == [0, 16, 32775, 65535])

        var entered: [UInt16] = []
        let (_, both) = try load(stored, layout: layout, dataset: dataset) {
            $0.modalityLUT = step
            $0.voiLUT = { samples in
                entered = Array(UnsafeBufferPointer(start: samples, count: 4))
                for i in 0..<4 { samples[i] /= 5 }
                return true
            }
        }
        defer { free(both) }
        #expect(entered == [0, 16, 32775, 65535])
        #expect(Array(UnsafeBufferPointer(start: both, count: 4)) == [0, 3, 6555, 13107])

        // A table that cannot be used leaves the frame as it is, rescale included.
        var rescaled = layout
        rescaled.slope = 2
        let (_, plain) = try load(stored, layout: rescaled, dataset: dataset) { $0.modalityLUT = { _ in false } }
        defer { free(plain) }
        #expect(Array(UnsafeBufferPointer(start: plain, count: 4)) == [0, 2, 4096, 8190])
    }

    /// A ramp of red over the range of 8, 12 and 16 stored bits, in words of 16.
    @Test(arguments: [Int16(8), 12, 16]) func colourOfSixteenBitWordsShowsItsMostSignificantByte(stored: Int16) throws {
        let expected: [UInt8] = stored == 8 ? [0, 36, 72, 109, 145, 182, 218, 255] : [0, 36, 73, 109, 146, 182, 219, 255]
        let top = (1 << Int(stored)) - 1
        let samples: [UInt16] = (0..<8).flatMap { [UInt16($0 * top / 7), UInt16(top), 0] }
        func red(_ frame: [UInt16], highBit: Int16?) throws -> [UInt8] {
            var layout = FrameLayout(width: 8, height: 1, bitsAllocated: 16, bitsStored: stored, isSigned: false, slope: 1, offset: 0)
            layout.highBit = highBit
            let (_, image) = try load(words(frame), layout: layout, dataset: FakeDataset(["PhotometricInterpretation": "RGB", "SamplesperPixel": 3]))
            defer { free(image) }
            let bytes = Array(UnsafeRawBufferPointer(start: image, count: 32))
            #expect((0..<8).allSatisfy { bytes[4 * $0] == 255 && bytes[4 * $0 + 2] == 255 && bytes[4 * $0 + 3] == 0 })
            return (0..<8).map { bytes[4 * $0 + 1] }
        }
        #expect(try red(samples, highBit: stored - 1) == expected)
        #expect(try red(samples, highBit: nil) == expected)
        // The samples in the high part of their words.
        #expect(try red(samples.map { $0 << UInt16(16 - stored) }, highBit: 15) == expected)
    }

    @Test func aShortColourFrameIsBlackPastItsEndInTheSeriesBuffer() throws {
        let layout = FrameLayout(width: 2, height: 2, bitsAllocated: 8, bitsStored: 8, isSigned: false, slope: 1, offset: 0)
        let external = UnsafeMutablePointer<Float>.allocate(capacity: 4)
        defer { external.deallocate() }
        external.initialize(repeating: -7.5, count: 4)
        let (loader, image) = try load([1, 2, 3, 4, 5, 6, 7], layout: layout,
                                       dataset: FakeDataset(["PhotometricInterpretation": "RGB", "SamplesperPixel": 3]), external: external)
        #expect(image == external)
        #expect(loader.shortFrame == ShortFrame(carried: 7, needed: 12))
        let bytes = Array(UnsafeRawBufferPointer(start: external, count: 16))
        #expect(bytes == [255, 1, 2, 3, 255, 4, 5, 6] + [UInt8](repeating: 0, count: 8))
    }

    @Test func aShortThirtyTwoBitFrameIsZeroPastItsEnd() throws {
        let layout = FrameLayout(width: 2, height: 2, bitsAllocated: 32, bitsStored: 32, isSigned: false, slope: 1, offset: 0)
        let (_, image) = try load([5, 0, 0, 0, 6, 0], layout: layout,
                                  dataset: FakeDataset(["PhotometricInterpretation": "MONOCHROME2", "PixelRepresentation": 0])) {
            $0.thirtyTwoBitWordsAreIntegers = true
        }
        defer { free(image) }
        #expect(Array(UnsafeBufferPointer(start: image, count: 4)) == [5, 6, 0, 0])
    }

    @Test func thirtyTwoBitIntegersUseOneRoundingInDoublePrecision() throws {
        let layout = FrameLayout(width: 1, height: 1, bitsAllocated: 32, bitsStored: 32, isSigned: true, slope: 0.1, offset: 0.3)
        let value: Int32 = -123_456_789
        let bytes = withUnsafeBytes(of: value.littleEndian) { Array($0) }
        let (_, image) = try load(bytes, layout: layout, dataset: FakeDataset(["PhotometricInterpretation": "MONOCHROME2", "PixelRepresentation": 1]))
        defer { free(image) }
        #expect(image?.pointee == Float(Double(Float(0.3)).addingProduct(Double(value), Double(Float(0.1)))))
    }

    /// The image of a frame of 12 and of 16 bits with an overlay plane (group
    /// 6000) holds the values of the file under the stroke too, where the top
    /// of the stored range was once written: a ROI measured it as tissue.
    @Test(arguments: [Int16(12), 16]) func anImageUnderAnOverlayHoldsTheValuesOfTheFile(bitsStored: Int16) throws {
        let layout = FrameLayout(width: 3, height: 2, bitsAllocated: 16, bitsStored: bitsStored, isSigned: false, slope: 1, offset: -1024)
        let object = FakeDataset(["PhotometricInterpretation": "MONOCHROME2", "6000,3000": Data([0b0000_1001, 0]) as NSData,
                                  "6000,0010": 2, "6000,0011": 2, "6000,0040": "G", "6000,0050": [1, 2], "6000,0100": 1, "6000,0102": 0])
        let image = try load(words([1064, 1064, 1064, 1064, 1064, 1064]), layout: layout, dataset: object).1
        defer { free(image) }
        #expect(Array(UnsafeBufferPointer(start: image, count: 6)) == [40, 40, 40, 40, 40, 40])

        var reader = ImageAttributeReader(attributes: ImageAttributes(), context: ImageAttributeReadingContext())
        reader.readOverlays(from: object)
        let plane = reader.attributes.overlays[0]
        guard case .some(.some(let bitmap)) = plane.unpackedReplacement else {
            Issue.record("the plane has no bitmap")
            return
        }
        let layer = bitmap.withUnsafeBufferPointer { pixels in
            OverlayLayer([OverlayBitmap(pixels: pixels.baseAddress!, rows: plane.rows, columns: plane.columns,
                                        originX: plane.origin[0], originY: plane.origin[1])], width: 3, height: 2)
        }
        #expect(layer.map { Array($0.labels) } == [0, 1, 0, 0, 0, 1])
    }

    @Test func anObjectWithoutPixelDataIsAnEmptyPictureOfItsSize() {
        let external = UnsafeMutablePointer<Float>.allocate(capacity: 6)
        defer { external.deallocate() }
        external.initialize(repeating: 3, count: 6)
        #expect(FrameLoad.emptyImage(width: 3, height: 2, external: external) == external)
        #expect(Array(UnsafeBufferPointer(start: external, count: 6)) == [0, 0, 0, 0, 0, 0])
        #expect(FrameLoad.emptyImage(width: 0, height: 2, external: nil) == nil)
    }

    @Test func anRTDoseFrameIsOffsetByItsGridValue() throws {
        let dose = FakeDataset(["Modality": "RTDOSE", "GridFrameOffsetVector": ["0", "2.5"]])
        #expect(try FramePosition.gridFrameOffset(of: 1, in: dose) == 2.5)
        #expect(try FramePosition.gridFrameOffset(of: 0, in: FakeDataset(["Modality": "CT"])) == nil)
        #expect(throws: AttributeReadException.self) { try FramePosition.gridFrameOffset(of: 2, in: dose) }
    }

    /// PS 3.3 C.8.8.3.2, and its worked example: planes 2 mm apart from
    /// (4, 5, 6) are 0, 2, 4 written as distances and 6, 8, 10 written as z.
    @Test func anRTDosePlaneIsPlacedTheSameByDistancesAndByZCoordinates() throws {
        let axial: [Double] = [1, 0, 0, 0, 1, 0]
        for vector in [["0", "2", "4"], ["6", "8", "10"]] {
            let dose = FakeDataset(["Modality": "RTDOSE", "GridFrameOffsetVector": vector])
            for (frame, z) in [(0, 6.0), (1, 8.0), (2, 10.0)] {
                let load = FrameLoad()
                #expect(load.readFrameOffset(frame, from: dose))
                #expect(load.frameOrigin(from: [4, 5, 6], orientation: axial) == [4, 5, z])
            }
        }
        // Z coordinates from 50: the plane at 53 is at 53, and not 53 past 50.
        let absolute = FakeDataset(["Modality": "RTDOSE", "GridFrameOffsetVector": ["50", "53", "56"]])
        #expect(try FramePosition.gridFrameStep(of: 1, in: absolute) == 3)
        #expect(try FramePosition.gridFrameStep(of: 0, in: absolute) == 0)
        #expect(try FramePosition.gridFrameStep(of: 0, in: FakeDataset(["Modality": "CT"])) == nil)
        #expect(throws: AttributeReadException.self) { try FramePosition.gridFrameStep(of: 3, in: absolute) }
    }

    /// Distances are along the cross product of the row and column directions.
    @Test func anObliqueRTDosePlaneMovesAlongTheNormalOfItsGrid() throws {
        let dose = FakeDataset(["Modality": "RTDOSE", "GridFrameOffsetVector": ["0", "6", "12"]])
        let load = FrameLoad()
        #expect(load.readFrameOffset(1, from: dose))
        // Rows along x and columns along z: the normal is -y.
        #expect(load.frameOrigin(from: [10, 20, 30], orientation: [1, 0, 0, 0, 0, 1]) == [10, 14, 30])
        // Columns turned over: the normal is -z, and the planes go down.
        #expect(load.frameOrigin(from: [10, 20, 30], orientation: [1, 0, 0, 0, -1, 0]) == [10, 20, 24])
        // A grid turned 30 degrees about x.
        let c = 0.75.squareRoot(), tilted = load.frameOrigin(from: [0, 0, 0], orientation: [1, 0, 0, 0, c, 0.5])
        #expect(abs(tilted[0]) < 1e-12 && abs(tilted[1] + 3) < 1e-12 && abs(tilted[2] - 6 * c) < 1e-12)
        // No orientation: along z, as the planes of such an object always were.
        #expect(load.frameOrigin(from: [10, 20, 30], orientation: [0, 0, 0, 0, 0, 0]) == [10, 20, 36])
        // A frame of another object stays where the object is.
        let other = FrameLoad()
        #expect(other.readFrameOffset(1, from: FakeDataset(["Modality": "CT"])))
        #expect(other.frameOrigin(from: [10, 20, 30], orientation: [1, 0, 0, 0, 0, 1]) == [10, 20, 30])
    }
}
