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

/// What each frame of a multiframe NM object is. The object says it in vectors
/// with one value per frame (PS3.3 C.8.4.8): the number in the file tells
/// neither the detector that made a frame nor the slice it shows.
public struct NuclearMedicineFrames {
    private let dataset: DICOMAttributeSource
    /// The number of frames the object states; one when it states none, or a
    /// number that no object has.
    let count: Int

    init(_ dataset: DICOMAttributeSource) {
        self.dataset = dataset
        count = max(1, ParsedValue.number(dataset.attributeValue(forKey: "0028,0008")).flatMap { Int(exactly: $0) } ?? 1)
    }

    /// The item of the Detector Information Sequence, which has `items`, that
    /// describes `frame`, and how many frames before it are of the same
    /// detector: the one Detector Vector (0054,0020) names, the only one, or
    /// the one of the frame's own number when there are as many as frames. Nil
    /// when nothing tells which, or the vector is not valid.
    func detector(of frame: Int, among items: Int) -> (item: Int, framesBefore: Int)? {
        guard items > 1 else { return (0, frame) }
        guard (0..<count).contains(frame) else { return nil }
        guard states("0054,0020") else { return items == count ? (frame, 0) : nil }
        guard let detectors = vector("0054,0020", upTo: items) else { return nil }
        return (detectors[frame] - 1, detectors[..<frame].count(where: { $0 == detectors[frame] }))
    }

    /// The slice `frame` shows, counted from zero, by Slice Vector (0054,0080):
    /// in a gated reconstruction the slices come again for every phase of the
    /// cycle, and for every energy window of an object with several. Nil when
    /// the vector is absent or not valid.
    func slice(of frame: Int) -> Int? {
        let slices = ParsedValue.number(dataset.attributeValue(forKey: "0054,0081")).flatMap { Int(exactly: $0) } ?? count
        guard (0..<count).contains(frame), let numbers = vector("0054,0080", upTo: slices) else { return nil }
        return numbers[frame] - 1
    }

    /// The plane of each frame, as the viewer places it, for an object of
    /// several frames that says which slice each one shows; nil for any other.
    /// Frames of one slice in different phases have the same plane.
    public static func planes(of dataset: DICOMAttributeSource) -> [ImagePlaneGeometry]? {
        let frames = NuclearMedicineFrames(dataset)
        guard frames.count > 1, frames.slice(of: 0) != nil,
              case .items(let detectors) = dataset.sequence(named: "DetectorInformationSequence"), !detectors.isEmpty else { return nil }
        return try? (0..<frames.count).map { frame in
            var context = ImageAttributeReadingContext()
            context.frame = frame
            var reader = ImageAttributeReader(attributes: ImageAttributes(), context: context)
            try reader.readAcquisition(from: dataset)
            reader.readPlane(from: dataset)
            try reader.readDetectorGeometry(from: dataset)
            return reader.attributes.geometry
        }
    }

    private func states(_ key: String) -> Bool { !(dataset.attributeArray(forKey: key) ?? []).isEmpty }

    /// The vector stored under `key`, whose values count from one; nil unless
    /// it has one for each frame, all of them up to `limit`.
    private func vector(_ key: String, upTo limit: Int) -> [Int]? {
        let values = (dataset.attributeArray(forKey: key) ?? []).compactMap { ParsedValue.number($0).flatMap { Int(exactly: $0) } }
        return values.count == count && values.allSatisfy { $0 >= 1 && $0 <= limit } ? values : nil
    }
}
