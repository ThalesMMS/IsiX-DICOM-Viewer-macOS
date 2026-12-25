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

/// The corrections of one plane of a mask that are not applied yet, each of
/// which can be undone, down to the original plane. A step keeps only the
/// bytes it changed, at most thirteen voxels of a brush, so that no step has
/// to be let go: a plane of a large mask is several megabytes.
public struct PlaneEditHistory: Sendable {
    /// The bytes a step changed, as they were before it.
    private struct Step {
        var offsets: [Int]
        var bytes: [UInt8]
    }

    private var steps: [Step] = []
    /// The plane as corrected; nil when no correction is left, and the plane
    /// is the original one.
    public private(set) var current: Data?

    public init() {}

    /// Takes the plane `next` that a correction made of `plane`, the current
    /// one or the original. False, and nothing to undo, when nothing changed.
    public mutating func record(_ next: Data, from plane: Data) -> Bool {
        guard next.count == plane.count else { return false }
        var step = Step(offsets: [], bytes: [])
        next.withUnsafeBytes { new in
            plane.withUnsafeBytes { old in
                guard let newBase = new.baseAddress, let oldBase = old.baseAddress else { return }
                // Almost all of the plane is the same: compared by blocks.
                for start in stride(from: 0, to: new.count, by: 4096) {
                    let end = min(start + 4096, new.count)
                    guard memcmp(newBase + start, oldBase + start, end - start) != 0 else { continue }
                    for offset in start..<end where new[offset] != old[offset] {
                        step.offsets.append(offset)
                        step.bytes.append(old[offset])
                    }
                }
            }
        }
        guard !step.offsets.isEmpty else { return false }
        steps.append(step)
        current = next
        return true
    }

    /// Takes back the last correction, if there is one.
    public mutating func undo() {
        guard let step = steps.popLast(), !steps.isEmpty, var plane = current else {
            current = nil
            return
        }
        plane.withUnsafeMutableBytes { bytes in
            for (offset, byte) in zip(step.offsets, step.bytes) { bytes[offset] = byte }
        }
        current = plane
    }
}
