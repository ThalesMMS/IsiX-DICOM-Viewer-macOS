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

// What a mask layer becomes in a segmentation object, and what such an object
// becomes in mask layers, without the object itself: the colours of the
// segments, which source slice each frame lies on, how segments that overlap
// are spread over layers, and where a fractional value counts as inside.

/// Colours as a segmentation object recommends them: CIELab under the D50
/// illuminant, L* from 0 to 100 and a* and b* from -128 to 127, each scaled to
/// 0...65535 (Recommended Display CIELab Value). The screen colours are sRGB.
public enum MaskCIELab {
    /// The Bradford-adapted sRGB matrices of the ICC profile connection space,
    /// and its D50 white as the matrix gives it, so that greys have a* and b* 0.
    private static let toXYZ: [SIMD3<Double>] = [SIMD3(0.4360747, 0.3850649, 0.1430804),
                                                SIMD3(0.2225045, 0.7168786, 0.0606169),
                                                SIMD3(0.0139322, 0.0971045, 0.7141733)]
    private static let white = SIMD3(toXYZ[0].sum(), toXYZ[1].sum(), toXYZ[2].sum())
    private static let toRGB: [SIMD3<Double>] = [SIMD3(3.1338561, -1.6168667, -0.4906146),
                                                SIMD3(-0.9787684, 1.9161415, 0.0334540),
                                                SIMD3(0.0719453, -0.2289914, 1.4052427)]
    private static let epsilon = 6.0 / 29.0

    /// The scaled CIELab value of an sRGB colour whose components go from 0 to 1.
    public static func dicomValue(red: Double, green: Double, blue: Double) -> [UInt16] {
        let linear = SIMD3(expand(red), expand(green), expand(blue))
        let xyz = SIMD3((toXYZ[0] * linear).sum(), (toXYZ[1] * linear).sum(), (toXYZ[2] * linear).sum()) / white
        let f = SIMD3(compress(xyz.x), compress(xyz.y), compress(xyz.z))
        let lightness = 116 * f.y - 16, a = 500 * (f.x - f.y), b = 200 * (f.y - f.z)
        return [scaled(lightness / 100), scaled((a + 128) / 255), scaled((b + 128) / 255)]
    }

    /// The sRGB colour of a scaled CIELab value, each component from 0 to 1;
    /// nil unless the value has three numbers.
    public static func rgb(dicomValue value: [UInt16]) -> (red: Double, green: Double, blue: Double)? {
        guard value.count == 3 else { return nil }
        let lightness = Double(value[0]) * 100 / 65535
        let a = Double(value[1]) * 255 / 65535 - 128, b = Double(value[2]) * 255 / 65535 - 128
        let fy = (lightness + 16) / 116
        let xyz = SIMD3(inverse(fy + a / 500), inverse(fy), inverse(fy - b / 200)) * white
        let linear = SIMD3((toRGB[0] * xyz).sum(), (toRGB[1] * xyz).sum(), (toRGB[2] * xyz).sum())
        return (gamma(linear.x), gamma(linear.y), gamma(linear.z))
    }

