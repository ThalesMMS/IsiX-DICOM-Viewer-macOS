/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation
import IsiXImaging

/// The rules of the DICOM export of an image (DICOMExport): which pixels it
/// accepts, how it squares and turns them, and what it writes over the
/// source's attributes. The pixels are the caller's; the dataset is DCMTK's,
/// in the app's adapter, which applies the edits these rules list.
///
/// The arithmetic is single precision, as the Objective-C++ it comes from was
/// compiled: a product added to or taken from a sum was one fused operation
/// there (the compiler contracts them), and is written so here.
public enum SecondaryCaptureExport {

    // MARK: - Pixel formats

    /// Why pixels of `samplesPerPixel` and `bitsPerSample` cannot be written,
    /// as the export logs it; nil when they can.
    public static func refusal(samplesPerPixel: Int, bitsPerSample: Int) -> String? {
        if samplesPerPixel != 1 && samplesPerPixel != 3 {
            return "**** DICOM Export: sample per pixel not supported: \(samplesPerPixel)"
        }
        if samplesPerPixel == 3 && bitsPerSample != 8 {
            return "**** DICOM Export: for RGB images, only 8 bits per sample is supported: \(bitsPerSample)"
        }
        if bitsPerSample != 8 && bitsPerSample != 16 && bitsPerSample != 32 {
            return "**** DICOM Export: unknown bits per sample: \(bitsPerSample)"
        }
        return nil
    }

    /// High Bit and Bits Allocated (and Stored) for `bitsPerSample`.
    public static func bitLayout(bitsPerSample: Int) -> (highBit: Int, bitsAllocated: Int)? {
        switch bitsPerSample {
        case 8: return (7, 8)
        case 16: return (15, 16)
        case 32: return (31, 32)
        default: return nil
        }
    }

    /// RGBA pixels made RGB, each colour multiplied by its alpha.
    public static func premultipliedRGB(rgba: UnsafePointer<UInt8>, rgb: UnsafeMutablePointer<UInt8>,
                                        width: Int, height: Int) {
        for y in 0..<height {
            for x in 0..<width {
                let source = x * 4 + y * width * 4, target = x * 3 + y * width * 3
                // (float)alpha / 255. divides in double, and is stored as a float.
                let alpha = Float(Double(Float(rgba[3 + source])) / 255.0)
                rgb[target] = UInt8(Float(rgba[source]) * alpha)
                rgb[target + 1] = UInt8(Float(rgba[source + 1]) * alpha)
                rgb[target + 2] = UInt8(Float(rgba[source + 2]) * alpha)
            }
        }
    }

    // MARK: - Square pixels

    /// The height of 16-bit pixels resampled to square pixels: the height in
    /// the X spacing, made even.
    public static func squarePixelHeight(height: Int, spacingX: Float, spacingY: Float) -> Int {
        let scaled = Int((Float(height) * spacingY) / spacingX)
        return (scaled / 2) * 2
    }

    // MARK: - A quarter turn

    /// The plane of an image turned a quarter turn, given with its spacing
    /// and size already exchanged: the new origin and orientation.
    public struct Plane: Equatable, Sendable {
        public var orientation: [Float]
        public var position: [Float]

        public init(orientation: [Float], position: [Float]) {
            self.orientation = orientation
            self.position = position
        }
    }

    /// -90 degrees, as the export computed it: the float constant
    /// M_PI / 180.0f times -90 in single precision.
    static let quarterTurn = Double(Float(-90) * Float(Double.pi / 180.0))

    /// The plane turned for an image now `width` wide with `spacingX` and
    /// `spacingY`; unchanged when it has no orientation.
    public static func turnedPlane(_ plane: Plane, width: Int, spacingX: Float, spacingY: Float) -> Plane {
        let o = plane.orientation, p = plane.position
        guard o[0] != 0 || o[1] != 0 || o[2] != 0 else { return plane }
        let x: Float = 0, y = Float(width)
        var origin = [Float](repeating: 0, count: 3)
        for i in 0..<3 {
            if spacingX != 0 && spacingY != 0 {
                origin[i] = p[i].addingProduct(y * o[3 + i], spacingY).addingProduct(x * o[i], spacingX)
            } else {
                origin[i] = p[i].addingProduct(y, o[3 + i]).addingProduct(x, o[i])
            }
        }
        let normal = SIMD3<Double>(Double((-(o[2] * o[4])).addingProduct(o[1], o[5])),
                                   Double((-(o[0] * o[5])).addingProduct(o[2], o[3])),
                                   Double((-(o[1] * o[3])).addingProduct(o[0], o[4])))
        let row = PlaneGeometry.arbitraryRotate(SIMD3(Double(o[0]), Double(o[1]), Double(o[2])),
                                                theta: quarterTurn, axis: normal)
        let column = PlaneGeometry.arbitraryRotate(SIMD3(Double(o[3]), Double(o[4]), Double(o[5])),
                                                   theta: quarterTurn, axis: normal)
        return Plane(orientation: [Float(row.x), Float(row.y), Float(row.z),
                                   Float(column.x), Float(column.y), Float(column.z)],
                     position: origin)
    }

