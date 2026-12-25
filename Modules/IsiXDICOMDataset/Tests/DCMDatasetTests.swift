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
import IsiXDICOMFile
import XCTest
@testable import IsiXDICOMDataset

/// The model without a host: what it computes itself. Reading, writing and
/// decoding encapsulated pixels need the DCMTK adapter and are checked by the
/// tests of tests/ against the Debug build.
final class DCMDatasetTests: XCTestCase {

    func testTransferSyntaxesWithoutDCMTK() throws {
        let big = DCMTransferSyntax.explicitVRBigEndianTransferSyntax()
        XCTAssertEqual(big.name, "ExplicitVRBigEndian")
        XCTAssertFalse(big.isLittleEndian)
        XCTAssertFalse(big.isEncapsulated)
        let implicit = DCMTransferSyntax.implicitVRLittleEndianTransferSyntax()
        XCTAssertFalse(implicit.isExplicit)
        XCTAssertTrue(DCMTransferSyntax.rleLosslessTransferSyntax().isEncapsulated)
        let unknown = try XCTUnwrap(DCMTransferSyntax(ts: "1.2.3"))
        XCTAssertEqual(unknown.name, "Unknown Syntax")
        XCTAssertNil(DCMTransferSyntax(ts: ""))
        XCTAssertEqual(DCMTransferSyntax(ts: "1.2.840.10008.1.2.1"), DCMTransferSyntax.explicitVRLittleEndianTransferSyntax())
    }

    func testValueLengthFollowsTheVR() {
        func length(_ vr: String, _ values: [Any]) -> Int {
            DCMAttribute(attributeTag: DICOMAttributeTag(group: 0x0009, element: 0x0010), vr: vr,
                         values: NSMutableArray(array: values)).valueLength
        }
        XCTAssertEqual(length("US", [1, 2, 3]), 6)
        XCTAssertEqual(length("FD", [1.5]), 8)
        XCTAssertEqual(length("DA", [DICOMCalendarDate.calendarDate(), DICOMCalendarDate.calendarDate()]), 17)
        XCTAssertEqual(length("OB", [Data(count: 5), Data(count: 3)]), 8)
        XCTAssertEqual(length("LO", ["Ab", "Ç"]), 4)
        XCTAssertEqual(DCMSequenceAttribute(attributeTag: nil).valueLength, 0xFFFFFFFF)
    }

    func testReportTextOfEveryKindOfValue() {
        func text(_ vr: String, _ values: [Any?]) -> String? {
            DCMAttribute(attributeTag: DICOMAttributeTag(group: 0x0009, element: 0x0010), vr: vr,
                         values: NSMutableArray(array: values.compactMap { $0 })).reportText(locale: Locale(identifier: "pt_BR"))
        }
        XCTAssertEqual(text("DA", [DICOMCalendarDate.dicomDate("20240305")]), "05/03/2024")
        XCTAssertEqual(text("DA", [DICOMCalendarDate.dicomDate("20240305"), DICOMCalendarDate.dicomDate("20231231")]), "05/03/2024, 31/12/2023")
        XCTAssertEqual(text("DA", [DICOMCalendarDate.dicomDate("202403")]), "2024-03")
        XCTAssertEqual(text("TM", [DICOMCalendarDate.dicomTime("235959.900000")]), "23:59:59")
        XCTAssertEqual(text("DT", [DICOMCalendarDate.dicomDateTime("20240305013000.5+0900")]), "05/03/2024 01:30:00")
        XCTAssertEqual(text("DT", [DICOMCalendarDate.dicomDateTime("20240305")]), "05/03/2024")
        XCTAssertEqual(text("US", [512]), "512")
        XCTAssertEqual(text("FD", [0.7, -1.25]), "0.7, -1.25")
        XCTAssertEqual(text("FL", [NSNumber(value: Float(0.1))]), "0.1")
        XCTAssertEqual(text("DS", ["0.50", "0.50"]), "0.50, 0.50")
        XCTAssertEqual(text("LO", ["Fabricante"]), "Fabricante")
        XCTAssertEqual(text("CS", ["ORIGINAL", "PRIMARY", "AXIAL"]), "ORIGINAL, PRIMARY, AXIAL")
        XCTAssertEqual(text("LT", ["one", "two"]), "one\\two")
        XCTAssertNil(text("OB", [Data([1, 2])]))
        XCTAssertNil(text("AT", [0x0010_0008]))
        XCTAssertNil(text("DA", []))
    }

