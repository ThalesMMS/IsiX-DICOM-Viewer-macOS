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

/// An overlay plane's bitmap, placed on the image: one byte a pixel, non-zero
/// where the overlay is set, `origin` the image pixel of its first one.
public struct OverlayBitmap {
    public let pixels: UnsafePointer<UInt8>
    public let rows: Int32
    public let columns: Int32
    public let originX: Int32
    public let originY: Int32

    public init(pixels: UnsafePointer<UInt8>, rows: Int32, columns: Int32, originX: Int32, originY: Int32) {
        self.pixels = pixels
        self.rows = rows
        self.columns = columns
        self.originX = originX
        self.originY = originY
    }

    /// Every image pixel the overlay sets, inside an image of this size.
    func forEachSetPixel(width: Int, height: Int, _ body: (Int) -> Void) {
        var y: Int32 = 0
        while y < rows {
            var x: Int32 = 0
            while x < columns {
                if pixels[Int(y &* columns &+ x)] != 0 {
                    let column = Int(x &+ originX), row = Int(y &+ originY)
                    if column >= 0 && column < width && row >= 0 && row < height {
                        body(row &* width &+ column)
                    }
                }
                x &+= 1
            }
            y &+= 1
        }
    }
}

/// The DICOM overlays of an image, laid over its picture: one byte a pixel of
/// the image, rows from the top, 1 where a plane is set.
///
/// The image's own samples never hold them. A stroke written there was measured
/// as tissue by whatever read the image - a ROI, the value under the cursor,
/// the range of the series, a volume rendering - and could only be taken off by
/// reading the file again. Whoever shows the image lays them over what it
/// shows: the renderer as a layer, a picture or an export of the image in its copy.
public struct OverlayLayer: Sendable {
    /// The one label of the layer; 0 is no overlay.
    public static let label: UInt8 = 1

    public let width: Int
    public let height: Int
    public let labels: Data
    /// Names the bytes: another layer never has the same.
    public let key: String

    private init(width: Int, height: Int, labels: Data) {
        (self.width, self.height, self.labels, key) = (width, height, labels, UUID().uuidString)
    }

    /// The layer of `overlays` on an image of this size; nil when they set
    /// none of its pixels.
    public init?(_ overlays: [OverlayBitmap], width: Int, height: Int) {
        guard !overlays.isEmpty, width > 0, height > 0 else { return nil }
        var labels = Data(count: width * height), isEmpty = true
        labels.withUnsafeMutableBytes { bytes in
            for overlay in overlays {
                overlay.forEachSetPixel(width: width, height: height) { pixel in
                    bytes[pixel] = Self.label
                    isEmpty = false
                }
            }
        }
        if isEmpty { return nil }
        self.init(width: width, height: height, labels: labels)
    }

