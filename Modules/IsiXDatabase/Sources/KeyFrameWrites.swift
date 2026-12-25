//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Synchronization

/// The key frames waiting to be written in DICOM files, in Frame of Interest
/// Description (0028,6022): for each file, all the frames the database marked
/// when it was last asked.
///
/// The marks are made on the thread of the database and written on threads of
/// their own, one at a time, in an order nobody promises. So a mark leaves the
/// whole list here, over the one that waited, and a write takes the list only
/// once its turn came: whichever thread comes last, the last list written is
/// the last one asked. A thread that finds none was served by another.
public final class KeyFrameWrites: Sendable {
    /// Those of the process: a file is written by one thread at a time
    /// whichever database marked it.
    public static let shared = KeyFrameWrites()

    private let waiting = Mutex<[String: [Int]]>([:])

    public init() {}

    /// Has `frames`, counted from 0, all the key frames of the file at `path`,
    /// written at the next turn.
    public func ask(_ frames: [Int], forFileAt path: String) {
        waiting.withLock { $0[path] = frames }
    }

    /// The frames to write now in the file at `path`, which no longer wait;
    /// nil when there is nothing to write.
    public func take(forFileAt path: String) -> [Int]? {
        waiting.withLock { $0.removeValue(forKey: path) }
    }

    /// The value of the attribute for `frames`: each once, in order; nil for
    /// none, which takes the attribute out of the file.
    public static func value(of frames: [Int]) -> String? {
        frames.isEmpty ? nil : Set(frames).sorted().map(String.init).joined(separator: "\\")
    }
}