    private static let namedAttributes = ["Rows", "PixelData", "PatientName", "PatientsName", "Modality", "NoSuchName", "rows", "Patients", ""]

    private func objectWithNamedAttributes() -> DCMObject {
        let object = DCMObject()
        for (name, value) in [("Rows", 512), ("PatientName", "DOE^JANE")] as [(String, Any)] {
            object.setAttributeValues([value], forName: name)
        }
        object.setAttribute(DCMAttribute(attributeTag: DICOMAttributeTag.tag(withName: "PixelData"), vr: "OB", values: [Data([1])]))
        return object
    }

    func testANameFindsTheAttributeOfItsTag() {
        let object = objectWithNamedAttributes()
        for name in Self.namedAttributes + [nil] {
            XCTAssertTrue(object.attribute(withName: name) === object.attribute(for: DICOMAttributeTag.tag(withName: name)), name ?? "nil")
            XCTAssertEqual(DICOMTagDictionary.key(forName: name), DICOMAttributeTag.tag(withName: name)?.stringValue, name ?? "nil")
        }
        XCTAssertEqual(object.attributeValue(withName: "PatientsName") as? String, "DOE^JANE")
        XCTAssertNil(object.attribute(withName: "Modality"), "in the dictionary, not in the object")
        XCTAssertNil(object.attribute(withName: "NoSuchName"))
    }

    /// Making the tag to ask for its key cost about twenty times the search.
    func testANameIsLookedUpWithoutMakingItsTag() {
        let object = objectWithNamedAttributes()
        func time(_ body: () -> Void) -> Duration {
            (0..<5).map { _ in ContinuousClock().measure { for _ in 0..<5_000 { autoreleasepool(invoking: body) } } }.min()!
        }
        let byName = time { _ = object.attribute(withName: "Rows") }
        let throughATag = time { _ = object.attribute(for: DICOMAttributeTag.tag(withName: "Rows")) }
        XCTAssertLessThan(byName, throughATag / 2)
    }

    func testThreadsFindTheSameAttributes() {
        let object = objectWithNamedAttributes()
        let names = Self.namedAttributes
        let expected = names.map { object.attribute(withName: $0).map(ObjectIdentifier.init) }
        DispatchQueue.concurrentPerform(iterations: 2_000) { index in
            let at = index % names.count
            XCTAssertEqual(object.attribute(withName: names[at]).map(ObjectIdentifier.init), expected[at])
        }
    }

    func testAnEncapsulatedPDFIsNotSaidToBeFreeOfThePatient() {
        let object = DCMObject.encapsulatedPDF(Data("%PDF".utf8))
        XCTAssertEqual(object.attributeValue(withName: "BurnedInAnnotation") as? String, "YES")
        XCTAssertEqual(object.attributeValue(withName: "MIMETypeOfEncapsulatedDocument") as? String, "application/pdf")
    }

    func testAnonymizedStringsAreStable() {
        let object = DCMObject(transferSyntax: nil, characterSet: DICOMCharacterSet(code: "ISO_IR 100"), isSequence: false)
        let first = object.anonymizeString("DOE^JANE")
        XCTAssertEqual(first, object.anonymizeString("DOE^JANE"))
        XCTAssertEqual(first?.count, 8)
        XCTAssertNotEqual(first, object.anonymizeString("DOE^JOHN"))
    }

    private func colourImage(columns: Int, samplesPerPixel: Int) -> DCMObject {
        let object = DCMObject()
        for (name, value) in [("Rows", 1), ("Columns", columns), ("BitsStored", 8), ("BitsAllocated", 8),
                              ("SamplesperPixel", samplesPerPixel)] {
            object.setAttributeValues([value], forName: name)
        }
        return object
    }

