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

/// A coded concept of a segment, as DICOM codes one: a code value, the scheme
/// it belongs to and its meaning.
public struct MaskCodedConcept: Sendable, Hashable {
    public var value: String
    public var scheme: String
    public var meaning: String

    public init(value: String, scheme: String, meaning: String) {
        self.value = value
        self.scheme = scheme
        self.meaning = meaning
    }
}

/// One label of a mask layer: the value its voxels hold, its name, its
/// colour, and whether and how opaquely it is shown.
public struct MaskLabel: Sendable, Hashable {
    public var value: Int
    public var name: String
    /// Red, green and blue, each from 0 to 1.
    public var red: Double
    public var green: Double
    public var blue: Double
    /// A name the labels of one structure share, to show or hide them together.
    public var group: String?
    public var category: MaskCodedConcept?
    public var type: MaskCodedConcept?
    public var isVisible: Bool
    /// From 0 to 1, times the layer's opacity; nil is 1.
    public var opacity: Double?

    public init(value: Int, name: String, red: Double, green: Double, blue: Double, group: String? = nil,
                category: MaskCodedConcept? = nil, type: MaskCodedConcept? = nil, isVisible: Bool = true,
                opacity: Double? = nil) {
        self.value = value
        self.name = name
        self.red = red
        self.green = green
        self.blue = blue
        self.group = group
        self.category = category
        self.type = type
        self.isVisible = isVisible
        self.opacity = opacity
    }
}

/// The colour of each label value as the 2D picture blends it over the image:
/// red, green, blue and alpha bytes, not premultiplied, 256 values a row. The
/// value `v` is at column `v % 256` of row `v / 256`. Background (0), values
/// without a label and hidden labels are transparent. A layer of 8-bit labels
/// has one row; one of 16-bit labels the rows up to its largest label.
public struct MaskPalette: Sendable, Equatable {
    public static let width = 256

    public let bytes: Data
    public let rows: Int

    /// The palette of `labels`, each label's opacity times `layerOpacity`.
    public init(labels: [MaskLabel], layerOpacity: Double) {
        let largest = labels.map(\.value).max() ?? 0
        rows = max(1, largest / Self.width + 1)
        var bytes = [UInt8](repeating: 0, count: rows * Self.width * 4)
        let layer = Self.unit(layerOpacity)
        for label in labels where label.isVisible && label.value > 0 {
            let alpha = Self.byte(Self.unit(label.opacity ?? 1) * layer)
            guard alpha > 0 else { continue }
            let at = label.value * 4
            bytes[at] = Self.byte(label.red)
            bytes[at + 1] = Self.byte(label.green)
            bytes[at + 2] = Self.byte(label.blue)
            bytes[at + 3] = alpha
        }
        self.bytes = Data(bytes)
    }

    /// The red, green, blue and alpha bytes of `value`; transparent past the palette.
    public func colour(of value: Int) -> [UInt8] {
        guard value >= 0, value < rows * Self.width else { return [0, 0, 0, 0] }
        return Array(bytes[(bytes.startIndex + value * 4)..<(bytes.startIndex + value * 4 + 4)])
    }

    private static func unit(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 1) : 0 }

    private static func byte(_ value: Double) -> UInt8 { UInt8((unit(value) * 255).rounded()) }

    /// Why `labels` cannot be a palette of labels at most `maximumLabel`, or nil.
    public static func problem(with labels: [MaskLabel], maximumLabel: Int) -> String? {
        var seen = Set<Int>()
        for label in labels {
            guard (1...maximumLabel).contains(label.value) else {
                return "Label \(label.value) is outside 1...\(maximumLabel); 0 is the background."
            }
            guard seen.insert(label.value).inserted else { return "Label \(label.value) is given more than once." }
            guard [label.red, label.green, label.blue].allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
                return "A colour component of label \(label.value) is not between 0 and 1."
            }
            if let opacity = label.opacity, !(opacity.isFinite && (0...1).contains(opacity)) {
                return "The opacity of label \(label.value) is not between 0 and 1."
            }
        }
        return nil
    }
}