    /// The pixels turned a quarter turn in place, for an image now `width`
    /// wide and `height` high. The three-sample loop is the one the export
    /// always had: it steps the column by one byte, not one pixel, and
    /// copies back the whole scratch buffer, written or not.
    public static func turnPixels(_ data: UnsafeMutableRawPointer, width: Int, height: Int,
                                  bitsPerSample: Int, samplesPerPixel: Int) -> Bool {
        switch bitsPerSample {
        case 8:
            let old = data.assumingMemoryBound(to: UInt8.self)
            if samplesPerPixel == 3 {
                let count = height * width * bitsPerSample * samplesPerPixel / 8
                guard let new = malloc(count)?.assumingMemoryBound(to: UInt8.self) else { return true }
                for x in 0..<width {
                    for y in 0..<height {
                        new[y * width * 3 + x] = old[(width - x - 1) * height * 3 + y]
                        new[y * width * 3 + x + 1] = old[(width - x - 1) * height * 3 + y + 1]
                        new[y * width * 3 + x + 2] = old[(width - x - 1) * height * 3 + y + 2]
                    }
                }
                memcpy(old, new, count)
                free(new)
            } else {
                turn(old, width: width, height: height)
            }
        case 16:
            turn(data.assumingMemoryBound(to: UInt16.self), width: width, height: height)
        case 32:
            turn(data.assumingMemoryBound(to: Float.self), width: width, height: height)
        default:
            return false
        }
        return true
    }

    private static func turn<T>(_ old: UnsafeMutablePointer<T>, width: Int, height: Int) {
        let count = height * width
        guard let new = malloc(count * MemoryLayout<T>.stride)?.assumingMemoryBound(to: T.self) else { return }
        for x in 0..<width {
            for y in 0..<height {
                new[y * width + x] = old[(width - x - 1) * height + y]
            }
        }
        memcpy(old, new, count * MemoryLayout<T>.stride)
        free(new)
    }

    // MARK: - The attributes

    /// One change to the dataset or to the file meta.
    public enum Edit: Equatable, Sendable {
        case put(UInt32, String)
        case putMeta(UInt32, String)
        case remove(UInt32)
    }

    public static let secondaryCaptureStorage = "1.2.840.10008.5.1.4.1.1.7"

    /// What an image is written with.
    public struct Image: Sendable {
        public var width: Int
        public var height: Int
        public var samplesPerPixel: Int
        public var bitsPerSample: Int
        public var isSigned: Bool
        public var offset: Int32
        public var slope: Float
        /// The window, -1 wide for none.
        public var windowWidth: Float
        public var windowLevel: Float
        public var spacingX: Float
        public var spacingY: Float
        public var sliceThickness: Float
        public var orientation: [Float]
        public var position: [Float]?
        public var slicePosition: Float?
        /// How the pixels were moved from the source's.
        public var transform: PixelTransform
        /// The values are standardized uptake values by body weight, computed
        /// from those of the source.
        public var valuesAreSUV: Bool
        /// The unit of the values, as the image shown has it (its rescale
        /// type), empty when they have none; nil when the caller does not say.
        public var valueUnit: String?
        /// The values are computed from those of the source and are not in its
        /// unit: a ratio, a normalized series, a map of a plugin.
        public var valuesAreCalculated: Bool
        /// The ultrasound image these pixels are a picture of, when the
        /// caller knows it and gives their position, orientation and spacing.
        public var shownUltrasound: UltrasoundPlane?
        /// The place in the patient is the caller's own, and no value the
        /// viewer gives an image whose file has none (`placed(_:by:)`).
        public var isPlaceGiven: Bool
        /// The source gives the patient and the study alone: the pixels are
        /// not made from its own, and its polarity is not theirs.
        public var isUnrelatedToSource: Bool

