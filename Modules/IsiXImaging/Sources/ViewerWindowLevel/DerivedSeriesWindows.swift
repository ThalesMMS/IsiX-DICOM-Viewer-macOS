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

/// The windows of a viewer whose images were made from a series (a mask, a
/// map, a resampled volume). Its images point at the files of the series, whose
/// presentation state is of the values of the files: a mask's 0.5/1 kept there
/// opened the CT in black and white. So the viewer keeps its windows here, for
/// as long as it shows the images, and reads them back where a viewer of the
/// series reads the database: at its first drawing, for another image of a
/// series that keeps each image's own, for images made again of these.
///
/// A window is a width and a level as the database would hold them (the level
/// of the pixel values, which an inverted image keeps negated).
public final class DerivedSeriesWindows {

    public struct Window: Equatable, Sendable {
        public var width: Float
        public var storedLevel: Float

        public init(width: Float, storedLevel: Float) {
            self.width = width
            self.storedLevel = storedLevel
        }
    }

    /// The series the windows are of: those of another are not its.
    private weak var series: AnyObject?
    private var window: Window?
    private var imageWindows: [ObjectIdentifier: Window] = [:]

    public init() {}

    /// Whether a viewer's window goes with its series: the images are the
    /// series', or the same values cut in another plane, and none has other
    /// values than those of its file (inverted, normalized, made colour).
    public static func seriesKeepsWindow(postprocessed: Bool, onlyPlaneChanged: Bool, hasOtherValues: Bool) -> Bool {
        !hasOtherValues && (!postprocessed || onlyPlaneChanged)
    }

    /// Keeps `window` for the series.
    public func keep(_ window: Window, of series: AnyObject?) {
        follow(series)
        self.window = window
    }

    /// Keeps `window` as the image's own, or removes the one it has.
    public func keep(_ window: Window?, ofImage image: AnyObject?, in series: AnyObject?) {
        follow(series)
        if let image { imageWindows[ObjectIdentifier(image)] = window }
    }

    /// The image's own window, or else the series' unless `imageOnly`; nil when
    /// the viewer was given none, and shows the one the series has.
    public func window(ofImage image: AnyObject?, in series: AnyObject?, imageOnly: Bool) -> Window? {
        guard let series, series === self.series else { return nil }
        return image.flatMap { imageWindows[ObjectIdentifier($0)] } ?? (imageOnly ? nil : window)
    }

    /// The viewer is given the images of a file: nothing kept is of them.
    public func forget() {
        series = nil
        window = nil
        imageWindows = [:]
    }

    private func follow(_ series: AnyObject?) {
        guard series !== self.series else { return }
        forget()
        self.series = series
    }
}