    private static func expand(_ component: Double) -> Double {
        let c = component.isFinite ? min(max(component, 0), 1) : 0
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func gamma(_ linear: Double) -> Double {
        let c = min(max(linear, 0), 1)
        return c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    private static func compress(_ t: Double) -> Double {
        t > epsilon * epsilon * epsilon ? cbrt(t) : t / (3 * epsilon * epsilon) + 4.0 / 29.0
    }

    private static func inverse(_ f: Double) -> Double {
        f > epsilon ? f * f * f : 3 * epsilon * epsilon * (f - 4.0 / 29.0)
    }

    private static func scaled(_ unit: Double) -> UInt16 {
        UInt16((min(max(unit, 0), 1) * 65535).rounded())
    }
}

/// The codes a segment carries when its label has none, and those of the
/// background a label map declares.
public enum MaskSegmentCodes {
    /// (85756007, SCT, "Tissue"), as category and as type.
    public static let tissue = MaskCodedConcept(value: "85756007", scheme: "SCT", meaning: "Tissue")
    /// (123037004, SCT, "Anatomical Structure") and (125040, DCM, "Background").
    public static let backgroundCategory = MaskCodedConcept(value: "123037004", scheme: "SCT", meaning: "Anatomical Structure")
    public static let backgroundType = MaskCodedConcept(value: "125040", scheme: "DCM", meaning: "Background")
    /// The family of an algorithm whose name and version are given:
    /// (123110, DCM, "Artificial Intelligence").
    public static let artificialIntelligence = MaskCodedConcept(value: "123110", scheme: "DCM",
                                                                meaning: "Artificial Intelligence")
}

/// The labels of one plane of a segmentation, row after row.
public enum MaskStoredPlane: Sendable, Equatable {
    case uint8([UInt8])
    case uint16([UInt16])

    public var count: Int {
        switch self {
        case .uint8(let values): return values.count
        case .uint16(let values): return values.count
        }
    }

    public func value(at index: Int) -> Int {
        switch self {
        case .uint8(let values): return Int(values[index])
        case .uint16(let values): return Int(values[index])
        }
    }
}

/// One segment as a segmentation object writes it: the label it comes from
/// and the number its voxels carry.
public struct MaskSegmentPlan: Sendable, Equatable {
    public let number: Int
    public let label: MaskLabel
    public let cielab: [UInt16]
    /// The category and the type: the label's, or tissue.
    public let category: MaskCodedConcept
    public let type: MaskCodedConcept

    /// One segment per label, in the order of their values, numbered by the
    /// label's value: what a label map stores.
    public static func segments(of labels: [MaskLabel]) -> [MaskSegmentPlan] {
        labels.filter { $0.value > 0 }.sorted { $0.value < $1.value }.map { label in
            MaskSegmentPlan(number: label.value, label: label,
                            cielab: MaskCIELab.dicomValue(red: label.red, green: label.green, blue: label.blue),
                            category: label.category ?? MaskSegmentCodes.tissue,
                            type: label.type ?? MaskSegmentCodes.tissue)
        }
    }

    /// The planes of `volume` as a label map writes them: a voxel whose value
    /// has no label in `labels` is written as background.
    public static func planes(of volume: MaskLabelVolume, labels: [MaskLabel]) -> [MaskStoredPlane] {
        var kept = [Bool](repeating: false, count: volume.storage.maximumLabel + 1)
        for label in labels where label.value > 0 && label.value < kept.count { kept[label.value] = true }
        let count = volume.columns * volume.rows
        return (0..<volume.slices).map { slice in
            volume.plane(slice).withUnsafeBytes { raw -> MaskStoredPlane in
                if volume.bytesPerLabel == 1 {
                    let source = raw.bindMemory(to: UInt8.self)
                    return .uint8((0..<count).map { kept[Int(source[$0])] ? source[$0] : 0 })
                }
                return .uint16((0..<count).map { index in
                    let value = raw.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self)
                    return kept[Int(value)] ? value : 0
                })
            }
        }
    }

    /// The bytes of `slice` as a layer read from the label map of `volume`
    /// holds them: a voxel without a label empty, and two bytes a voxel only
    /// when a label needs them. A layer saved and the same layer read back
    /// are known by these.
    public static func readBack(slice: Int, of volume: MaskLabelVolume, labels: [MaskLabel]) -> Data {
        let values = Set(labels.map(\.value)).filter { $0 > 0 && $0 <= volume.storage.maximumLabel }
        let count = volume.columns * volume.rows, wide = (labels.map(\.value).max() ?? 0) > Int(UInt8.max)
        var kept = [UInt16](repeating: 0, count: volume.storage.maximumLabel + 1)
        for value in values { kept[value] = UInt16(value) }
        return volume.plane(slice).withUnsafeBytes { raw in
            func value(_ index: Int) -> UInt16 {
                volume.bytesPerLabel == 1 ? kept[Int(raw[index])]
                    : kept[Int(raw.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self))]
            }
            return wide ? (0..<count).map(value).withUnsafeBytes { Data($0) } : Data((0..<count).map { UInt8(value($0)) })
        }
    }