    /// The layers of several images over one picture they are drawn in, each
    /// placed by the transform from the pixels of its own image, corner to
    /// corner, to those of the picture; nil when they set none of its pixels.
    /// A layer drawn smaller loses no stroke, and one drawn larger or turned
    /// has no gap: a pixel is set when its centre lies in one that is, or when
    /// the centre of one that is lies in it.
    public init?(placing layers: [(layer: OverlayLayer?, placement: CGAffineTransform)], width: Int, height: Int) {
        guard width > 0, height > 0 else { return nil }
        var labels = Data(count: width * height), isEmpty = true
        labels.withUnsafeMutableBytes { bytes in
            for (layer, placement) in layers {
                let determinant = placement.a * placement.d - placement.b * placement.c
                guard let layer, determinant.isFinite, determinant != 0, placement.tx.isFinite, placement.ty.isFinite else { continue }
                var reached = CGRect.null
                layer.forEachSetPixel { pixel in
                    let own = CGRect(x: pixel % layer.width, y: pixel / layer.width, width: 1, height: 1)
                    reached = reached.union(own.applying(placement))
                    let centre = CGPoint(x: own.midX, y: own.midY).applying(placement)
                    guard centre.x >= 0, centre.y >= 0, centre.x < CGFloat(width), centre.y < CGFloat(height) else { return }
                    bytes[Int(centre.y) * width + Int(centre.x)] = Self.label
                    isEmpty = false
                }
                reached = reached.intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
                guard !reached.isEmpty else { continue }
                let back = placement.inverted()
                layer.labels.withUnsafeBytes { own in
                    for y in Int(reached.minY)..<Int(reached.maxY) {
                        for x in Int(reached.minX)..<Int(reached.maxX) {
                            let from = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5).applying(back)
                            guard from.x >= 0, from.y >= 0, from.x < CGFloat(layer.width), from.y < CGFloat(layer.height),
                                  own[Int(from.y) * layer.width + Int(from.x)] != 0 else { continue }
                            bytes[y * width + x] = Self.label
                            isEmpty = false
                        }
                    }
                }
            }
        }
        if isEmpty { return nil }
        self.init(width: width, height: height, labels: labels)
    }

    private func forEachSetPixel(_ body: (Int) -> Void) {
        labels.withUnsafeBytes { bytes in
            for pixel in bytes.indices where bytes[pixel] != 0 { body(pixel) }
        }
    }

    // MARK: The layer over what is shown

    /// The colours of the labels, RGBA, 256 of them: an overlay takes the
    /// colour the picture gives its brightest value.
    public static func palette(red: UInt8, green: UInt8, blue: UInt8) -> Data {
        var palette = Data(count: 1024)
        palette.replaceSubrange(Int(label) * 4 ..< Int(label) * 4 + 4, with: [red, green, blue, 255])
        return palette
    }

    /// Paints the layer white in a picture of the image, 8 bits a sample, rows
    /// without padding.
    public func paint(_ picture: UnsafeMutablePointer<UInt8>, samplesPerPixel: Int) {
        forEachSetPixel { pixel in
            for sample in 0..<samplesPerPixel { picture[pixel * samplesPerPixel + sample] = 0xFF }
        }
    }

    /// Writes the layer in a copy of the image's samples that leaves the app as
    /// grey values: at the value its window shows white and no sample passes,
    /// the lowest one for an image shown inverted (MONOCHROME1). Whatever the
    /// samples are - rescaled, the output of a VOI LUT, SUV - it is in their scale.
    public func write(into samples: UnsafeMutablePointer<Float>, level: Float, window: Float, inverted: Bool) {
        let half = abs(window) / 2
        var white = inverted ? level - half : level + half
        for pixel in 0..<width * height where samples[pixel].isFinite {
            white = inverted ? min(white, samples[pixel]) : max(white, samples[pixel])
        }
        guard white.isFinite else { return }
        forEachSetPixel { samples[$0] = white }
    }

    // MARK: The layer after the image's pixels were moved

    /// The layer over the image flipped or turned by `operation`.
    public func turned(by operation: SeriesTransforms.Operation) -> OverlayLayer {
        let mapping = operation.mapping(width: width, height: height)
        let outWidth = operation.swapsAxes ? height : width, outHeight = operation.swapsAxes ? width : height
        var turned = Data(count: labels.count)
        forEachSetPixel { pixel in
            let centre = CGPoint(x: Double(pixel % width) + 0.5, y: Double(pixel / width) + 0.5).applying(mapping)
            turned[Int(centre.y) * outWidth + Int(centre.x)] = Self.label
        }
        return OverlayLayer(width: outWidth, height: outHeight, labels: turned)
    }

    /// The layer over the image whose content was moved `x` columns and `y`
    /// rows; what leaves the image is cut.
    public func moved(x: Int, y: Int) -> OverlayLayer {
        guard x != 0 || y != 0 else { return self }
        var moved = Data(count: labels.count)
        forEachSetPixel { pixel in
            let column = pixel % width + x, row = pixel / width + y
            if (0..<width).contains(column), (0..<height).contains(row) { moved[row * width + column] = Self.label }
        }
        return OverlayLayer(width: width, height: height, labels: moved)
    }
}
