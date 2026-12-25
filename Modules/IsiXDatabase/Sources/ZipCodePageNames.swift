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

/// The names a ZIP archive's directory lists, and whether unzip can make
/// files of them. It cannot either of an entry encrypted with AES, whatever
/// its name: it skips it.
///
/// A ZIP made on Windows often holds the names in the code page of that
/// computer (850, 437, 932), with nothing that says which. unzip creates a
/// file with the bytes of its entry, and APFS takes only valid UTF-8: it
/// refuses the others, unzip leaves their files out and ends with 2 or 50, as
/// if the archive was damaged or the disk full. unzip also turns the names of
/// an archive that says it was made on FAT from code page 850 to Latin 1,
/// those already in UTF-8 included, which are then refused too.
struct ZipDirectoryNames: Equatable {
    /// How many entries the directory lists, folders included.
    private(set) var entries = 0
    /// Whether unzip would leave out an entry because of its name or because
    /// it is encrypted with AES.
    private(set) var refusedByUnzip = false

    /// The directory at the end of `archive`; nil when there is none to read,
    /// as in an archive cut short, or when it is not what its end says.
    static func read(_ archive: String) -> ZipDirectoryNames? {
        guard let file = FileHandle(forReadingAtPath: archive) else { return nil }
        defer { try? file.close() }
        guard let length = try? file.seekToEnd() else { return nil }

        func bytes(_ offset: UInt64, _ count: UInt64) -> [UInt8]? {
            guard offset <= length, count <= length - offset, (try? file.seek(toOffset: offset)) != nil,
                  let data = count == 0 ? Data() : try? file.read(upToCount: Int(count)), data.count == Int(count) else { return nil }
            return [UInt8](data)
        }

        // The end record is the last thing but a comment of up to 65535 bytes.
        let tailStart = length - min(length, 22 + 65_535)
        guard let tail = bytes(tailStart, length - tailStart), tail.count >= 22,
              let end = stride(from: tail.count - 22, through: 0, by: -1).first(where: {
                  tail.number(at: $0, 4) == 0x0605_4b50 && $0 + 22 + Int(tail.number(at: $0 + 20, 2)) <= tail.count
              }) else { return nil }
        var size = tail.number(at: end + 12, 4), offset = tail.number(at: end + 16, 4)
        var directoryEnd = tailStart + UInt64(end)
        // A large archive has the numbers in a record of its own, which a
        // locator before the end record points to.
        if end >= 20, tail.number(at: end - 20, 4) == 0x0706_4b50 {
            let position = tail.number(at: end - 12, 8)
            guard let record = bytes(position, 56), record.number(at: 0, 4) == 0x0606_4b50 else { return nil }
            size = record.number(at: 40, 8)
            offset = record.number(at: 48, 8)
            directoryEnd = position
        }
        guard size <= directoryEnd else { return nil }
        // Right before its end, wherever the archive starts in the file; else
        // where the end record says.
        for start in [directoryEnd - size, offset] {
            if let directory = bytes(start, size), let names = parse(directory) { return names }
        }
        return nil
    }

    /// The compression method that stands for AES; the real one is in a field
    /// of its own.
    private static let aesMethod: UInt64 = 99

    private static func parse(_ directory: [UInt8]) -> ZipDirectoryNames? {
        var names = ZipDirectoryNames()
        var at = 0
        while at + 46 <= directory.count, directory.number(at: at, 4) == 0x0201_4b50 {
            let nameEnd = at + 46 + Int(directory.number(at: at + 28, 2))
            guard nameEnd <= directory.count else { return nil }
            names.entries += 1
            if !names.refusedByUnzip {
                names.refusedByUnzip = directory.number(at: at + 10, 2) == aesMethod || unzipRefuses(directory[(at + 46) ..< nameEnd], version: directory[at + 4], system: directory[at + 5])
            }
            at = nameEnd + Int(directory.number(at: at + 30, 2)) + Int(directory.number(at: at + 32, 2))
        }
        return names.entries > 0 || directory.isEmpty ? names : nil
    }