    /// The name `label` has in a layer read back: a file holds 64 characters
    /// of it without the spaces around them, and a segment is never unnamed.
    public static func readBackName(of label: MaskLabel) -> String {
        let name = String(label.name.prefix(64)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Segment \(label.value)" : name
    }
}

/// One segment of a segmentation object read back: the label it becomes.
public struct MaskSegmentDescription: Sendable, Equatable {
    public let number: Int
    public let name: String
    public let cielab: [UInt16]
    public let category: MaskCodedConcept?
    public let type: MaskCodedConcept?

    public init(number: Int, name: String, cielab: [UInt16], category: MaskCodedConcept?, type: MaskCodedConcept?) {
        self.number = number
        self.name = name
        self.cielab = cielab
        self.category = category
        self.type = type
    }

    /// The label of the segment's voxels, valued by its number. A segment
    /// without a recommended colour takes one of a fixed sequence of hues;
    /// tissue as both category and type is what a label without codes was
    /// written with, and gives a label without codes again.
    public var label: MaskLabel {
        let colour = MaskCIELab.rgb(dicomValue: cielab) ?? Self.fallbackColour(number)
        let uncoded = category == MaskSegmentCodes.tissue && type == MaskSegmentCodes.tissue
        return MaskLabel(value: number, name: name.isEmpty ? "Segment \(number)" : name,
                         red: colour.red, green: colour.green, blue: colour.blue,
                         category: uncoded ? nil : category, type: uncoded ? nil : type)
    }

    /// Hues a golden angle apart, fully saturated and bright.
    static func fallbackColour(_ number: Int) -> (red: Double, green: Double, blue: Double) {
        let hue = (Double(number) * 0.618_033_988_75).truncatingRemainder(dividingBy: 1) * 6
        let x = 1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1)
        switch Int(hue) {
        case 0: return (1, x, 0)
        case 1: return (x, 1, 0)
        case 2: return (0, 1, x)
        case 3: return (0, x, 1)
        case 4: return (x, 0, 1)
        default: return (1, 0, x)
        }
    }
}

/// An image of the series a segmentation is laid on: what its frames are
/// matched against.
public struct MaskSourceSlice: Sendable, Equatable {
    public let sopInstanceUID: String?
    /// The frame of a multi-frame image, from 1; nil for a single frame.
    public let frameNumber: Int?
    public let origin: SIMD3<Double>
    /// The row and the column directions, six values.
    public let orientation: [Double]
    /// Millimetres between rows and between columns, in DICOM order.
    public let pixelSpacing: SIMD2<Double>?
    public let frameOfReferenceUID: String?

    public init(sopInstanceUID: String?, frameNumber: Int?, origin: SIMD3<Double>, orientation: [Double],
                pixelSpacing: SIMD2<Double>? = nil, frameOfReferenceUID: String? = nil) {
        self.sopInstanceUID = sopInstanceUID
        self.frameNumber = frameNumber
        self.origin = origin
        self.orientation = orientation
        self.pixelSpacing = pixelSpacing
        self.frameOfReferenceUID = frameOfReferenceUID
    }
}

/// Where a frame of a segmentation lies: the images it names and the position
/// and the orientation it gives.
public struct MaskFramePlace: Sendable, Equatable {
    public struct Reference: Sendable, Equatable {
        public let sopInstanceUID: String
        /// From 1; empty when the whole image is meant.
        public let frameNumbers: [Int]

