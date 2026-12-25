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

/// The server's answer to `SENDD` and `SENDG` as the client reads it: how many
/// images the upload added, and the path number of each. A multi-frame file is
/// an image per frame there too, all of them with the number of their file.
public struct SharedDatabaseUploadReply: Sendable, Equatable {
    /// The number of each image, file after file, as the server indexed them.
    public let pathNumbers: [Int32]

    /// nil for an answer that is not whole: shorter or longer than its count
    /// says, or empty, which is how a connection closed without an answer reads.
    public init?(_ reply: Data) {
        guard reply.count >= 4, reply.count % 4 == 0 else { return nil }
        let numbers = stride(from: reply.startIndex, to: reply.endIndex, by: 4).map { at in
            reply[at ..< at + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        }
        guard Int(numbers[0]) == numbers.count - 1 else { return nil }
        pathNumbers = numbers.dropFirst().map(Int32.init(bitPattern:))
    }

    /// How many files the server filed of a request of files that are not DICOM:
    /// each keeps a number of its own, which all its images have.
    public var fileCount: Int { Set(pathNumbers).count }

    /// The number of each file of the request, which has `images` images of each.
    /// nil when the answer is of another number of images, or gives the images of
    /// one file different numbers or none: which number is of which file is not
    /// known then, and a wrong one names the file of another patient.
    public func fileNumbers(images: [Int]) -> [Int32]? {
        guard images.allSatisfy({ $0 > 0 }), images.reduce(0, +) == pathNumbers.count else { return nil }
        var numbers: [Int32] = [], at = 0
        for count in images {
            let number = pathNumbers[at]
            guard number > 0, pathNumbers[at ..< at + count].allSatisfy({ $0 == number }) else { return nil }
            numbers.append(number)
            at += count
        }
        return numbers
    }
}