    func testPaletteFramesBecomeRGB() {
        let object = colourImage(columns: 3, samplesPerPixel: 1)
        object.setAttributeValues(NSMutableArray(object: "PALETTE COLOR"), forName: "PhotometricInterpretation")
        for (name, table) in [("Red", [0, 255]), ("Green", [10, 20]), ("Blue", [30, 40])] {
            object.setAttributeValues(NSMutableArray(array: [2, 0, 8]), forName: "\(name)PaletteColorLookupTableDescriptor")
            object.setAttributeValues(NSMutableArray(object: Data(table.map { UInt8($0) })),
                                      forName: "\(name)PaletteColorLookupTableData")
        }
        let pixels = DCMPixelDataAttribute(attributeTag: DICOMAttributeTag.tag(withName: "PixelData"), vr: "OB",
                                           values: NSMutableArray(object: Data([0, 1, 7])), object: object,
                                           transferSyntax: DCMTransferSyntax.explicitVRLittleEndianTransferSyntax(),
                                           frameSource: nil)
        object.setAttribute(pixels)
        // Values past the last entry take the last.
        XCTAssertEqual(pixels.decodeFrame(at: 0) as Data?, Data([0, 10, 30, 255, 20, 40, 255, 20, 40]))
        XCTAssertNil(pixels.decodeFrame(at: 1))
    }

    /// The frame of a palette of one entry per value of the stored bits: red
    /// rises over it, green falls, blue is 7.
    private func paletteFrame(allocated: Int, stored: Int, highBit: Int? = nil, columns: Int, _ data: Data) -> Data? {
        var shortIndices: DCMPixelDataAttribute.ShortIndices?
        return paletteFrame(allocated: allocated, stored: stored, highBit: highBit, columns: columns, data, shortIndices: &shortIndices)
    }

    private func paletteFrame(allocated: Int, stored: Int, highBit: Int? = nil, columns: Int, _ data: Data, source: DCMPixelFrameSource? = nil,
                              shortIndices: inout DCMPixelDataAttribute.ShortIndices?) -> Data? {
        let object = colourImage(columns: columns, samplesPerPixel: 1)
        object.setAttributeValues([allocated], forName: "BitsAllocated")
        object.setAttributeValues([stored], forName: "BitsStored")
        if let highBit { object.setAttributeValues([highBit], forName: "HighBit") }
        object.setAttributeValues(["PALETTE COLOR"], forName: "PhotometricInterpretation")
        let last = (1 << stored) - 1
        let red = Data((0...last).map { UInt8($0 * 255 / last) })
        for (name, table) in [("Red", red), ("Green", Data(red.reversed())), ("Blue", Data(repeating: 7, count: red.count))] {
            object.setAttributeValues([last + 1, 0, 8], forName: "\(name)PaletteColorLookupTableDescriptor")
            object.setAttributeValues([table], forName: "\(name)PaletteColorLookupTableData")
        }
        let pixels = DCMPixelDataAttribute(attributeTag: DICOMAttributeTag.tag(withName: "PixelData"), vr: "OW",
                                           values: [data], object: object,
                                           transferSyntax: DCMTransferSyntax.explicitVRLittleEndianTransferSyntax(),
                                           frameSource: source)
        object.setAttribute(pixels)
        return withExtendedLifetime(object) { pixels.decodeFrame(at: 0, shortIndices: &shortIndices) as Data? }
    }

    /// The reader that keeps the file, with a native frame of one image.
    private final class NativeFrame: NSObject, DCMPixelFrameSource {
        func frame(at index: Int32, of attribute: DCMPixelDataAttribute, colourModel: AutoreleasingUnsafeMutablePointer<NSString?>,
                   interleaved: UnsafeMutablePointer<ObjCBool>) -> Data? {
            attribute.values?[Int(index)] as? Data
        }
    }

