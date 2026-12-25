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

/// The files an import looked at and did not index, and why.
///
/// `-[DicomDatabase addFilesAtPaths:…]` builds a dictionary for every path it is
/// given and drops the ones it cannot. The drop was silent unless the file was
/// already inside the database folder, so a medium carrying damaged files
/// produced a study with fewer images in it and nothing to say which files were
/// left out. Measured on a disc holding six good instances and five broken ones,
/// the import indexed seven and said nothing about the four it refused.
///
/// A file is refused for different reasons and they are not equally alarming: a
/// text file with a `.dcm` name is a labelling mistake, an empty one is a
/// transfer that never happened, and a DICOM the parser gives up on is a damaged
/// disc. So each refusal is looked at and named.
///
/// The files that could be DICOM and are damaged are told from the others: a
/// disc brings its viewer and its leaflets, and nothing is missing without them.
/// Its DICOMDIR, an index of the disc and no image, is not a refusal.
@objc(HorosImportRefusals)
public final class ImportRefusals: NSObject {

    private struct Refusal {
        let path: String
        let reason: String
        let isDamaged: Bool
    }

    private static let empty = "is empty", notRecognised = "was not recognised as DICOM", brokenLink = "is a link to nothing"
    /// The extensions that say that a file nothing recognises was meant to be DICOM.
    private static let dicomExtensions: Set<String> = ["dcm", "dicom", "ima"]

    /// How many are named before the rest are counted. A folder of a thousand
    /// snapshots should not print a thousand lines.
    private static let namedAtMost = 8

    private var refusals: [Refusal] = []
    private let lock = NSLock()

    /// How many files the import was given. Settable, because a scan only knows
    /// how many it opened once it has finished opening them.
    @objc public var considered: Int = 0

    /// The file each path came from, for the copies, to which the database
    /// gives a number for a name: the refusal names the file the person knows.
    let sources: [String: String]

    @objc public convenience init(considered: Int) {
        self.init(considered: considered, sources: [:])
    }

    init(considered: Int, sources: [String: String]) {
        self.considered = considered
        self.sources = sources
    }

    @objc public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return refusals.count
    }

    /// The files that are damaged or could not be read, as the person gave them.
    var damagedFiles: [String] {
        lock.lock(); defer { lock.unlock() }
        return refusals.filter(\.isDamaged).map(\.path)
    }

    /// Record a file that was not indexed, working out why from the file itself.
    @objc public func refuse(_ path: String) {
        if Self.isMediaDirectory(path) { return }
        let reason = ImportRefusals.reason(for: path)
        let name = (sources[path] ?? path) as NSString
        add(path, reason: reason, isDamaged: Self.isDamaged(reason, name: name.lastPathComponent))
    }

    /// Whether a file refused for `reason`, as `reason(for:)` gives it, could be
    /// DICOM. One that opens and has nothing of DICOM in it is another kind of
    /// file, unless its name says otherwise; so is an empty one, but for the
    /// names of the images on a medium, which have a number and no extension.
    /// A link to nothing says nothing of what it linked to.
    /// The index of a medium, a damaged one too, is no image.
    static func isDamaged(_ reason: String, name: String) -> Bool {
        if name.lowercased().contains("dicomdir") { return false }
        let pathExtension = (name as NSString).pathExtension.lowercased()
        if dicomExtensions.contains(pathExtension) { return true }
        if reason == empty { return pathExtension.allSatisfy(\.isNumber) && name.last?.isNumber == true }
        return reason != notRecognised && reason != brokenLink
    }

    /// A file that could not be read, for `reason`.
    func refuse(unreadable path: String, reason: String) {
        add(path, reason: reason, isDamaged: true)
    }

    /// The refusals of a part of the import.
    func include(_ part: ImportRefusals) {
        part.lock.lock()
        let others = part.refusals
        part.lock.unlock()
        lock.lock(); defer { lock.unlock() }
        refusals += others
    }

    private func add(_ path: String, reason: String, isDamaged: Bool) {
        lock.lock(); defer { lock.unlock() }
        refusals.append(Refusal(path: sources[path] ?? path, reason: reason, isDamaged: isDamaged))
    }

    /// Whether the file is the index of a medium, a DICOMDIR under any name:
    /// the class of its file meta information says so.
    static func isMediaDirectory(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 1024), head.count > 132, head[128..<132].elementsEqual("DICM".utf8) else { return false }
        return head.range(of: Data("1.2.840.10008.1.3.10".utf8)) != nil
    }

    /// The same, when the caller already knows why and the file cannot say it.
    ///
    /// A readable image refused because the database is set to index only DICOM
    /// is not an unreadable file, and calling it one would send someone looking
    /// for a fault in a file that has nothing wrong with it.
    @objc public func refuse(_ path: String, reason: String) {
        add(path, reason: reason, isDamaged: false)
    }

    /// Why a file that exists on a medium could not become an instance.
    ///
    /// The order matters: a link to nothing answers no to every other question,
    /// and an empty file has no magic to look for.
    @objc public static func reason(for path: String) -> String {
        let manager = FileManager.default
        if manager.fileExists(atPath: path) == false {
            // The enumerator listed it, so something is there - a link with
            // nothing behind it is the usual answer.
            if let _ = try? manager.destinationOfSymbolicLink(atPath: path) {
                return brokenLink
            }
            return "is no longer there"
        }
        let attributes = try? manager.attributesOfItem(atPath: path)
        if let size = attributes?[.size] as? Int, size == 0 {
            return empty
        }
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return "cannot be opened"
        }
        defer { try? handle.close() }
        // read(upToCount:) throws when the read fails; readData(ofLength:)
        // raised an exception Swift cannot catch.
        let head: Data
        do {
            head = try handle.read(upToCount: 132) ?? Data()
        } catch {
            return "cannot be read"
        }
        if head.count >= 132, head[128..<132].elementsEqual("DICM".utf8) {
            return "is DICOM the parser could not read"
        }
        // A file written without the 128-byte preamble is still DICOM, and the
        // parser is the one that decides. Saying "not DICOM" of a file the parser
        // refused for another reason would be wrong, so this only says what is
        // certain: no magic, and it was not indexed.
        return notRecognised
    }

    /// One line naming what was left out, the damaged files first, or an empty
    /// string when nothing was.
    @objc public var summary: String {
        lock.lock(); defer { lock.unlock() }
        guard refusals.isEmpty == false else { return "" }

        let named = (refusals.filter(\.isDamaged) + refusals.filter { !$0.isDamaged }).prefix(ImportRefusals.namedAtMost)
            .map { "\(($0.path as NSString).lastPathComponent) \($0.reason)" }
        var sentence = "\(refusals.count) of \(considered) "
                     + "file\(considered == 1 ? "" : "s") "
                     + "could not be indexed: " + named.joined(separator: ", ")
        guard refusals.count > named.count else { return sentence }
        sentence += ", and \(refusals.count - named.count) more"

        // The names stopped before the end, so say what kind of trouble this
        // medium has without listing the rest of it.
        var tally: [String: Int] = [:]
        for refusal in refusals { tally[refusal.reason, default: 0] += 1 }
        let counted = tally.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                           .map { "\($0.value) \($0.key)" }
        return sentence + " (" + counted.joined(separator: ", ") + ")"
    }
}