        public init(sopInstanceUID: String, frameNumbers: [Int] = []) {
            self.sopInstanceUID = sopInstanceUID
            self.frameNumbers = frameNumbers
        }
    }

    public let references: [Reference]
    public let origin: SIMD3<Double>?
    public let orientation: [Double]?
    public let pixelSpacing: SIMD2<Double>?
    public let frameOfReferenceUID: String?

    public init(references: [Reference], origin: SIMD3<Double>?, orientation: [Double]?,
                pixelSpacing: SIMD2<Double>? = nil, frameOfReferenceUID: String? = nil) {
        self.references = references
        self.origin = origin
        self.orientation = orientation
        self.pixelSpacing = pixelSpacing
        self.frameOfReferenceUID = frameOfReferenceUID
    }
}

/// Which source slice each frame of a segmentation lies on: the image it
/// names, or else the image at its position.
public struct MaskSliceMatcher: Sendable {
    /// Positions written as decimal strings by other software round within
    /// a few hundredths of a millimetre; directions within a thousandth.
    public static let positionTolerance = 0.05, directionTolerance = 1e-3

    public let slices: [MaskSourceSlice]
    private let byInstance: [String: [Int]]
    private let allowsUnknownInstances: Bool
    /// Whether two slices are of one image: the series resliced in another
    /// plane, whose slices all keep the record of the first image.
    private let repeatsAnImage: Bool

    public init(slices: [MaskSourceSlice], allowsUnknownInstances: Bool = true) {
        self.slices = slices
        self.allowsUnknownInstances = allowsUnknownInstances
        var byInstance: [String: [Int]] = [:]
        for (index, slice) in slices.enumerated() {
            if let uid = slice.sopInstanceUID { byInstance[uid, default: []].append(index) }
        }
        self.byInstance = byInstance
        let images = slices.compactMap { MaskSliceImage(sopInstanceUID: $0.sopInstanceUID, frameNumber: $0.frameNumber) }
        repeatsAnImage = Set(images).count < images.count
    }

    /// The slice each frame of one object lies on. The positions decide alone,
    /// whatever images the frames name, when either side names one image for
    /// many places: an object written from a stack that had been resliced and
    /// brought back, or a stack resliced now. An object that names no image of
    /// the slices still finds none where unknown instances are not allowed:
    /// it may be of another phase.
    public func slices(of frames: [MaskFramePlace]) -> [Int?] {
        let positioned = repeatsAnImage
            ? allowsUnknownInstances || frames.contains { $0.references.contains { !indices(named: $0).isEmpty } }
            : placesOneImageApart(frames)
        guard positioned else { return frames.map(slice(of:)) }
        return frames.map { frame in
            slice(of: MaskFramePlace(references: [], origin: frame.origin, orientation: frame.orientation,
                                     pixelSpacing: frame.pixelSpacing, frameOfReferenceUID: frame.frameOfReferenceUID))
        }
    }

    /// Whether every frame names the same one image of the slices, in its
    /// frame of reference, though the frames lie at different positions. One
    /// image lies at one position, so the names cannot be right.
    private func placesOneImageApart(_ frames: [MaskFramePlace]) -> Bool {
        guard let first = frames.first, let origin = first.origin, let reference = first.references.first,
              indices(named: reference).count == 1, let image = indices(named: reference).first else { return false }
        let one = frames.allSatisfy { frame in
            frame.origin != nil && frame.frameOfReferenceUID == slices[image].frameOfReferenceUID
                && !frame.references.isEmpty && frame.references.allSatisfy { indices(named: $0) == [image] }
        }
        return one && frames.contains { frame in
            let delta = (frame.origin ?? origin) - origin
            return (delta * delta).sum().squareRoot() > Self.positionTolerance
        }
    }

