//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Host policy for response spooling, independent of the shared client's parser.
/// Metadata is buffered later; studies stay file-backed and may be much larger.
public struct DICOMwebResponseBudgets: Sendable {
    public var metadataBytes = 32 * 1024 * 1024
    public var retrieveBytes = 64 * 1024 * 1024 * 1024
    public var errorBytes = 1024 * 1024
    /// A retrieve parsed while it arrives is spooled in files of about this
    /// size, each removed once it has been read, so that the temporary folder
    /// holds what is still to be read, not the whole study.
    public var retrieveSegmentBytes = 8 * 1024 * 1024
    /// And at most about this much is spooled ahead of the reader: beyond
    /// it, delivery is held until the reader has caught up halfway, and TCP
    /// flow control holds the node back meanwhile.
    public var retrieveAheadBytes = 64 * 1024 * 1024

    public enum Operation: Sendable { case query, retrieve, store }

    public init() {}

    public func limit(operation: Operation, status: Int) -> Int {
        if (200..<300).contains(status) || (operation == .store && status == 409) {
            return operation == .retrieve ? retrieveBytes : metadataBytes
        }
        return errorBytes
    }
}
