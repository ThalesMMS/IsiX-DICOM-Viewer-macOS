//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Accelerate
import Foundation

/// Stored samples are retained only for frames with a quantitative transform
/// or native floating point data. Measurement never reads the display buffer.
///
/// Every image of such a series keeps them while it is open, beside the four
/// bytes per pixel shown: they stay in the bytes they were stored in (1, 2 or
/// 4 per pixel, 8 only in Double Float Pixel Data) and become a Double when
/// one is measured.
public struct QuantitativeFrame: Sendable {
    enum Reading: Equatable {
        case missing, ambiguous
        case measured(Double, RealWorldMapping.Scale)
    }

    private let width: Int
    private let height: Int
    private let samples: Samples
    private let mapping: RealWorldMapping?

    /// Whether the values measured are those of a Real World Value Mapping,
    /// which can be in another unit than the pixels shown.
    public var isMapped: Bool { mapping != nil }

    private init(width: Int, height: Int, samples: Samples, mapping: RealWorldMapping?) {
        self.width = width
        self.height = height
        self.samples = samples
        self.mapping = mapping
    }

    /// The stored samples of the frame, in the bytes they came in.
    private struct Samples: Sendable {
        enum Format: Sendable {
            case integer(allocated: Int, lowest: Int, mask: Int, sign: Int)
            case float, double

            var bytesPerSample: Int {
                switch self {
                case .integer(let allocated, _, _, _): return allocated / 8
                case .float: return 4
                case .double: return 8
                }
            }
        }

        static let none = Samples(UnsafeRawBufferPointer(start: nil, count: 0), format: .float, padding: nil)

        let bytes: [UInt8]
        private let format: Format
        private let padding: ClosedRange<Double>?

        /// Copies the bytes: the decoder's change after the frame is read.
        init(_ source: UnsafeRawBufferPointer, format: Format, padding: ClosedRange<Double>?) {
            bytes = [UInt8](source)
            self.format = format
            self.padding = padding
        }

        var count: Int { bytes.count / format.bytesPerSample }

