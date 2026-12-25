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
import IsiXImaging

/// The raw export of a grey series: a file of samples for each image, all of
/// one type, and a text beside them that says how to read them. Whole values
/// within 16 bits are signed 16-bit integers, as the export always wrote them;
/// a series with a fraction or a greater number (a PET in Bq/ml or in SUV, a
/// map) is written in the 32-bit floating point the viewer has it in, since
/// integers rounded and cut it without a word.
public struct RawSeriesExport: Sendable {
    public enum Sample: Sendable, Equatable {
        case int16, float32
    }

    /// The type of the samples of every image.
    public private(set) var sample = Sample.int16
    /// The size of each image, in the order of their files.
    public private(set) var sizes: [Size] = []

    public struct Size: Sendable, Equatable {
        public var columns: Int
        public var rows: Int

        public init(columns: Int, rows: Int) {
            self.columns = columns
            self.rows = rows
        }
    }

    public init() {}

    /// Takes account of the next image, before any is written.
    public mutating func add(_ values: UnsafePointer<Float>, columns: Int, rows: Int) {
        sizes.append(Size(columns: columns, rows: rows))
        if sample == .int16 && !Self.fitsInt16(values, count: columns * rows) { sample = .float32 }
    }

    /// Whether every value is a whole number of a signed 16-bit sample.
    static func fitsInt16(_ values: UnsafePointer<Float>, count: Int) -> Bool {
        guard count > 0 else { return true }
        var minimum: Float = 0, maximum: Float = 0, sum: Float = 0
        vDSP_minv(values, 1, &minimum, vDSP_Length(count))
        vDSP_maxv(values, 1, &maximum, vDSP_Length(count))
        // What is not a number makes the sum none, wherever it is.
        vDSP_sve(values, 1, &sum, vDSP_Length(count))
        return sum.isFinite && minimum >= -32768 && maximum <= 32767 && CaptureRaster.areWhole(values, count: count)
    }

    /// The bytes of the file of one image.
    public func data(_ values: UnsafePointer<Float>, columns: Int, rows: Int) -> Data {
        let count = columns * rows
        switch sample {
        case .float32:
            return Data(bytes: values, count: count * MemoryLayout<Float>.size)
        case .int16:
            var data = Data(count: count * MemoryLayout<Int16>.size)
            data.withUnsafeMutableBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: values), height: vImagePixelCount(rows),
                                           width: vImagePixelCount(columns), rowBytes: columns * MemoryLayout<Float>.size)
                var target = vImage_Buffer(data: base, height: vImagePixelCount(rows), width: vImagePixelCount(columns),
                                           rowBytes: columns * MemoryLayout<Int16>.size)
                vImageConvert_FTo16S(&source, &target, 0, 1, vImage_Flags(0))
            }
            return data
        }
    }

    /// The text beside the files, `name` followed by a full stop and the number
    /// of each image from 0. `spacing` is in millimetres: between columns,
    /// between rows and between images, 0 where the series states none.
    public func description(name: String, spacing: (columns: Double, rows: Double, images: Double), unit: String) -> String {
        func millimetres(_ value: Double) -> String { value.isFinite && value > 0 ? "\(value)" : "not stated" }
        var lines = ["Raw pixel data of a series, one file per image, rows from the top, without a header.",
                     "Files: \(name).0" + (sizes.count > 1 ? " to \(name).\(sizes.count - 1)" : ""),
                     "Images: \(sizes.count)",
                     "Sample type: " + (sample == .int16 ? "16-bit signed integer" : "32-bit floating point (IEEE 754)"),
                     "Byte order: little endian"]
        if let first = sizes.first, sizes.allSatisfy({ $0 == first }) {
            lines += ["Columns: \(first.columns)", "Rows: \(first.rows)"]
        } else {
            lines += sizes.enumerated().map { "Image \($0.offset): \($0.element.columns) columns, \($0.element.rows) rows" }
        }
        lines += ["Spacing between columns (mm): " + millimetres(spacing.columns),
                  "Spacing between rows (mm): " + millimetres(spacing.rows),
                  "Spacing between images (mm): " + millimetres(abs(spacing.images)),
                  "Unit of the values: " + (unit.isEmpty ? "not stated" : unit)]
        return lines.joined(separator: "\n") + "\n"
    }

    /// The unit of the values of an image: SUV once converted, the Units of a
    /// PET image (0054,1001), or else its Rescale Type. `calculated` is the unit
    /// of values that are no longer in any of these, empty when they have none.
    public static func unit(suvConverted: Bool, petUnits: String?, rescaleType: String?, calculated: String? = nil) -> String {
        if let calculated { return calculated }
        if suvConverted || petUnits == "GML" { return "SUV (g/ml)" }
        if petUnits == "BQML" { return "Bq/ml" }
        if let petUnits, !petUnits.isEmpty { return petUnits }
        return rescaleType ?? ""
    }
}