        public init(width: Int, height: Int, samplesPerPixel: Int, bitsPerSample: Int, isSigned: Bool, offset: Int32,
                    slope: Float, windowWidth: Float, windowLevel: Float, spacingX: Float, spacingY: Float,
                    sliceThickness: Float, orientation: [Float], position: [Float]?, slicePosition: Float?,
                    transform: PixelTransform = .identity, valuesAreSUV: Bool = false, valueUnit: String? = nil,
                    valuesAreCalculated: Bool = false, shownUltrasound: UltrasoundPlane? = nil, isPlaceGiven: Bool = false,
                    isUnrelatedToSource: Bool = false) {
            self.width = width
            self.height = height
            self.samplesPerPixel = samplesPerPixel
            self.bitsPerSample = bitsPerSample
            self.isSigned = isSigned
            self.offset = offset
            self.slope = slope
            self.windowWidth = windowWidth
            self.windowLevel = windowLevel
            self.spacingX = spacingX
            self.spacingY = spacingY
            self.sliceThickness = sliceThickness
            self.orientation = orientation
            self.position = position
            self.slicePosition = slicePosition
            self.transform = transform
            self.valuesAreSUV = valuesAreSUV
            self.valueUnit = valueUnit
            self.valuesAreCalculated = valuesAreCalculated
            self.shownUltrasound = shownUltrasound
            self.isPlaceGiven = isPlaceGiven
            self.isUnrelatedToSource = isUnrelatedToSource
        }
    }

    /// What the export reads of the source it writes over, before the group
    /// of its image pixel module goes.
    public struct Source: Equatable, Sendable {
        public var modality: String?
        public var photometricInterpretation: String?
        public var rows: Int?
        public var columns: Int?
        /// Patient Orientation (0020,0020), and the Anatomical Orientation
        /// Type (0010,2210) its letters are of.
        public var patientOrientation: String?
        public var anatomicalOrientationType: String?
        public var anatomicalOrientation: AnatomicalOrientation?
        /// Whether the source places its image in the patient by a position,
        /// and by an orientation (`placement(has:)`); nil when there is no
        /// DICOM source, whose header the export writes itself.
        public var hasImagePosition: Bool?
        public var hasImageOrientation: Bool?
        /// The Image Orientation (Patient) (0020,0037) of the source's own
        /// frame, its six cosines, when its dataset has one; a multiframe
        /// image places its frames in its functional groups instead.
        public var imageOrientation: [Float]?
        /// The values the source has of `keptAttributes`, by tag.
        public var keptValues: [UInt32: String]
        /// Image Type (0008,0008), every value.
        public var imageType: String?
        /// SOP Class UID (0008,0016).
        public var sopClassUID: String?
        /// The values the source has of `frameAttributes(of:)` in the
        /// functional groups of the frame, by the tag they are written with.
        public var frameValues: [UInt32: String]
        /// Whether the source has a Dose Grid Scaling (3004,000E): its values
        /// are a dose.
        public var isDoseGrid: Bool
        /// The scale of each of its ultrasound regions (`ultrasoundScale(_:)`).
        public var ultrasoundRegions: [UltrasoundRegion] = []
        /// The unit of its values once rescaled (`PixelValueUnit.settled`),
        /// empty when they have none; nil when nothing was read.
        public var valueUnit: String?

        public init(modality: String? = nil, photometricInterpretation: String? = nil, rows: Int? = nil, columns: Int? = nil,
                    patientOrientation: String? = nil, anatomicalOrientationType: String? = nil,
                    hasImagePosition: Bool? = nil, hasImageOrientation: Bool? = nil, imageOrientation: [Float]? = nil,
                    keptValues: [UInt32: String] = [:], imageType: String? = nil, sopClassUID: String? = nil,
                    frameValues: [UInt32: String] = [:], isDoseGrid: Bool = false) {
            self.modality = modality
            self.photometricInterpretation = photometricInterpretation
            self.rows = rows
            self.columns = columns
            self.patientOrientation = patientOrientation
            self.anatomicalOrientationType = anatomicalOrientationType
            self.hasImagePosition = hasImagePosition
            self.hasImageOrientation = hasImageOrientation
            self.imageOrientation = imageOrientation
            self.keptValues = keptValues
            self.imageType = imageType
            self.sopClassUID = sopClassUID
            self.frameValues = frameValues
            self.isDoseGrid = isDoseGrid
        }
    }