    /// `version` and `system` are those the entry says it was made by. unzip
    /// converts the names of FAT (0), of HPFS (6) and of NTFS (11) version 5.0.
    static func unzipRefuses(_ name: some Collection<UInt8>, version: UInt8, system: UInt8) -> Bool {
        guard name.contains(where: { $0 >= 0x80 }) else { return false }
        if system == 0 || system == 6 || (system == 11 && version == 50) { return true }
        return String(validating: name, as: UTF8.self) == nil
    }
}

private extension [UInt8] {
    /// The little-endian number of `count` bytes at `index`.
    func number(at index: Int, _ count: Int) -> UInt64 {
        (0 ..< count).reversed().reduce(0) { $0 << 8 | UInt64(self[index + $1]) }
    }
}

/// Expands a ZIP archive in this process, with the system's libarchive, for
/// the names unzip cannot make files of, for the entries encrypted with AES
/// (`ZipDirectoryNames`) and with a password: unzip takes one only as an
/// argument, which every process reads, or typed on a controlling terminal,
/// which the App Sandbox does not let a process have.
///
/// The name of a file means nothing to the import, so the code page is not
/// guessed: a folder or a file whose name is not valid UTF-8 gets each byte
/// over 127 as "=" and two hexadecimal digits, "CONCEI=80=C7O MARIA", which
/// keeps the folders and tells apart the names the archive tells apart.
enum ZipNeutralExpansion {

    /// What unzip ends with in the same cases, which its callers know.
    enum Status {
        static let whole: Int32 = 0
        /// The password does not open some of the entries.
        static let partlyOpened: Int32 = 1
        /// With a password, also what a wrong one leaves when it passes the
        /// one byte ZIP checks it by, as it does once in 256.
        static let damaged: Int32 = 2
        /// Damaged past an entry the password opened: it is not the password.
        static let damagedNotThePassword: Int32 = 3
        /// An entry is encrypted and no password was given.
        static let passwordNeeded: Int32 = 5
        /// A file libarchive has no way to give stayed behind.
        static let incomplete: Int32 = 11
        static let diskFull: Int32 = 50
        static let stopped: Int32 = 80
        static let unsupportedMethod: Int32 = 81
        static let wrongPassword: Int32 = 82
    }

    /// Expands `archive`, of `entries` entries, into `destination`, made if
    /// missing, and answers what unzip would end with; nil when libarchive is
    /// not there. As with unzip, the entries the password does not open are left
    /// out, no entry is written outside `destination`, and `continuing` is
    /// called on the calling thread about every 20 ms; false stops the
    /// expansion. A symbolic link is not made, and nothing is left of an entry
    /// that fails. libarchive reads nothing after data that does not
    /// decompress: the entries after it do not come out.
    static func extract(_ archive: String, entries: Int, to destination: String, password: String?, continuing: () -> Bool) -> Int32? {
        guard let password, !password.isEmpty else {
            return expand(archive, entries: entries, to: destination, password: nil, continuing: continuing)?.status
        }
        // One form at a time: the check of one byte takes the wrong form for
        // the right one as often as it does a wrong password.
        var doubtful = false
        let forms = ZipPassword.forms(password)
        for (index, form) in forms.enumerated() {
            guard let expansion = expand(archive, entries: entries, to: destination, password: form, continuing: continuing) else { return nil }
            let status = expansion.status
            guard [Status.partlyOpened, Status.damaged, Status.wrongPassword].contains(status) else { return status }
            doubtful = doubtful || status == Status.damaged
            guard index + 1 < forms.count else { return status == Status.wrongPassword && doubtful ? Status.damaged : status }
            for file in expansion.files { unlink(file) }
        }
        return nil
    }

