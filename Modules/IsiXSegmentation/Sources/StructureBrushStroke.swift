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

/// A single transient gesture on a CT slice. Coordinates come from the
/// viewer's inverse image transform, including pan, zoom, rotation and flips.
public struct StructureBrushStroke: Sendable {
    public static let diameter: CGFloat = 5
    private let image: CGRect
    private var points: [CGPoint]

    public init?(start: CGPoint, columns: Int, rows: Int) {
        guard (1...16_384).contains(columns), (1...16_384).contains(rows) else { return nil }
        image = CGRect(x: 0, y: 0, width: columns, height: rows)
        guard image.contains(start) else { return nil }
        points = [start]
    }

    /// Leaving the image invalidates the gesture. Clamping it would paint
    /// an unintended strip along the edge of the scan.
    public mutating func append(_ point: CGPoint) -> Bool {
        guard image.contains(point) else { return false }
        if points.last != point { points.append(point) }
        return true
    }

    /// Rasterize only the painted neighbourhood, connecting sparse drag
    /// events with a round stroke. A stationary click is a single dab.
    func prompt() -> CTStructureTrace.Prompt? {
        let path = CGMutablePath()
        path.addLines(between: points)
        let radius = Self.diameter / 2
        let dab = CGRect(x: points[0].x - radius, y: points[0].y - radius,
                         width: Self.diameter, height: Self.diameter)
        let bounds = path.boundingBoxOfPath.insetBy(dx: -radius, dy: -radius)
            .union(dab).integral.intersection(image)
        let width = Int(bounds.width), height = Int(bounds.height)
        guard width > 0, height > 0, width * height <= 16 * 1024 * 1024 else { return nil }
        var mask = [UInt8](repeating: 0, count: width * height)
        let rendered = mask.withUnsafeMutableBytes { data -> Bool in
            guard let context = CGContext(data: data.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.setShouldAntialias(false)
            // Image rows and the texture buffer start at the top. Quartz
            // starts at the bottom of the cropped bitmap.
            context.translateBy(x: -bounds.minX, y: bounds.maxY)
            context.scaleBy(x: 1, y: -1)
            context.setFillColor(gray: 1, alpha: 1)
            context.fillEllipse(in: dab)
            if points.count > 1 {
                context.setStrokeColor(gray: 1, alpha: 1)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.setLineWidth(Self.diameter)
                context.addPath(path)
                context.strokePath()
            }
            return true
        }
        guard rendered else { return nil }
        return .init(x: Int(bounds.minX), y: Int(bounds.minY), width: width, height: height, mask: mask)
    }
}
