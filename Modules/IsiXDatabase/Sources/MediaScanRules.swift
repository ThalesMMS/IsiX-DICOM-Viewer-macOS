/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation

/// What the scan of a medium decides without reading a file: which files it
/// opens, which DICOMDIR it reads, and how a DICOMDIR record becomes an entry
/// of the database (its file, file type and series identity).
///
/// The strings are compared as Foundation compares them (literal, UTF-16), as
/// the scan always did.
public enum MediaScanRules {

    /// Extensions of files the scan does not open, compared lowercased.
    static let skippedExtensions: [String] = ["jpg", "tif", "jpeg", "tiff", "mp4", "mov", "avi",
                                              "html", "doc", "docx", "txt", "exe"]

    /// Why the scan leaves a file unopened.
    public enum SkipRule: Sendable {
        /// A picture, a movie, a document or an executable, by its extension.
        case fileType
        /// Under a Weasis folder.
        case weasis
        /// A hidden file, or one in a hidden folder.
        case hidden
        /// The content of a macOS application.
        case application
    }

    /// The rule that leaves a file unopened; nil when it is read. `relativePath`
    /// starts below the root of the medium, whose own name decides nothing. A
    /// folder is judged by its whole name: a patient's may have ".app" inside.
    public static func skipRule(forFileAt relativePath: String) -> SkipRule? {
        let fileExtension = lowercasedExtension(relativePath as NSString)
        if skippedExtensions.contains(where: { fileExtension.isEqual(to: $0) }) { return .fileType }
        let components = (relativePath as NSString).components(separatedBy: "/") as [NSString]
        if components.dropLast().contains(where: { ($0.lowercased as NSString).isEqual(to: "weasis") }) { return .weasis }
        if components.contains(where: { $0.hasPrefix(".") }) { return .hidden }
        if components.contains(where: { lowercasedExtension($0).isEqual(to: "app") }) { return .application }
        return nil
    }

    private static func lowercasedExtension(_ path: NSString) -> NSString {
        (path.pathExtension as NSString).lowercased as NSString
    }

    /// The files a scan left unopened, counted by rule for its line of the log.
    public struct SkippedFiles: Sendable {
        private var counts: [SkipRule: Int] = [:]

        public init() {}

        public mutating func add(_ rule: SkipRule) { counts[rule, default: 0] += 1 }

        public var summary: String {
            func count(_ rule: SkipRule) -> Int { counts[rule] ?? 0 }
            return "not opened: \(count(.application)) in applications, \(count(.hidden)) hidden, "
                + "\(count(.weasis)) of Weasis, \(count(.fileType)) of other file types"
        }
    }

    /// Whether a file the scan recognised as DICOM is itself a DICOMDIR, which
    /// is not imported as an image.
    public static func isDicomdirName(_ path: String) -> Bool {
        (((path as NSString).lastPathComponent as NSString).lowercased as NSString).range(of: "dicomdir").length != 0
    }

    /// The DICOMDIR of a medium: the shortest of the paths whose file name is
    /// DICOMDIR or DICOMDIR. in any case; the first one listed among equals.
    public static func dicomdir(in paths: [String]) -> String? {
        var candidate: String? = nil
        for path in paths {
            let name = ((path as NSString).lastPathComponent as NSString).uppercased as NSString
            if name.isEqual(to: "DICOMDIR") || name.isEqual(to: "DICOMDIR.") {
                if candidate == nil || (candidate! as NSString).length > (path as NSString).length {
                    candidate = path
                }
            }
        }
        return candidate
    }

    /// The files listed on a medium, found by their path whatever its case and
    /// its extension. Made once for all the references of a DICOMDIR: going
    /// through the list for each takes a time that grows with its square.
    public struct ListedFiles {
        /// The paths of each key, in the order they were listed.
        private var paths: [String: [String]] = [:]

        public init(_ listed: [String]) {
            for path in listed { paths[Self.key(path), default: []].append(path) }
        }

        private static func key(_ path: String) -> String {
            (path as NSString).deletingPathExtension.folding(options: .caseInsensitive, locale: nil)
        }

        fileprivate func equivalents(of path: String) -> [String] { paths[Self.key(path)] ?? [] }
    }

    /// The listed path a DICOMDIR reference that does not exist means: the
    /// first of `files` equal to it, ignoring case and the extension of both.
    public static func listedPath(matching path: String, in files: ListedFiles, fileSet: FileSetDirectory? = nil) -> String? {
        files.equivalents(of: path).first { fileSet?.contains($0) ?? true }
    }