    /// One pass over the archive, and the files it made.
    private static func expand(_ archive: String, entries: Int, to destination: String, password: [UInt8]?,
                               continuing: () -> Bool) -> (status: Int32, files: [String])? {
        guard let library = LibArchive.shared, let reader = library.new() else { return nil }
        defer { _ = library.free(reader) }
        // libarchive gives a name marked as UTF-8 only in a locale that has it.
        // Of this thread alone: the process keeps its own.
        let locale = newlocale(LC_CTYPE_MASK, "UTF-8", nil)
        let previous = uselocale(locale)
        defer {
            uselocale(previous)
            if let locale { freelocale(locale) }
        }
        do {
            try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return (Status.diskFull, [])
        }
        // The reader that goes by the archive's directory: without one the
        // archive was cut short, and is refused as unzip refuses it.
        guard library.supportZipDirectory(reader) == LibArchive.ok else { return nil }
        if let password {
            _ = (password + [0]).withUnsafeBufferPointer { bytes in
                bytes.withMemoryRebound(to: CChar.self) { library.addPassword(reader, $0.baseAddress) }
            }
        }
        guard library.open(reader, archive, 65_536) == LibArchive.ok else { return (Status.damaged, []) }

        var outcome = Outcome()
        var turn = Turn()
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        // The directory says how many there are: a reader that fails without
        // getting any further does not keep this going.
        for position in 0 ... entries {
            guard turn.goesOn(continuing) else { return (Status.stopped, outcome.files) }
            var entry: OpaquePointer?
            let header = library.nextHeader(reader, &entry)
            if header == LibArchive.end { break }
            // Not all came out: never told as an archive expanded whole.
            guard position < entries else {
                outcome.fail(Status.damaged)
                break
            }
            guard header >= LibArchive.warning, let entry else {
                outcome.fail(library.failure(of: reader))
                if header == LibArchive.fatal { break }
                continue
            }
            let name = library.path(entry).map { Array(UnsafeBufferPointer(start: $0, count: strlen($0))).map { UInt8(bitPattern: $0) } } ?? []
            let type = mode_t(library.type(entry)) & S_IFMT
            // Without its attributes, a folder of an archive with "\" between
            // folders is known by its name alone.
            if type == S_IFDIR || name.last == UInt8(ascii: "/") || (name.last == UInt8(ascii: "\\") && library.size(entry) == 0) {
                // No folder has contents: a file whose name ends in "\", which
                // libarchive takes for one. Not told as an archive expanded whole.
                if library.size(entry) > 0 { outcome.leftFiles = true }
                if makeFolders(components(of: name), in: destination) == ENOSPC { return (Status.diskFull, outcome.files) }
                continue
            }
            guard type == S_IFREG || type == 0 else { continue }

            let encrypted = library.isEncrypted(entry) != 0
            if encrypted && password == nil {
                outcome.passwordNeeded = true
                continue
            }
            // Read before the file is made: a wrong password shows here.
            var count = library.read(reader, &buffer, buffer.count)
            if count < 0 {
                outcome.fail(encrypted ? library.failure(ofEncrypted: reader) : library.failure(of: reader))
                if count == Int(LibArchive.fatal) { break }
                continue
            }
            guard let (descriptor, path) = makeFile(components(of: name), in: destination) else { return (Status.diskFull, outcome.files) }
            var written = true
            let hasContents = count > 0
            while count > 0 {
                written = write(buffer, count, to: descriptor)
                guard written, turn.goesOn(continuing) else { break }
                count = library.read(reader, &buffer, buffer.count)
            }
            let modified = timespec(tv_sec: library.modified(entry), tv_nsec: 0)
            if modified.tv_sec > 0 { futimens(descriptor, [modified, modified]) }
            // What a volume of the network could not keep is told here.
            written = close(descriptor) == 0 && written
            if !written || turn.stopped || count < 0 { unlink(path) }
            if !written { return (Status.diskFull, outcome.files) }
            if turn.stopped { return (Status.stopped, outcome.files) }
            if count < 0 {
                outcome.fail(library.failure(of: reader))
                if count == Int(LibArchive.fatal) { break }
            } else {
                outcome.files.append(path)
                outcome.passwordOpened = outcome.passwordOpened || (encrypted && hasContents)
            }
        }
        return (outcome.status, outcome.files)
    }

    /// What became of the entries read so far.
    private struct Outcome {
        var files: [String] = []
        var passwordNeeded = false
        var leftFiles = false
        /// An encrypted entry came out whole.
        var passwordOpened = false
        private var refusedPassword = false
        private var failure: Int32?