    /// The attributes that may place the frames of a source in the patient
    /// besides an Image Position and an Image Orientation (Patient) of its
    /// own: the shared and per-frame functional groups of a multiframe image,
    /// and the detector information of nuclear medicine.
    public static let framePlacements: [UInt32] = [0x5200_9229, 0x5200_9230, 0x0054_0022]

    /// Whether a source places its image in the patient by a position and by
    /// an orientation; `has` says whether the source has an attribute.
    public static func placement(has: (UInt32) -> Bool) -> (position: Bool, orientation: Bool) {
        let frames = framePlacements.contains(where: has)
        return (frames || has(0x0020_0032), frames || has(0x0020_0037))
    }

    /// The image without the plane its source does not give. The viewer
    /// gives every image an origin, a slice location, and an axial
    /// orientation when its file has none, and a radiograph has none:
    /// written over it, they placed in the patient an image that nothing
    /// placed (a Slice Location of 0 included), and gave a reader an axial
    /// orientation that disagrees with the letters of Patient Orientation.
    /// An image whose place its caller gave keeps it (`givesPlace`).
    static func placed(_ image: Image, by source: Source) -> Image {
        guard !image.isPlaceGiven else { return image }
        var placed = image
        if source.hasImagePosition == false {
            placed.position = nil
            placed.slicePosition = nil
        }
        if source.hasImageOrientation == false { placed.orientation = [0, 0, 0, 0, 0, 0] }
        return placed
    }

    /// Whether a position and an orientation say where an image lies, and are
    /// not those the viewer gives an image whose file has none: axial, at the
    /// patient's origin in its rows and columns, at a height counted by slice.
    public static func givesPlace(position: [Float], orientation: [Float]) -> Bool {
        orientation != [1, 0, 0, 0, 1, 0] || position.prefix(2).contains { $0 != 0 }
    }

    /// How far apart two direction cosines may be and still be the same
    /// direction: written as text and read back in single precision, a
    /// cosine moves by far less; a plane turned by more than a tenth of a
    /// degree moves one by more.
    static let orientationTolerance: Float = 0.001

    /// The image as it stands to its source: `reformatted` when its rows and
    /// columns, unmoved by its transform, are not shown to be the source
    /// slice's. A plane reformatted from the volume (a reslice, an MPR, a
    /// CPR) is written over the file of one of the slices it was made from,
    /// with the orientation of its own plane, or with none, as a rendering of
    /// the volume, a curved plane or a pasted picture is; the caller that
    /// does not say what its pixels are says it so. Over a source slice that
    /// the patient places, an image that gives no plane, or another plane,
    /// is not that slice, even of its matrix: the slice's shutter, overlay
    /// planes and letters do not hold on it, however the export turned it
    /// (a curved reformation is turned a quarter turn). A view that mirrors
    /// or turns the slice changes the orientation too, and says so by its
    /// transform already. A source without an orientation (a radiograph)
    /// tells nothing, but of an image whose caller gave its place, or that is
    /// not made from it: the letters of the source name the sides of its own
    /// projection, and stood beside another orientation.
    static func related(_ image: Image, to source: Source) -> Image {
        if (image.isPlaceGiven || image.isUnrelatedToSource) && source.hasImageOrientation == false {
            var other = image
            other.transform = .reformatted
            return other
        }
        let ours = image.orientation, theirs = source.imageOrientation ?? []
        guard theirs.count >= 6, theirs[0..<6].contains(where: { $0 != 0 }) else { return image }
        let givesNoPlane = ours.count < 6 || !ours[0..<6].contains(where: { $0 != 0 })
        let anotherPlane = !givesNoPlane && image.transform.isUnmoved
            && (0..<6).contains(where: { abs(ours[$0] - theirs[$0]) > orientationTolerance })
        guard givesNoPlane || anotherPlane else { return image }
        var other = image
        other.transform = .reformatted
        return other
    }

    /// The image as the rules write it over `source`: without the plane the
    /// source does not give, and reformatted when it lies in another plane.
    public static func written(_ image: Image, over source: Source) -> Image {
        related(placed(image, by: source), to: source)
    }

    /// What the source says of its stored values in the group of the image
    /// pixel module, which goes with every export. Wider grey pixels are the
    /// source's values, and all of it stays true of them; a digital
    /// radiograph requires them. A picture of the screen is not those values.
    public static let storedValueAttributes: [UInt32] = [
        0x0028_0301, // Burned In Annotation
        0x0028_1040, // Pixel Intensity Relationship
        0x0028_1041, // Pixel Intensity Relationship Sign
    ]

