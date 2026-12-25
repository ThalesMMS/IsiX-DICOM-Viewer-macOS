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

/// One frame's loading, for the Objective-C image object that keeps its
/// pixels and attributes in instance variables.
///
/// The object hands over what it declares and the frame its decoder produced,
/// and takes back the buffer and the attributes the frame decided, in flat
/// properties Objective-C can reach. The work is `FramePhotometry` and
/// `FrameLoader`, on value types. The decoders, the VOI LUT and the sentences
/// that explain missing pixels stay with the object, which owns them.
@objc(IsiXFrameLoad)
public final class FrameLoad: NSObject {
    private var layout = FrameLayout(width: 0, height: 0, bitsAllocated: 16, bitsStored: 16, isSigned: false, slope: 1, offset: 0)
    private var photometry = FramePhotometry(bitsAllocated: 16, planarConfiguration: 0)
    private var raised: AttributeReadException?

    // MARK: - what the image declares

    @objc(setWidth:height:bitsAllocated:bitsStored:signed:)
    public func setSamples(width: Int, height: Int, bitsAllocated: Int16, bitsStored: Int16, signed: Bool) {
        layout.width = width
        layout.height = height
        layout.bitsAllocated = bitsAllocated
        layout.bitsStored = bitsStored
        layout.isSigned = signed
        photometry.bitsAllocated = bitsAllocated
    }

    @objc(setSlope:offset:)
    public func setModalityLUT(slope: Float, offset: Float) {
        layout.slope = slope
        layout.offset = offset
    }

    /// Reads High Bit (0028,0102), which places the samples in the words of
    /// frames that keep them: native ones, and RLE, which packs the words as
    /// they are. The other codecs give samples that begin at bit 0, whatever
    /// the object still says.
    public func readHighBit(from dataset: DICOMAttributeSource, transferSyntax: String?, isEncapsulated: Bool) {
        layout.highBit = nil
        guard !isEncapsulated || transferSyntax == "1.2.840.10008.1.2.5",
              let highBit = AttributeValueCoercion.numberValue(dataset, "HighBit", file: file) else { return }
        layout.highBit = Int16(truncatingIfNeeded: AttributeValueCoercion.int(highBit))
    }

    @objc public var planarConfiguration: Int {
        get { photometry.planarConfiguration }
        set { photometry.planarConfiguration = newValue }
    }
    @objc public var file: String?
    /// The series' volume, when the image's pixels live in it.
    @objc public var externalImage: UnsafeMutablePointer<Float>?
    /// The NM opacity table is in use: a MONOCHROME1 NM image keeps its polarity.
    @objc public var keepsNuclearMedicinePolarity = false
    /// The preference that 32-bit Pixel Data always holds integers.
    @objc public var thirtyTwoBitPixelsAreIntegers = false

    /// The step of a modality LUT that is a table, which the image applies to
    /// the samples of a whole grey frame before its VOI LUT (`FrameLoader`).
    public var modalityLUT: ((UnsafeMutablePointer<UInt16>) -> Bool)?

    // MARK: - loading

    public func measurements(of bytes: NSData?, dataset: DICOMAttributeSource, frame: Int) -> QuantitativeFrame? {
        QuantitativeFrame.integer(bytes, layout: layout, dataset: dataset, frame: frame)
    }

    /// The frame's position along the normal: an RT Dose object's frames are
    /// planes of one grid, each placed by its Grid Frame Offset Vector value
    /// (PS 3.3 C.8.8.3.2). Returns NO when the reading raised.
    @objc(readFrameOffset:from:)
    public func readFrameOffset(_ frame: Int, from dataset: DICOMAttributeSource) -> Bool {
        attempt {
            frameOffset = try FramePosition.gridFrameOffset(of: frame, in: dataset)
            frameStep = try FramePosition.gridFrameStep(of: frame, in: dataset)
        }
    }

    /// Whether the frame is a plane of a grid, and its value in the vector as
    /// written: a distance from the first plane, or a z coordinate.
    @objc public var hasFrameOffset: Bool { frameOffset != nil }
    @objc public var frameOffsetValue: Double { frameOffset ?? 0 }
    private var frameOffset: Double?
    private var frameStep: Double?

    /// Where the frame's plane is, in an object whose first plane is at
    /// `origin` (Image Position (Patient)) with the row and column cosines
    /// that `orientation` starts with: `origin` itself for a frame that is
    /// not a plane of a grid.
    public func frameOrigin(from origin: [Double], orientation: [Double]) -> [Double] {
        guard let frameStep else { return origin }
        return FramePosition.origin(ofPlaneAt: frameStep, from: origin, normal: FramePosition.normal(ofOrientation: orientation))
    }

    /// Loads a decoded frame - nil or empty when the frame carried nothing -
    /// into `image`, reading its bytes where they are. Returns NO when
    /// reading the attributes raised; the photometry then holds what was
    /// decided up to there.
    @objc(loadFrame:of:applyingVOILUT:)
    public func load(_ frame: NSData?, of dataset: DICOMAttributeSource,
                     applyingVOILUT voiLUT: ((UnsafeMutablePointer<UInt16>) -> Bool)?) -> Bool {
        let length = frame?.length ?? 0
        return attempt {
            try photometry.read(from: dataset, frameLength: length, width: layout.width, height: layout.height,
                                keepsNuclearMedicinePolarity: keepsNuclearMedicinePolarity, file: file)
            var loader = FrameLoader(layout: layout, photometry: photometry, externalImage: externalImage)
            loader.modalityLUT = modalityLUT
            loader.voiLUT = voiLUT
            if photometry.bitsAllocated == 32 && !photometry.isRGB {
                loader.thirtyTwoBitWordsAreIntegers = dataset.attributeValue(withName: "PixelRepresentation") != nil
                    || thirtyTwoBitPixelsAreIntegers
            }
            image = loader.load(UnsafeRawBufferPointer(start: length > 0 ? frame?.bytes : nil, count: length))
            shortFrame = loader.shortFrame
            ranOutOfMemory = loader.ranOutOfMemory
            withExtendedLifetime(frame) {}
        }
    }

