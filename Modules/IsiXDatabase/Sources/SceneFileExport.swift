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

/// Publishes a scene written in a 3D file format, once it is complete.
///
/// An OBJ file goes with others: its materials (.mtl) and their textures (.png).
/// The save panel of a sandboxed application grants the file chosen and nothing
/// beside it, so those may be refused; the geometry is then published without
/// them, and loses only its colours.
public enum SceneFileExport {
    /// `write` writes the scene at the path it is handed, in a folder of its own
    /// on the volume of `destination`, and there the files that go with it.
    /// They come to `destination` and beside it when all is written: a failure
    /// leaves there what there was.
    public static func write(to destination: URL, _ write: (URL) throws -> Void) throws {
        let files = FileManager.default
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: folder) }
        // The exporters of OBJ and RenderMan take the name without its extension and
        // add their own: a name typed in capitals would be of another file.
        let draft = folder.appendingPathComponent(destination.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(destination.pathExtension.lowercased())
        try write(draft)
        try checkRoom(in: folder)
        if destination.pathExtension.lowercased() == "rib" { try name(destination, in: draft) }

        var companions = Companions(of: draft, beside: destination, keepingIn: folder)
        do {
            try companions.publish()
        } catch {
            companions.withdraw()
            try removeMaterials(from: draft)
        }
        do {
            _ = try ExportPublication.writeFile(at: destination) { prepared in
                try files.moveItem(at: draft, to: prepared)
                return true
            }
        } catch {
            companions.withdraw()
            throw error
        }
    }

    /// The exporters of the scene do not look at whether the disk took what they
    /// wrote, and a full one leaves a file cut short. It takes nothing more
    /// either, which this finds, with the reason.
    private static func checkRoom(in folder: URL) throws {
        let more = folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: more) }
        try Data(count: 1 << 20).write(to: more)
    }

    /// The files written with the scene, on their way to the folder of its file.
    private struct Companions {
        let written: [URL], destination: URL, previous: URL
        private var moved: [(file: URL, replaced: URL?)] = []

        init(of draft: URL, beside destination: URL, keepingIn folder: URL) {
            let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            written = all.filter { $0.lastPathComponent != draft.lastPathComponent }
            self.destination = destination.deletingLastPathComponent()
            previous = folder.appendingPathComponent(UUID().uuidString)
        }

        mutating func publish() throws {
            let files = FileManager.default
            if !written.isEmpty { try files.createDirectory(at: previous, withIntermediateDirectories: false) }
            for file in written {
                let target = destination.appendingPathComponent(file.lastPathComponent)
                var replaced: URL?
                if let kind = try? target.resourceValues(forKeys: [.isRegularFileKey]) {
                    guard kind.isRegularFile == true else { throw CocoaError(.fileWriteFileExists) }
                    let kept = previous.appendingPathComponent(file.lastPathComponent)
                    try files.moveItem(at: target, to: kept)
                    replaced = kept
                }
                do { try files.moveItem(at: file, to: target) } catch {
                    if let replaced { try? files.moveItem(at: replaced, to: target) }
                    throw error
                }
                moved.append((target, replaced))
            }
        }

        /// Puts back what was beside the destination.
        mutating func withdraw() {
            for (file, replaced) in moved.reversed() {
                try? FileManager.default.removeItem(at: file)
                if let replaced { try? FileManager.default.moveItem(at: replaced, to: file) }
            }
            moved = []
        }
    }

    // MARK: The text of the files

    /// Takes the materials out of an OBJ file: the name of their file and their uses.
    static func removeMaterials(from file: URL) throws {
        try rewriteLines(of: file, startingWith: ["mtllib ", "usemtl "]) { _ in nil }
    }

    /// A RenderMan file names the picture it makes when rendered after itself,
    /// path included: after `destination`, not the folder it was written in.
    static func name(_ destination: URL, in file: URL) throws {
        try rewriteLines(of: file, startingWith: ["Display "]) { line in
            let parts = line.components(separatedBy: "\"")
            guard parts.count > 2 else { return line }
            return ([parts[0], destination.deletingPathExtension().path + ".tif"] + parts[2...]).joined(separator: "\"")
        }
    }

    /// Writes `file` again with each line that starts with one of `prefixes`
    /// replaced by what `change` answers, or taken out. The file is a mesh of up
    /// to millions of lines: it is not read into memory, and the others go as they are.
    private static func rewriteLines(of file: URL, startingWith prefixes: [String], _ change: (String) -> String?) throws {
        let files = FileManager.default
        let text = try Data(contentsOf: file, options: .alwaysMapped)
        let rewritten = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try Data().write(to: rewritten)
        let output = try FileHandle(forWritingTo: rewritten)
        defer { try? output.close() }
        let starts = prefixes.map { Array($0.utf8) }
        try text.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            func copy(_ range: Range<Int>) throws {
                for start in stride(from: range.lowerBound, to: range.upperBound, by: 1 << 26) {
                    try output.write(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[start..<min(start + (1 << 26), range.upperBound)]))
                }
            }
            var copied = 0, line = 0
            while line < bytes.count {
                let feed = memchr(base + line, 10, bytes.count - line)
                let end = feed.map { UnsafeRawPointer($0) - base + 1 } ?? bytes.count
                if starts.contains(where: { $0.count <= end - line && memcmp(base + line, $0, $0.count) == 0 }) {
                    try copy(copied..<line)
                    if let changed = change(String(decoding: bytes[line..<end], as: UTF8.self)) {
                        try output.write(contentsOf: Data(changed.utf8))
                    }
                    copied = end
                }
                line = end
            }
            try copy(copied..<bytes.count)
        }
        try files.removeItem(at: file)
        try files.moveItem(at: rewritten, to: file)
    }
}
