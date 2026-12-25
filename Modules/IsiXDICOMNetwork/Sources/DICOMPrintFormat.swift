//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// One of the film formats the print window offers: so many rows and columns
/// of images on a film. `tag` is the number the printer's settings keep it by.
public struct DICOMPrintFormat: Sendable, Equatable {
    public let tag: Int
    public let rows: Int32
    public let columns: Int32

    public init(tag: Int, rows: Int32, columns: Int32) {
        self.tag = tag
        self.rows = rows
        self.columns = columns
    }

    /// The images a film holds.
    public var images: Int32 { rows * columns }

    /// The films `imageCount` images take, one at the least.
    public func filmCount(for imageCount: Int32) -> Int32 {
        guard images > 0 else { return 1 }
        return 1 + max(0, imageCount - 1) / images
    }

    /// The format the automatic choice gives `imageCount` images: the first of
    /// `offered` that holds them all, or the last when none does. Two images
    /// divide the longer side of the film, so that each is as large as it can
    /// be: one above the other in portrait, side by side in landscape.
    public static func automatic(for imageCount: Int32, among offered: [DICOMPrintFormat], landscape: Bool) -> DICOMPrintFormat? {
        guard let holding = offered.first(where: { $0.images >= imageCount }) ?? offered.last else { return nil }
        guard holding.images == 2 else { return holding }
        return offered.first { $0.images == 2 && ($0.columns == 2) == landscape } ?? holding
    }
}
