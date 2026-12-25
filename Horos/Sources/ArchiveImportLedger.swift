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
import IsiXDatabase
import Synchronization

/// What became of an archive handed to the importer.
///
/// A `.zip` dropped in the incoming folder is moved aside, expanded into a
/// directory of the same name, and its entries are then imported one by one -
/// possibly spread over several scans, because a scan stops at a file count and
/// at a deadline. Each entry already ends with a line of its own saying whether
/// it was indexed, kept or removed. The archive itself ended with nothing: it
/// left the incoming folder, its expansion emptied out, and the directory was
/// deleted in silence. An archive holding no DICOM at all was therefore
/// indistinguishable, from the outside, from an archive that imported cleanly.
///
/// This keeps the running tally that lets the scan say, once the expansion is
/// exhausted, how many entries the archive held and what happened to them.
/// Tallies are keyed by the absolute path of the expanded directory, so two
/// databases importing archives of the same name do not share a count.
@objc(HorosArchiveImportLedger)
public final class ArchiveImportLedger: NSObject, Sendable {

    private struct Tally: Sendable {
        var entries = 0
        var dicom = 0
        var kept = 0
        var deleted = 0
        var nested = 0
    }

    /// Several import threads record into the same archive's tally.
    private let tallies = Mutex<[String: Tally]>([:])

    /// The importer runs on more than one `DicomDatabase` instance - a fresh
    /// independent database is created for each scan - so the tally cannot live
    /// on the instance that happens to be scanning.
    @objc public static let shared = ArchiveImportLedger()

    // MARK: - Recognising archives

