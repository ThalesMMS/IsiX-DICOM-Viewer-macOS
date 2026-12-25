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

/// A series has one saved cut. A cine must match both its selected phase
/// and the source of that phase, even if another volume has the same size.
public struct VolumeScissorState {
    private let header: Data
    public let byteCount: Int

    public init?(phase: Int, phaseCount: Int, instance: String?, frame: Int, rgb: Bool,
                 width: Int, height: Int, depth: Int) {
        guard phase >= 0, phase < phaseCount, width > 0, height > 0, depth > 0,
              width <= Int.max / 4 / height / depth else { return nil }
        byteCount = width * height * depth * 4
        if phaseCount == 1 {
            // Original files contain the raw volume only.
            header = Data()
        } else {
            guard let instance, !instance.isEmpty else { return nil }
            var bytes = Data("IsiX-VR1 \(phase) \(phaseCount) \(width) \(height) \(depth) \(rgb) \(frame) \(instance)\n".utf8)
            // Never the size of an untagged volume, even for other dimensions.
            while bytes.count % 4 != 1 { bytes.append(0) }
            header = bytes
        }
    }

    public func save(_ volume: NSData, to url: URL) throws {
        guard volume.length >= byteCount else { throw CocoaError(.fileWriteUnknown) }
        if header.isEmpty {
            let bytes = NSData(bytesNoCopy: UnsafeMutableRawPointer(mutating: volume.bytes), length: byteCount, freeWhenDone: false)
            try bytes.write(to: url, options: .atomic)
        } else {
            var data = header
            data.append(volume.bytes.assumingMemoryBound(to: UInt8.self), count: byteCount)
            try data.write(to: url, options: .atomic)
        }
    }

    /// The caller must take its undo copy before replacing any voxel.
    public func load(from url: URL, into volume: UnsafeMutableRawBufferPointer, prepareUndo: () -> Bool) throws {
        let data = try Data(contentsOf: url)
        guard data.count - header.count == byteCount, data.starts(with: header),
              volume.count >= byteCount, prepareUndo() else { throw CocoaError(.fileReadCorruptFile) }
        _ = data.copyBytes(to: volume, from: header.count..<data.count)
    }
}
