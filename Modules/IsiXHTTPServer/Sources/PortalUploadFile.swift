//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Darwin
import Foundation

/// One uploaded file per request. Keep only the possible final delimiter
/// between pieces. HTTP end-of-body decides when the file can be handed off.
public final class PortalUploadFile {
    public enum Failure: Error { case malformed, storage }
    public let url: URL
    private let file: FileHandle
    private let trailer: Data
    private var tail = Data()
    private var completed = false

    /// The portal sends a single part. Its first line includes the leading
    /// two hyphens of the boundary.
    public init(folder: URL, firstLine: Data, filename: String) throws {
        guard firstLine.starts(with: [45, 45]), (3...72).contains(firstLine.count) else { throw Failure.malformed }
        trailer = Data([13, 10]) + firstLine + Data([45, 45])
        var destination = folder.appendingPathComponent(UUID().uuidString)
        let suffix = (filename as NSString).pathExtension.lowercased()
        if !suffix.isEmpty, suffix.count <= 16, suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            destination.appendPathExtension(suffix)
        }
        let descriptor = open(destination.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure.storage }
        url = destination
        file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    deinit {
        if !completed {
            try? file.close()
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func append(_ piece: Data) throws {
        let keep = trailer.count + 2
        if piece.count >= keep {
            try file.write(contentsOf: tail)
            try file.write(contentsOf: piece.dropLast(keep))
            tail = Data(piece.suffix(keep))
        } else {
            tail.append(piece)
            if tail.count > keep {
                try file.write(contentsOf: tail.dropLast(keep))
                tail = Data(tail.suffix(keep))
            }
        }
    }

    /// Transfer ownership only after the complete closing delimiter and a
    /// successful close. Some clients omit the optional final CRLF.
    public func finish() throws -> URL {
        if tail.suffix(2) == Data([13, 10]) { tail.removeLast(2) }
        guard !completed, tail.suffix(trailer.count) == trailer else { throw Failure.malformed }
        try file.write(contentsOf: tail.dropLast(trailer.count))
        try file.close()
        completed = true
        return url
    }
}