    /// The slices that are the image, or the frames of it, a reference names.
    private func indices(named reference: MaskFramePlace.Reference) -> [Int] {
        (byInstance[reference.sopInstanceUID] ?? []).filter {
            reference.frameNumbers.isEmpty || reference.frameNumbers.contains(slices[$0].frameNumber ?? 1)
        }
    }

    /// References constrain the search. A known instance with a missing
    /// frame cannot be replaced by another phase at the same position.
    /// Repeated references from derivation and geometry count only once.
    public func slice(of frame: MaskFramePlace) -> Int? {
        var named: [Int]?
        for reference in frame.references {
            guard byInstance[reference.sopInstanceUID] != nil else {
                guard allowsUnknownInstances, reference.frameNumbers.isEmpty else { return nil }
                continue
            }
            let matching = indices(named: reference)
            let common = named?.filter(matching.contains) ?? matching
            guard !common.isEmpty else { return nil }
            named = common
        }
        guard frame.origin != nil || named?.count == 1 else { return nil }
        var found: Int?
        for index in named ?? Array(slices.indices) {
            let slice = slices[index]
            if let frameUID = frame.frameOfReferenceUID, let sourceUID = slice.frameOfReferenceUID,
               frameUID != sourceUID { continue }
            if let spacing = frame.pixelSpacing, let source = slice.pixelSpacing {
                guard spacing.x > 0, spacing.y > 0, source.x > 0, source.y > 0,
                      abs(spacing.x - source.x) <= 0.001, abs(spacing.y - source.y) <= 0.001 else { continue }
            }
            if let orientation = frame.orientation {
                guard orientation.count == 6, slice.orientation.count >= 6,
                      zip(orientation, slice.orientation).allSatisfy({ abs($0 - $1) <= Self.directionTolerance })
                else { continue }
            }
            if let origin = frame.origin {
                let delta = slice.origin - origin
                guard (delta * delta).sum().squareRoot() <= Self.positionTolerance else { continue }
            }
            guard found == nil else { return nil }
            found = index
        }
        return found
    }
}

/// The segments of a BINARY or FRACTIONAL segmentation spread over mask
/// layers: each segment goes whole to the first layer where it overlaps no
/// other, valued by its number. Past `maximumLayers`, the last layer takes
/// the segment over what it holds, and the overlap is reported.
public struct MaskSegmentLayering: Sendable {
    public let columns: Int
    public let rows: Int
    public let slices: Int
    public let maximumLayers: Int
    /// Labels above 255 need sixteen bits.
    public let isWide: Bool
    /// Whether a segment was laid over another in the last layer.
    public private(set) var overlapped = false

    private var layers: [(data: Data, values: [Int])] = []

    public init(columns: Int, rows: Int, slices: Int, largestNumber: Int,
                maximumLayers: Int = MaskLayerStore.maximumLayers) {
        self.columns = columns
        self.rows = rows
        self.slices = slices
        self.maximumLayers = max(1, maximumLayers)
        isWide = largestNumber > Int(UInt8.max)
    }

    /// The smallest value a fractional segmentation counts as inside: half its maximum.
    public static func fractionalThreshold(maximum: Int) -> UInt8 {
        UInt8(min(max(1, (maximum + 1) / 2), Int(UInt8.max)))
    }