        mutating func fail(_ status: Int32) {
            if status == Status.wrongPassword { refusedPassword = true } else if failure == nil { failure = status }
        }

        var status: Int32 {
            if let failure { return failure == Status.damaged && passwordOpened ? Status.damagedNotThePassword : failure }
            if passwordNeeded { return Status.passwordNeeded }
            if refusedPassword { return !files.isEmpty ? Status.partlyOpened : Status.wrongPassword }
            return leftFiles ? Status.incomplete : Status.whole
        }
    }

    /// Asks `continuing` at most every 20 ms, and never again once it said no.
    private struct Turn {
        private var due = ContinuousClock.now
        private(set) var stopped = false

        mutating func goesOn(_ continuing: () -> Bool) -> Bool {
            if !stopped, ContinuousClock.now >= due {
                stopped = !continuing()
                due = ContinuousClock.now + .milliseconds(20)
            }
            return !stopped
        }
    }

    // MARK: Names

    /// The folders and the file of an entry's name, each fit for a file:
    /// without the root, "." and "..", which would leave the destination.
    static func components(of name: [UInt8]) -> [String] {
        name.split(separator: UInt8(ascii: "/")).filter { $0 != [0x2e] && $0 != [0x2e, 0x2e] }.map(neutral)
    }

    /// The name when it is valid UTF-8, else with its bytes over 127 written
    /// in ASCII, and "=" too, so that two names never become one.
    static func neutral(_ component: some Collection<UInt8>) -> String {
        if let valid = String(validating: component, as: UTF8.self) { return valid }
        return component.reduce(into: "") { name, byte in
            if byte < 0x80 && byte != UInt8(ascii: "=") {
                name.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                name += "=" + (byte < 0x10 ? "0" : "") + String(byte, radix: 16, uppercase: true)
            }
        }
    }

    // MARK: Files

    /// Makes the folders in `root`, one inside the other; errno of the first
    /// that could not be made, 0 when all are there.
    private static func makeFolders(_ names: some Collection<String>, in root: String) -> Int32 {
        var path = root
        for name in names {
            path += "/" + name
            if mkdir(path, 0o755) != 0 && errno != EEXIST { return errno }
        }
        return 0
    }

    /// A new file for the entry and its path; nil when the volume does not
    /// take it. When only its name is refused, because it is too long, not one
    /// of the volume's or that of another entry on a volume that ignores case,
    /// the file gets a name of its own in `root`, with the same extension.
    private static func makeFile(_ names: [String], in root: String) -> (descriptor: Int32, path: String)? {
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        var failure = names.isEmpty ? EINVAL : makeFolders(names.dropLast(), in: root)
        if failure == 0 {
            let path = root + "/" + names.joined(separator: "/")
            let descriptor = open(path, flags, 0o644)
            if descriptor >= 0 { return (descriptor, path) }
            failure = errno
        }
        guard [EILSEQ, EINVAL, ENAMETOOLONG, EEXIST, ENOTDIR, EISDIR].contains(failure) else { return nil }
        let fileExtension = ((names.last ?? "") as NSString).pathExtension
        let keepsExtension = !fileExtension.isEmpty && fileExtension.utf8.count <= 16 && fileExtension.utf8.allSatisfy { $0 > 0x20 && $0 < 0x7f }
        let path = root + "/" + UUID().uuidString + (keepsExtension ? "." + fileExtension : "")
        let descriptor = open(path, flags, 0o644)
        return descriptor >= 0 ? (descriptor, path) : nil
    }

