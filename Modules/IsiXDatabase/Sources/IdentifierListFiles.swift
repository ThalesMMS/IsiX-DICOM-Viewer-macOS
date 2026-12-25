//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation

extension IdentifierListExport {
    /// One manifest row. A preview hashes the originals. A real export hashes
    /// the delivered files and records any failed copies separately.
    public struct StudyFiles {
        private let directory: URL?
        private let identifier: String
        private var sources = Set<String>()
        private var targets = Set<String>()
        public private(set) var digest = FileSetDigest()
        public private(set) var trouble: [String] = []

        public init(directory: String, identifier: String, dryRun: Bool) {
            self.directory = dryRun ? nil : URL(fileURLWithPath: directory, isDirectory: true)
            self.identifier = identifier
        }

        /// Several image records can refer to the same multiframe file. Keep
        /// distinct paths even for identical data, in a stable order so that
        /// repeated leaf names get the same suffix on subsequent runs.
        public mutating func add(paths: [String?], studyInstanceUID: String?, fallbackID: @autoclosure () -> String) {
            let files = FileManager.default
            let uid = studyInstanceUID ?? ""
            var folder: URL?
            for path in Set(paths.map { $0 ?? "" }).sorted() {
                guard !path.isEmpty, files.fileExists(atPath: path) else {
                    trouble.append(missingFile(studyInstanceUID: studyInstanceUID))
                    continue
                }
                let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
                guard sources.insert(source.path).inserted else { continue }
                guard (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                    trouble.append(unreadable(path: source.path))
                    continue
                }
                guard let directory else {
                    if !digest.add(path: source.path) { trouble.append(unreadable(path: source.path)) }
                    continue
                }
                do {
                    let study: URL
                    if let folder {
                        study = folder
                    } else {
                        let patient = try Self.folder(in: directory, name: Self.component(identifier))
                        let name = uid.isEmpty ? "~study-" + Self.hash(fallbackID()) : Self.component(uid)
                        study = try Self.folder(in: patient, name: name)
                        folder = study
                    }
                    let target = reserve(source.lastPathComponent, in: study)
                    if files.fileExists(atPath: target.path) {
                        let attributes = try files.attributesOfItem(atPath: target.path)
                        guard attributes[.type] as? FileAttributeType == .typeRegular,
                              files.contentsEqual(atPath: source.path, andPath: target.path) else {
                            trouble.append("different file at destination: " + target.lastPathComponent)
                            continue
                        }
                    } else {
                        try files.copyItem(at: source, to: target)
                    }
                    if !digest.add(path: target.path) { trouble.append(unreadable(path: target.path)) }
                } catch {
                    trouble.append(error.localizedDescription)
                }
            }
        }

        private mutating func reserve(_ name: String, in folder: URL) -> URL {
            let original = folder.appendingPathComponent(name)
            var target = original
            var suffix = 2
            while !targets.insert(target.path.lowercased()).inserted {
                let base = original.deletingPathExtension().lastPathComponent
                let ext = original.pathExtension
                target = folder.appendingPathComponent("\(base)-\(suffix)" + (ext.isEmpty ? "" : "." + ext))
                suffix += 1
            }
            return target
        }

        /// Encode the original UTF-8 bytes, including percent itself. The
        /// reserved tilde prefix cannot be produced by an escaped identifier.
        private static func component(_ value: String) -> String {
            let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
            if let name = value.addingPercentEncoding(withAllowedCharacters: safe),
               !name.isEmpty, name.utf8.count <= 255 { return name }
            return "~" + hash(value)
        }

        private static func hash(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        /// On case-insensitive volumes, an existing directory can belong to
        /// a different spelling. Reuse only an exact match. Never follow a
        /// link in place of a patient or study directory.
        private static func folder(in parent: URL, name: String) throws -> URL {
            let files = FileManager.default
            var url = parent.appendingPathComponent(name, isDirectory: true)
            if files.fileExists(atPath: url.path), try url.resourceValues(forKeys: [.nameKey]).name != name {
                url = parent.appendingPathComponent("~case-" + hash(name), isDirectory: true)
            }
            if !files.fileExists(atPath: url.path) {
                try files.createDirectory(at: url, withIntermediateDirectories: false)
            }
            guard try files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw CocoaError(.fileWriteFileExists) }
            return url
        }
    }
}