    // MARK: - what the frame decided

    /// The image's buffer: `externalImage`, or one allocated with `malloc` that
    /// the image owns. Nil when there was no memory for it.
    @objc public private(set) var image: UnsafeMutablePointer<Float>?
    @objc public var isRGB: Bool { photometry.isRGB }
    /// MONOCHROME1, shown inverted. Set it to the image's current polarity,
    /// which a frame whose reading raises before deciding it leaves as it was.
    @objc public var inverts: Bool {
        get { photometry.inverts }
        set { photometry.inverts = newValue }
    }
    @objc public var bitsAllocated: Int16 { photometry.bitsAllocated }
    @objc public private(set) var ranOutOfMemory = false
    private var shortFrame: ShortFrame?
    /// The bytes a short frame carried and needed; both zero when it was whole.
    @objc public var shortFrameCarried: Int { shortFrame?.carried ?? 0 }
    @objc public var shortFrameNeeded: Int { shortFrame?.needed ?? 0 }
    @objc public var raisedException: NSException? { raised?.exception }

    /// The empty picture of an object without Pixel Data, of the size it
    /// declares: the series' volume cleared - it holds whatever was written
    /// into it last, which was drawn as this object's picture - or a new
    /// buffer the image owns. Nil for a size that is none, or too large to be
    /// an image.
    @objc(emptyImageWidth:height:external:)
    public static func emptyImage(width: Int, height: Int, external: UnsafeMutablePointer<Float>?) -> UnsafeMutablePointer<Float>? {
        guard width > 0 && height > 0 && width &* height < 1024 * 1024 * 64 else { return nil }
        if let external {
            memset(external, 0, width &* height &* MemoryLayout<Float>.size)
            return external
        }
        return calloc(width &* height, MemoryLayout<Float>.size)?.assumingMemoryBound(to: Float.self)
    }

    private func attempt(_ body: () throws -> Void) -> Bool {
        do {
            try body()
            raised = nil
        } catch let exception as AttributeReadException {
            raised = exception
        } catch {
            raised = AttributeReadException(name: NSExceptionName.genericException.rawValue, reason: String(describing: error))
        }
        return raised == nil
    }
}

/// Where a frame lies along the normal of its image plane.
enum FramePosition {
    /// The Grid Frame Offset Vector value of `frame`, for an RT Dose object;
    /// nil for any other. A vector without the frame's value raises, as it
    /// always did; an object without the vector offsets it by zero.
    static func gridFrameOffset(of frame: Int, in dataset: DICOMAttributeSource) throws -> Double? {
        guard try ParsedValue.isEqual(dataset.attributeValue(withName: "Modality"), toString: "RTDOSE") else { return nil }
        let offsets = dataset.attributeArray(withName: "GridFrameOffsetVector")
        return try ParsedValue.double(try ParsedValue.element(frame, of: offsets.map { $0 as NSArray }))
    }

    /// How far the plane of `frame` is from the first plane of an RT Dose
    /// object, along the normal; nil for any other object.
    ///
    /// The vector is written in one of two ways (PS 3.3 C.8.8.3.2). Its first
    /// element is zero and the others are distances from the first plane,
    /// which is where Image Position (Patient) is, positive along the cross
    /// product of the row and column directions; or its first element is the z
    /// of Image Position (Patient), the planes are transverse and the elements
    /// are their z coordinates. Either way a plane is its element less the
    /// first one away from the first plane, and so is one of a vector that
    /// begins with neither.
    static func gridFrameStep(of frame: Int, in dataset: DICOMAttributeSource) throws -> Double? {
        guard let offset = try gridFrameOffset(of: frame, in: dataset) else { return nil }
        guard frame != 0, let first = try gridFrameOffset(of: 0, in: dataset) else { return 0 }
        return offset - first
    }

    /// The unit normal of a plane whose row and column cosines `orientation`
    /// starts with: their cross product. The z axis for an object that states
    /// no orientation, whose planes were always stacked along it.
    static func normal(ofOrientation orientation: [Double]) -> [Double] {
        guard orientation.count >= 6 else { return [0, 0, 1] }
        let r = orientation, c = Array(orientation[3..<6])
        let n = [r[1] * c[2] - r[2] * c[1], r[2] * c[0] - r[0] * c[2], r[0] * c[1] - r[1] * c[0]]
        let length = (n[0] * n[0] + n[1] * n[1] + n[2] * n[2]).squareRoot()
        guard length.isFinite, length > 1e-6 else { return [0, 0, 1] }
        return n.map { $0 / length }
    }

    /// The origin of the plane `step` along `normal` from the plane at `origin`.
    static func origin(ofPlaneAt step: Double, from origin: [Double], normal: [Double]) -> [Double] {
        guard origin.count >= 3, normal.count >= 3 else { return origin }
        return [origin[0] + step * normal[0], origin[1] + step * normal[1], origin[2] + step * normal[2]]
    }
}
