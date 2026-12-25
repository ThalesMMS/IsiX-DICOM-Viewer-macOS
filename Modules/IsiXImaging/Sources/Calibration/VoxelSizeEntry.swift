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

/// The size of the voxels of a file of raw pixels, in mm, as typed in the form
/// of the raw data import. The three are read together: one that is not a size
/// refuses them all, so that no series is written with a wrong spacing.
public struct VoxelSizeEntry: Equatable, Sendable {

    /// The fields of the form, by their tags.
    public enum Field: Int, CaseIterable, Sendable {
        case pixelHeight, pixelWidth, sliceThickness
    }

    /// The first field whose text is not a size.
    public struct Refused: Error, Equatable {
        public let field: Field
    }

    public let pixelHeight: Float
    public let pixelWidth: Float
    public let sliceThickness: Float

    /// The smallest size written: the files take six decimals, and anything
    /// below would be a spacing of zero there.
    private static let smallest: Float = 0.000001

    /// Reads the text of each field in `locale`, or with a decimal point, as
    /// the calibration of a viewer does. Throws `Refused` for one that is
    /// empty, is not a number from its first to its last character, or is not
    /// above zero.
    public init(locale: Locale, text: (Field) -> String) throws {
        func size(_ field: Field) throws -> Float {
            guard let size = CalibrationNumber.parse(text(field), locale: locale), size >= Self.smallest else { throw Refused(field: field) }
            return size
        }
        pixelHeight = try size(.pixelHeight)
        pixelWidth = try size(.pixelWidth)
        sliceThickness = try size(.sliceThickness)
    }
}
