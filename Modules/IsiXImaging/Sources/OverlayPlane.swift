/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, �version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. �See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. �If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: � OsiriX
 �Copyright (c) OsiriX Team
 �All rights reserved.
 �Distributed under GNU - LGPL
 �
 �See http://www.osirix-viewer.com/copyright.html for details.
 � � This software is distributed WITHOUT ANY WARRANTY; without even
 � � the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 � � PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation

/// One overlay plane of repeating group 6000-601E: a bitmap drawn over the
/// image (PS 3.3 C.9.2).
public struct OverlayPlane: Equatable, Sendable {
    /// Sixteen planes, 6000 to 601E in steps of two.
    public static let maximumCount = 16

    /// This plane applies to the current image frame.
    public var isOn = false
    public var rows: Int32 = 0
    public var columns: Int32 = 0
    /// The first character of Overlay Type: G (graphics) or R (ROI).
    public var type: Int32 = 0
    /// Overlay Origin, zero-based: column then row.
    public var origin: [Int32] = [0, 0]
    public var bitsAllocated: Int32 = 0
    public var bitPosition: Int32 = 0
    /// One byte a pixel, 0xFF where the overlay is set. Set when the plane's
    /// data was unpacked in this read; nil then means the bitmap could not be
    /// made, and the previous one is dropped all the same.
    public var unpackedReplacement: [UInt8]??

    public init() {}

    /// The tag key of an element of plane `index`, as the parsed object files
    /// it (`6002,0010`). The keys are made once: the reading asks for them on
    /// every image, and formatting them each time cost more than the reading.
    static func key(_ index: Int, _ element: String) -> String {
        keys[index][element] ?? String(format: "%4X,%@", 0x6000 + index * 2, element)
    }

    private static let keys: [[String: String]] = (0..<maximumCount).map { index in
        let group = String(format: "%4X", 0x6000 + index * 2)
        var keys: [String: String] = [:]
        for element in ["3000", "0010", "0011", "0015", "0040", "0050", "0051", "0100", "0102"] {
            keys[element] = group + "," + element
        }
        return keys
    }

    /// An overlay without either frame tag repeats on every image. Otherwise
    /// its first frame corresponds to Image Frame Origin (one-based, default 1).
    private static func frame(_ context: ImageAttributeReadingContext, count: Any?, origin: Any?) -> (index: Int, count: Int)? {
        guard count != nil || origin != nil else { return (0, 1) }
        func integer(_ value: Any?) -> Int? {
            if let number = value as? NSNumber { return Int(exactly: number) }
            if let string = value as? String { return Int(string.trimmingCharacters(in: .whitespaces)) }
            return nil
        }
        guard let count = integer(count), count > 0, count <= Int32.max,
              let first = origin == nil ? 1 : integer(origin), first > 0, first <= UInt16.max,
              context.numberOfFrames == 0 || first - 1 + count <= context.numberOfFrames,
              context.frame >= first - 1 else { return nil }
        let index = context.frame - (first - 1)
        return index < count ? (index, count) : nil
    }

    /// Frames share one continuous bit stream, lowest bit first (PS 3.3 C.9.3).
    /// Validate the whole stream before allocating a bitmap. The renderer uses
    /// signed 32-bit pixel indices, and only the last frame has trailing padding.
    fileprivate func unpack(_ data: Data, context: ImageAttributeReadingContext, count: Any?, origin: Any?) -> [UInt8]? {
        guard let frame = Self.frame(context, count: count, origin: origin),
              rows > 0, columns > 0 else { return nil }
        let size = Int(rows) * Int(columns)
        guard size <= Int32.max, (size * frame.count + 7) / 8 <= data.count else { return nil }
        let start = size * frame.index
        var pixels = [UInt8](repeating: 0, count: size)
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for pixel in pixels.indices {
                let bit = start + pixel
                if bytes[bit >> 3] & (1 << (bit & 7)) != 0 { pixels[pixel] = 0xFF }
            }
        }
        return pixels
    }
}

extension ImageAttributeReader {
    /// Group 6000: the planes the object carries. What one plane raises is
    /// recorded and that plane is left as far as it was read; the others are
    /// still read.
    public mutating func readOverlays(from dataset: DICOMAttributeSource) {
        for index in 0..<OverlayPlane.maximumCount {
            attributes.overlays[index].isOn = false
            attributes.overlays[index].unpackedReplacement = nil
        }
        for index in 0..<OverlayPlane.maximumCount {
            guard dataset.attributeArray(forKey: OverlayPlane.key(index, "3000")) != nil else { continue }
            attributes.overlays[index].isOn = true
            // Never reuse a prior frame's bitmap when this plane is skipped.
            attributes.overlays[index].unpackedReplacement = .some(nil)
            do {
                try readOverlay(index, from: dataset)
            } catch let exception as AttributeReadException {
                overlayExceptions.append(exception)
            } catch {
                overlayExceptions.append(AttributeReadException(name: NSExceptionName.genericException.rawValue,
                                                                reason: String(describing: error)))
            }
        }
    }

    private mutating func readOverlay(_ index: Int, from dataset: DICOMAttributeSource) throws {
        func value(_ element: String) -> Any? {
            dataset.attributeValue(forKey: OverlayPlane.key(index, element))
        }

        if let rows = value("0010") as? NSNumber { attributes.overlays[index].rows = rows.int32Value }
        if let columns = value("0011") as? NSNumber { attributes.overlays[index].columns = columns.int32Value }
        if let type = value("0040"), ParsedValue.object(type) is NSString {
            attributes.overlays[index].type = try ParsedValue.firstCharacter(type)
        }
        // Overlay Origin: row then column, one-based (PS 3.3 C.9.2.1). Its key
        // was once written without the comma, so it was never found and every
        // overlay was drawn from the image's corner.
        if let values = dataset.attributeArray(forKey: OverlayPlane.key(index, "0050")), values.count >= 2 {
            attributes.overlays[index].origin[0] = try ParsedValue.int(values[1]) - 1
            attributes.overlays[index].origin[1] = try ParsedValue.int(values[0]) - 1
        }
        if let bits = value("0100") as? NSNumber { attributes.overlays[index].bitsAllocated = bits.int32Value }
        if let position = value("0102") as? NSNumber { attributes.overlays[index].bitPosition = position.int32Value }

        let plane = attributes.overlays[index]
        if plane.bitsAllocated == 1 && plane.bitPosition == 0 {
            attributes.overlays[index].isOn = false
            guard let data = value("3000") else { return }
            guard let bytes = ParsedValue.object(data) as? NSData else {
                throw AttributeReadException.unrecognizedSelector("bytes", sentTo: data as AnyObject)
            }
            guard let bitmap = plane.unpack(bytes as Data, context: context, count: value("0015"), origin: value("0051")) else { return }
            attributes.overlays[index].unpackedReplacement = .some(bitmap)
            attributes.overlays[index].isOn = true
        }
    }
}
