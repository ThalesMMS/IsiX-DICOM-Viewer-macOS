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
import Testing
@testable import IsiXDICOMFile

@Suite struct RawSeriesExportTests {

    /// The export of images of one row.
    private static func export(_ images: [[Float]]) -> (export: RawSeriesExport, files: [Data]) {
        var export = RawSeriesExport()
        for image in images { export.add(image, columns: image.count, rows: 1) }
        return (export, images.map { export.data($0, columns: $0.count, rows: 1) })
    }

    private static func values<T>(_ data: Data, as type: T.Type) -> [T] {
        data.withUnsafeBytes { Array($0.bindMemory(to: type)) }
    }

    /// CT and MR: the bytes are those the conversion of the export always made.
    @Test func wholeValuesWithin16BitsStayIntegers() {
        let images: [[Float]] = [[-1024, -5, 0, 3071], [-32768, 32767, 1, 2]]
        let (export, files) = Self.export(images)
        #expect(export.sample == .int16)
        for (image, file) in zip(images, files) {
            var source = image, former = [Int16](repeating: 0, count: image.count)
            source.withUnsafeMutableBytes { from in
                former.withUnsafeMutableBytes { to in
                    var src = vImage_Buffer(data: from.baseAddress, height: 1, width: 4, rowBytes: 16)
                    var dst = vImage_Buffer(data: to.baseAddress, height: 1, width: 4, rowBytes: 8)
                    _ = vImageConvert_FTo16S(&src, &dst, 0, 1, 0)
                }
            }
            #expect(file == former.withUnsafeBytes { Data($0) } && Self.values(file, as: Int16.self).map(Float.init) == image)
        }
    }

    /// One image out of range or with a fraction makes the whole series float.
    @Test func otherSeriesAreWrittenAsTheyAre() {
        for images in [[[0, 5], [40_000, 1]], [[2.4, 0.0011]], [[1, 2], [-32769, 0]], [[3, .nan]], [[-0.5, 7]]] as [[[Float]]] {
            let (export, files) = Self.export(images)
            #expect(export.sample == .float32, "\(images)")
            for (image, file) in zip(images, files) {
                #expect(Self.values(file, as: Float.self).map(\.bitPattern) == image.map(\.bitPattern))
            }
        }
        #expect(RawSeriesExport().sample == .int16)
    }

    @Test func theTextSaysHowToReadTheFiles() {
        let text = Self.export([[1, 2.5], [3, 4]]).export.description(name: "PET", spacing: (4.07, 4.0, -3), unit: "Bq/ml")
        for line in ["Files: PET.0 to PET.1", "Images: 2", "Sample type: 32-bit floating point (IEEE 754)", "Byte order: little endian", "Columns: 2",
                     "Rows: 1", "Spacing between columns (mm): 4.07", "Spacing between rows (mm): 4.0", "Spacing between images (mm): 3.0",
                     "Unit of the values: Bq/ml"] {
            #expect(text.contains(line + "\n"), "\(line) is not in\n\(text)")
        }
        let other = Self.export([[1, 2], [3, 4, 5]]).export.description(name: "CT", spacing: (0, 0, 0), unit: "")
        for line in ["Sample type: 16-bit signed integer", "Image 0: 2 columns, 1 rows", "Image 1: 3 columns, 1 rows",
                     "Spacing between images (mm): not stated", "Unit of the values: not stated"] {
            #expect(other.contains(line + "\n"), "\(line) is not in\n\(other)")
        }
    }

    @Test func theUnitIsThatOfTheValuesWritten() {
        #expect(RawSeriesExport.unit(suvConverted: false, petUnits: "BQML", rescaleType: "US") == "Bq/ml")
        #expect(RawSeriesExport.unit(suvConverted: true, petUnits: "BQML", rescaleType: "") == "SUV (g/ml)")
        #expect(RawSeriesExport.unit(suvConverted: false, petUnits: "GML", rescaleType: "") == "SUV (g/ml)")
        #expect(RawSeriesExport.unit(suvConverted: false, petUnits: "CNTS", rescaleType: nil) == "CNTS")
        #expect(RawSeriesExport.unit(suvConverted: false, petUnits: nil, rescaleType: "HU") == "HU")
        #expect(RawSeriesExport.unit(suvConverted: false, petUnits: nil, rescaleType: nil).isEmpty)
    }

    /// A normalized or divided series, or the map of a plugin, is in the unit
    /// the screen shows beside its values, whatever the images it came from.
    @Test func calculatedValuesAreNotInTheUnitOfTheirSource() {
        for (suv, units, type) in [(false, nil, "HU"), (true, "BQML", ""), (false, "GML", ""), (false, "BQML", nil)] as [(Bool, String?, String?)] {
            for unit in ["", "1/min"] {
                #expect(RawSeriesExport.unit(suvConverted: suv, petUnits: units, rescaleType: type, calculated: unit) == unit)
            }
        }
    }
}
