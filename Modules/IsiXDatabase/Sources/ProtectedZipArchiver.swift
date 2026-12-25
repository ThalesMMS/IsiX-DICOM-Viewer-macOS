/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Darwin
import Foundation

/// The ZIP archives of the exports, made with /usr/bin/zip and the arguments
/// of `ZipCommand`: files at the archive's root, items of one folder under
/// their names (published only once zip succeeded, the previous archive kept
/// until then), and those that list one generic name. An encrypted archive is
/// made in this process (`ZipEncryptedArchive`), as zip has no way to take a
/// password that the App Sandbox allows and no other process sees. Archives
/// to import are expanded with /usr/bin/unzip, or in this process with a
/// password, or when unzip cannot make files of their names or does not have
/// their encryption (`extract`).
///
/// It blocks the calling thread until zip ends, without running its run loop,
/// so that a caller on the main thread is not entered again while it waits.
public struct ProtectedZipArchiver: Sendable {

    /// The zip the system installs.
    public static let systemZip = "/usr/bin/zip"

    private let tool: String

    public init(tool: String = ProtectedZipArchiver.systemZip) {
        self.tool = tool
    }

    // MARK: Archives

    /// The files at the archive's root, in groups of `ZipCommand.chunkSize`,
    /// after removing what the destination held. Files of the same name in
    /// different folders take the names of `ZipCommand.flatEntries`: zip
    /// refuses them in one group, and in the next one replaces the first with
    /// the second. When a file is not there, which zip only warns of, or zip
    /// fails, nothing is left at the destination: an archive with some of the
    /// files looks like a whole one.
    @discardableResult
    public func archiveFlat(files given: [String], to archive: String, password: String?) -> Result<Void, any Error> {
        let files = FileManager.default
        try? files.removeItem(atPath: archive)
        // zip takes the name of an entry from the path: a file with another
        // name in the archive is given by a link with that name.
        let links = (NSTemporaryDirectory() as NSString).appendingPathComponent("horos-zip-" + UUID().uuidString)
        defer { try? files.removeItem(atPath: links) }
        return Result {
            let entries = ZipCommand.flatEntries(given)
            if let missing = entries.first(where: { !files.fileExists(atPath: $0.file) }) {
                throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: missing.file])
            }
            if let password, ZipCommand.encrypts(password) {
                // A folder is not a file of the archive.
                let present = entries.filter { entry in
                    var isDirectory: ObjCBool = false
                    return files.fileExists(atPath: entry.file, isDirectory: &isDirectory) && !isDirectory.boolValue
                }
                guard !present.isEmpty else { throw Self.notMade(archive) }
                return try ZipEncryptedArchive.write(present, to: archive, password: password, cipher: .traditional)
            }
            let paths = try entries.map { entry in
                if entry.name == (entry.file as NSString).lastPathComponent { return entry.file }
                if !files.fileExists(atPath: links) {
                    try files.createDirectory(atPath: links, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                }
                let link = (links as NSString).appendingPathComponent(entry.name)
                try files.createSymbolicLink(atPath: link, withDestinationPath: URL(fileURLWithPath: entry.file).path)
                return link
            }
            for chunk in ZipCommand.chunks(count: paths.count) {
                let status = try run(ZipCommand.flatArguments(archive: archive, files: Array(paths[chunk])), in: nil)
                guard status == 0 else {
                    NSLog("zip ended with %d", status)
                    throw Self.notMade(archive)
                }
            }
        }.mapError { error in
            try? files.removeItem(atPath: archive)
            return error
        }
    }

    /// The items, which must all exist and share one folder, each under its
    /// own name. The archive replaces the destination only when zip succeeded;
    /// the sources are then removed if asked. A failure keeps the sources and
    /// what the destination held. With `strongEncryption` a password encrypts
    /// with AES-256, which unzip and ditto do not open; without, with the old
    /// cipher of the format, which keeps out only a casual reader.
    public func archive(items: [String], to destination: String, password: String?, strongEncryption: Bool = false,
                        deletingSources: Bool) throws {
        guard let first = items.first, !first.isEmpty, !destination.isEmpty else {
            throw Self.failure(code: NSFileWriteInvalidFileNameError,
                               NSLocalizedString("A source and destination are required for ZIP export.", comment: ""))
        }
        let staging = try Staging(destination: destination)
        let files = FileManager.default
        let folder = (first as NSString).deletingLastPathComponent
        func made(of names: [String]) throws -> Bool {
            if let password, ZipCommand.encrypts(password) {
                try ZipEncryptedArchive.write(names.map { (file: (folder as NSString).appendingPathComponent($0), name: $0) },
                                              to: staging.archivePath, password: password, cipher: strongEncryption ? .aes256 : .traditional)
                return true
            }
            return try run(ZipCommand.recursiveArguments(archive: staging.archivePath, names: names), in: folder) == 0
        }
        guard let names = ZipCommand.entryNames(items, exists: { files.fileExists(atPath: $0) }), !names.isEmpty,
              (try? made(of: names)) == true else {
            throw Self.notMade(destination)
        }
        try staging.commit()
        if deletingSources {
            for item in items { try? files.removeItem(atPath: item) }
        }
    }

    /// The items, as `archive` takes them, in an archive of a single entry,
    /// Images.zip, which holds them: ZIP encryption leaves the names of the
    /// entries readable, and so the names of the patients and the studies are
    /// inside what is encrypted. Only the outer archive has the password, so
    /// that it is asked once, and the import, which expands an archive found
    /// in another without asking, takes all. Images.zip is made in a private
    /// folder beside the items, which hold the same. A password is required.
    public func archiveHidingNames(items: [String], to destination: String, password: String?, strongEncryption: Bool = false,
                                   deletingSources: Bool) throws {
        guard let first = items.first, !first.isEmpty, ZipCommand.encrypts(password) else {
            throw Self.failure(code: NSFileWriteInvalidFileNameError,
                               NSLocalizedString("A source and destination are required for ZIP export.", comment: ""))
        }
        let files = FileManager.default
        let folder = ((first as NSString).deletingLastPathComponent as NSString).appendingPathComponent(".horos-zip-" + UUID().uuidString)
        defer { try? files.removeItem(atPath: folder) }
        try files.createDirectory(atPath: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let payload = (folder as NSString).appendingPathComponent(Self.genericEntry)
        try archive(items: items, to: payload, password: nil, deletingSources: false)
        try archive(items: [payload], to: destination, password: password, strongEncryption: strongEncryption, deletingSources: false)
        if deletingSources {
            for item in items { try? files.removeItem(atPath: item) }
        }
    }

    private static let genericEntry = "Images.zip"

    /// ZIP encryption leaves entry names readable: the archive is wrapped in a
    /// generic entry, Images.zip, so that patient and study names are inside
    /// the encrypted payload. A password is required.
    public func protectedAttachment(from source: String, to destination: String, password: String?) throws {
        guard let password, !password.isEmpty else {
            throw Self.failure(code: NSFileWriteUnknownError, NSLocalizedString("A password is required for email attachments.", comment: ""))
        }
        let files = FileManager.default
        let temporary = (NSTemporaryDirectory() as NSString).appendingPathComponent("horos-email-" + UUID().uuidString)
        defer { try? files.removeItem(atPath: temporary) }
        try files.createDirectory(atPath: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let payload = (temporary as NSString).appendingPathComponent(Self.genericEntry)
        try files.copyItem(atPath: source, toPath: payload)
        try archive(items: [payload], to: destination, password: password, deletingSources: false)
    }

    // MARK: zip

    /// Runs zip and waits for it on a semaphore; its exit status.
    private func run(_ arguments: [String], in directory: String?) throws -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        if let directory {
            task.currentDirectoryURL = URL(fileURLWithPath: directory)
        }
        let finished = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in finished.signal() }
        try task.run()
        finished.wait()
        return task.terminationStatus
    }

    // MARK: unzip

    /// The unzip the system installs.
    public static let systemUnzip = "/usr/bin/unzip"

    /// unzip's command: quiet (-qq), overwriting (-o), into `destination`.
    /// It never holds a password, which every process could read (`ps`).
    public static func extractionArguments(archive: String, destination: String) -> [String] {
        ["-qq", "-o", "-d", destination, archive]
    }

    /// Expands `archive` into `destination` with unzip run in `directory`, and
    /// answers its exit status. unzip reads nothing: it reports an encrypted
    /// entry instead of asking. `continuing` is called on the calling thread
    /// about every 20 ms while the archive expands; false stops it.
    ///
    /// With a password, and with names unzip cannot make files of, as those
    /// with accents written on Windows, or entries encrypted with AES, which it
    /// skips (`ZipDirectoryNames`), the archive is expanded without it, with
    /// the same answers (`ZipNeutralExpansion`): a wrong password leaves its
    /// entries out, and `ArchivePasswordRule` says when to ask for another.
    public static func extract(_ archive: String, to destination: String, password: String?, in directory: String?,
                               tool: String = ProtectedZipArchiver.systemUnzip, continuing: () -> Bool) throws -> Int32 {
        let base = directory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let archivePath = URL(fileURLWithPath: archive, relativeTo: base).path
        let names = ZipDirectoryNames.read(archivePath)
        if let password, ZipCommand.encrypts(password) {
            // Without its directory it was cut short, whatever the password.
            guard let names else { return ZipNeutralExpansion.Status.damagedNotThePassword }
            guard let status = ZipNeutralExpansion.extract(archivePath, entries: names.entries,
                                                           to: URL(fileURLWithPath: destination, relativeTo: base).path,
                                                           password: password, continuing: continuing) else {
                throw CocoaError(.featureUnsupported)
            }
            return status
        }
        if let names, names.refusedByUnzip,
           let status = ZipNeutralExpansion.extract(archivePath, entries: names.entries, to: URL(fileURLWithPath: destination, relativeTo: base).path,
                                                    password: nil, continuing: continuing) {
            return status
        }
        let literal = try ZipLiteralPath(archive, in: base)
        defer { literal.remove() }
        let arguments = extractionArguments(archive: literal.path, destination: destination)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        if let directory {
            task.currentDirectoryURL = URL(fileURLWithPath: directory)
        }
        task.standardInput = FileHandle.nullDevice
        try task.run()
        while task.isRunning {
            if !continuing() {
                task.terminate()
                task.waitUntilExit()
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return task.terminationStatus
    }

    /// Read by the user, in the alert of an export.
    private static func notMade(_ archive: String) -> NSError {
        failure(code: NSFileWriteUnknownError,
                NSLocalizedString("ZIP export could not be completed. The uncompressed source files were kept.", comment: ""),
                path: archive)
    }

    private static func failure(code: Int, _ description: String, path: String? = nil) -> NSError {
        var info: [String: Any] = [NSLocalizedDescriptionKey: description]
        if let path { info[NSFilePathErrorKey] = path }
        return NSError(domain: NSCocoaErrorDomain, code: code, userInfo: info)
    }

    /// A private folder beside the destination, where zip writes; the archive
    /// is renamed over the destination, on the same volume, so the previous
    /// one stays until a complete replacement is there. The folder goes with
    /// this object.
    private final class Staging {
        private let destination: URL
        private let folder: URL
        let archivePath: String

        init(destination path: String) throws {
            let destination = URL(fileURLWithPath: path).standardizedFileURL
            let folder = destination.deletingLastPathComponent().appendingPathComponent(".horos-zip-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            self.destination = destination
            self.folder = folder
            archivePath = folder.appendingPathComponent("archive.zip").path
        }

        func commit() throws {
            let failure = archivePath.withCString { source in
                destination.path.withCString { target in Darwin.rename(source, target) == 0 ? 0 : errno }
            }
            guard failure == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure), userInfo: [NSFilePathErrorKey: destination.path])
            }
        }

        deinit {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

/// The path to give unzip and zipinfo for them to open one archive and no
/// other. They take a path with `[`, `*` or `?` as a pattern, and look in its
/// folder for the names it matches before they look for the file itself:
/// exame[1].zip opened exame1.zip. Such an archive is given by a link of a
/// plain name, in a private folder: a pattern with those characters escaped
/// would not match a name with accents, which are written in the folder in one
/// form and given to the tool in another. Any other path stays as it is.
public struct ZipLiteralPath {
    public let path: String
    private let folder: String?

    /// `archive`, relative to `base` when it is not absolute.
    public init(_ archive: String, in base: URL? = nil) throws {
        guard archive.unicodeScalars.contains(where: { "[*?".unicodeScalars.contains($0) }) else {
            path = archive
            folder = nil
            return
        }
        let files = FileManager.default
        let folder = (NSTemporaryDirectory() as NSString).appendingPathComponent("horos-unzip-" + UUID().uuidString)
        try files.createDirectory(atPath: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        self.folder = folder
        path = (folder as NSString).appendingPathComponent("archive.zip")
        do {
            try files.createSymbolicLink(atPath: path, withDestinationPath: URL(fileURLWithPath: archive, relativeTo: base).path)
        } catch {
            remove()
            throw error
        }
    }

    /// Once the tool has ended.
    public func remove() {
        if let folder { try? FileManager.default.removeItem(atPath: folder) }
    }
}
