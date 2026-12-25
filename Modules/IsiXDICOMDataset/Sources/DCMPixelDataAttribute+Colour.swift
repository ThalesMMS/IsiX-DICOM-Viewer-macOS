/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, Êversion 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ÊSee the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ÊIf not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: Ê OsiriX
 ÊCopyright (c) OsiriX Team
 ÊAll rights reserved.
 ÊDistributed under GNU - LGPL
 Ê
 ÊSee http://www.osirix-viewer.com/copyright.html for details.
 Ê Ê This software is distributed WITHOUT ANY WARRANTY; without even
 Ê Ê the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 Ê Ê PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation

/// YBR and palette colour to interleaved 8-bit RGB.
extension DCMPixelDataAttribute {

    /// The frame as RGB when it is YBR or palette colour, unchanged otherwise.
    @objc(convertDataToRGBColorSpace:)
    public func convertDataToRGBColorSpace(_ data: NSData) -> NSData? {
        let object = dcmObject
        let colorspace = object?.attributeValue(withName: "PhotometricInterpretation") as? String
        let isPlanar = Self.int(object?.attributeValue(withName: "PlanarConfiguration")) != 0
        if colorspace?.hasPrefix("YBR") == true {
            return convertYBrToRGB(data, kind: colorspace!, isPlanar: isPlanar)
        }
        if colorspace?.hasPrefix("PALETTE") == true {
            return convertPaletteToRGB(data)
        }
        return data
    }

    // MARK: YBR

    /// One place where a luminance and two chrominance samples become a colour.
    /// PS 3.3 C.7.6.3.1.2: YBR_FULL uses the whole 0-255 range for luminance, and
    /// YBR_PARTIAL reserves 16-235 for it, which is the same matrix with the range
    /// scaled. Fixed point, fifteen fractional bits.
    static func ybrToRGB(luminance: Int, blueDifference: Int, redDifference: Int,
                            partialRange: Bool) -> (UInt8, UInt8, UInt8) {
        let blue = blueDifference - 128
        let red = redDifference - 128
        var r: Int, g: Int, b: Int
        if partialRange {
            let y = luminance - 16
            r = 38142 * y + 52298 * red
            g = 38142 * y - 26640 * red - 12845 * blue
            b = 38142 * y + 66093 * blue
        } else {
            r = 32768 * luminance + 45941 * red
            g = 32768 * luminance - 23401 * red - 11277 * blue
            b = 32768 * luminance + 58065 * blue
        }
        func clamp(_ value: Int) -> UInt8 { UInt8(min(max((value + 16384) >> 15, 0), 255)) }
        return (clamp(r), clamp(g), clamp(b))
    }

