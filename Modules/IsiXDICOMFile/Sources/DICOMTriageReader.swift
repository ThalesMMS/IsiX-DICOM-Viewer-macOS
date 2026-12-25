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

/// One pass over a Part 10 file. A mapped page can become unavailable while
/// reading it and raise SIGBUS. Keep a small, owned window for adjacent tags
/// and seek past large values and pixel fragments.
public final class DICOMTriageReader {
    private let handle: FileHandle
    public let count: Int
    public private(set) var readFailed = false
    private var window = Data()
    private var start = 0

    public init?(path: String) {
        guard let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)),
              let length = try? file.seekToEnd(), let count = Int(exactly: length) else { return nil }
        self.handle = file
        self.count = count
    }

    public var hasPreamble: Bool {
        count >= 132 && (try? bytes(at: 128, count: 4)) == Data("DICM".utf8)
    }

    /// A truncation can invalidate pixel lengths even when every tag fit
    /// in the first window. Check the same open file before accepting it.
    public var sizeUnchanged: Bool {
        if (try? handle.seekToEnd()) != UInt64(count) { readFailed = true }
        return !readFailed
    }

    /// Return exactly the requested bytes, indexed from zero. A short read
    /// invalidates this pass just like an I/O error.
    public func bytes(at offset: Int, count length: Int) throws -> Data {
        guard !readFailed, offset >= 0, length >= 0, length <= count - offset else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if length == 0 { return Data() }
        if offset < start || offset + length > start + window.count {
            let requested = min(count - offset, max(4096, length))
            do {
                try handle.seek(toOffset: UInt64(offset))
                guard let bytes = try handle.read(upToCount: requested), bytes.count == requested else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if requested == length { return bytes }
                start = offset
                window = bytes
            } catch {
                readFailed = true
                throw error
            }
        }
        let index = offset - start
        return window.subdata(in: index..<(index + length))
    }
}
