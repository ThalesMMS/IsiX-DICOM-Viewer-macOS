//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXImaging

/// The picture of an image as it leaves the app: exported, dragged to another
/// application, put in a report or shown by the web portal.
extension DCMPix {
    /// The picture (-image) in the proportions the viewer draws it in: an
    /// image whose rows and columns are not equally far apart is resampled to
    /// square pixels (SquarePixels), in its own colour space. Any other is the
    /// one -image answers. -image itself stays one pixel for each of the
    /// file: plugins read it, the print has the ratio apart, and a WADO answer
    /// promises the pixels of the file.
    @nonobjc final func deliveredImage() -> NSImage? {
        guard let picture = image() else { return nil }
        guard let from = picture.representations.first as? NSBitmapImageRep, let source = from.bitmapData, from.bitsPerSample == 8,
              !from.isPlanar, from.bitsPerPixel == from.samplesPerPixel * 8 else { return picture }
        let size = SquarePixels.size(width: from.pixelsWide, height: from.pixelsHigh, pixelRatio: pixelRatio)
        guard size != (from.pixelsWide, from.pixelsHigh),
              let to = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size.width, pixelsHigh: size.height, bitsPerSample: 8,
                                        samplesPerPixel: from.samplesPerPixel, hasAlpha: false, isPlanar: false,
                                        colorSpaceName: from.colorSpaceName, bytesPerRow: size.width * from.samplesPerPixel,
                                        bitsPerPixel: from.bitsPerPixel), let square = to.bitmapData,
              SquarePixels.resample(source, width: from.pixelsWide, height: from.pixelsHigh, rowBytes: from.bytesPerRow,
                                    samplesPerPixel: from.samplesPerPixel, into: square, size: size) else { return picture }
        let delivered = NSImage()
        delivered.addRepresentation(to)
        return delivered
    }

    /// The size of the picture -deliveredImage answers for an image of `size`
    /// pixels, each `pixelRatio` times as high as it is wide.
    @nonobjc static func deliveredSize(_ size: NSSize, pixelRatio: Double) -> NSSize {
        let square = SquarePixels.size(width: Int(size.width), height: Int(size.height), pixelRatio: pixelRatio)
        return NSSize(width: square.width, height: square.height)
    }
}
