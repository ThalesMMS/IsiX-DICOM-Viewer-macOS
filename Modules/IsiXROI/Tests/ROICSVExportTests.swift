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
@testable import IsiXROI

@Suite struct ROICSVExportTests {

    typealias Export = ROICSVExport

    /// An oval with statistics on image 3, a Length on image 1 of a series
    /// without pixel spacing, and a text whose name needs quoting.
    static let entries: [Export.Entry] = [
        Export.Entry(seriesDescription: "Abdomen, portal", seriesInstanceUID: "1.2.3.4", image: 3, instanceNumber: 12,
                     typeCode: Export.TypeCode.oval, name: "liver \"left\"", area: 12.345678, length: nil, unit: .centimetre,
                     statistics: .init(mean: 52.25, deviation: 3.5, minimum: -10, maximum: 120),
                     points: [.init(x: 10.5, y: 20.25, patient: [-100.125, 50, 3.0004])]),
        Export.Entry(seriesDescription: "Abdomen, portal", seriesInstanceUID: "1.2.3.4", image: 1, instanceNumber: nil,
                     typeCode: Export.TypeCode.length, name: "span", area: nil, length: 42, unit: .pixel,
                     statistics: nil,
                     points: [.init(x: 0, y: 0, patient: nil), .init(x: 42, y: 0, patient: [1, 2])]),
        Export.Entry(seriesDescription: "Abdomen, portal", seriesInstanceUID: "1.2.3.4", image: 2, instanceNumber: 5,
                     typeCode: Export.TypeCode.text, name: "line one\nline two, more", area: nil, length: nil, unit: .centimetre,
                     statistics: nil, points: []),
    ]

    @Test func roiFile() {
        var entries = Self.entries
        entries[0].scaleSource = "DICOM calibrated"
        entries[1].scaleSource = "Pixels"
        entries[1].timePoint = 3
        let text = Export.csv(Export.roiRows(entries))
        let expected = "ROI,Series,Series Instance UID,Image,Instance Number,Type,Name,Area,Length,Unit,Mean,SD,Min,Max,Ratio,Numerator ROI,Denominator ROI,Scale Source,Angle (°),Time Point\r\n"
            + "1,\"Abdomen, portal\",1.2.3.4,3,12,Oval,\"liver \"\"left\"\"\",12.3457,,cm,52.250,3.500,-10.000,120.000,,,,DICOM calibrated,,1\r\n"
            + "2,\"Abdomen, portal\",1.2.3.4,1,,Length,span,,42.0000,px,,,,,,,,Pixels,,3\r\n"
            + "3,\"Abdomen, portal\",1.2.3.4,2,5,Text,\"line one\nline two, more\",,,cm,,,,,,,,,,1\r\n"
        #expect(text == expected)
    }

    @Test func pointFile() {
        var entries = Self.entries
        entries[1].timePoint = 3
        let text = Export.csv(Export.pointRows(entries))
        let expected = "ROI,Image,Name,Point,X (px),Y (px),Patient X (mm),Patient Y (mm),Patient Z (mm),Time Point\r\n"
            + "1,3,\"liver \"\"left\"\"\",1,10.500,20.250,-100.125,50.000,3.000,1\r\n"
            + "2,1,span,1,0.000,0.000,,,,3\r\n"
            // A patient point without three coordinates is not written.
            + "2,1,span,2,42.000,0.000,,,,3\r\n"
        #expect(text == expected)
    }

    @Test func quantitativeRowsIncludeCoverageAndPreservePrecision() {
        var entries = Self.entries
        var measurement = Export.Statistics(mean: 1, deviation: 0, minimum: 1, maximum: Double(1).nextUp)
        measurement.mapping = .init(quantity: "Length", unit: "mm", count: 2, requested: 3, ambiguous: false)
        entries[0].statistics = measurement
        let rows = Export.roiRows(entries)
        #expect(rows[1][13] == "1.0000000000000002")
        #expect(Array(rows[1].suffix(5)) == ["Length", "mm", "2", "3", ""])
        #expect(rows.allSatisfy { $0.count == rows[0].count })
        measurement = Export.Statistics(mean: .nan, deviation: .nan, minimum: .nan, maximum: .nan)
        measurement.mapping = .init(quantity: "", unit: "", count: 0, requested: 3, ambiguous: true)
        entries[0].statistics = measurement
        let row = Export.roiRows(entries)[1]
        #expect(row[10...13].allSatisfy { $0.isEmpty })
        #expect(row.last == "Ambiguous")
    }

