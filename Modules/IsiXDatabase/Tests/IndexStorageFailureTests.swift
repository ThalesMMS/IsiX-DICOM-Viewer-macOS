//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import Testing
@testable import IsiXDatabase

@Suite struct IndexStorageFailureTests {

    private func error(_ domain: String, _ code: Int, _ userInfo: [String: Any] = [:]) -> NSError {
        return NSError(domain: domain, code: code, userInfo: userInfo)
    }

    @Test func aFullDiskIsToldHoweverSQLiteSaysIt() {
        #expect(IndexStorageFailure(error(NSSQLiteErrorDomain, 13)) == .noSpace)
        #expect(IndexStorageFailure(error(NSCocoaErrorDomain, NSFileWriteOutOfSpaceError)) == .noSpace)
        #expect(IndexStorageFailure(error(NSCocoaErrorDomain, NSPersistentStoreSaveError, [NSSQLiteErrorDomain: 13])) == .noSpace)
        // As a full APFS volume gives it, and the same as a cause.
        #expect(IndexStorageFailure(error(NSCocoaErrorDomain, NSFileReadUnknownError, [NSSQLiteErrorDomain: 1546, NSPOSIXErrorDomain: Int(ENOSPC)])) == .noSpace)
        let full = error(NSPOSIXErrorDomain, Int(ENOSPC))
        #expect(IndexStorageFailure(error(NSSQLiteErrorDomain, 1546, [NSUnderlyingErrorKey: full])) == .noSpace)
    }

    @Test func aDiskThatCannotBeReadOrWrittenIsTold() {
        for code in [10, 522, 1546, 8, 1032, 14] {
            #expect(IndexStorageFailure(error(NSSQLiteErrorDomain, code)) == .noAccess)
        }
        for code in [EROFS, EIO] {
            #expect(IndexStorageFailure(error(NSPOSIXErrorDomain, Int(code))) == .noAccess)
        }
        #expect(IndexStorageFailure(error(NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError)) == .noAccess)
    }

    @Test func whatTheIndexHoldsIsNotTheDisk() {
        // A study that does not validate, a constraint, a damaged file, a file
        // that is no database and one that is not there.
        #expect(IndexStorageFailure(error(NSCocoaErrorDomain, NSValidationMissingMandatoryPropertyError)) == nil)
        #expect(IndexStorageFailure(error(NSSQLiteErrorDomain, 19)) == nil)
        #expect(IndexStorageFailure(error(NSSQLiteErrorDomain, 11)) == nil)
        #expect(IndexStorageFailure(error(NSCocoaErrorDomain, NSFileReadCorruptFileError, [NSSQLiteErrorDomain: 26])) == nil)
        #expect(IndexStorageFailure(error(NSCocoaErrorDomain, NSFileNoSuchFileError)) == nil)
        #expect(IndexStorageFailure(error("other", 13)) == nil)
    }
}
