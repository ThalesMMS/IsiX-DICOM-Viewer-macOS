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
@testable import IsiXDICOMNetwork

@Suite struct DiskSpaceShortageTests {
    @Test func aFullVolumeAndAQuotaExplainAFailure() {
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        #expect(DiskSpaceShortage.explains(errorNumber: ENOSPC) && DiskSpaceShortage.explains(errorNumber: EDQUOT))
        #expect(DiskSpaceShortage.explains(full))
        // What FileHandle.write(contentsOf:) throws on a full volume.
        #expect(DiskSpaceShortage.explains(NSError(domain: NSCocoaErrorDomain, code: 640, userInfo: [NSUnderlyingErrorKey: full])))
        #expect(DiskSpaceShortage.explains(CocoaError(.fileWriteOutOfSpace)))
        #expect(DiskSpaceShortage.explains(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EDQUOT))])))
    }

    @Test func anyOtherFailureIsNotOne() {
        #expect(!DiskSpaceShortage.explains(errorNumber: 0) && !DiskSpaceShortage.explains(errorNumber: EACCES))
        #expect(!DiskSpaceShortage.explains(CocoaError(.fileWriteNoPermission)))
        #expect(!DiskSpaceShortage.explains(URLError(.networkConnectionLost)))
        // The same number in another domain.
        #expect(!DiskSpaceShortage.explains(NSError(domain: "HorosDICOMweb", code: Int(ENOSPC))))
    }

    @Test func aNewFileSaysWhyItCannotBeMade() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("new-file-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a")
        let handle = try DiskSpaceShortage.createFile(at: file)
        try handle.write(contentsOf: Data("bytes".utf8))
        try handle.close()
        #expect(try Data(contentsOf: file) == Data("bytes".utf8))
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        #expect { try DiskSpaceShortage.createFile(at: file) } throws: { error in
            (error as NSError).domain == NSPOSIXErrorDomain && (error as NSError).code == Int(EEXIST)
        }
    }
}
