//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The image a ROI of an XML file goes on. The file numbers the images as
/// the viewer shows them: the order of the viewer's lists is turned round when
/// a descending stack is prepared for a 3D view, and an index in them written
/// before that is of the opposite image after it. It also names the image, so
/// that a file of another series is not placed by the number alone.
public enum ROIXMLPlacement {

    /// The keys of an entry that say its image.
    public static let sliceKey = "Slice", instanceKey = "SOPInstanceUID", frameKey = "Frame"

    /// An image by what its file says of it.
    public struct Image: Sendable, Equatable {
        public var sopInstanceUID: String
        public var frame: Int

        public init(sopInstanceUID: String, frame: Int) {
            self.sopInstanceUID = sopInstanceUID
            self.frame = frame
        }
    }

    public enum Destination: Sendable, Equatable {
        /// The entry says no image: the one shown.
        case shown
        case image(movie: Int, index: Int)
        /// The entry names an image the viewer does not have.
        case missing
    }

    /// The number, from 1, the viewer shows for the image at `index` of its
    /// `count` images: from the other end when the stack is `flipped`.
    public static func number(ofIndex index: Int, count: Int, flipped: Bool) -> Int {
        flipped ? count - index : index + 1
    }

    /// The index of the image shown as `number`, the first or the last for a
    /// number past them; nil without images.
    public static func index(ofNumber number: Int, count: Int, flipped: Bool) -> Int? {
        guard count > 0 else { return nil }
        let shown = min(max(number, 1), count)
        return flipped ? count - shown : shown - 1
    }

    /// Where an entry with this `number` and `image` goes, among the images
    /// of each time point (`movies`, nil for one that is not known by a file),
    /// `movie` being the one shown. The number alone places an entry without
    /// an image, as the files written before the images were named have it.
    /// It also chooses among images that share a name, those made from one.
    public static func destination(number: Int?, image: Image?, movies: [[Image?]], movie: Int, flipped: Bool) -> Destination {
        let shown = movies.indices.contains(movie) ? movies[movie] : []
        let numbered = number.flatMap { index(ofNumber: $0, count: shown.count, flipped: flipped) }
        guard let image else { return numbered.map { .image(movie: movie, index: $0) } ?? .shown }

        if let numbered, shown[numbered] == image { return .image(movie: movie, index: numbered) }
        for each in [movie] + movies.indices.filter({ $0 != movie }) where movies.indices.contains(each) {
            if let numbered, movies[each].indices.contains(numbered), movies[each][numbered] == image {
                return .image(movie: each, index: numbered)
            }
            if let found = movies[each].firstIndex(of: image) { return .image(movie: each, index: found) }
        }
        return .missing
    }
}
