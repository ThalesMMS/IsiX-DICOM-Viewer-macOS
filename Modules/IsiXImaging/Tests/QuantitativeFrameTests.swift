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

@Suite struct QuantitativeFrameTests {
    private func map(_ lower: Int, _ upper: Int, _ factor: Double, unit: String = "mm", lut: [Double]? = nil) -> FakeDataset {
        let code = FakeDataset(["CodingSchemeDesignator": "UCUM", "CodeValue": unit])
        var fields: [String: Any] = ["RealWorldValueFirstValueMapped": lower, "RealWorldValueLastValueMapped": upper]
        if let lut { fields["RealWorldValueLUTData"] = lut }
        else {
            fields["RealWorldValueSlope"] = factor
            fields["RealWorldValueIntercept"] = 0.0
        }
        return FakeDataset(fields, sequences: ["MeasurementUnitsCodeSequence": [code]])
    }

    private func integer(_ dataset: FakeDataset, frame: Int = 0) -> QuantitativeFrame? {
        dataset.values["SamplesPerPixel"] = [1]
        dataset.values["PhotometricInterpretation"] = ["MONOCHROME2"]
        let layout = FrameLayout(width: 6, height: 1, bitsAllocated: 16, bitsStored: 12, isSigned: true,
                                 slope: 9, offset: 1000)
        let bytes = [UInt16(4095), 0, 1, 2, 3, 4].withUnsafeBytes { NSData(bytes: $0.baseAddress, length: $0.count) }
        return QuantitativeFrame.integer(bytes, layout: layout, dataset: dataset, frame: frame)
    }

    @Test func mapStoredSamplesBeforeStatistics() throws {
        let first = map(-1, 0, 2)
        let second = map(2, 4, 0, lut: [2, 9, 16])
        let shared = FakeDataset(sequences: ["RealWorldValueMappingSequence": [first, second]])
        let local = FakeDataset(sequences: ["RealWorldValueMappingSequence": [map(-1, 4, 3)]])
        let dataset = FakeDataset(sequences: ["SharedFunctionalGroupsSequence": [shared],
                                             "Per-frameFunctionalGroupsSequence": [FakeDataset(), local]])
        let frame = try #require(integer(dataset))
        #expect(frame.reading(x: 2, y: 0) == .missing)
        #expect(frame.valueText(x: 1, y: 0, missing: "—", ambiguous: "?") == "0.0 mm")
        let stats = frame.statistics(count: 6) { ($0, 0) }
        #expect(stats.count == 5)
        #expect(stats.requested == 6)
        #expect(stats.minimum == -2 && stats.maximum == 16)
        #expect(stats.mean == 5)
        #expect(stats.median == 2)
        #expect(stats.unit == "mm")
        let other = try #require(integer(dataset, frame: 1))
        #expect(other.valueText(x: 4, y: 0, missing: "—", ambiguous: "?") == "9.0 mm")
        #expect(integer(FakeDataset()) == nil)
    }

    /// A map of a file that is not DICOM, NaN outside its mask.
    @Test func pixelsThatAreNotFiniteAreShownAsTheLowestAndNotMeasured() throws {
        var map: [Float] = [.nan, -2.5, .infinity, 0.1, 7, -.infinity]
        let frame = try #require(QuantitativeFrame.fillingHoles(in: &map, width: 3, height: 2))
        #expect(map == [-2.5, -2.5, -2.5, 0.1, 7, -2.5])
        #expect(!frame.isMapped && frame.reading(x: 0, y: 0) == .missing && frame.reading(x: 2, y: 1) == .missing)
        #expect(frame.valueText(x: 1, y: 0, missing: "—", ambiguous: "?") == "-2.5")
        #expect(frame.valueText(x: 0, y: 1, missing: "—", ambiguous: "?") == "0.1")
        let stats = frame.statistics(count: 6) { ($0 % 3, $0 / 3) }
        #expect(stats.count == 3 && stats.requested == 6 && stats.minimum == -2.5 && stats.median == Double(Float(0.1)))
        #expect(stats.text(stats.median) == "0.1" && stats.text(0.1) == "0.1" && stats.text(1.0 / 3) == String(1.0 / 3))

        var empty = [Float](repeating: .nan, count: 4)
        #expect(QuantitativeFrame.fillingHoles(in: &empty, width: 2, height: 2)?.reading(x: 1, y: 1) == .missing)
        #expect(empty == [0, 0, 0, 0])

        // Finite values, those whose sum is not included, are measured as they are shown.
        for values: [Float] in [[1, 2, 3, 4], [.greatestFiniteMagnitude, .greatestFiniteMagnitude, 0, 1]] {
            var image = values
            #expect(QuantitativeFrame.fillingHoles(in: &image, width: 2, height: 2) == nil && image == values)
        }
    }

