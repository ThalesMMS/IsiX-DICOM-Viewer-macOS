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
import Synchronization

/// The files a client of a shared database could not send to one server, on
/// disk: what waits there outlives the database, which the browser lets go of
/// when it shows another or when the server leaves the network, and the
/// application.
///
/// Each server, an address and a port, has a folder of its own, so that no
/// other is ever sent what waits for it. A file is a record there, and a copy
/// beside it when the file goes with the database; one the person has elsewhere
/// is left where it is, and is sent only as it was.
public struct SharedUploadsFolder: Sendable, Equatable {
    /// The folder of the folders of the servers.
    public static let root = URL.applicationSupportDirectory.appending(path: "IsiX/Shared Uploads", directoryHint: .isDirectory)

    let folder: URL

    public init(root: URL = Self.root, address: String, port: Int) {
        var plain = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "\u{0}"..."\u{7f}"))
        plain.insert(charactersIn: ".-")
        let name = address.lowercased().addingPercentEncoding(withAllowedCharacters: plain) ?? ""
        folder = root.appending(path: "\(name)_\(port)", directoryHint: .isDirectory)
    }

    /// What is written down of a file.
    private struct Record: Codable {
        /// The name of the copy beside the record, or the path of a file elsewhere.
        var file: String
        var isCopy: Bool
        var state: SharedUpload.FileState?
        var generatedByViewer: Bool
        var images: Int
        var refusals: Int
        /// Where the file was when it was sent first.
        var origin: String?
        var name: ImportedFileOrigin?
    }

    /// The last name given: the names are in the order the files were kept, in
    /// which they are sent again.
    private static let lastName = Mutex<Int>(0)

    private static func newName() -> String {
        let number = lastName.withLock { last in
            last = max(last + 1, Int(Date().timeIntervalSince1970 * 1_000_000))
            return last
        }
        return String(format: "%020ld", number)
    }

    /// Writes `upload` down, with a copy of its file when that goes with the
    /// database, and answers it as it is kept; nil when it could not be written.
    func keep(_ upload: SharedUpload) -> SharedUpload? {
        let files = FileManager.default
        var upload = upload
        if upload.record == nil {
            do {
                try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let name = Self.newName()
                if upload.isTemporary {
                    let copy = folder.appending(path: name + ".dcm")
                    try files.copyItem(at: URL(filePath: upload.path), to: copy)
                    upload.path = copy.path
                } else {
                    upload.state = SharedUpload.FileState(ofFileAt: upload.path)
                }
                upload.record = folder.appending(path: name + ".plist")
            } catch {
                NSLog("---- shared database: a file waiting to be sent could not be copied: %@ %ld", (error as NSError).domain, (error as NSError).code)
                return nil
            }
        }
        guard let record = upload.record else { return nil }
        let content = Record(file: upload.isTemporary ? (upload.path as NSString).lastPathComponent : upload.path, isCopy: upload.isTemporary, state: upload.state,
                             generatedByViewer: upload.generatedByViewer, images: upload.images, refusals: upload.refusals,
                             origin: upload.origin, name: upload.name)
        do {
            try PropertyListEncoder().encode(content).write(to: record, options: .atomic)
            return upload
        } catch {
            NSLog("---- shared database: a file waiting to be sent could not be written down: %@ %ld", (error as NSError).domain, (error as NSError).code)
            return nil
        }
    }

    /// What waits for the server, in the order it was kept.
    func uploads() -> [SharedUpload] {
        let content = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return content.filter { $0.pathExtension == "plist" }.compactMap { url in
            guard let data = try? Data(contentsOf: url), let record = try? PropertyListDecoder().decode(Record.self, from: data) else { return nil }
            let path = record.isCopy ? folder.appending(path: (record.file as NSString).lastPathComponent).path : record.file
            var upload = SharedUpload(path: path, generatedByViewer: record.generatedByViewer, images: record.images, isTemporary: record.isCopy, name: record.name)
            if let origin = record.origin { upload.origin = origin }
            upload.refusals = record.refusals
            upload.state = record.state
            upload.record = url
            return upload
        }
    }

    /// Strikes `upload` out, and removes its copy.
    static func remove(_ upload: SharedUpload) {
        guard let record = upload.record else { return }
        // The record first: a copy without one is not sent.
        try? FileManager.default.removeItem(at: record)
        if upload.isTemporary { try? FileManager.default.removeItem(atPath: upload.path) }
    }
}