    @Test func statisticsOfAMapOfSmallValuesKeepTheirDigits() {
        func row(_ mean: Double, _ deviation: Double, _ minimum: Double, _ maximum: Double) -> [String] {
            var entries = Self.entries
            entries[0].statistics = .init(mean: mean, deviation: deviation, minimum: minimum, maximum: maximum)
            return Array(Export.roiRows(entries)[1][10...13])
        }
        // An ADC map in mm²/s, as the Floats of its image give the values: two tissues read apart.
        #expect(row(Double(Float(0.00062)), Double(Float(0.0000412)), Double(Float(0.0004)), Double(Float(0.0009))) == ["0.0006200", "0.0000412", "0.0004000", "0.0009000"])
        #expect(row(0.00149, 0.0001, 0.0011, 0.002) == ["0.001490", "0.000100", "0.001100", "0.002000"])
        #expect(row(-0.00062, 0, -0.002, 0.0001) == ["-0.000620", "0.000000", "-0.002000", "0.000100"])
        // CT, MR and PET are written as they were, a mean near zero among them.
        #expect(row(45, 12.5, -10, 80) == ["45.000", "12.500", "-10.000", "80.000"])
        #expect(row(3.215, 0.4, 1.1, 5.25) == ["3.215", "0.400", "1.100", "5.250"])
        #expect(row(0.02, 8, -30, 30) == ["0.020", "8.000", "-30.000", "30.000"])
        #expect(row(0, 0, 0, 0) == ["0.000", "0.000", "0.000", "0.000"])
    }

    @Test func theScaleOfTheValuesGivesTheDecimals() {
        #expect(MeasuredValueFormat.decimals(minimum: 0, maximum: 0.1) == nil)
        #expect(MeasuredValueFormat.decimals(minimum: -30, maximum: 0.02) == nil)
        #expect(MeasuredValueFormat.decimals(minimum: 0, maximum: 0) == nil)
        #expect(MeasuredValueFormat.decimals(minimum: .nan, maximum: .nan) == nil)
        #expect(MeasuredValueFormat.decimals(minimum: 0, maximum: 0.0999) == 5)
        #expect(MeasuredValueFormat.decimals(minimum: 0.0004, maximum: 0.002) == 6)
        // The formats of the label, as the catalogs have them, by position or not.
        for (usual, small) in [("Mean: %0.3f%@", "Mean: %0.6f%@"), ("Sum: %0.0f%@", "Sum: %0.6f%@"), ("Wert: %1$.3f%2$@", "Wert: %1$.6f%2$@"), ("%@\t%.3f\t%.3f", "%@\t%.6f\t%.6f")] {
            #expect(MeasuredValueFormat.format(usual, decimals: 6) == small)
            #expect(MeasuredValueFormat.format(usual, decimals: nil) == usual)
        }
    }

    @Test func anglesHaveAColumnOfTheirOwn() {
        func row(_ code: Int, angle: Double?) -> [String] {
            var entry = Export.Entry(seriesDescription: "Spine", seriesInstanceUID: "1.2.3.4", image: 1, instanceNumber: 1, typeCode: code, name: "a",
                                     area: nil, length: nil, unit: .centimetre, statistics: nil, points: [])
            entry.scaleSource = "Detector"
            entry.angle = angle
            return Export.roiRows([entry])[1]
        }
        let area = Export.roiHeader.firstIndex(of: "Area")!, mean = Export.roiHeader.firstIndex(of: "Mean")!
        for code in [Export.TypeCode.angle, Export.TypeCode.dynamicAngle] {
            let fields = row(code, angle: 26.5651)
            #expect(fields.suffix(3) == ["Detector", "26.565", "1"] && fields.count == Export.roiHeader.count)
            #expect(fields[area] == "" && fields[mean...mean + 3].allSatisfy(\.isEmpty))
        }
        let column = Export.roiHeader.firstIndex(of: "Angle (°)")!
        #expect(row(Export.TypeCode.axis, angle: nil)[column] == "")
        #expect(row(Export.TypeCode.angle, angle: .nan)[column] == "")
        #expect(Export.roiHeader.suffix(3) == ["Scale Source", "Angle (°)", "Time Point"])
        #expect(Export.pointHeader.last == "Time Point")
    }