    @Test func incompatibleOrAmbiguousSamplesNeverCombine() throws {
        let second = map(2, 4, 1)
        for first in [map(-1, 1, 1, unit: "cm"), map(-1, 2, 1), map(-1, 1, 1, lut: [0, 1])] {
            let frame = try #require(integer(FakeDataset(sequences: ["RealWorldValueMappingSequence": [first, second]])))
            let stats = frame.statistics(count: 6) { ($0, 0) }
            #expect(stats.ambiguous && stats.count == 0 && stats.mean.isNaN)
        }
        let length = map(-1, 1, 1)
        length.values["LUTLabel"] = ["Length"]
        second.values["LUTLabel"] = ["Depth"]
        let frame = try #require(integer(FakeDataset(sequences: ["RealWorldValueMappingSequence": [length, second]])))
        #expect(frame.statistics(count: 6) { ($0, 0) }.ambiguous)
    }

    private func modifier(_ value: Any, concept: String = "113240", unit: String = "s/mm2") -> FakeDataset {
        let name = FakeDataset(["CodingSchemeDesignator": "DCM", "CodeValue": concept])
        let units = FakeDataset(["CodingSchemeDesignator": "UCUM", "CodeValue": unit])
        return FakeDataset(["ValueType": "NUMERIC", "NumericValue": value],
                           sequences: ["ConceptNameCodeSequence": [name], "MeasurementUnitsCodeSequence": [units]])
    }

    @Test func numericModifiersKeepADCScaleAndLabelsAcrossFrames() throws {
        let quantity = FakeDataset(["CodingSchemeDesignator": "SCT", "CodeValue": "246205007"])
        let adc = FakeDataset(["CodingSchemeDesignator": "DCM", "CodeValue": "113041", "CodeMeaning": "ADC"])
        let code = FakeDataset(["ValueType": "CODE"], sequences: ["ConceptNameCodeSequence": [quantity],
                                                                  "ConceptCodeSequence": [adc]])
        let method = FakeDataset(["CodingSchemeDesignator": "SCT", "CodeValue": "370129005"])
        let text = FakeDataset(["ValueType": "TEXT", "TextValue": "Mono-exponential"],
                               sequences: ["ConceptNameCodeSequence": [method]])
        let layout = FrameLayout(width: 2, height: 1, bitsAllocated: 16, bitsStored: 12, isSigned: false,
                                 slope: 9, offset: 1000)
        let samples: [UInt16] = [1000, 2000, 2000, 3000]
        let floats = samples.map { Float($0) }.withUnsafeBytes { Data($0) }
        for definitions in [[code, text], [code, text, modifier(0), modifier("1.0E3")]] {
            let mapping = map(0, 4095, 1e-6, unit: "mm2/s")
            mapping.sequences["QuantityDefinitionSequence"] = definitions
            let shared = FakeDataset(sequences: ["RealWorldValueMappingSequence": [mapping]])
            let dataset = FakeDataset(["SamplesPerPixel": 1, "PhotometricInterpretation": "MONOCHROME2", "NumberOfFrames": 2],
                                      sequences: ["SharedFunctionalGroupsSequence": [shared]])
            for index in 0...1 {
                let bytes = samples[(2 * index)...].prefix(2).withUnsafeBytes { Data($0) }
                let integer = try #require(QuantitativeFrame.integer(bytes as NSData, layout: layout, dataset: dataset, frame: index))
                dataset.values["7FE0,0008"] = [floats]
                let floating = try #require(QuantitativeFrame.floating(dataset, frame: index, width: 2, height: 1, bits: 32))
                let low = Double(index + 1) / 1000
                for frame in [integer, floating] {
                    let probe = frame.valueText(x: 0, y: 0, missing: "—", ambiguous: "?")
                    #expect(probe == "ADC, Mono-exponential \(low) mm2/s")
                    let stats = frame.statistics(count: 2) { ($0, 0) }
                    #expect(!stats.ambiguous && stats.count == 2 && stats.unit == "mm2/s")
                    #expect(abs(stats.mean - (low + 0.0005)) < 1e-12)
                }
            }
        }
    }

