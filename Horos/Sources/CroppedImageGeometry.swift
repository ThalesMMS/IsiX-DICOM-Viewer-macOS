//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// Where a cropped image sits, once it is no longer the whole image.
///
/// Cutting a rectangle out of an image and leaving Image Position (Patient)
/// alone puts the crop where the original was - so every measurement, every
/// reformat and every fusion against it is out by the offset of the corner. The
/// position of the new first pixel is the old position plus the two in-plane
/// directions, each travelled by the number of pixels dropped times the spacing
/// along it.
///
/// DICOM's names for those are worth stating, because getting them the wrong way
/// round is the usual mistake and the result still looks plausible:
/// Image Orientation (Patient) is the direction of increasing **column** index
/// first and of increasing **row** index second, while Pixel Spacing is the
/// distance between **rows** first and between **columns** second.
@objc(HorosCroppedImageGeometry)
public final class CroppedImageGeometry: NSObject {
    /// The Image Position (Patient) of a crop whose first pixel is the original's
    /// pixel at (`column`, `row`). Returns nil when the geometry it was given is
    /// not one it can use.
    @objc(positionForPosition:orientation:spacing:column:row:)
    public static func position(position: [NSNumber], orientation: [NSNumber],
                                spacing: [NSNumber], column: Int, row: Int) -> [NSNumber]? {
        guard position.count == 3, orientation.count == 6, spacing.count == 2 else { return nil }
        let origin = position.map { $0.doubleValue }
        let along = orientation.map { $0.doubleValue }
        let betweenRows = spacing[0].doubleValue          // vertical, along the row direction
        let betweenColumns = spacing[1].doubleValue       // horizontal, along the column direction
        guard betweenRows.isFinite, betweenColumns.isFinite,
              along.allSatisfy({ $0.isFinite }), origin.allSatisfy({ $0.isFinite })
        else { return nil }

        let columnDirection = Array(along[0 ..< 3])       // increasing column index
        let rowDirection = Array(along[3 ..< 6])          // increasing row index
        let moved = (0 ..< 3).map { axis in
            origin[axis]
                + columnDirection[axis] * Double(column) * betweenColumns
                + rowDirection[axis] * Double(row) * betweenRows
        }
        return moved.map { NSNumber(value: $0) }
    }

    /// A rectangle brought inside an image of this size, as (column, row, width,
    /// height). Empty when nothing of it is inside.
    @objc(rectangleInsideColumns:rows:column:row:width:height:)
    public static func rectangleInside(columns: Int, rows: Int,
                                       column: Int, row: Int,
                                       width: Int, height: Int) -> [NSNumber] {
        let left = max(0, min(column, columns))
        let top = max(0, min(row, rows))
        let right = max(left, min(column + max(width, 0), columns))
        let bottom = max(top, min(row + max(height, 0), rows))
        return [left, top, right - left, bottom - top].map { NSNumber(value: $0) }
    }

    /// The samples of the rectangle in every frame of native pixel data, in the
    /// arrangement the data has: `samples` values together for each pixel, or a
    /// whole plane of the frame for each of them (Planar Configuration 1). The
    /// rectangle lies inside the image. Nil when the data has not one frame.
    static func samples(_ pixels: UnsafeRawBufferPointer, columns: Int, rows: Int, bytesPerSample: Int,
                        samples: Int, planar: Bool, rectangle: CropRectangle) -> Data? {
        let planes = planar ? samples : 1, step = planar ? bytesPerSample : bytesPerSample * samples
        let plane = rows * columns * step, frames = plane > 0 ? pixels.count / (plane * planes) : 0
        guard frames > 0, let input = pixels.baseAddress else { return nil }
        let length = rectangle.width * step
        var cropped = Data(capacity: frames * planes * rectangle.height * length)
        for index in 0 ..< frames * planes {
            for row in rectangle.row ..< rectangle.row + rectangle.height {
                let start = index * plane + (row * columns + rectangle.column) * step
                cropped.append((input + start).assumingMemoryBound(to: UInt8.self), count: length)
            }
        }
        return cropped
    }
}

/// A rectangle inside an image, in pixels.
struct CropRectangle: Equatable {
    let column: Int, row: Int, width: Int, height: Int
}

/// Where a calibrated region of an ultrasound image lies: its first and last
/// pixels in the image, and its reference pixel, counted from its first one.
struct CroppedUltrasoundRegion: Equatable {
    var minX: Int, minY: Int, maxX: Int, maxY: Int
    var referenceX: Int?, referenceY: Int?

    /// The region in the crop, or nil when nothing of it is in the rectangle.
    /// The reference pixel moves only when the crop trims the region's first
    /// column or row, by what it trims, and may then lie before it.
    func cropped(to rectangle: CropRectangle) -> CroppedUltrasoundRegion? {
        var region = self
        region.minX = max(minX - rectangle.column, 0)
        region.minY = max(minY - rectangle.row, 0)
        region.maxX = min(maxX - rectangle.column, rectangle.width - 1)
        region.maxY = min(maxY - rectangle.row, rectangle.height - 1)
        guard region.minX <= region.maxX, region.minY <= region.maxY else { return nil }
        region.referenceX = referenceX.map { $0 - (region.minX - (minX - rectangle.column)) }
        region.referenceY = referenceY.map { $0 - (region.minY - (minY - rectangle.row)) }
        return region
    }
}
