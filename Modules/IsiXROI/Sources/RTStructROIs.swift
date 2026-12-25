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

/// Which ROIs of an image an RT structure set made before, when it is
/// converted again: the contours of one plane are added up by the volume of a
/// structure, never united, so a contour kept beside its repetition doubles it.
public enum RTStructROIs {
    /// The persistent identifier of the ROI a contour makes on an image, the
    /// same in each conversion: by it the ROI is found again after the user
    /// edited or renamed it. `contour` counts those of the structure `number`
    /// (ROI Number) in the file. nil when the structure set or the image has no
    /// SOP Instance UID, without which two of them would make the same one.
    public static func identifier(structureSet: String, number: String, contour: Int, image: String) -> UUID? {
        guard !structureSet.isEmpty, !image.isEmpty else { return nil }
        return ROIPersistentIdentifier.derived(from: "rtstruct:\(structureSet)/\(number)/\(contour)/\(image)")
    }

    /// What tells one contour from another when no identifier does.
    public struct Content: Equatable, Sendable {
        public enum Shape: Equatable, Sendable {
            /// An outline or, with one point, a point, in pixels of the image.
            case points([CGPoint])
            /// A brush: its place and size in the image, and its mask.
            case brush(x: Int, y: Int, width: Int, height: Int, mask: Data)
        }

        public let name: String
        public let shape: Shape

        public init(name: String, shape: Shape) {
            self.name = name
            self.shape = shape
        }

        /// The farthest apart, in pixels, two points of repeated contours are:
        /// what an archive in 32 bits and the tilt of a gantry change.
        static let tolerance: CGFloat = 0.01

        func isRepeated(by other: Content) -> Bool {
            guard name == other.name else { return false }
            guard case let .points(mine) = shape, case let .points(others) = other.shape else { return shape == other.shape }
            return mine.count == others.count && zip(mine, others).allSatisfy {
                abs($0.x - $1.x) <= Self.tolerance && abs($0.y - $1.y) <= Self.tolerance
            }
        }
    }

    /// A ROI an image has, or one the conversion makes on it. `contents` is
    /// empty for a ROI of another kind than a contour makes, and has both forms
    /// of a contour that can be an outline or a brush.
    public struct Entry: Sendable {
        public let identifier: UUID?
        public let contents: [Content]

        public init(identifier: UUID?, contents: [Content]) {
            self.identifier = identifier
            self.contents = contents
        }
    }

    /// The positions in `previous`, the ROIs of an image, of those the
    /// conversion does not make again: the user's.
    ///
    /// A ROI with the identifier of one of `generated` is replaced by it, edited
    /// or not. A copy pasted on the same image has that identifier too, and
    /// comes after its original: only as many as are made go. One with the
    /// content of a generated ROI is that contour, whatever its identifier:
    /// the conversion gave none before.
    public static func kept(of previous: [Entry], beside generated: [Entry]) -> [Int] {
        var replaced: [UUID: Int] = [:]
        for case let identifier? in generated.map(\.identifier) { replaced[identifier, default: 0] += 1 }
        let contents = Dictionary(grouping: generated.flatMap(\.contents), by: \.name)
        return previous.indices.filter { index in
            let entry = previous[index]
            if let identifier = entry.identifier, let left = replaced[identifier], left > 0 {
                replaced[identifier] = left - 1
                return false
            }
            return !entry.contents.contains { content in contents[content.name]?.contains(where: content.isRepeated(by:)) ?? false }
        }
    }
}