        /// The sample as a value, NaN for padding and what is not finite.
        subscript(index: Int) -> Double {
            let value = bytes.withUnsafeBytes { source -> Double in
                switch format {
                case let .integer(allocated, lowest, mask, sign):
                    let word: Int
                    switch allocated {
                    case 8: word = Int(source[index])
                    case 16: word = Int(source.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self))
                    default: word = Int(source.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self))
                    }
                    return Double((((word >> lowest) & mask) ^ sign) - sign)
                case .float: return Double(source.loadUnaligned(fromByteOffset: index * 4, as: Float.self))
                case .double: return source.loadUnaligned(fromByteOffset: index * 8, as: Double.self)
                }
            }
            return value.isFinite && padding?.contains(value) != true ? value : .nan
        }

        /// A stored value as text: a Float has the digits of one, 1.2 and not 1.2000000476837158.
        func text(_ value: Double) -> String {
            if case .float = format { return String(Float(value)) }
            return String(value)
        }
    }

    /// The memory the samples take for as long as the image is open.
    var retainedSampleBytes: Int { samples.bytes.count }

    /// Snapshot before the decoder's mutable bytes pass through a VOI LUT.
    public static func integer(_ bytes: NSData?, layout: FrameLayout, dataset: DICOMAttributeSource,
                               frame: Int) -> Self? {
        guard let mapping = RealWorldMapping(dataset: dataset, frame: frame) else { return nil }
        let allocated = Int(layout.bitsAllocated), stored = Int(layout.bitsStored)
        let count = layout.width.multipliedReportingOverflow(by: layout.height)
        guard let bytes, !count.overflow, count.partialValue > 0, [8,16,32].contains(allocated),
              (1...allocated).contains(stored), count.partialValue <= bytes.length / (allocated / 8),
              (dataset.attributeValue(withName: "SamplesPerPixel") as? NSNumber)?.intValue == 1,
              let photometry = dataset.attributeValue(withName: "PhotometricInterpretation") as? String,
              ["MONOCHROME1", "MONOCHROME2"].contains(photometry) else {
            return Self(width: layout.width, height: layout.height, samples: .none, mapping: mapping)
        }
        let lowest = FrameSamples.lowestBit(of: bytes.bytes, count: count.partialValue, bitsAllocated: allocated, bitsStored: stored,
                                            highBit: layout.highBit.map { Int($0) }, signed: layout.isSigned)
        let samples = Samples(UnsafeRawBufferPointer(start: bytes.bytes, count: count.partialValue * (allocated / 8)),
                              format: .integer(allocated: allocated, lowest: lowest, mask: (1 << stored) - 1,
                                               sign: layout.isSigned ? (1 << (stored - 1)) : 0),
                              padding: paddingRange(dataset, prefix: ""))
        withExtendedLifetime(bytes) {}
        return Self(width: layout.width, height: layout.height, samples: samples, mapping: mapping)
    }

    private static func paddingRange(_ dataset: DICOMAttributeSource, prefix: String) -> ClosedRange<Double>? {
        func number(_ key: String) -> Double? { (dataset.attributeValue(withName: prefix + key) as? NSNumber)?.doubleValue }
        guard let start = number("PixelPaddingValue"), start.isFinite else { return nil }
        let end = number("PixelPaddingRangeLimit") ?? start
        guard end.isFinite else { return nil }
        return min(start, end)...max(start, end)
    }

    /// OF and OD are native binary arrays supplied in host byte order by
    /// the dataset adapter. Validate the entire object before exposing frame 0.
    public static func floating(_ dataset: DICOMAttributeSource, frame: Int, width: Int, height: Int,
                                bits: Int) -> Self? {
        let single = dataset.attributeValue(forKey: "7FE0,0008") as? NSData
        let double = dataset.attributeValue(forKey: "7FE0,0009") as? NSData
        let frames = dataset.attributeValue(withName: "NumberOfFrames")
        let number = (frames as? NSNumber)?.intValue ?? Int((frames as? String) ?? "1") ?? 0
        guard (single != nil) != (double != nil), let bytes = single ?? double,
              dataset.attributeValue(withName: "PixelData") == nil,
              bits == (single == nil ? 64 : 32), width > 0, height > 0,
              (dataset.attributeValue(withName: "SamplesPerPixel") as? NSNumber)?.intValue == 1,
              dataset.attributeValue(withName: "PhotometricInterpretation") as? String == "MONOCHROME2",
              number > 0, (0..<number).contains(frame),
              width <= bytes.length / (bits / 8) / height / number,
              width * height * number * (bits / 8) == bytes.length else { return nil }
        let length = width * height * (bits / 8)
        let samples = Samples(UnsafeRawBufferPointer(start: bytes.bytes.advanced(by: frame * length), count: length),
                              format: single == nil ? .double : .float,
                              padding: paddingRange(dataset, prefix: single == nil ? "DoubleFloat" : "Float"))
        withExtendedLifetime(bytes) {}
        return Self(width: width, height: height, samples: samples, mapping: RealWorldMapping(dataset: dataset, frame: frame))
    }

    /// Fill holes with the low end of the display range only. A missing
    /// sample cannot expand that range or become a quantitative zero.
    public func display(into destination: UnsafeMutablePointer<Float>) -> Bool {
        var minimum = Float.infinity
        for i in 0..<samples.count {
            let pixel = Float(samples[i])
            if pixel.isFinite { minimum = min(minimum, pixel) }
            destination[i] = pixel
        }
        guard minimum.isFinite else { return false }
        for i in 0..<samples.count where !destination[i].isFinite { destination[i] = minimum }
        return true
    }

    /// The same for the pixels a file that is not DICOM gave, as those of a map
    /// that are NaN outside its mask: the image shows its lowest value there,
    /// zero when it has none, and the frame answered has no value to measure.
    /// Nil, and nothing written, when every pixel is finite.
    public static func fillingHoles(in pixels: UnsafeMutablePointer<Float>, width: Int, height: Int) -> Self? {
        let count = width * height
        guard width > 0, height > 0 else { return nil }
        // A sum is finite only when all its terms are; one that overflows is looked at again.
        var sum: Float = 0
        vDSP_sve(pixels, 1, &sum, vDSP_Length(count))
        if sum.isFinite || (0..<count).allSatisfy({ pixels[$0].isFinite }) { return nil }
        let samples = Samples(UnsafeRawBufferPointer(start: pixels, count: count * MemoryLayout<Float>.size),
                              format: .float, padding: nil)
        let frame = Self(width: width, height: height, samples: samples, mapping: nil)
        if !frame.display(into: pixels) { pixels.update(repeating: 0, count: count) }
        return frame
    }

    func reading(x: Int, y: Int) -> Reading {
        guard (0..<width).contains(x), (0..<height).contains(y), samples.count > 0 else { return .missing }
        let sample = samples[y * width + x]
        guard sample.isFinite else { return .missing }
        return mapping?.reading(sample) ?? .measured(sample, .stored)
    }

    public func valueText(x: Int, y: Int, missing: String, ambiguous: String) -> String {
        switch reading(x: x, y: y) {
        case .missing: return missing
        case .ambiguous: return ambiguous
        case let .measured(number, scale):
            return [scale.quantity, isMapped ? String(number) : samples.text(number), scale.unit].filter { !$0.isEmpty }.joined(separator: " ")
        }
    }
}
