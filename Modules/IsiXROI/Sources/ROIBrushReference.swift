//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation

/// The mask of a brush as it was last edited, and the pixels it was edited on.
///
/// A mask has whole pixels only: each time its image takes another pixel size
/// or origin, its corner is rounded and its bytes are resampled. Made from the
/// one before, each mask kept those errors and added its own: a plane dragged
/// slowly left the brush behind, by less than half a pixel at a time, and one
/// zoomed in steps made it grow or shrink. Every mask that follows the image is
/// made from the edited one instead, in one step, so that the errors of one
/// step are all it has, and the first image gives the first mask back.
public struct ROIBrushReference {

    /// The pixels of an image: their size, in mm, and its origin, the centre
    /// of the first one or, without `centres`, its corner.
    public struct Grid: Equatable {
        public var spacing: CGSize
        public var origin: CGPoint
        public var centres: Bool

        public init(spacing: CGSize, origin: CGPoint, centres: Bool) {
            self.spacing = spacing
            self.origin = origin
            self.centres = centres
        }
    }

    /// A mask's bytes and corner, held here, and the pixels they are.
    private struct Placed: Equatable {
        var bytes: [UInt8]
        var width: Int32, height: Int32, upLeftX: Int32, upLeftY: Int32
        var grid: Grid

        init?(_ mask: ROIBrushMask, on grid: Grid) {
            guard let buffer = mask.buffer, mask.width > 0, mask.height > 0 else { return nil }
            bytes = [UInt8](UnsafeBufferPointer(start: buffer, count: Int(mask.width) * Int(mask.height)))
            width = mask.width
            height = mask.height
            upLeftX = mask.upLeftX
            upLeftY = mask.upLeftY
            self.grid = grid
        }

        func holds(_ mask: ROIBrushMask) -> Bool {
            guard let buffer = mask.buffer, mask.width == width, mask.height == height, mask.upLeftX == upLeftX,
                  mask.upLeftY == upLeftY else { return false }
            return bytes.withUnsafeBytes { memcmp($0.baseAddress!, buffer, $0.count) == 0 }
        }
    }

    private var edited: Placed
    /// The last mask made from `edited`: the brush's, unless it changed since.
    private var shown: Placed

    /// `mask`, on `grid`, is the edited one; nil for a mask without pixels.
    public init?(_ mask: ROIBrushMask, on grid: Grid) {
        guard let placed = Placed(mask, on: grid) else { return nil }
        edited = placed
        shown = placed
    }

    /// Whether the brush still has the mask last made from this one. Painted,
    /// erased, filtered, merged or moved since, by the app or by a plugin that
    /// writes its fields, it is another edited mask.
    public func made(_ mask: ROIBrushMask, on grid: Grid) -> Bool {
        return shown.grid == grid && shown.holds(mask)
    }

    /// The brush now has `mask`, which is the last one made without some of
    /// its empty borders: no edit.
    public mutating func trimmed(to mask: ROIBrushMask) {
        guard let placed = Placed(mask, on: shown.grid) else { return }
        shown = placed
    }

    /// The origins move by `offset`, in mm: the image is counted from another
    /// place, and the brush stays over the same pixels.
    public mutating func moveOrigin(by offset: CGPoint) {
        for part in [\ROIBrushReference.edited, \ROIBrushReference.shown] {
            self[keyPath: part].grid.origin.x += offset.x
            self[keyPath: part].grid.origin.y += offset.y
        }
    }

    /// The edited mask on the pixels of `grid`, its bytes allocated with
    /// malloc for the brush to own; nil without memory for them. It keeps its
    /// place in the patient but for the rounding to whole pixels, done once,
    /// after translating and scaling its upper left corner together.
    public mutating func mask(on grid: Grid) -> ROIBrushMask? {
        let ratioX = Double(edited.grid.spacing.width / grid.spacing.width)
        let ratioY = Double(edited.grid.spacing.height / grid.spacing.height)
        let offset = ROIPlanarGeometry.translation(from: edited.grid.origin, spacing: edited.grid.spacing, to: grid.origin,
                                                   newSpacing: grid.spacing, centres: grid.centres)
        var mask = ROIBrushMask()
        mask.width = max(1, ROIBrushMask.int32((Double(edited.width) * ratioX).rounded()))
        mask.height = max(1, ROIBrushMask.int32((Double(edited.height) * ratioY).rounded()))
        if mask.width == edited.width, mask.height == edited.height {
            mask.buffer = malloc(edited.bytes.count)?.assumingMemoryBound(to: UInt8.self)
            mask.buffer?.update(from: edited.bytes, count: edited.bytes.count)
        } else {
            mask.buffer = edited.bytes.withUnsafeMutableBufferPointer {
                ROIBrushMask.rescaled($0.baseAddress, width: edited.width, height: edited.height, to: mask.width, mask.height)
            }
        }
        mask.upLeftX = ROIBrushMask.int32(((Double(edited.upLeftX) + offset.x) * ratioX).rounded(.toNearestOrEven))
        mask.upLeftY = ROIBrushMask.int32(((Double(edited.upLeftY) + offset.y) * ratioY).rounded(.toNearestOrEven))
        mask.downRightX = mask.upLeftX &+ mask.width
        mask.downRightY = mask.upLeftY &+ mask.height
        guard let placed = Placed(mask, on: grid) else { return nil }
        shown = placed
        return mask
    }
}
