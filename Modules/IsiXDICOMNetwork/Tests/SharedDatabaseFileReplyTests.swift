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
import Testing
import IsiXDICOMNetwork

@Suite struct SharedDatabaseFileReplyTests {
    private let destination = "/tmp/laudo é.dcm"

    /// The answer of the server for one file, nil being one it does not have.
    private func reply(_ contents: Data?, to destination: String, count: Int = 1) -> Data {
        let path = SharedDatabaseReply.destinationPath(destination)
        return SharedDatabaseReply.fetchCount(count) + SharedDatabaseReply.fetchedFileLength(contents?.count ?? 0) + (contents ?? Data()) + path.length + path.path
    }

    @Test func aFileIsToldFromOneTheServerDoesNotHave() {
        let contents = Data([0, 1, 2, 0, 255])
        #expect(SharedDatabaseFileReply(reply(contents, to: destination), destination: destination) == .file(contents))
        #expect(SharedDatabaseFileReply(reply(nil, to: destination), destination: destination) == .missing)
    }

    @Test func theDateOfAnIndexIsReadAsItWasWritten() {
        #expect(SharedDatabaseReply.modificationTime(in: SharedDatabaseReply.modificationTime(820_454_400.123)) == 820_454_400.123)
        #expect(SharedDatabaseReply.modificationTime(in: Data()) == nil)
        #expect(SharedDatabaseReply.modificationTime(in: Data(count: 7)) == nil)
    }

    @Test func aBrokenAnswerSaysNothingOfTheFile() {
        let whole = reply(Data([1, 2, 3]), to: destination)
        for length in 0..<whole.count {
            #expect(SharedDatabaseFileReply(whole.prefix(length), destination: destination) == nil)
        }
        #expect(SharedDatabaseFileReply(whole + [0], destination: destination) == nil)
        #expect(SharedDatabaseFileReply(whole, destination: "/tmp/other.dcm") == nil)
        #expect(SharedDatabaseFileReply(reply(nil, to: destination, count: 2), destination: destination) == nil)
        // A slice does not start at zero.
        #expect(SharedDatabaseFileReply(([9] + whole).dropFirst(), destination: destination) == .file(Data([1, 2, 3])))
    }
}