    /// A frame cut short has the colours of the indices it has, the size of the
    /// picture, and says how much of it came.
    func testAPaletteFrameSaysThatItHasFewerIndicesThanPixels() {
        for source in [nil, NativeFrame()] {
            for (allocated, indices) in [(8, Data([0, 255, 0, 255])), (16, Data([0, 0, 255, 0, 0, 0, 255, 0]))] {
                func frame(_ carried: Int) -> (rgb: Data?, short: DCMPixelDataAttribute.ShortIndices?) {
                    var short: DCMPixelDataAttribute.ShortIndices? = (-1, -1)
                    let rgb = paletteFrame(allocated: allocated, stored: allocated == 8 ? 8 : 12, columns: 4, indices.prefix(carried),
                                           source: source, shortIndices: &short)
                    return (rgb, short)
                }
                let whole = frame(indices.count), half = frame(indices.count / 2), none = frame(0)
                XCTAssertEqual(whole.rgb?.count, 12)
                XCTAssertNil(whole.short)
                XCTAssertEqual(half.rgb, whole.rgb.map { $0.prefix(6) + Data(count: 6) })
                XCTAssertEqual(half.short?.carried, indices.count / 2)
                XCTAssertEqual(half.short?.needed, indices.count)
                XCTAssertEqual(none.rgb, Data(count: 12))
                XCTAssertEqual(none.short?.carried, 0)
                XCTAssertEqual(none.short?.needed, indices.count)
            }
        }
    }

    /// Bits Allocated is the room of an index, and Bits Stored its size.
    func testPaletteIndicesOfAnyDepth() {
        func words(_ indices: [Int]) -> Data { indices.map { UInt16($0).littleEndian }.withUnsafeBytes { Data($0) } }
        func bytes(_ indices: [Int]) -> Data { Data(indices.map { UInt8($0) }) }
        for (allocated, stored) in [(16, 16), (16, 12), (16, 10), (16, 8), (8, 8), (8, 6)] {
            let last = (1 << stored) - 1
            let indices = [0, last / 4, last / 2, last, 1]
            let colours = Data(indices.flatMap { [UInt8($0 * 255 / last), UInt8((last - $0) * 255 / last), 7] })
            let data = allocated == 8 ? bytes(indices) : words(indices)
            let depth = "\(allocated)/\(stored)"
            XCTAssertEqual(paletteFrame(allocated: allocated, stored: stored, columns: 5, data), colours, depth)
            // The bits above the index are not part of it.
            let above = allocated == 8 ? bytes(indices.map { $0 | (0xff & ~last) }) : words(indices.map { $0 | (0xffff & ~last) })
            XCTAssertEqual(paletteFrame(allocated: allocated, stored: stored, highBit: stored - 1, columns: 5, above), colours, depth)
            // Unless High Bit places it there; samples at bit 0 stay there whatever it says.
            let shift = allocated - stored
            let high = allocated == 8 ? bytes(indices.map { $0 << shift }) : words(indices.map { $0 << shift })
            XCTAssertEqual(paletteFrame(allocated: allocated, stored: stored, highBit: allocated - 1, columns: 5, high), colours, depth)
            XCTAssertEqual(paletteFrame(allocated: allocated, stored: stored, highBit: allocated - 1, columns: 5, data), colours, depth)
            // One byte per pixel, declared as 16 bits, and with the byte that evens the length.
            if stored == 8 {
                XCTAssertEqual(paletteFrame(allocated: 16, stored: 8, columns: 5, bytes(indices)), colours)
                XCTAssertEqual(paletteFrame(allocated: 16, stored: 8, columns: 5, bytes(indices + [0])), colours)
            }
        }
        // Samples of other sizes are not read, rather than shown black.
        XCTAssertNil(paletteFrame(allocated: 32, stored: 16, columns: 2, Data(count: 8)))
        XCTAssertNil(paletteFrame(allocated: 1, stored: 1, columns: 8, Data([0xff])))
    }

