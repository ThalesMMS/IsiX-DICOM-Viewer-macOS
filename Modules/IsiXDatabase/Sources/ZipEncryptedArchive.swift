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

/// Makes a ZIP archive whose files are encrypted, in this process, with the
/// system's libarchive.
///
/// /usr/bin/zip takes a password only as an argument, which every process of
/// the machine reads (`ps`), or typed on a controlling terminal, which the App
/// Sandbox does not let a process have. The names of the files are readable
/// with either cipher.
enum ZipEncryptedArchive {

    enum Cipher {
        /// The cipher the format began with, which every ZIP tool opens, and
        /// public ones without the password once they know a dozen bytes of
        /// the contents: the first bytes of a ZIP or a DICOM file are known.
        case traditional
        /// AES-256, which unzip and ditto do not open.
        case aes256

        fileprivate var options: String {
            switch self {
            case .traditional: return "zip:encryption=traditional"
            case .aes256: return "zip:encryption=aes256"
            }
        }

        /// The password's bytes. For AES composed, as the keyboards of other
        /// systems type it; for the old cipher those the archives made here
        /// have always had.
        fileprivate func bytes(of password: String) -> [UInt8] {
            switch self {
            case .traditional: return ZipPassword.representation(password)
            case .aes256: return Array(password.precomposedStringWithCanonicalMapping.utf8)
            }
        }
    }

    /// Writes each of `items`, a file or a folder with all it holds, to the new
    /// file `archive`, under its name.
    static func write(_ items: [(file: String, name: String)], to archive: String, password: String, cipher: Cipher) throws {
        guard let library = ArchiveWriterLibrary.shared, let writer = library.new() else { throw CocoaError(.featureUnsupported) }
        defer { _ = library.free(writer) }
        // Names are marked as UTF-8 only in a locale that has it. Of this
        // thread alone: the process keeps its own.
        let locale = newlocale(LC_CTYPE_MASK, "UTF-8", nil)
        let previous = uselocale(locale)
        defer {
            uselocale(previous)
            if let locale { freelocale(locale) }
        }
        func check(_ status: Int32) throws {
            // -20 is a warning: the entry is there.
            guard status >= -20 else { throw CocoaError(.fileWriteUnknown) }
        }
        try check(library.setFormatZip(writer))
        try check(library.setOptions(writer, cipher.options))
        try check((cipher.bytes(of: password) + [0]).withUnsafeBufferPointer { bytes in
            bytes.withMemoryRebound(to: CChar.self) { library.setPassword(writer, $0.baseAddress!) }
        })
        try check(library.open(writer, archive))

        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        /// Links are followed, as zip does; a circle of them ends with ELOOP.
        func add(_ path: String, as name: String) throws {
            var information = stat()
            guard stat(path, &information) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            let type = information.st_mode & S_IFMT
            guard type == S_IFREG || type == S_IFDIR else { return }
            guard let entry = library.newEntry() else { throw CocoaError(.fileWriteUnknown) }
            defer { library.freeEntry(entry) }
            library.setPath(entry, type == S_IFDIR ? name + "/" : name)
            library.setType(entry, UInt32(type))
            library.setPermissions(entry, information.st_mode & 0o777)
            library.setModified(entry, information.st_mtimespec.tv_sec, information.st_mtimespec.tv_nsec)
            library.setSize(entry, type == S_IFDIR ? 0 : information.st_size)
            if type == S_IFDIR {
                try check(library.writeHeader(writer, entry))
                for child in try FileManager.default.contentsOfDirectory(atPath: path).sorted() {
                    try add(path + "/" + child, as: name + "/" + child)
                }
                return
            }
            let descriptor = Darwin.open(path, O_RDONLY | O_CLOEXEC)
            guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            defer { close(descriptor) }
            // An archive does not get smaller.
            try check((name as NSString).pathExtension.lowercased() == "zip" ? library.store(writer) : library.deflate(writer))
            try check(library.writeHeader(writer, entry))
            var left = information.st_size
            while left > 0 {
                let count = read(descriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw CocoaError(.fileReadCorruptFile) }
                let taken = min(count, Int(clamping: left))
                guard library.writeData(writer, buffer, taken) == taken else { throw CocoaError(.fileWriteUnknown) }
                left -= off_t(taken)
            }
            try check(library.finishEntry(writer))
        }
        for item in items { try add(item.file, as: item.name) }
        try check(library.close(writer))
    }
}

/// The password of a ZIP archive.
enum ZipPassword {
    /// The bytes `Process` gives a tool for it, the file-system representation
    /// (decomposed UTF-8), which the archives made here have always had: a
    /// password with accents keeps opening them.
    static func representation(_ password: String) -> [UInt8] {
        var representation = [CChar](repeating: 0, count: CFStringGetMaximumSizeOfFileSystemRepresentation(password as CFString))
        return CFStringGetFileSystemRepresentation(password as CFString, &representation, representation.count)
            ? representation.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) } : Array(password.utf8)
    }

    /// The bytes the password may have in an archive, each to be tried: those,
    /// and the composed letters that another system, or a tool in a shell, gives.
    static func forms(_ password: String) -> [[UInt8]] {
        let own = representation(password), composed = Array(password.precomposedStringWithCanonicalMapping.utf8)
        return own == composed ? [own] : [own, composed]
    }
}