    /// Which of the files a DICOMDIR names are not among those `listed` on the
    /// medium, each once: neither the path itself nor, ignoring case, the same
    /// name with or without an extension, or with another. An extension that is
    /// a number tells one file from the next, as in names made of a UID.
    public static func missingFiles(named: [String], listed: [String]) -> [String] {
        func upper(_ path: String) -> String { path.uppercased().trimmingSuffix(".") }
        func cut(_ path: String) -> String { (path as NSString).deletingPathExtension }
        func isNumbered(_ path: String) -> Bool {
            let pathExtension = (path as NSString).pathExtension
            return !pathExtension.isEmpty && pathExtension.allSatisfy(\.isNumber)
        }
        let files = listed.map(upper)
        let whole = Set(files), bare = Set(files.map(cut)), names = Set(files.filter { !isNumbered($0) }.map(cut))
        var seen = Set<String>()
        return named.filter { name in
            let path = upper(name)
            guard seen.insert(path).inserted else { return false }
            return !whole.contains(path) && !bare.contains(path) && !whole.contains(cut(path))
                && (isNumbered(path) || !names.contains(cut(path)))
        }
    }

    /// Whether the entry at `index` is the only one of its series: no other
    /// entry has the same series ID. An entry without one is alone.
    public static func isOnlyEntryOfItsSeries(at index: Int, seriesIDs: [String?]) -> Bool {
        guard let seriesID = seriesIDs[index] else { return true }
        for (other, otherID) in seriesIDs.enumerated() where other != index {
            if let otherID, (otherID as NSString).isEqual(to: seriesID) { return false }
        }
        return true
    }

    /// Whether the file of the multi-frame entry at `index` is read, instead of
    /// being indexed as its DICOMDIR record says. The number of frames is
    /// optional in the record: without one (0) the entry would be one still
    /// image, however many files its series has. With one, some DICOMDIRs still
    /// describe a multi-frame file that is alone in its series as one image.
    public static func readsFile(ofMultiframeEntryAt index: Int, numberOfFrames: Int, seriesIDs: @autoclosure () -> [String?]) -> Bool {
        numberOfFrames < 1 || isOnlyEntryOfItsSeries(at: index, seriesIDs: seriesIDs())
    }

    // MARK: - What the scan does with what it found

    /// The MOUNT preference, and the tags of the dialog's buttons: ask, or copy
    /// the medium into the database, or ignore it; any other value browses it.
    public static let askMode = -1
    public static let copyMode = 1
    public static let ignoreMode = 2

    /// Whether the files of the medium are read, past its DICOMDIR: always when
    /// the DICOMDIR is not used; when it named nothing, or named some and may
    /// not be all, as the preferences say.
    public static func readsMedium(usesDicomdir: Bool, namedByIndex: Int, readIfIndexIsEmpty: Bool,
                                   readBeyondIndex: Bool) -> Bool {
        !usesDicomdir || (namedByIndex == 0 && readIfIndexIsEmpty) || (namedByIndex != 0 && readBeyondIndex)
    }

    /// Whether the DICOMDIR is left out for the files a full parse of it found:
    /// more than twice its entries.
    public static func trustsParseOverEntries(parsedFiles: Int, entries: Int) -> Bool {
        parsedFiles > entries * 2
    }

    /// What the scan of a medium found on it.
    public enum MediumContent: Sendable, Equatable {
        /// Nothing could be read: the App Sandbox keeps the medium from the
        /// application until the user chooses it in a panel.
        case notPermitted
        case withoutImages
        case withImages
    }

    /// What a scan that indexed `images` found. A medium the sandbox keeps
    /// (`isKept`) lists no file, as an empty one does, and is not one.
    public static func content(isKept: Bool, images: Int) -> MediumContent {
        if images > 0 { return .withImages }
        return isKept ? .notPermitted : .withoutImages
    }

    /// Whether the user is asked what to do with the medium.
    public static func asksWhatToDo(mountMode: Int, commandDown: Bool) -> Bool {
        mountMode == askMode || commandDown
    }