    func testYBRFullBecomesRGB() {
        let object = DCMObject()
        let pixels = DCMPixelDataAttribute(attributeTag: nil, vr: "OB", values: NSMutableArray(), object: object,
                                           transferSyntax: nil, frameSource: nil)
        pixels.rows = 1
        pixels.columns = 2
        let rgb = pixels.convertYBrToRGB(Data([128, 128, 128, 255, 128, 128]) as NSData, kind: "YBR_FULL", isPlanar: false)
        XCTAssertEqual(rgb as Data?, Data([128, 128, 128, 255, 255, 255]))
        XCTAssertNil(pixels.convertYBrToRGB(Data(count: 6) as NSData, kind: "YBR_FULL_422", isPlanar: true))
    }

    func testNative422SlicesAllFramesBeforeRGBConversion() {
        let object = colourImage(columns: 4, samplesPerPixel: 3)
        let luminances: [[UInt8]] = [[10, 11, 12, 13], [20, 21, 22, 23], [30, 31, 32, 33]]
        let subsampled = luminances.map { y in Data([y[0], y[1], 128, 128, y[2], y[3], 128, 128]) }
        let rgb = luminances.map { Data($0.flatMap { [$0, $0, $0] }) }
        for kind in ["YBR_FULL_422", "YBR_PARTIAL_422", "RGB"] {
            object.setAttributeValues([kind], forName: "PhotometricInterpretation")
            let frames = kind == "RGB" ? rgb : subsampled
            let stored = Data(frames.joined())
            let pixels = DCMPixelDataAttribute(attributeTag: DICOMAttributeTag.tag(withName: "PixelData"), vr: "OB",
                                               values: [stored], object: object,
                                               transferSyntax: DCMTransferSyntax.explicitVRLittleEndianTransferSyntax(),
                                               frameSource: nil)
            // The host supplies the full tag dictionary, including Number of Frames.
            pixels.numberOfFrames = 3
            object.setAttribute(pixels)
            for i in frames.indices {
                XCTAssertEqual(pixels.createFrame(at: Int32(i)) as Data?, frames[i], kind)
                if kind != "YBR_PARTIAL_422" {
                    XCTAssertEqual(pixels.decodeFrame(at: Int32(i)) as Data?, rgb[i], kind)
                }
            }
            XCTAssertNil(pixels.nativeFrame(at: 2, in: stored.dropLast() as NSData))
            XCTAssertNil(pixels.createFrame(at: 3))
        }
        let fragments = [Data(), Data([1, 2]), Data([3, 4]), Data([5, 6])]
        let encoded = DCMPixelDataAttribute(attributeTag: nil, vr: "OB", values: NSMutableArray(array: fragments),
                                            object: object, transferSyntax: DCMTransferSyntax.rleLosslessTransferSyntax(),
                                            frameSource: nil)
        encoded.numberOfFrames = 3
        for i in 0..<3 {
            XCTAssertEqual(encoded.createFrame(at: Int32(i)) as Data?, fragments[i + 1])
        }
    }

    func testFramesOfOneBitBeginWhereTheLastOneEnds() {
        // Three frames of 5 x 3: 45 bits, in 6 bytes, from the least significant bit on.
        let frames: [[Int]] = [[1, 0, 0, 0, 1, 1, 1, 0, 0, 0, 1, 0, 1, 0, 1],
                               [0, 1, 1, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 1, 1],
                               [1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1]]
        func packed(_ bits: [Int]) -> Data {
            Data(stride(from: 0, to: bits.count, by: 8).map { at in
                (0..<min(8, bits.count - at)).reduce(UInt8(0)) { $0 | UInt8(bits[at + $1]) << UInt8($1) }
            })
        }
        let object = colourImage(columns: 5, samplesPerPixel: 1)
        object.setAttributeValues(["MONOCHROME2"], forName: "PhotometricInterpretation")
        func pixels(rows: Int32, _ stored: Data) -> DCMPixelDataAttribute {
            let pixels = DCMPixelDataAttribute(attributeTag: DICOMAttributeTag.tag(withName: "PixelData"), vr: "OB", values: [stored],
                                               object: object, transferSyntax: DCMTransferSyntax.explicitVRLittleEndianTransferSyntax(),
                                               frameSource: nil)
            pixels.rows = rows
            pixels.columns = 5
            pixels.bitsAllocated = 1
            pixels.numberOfFrames = 3
            return pixels
        }
        let stored = packed(frames.flatMap { $0 }), attribute = pixels(rows: 3, stored)
        XCTAssertEqual(stored.count, 6)
        for i in frames.indices {
            XCTAssertEqual(attribute.decodeFrame(at: Int32(i)) as Data?, packed(frames[i]))
        }
        XCTAssertNil(attribute.nativeFrame(at: 2, in: stored.dropLast() as NSData))
        // Written one after another, frames that end inside a byte would move.
        attribute.decodeData()
        XCTAssertFalse(attribute.isDecoded)
        let whole = pixels(rows: 8, Data(1...15))
        whole.decodeData()
        XCTAssertEqual(whole.values as? [Data], [Data(1...5), Data(6...10), Data(11...15)])
    }

