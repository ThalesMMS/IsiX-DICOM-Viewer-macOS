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

/// A voxel of an RGB volume, as the ray through it meets it. The images of the
/// series keep the bytes alpha, red, green and blue of each pixel in the place
/// of its value; read as a value they are any number, or none for white.
public struct VolumeColourVoxel: Equatable, Sendable {
    public let red: UInt8, green: UInt8, blue: UInt8

    /// The voxel of number `index` of the image whose pixels are at `argb`.
    public init(argb: UnsafeRawPointer, at index: Int) {
        red = argb.load(fromByteOffset: 4 * index + 1, as: UInt8.self)
        green = argb.load(fromByteOffset: 4 * index + 2, as: UInt8.self)
        blue = argb.load(fromByteOffset: 4 * index + 3, as: UInt8.self)
    }

    /// What a maximum intensity projection is compared by: it keeps the
    /// highest value of each component, and this is the one seen the most.
    public var brightest: UInt8 { max(red, green, blue) }

    /// The voxel's opacity as the renderer combines those `transfer` gives its
    /// components: the sum of their squares over their sum.
    public func opacity(_ transfer: (Double) -> Double) -> Double {
        var total = 0.0, squares = 0.0
        for component in [red, green, blue] {
            let opacity = transfer(Double(component))
            guard opacity > 0 else { continue }
            total += opacity
            squares += opacity * opacity
        }
        return total > 0 ? squares / total : 0
    }

    /// The components, for the information line of the 3D view.
    public var text: String { "R:\(red) G:\(green) B:\(blue)" }
}
