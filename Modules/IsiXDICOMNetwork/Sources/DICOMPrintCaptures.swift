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

/// A picture of the viewer as a film image has it: one gray byte a pixel, the
/// rows from the top without padding.
public struct DICOMPrintCapture: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let pixels: Data

    /// Nil when `pixels` are not those of a picture of that size.
    public init?(width: Int, height: Int, pixels: Data) {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

/// The pictures of the images of a print job, without and with annotations.
///
/// Each is as large as the view, and a job has as many as the series: they stay
/// in files of the job's folder, and are read one at a time.
public struct DICOMPrintCaptures: Sendable {
    public enum Failure: Error { case unreadable }

    private struct Size { let width: Int, height: Int }

    private let directory: URL
    /// Of each image, without and with annotations.
    private var sizes: [(plain: Size, annotated: Size)] = []

    /// `directory` is made, and holds nothing else.
    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
    }

    /// Whether an image added had color in the viewer, which its pictures lost.
    public private(set) var hadColor = false

    public var count: Int { sizes.count }

    /// Adds the pictures of the next image; `color` says it had color.
    public mutating func append(plain: DICOMPrintCapture, annotated: DICOMPrintCapture, color: Bool) throws {
        try write(plain, index: count, annotated: false)
        try write(annotated, index: count, annotated: true)
        hadColor = hadColor || color
        sizes.append((Size(width: plain.width, height: plain.height), Size(width: annotated.width, height: annotated.height)))
    }

    /// The picture of the image at `index`, read from its file.
    public func capture(at index: Int, annotated: Bool) throws -> DICOMPrintCapture {
        guard sizes.indices.contains(index) else { throw Failure.unreadable }
        let size = annotated ? sizes[index].annotated : sizes[index].plain
        let pixels = try (NSData(contentsOf: file(index, annotated))).decompressed(using: .lz4) as Data
        guard let capture = DICOMPrintCapture(width: size.width, height: size.height, pixels: pixels) else { throw Failure.unreadable }
        return capture
    }

    /// Removes the files, once the film images are written.
    public func removeFiles() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func file(_ index: Int, _ annotated: Bool) -> URL {
        directory.appendingPathComponent("\(index)-\(annotated ? "annotated" : "plain")")
    }

    /// Compressed: most of a view is often black.
    private func write(_ capture: DICOMPrintCapture, index: Int, annotated: Bool) throws {
        let compressed = try (capture.pixels as NSData).compressed(using: .lz4)
        try compressed.write(to: file(index, annotated))
    }
}