    @Test func numericModifierIdentitySeparatesIncompatibleRanges() throws {
        func statistics(_ other: FakeDataset) throws -> QuantitativeStatistics {
            let first = map(-1, 1, 1)
            let second = map(2, 4, 1)
            first.sequences["QuantityDefinitionSequence"] = [modifier(0), modifier(1000)]
            second.sequences["QuantityDefinitionSequence"] = [modifier(0), other]
            let frame = try #require(integer(FakeDataset(sequences: ["RealWorldValueMappingSequence": [first, second]])))
            return frame.statistics(count: 6) { ($0, 0) }
        }
        let compatible = try statistics(modifier(" 1000.0 "))
        #expect(!compatible.ambiguous && compatible.count == 6 && compatible.mean == 1.5)
        for other in [modifier(1200), modifier(1000, concept: "113241"), modifier(1000, unit: "s/cm2")] {
            let stats = try statistics(other)
            #expect(stats.ambiguous && stats.count == 0 && stats.mean.isNaN)
        }
    }

    @Test func incompleteNumericModifiersRefuseMeasurements() throws {
        let noName = modifier(0)
        noName.sequences["ConceptNameCodeSequence"] = nil
        let noUnits = modifier(0)
        noUnits.sequences["MeasurementUnitsCodeSequence"] = nil
        let noValue = modifier(0)
        noValue.values["NumericValue"] = nil
        let mixed = modifier(0)
        mixed.values["TextValue"] = ["Fallback"]
        let wrongType = modifier(0)
        wrongType.values["ValueType"] = ["TEXT"]
        for definition in [noName, noUnits, noValue, mixed, wrongType, modifier([0, 1000]), modifier(""),
                           modifier("1000x"), modifier(Double.nan), modifier(Double.infinity), modifier(0, unit: "")] {
            let mapping = map(-1, 4, 1)
            mapping.sequences["QuantityDefinitionSequence"] = [definition]
            let frame = try #require(integer(FakeDataset(sequences: ["RealWorldValueMappingSequence": [mapping]])))
            #expect(frame.reading(x: 1, y: 0) == .ambiguous)
            let stats = frame.statistics(count: 6) { ($0, 0) }
            #expect(stats.ambiguous && stats.count == 0 && stats.mean.isNaN)
        }
    }

    @Test func doublePrecisionSurvivesRenderingAndInvalidValuesDoNotAffectWindow() throws {
        let next = 1.0.nextUp
        let samples = [Double.nan, Double.infinity, -999, -2.25, 0, 1, next, 0.5]
        let bytes = samples.withUnsafeBytes { Data($0) }
        let dataset = FakeDataset(["7FE0,0009": bytes, "SamplesPerPixel": 1, "NumberOfFrames": "2",
                                   "DoubleFloatPixelPaddingValue": -999.0, "PhotometricInterpretation": "MONOCHROME2"])
        func read(_ index: Int) -> QuantitativeFrame? {
            QuantitativeFrame.floating(dataset, frame: index, width: 2, height: 2, bits: 64)
        }
        let first = try #require(read(0))
        var display = [Float](repeating: 0, count: 4)
        #expect(first.display(into: &display))
        #expect(display == [-2.25, -2.25, -2.25, -2.25])
        let summary = first.statistics(count: 4) { ($0 % 2, $0 / 2) }
        #expect(summary.count == 1 && summary.mean == -2.25)
        let second = try #require(read(1))
        #expect(second.display(into: &display))
        #expect(display[1] == display[2])
        #expect(second.reading(x: 1, y: 0) == .measured(1, .stored))
        #expect(second.reading(x: 0, y: 1) == .measured(next, .stored))
        #expect(second.reading(x: 0, y: 0) == .measured(0, .stored))
        #expect(read(2) == nil)
        dataset.values["7FE0,0009"] = [bytes.dropLast(8)]
        #expect(read(0) == nil)
        dataset.values["7FE0,0009"] = [bytes + Data([0, 0])]
        #expect(read(0) == nil)
    }