    /// Lays segment `number`, given as its frames: the slice of each and its
    /// pixels, inside where at least `threshold`. Returns the layer it went to.
    /// Throws for a number the labels are too narrow for, as one above the
    /// largest number promised: it would be taken for another segment.
    @discardableResult
    public mutating func place(segment number: Int, frames: [(slice: Int, pixels: [UInt8])],
                               threshold: UInt8 = 1) throws -> Int {
        let narrow = UInt8(exactly: number)
        guard let value = UInt16(exactly: number), isWide || narrow != nil else { throw MaskLayerError.invalidValue(number) }
        let plane = columns * rows
        let frames = frames.filter { (0..<slices).contains($0.slice) && $0.pixels.count == plane }
        var target = layers.firstIndex { layer in !overlaps(layer.data, number: number, frames: frames, threshold: threshold) }
        if target == nil {
            if layers.count < maximumLayers {
                let bytes = plane * slices * (isWide ? 2 : 1)
                layers.append((Data(count: bytes), []))
                target = layers.count - 1
            } else {
                target = layers.count - 1
                overlapped = true
            }
        }
        let index = target!
        var data = layers[index].data
        layers[index].data = Data()
        data.withUnsafeMutableBytes { raw in
            for frame in frames {
                let start = frame.slice * plane
                for pixel in 0..<plane where frame.pixels[pixel] >= threshold {
                    if isWide {
                        raw.storeBytes(of: value, toByteOffset: (start + pixel) * 2, as: UInt16.self)
                    } else if let narrow {
                        raw[start + pixel] = narrow
                    }
                }
            }
        }
        layers[index].data = data
        layers[index].values.append(number)
        return index
    }

    private func overlaps(_ data: Data, number: Int, frames: [(slice: Int, pixels: [UInt8])], threshold: UInt8) -> Bool {
        let plane = columns * rows
        return data.withUnsafeBytes { raw in
            frames.contains { frame in
                let start = frame.slice * plane
                return (0..<plane).contains { pixel in
                    guard frame.pixels[pixel] >= threshold else { return false }
                    let held = isWide ? Int(raw.loadUnaligned(fromByteOffset: (start + pixel) * 2, as: UInt16.self))
                                      : Int(raw[start + pixel])
                    return held != 0 && held != number
                }
            }
        }
    }

    /// The layers made, each with the segment numbers it holds, in order.
    public func volumes() throws -> [(volume: MaskLabelVolume, values: [Int])] {
        try layers.map { layer in
            (try MaskLabelVolume(columns: columns, rows: rows, slices: slices,
                                 storage: isWide ? .uint16(layer.data) : .uint8(layer.data)), layer.values)
        }
    }
}

/// The planes of a label map laid on the slices they match, in one volume:
/// the background's number becomes 0.
public struct MaskLabelMapAssembly: Sendable {
    public let columns: Int
    public let rows: Int
    public let slices: Int
    public let isWide: Bool
    private var data: Data

    public init(columns: Int, rows: Int, slices: Int, largestNumber: Int) {
        self.columns = columns
        self.rows = rows
        self.slices = slices
        isWide = largestNumber > Int(UInt8.max)
        data = Data(count: columns * rows * slices * (isWide ? 2 : 1))
    }

    /// Lays `plane` on `slice`; voxels of value `background` stay empty.
    /// False when the plane does not have the slice's size. Throws for a value
    /// the labels are too narrow for, as `MaskSegmentLayering.place` does.
    @discardableResult
    public mutating func place(_ plane: MaskStoredPlane, slice: Int, background: Int?) throws -> Bool {
        let count = columns * rows
        guard plane.count == count, (0..<slices).contains(slice) else { return false }
        let wide = isWide, start = slice * count
        try data.withUnsafeMutableBytes { raw in
            for pixel in 0..<count {
                let value = plane.value(at: pixel)
                guard value != 0, value != background else { continue }
                if wide {
                    raw.storeBytes(of: UInt16(value), toByteOffset: (start + pixel) * 2, as: UInt16.self)
                } else {
                    guard let narrow = UInt8(exactly: value) else { throw MaskLayerError.invalidValue(value) }
                    raw[start + pixel] = narrow
                }
            }
        }
        return true
    }

    public func volume() throws -> MaskLabelVolume {
        try MaskLabelVolume(columns: columns, rows: rows, slices: slices, storage: isWide ? .uint16(data) : .uint8(data))
    }
}

private extension MaskLayerError {
    static func invalidValue(_ number: Int) -> MaskLayerError {
        .invalidValue("Segment \(number) does not fit the labels of the layer.")
    }
}