    /// Whether `name` names an archive this importer expands.
    @objc public class func isArchiveName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ext == "zip" || ext == "osirixzip"
    }

    // MARK: - Judging an expansion

    /// Whether `/usr/bin/unzip`, ending with `status`, put the whole of
    /// `archive` into `destination`.
    ///
    /// 0 is a clean run. 1 is a run that only warned and extracted everything
    /// anyway: an entry stored under an absolute path, bytes before the
    /// archive, or `\` between folders, as some modality and PACS exporters
    /// write. A wrong password for some entries of a mixed archive also ends
    /// with 1, silently, after the other entries were extracted. So 1 counts
    /// only when every file the archive lists is there. Everything else is a
    /// failure.
    @objc(unzipExpandedWholeArchive:status:into:)
    public class func unzipExpandedWholeArchive(_ archive: String, status: Int32, into destination: String) -> Bool {
        if status == 0 { return true }
        guard status == 1, let listed = fileEntryCount(ofArchive: archive), listed > 0 else {
            return false
        }
        return extractedFileCount(in: destination) >= listed
    }

    /// The number of file entries `archive` lists, directories left out; `nil`
    /// when it cannot be listed.
    static func fileEntryCount(ofArchive archive: String) -> Int? {
        guard let literal = try? ZipLiteralPath(archive) else { return nil }
        defer { literal.remove() }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        // One line an entry, with the system it says it was made on (-s), and
        // neither the header nor the totals (--h-t).
        task.arguments = ["-s", "--h-t", literal.path]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        // Read before waiting: a long listing fills the pipe.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        // zipinfo warns with 1 about the same things unzip does.
        guard task.terminationStatus == 0 || task.terminationStatus == 1 else { return nil }
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .filter { !listsDirectory($0) }
            .count
    }

    /// Whether `line`, of `zipinfo -s`, lists an entry `unzip` makes a
    /// directory of and not a file.
    ///
    /// `unzip` goes by the name alone, whatever the entry's attributes and
    /// size: a name ending in `/` is a directory. A Windows tool may write `\`
    /// between folders, and `zipinfo` lists the name as stored, `ST_1\` for a
    /// folder. `unzip` turns every `\` of a name into `/` (warning, and ending
    /// with 1) only when the entry says it was made on a FAT system and its
    /// name holds no `/`; that is the one case where a name ending in `\`
    /// becomes a directory. Anywhere else `\` is a character of the name like
    /// another and the entry is extracted as a file, so it stays a file to
    /// look for: counting it out would let an archive pass with a file
    /// missing. A line that does not read as an entry counts as a file too.
    private static func listsDirectory(_ line: Substring) -> Bool {
        if line.hasSuffix("/") { return true }
        guard line.hasSuffix("\\") else { return false }
        // Permissions, version, system, size, flags, method, date, time, and
        // the name, which may hold spaces of its own.
        let fields = line.split(separator: " ", maxSplits: 8)
        return fields.count == 9 && fields[2] == "fat" && !fields[8].contains("/")
    }

    /// The number of items below `directory` that are not directories.
    static func extractedFileCount(in directory: String) -> Int {
        guard let items = FileManager.default.enumerator(
            at: URL(fileURLWithPath: directory), includingPropertiesForKeys: [.isDirectoryKey]) else {
            return 0
        }
        var count = 0
        for case let item as URL in items {
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true { count += 1 }
        }
        return count
    }

    /// The expanded archive an entry belongs to, given the entry's path relative
    /// to the incoming folder; `nil` when the entry is not inside one.
    ///
    /// Only the first component counts: an archive is expanded directly into the
    /// incoming folder, and an archive found *within* an archive is moved out and
    /// expanded beside it rather than in place.
    @objc public class func archiveComponent(ofRelativePath path: String) -> String? {
        let components = (path as NSString).pathComponents
        guard components.count > 1, let first = components.first, isArchiveName(first) else {
            return nil
        }
        return first
    }

    // MARK: - Recording

    private func bump(_ archive: String, _ change: (inout Tally) -> Void) {
        tallies.withLock { tallies in
            var tally = tallies[archive] ?? Tally()
            tally.entries += 1
            change(&tally)
            tallies[archive] = tally
        }
    }

    /// An entry that went into the database.
    @objc(recordIndexedEntryInArchive:)
    public func recordIndexedEntry(inArchive archive: String) {
        bump(archive) { $0.dicom += 1 }
    }

    /// An entry that is DICOM but was handed to the compression queue first. It
    /// comes back to the incoming folder afterwards, no longer inside the
    /// archive's directory, so it is counted here and not again later.
    @objc(recordQueuedEntryInArchive:)
    public func recordQueuedEntry(inArchive archive: String) {
        bump(archive) { $0.dicom += 1 }
    }

    /// An archive inside the archive. It gets a verdict of its own.
    @objc(recordNestedArchiveInArchive:)
    public func recordNestedArchive(inArchive archive: String) {
        bump(archive) { $0.nested += 1 }
    }

    /// An entry this database cannot index, preserved for inspection.
    @objc(recordKeptEntryInArchive:)
    public func recordKeptEntry(inArchive archive: String) {
        bump(archive) { $0.kept += 1 }
    }

    /// An entry this database cannot index, removed.
    @objc(recordDeletedEntryInArchive:)
    public func recordDeletedEntry(inArchive archive: String) {
        bump(archive) { $0.deleted += 1 }
    }

    // MARK: - Reporting

    /// Whether anything has been recorded against this archive.
    @objc(hasArchive:)
    public func hasArchive(_ archive: String) -> Bool {
        tallies.withLock { $0[archive] != nil }
    }

    /// The archive's closing line, which also discards the tally: the expansion
    /// is gone by the time this is asked for, and nothing can be added to it.
    ///
    /// `keptDirectoryName` is the folder unreadable files are preserved in, named
    /// so the reader knows where to look rather than being told only that
    /// something was kept.
    @objc(verdictForArchive:keptDirectoryName:)
    public func verdictForArchive(_ archive: String, keptDirectoryName: String) -> String {
        let tally = tallies.withLock { $0.removeValue(forKey: archive) } ?? Tally()

        let name = (archive as NSString).lastPathComponent

        guard tally.entries > 0 else {
            return "\(name): no entries"
        }

        var text = "\(name): \(ArchiveImportLedger.count(tally.entries, "entry", "entries"))"
        text += tally.dicom > 0 ? ", \(tally.dicom) DICOM" : ", no DICOM"

        var dispositions: [String] = []
        if tally.kept > 0 {
            dispositions.append("\(tally.kept) kept in \(keptDirectoryName)")
        }
        if tally.deleted > 0 {
            dispositions.append("\(tally.deleted) deleted")
        }
        if tally.nested > 0 {
            dispositions.append(ArchiveImportLedger.count(tally.nested, "nested archive", "nested archives")
                                + " expanded separately")
        }
        if !dispositions.isEmpty {
            text += "; " + dispositions.joined(separator: ", ")
        }
        return text
    }

    private class func count(_ n: Int, _ singular: String, _ plural: String) -> String {
        return "\(n) \(n == 1 ? singular : plural)"
    }
}