/// The functions of /usr/lib/libarchive.2.dylib that write an archive, found
/// by name as those that read one are (`ZipNeutralExpansion`).
private struct ArchiveWriterLibrary: Sendable {
    typealias Writer = OpaquePointer
    typealias Entry = OpaquePointer

    let new: @convention(c) () -> Writer?
    let free: @convention(c) (Writer) -> Int32
    let setFormatZip: @convention(c) (Writer) -> Int32
    let setOptions: @convention(c) (Writer, UnsafePointer<CChar>) -> Int32
    /// How the entries after it are compressed.
    let store: @convention(c) (Writer) -> Int32
    let deflate: @convention(c) (Writer) -> Int32
    let setPassword: @convention(c) (Writer, UnsafePointer<CChar>) -> Int32
    let open: @convention(c) (Writer, UnsafePointer<CChar>) -> Int32
    let writeHeader: @convention(c) (Writer, Entry) -> Int32
    let writeData: @convention(c) (Writer, UnsafeRawPointer, Int) -> Int
    let finishEntry: @convention(c) (Writer) -> Int32
    let close: @convention(c) (Writer) -> Int32
    let newEntry: @convention(c) () -> Entry?
    let freeEntry: @convention(c) (Entry) -> Void
    let setPath: @convention(c) (Entry, UnsafePointer<CChar>) -> Void
    let setType: @convention(c) (Entry, UInt32) -> Void
    let setPermissions: @convention(c) (Entry, mode_t) -> Void
    let setModified: @convention(c) (Entry, time_t, Int) -> Void
    let setSize: @convention(c) (Entry, Int64) -> Void

    static let shared = ArchiveWriterLibrary()

    private init?() {
        guard let library = dlopen("/usr/lib/libarchive.2.dylib", RTLD_LAZY | RTLD_LOCAL) else { return nil }
        func function<T>(_ name: String, _: T.Type = T.self) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let new: @convention(c) () -> Writer? = function("archive_write_new"),
              let free: @convention(c) (Writer) -> Int32 = function("archive_write_free"),
              let setFormatZip: @convention(c) (Writer) -> Int32 = function("archive_write_set_format_zip"),
              let setOptions: @convention(c) (Writer, UnsafePointer<CChar>) -> Int32 = function("archive_write_set_options"),
              let store: @convention(c) (Writer) -> Int32 = function("archive_write_zip_set_compression_store"),
              let deflate: @convention(c) (Writer) -> Int32 = function("archive_write_zip_set_compression_deflate"),
              let setPassword: @convention(c) (Writer, UnsafePointer<CChar>) -> Int32 = function("archive_write_set_passphrase"),
              let open: @convention(c) (Writer, UnsafePointer<CChar>) -> Int32 = function("archive_write_open_filename"),
              let writeHeader: @convention(c) (Writer, Entry) -> Int32 = function("archive_write_header"),
              let writeData: @convention(c) (Writer, UnsafeRawPointer, Int) -> Int = function("archive_write_data"),
              let finishEntry: @convention(c) (Writer) -> Int32 = function("archive_write_finish_entry"),
              let close: @convention(c) (Writer) -> Int32 = function("archive_write_close"),
              let newEntry: @convention(c) () -> Entry? = function("archive_entry_new"),
              let freeEntry: @convention(c) (Entry) -> Void = function("archive_entry_free"),
              let setPath: @convention(c) (Entry, UnsafePointer<CChar>) -> Void = function("archive_entry_set_pathname"),
              let setType: @convention(c) (Entry, UInt32) -> Void = function("archive_entry_set_filetype"),
              let setPermissions: @convention(c) (Entry, mode_t) -> Void = function("archive_entry_set_perm"),
              let setModified: @convention(c) (Entry, time_t, Int) -> Void = function("archive_entry_set_mtime"),
              let setSize: @convention(c) (Entry, Int64) -> Void = function("archive_entry_set_size") else { return nil }
        self.new = new
        self.free = free
        self.setFormatZip = setFormatZip
        self.setOptions = setOptions
        self.store = store
        self.deflate = deflate
        self.setPassword = setPassword
        self.open = open
        self.writeHeader = writeHeader
        self.writeData = writeData
        self.finishEntry = finishEntry
        self.close = close
        self.newEntry = newEntry
        self.freeEntry = freeEntry
        self.setPath = setPath
        self.setType = setType
        self.setPermissions = setPermissions
        self.setModified = setModified
        self.setSize = setSize
    }
}
