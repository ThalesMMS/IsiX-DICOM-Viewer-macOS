//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Darwin

/// Keeps the previous archive in place until a complete replacement is available.
@objc(HorosExportArchive)
public final class ExportArchive: NSObject {
    private let destination: URL
    private let stagingDirectory: URL
    @objc public let archivePath: String

    @objc(initWithDestinationPath:error:)
    public init(destinationPath: String) throws {
        let destination = URL(fileURLWithPath: destinationPath).standardizedFileURL
        // A save panel grants the selected file, not its parent directory.
        // Ask for private scratch space on the same volume for atomic publication.
        let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: destination, create: true)
        self.destination = destination
        self.stagingDirectory = staging
        self.archivePath = staging.appendingPathComponent("archive.zip").path
        super.init()
    }

    @objc(commitWithError:)
    public func commit() throws {
        // Both paths share a parent filesystem; rename atomically replaces a file.
        // A failed rename leaves the previous destination untouched.
        let failure = archivePath.withCString { source in
            destination.path.withCString { target in
                Darwin.rename(source, target) == 0 ? 0 : errno
            }
        }
        guard failure == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure),
                          userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: stagingDirectory)
    }
}