    /// YBR_FULL, YBR_PARTIAL and their 4:2:2 forms (a pair of luminances, then
    /// the two chrominances they share) as RGB; planar only for the full-sampled kinds.
    @objc(convertYBrToRGB:kind:isPlanar:)
    public func convertYBrToRGB(_ ybrData: NSData?, kind: String, isPlanar: Bool) -> NSData? {
        // The planar configuration should be 0 whenever YBR_FULL_422 or
        // YBR_PARTIAL_422 is used.
        if kind != "YBR_FULL" && isPlanar { return nil }
        guard let ybrData else { return nil }
        let length = Int(Int32(truncatingIfNeeded: rows &* columns &* 3))
        guard length >= 0, let rgbData = NSMutableData(length: length) else { return nil }
        let size = Int(rows) * Int(columns)
        let partialRange = kind.hasPrefix("YBR_PARTIAL")
        let subsampled = kind.hasSuffix("_422") || kind.hasSuffix("_420")
        let ybr = ybrData.bytes.assumingMemoryBound(to: UInt8.self)
        let rgb = rgbData.mutableBytes.assumingMemoryBound(to: UInt8.self)
        func put(_ at: Int, _ y: UInt8, _ cb: UInt8, _ cr: UInt8) {
            guard at + 2 < length else { return }
            let colour = Self.ybrToRGB(luminance: Int(y), blueDifference: Int(cb), redDifference: Int(cr),
                                  partialRange: partialRange)
            rgb[at] = colour.0
            rgb[at + 1] = colour.1
            rgb[at + 2] = colour.2
        }

        if isPlanar {
            // Three planes, one after the other.
            guard ybrData.length >= size * 3 else {
                NSLog("YBR planar data holds %ld of the %ld bytes the object declares", ybrData.length, size * 3)
                return nil
            }
            for index in 0..<max(size, 0) {
                put(index * 3, ybr[index], ybr[size + index], ybr[2 * size + index])
            }
        } else if subsampled {
            var pairs = size / 2
            if ybrData.length < pairs * 4 {
                pairs = ybrData.length / 4
                NSLog("YBR_422 data holds %ld of the %ld pixel pairs the object declares", pairs, size / 2)
            }
            for pair in 0..<max(pairs, 0) {
                let cb = ybr[pair * 4 + 2], cr = ybr[pair * 4 + 3]
                put(pair * 6, ybr[pair * 4], cb, cr)
                put(pair * 6 + 3, ybr[pair * 4 + 1], cb, cr)
            }
        } else {
            var count = size
            if ybrData.length < size * 3 {
                count = ybrData.length / 3
                NSLog("YBR data holds %ld of the %ld pixels the object declares", count, size)
            }
            for index in 0..<max(count, 0) {
                put(index * 3, ybr[index * 3], ybr[index * 3 + 1], ybr[index * 3 + 2])
            }
        }
        return rgbData
    }

    // MARK: Palette

    /// What the Objective-C original raised, and caught, on a descriptor or
    /// table it could not read.
    private struct PaletteException: Error {
        let name: String
    }

    private static func element(_ array: [Any]?, _ index: Int) throws -> Any? {
        guard let array else { return nil }
        guard index < array.count else { throw PaletteException(name: "NSRangeException") }
        return array[index]
    }

    private static func intValue(_ value: Any?) throws -> Int32 {
        guard let value else { return 0 }
        if let number = value as? NSNumber { return number.int32Value }
        if let string = value as? NSString { return string.intValue }
        throw PaletteException(name: "NSInvalidArgumentException")
    }

    private static func dataValue(_ value: Any?) throws -> NSData? {
        guard let value else { return nil }
        guard let data = value as? NSData else { throw PaletteException(name: "NSInvalidArgumentException") }
        return data
    }

    /// A pixel value below the first one the table maps takes the first entry,
    /// one above the last takes the last: PS 3.3 C.7.6.3.1.5.
    static func paletteEntry(for value: Int, first: Int, entries: Int) -> Int {
        guard entries > 0 else { return 0 }
        if value - first < 0 { return 0 }
        if value - first >= entries { return entries - 1 }
        return value - first
    }