    @Test func headersAreFixed() {
        #expect(Export.csv([Export.roiHeader]) == "ROI,Series,Series Instance UID,Image,Instance Number,Type,Name,Area,Length,Unit,Mean,SD,Min,Max,Ratio,Numerator ROI,Denominator ROI,Scale Source,Angle (°),Time Point\r\n")
        #expect(Export.roiRows([]) == [Export.roiHeader])
        #expect(Export.pointRows([]) == [Export.pointHeader])
    }

    @Test func numbersUseADotWhateverTheLocale() {
        #expect(Export.number(1234567.5, decimals: 4) == "1234567.5000")
        #expect(Export.number(-0.00001, decimals: 3) == "0.000")
        #expect(Export.number(-0.4, decimals: 0) == "0")
        #expect(Export.number(-2.5, decimals: 1) == "-2.5")
        #expect(Export.number(0.12345, decimals: 3) == "0.123")
        #expect(Export.number(.nan, decimals: 3) == "")
        #expect(Export.number(.infinity, decimals: 3) == "")
        #expect(Export.number(nil, decimals: 3) == "")
    }

    @Test func quoting() {
        #expect(Export.field("plain") == "plain")
        #expect(Export.field("a,b") == "\"a,b\"")
        #expect(Export.field("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(Export.field("a\rb") == "\"a\rb\"")
        #expect(Export.field("a\r\nb") == "\"a\r\nb\"")
        #expect(Export.field("") == "")
    }

    @Test func fileBytes() {
        let data = Export.roiFile([])
        #expect(data.prefix(3) == Data([0xEF, 0xBB, 0xBF]))
        #expect(String(decoding: data.dropFirst(3), as: UTF8.self) == Export.csv([Export.roiHeader]))
        let accented = Export.data("Fígado")
        #expect(String(decoding: accented.dropFirst(3), as: UTF8.self) == "Fígado")
    }

    @Test func kinds() {
        for code in [Export.TypeCode.rectangle, Export.TypeCode.oval, Export.TypeCode.closedPolygon,
                     Export.TypeCode.openPolygon, Export.TypeCode.pencil, Export.TypeCode.brush] {
            #expect(Export.hasArea(typeCode: code) && Export.hasStatistics(typeCode: code) && !Export.hasLength(typeCode: code))
        }
        #expect(Export.hasLength(typeCode: Export.TypeCode.length) && !Export.hasArea(typeCode: Export.TypeCode.length))
        #expect(!Export.hasStatistics(typeCode: Export.TypeCode.length))
        #expect(Export.hasStatistics(typeCode: Export.TypeCode.tagt) && !Export.hasArea(typeCode: Export.TypeCode.tagt))
        for code in [Export.TypeCode.text, Export.TypeCode.arrow, Export.TypeCode.angle, Export.TypeCode.point,
                     Export.TypeCode.axis, Export.TypeCode.dynamicAngle] {
            #expect(!Export.hasArea(typeCode: code) && !Export.hasLength(typeCode: code) && !Export.hasStatistics(typeCode: code))
        }
        // Two lines are drawn with the scale of the image, but enclose nothing.
        for code in [Export.TypeCode.axis, Export.TypeCode.dynamicAngle, Export.TypeCode.length, Export.TypeCode.oval] {
            #expect(Export.hasScale(typeCode: code))
        }
        #expect(!Export.hasScale(typeCode: Export.TypeCode.angle) && !Export.hasScale(typeCode: Export.TypeCode.text))
        #expect(Export.typeName(Export.TypeCode.closedPolygon) == "Closed Polygon")
        #expect(Export.typeName(Export.TypeCode.brush) == "Brush")
        // The two-line ROI of type 27 is the Cobb's Angle tool.
        #expect(Export.typeName(Export.TypeCode.dynamicAngle) == "Cobb's Angle")
        #expect(Export.typeName(99) == "Type 99")
    }

    @Test func pointsFileBesideTheROIFile() {
        let url = URL(fileURLWithPath: "/tmp/exports/Liver ROIs.csv")
        #expect(Export.pointsFileURL(for: url).path == "/tmp/exports/Liver ROIs points.csv")
        #expect(Export.pointsFileURL(for: URL(fileURLWithPath: "/tmp/a")).path == "/tmp/a points.csv")
    }
}