    /// Whether, how and how much the source's pixels were ever compressed
    /// with loss, in the same group. An image made from pixels that lost
    /// information keeps saying so, whatever it is (its values, a picture of
    /// the screen, in grey or in colour): every export keeps them. A lossy
    /// compression of the export itself later (a JPEG or JPEG 2000 transfer
    /// syntax) sets 01 and adds its own ratio and method after these, as the
    /// codecs add theirs to the values they find.
    public static let lossyCompressionAttributes: [UInt32] = [
        0x0028_2110, // Lossy Image Compression
        0x0028_2112, // Lossy Image Compression Ratio
        0x0028_2114, // Lossy Image Compression Method
    ]

    /// Both, read of the source before its group goes.
    public static let keptAttributes = storedValueAttributes + lossyCompressionAttributes

    /// Those written back over an export of `image`.
    public static func keptAttributes(of image: Image) -> [UInt32] {
        image.samplesPerPixel == 1 && image.bitsPerSample != 8 ? keptAttributes : lossyCompressionAttributes
    }

    /// The Photometric Interpretation of the pixels written. 8-bit grey is a
    /// picture of the screen, MONOCHROME2. Wider grey pixels are the source's
    /// values, which the viewer keeps as they are stored and inverts only to
    /// show: over a MONOCHROME1 source they are MONOCHROME1 still. Written as
    /// MONOCHROME2 they came back in reverse, here and in every reader that
    /// does not look for a Presentation LUT Shape of INVERSE beside them.
    public static func photometricInterpretation(_ image: Image, source: Source) -> String {
        if image.samplesPerPixel == 3 { return "RGB" }
        let inverted = !image.isUnrelatedToSource && source.photometricInterpretation?.trimmingCharacters(in: .whitespaces) == "MONOCHROME1"
        return image.bitsPerSample != 8 && inverted ? "MONOCHROME1" : "MONOCHROME2"
    }

    /// Whether the image has the rows and columns of its source. The display
    /// shutter and the overlay planes of the source are placed in those: over
    /// another matrix (a picture of the screen, a cropped or resampled image)
    /// a reader cuts the image where the shutter was and draws the overlays,
    /// which the picture already shows, a second time somewhere else.
    public static func hasMatrix(of source: Source, _ image: Image) -> Bool {
        source.rows == image.height && source.columns == image.width
    }

    /// Whether the image's pixels stand where the source's did: its matrix,
    /// neither mirrored nor turned, holding the source image's own values. A
    /// mirrored image, or one turned half a turn (or a quarter, when square),
    /// has the source's matrix, and the source's shutter, collimator edges and
    /// overlays fall on the other side of it; a thick slab or a fusion is not
    /// the slice they were drawn for.
    public static func isInPlace(of source: Source, _ image: Image) -> Bool {
        hasMatrix(of: source, image) && image.transform.isIdentity
    }

    /// The pixels of the source, which are another image's than the ones
    /// written, or a whole volume's: a reader finds a map of floating point
    /// values first, and it contradicts the image pixel module of an export.
    public static let sourcePixelData: [UInt32] = [
        0x7fe0_0001, 0x7fe0_0002, 0x7fe0_0003, // Extended Offset Table, its lengths, and the length of the pixels encapsulated
        0x7fe0_0008, 0x7fe0_0009, // Float and Double Float Pixel Data
        0x7fe0_0010, // Pixel Data
        0x0009_1110, // GEIIS: a private, always JPEG, pixel data
    ]

    /// Real World Value Mapping Sequence, of the dataset: what the samples of
    /// the source measure, before any rescale. An export has samples of its own,
    /// which are the measures already: a reader prefers the mapping to the
    /// rescale, and applied the factor of the source a second time.
    public static let realWorldValueMapping: UInt32 = 0x0040_9096

    /// The Display Shutter module.
    public static let displayShutter: [UInt32] = [
        0x0018_1600, // Shutter Shape
        0x0018_1602, 0x0018_1604, 0x0018_1606, 0x0018_1608, // the edges of a rectangular one
        0x0018_1610, 0x0018_1612, // the centre and the radius of a circular one
        0x0018_1620, // Vertices of the Polygonal Shutter
        0x0018_1622, 0x0018_1623, 0x0018_1624, // its presentation value, overlay group and colour
    ]