    /// Expands one segmented palette lookup table (PS 3.3 C.7.9.2): a stream of
    /// segments, each a type and a length, then whatever that type needs. Nothing in
    /// the stream is trusted - not the length to stay inside the stream, not the
    /// total to stay inside the table, not an offset to point at a segment.
    static func expandSegmentedPalette(_ segmented: NSData?, into table: inout [UInt16]) -> Int {
        guard let segmented, !table.isEmpty else { return 0 }
        let count = segmented.length / 2
        let stream = segmented.bytes
        func word(_ at: Int) -> Int {
            Int(UInt16(littleEndian: stream.loadUnaligned(fromByteOffset: at * 2, as: UInt16.self)))
        }
        let entries = table.count
        var filled = 0
        /// Expands the discrete or linear segment at the word `at`, and moves
        /// past it. False when there is none there.
        func expandSegment(_ at: inout Int) -> Bool {
            guard at + 1 < count, word(at) <= 1 else { return false }
            let isLinear = word(at) == 1
            var length = word(at + 1)
            at += 2
            if isLinear {
                // Linear: interpolate from the last entry to one value.
                guard at < count else { return false }
                let from = filled > 0 ? Int(table[filled - 1]) : 0
                let to = word(at)
                var index = 1
                while index <= length && filled < entries {
                    table[filled] = UInt16(truncatingIfNeeded: from + ((to - from) * index) / length)
                    filled += 1
                    index += 1
                }
                at += 1
            } else {
                // Discrete: one value per entry.
                length = min(length, count - at)
                var index = 0
                while index < length && filled < entries {
                    table[filled] = UInt16(word(at + index))
                    filled += 1
                    index += 1
                }
                at += length
            }
            return true
        }
        /// Expands again the segments an indirect one names: as many as its
        /// length, from the byte of the stream its two words give, the low one
        /// first. False when they are not discrete or linear segments of the
        /// stream. One that adds no entry counts as none: the table bounds the
        /// work only while every segment fills some of it.
        func expandIndirectSegment(at: Int) -> Bool {
            guard at + 3 < count else { return false }
            let offset = word(at + 2) | word(at + 3) << 16
            guard offset.isMultiple(of: 2) else { return false }
            var source = offset / 2
            for _ in 0..<word(at + 1) where filled < entries {
                let before = filled
                guard expandSegment(&source), filled > before else { return false }
            }
            return true
        }
        var at = 0
        while at + 1 < count && filled < entries {
            let type = word(at)
            if type == 2 {
                if expandIndirectSegment(at: at) {
                    at += 4
                    continue
                }
            } else if expandSegment(&at) {
                continue
            }
            // Carrying on would put every following segment at the wrong index.
            NSLog("Palette segment type %ld cannot be expanded; %ld entries were read", type, filled)
            break
        }
        return filled
    }

    /// The numbers a palette frame's samples hold, at most one per pixel. Bits
    /// Allocated is the room of a sample, Bits Stored how much of it is the
    /// number. The rest may hold anything, an overlay for one.
    private struct PaletteIndices {
        let count: Int
        private let samples: UnsafeRawPointer
        private let areBytes: Bool
        var bytesPerIndex: Int { areBytes ? 1 : 2 }
        private let mask: Int
        private var lowestBit = 0

        /// Nil for samples that are neither bytes nor 16-bit words. `data` has
        /// to outlive the indices.
        init?(_ data: NSData, pixels: Int, bitsAllocated: Int, bitsStored: Int, highBit: Int) {
            // An attribute made without its object's pixel module says only the bits stored.
            let allocated = bitsAllocated == 0 && bitsStored > 0 && bitsStored <= 16 ? (bitsStored <= 8 ? 8 : 16) : bitsAllocated
            guard allocated == 8 || allocated == 16 else { return nil }
            let stored = bitsStored > 0 ? min(bitsStored, allocated) : allocated
            // A decoder answers bytes for up to 8 bits stored in 16, and files
            // exist that are written so: the frame then has one byte per pixel,
            // and maybe the one that makes its length even.
            let isPacked = stored <= 8 && data.length < pixels * 2 && (pixels...pixels + 1).contains(data.length)
            samples = data.bytes
            areBytes = allocated == 8 || isPacked
            count = min(pixels, areBytes ? data.length : data.length / 2)
            mask = (1 << stored) - 1
            // High Bit places older samples higher in their word. Files that
            // say so of samples that begin at bit 0 use no bit above them.
            if highBit >= stored, highBit < (areBytes ? 8 : 16), (0..<count).contains(where: { sample($0) > mask }) {
                lowestBit = highBit + 1 - stored
            }
        }

        /// The pixels arrive in host order, like every other image here.
        private func sample(_ index: Int) -> Int {
            areBytes ? Int(samples.load(fromByteOffset: index, as: UInt8.self))
                : Int(samples.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self))
        }

