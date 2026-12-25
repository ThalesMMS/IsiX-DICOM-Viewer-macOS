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
import IsiXContracts

/// One response, owned by the thread that processes the download's events.
/// Only the preamble survives in memory. A cancellation, write error or
/// rejected response drops the hidden file when its transfer is released.
public final class WADOResponseFile {
    private let folder: IngestFolder
    private var descriptor: Int32 = -1
    private var draft: IngestDraft?
    public private(set) var head = Data()
    public private(set) var count = 0

    public init(folder: IngestFolder) {
        self.folder = folder
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
        if let draft { unlink(draft.path) }
    }

    /// Returns the first local error, preserving errno for the network log.
    public func append(_ data: Data) -> Int32 {
        guard !data.isEmpty else { return 0 }
        head.append(data.prefix(136 - head.count))
        count += data.count
        if draft == nil {
            guard WADORequestRules.carriesObject(head) else { return 0 }
            guard !folder.path.isEmpty else { return ENOENT }
            let name = "WADO-" + UUID().uuidString + "." + WADORequestRules.fileExtension(ofBody: head)
            let target = IngestDraft(folder: folder, name: name)
            descriptor = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { return errno }
            draft = target
            // A split prefix may have arrived one byte at a time.
            let first = head.prefix(count - data.count)
            let failure = writeAll(first)
            if failure != 0 { return failure }
        }
        return writeAll(data)
    }

    private func writeAll(_ data: Data) -> Int32 {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let length = write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if length < 0 && errno == EINTR { continue }
                if length < 0 { return errno }
                if length == 0 { return EIO }
                offset += length
            }
            return 0
        }
    }

    /// Close before the caller inspects metadata and publishes the draft.
    public func finish() -> (draft: IngestDraft?, errorNumber: Int32) {
        guard descriptor >= 0 else { return (nil, EIO) }
        defer { descriptor = -1 }
        guard close(descriptor) == 0 else { return (nil, errno) }
        return (draft, 0)
    }

    /// The rename succeeded, transferring ownership to the import queue.
    public func published() { draft = nil }
}
