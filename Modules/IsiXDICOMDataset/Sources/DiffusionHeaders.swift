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
import IsiXImaging

/// The headers one command reads the b-values of its images from. The frames
/// of an enhanced file have theirs in the functional groups, after the groups
/// a file of one image is read up to, and they all share one header: it is
/// read once and kept for the others, one that cannot be read included.
public final class DiffusionHeaders {
    private var multiFrame: [String: DCMObject?] = [:]

    public init() {}

    /// The header of the file at `path`, up to the last group a b-value may be
    /// in; nil when it cannot be read.
    public func header(of path: String, hasFrames: Bool) -> DCMObject? {
        guard hasFrames else { return DCMObject.object(contentsOfFile: path, decodingPixelData: false, lastGroup: 0x2001) }
        if let known = multiFrame[path] { return known }
        let header = DCMObject.object(contentsOfFile: path, decodingPixelData: false, lastGroup: 0x5200)
        multiFrame.updateValue(header, forKey: path)
        return header
    }

    /// The b-value of image `frame`, from 0, of the file `header` is of. The
    /// diffusion of the frame takes precedence over the one all frames share,
    /// and that one over the file's own tags.
    public static func bValue(of header: DCMObject, frame: Int) -> Double? {
        for (name, index) in [("PerFrameFunctionalGroupsSequence", frame), ("SharedFunctionalGroupsSequence", 0)] {
            guard let groups = header.sequenceItems(withName: name) as? [DCMObject], groups.indices.contains(index),
                  let diffusion = groups[index].sequenceItems(withName: "MRDiffusionSequence") as? [DCMObject],
                  let item = diffusion.first else { continue }
            return BValueSplit.bValue(BValueSplit.tags.map { item.attributeValue(forKey: $0) })
        }
        return BValueSplit.bValue(BValueSplit.tags.map { header.attributeValue(forKey: $0) })
    }
}