    private static func write(_ buffer: [UInt8], _ count: Int, to descriptor: Int32) -> Bool {
        buffer.withUnsafeBytes { bytes in
            var offset = 0
            while offset < count {
                let written = Darwin.write(descriptor, bytes.baseAddress! + offset, count - offset)
                if written < 0 && errno == EINTR { continue }
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }
}

/// The functions of /usr/lib/libarchive.2.dylib used here. The macOS SDK has
/// the library without its headers, so they are found by name in the library
/// the system installs, and the module needs no C target of its own.
private struct LibArchive: Sendable {
    static let end: Int32 = 1, ok: Int32 = 0, warning: Int32 = -20, fatal: Int32 = -30

    typealias Reader = OpaquePointer
    typealias Entry = OpaquePointer

    let new: @convention(c) () -> Reader?
    let free: @convention(c) (Reader) -> Int32
    let supportZipDirectory: @convention(c) (Reader) -> Int32
    let addPassword: @convention(c) (Reader, UnsafePointer<CChar>?) -> Int32
    let open: @convention(c) (Reader, UnsafePointer<CChar>, Int) -> Int32
    let nextHeader: @convention(c) (Reader, UnsafeMutablePointer<Entry?>) -> Int32
    let read: @convention(c) (Reader, UnsafeMutableRawPointer, Int) -> Int
    private let errorText: @convention(c) (Reader) -> UnsafePointer<CChar>?
    let path: @convention(c) (Entry) -> UnsafePointer<CChar>?
    let type: @convention(c) (Entry) -> mode_t
    let size: @convention(c) (Entry) -> Int64
    let modified: @convention(c) (Entry) -> time_t
    let isEncrypted: @convention(c) (Entry) -> Int32

    static let shared = LibArchive()

    private init?() {
        guard let library = dlopen("/usr/lib/libarchive.2.dylib", RTLD_LAZY | RTLD_LOCAL) else { return nil }
        func function<T>(_ name: String, _: T.Type = T.self) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let new: @convention(c) () -> Reader? = function("archive_read_new"),
              let free: @convention(c) (Reader) -> Int32 = function("archive_read_free"),
              let supportZipDirectory: @convention(c) (Reader) -> Int32 = function("archive_read_support_format_zip_seekable"),
              let addPassword: @convention(c) (Reader, UnsafePointer<CChar>?) -> Int32 = function("archive_read_add_passphrase"),
              let open: @convention(c) (Reader, UnsafePointer<CChar>, Int) -> Int32 = function("archive_read_open_filename"),
              let nextHeader: @convention(c) (Reader, UnsafeMutablePointer<Entry?>) -> Int32 = function("archive_read_next_header"),
              let read: @convention(c) (Reader, UnsafeMutableRawPointer, Int) -> Int = function("archive_read_data"),
              let errorText: @convention(c) (Reader) -> UnsafePointer<CChar>? = function("archive_error_string"),
              let path: @convention(c) (Entry) -> UnsafePointer<CChar>? = function("archive_entry_pathname"),
              let type: @convention(c) (Entry) -> mode_t = function("archive_entry_filetype"),
              let size: @convention(c) (Entry) -> Int64 = function("archive_entry_size"),
              let modified: @convention(c) (Entry) -> time_t = function("archive_entry_mtime"),
              let isEncrypted: @convention(c) (Entry) -> Int32 = function("archive_entry_is_data_encrypted") else { return nil }
        self.new = new
        self.free = free
        self.supportZipDirectory = supportZipDirectory
        self.addPassword = addPassword
        self.open = open
        self.nextHeader = nextHeader
        self.read = read
        self.errorText = errorText
        self.path = path
        self.type = type
        self.size = size
        self.modified = modified
        self.isEncrypted = isEncrypted
    }

    /// What the last failure is for unzip. libarchive tells a method it does
    /// not have only in its text.
    func failure(of reader: Reader) -> Int32 {
        let text = errorText(reader).map { String(cString: $0) } ?? ""
        return text.contains("nsupported") ? ZipNeutralExpansion.Status.unsupportedMethod : ZipNeutralExpansion.Status.damaged
    }

    /// The same for the first bytes of an encrypted entry, where libarchive
    /// refuses the password, which it tells only in its text ("Incorrect
    /// passphrase").
    func failure(ofEncrypted reader: Reader) -> Int32 {
        let text = errorText(reader).map { String(cString: $0) } ?? ""
        return text.contains("assphrase") ? ZipNeutralExpansion.Status.wrongPassword : failure(of: reader)
    }
}