    @Test func floatingPointUsesDoubleBoundsAndPerFrameGeometry() throws {
        let samples: [Float] = [-0.75, 1.5, 0.375, 2.5]
        let mapping = map(0, 1, 4)
        mapping.values["RealWorldValueFirstValueMapped"] = nil
        mapping.values["RealWorldValueLastValueMapped"] = nil
        mapping.values["DoubleFloatRealWorldValueFirstValueMapped"] = [-0.75]
        mapping.values["DoubleFloatRealWorldValueLastValueMapped"] = [1.5]
        let shared = FakeDataset(sequences: ["RealWorldValueMappingSequence": [mapping]])
        let orientation = FakeDataset(["ImageOrientationPatient": [1.0, 0, 0, 0, 0.8, 0.6]])
        let position = FakeDataset(["ImagePositionPatient": [10.0, -3, 4]])
        let local = FakeDataset(sequences: ["PlanePositionSequence": [position], "PlaneOrientationSequence": [orientation]])
        let dataset = FakeDataset(["7FE0,0008": samples.withUnsafeBytes { Data($0) }, "SamplesPerPixel": 1,
                                   "NumberOfFrames": "2", "BitsAllocated": 32, "PhotometricInterpretation": "MONOCHROME2"],
                                  sequences: ["SharedFunctionalGroupsSequence": [shared],
                                              "Per-frameFunctionalGroupsSequence": [FakeDataset(), local]])
        var context = ImageAttributeReadingContext()
        context.frame = 1
        let attributes = try read(dataset, context: context).attributes
        #expect(attributes.pixels.bitsStored == 32)
        let geometry = attributes.geometry
        #expect(geometry.originX == 10 && geometry.originY == -3 && geometry.originZ == 4)
        #expect(abs(geometry.orientation[4] - 0.8) < 1e-6 && abs(geometry.orientation[5] - 0.6) < 1e-6)
        let frame = try #require(QuantitativeFrame.floating(dataset, frame: 1, width: 2, height: 1, bits: 32))
        #expect(frame.valueText(x: 0, y: 0, missing: "—", ambiguous: "?") == "1.5 mm")
        #expect(frame.reading(x: 1, y: 0) == .missing)
    }

