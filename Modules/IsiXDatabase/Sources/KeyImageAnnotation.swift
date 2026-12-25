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

/// Which images of a study an entry of its annotations SR marks.
///
/// The SR names an image by its SOP Instance UID. Each frame of a multiframe
/// object is an image of its own in the database, all of one UID, so the entry
/// of such an image also names its frame. An entry written before that names
/// the object alone: which frame the user chose is not known, and it marks
/// none. Earlier versions ignore the frame.
public enum KeyImageAnnotation {

    /// The key of an entry's frame, counted from 0 as in the database.
    public static let frameKey = "frameID"

    /// An image of the database.
    public struct Row: Sendable, Equatable {
        /// The frame an entry names for the image; nil for the image of an
        /// object of a single frame, which its UID tells alone.
        public let frame: Int?

        /// `numberOfFrames` is the object's. A frame after the first is of a
        /// multiframe object whatever the number says.
        public init(frameID: NSNumber?, numberOfFrames: NSNumber?) {
            let frameID = frameID?.intValue ?? 0
            frame = (numberOfFrames?.intValue ?? 1) > 1 || frameID > 0 ? frameID : nil
        }
    }

    /// The images of a study by what an entry names, made once for all the
    /// entries: a study has as many as it has key images, and looking through
    /// every image for each took seconds with some hundred of them.
    public struct Index<Image, Series: Equatable> {
        private struct Object {
            var images: [Int: [(image: Image, series: Series)]] = [:]
            var isMultiframe = false
        }

        private var objects: [Data: Object] = [:]

        public init() {}

        /// Adds an image of `series`; one without a UID is named by no entry.
        public mutating func add(_ image: Image, uid: Data?, row: Row, of series: Series) {
            guard let key = Self.key(uid) else { return }
            objects[key, default: Object()].images[row.frame ?? 0, default: []].append((image, series))
            if row.frame != nil { objects[key]?.isMultiframe = true }
        }

        /// The images the entry of `frame` of the object `uid` marks. The same
        /// image can be in two series of the study: the one in `series`, which
        /// the entry is listed under, is meant, and when none is there any
        /// more, as after a merge, all of them are.
        public func images(uid: Data?, frame: Int?, listedIn series: Series?) -> [Image] {
            guard let key = Self.key(uid), let object = objects[key], frame != nil || !object.isMultiframe else { return [] }
            let matching = object.images[frame ?? 0] ?? []
            let listed = matching.filter { $0.series == series }
            return (listed.isEmpty ? matching : listed).map(\.image)
        }

        /// A compressed UID may be stored with a zero byte after it.
        private static func key(_ uid: Data?) -> Data? {
            guard let uid, !uid.isEmpty else { return nil }
            return uid.last == 0 ? Data(uid.dropLast()) : uid
        }
    }
}