    func testAFrameCountThatIsNoneIsOneFrame() {
        let stored = Data(1...12)
        func pixels(_ count: [Any]?) -> DCMPixelDataAttribute {
            let object = colourImage(columns: 4, samplesPerPixel: 1)
            object.setAttributeValues(["MONOCHROME2"], forName: "PhotometricInterpretation")
            if let count { object.setAttributeValues(NSMutableArray(array: count), forName: "NumberofFrames") }
            XCTAssertEqual(object.attribute(withName: "NumberofFrames") != nil, count != nil)
            let pixels = DCMPixelDataAttribute(attributeTag: DICOMAttributeTag.tag(withName: "PixelData"), vr: "OB", values: [stored],
                                               object: object, transferSyntax: DCMTransferSyntax.explicitVRLittleEndianTransferSyntax(),
                                               frameSource: nil)
            pixels.rows = count as? [String] == ["3"] ? 1 : 3
            object.setAttribute(pixels)
            return pixels
        }
        for count in [nil, [], [""], ["0"], ["-1"], ["1"]] as [[Any]?] {
            let image = pixels(count)
            XCTAssertEqual(image.numberOfFrames, 1, "\(String(describing: count))")
            XCTAssertEqual(image.decodeFrame(at: 0) as Data?, stored, "\(String(describing: count))")
            XCTAssertNil(image.decodeFrame(at: 1))
        }
        let three = pixels(["3"])
        XCTAssertEqual(three.numberOfFrames, 3)
        XCTAssertEqual((0..<3).map { three.decodeFrame(at: $0) as Data? }, [Data(1...4), Data(5...8), Data(9...12)])
    }

    func testSecondaryCaptureClassesFollowTheBitDepth() {
        XCTAssertEqual(DCMObject.secondaryCaptureObject(withBitDepth: 8, samplesPerPixel: 3, numberOfFrames: 2)
            .attributeValue(withName: "SOPClassUID") as? String, "1.2.840.10008.5.1.4.1.1.7.4")
        XCTAssertEqual(DCMObject.secondaryCaptureObject(withBitDepth: 16, samplesPerPixel: 1, numberOfFrames: 2)
            .attributeValue(withName: "SOPClassUID") as? String, "1.2.840.10008.5.1.4.1.1.7.3")
        XCTAssertEqual(DCMObject.secondaryCaptureObject(withBitDepth: 8, samplesPerPixel: 1, numberOfFrames: 1)
            .attributeValue(withName: "SOPClassUID") as? String, "1.2.840.10008.5.1.4.1.1.7")
        let pdf = DCMObject.encapsulatedPDF(Data("%PDF".utf8))
        XCTAssertEqual(pdf.attributeValue(withName: "MIMETypeOfEncapsulatedDocument") as? String, "application/pdf")
        XCTAssertEqual((pdf.attributeValue(withName: "SOPInstanceUID") as? String)?.hasPrefix("1.3.6.1.4.1.19291.2.1.3."), true)
    }
}