    /// An image keeps its samples in the bytes they were stored in, and reads
    /// from them the values, padding included, that it always measured.
    @Test func samplesKeepTheirStoredSizeAndValues() throws {
        func kept<Word: FixedWidthInteger>(_ words: [Word], stored: Int, signed: Bool, padding: [String: Any]) throws -> QuantitativeFrame {
            let mapping = map(-1, 1, 0.5)
            mapping.values["RealWorldValueFirstValueMapped"] = nil
            mapping.values["RealWorldValueLastValueMapped"] = nil
            mapping.values["DoubleFloatRealWorldValueFirstValueMapped"] = [-1e12]
            mapping.values["DoubleFloatRealWorldValueLastValueMapped"] = [1e12]
            let dataset = FakeDataset(["SamplesPerPixel": 1, "PhotometricInterpretation": "MONOCHROME2"].merging(padding) { $1 },
                                      sequences: ["RealWorldValueMappingSequence": [mapping]])
            let layout = FrameLayout(width: 3, height: 2, bitsAllocated: Int16(Word.bitWidth), bitsStored: Int16(stored), isSigned: signed,
                                     slope: 9, offset: 1000)
            // The decoder's bytes, one word longer than the frame and written over once it is read.
            let bytes = NSMutableData(data: (words + [0]).withUnsafeBytes { Data($0) })
            let frame = try #require(QuantitativeFrame.integer(bytes, layout: layout, dataset: dataset, frame: 0))
            memset(bytes.mutableBytes, 0x55, bytes.length)
            #expect(frame.retainedSampleBytes == 6 * Word.bitWidth / 8)
            return frame
        }
        func check(_ frame: QuantitativeFrame, _ expected: [Double?], _ kind: Comment) {
            for (i, value) in expected.enumerated() {
                let text = frame.valueText(x: i % 3, y: i / 3, missing: "missing", ambiguous: "ambiguous")
                #expect(text == (value.map { "\($0) mm" } ?? "missing"), kind)
            }
            let present = expected.compactMap { $0 }.sorted()
            let stats = frame.statistics(count: 6) { ($0 % 3, $0 / 3) }
            #expect(stats.requested == 6 && stats.count == present.count, kind)
            #expect(stats.minimum == present.first && stats.maximum == present.last, kind)
            #expect(stats.median == (present[(present.count - 1) / 2] + present[present.count / 2]) / 2, kind)
            #expect(abs(stats.mean - present.reduce(0, +) / Double(present.count)) <= 1e-9 * abs(stats.mean), kind)
        }

        let one = ["PixelPaddingValue": 0]
        check(try kept([0, 1, 127, 128, 200, 255] as [UInt8], stored: 8, signed: false, padding: one),
              [nil, 0.5, 63.5, 64, 100, 127.5], "8 bits")
        check(try kept([0, 1, 127, 128, 200, 255] as [UInt8], stored: 8, signed: true, padding: one),
              [nil, 0.5, 63.5, -64, -28, -0.5], "8 bits signed")
        // The bits above those stored are not of the sample.
        check(try kept([0xF001, 0x07FF, 0x0800, 0x0FFF, 0x8002, 0] as [UInt16], stored: 12, signed: true, padding: one),
              [0.5, 1023.5, -1024, -0.5, 1, nil], "12 of 16 bits signed")
        check(try kept([10, 20, 30, 40, 50, 65535] as [UInt16], stored: 16, signed: false,
                       padding: ["PixelPaddingValue": 40, "PixelPaddingRangeLimit": 20]),
              [5, nil, nil, nil, 25, 32767.5], "16 bits with a range of padding")
        check(try kept([0, 1, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 7] as [UInt32], stored: 32, signed: false, padding: one),
              [nil, 0.5, 1073741823.5, 1073741824, 2147483647.5, 3.5], "32 bits")
        check(try kept([0, 1, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 7] as [UInt32], stored: 32, signed: true, padding: one),
              [nil, 0.5, 1073741823.5, -1073741824, -0.5, 3.5], "32 bits signed")
    }

    /// Only Double Float Pixel Data needs eight bytes for a sample.
    @Test func floatingSamplesKeepTheirStoredSize() throws {
        func frame(_ bytes: Data, _ key: String, bits: Int) throws -> QuantitativeFrame {
            let dataset = FakeDataset([key: bytes, "SamplesPerPixel": 1, "NumberOfFrames": 2, "FloatPixelPaddingValue": -5.0,
                                       "PhotometricInterpretation": "MONOCHROME2"])
            return try #require(QuantitativeFrame.floating(dataset, frame: 1, width: 2, height: 2, bits: bits))
        }
        let samples: [Float] = [9, 9, 9, 9, 0.1, -5, .infinity, 2.5]
        let single = try frame(samples.withUnsafeBytes { Data($0) }, "7FE0,0008", bits: 32)
        #expect(single.retainedSampleBytes == 16)
        #expect(single.reading(x: 0, y: 0) == .measured(Double(Float(0.1)), .stored))
        #expect(single.reading(x: 1, y: 0) == .missing && single.reading(x: 0, y: 1) == .missing)
        #expect(single.reading(x: 1, y: 1) == .measured(2.5, .stored))
        let double = try frame(samples.map(Double.init).withUnsafeBytes { Data($0) }, "7FE0,0009", bits: 64)
        #expect(double.retainedSampleBytes == 32)
    }

