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

// A ROI drawn click by click (an open or closed polygon, an angle) is still
// being drawn between two clicks, with no mouse button down, so the image can
// change under it: the wheel, the arrow keys, the slider, a synchronized
// viewer. Stopping the edition there would finish the ROI on the image it was
// started on. A reader looking for the image where a lesion is largest scrolls
// with the outline unfinished and finishes it there; so the ROI goes with the
// image shown and is finished on the image the click lands on, as long as its
// points, kept in the image's pixels, mean the same place on that image.

public extension ROIEditingSession {

    /// The ROI being drawn when the image changes.
    struct DrawnROI: Sendable, Equatable {
        public var mode: Int
        /// The ROI tool that draws it (ToolMode's raw value).
        public var type: Int
        /// Already the same ROI on every image of the series: the edition goes
        /// on there by itself.
        public var aliased: Bool
        /// A length through the volume, which belongs to every image.
        public var betweenSlices: Bool

        public init(mode: Int, type: Int, aliased: Bool = false, betweenSlices: Bool = false) {
            self.mode = mode
            self.type = type
            self.aliased = aliased
            self.betweenSlices = betweenSlices
        }
    }

    /// What decides whether a ROI's points, in pixels, mean the same place on
    /// two images: their matrix, their pixel spacing, their origin in the
    /// image's plane (in millimetres) and their orientation.
    struct ImageGrid: Sendable, Equatable {
        public var width: Int
        public var height: Int
        public var spacingX: Double
        public var spacingY: Double
        public var originX: Double
        public var originY: Double
        /// The first nine values of the image's orientation.
        public var orientation: [Double]

        public init(width: Int, height: Int, spacingX: Double, spacingY: Double,
                    originX: Double, originY: Double, orientation: [Double]) {
            self.width = width
            self.height = height
            self.spacingX = spacingX
            self.spacingY = spacingY
            self.originX = originX
            self.originY = originY
            self.orientation = orientation
        }

        /// A thousandth of a millimetre for the origin, a millionth of the
        /// spacing: the rounding of the values written in the files.
        public func samePixels(as other: ImageGrid) -> Bool {
            guard width == other.width, height == other.height,
                  orientation.count >= 9, other.orientation.count >= 9 else { return false }
            let spacing = max(abs(spacingX), abs(spacingY), 1) * 1e-6
            guard abs(spacingX - other.spacingX) <= spacing, abs(spacingY - other.spacingY) <= spacing,
                  abs(originX - other.originX) <= 1e-3, abs(originY - other.originY) <= 1e-3 else { return false }
            return ROIEditingSession.planesAreParallel(orientation, other.orientation)
        }
    }

    /// The ROI tools whose ROI is drawn click by click and stays drawn
    /// between the clicks: open polygon, closed polygon, angle, axis and
    /// Cobb's Angle, whose two lines are often on two images. A ROI drawn
    /// while the button is held (a pencil, a rectangle) ends with the drag,
    /// and the wheel does not change the image while a button is down.
    static let toolsDrawnClickByClick: Set<Int> = [10, 11, 12, 26, 27]

    /// Whether the ROI being drawn goes with the image shown, `from` the image
    /// it is drawn on `to` the next one, of the same series, instead of being
    /// finished where it was started.
    static func carriesDrawnROI(_ roi: DrawnROI, from: ImageGrid, to: ImageGrid, sameSeries: Bool) -> Bool {
        guard isDrawnBetweenClicks(roi), sameSeries else { return false }
        return from.samePixels(as: to)
    }

    /// Whether the ROI being drawn is still being drawn when the image it is
    /// on is shown again. A wheel event does that when it turns no image: the
    /// one that begins a trackpad gesture, a movement shorter than a step, the
    /// end of the series. Stopping the edition there would finish the ROI at
    /// the first touch of the trackpad, before it could go with any image.
    static func keepsDrawnROI(_ roi: DrawnROI) -> Bool {
        isDrawnBetweenClicks(roi)
    }

    private static func isDrawnBetweenClicks(_ roi: DrawnROI) -> Bool {
        roi.mode == ROISelection.drawing && toolsDrawnClickByClick.contains(roi.type) && !roi.aliased && !roi.betweenSlices
    }
}
