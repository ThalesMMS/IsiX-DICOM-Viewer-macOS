//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// The calibrated regions of an ultrasound image are placed by its rows and
// columns: when a series is mirrored or turned in its pixels, they go with them.

extension SeriesTransforms.Operation {
    /// What puts back the pixels this operation moved.
    public var inverse: SeriesTransforms.Operation {
        switch self {
        case .rotate(.clockwise90): .rotate(.clockwise270)
        case .rotate(.clockwise270): .rotate(.clockwise90)
        default: self
        }
    }
}

extension UltrasoundRegion {
    /// The region with its rows for columns.
    public var transposed: UltrasoundRegion {
        var turned = self
        swap(&turned.regionLocationMinX0, &turned.regionLocationMinY0)
        swap(&turned.regionLocationMaxX1, &turned.regionLocationMaxY1)
        swap(&turned.referencePixelX0, &turned.referencePixelY0)
        swap(&turned.isReferencePixelX0Present, &turned.isReferencePixelY0Present)
        swap(&turned.physicalUnitsXDirection, &turned.physicalUnitsYDirection)
        swap(&turned.refPixelPhysicalValueX, &turned.refPixelPhysicalValueY)
        swap(&turned.physicalDeltaX, &turned.physicalDeltaY)
        return turned
    }

    /// The region in an image of `width` by `height` pixels once `operation`
    /// has moved them: over the same pixels, with the same value at each.
    public func turned(by operation: SeriesTransforms.Operation, width: Int, height: Int) -> UltrasoundRegion {
        switch operation {
        case .flipHorizontally: mirroredLeftToRight(width: width)
        case .flipVertically: mirroredUpsideDown(height: height)
        case .rotate(.clockwise90): transposed.mirroredLeftToRight(width: height)
        case .rotate(.clockwise180): mirroredLeftToRight(width: width).mirroredUpsideDown(height: height)
        case .rotate(.clockwise270): transposed.mirroredUpsideDown(height: width)
        }
    }

    /// The region, of an image now `width` by `height`, as it was before
    /// `moves`, one after the other, moved the pixels: where the file has it.
    public func turnedBack(from moves: [SeriesTransforms.Operation], width: Int, height: Int) -> UltrasoundRegion {
        var region = self, width = width, height = height
        for move in moves.reversed() {
            region = region.turned(by: move.inverse, width: width, height: height)
            if move.swapsAxes { swap(&width, &height) }
        }
        return region
    }

    /// The reference pixel counts from the first column of the region, and a
    /// position is measured from its edge (`USRegion.physicalPosition`): that
    /// edge goes as far from the end of the region as it was from its start.
    /// The file can say anything here, so nothing traps on it.
    private func mirroredLeftToRight(width: Int) -> UltrasoundRegion {
        let last = Int32(truncatingIfNeeded: width) &- 1
        var region = self
        region.regionLocationMinX0 = last &- regionLocationMaxX1
        region.regionLocationMaxX1 = last &- regionLocationMinX0
        if isReferencePixelX0Present {
            region.referencePixelX0 = regionLocationMaxX1 &- regionLocationMinX0 &+ 1 &- referencePixelX0
        }
        region.physicalDeltaX = -physicalDeltaX
        return region
    }

    private func mirroredUpsideDown(height: Int) -> UltrasoundRegion {
        transposed.mirroredLeftToRight(width: height).transposed
    }
}

/// The regions of the images of a series, moved with their pixels. The frames
/// of a cine and the copies of an image share their region objects: each is
/// moved once, and what shared one shares the moved one, so that a calibration
/// still finds it once. The objects given are not changed: a copy of the image
/// in another window, whose pixels stay, keeps them.
public struct UltrasoundRegionTurn {
    private struct Key: Hashable {
        let region: ObjectIdentifier
        let width: Int, height: Int
    }

    private let operation: SeriesTransforms.Operation
    /// The region given stays with the one made of it: its identity is the key.
    private var turned: [Key: (given: USRegion, made: USRegion)] = [:]

    public init(_ operation: SeriesTransforms.Operation) {
        self.operation = operation
    }

    /// `regions` of an image that was `width` by `height` before the operation.
    public mutating func moved(_ regions: [USRegion], width: Int, height: Int) -> [USRegion] {
        regions.map { region in
            let key = Key(region: ObjectIdentifier(region), width: width, height: height)
            if let known = turned[key] { return known.made }
            let made = USRegion(region.values.turned(by: operation, width: width, height: height))
            turned[key] = (region, made)
            return made
        }
    }
}