    /// A curve or a sum reads the samples themselves: each in its place, NaN
    /// where there is no value, and those the statistics are of.
    @Test func samplesOfARegionAreThoseOfItsStatistics() throws {
        let frame = try #require(integer(FakeDataset(sequences: ["RealWorldValueMappingSequence": [map(-1, 0, 2), map(2, 4, 3)]])))
        let samples = frame.samples(count: 7) { ($0, 0) }
        #expect(samples.requested == 7 && !samples.ambiguous && samples.values.count == 7)
        #expect(samples.values[2].isNaN && samples.values[6].isNaN)
        let present = samples.values.filter { !$0.isNaN }
        #expect(present == [-2, 0, 6, 9, 12])
        let stats = frame.statistics(count: 7) { ($0, 0) }
        #expect(stats.count == 5 && stats.requested == 7 && stats.total == present.reduce(0, +) && stats.scale == samples.scale)
        #expect(samples.scale?.text == "mm" && samples.scale?.isMapped == true)
        let nothing = frame.samples(count: 1) { _ in (2, 0) }
        #expect(nothing.scale == nil && !nothing.ambiguous && nothing.values.count == 1)
        let mixed = try #require(integer(FakeDataset(sequences: ["RealWorldValueMappingSequence": [map(-1, 0, 1, unit: "cm"), map(2, 4, 1)]])))
        #expect(mixed.samples(count: 6) { ($0, 0) }.ambiguous)
        #expect(mixed.samples(count: 6) { ($0, 0) }.values.isEmpty)
    }

    @Test func measuresOfOneScaleAgree() throws {
        func measured(_ item: FakeDataset, _ count: Int = 6) throws -> QuantitativeSamples {
            try #require(integer(FakeDataset(sequences: ["RealWorldValueMappingSequence": [item]]))).samples(count: count) { ($0, 0) }
        }
        func problem(_ parts: [QuantitativeSamples?]) -> QuantitativeAgreement.Problem? {
            var agreement = QuantitativeAgreement()
            for part in parts { if let part { agreement.add(part) } else { agreement.addPixels() } }
            return agreement.problem
        }
        // A factor of its own on each phase, as PET has, is one scale.
        let one = try measured(map(-1, 4, 2)), other = try measured(map(-1, 4, 3)), length = try measured(map(-1, 4, 2, unit: "cm"))
        #expect(problem([one, other]) == nil)
        #expect(problem([one, length]) == .differentScales)
        #expect(problem([one, nil]) == .differentScales && problem([nil, one]) == .differentScales)
        #expect(problem([nil, nil]) == nil && problem([]) == nil)
        // A region without a value on one phase takes nothing from the others.
        let none = try measured(map(100, 200, 2, unit: "cm"))
        #expect(none.scale == nil && problem([one, none, other]) == nil)
        let ambiguous = try #require(integer(FakeDataset(sequences: ["RealWorldValueMappingSequence": [map(-1, 4, 2), map(0, 4, 2)]])))
        #expect(problem([one, ambiguous.samples(count: 6) { ($0, 0) }, length]) == .ambiguous)
        // The stored samples of floating point pixels are the pixels.
        let bytes = [Float(1), 2].withUnsafeBytes { Data($0) }
        let stored = try #require(QuantitativeFrame.floating(FakeDataset(["7FE0,0008": bytes, "SamplesPerPixel": 1, "PhotometricInterpretation": "MONOCHROME2"]),
                                                             frame: 0, width: 2, height: 1, bits: 32)).samples(count: 2) { ($0, 0) }
        #expect(stored.scale?.isMapped == false && problem([stored, nil]) == nil && problem([stored, one]) == .differentScales)
        var agreement = QuantitativeAgreement()
        agreement.add(one)
        #expect(agreement.scale?.unit == "mm" && agreement.scale?.isMapped == true)
    }
}