    /// The X-Ray Collimator module: the edges of the collimator, given in the
    /// rows and columns of the source as those of the display shutter are.
    public static let collimator: [UInt32] = [
        0x0018_1700, // Collimator Shape
        0x0018_1702, 0x0018_1704, 0x0018_1706, 0x0018_1708, // the edges of a rectangular one
        0x0018_1710, 0x0018_1712, // the centre and the radius of a circular one
        0x0018_1720, // Vertices of the Polygonal Collimator
    ]

    /// How the rows and columns of a radiograph stand to its detector: where
    /// the field of view begins on it, and how the image was turned and
    /// flipped from it. The three go together (each is required when another
    /// is present). The shape and the dimensions of the field of view, in
    /// millimetres on the detector, are not among them.
    public static let fieldOfViewPlacement: [UInt32] = [
        0x0018_7030, // Field of View Origin
        0x0018_7032, // Field of View Rotation
        0x0018_7034, // Field of View Horizontal Flip
    ]

    /// Sequence of Ultrasound Regions: the rectangles of the source that are
    /// calibrated, in its rows and columns, and the size of its pixels in
    /// each. A reader prefers that size to the Pixel Spacing of the image: a
    /// picture enlarged 1.8 times measured 90 mm where there are 50.
    public static let ultrasoundRegions: UInt32 = 0x0018_6011

    /// What the source places in its own rows and columns, outside the groups
    /// that go whole: it holds only over the source's pixels in place.
    public static let placedInSourceMatrix = displayShutter + collimator + fieldOfViewPlacement + [ultrasoundRegions]

    /// The groups of the source that go whole before the image is written:
    /// the image pixel module, which is written anew; the functional groups
    /// of a multiframe image, which is not exported; and the overlay planes
    /// when the image's pixels are not in the source's place.
    public static func groupsRemoved(_ image: Image, source: Source) -> [UInt16] {
        var groups: [UInt16] = [0x0028, 0x5200]
        if !isInPlace(of: source, written(image, over: source)) {
            groups += stride(from: UInt16(0x6000), through: 0x601e, by: 2)
        }
        return groups
    }

    /// Whether the image is written as a secondary capture (modality SC)
    /// rather than keeping the source's modality, and its class or the
    /// single-frame one of the same modality (`singleFrameStorage(of:)`).
    public static func writesSecondaryCapture(modalityAsSource: Bool, samplesPerPixel: Int) -> Bool {
        !modalityAsSource || samplesPerPixel == 3
    }

    /// The edits after the series, in the order the export makes them, for
    /// `image` numbered `instanceNumber`, over a dataset whose modality is
    /// `sourceModality`. The pixel data itself is not among them.
    public static func imageEdits(_ image: Image, instanceNumber: Int32, modalityAsSource: Bool,
                                  sourceModality: String?) -> [Edit] {
        imageEdits(image, instanceNumber: instanceNumber, modalityAsSource: modalityAsSource,
                   source: Source(modality: sourceModality))
    }