        subscript(index: Int) -> Int { (sample(index) >> lowestBit) & mask }
    }

    /// A palette colour frame as RGB, through its three lookup tables, 8- or
    /// 16-bit, plain or segmented. Nil when the tables or the indices cannot
    /// be read: a frame without a picture is named, a black one is not.
    @objc(convertPaletteToRGB:)
    public func convertPaletteToRGB(_ data: NSData) -> NSData? {
        var shortIndices: ShortIndices?
        return convertPaletteToRGB(data, shortIndices: &shortIndices)
    }

    /// `shortIndices` is left as it is by a frame with an index for every pixel.
    func convertPaletteToRGB(_ data: NSData, shortIndices: inout ShortIndices?) -> NSData? {
        do {
            return try paletteToRGB(data, shortIndices: &shortIndices)
        } catch let exception as PaletteException {
            NSLog("Exception converting Palette to RGB: %@", exception.name)
        } catch {
            NSLog("Exception converting Palette to RGB: %@", "\(error)")
        }
        return nil
    }

    private func paletteToRGB(_ data: NSData, shortIndices: inout ShortIndices?) throws -> NSData? {
        let object = dcmObject
        let height = Int(rows), width = Int(columns)
        // A missing Photometric Interpretation reads as a palette, as it did.
        let photometric = object?.attributeValue(withName: "PhotometricInterpretation") as? String
        guard photometric?.contains("PALETTE") ?? true else { return nil }

        var clutRed = [UInt8](repeating: 0, count: 65536)
        var clutGreen = [UInt8](repeating: 0, count: 65536)
        var clutBlue = [UInt8](repeating: 0, count: 65536)
        var counts = [0, 0, 0]
        var firsts = [0, 0, 0]
        var depths = [0, 0, 0]
        for (colour, name) in ["Red", "Green", "Blue"].enumerated() {
            let descriptor = object?.attributeArray(withName: "\(name)PaletteColorLookupTableDescriptor")
            // The descriptor has 16 bits for the number of entries, and says 65536 as 0.
            let entries = Int(UInt16(truncatingIfNeeded: try Self.intValue(try Self.element(descriptor, 0))))
            counts[colour] = entries > 0 ? entries : 65536
            firsts[colour] = Int(try Self.intValue(try Self.element(descriptor, 1)))
            depths[colour] = Int(UInt16(truncatingIfNeeded: try Self.intValue(try Self.element(descriptor, 2))))
        }
        for (colour, name) in ["R", "G", "B"].enumerated() where counts[colour] > 256 {
            NSLog("%@-Palette > 256", name)
        }

        var found = false, found16 = false
        var shortTables: [[UInt16]] = []
        let segmentedRed = object?.attributeValue(withName: "SegmentedRedPaletteColorLookupTableData")
        if segmentedRed != nil {
            // Segmented: 16 bits.
            if depths == [16, 16, 16] {
                // A 16-bit pixel can be 65535, which is one past the end of 65535
                // entries, and a segmented table fills only as far as its segments
                // go: the rest is zero.
                var red = [UInt16](repeating: 0, count: 65536)
                var green = red, blue = red
                let filled = Self.expandSegmentedPalette(try Self.dataValue(segmentedRed), into: &red)
                _ = Self.expandSegmentedPalette(
                    try Self.dataValue(object?.attributeValue(withName: "SegmentedGreenPaletteColorLookupTableData")),
                    into: &green)
                _ = Self.expandSegmentedPalette(
                    try Self.dataValue(object?.attributeValue(withName: "SegmentedBluePaletteColorLookupTableData")),
                    into: &blue)
                shortTables = [red, green, blue]
                found16 = filled > 0
            } else if depths == [8, 8, 8] {
                NSLog("Segmented palettes for 8 bits ??")
            } else {
                NSLog("Dont know this kind of DICOM CLUT...")
            }
        } else if depths == [16, 16, 16] || depths == [8, 8, 8] {
            // Three tables, read the same way. An entry is narrowed to 8 bits by
            // what the tables contain, not by the descriptor: a nuclear medicine
            // palette that stores 0-255 in 16-bit words is common.
            var raw = [[UInt16]](repeating: [], count: 3)
            var largest: UInt16 = 0
            for (colour, name) in ["Red", "Green", "Blue"].enumerated() {
                guard let table = object?.attribute(withName: "\(name)PaletteColorLookupTableData") else { continue }
                if table.valueMultiplicity > 1 {
                    // Some objects arrive parsed into numbers rather than bytes.
                    let values = table.values ?? NSMutableArray()
                    let wanted = min(counts[colour], values.count)
                    for index in 0..<wanted {
                        raw[colour].append(UInt16(truncatingIfNeeded: try Self.intValue(values.object(at: index))))
                    }
                } else {
                    guard let bytes = try Self.dataValue(table.value()) else { continue }
                    if depths[colour] == 16 {
                        let available = bytes.length / 2
                        let wanted = min(counts[colour], available)
                        for index in 0..<wanted {
                            raw[colour].append(UInt16(littleEndian: bytes.bytes.loadUnaligned(fromByteOffset: index * 2,
                                                                                              as: UInt16.self)))
                        }
                    } else {
                        let available = bytes.length
                        let wanted = min(counts[colour], available)
                        let entries = bytes.bytes.assumingMemoryBound(to: UInt8.self)
                        for index in 0..<wanted {
                            raw[colour].append(UInt16(entries[index]))
                        }
                    }
                }
                largest = max(largest, raw[colour].max() ?? 0)
            }
            let eightBitValues = largest <= 255
            for colour in 0..<3 {
                for (index, value) in raw[colour].enumerated() {
                    let narrowed = eightBitValues ? UInt8(truncatingIfNeeded: value) : UInt8(value >> 8)
                    switch colour {
                    case 0: clutRed[index] = narrowed
                    case 1: clutGreen[index] = narrowed
                    default: clutBlue[index] = narrowed
                    }
                }
                if !raw[colour].isEmpty {
                    counts[colour] = raw[colour].count
                    found = true
                }
            }
        } else {
            NSLog("Palette color lookup tables of %d/%d/%d bits are not read", depths[0], depths[1], depths[2])
        }

        guard found || found16 else { return nil }
        let pixels = max(height * width, 0)
        guard let indices = PaletteIndices(data, pixels: pixels, bitsAllocated: Int(bitsAllocated), bitsStored: Int(pixelDepth),
                                           highBit: Int(Self.int(object?.attributeValue(withName: "HighBit")))) else {
            NSLog("Palette indices of %d bits stored in %d are not read", pixelDepth, bitsAllocated)
            return nil
        }
        // An object can declare a picture larger than the pixels it carries.
        if indices.count < pixels {
            NSLog("Palette pixel data holds %ld of the %ld pixels the object declares", indices.count, pixels)
            shortIndices = (data.length, pixels * indices.bytesPerIndex)
        }
        // Three bytes per pixel, whatever the tables: the display path reads
        // eight bits per sample.
        guard let output = NSMutableData(length: pixels * 3) else { return nil }
        let image = output.mutableBytes.assumingMemoryBound(to: UInt8.self)
        if found {
            for index in 0..<indices.count {
                let value = indices[index]
                image[index * 3] = clutRed[Self.paletteEntry(for: value, first: firsts[0], entries: counts[0])]
                image[index * 3 + 1] = clutGreen[Self.paletteEntry(for: value, first: firsts[1], entries: counts[1])]
                image[index * 3 + 2] = clutBlue[Self.paletteEntry(for: value, first: firsts[2], entries: counts[2])]
            }
        } else {
            let largest = shortTables.map { $0.max() ?? 0 }.max() ?? 0
            let eightBitValues = largest <= 255
            for index in 0..<indices.count {
                let value = indices[index]
                for colour in 0..<3 {
                    let entry = shortTables[colour][Self.paletteEntry(for: value, first: firsts[colour], entries: counts[colour])]
                    image[index * 3 + colour] = eightBitValues ? UInt8(truncatingIfNeeded: entry) : UInt8(entry >> 8)
                }
            }
        }
        return output
    }
}