    /// Whether the medium is ejected after a copy: only a copy that finished,
    /// only a volume, not a folder expanded from an archive on it, and only
    /// when no file of it was `lost`, damaged or not copied: with the medium
    /// at hand the user can still try again.
    public static func ejectsAfterCopy(isVolume: Bool, ejectPreference: Bool, copyStopped: Bool, lostFiles: Int) -> Bool {
        isVolume && ejectPreference && !copyStopped && lostFiles == 0
    }

    /// Whether an import that the user asked to eject its medium does it: a
    /// copy, without a file that failed or was refused as damaged.
    public static func ejectsAfterImport(asked: Bool, copied: Bool, failedCopies: Int, ejectPreference: Bool) -> Bool {
        failedCopies == 0 && asked && copied && ejectPreference
    }

    /// Whether the files are validated before they are indexed: on a medium
    /// that takes too long, so never there.
    public static func validatesBeforeIndexing(preference: Bool, mountedVolume: Bool) -> Bool {
        preference && !mountedVolume
    }

    // MARK: - A DICOMDIR record as a database entry

    /// The longest path a referenced file may have (MAXPATHLEN).
    public static let maximumPathLength = 1024

    /// A Referenced File ID names a relative path under the DICOMDIR folder.
    /// Some media use slashes in place of the DICOM component delimiter.
    public static func referencedFilePath(_ fileID: String, basePath: String) -> String? {
        let components = fileID.split(omittingEmptySubsequences: false) { $0 == "\\" || $0 == "/" }
        guard !components.isEmpty, !fileID.utf8.contains(0),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return (basePath as NSString).appendingPathComponent(components.joined(separator: "/"))
    }

    /// Whether a referenced file's path is short enough to be imported.
    public static func acceptsReferencedFilePath(_ path: String) -> Bool {
        (path as NSString).length < maximumPathLength
    }

    /// Resolve both the root and each existing candidate so a symbolic link
    /// inside a DICOM file-set cannot refer to a file outside it.
    public struct FileSetDirectory {
        private let rootPrefix: String

        public init?(_ directory: String) {
            guard let root = Self.canonicalPath(directory) else { return nil }
            rootPrefix = root.hasSuffix("/") ? root : root + "/"
        }

        public func contains(_ path: String) -> Bool {
            guard let resolved = Self.canonicalPath(path) else { return false }
            return resolved != "/" && resolved.utf8.starts(with: rootPrefix.utf8)
        }

        private static func canonicalPath(_ path: String) -> String? {
            guard !path.utf8.contains(0), let resolved = realpath((path as NSString).fileSystemRepresentation, nil)
            else { return nil }
            defer { free(resolved) }
            return FileManager.default.string(withFileSystemRepresentation: resolved, length: strlen(resolved))
        }
    }

    /// "DICOMMPEG2" for both MPEG-2 syntaxes, Main Level and High Level, which
    /// the viewer decodes neither of; "DICOM" otherwise.
    public static func fileType(forTransferSyntax transferSyntax: String?) -> String {
        switch transferSyntax {
        case "1.2.840.10008.1.2.4.100", "1.2.840.10008.1.2.4.101",
             "1.2.840.10008.1.2.4.100.1", "1.2.840.10008.1.2.4.101.1":
            return "DICOMMPEG2"
        default:
            return "DICOM"
        }
    }

    /// The series ID of an entry, the key the index groups the entries of a
    /// series by: the series number, zero-padded to eight digits, a space and
    /// the series UID ("(null)" when there is none); the series UID alone when
    /// there is no series number.
    ///
    /// A multi-frame file is a series of its own, so that its frames do not
    /// merge with another file's: "<series UID>-<SOP instance UID>" takes the
    /// place of the series UID in its key, a missing UID reading "(null)", as
    /// Foundation formats nil. The split lives in the key alone. The DICOM
    /// identifier stored beside it is the record's Series Instance UID as it
    /// is: it is what a query about the series is answered with, and a UI
    /// value holds 64 characters of digits and dots, not two UIDs and a hyphen.
    public static func seriesID(seriesNumber: String?, seriesInstanceUID: String?, sopInstanceUID: String?,
                                numberOfFrames: Int) -> String? {
        let grouped = numberOfFrames > 1 ? "\(seriesInstanceUID ?? "(null)")-\(sopInstanceUID ?? "(null)")"
                                         : seriesInstanceUID
        guard let seriesNumber else { return grouped }
        return String(format: "%8.8d %@", (seriesNumber as NSString).intValue, grouped ?? "(null)")
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}