    /// The same, over a source read whole: its Photometric Interpretation,
    /// its matrix, its placement in the patient and its plane, its Patient
    /// Orientation and what it says of its stored values count too.
    public static func imageEdits(_ image: Image, instanceNumber: Int32, modalityAsSource: Bool,
                                  source: Source) -> [Edit] {
        let oneScale = ultrasoundCalibration(image, source: source).pixelSpacing
        let image = written(image, over: source)
        let sourceModality = source.modality
        var edits: [Edit] = []
        let radiograph = modalityAsSource && image.samplesPerPixel == 1 && image.bitsPerSample == 16
            && RadiographSpacing.applies(to: sourceModality)
        let calibration = radiograph ? radiographEdits(image, source: source) : nil
        let doseGrid = keepsDoseGrid(image, modalityAsSource: modalityAsSource, source: source)
        let secondaryCapture = (radiograph && calibration == nil) || source.isDoseGrid && !doseGrid || isParametricMap(source)
            || writesSecondaryCapture(modalityAsSource: modalityAsSource, samplesPerPixel: image.samplesPerPixel)
        if secondaryCapture {
            edits += [.put(0x0008_0060, "SC"), .putMeta(0x0002_0002, secondaryCaptureStorage),
                      .put(0x0008_0016, secondaryCaptureStorage)]
        } else {
            edits.append(.remove(0x0002_0002))
            edits += singleFrameEdits(over: source)
        }
        let layout = bitLayout(bitsPerSample: image.bitsPerSample) ?? (0, 0)
        edits += [
            .put(0x0008_1090, "IsiX DICOM Viewer"),
            .put(0x0020_0013, String(format: "%d", instanceNumber)),
            .put(0x0020_0012, "1"),
            .put(0x0028_0010, String(format: "%d", Int32(truncatingIfNeeded: image.height))),
            .put(0x0028_0011, String(format: "%d", Int32(truncatingIfNeeded: image.width))),
            .put(0x0028_0002, String(format: "%d", Int32(truncatingIfNeeded: image.samplesPerPixel))),
            .put(0x0028_0004, photometricInterpretation(image, source: source)),
            .put(0x0028_0103, image.isSigned ? "1" : "0"),
            .put(0x0028_0102, String(format: "%d", layout.highBit)),
            .put(0x0028_0100, String(format: "%d", layout.bitsAllocated)),
            .put(0x0028_0101, String(format: "%d", layout.bitsAllocated)),
        ]
        if let calibration {
            edits += calibration
        } else {
            edits += [.remove(0x0018_1164), .remove(0x0018_1114)]
            if oneScale && image.spacingX != 0 && image.spacingY != 0 {
                edits.append(.put(0x0028_0030, String(format: "%f\\%f", image.spacingY, image.spacingX)))
            }
        }
        edits.append(.remove(0x0018_0050))
        if image.sliceThickness != 0 {
            edits.append(.put(0x0018_0050, String(format: "%f", image.sliceThickness)))
        }
        edits.append(.remove(0x0020_0037))
        let o = image.orientation
        if o[0] != 0 || o[1] != 0 || o[2] != 0 {
            edits.append(.put(0x0020_0037, String(format: "%f\\%f\\%f\\%f\\%f\\%f", o[0], o[1], o[2], o[3], o[4], o[5])))
        }
        edits.append(.remove(0x0020_0032))
        if let p = image.position {
            edits.append(.put(0x0020_0032, String(format: "%f\\%f\\%f", p[0], p[1], p[2])))
        }
        edits.append(.remove(0x0020_1041))
        if let slice = image.slicePosition {
            edits.append(.put(0x0020_1041, String(format: "%f", slice)))
        }
        edits.append(.remove(0x0028_0006))
        if image.samplesPerPixel == 3 {
            edits.append(.put(0x0028_0006, "0"))
        }
        edits += sourcePixelData.map { .remove($0) }
        edits.append(.remove(realWorldValueMapping))
        edits += nuclearFrames.map { .remove($0) }
        if !isInPlace(of: source, image) {
            edits += placedInSourceMatrix.map { .remove($0) }
        }
        if image.transform.isOblique {
            edits += sourceSliceGeometry.map { .remove($0) }
        }
        if let type = derivedImageType(image, secondaryCapture: secondaryCapture, source: source) {
            edits.append(.put(0x0008_0008, type))
        }
        if let orientation = movedPatientOrientation(of: image, source: source) {
            edits.append(.put(0x0020_0020, orientation))
        }
        let rescaleType = secondaryCapture ? PixelValueUnit.unspecified : rescaleType(of: image, source: source)
        let window = windowEdits(image)
        edits += doseEdits(image, keepsDoseGrid: doseGrid, source: source)
        switch image.bitsPerSample {
        case 16 where doseGrid:
            edits += window // the scaling of its samples is the dose grid's, not a rescale
        case 32:
            edits += [.put(0x0028_1052, "0"), .put(0x0028_1053, "1"), .put(0x0028_1054, rescaleType)] + window
        case 16:
            edits += [.put(0x0028_1052, image.isSigned ? "0" : String(format: "%d", image.offset)),
                      .put(0x0028_1053, slopeText(image.slope)), .put(0x0028_1054, rescaleType)] + window
        default:
            edits += [.remove(0x0028_1051), .remove(0x0028_1050)]
            edits += sourcePresentationLUT.map { .remove($0) }
            if image.samplesPerPixel != 3 {
                edits += [.put(0x0028_1052, "0"), .put(0x0028_1053, "1"), .put(0x0028_1054, "US")]
            } else {
                edits += [.remove(0x0028_1052), .remove(0x0028_1053), .remove(0x0028_1055)]
            }
        }
        if image.isUnrelatedToSource && image.bitsPerSample != 8 { edits += sourcePresentationLUT.map { .remove($0) } }
        if image.valuesAreSUV && !secondaryCapture && image.bitsPerSample != 8 { edits += suvUnits }
        if image.valuesAreCalculated && !secondaryCapture && image.bitsPerSample != 8 && source.modality == "PT" { edits += calculatedUnits }
        edits += keptAttributes(of: image).compactMap { tag in source.keptValues[tag].map { .put(tag, $0) } }
        return edits
    }

    /// The Rescale Type of samples that are values of the source: the unit the
    /// caller gives them, or else the one the source states. A CT is not always
    /// in Hounsfield units: a map of iodine or of the effective atomic number
    /// says its own, and read as HU it was measured as another tissue. Only a
    /// CT of which nothing is known is taken for HU. SUV are told by Units.
    static func rescaleType(of image: Image, source: Source) -> String {
        guard !image.valuesAreSUV else { return PixelValueUnit.unspecified }
        let unit = image.valueUnit ?? source.valueUnit ?? (source.modality == "CT" ? PixelValueUnit.hounsfield : "")
        return unit.trimmingCharacters(in: .whitespaces).isEmpty ? PixelValueUnit.unspecified : unit
    }

    /// The window of the image, when it has one. A window less than 1 wide, of
    /// a map of a narrow range, is not one of the LINEAR function a reader
    /// takes for granted, whose width loses 1: it says that it is exact. One of
    /// no width is no window: a reader discards it, or shows black and white.
    static func windowEdits(_ image: Image) -> [Edit] {
        guard image.windowWidth != -1, image.windowWidth != 0, image.windowWidth.isFinite else { return [] }
        let edits: [Edit] = [.put(0x0028_1050, windowText(image.windowLevel)), .put(0x0028_1051, windowText(image.windowWidth))]
        return image.windowWidth > 0 && image.windowWidth < 1 ? edits + [.put(0x0028_1056, "LINEAR_EXACT")] : edits
    }

    /// A number of a window as a DS, in the fewest digits that give it back.
    static func windowText(_ value: Float) -> String {
        guard value.isFinite else { return "0" }
        return Int32(exactly: value).map { String(format: "%d", $0) } ?? "\(value)"
    }

    /// What says that the values of a PET image are SUV by body weight. Left
    /// with the units of the source (Bq/ml, or counts), beside its dose and the
    /// patient's weight, they are converted a second time by who reads them.
    static let suvUnits: [Edit] = [
        .put(0x0054_1001, "GML"), // Units
        .put(0x0054_1006, "BW"), // SUV Type
    ]

    /// What says that the values calculated from a PET image are neither
    /// activity nor SUV. A unit of their own is in the Rescale Type.
    static let calculatedUnits: [Edit] = [
        .put(0x0054_1001, "NONE"), // Units
        .remove(0x0054_1006), // SUV Type
    ]

    /// The factor of the samples as a DS, which reads back as the same number:
    /// nine significant digits tell any single precision value, in at most 15
    /// of the 16 characters a DS has. The samples were made with the factor
    /// itself; with six decimal places, that of a PET slice of low uptake was
    /// written as another one, and as 0, which is read as 1, below 5e-7.
    static func slopeText(_ slope: Float) -> String { String(format: "%.9g", slope) }

    /// How the source asks for its own stored values to be presented. The
    /// group of the image pixel module goes with every export, and the window,
    /// the VOI LUT and the modality LUT with it; these two are in a group of
    /// their own. 8-bit pixels are a picture of the screen, already in the
    /// polarity it showed, so they do not apply to it: a reader that obeys an
    /// INVERSE shape left there, as DCMTK does when it prepares a film, shows
    /// the picture in reverse. Wider pixels are the source's values, and keep
    /// what the source says of them.
    public static let sourcePresentationLUT: [UInt32] = [
        0x2050_0010, // Presentation LUT Sequence
        0x2050_0020, // Presentation LUT Shape
    ]

    /// The edits after the pixel data, before the new identity.
    public static let closingRemovals: [UInt32] = [
        0x0028_0106, // Smallest Image Pixel Value
        0x0028_0107, // Largest Image Pixel Value
        0x0002_0003, // Media Storage SOP Instance UID, in the dataset
        0x5200_9230, // Per-Frame Functional Groups Sequence
        0x0088_0200, // Icon Image Sequence, which some GE files carry wrongly
    ]

    /// The number of bytes of pixel data written, and whether they go as
    /// 16-bit words.
    public static func pixelDataLength(_ image: Image) -> (count: Int, words: Bool) {
        switch image.bitsPerSample {
        case 32: return (image.height * image.width * 4, false)
        case 16: return (image.height * image.width * image.samplesPerPixel, true)
        default: return (image.height * image.width * image.samplesPerPixel, false)
        }
    }
}
