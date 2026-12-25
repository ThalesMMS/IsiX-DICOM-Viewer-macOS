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

import Foundation

/// What the browser does with each file or folder dropped on it, opened with
/// "Import..." or handed to it by another application.
public enum DroppedItem: Equatable, Sendable {
    /// Left alone: hidden, missing, or an application bundle.
    case ignore
    /// A folder whose files are each looked at in turn.
    case folder
    /// An XML WADO manifest, as Weasis writes them: its images are downloaded.
    case wadoManifest
    /// A `.dcmURLs` list of WADO URLs, one per line: downloaded, then deleted
    /// if all of them arrived.
    case wadoURLList
    /// A ZIP archive: expanded into the database's import folder.
    case archive
    /// A DICOMDIR: the files it lists are imported.
    case dicomdir
    /// Imported as it is.
    case file
}

/// The decision for one path, without touching the file system: the caller
/// says whether it exists and is a folder, and how to recognise an archive.
public enum DroppedPathRule {
    /// A path dropped or opened by the user. A folder named `.pages` or `.app`
    /// is a document or an application, not a folder of images: the first is
    /// imported as a file, the second ignored.
    public static func item(forDroppedPath path: String, exists: Bool, isDirectory: Bool,
                            isArchive: (String) -> Bool) -> DroppedItem {
        let name = (path as NSString).lastPathComponent
        if isHidden(name) || exists == false { return .ignore }
        let pathExtension = (path as NSString).pathExtension
        if isDirectory && pathExtension != "pages" && pathExtension != "app" { return .folder }
        if pathExtension == "xml" { return .wadoManifest }
        if pathExtension == "dcmURLs" { return .wadoURLList }
        if isArchive(path) { return .archive }
        if isDICOMDIR(name) { return .dicomdir }
        if pathExtension == "app" { return .ignore }
        return .file
    }

    /// A name starting with a dot, or no name at all.
    public static func isHidden(_ name: String) -> Bool {
        let units = name.utf16
        return units.first.map { $0 == UInt16(UInt8(ascii: ".")) } ?? true
    }

    /// `DICOMDIR`, or `DICOMDIR.` as some media name it, in any case.
    public static func isDICOMDIR(_ name: String) -> Bool {
        let upper = (name as NSString).uppercased
        return upper == "DICOMDIR" || upper == "DICOMDIR."
    }
}

/// The walk through a dropped folder, in the order the file system lists it.
///
/// An application bundle inside the folder is skipped: once a folder named
/// `.app` is listed, the files listed after it whose relative path starts with
/// its relative path are ignored, until one that does not.
public struct DroppedFolderWalk: Sendable {
    private var skippedPrefix: String?

    public init() {}

    /// One entry of the folder: `relativePath` as the enumerator lists it,
    /// `path` the full path.
    public mutating func item(forRelativePath relativePath: String, path: String, isRegularFile: Bool,
                              isArchive: (String) -> Bool) -> DroppedItem {
        guard isRegularFile else {
            if (relativePath as NSString).pathExtension == "app" {
                skippedPrefix = relativePath
            }
            return .ignore
        }
        if let prefix = skippedPrefix, relativePath.utf16.starts(with: prefix.utf16) {
            return .ignore
        }
        skippedPrefix = nil
        let name = (path as NSString).lastPathComponent
        if DroppedPathRule.isHidden(name) { return .ignore }
        if (path as NSString).pathExtension == "dcmURLs" { return .wadoURLList }
        if isArchive(path) { return .archive }
        if DroppedPathRule.isDICOMDIR(name) { return .dicomdir }
        return .file
    }
}

/// One thing to do for a dropped path.
public struct DroppedAction: Equatable, Sendable {
    public let item: DroppedItem
    public let path: String

    public init(_ item: DroppedItem, _ path: String) {
        self.item = item
        self.path = path
    }
}

/// Everything to do for the paths dropped together, in order: each path,
/// and for a folder each file in it as the file system lists it. A `.dcmURLs`
/// list found in a folder is the list itself, never the folder: its download
/// deletes the list when all of it arrived.
///
/// `continuing` is asked before each path and each entry of a folder, with
/// how many things there are to do so far; false ends the walk there, for a
/// caller that then does none of them.
public enum DroppedItemsPlan {
    public static func actions(forDroppedPaths paths: [String], fileManager: FileManager = .default,
                               continuing: (_ found: Int) -> Bool = { _ in true }, isArchive: (String) -> Bool) -> [DroppedAction] {
        var actions: [DroppedAction] = []
        for path in paths {
            guard continuing(actions.count) else { break }
            var isDirectory: ObjCBool = false
            let exists = DroppedPathRule.isHidden((path as NSString).lastPathComponent) == false
                && fileManager.fileExists(atPath: path, isDirectory: &isDirectory)
            let item = DroppedPathRule.item(forDroppedPath: path, exists: exists, isDirectory: isDirectory.boolValue,
                                            isArchive: isArchive)
            switch item {
            case .ignore:
                continue
            case .folder:
                guard let entries = fileManager.enumerator(atPath: path) else { continue }
                var walk = DroppedFolderWalk()
                while continuing(actions.count), let relativePath = entries.nextObject() as? String {
                    let itemPath = (path as NSString).appendingPathComponent(relativePath)
                    let isRegular = (entries.fileAttributes?[.type] as? String) == FileAttributeType.typeRegular.rawValue
                    let entry = walk.item(forRelativePath: relativePath, path: itemPath, isRegularFile: isRegular,
                                          isArchive: isArchive)
                    if entry != .ignore {
                        actions.append(DroppedAction(entry, itemPath))
                    }
                }
            default:
                actions.append(DroppedAction(item, path))
            }
        }
        return actions
    }

    /// The files to import, each once, where it came first: a DICOMDIR names
    /// again the files of the folder it is in, and a folder may be dropped with
    /// files of its own.
    public static func withoutRepeats(_ files: [String]) -> [String] {
        var seen = Set<String>()
        return files.filter { seen.insert(($0 as NSString).standardizingPath).inserted }
    }
}

/// A DICOMDIR that gave no file to import, and why: chosen alone in the App
/// Sandbox, it is the one file of its folder the application may read, and the
/// images it names are beside it.
public struct DicomdirRefusal: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// Its folder may not be read.
        case noAccess
        /// None of the files it names is in its folder.
        case filesNotFound
    }

    public let dicomdir: String
    public let reason: Reason

    /// nil when it gave files. `listingError` is what the listing of its
    /// folder failed with, nil when the folder was read.
    public init?(_ dicomdir: String, files: Int, listingError: (any Error)?) {
        guard files == 0 else { return nil }
        self.dicomdir = dicomdir
        reason = listingError.map(Self.deniesAccess) == true ? .noAccess : .filesNotFound
    }

    private static func deniesAccess(_ error: any Error) -> Bool {
        if (error as? CocoaError)?.code == .fileReadNoPermission { return true }
        return [.EPERM, .EACCES].contains((error as? POSIXError)?.code)
    }

    /// Whether the user is told: not when the other files of its folder were
    /// given with it, as they are imported whatever it names.
    public func isTold(amid actions: [DroppedAction]) -> Bool {
        let folder = (dicomdir as NSString).deletingLastPathComponent + "/"
        return !actions.contains { $0.item == .file && $0.path.hasPrefix(folder) }
    }
}

/// A `.dcmURLs` list: one URL per line. The web portal ends its lines in CR,
/// others in LF or CRLF, and a text may mix them; the spaces around a line and
/// the empty lines are no part of the list.
public struct DownloadURLList: Equatable, Sendable {
    /// What is downloaded, in the order of the list.
    public let urls: [URL]
    /// The lines that are not URLs. They do not keep the others from being
    /// downloaded.
    public let refused: [String]

    /// The list `text` holds; nil is a list that could not be read.
    public init(text: String?) {
        var urls: [URL] = [], refused: [String] = []
        for line in Self.lines(of: text) {
            // Any text makes a relative URL; one that is downloaded has a scheme.
            if let url = URL(string: line), url.scheme != nil { urls.append(url) } else { refused.append(line) }
        }
        (self.urls, self.refused) = (urls, refused)
    }

    public static func lines(of text: String?) -> [String] {
        (text ?? "").components(separatedBy: CharacterSet(charactersIn: "\r\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Nothing in it: it could not be read, or has no line.
    public var isEmpty: Bool { urls.isEmpty && refused.isEmpty }

    /// Whether the list has nothing more to give and is deleted: each of its
    /// lines was a URL and all of them `arrived`. Otherwise it is kept, to be
    /// opened again.
    public func isSpent(arrived: Bool) -> Bool { arrived && !urls.isEmpty && refused.isEmpty }
}

/// When an archive being imported needs a password, from `unzip`'s status.
public enum ArchivePasswordRule {
    /// Without a password, `unzip` reports an encrypted archive as 5 (missing
    /// input) and a refused password as 82. Other failures are errors.
    public static func needsPassword(afterStatus status: Int32) -> Bool {
        return status == 5 || status == 82
    }

    /// After a password was given: also 1, when only the encrypted entries of a
    /// mixed archive fail, and 2, when a wrong password passed ZIP's short
    /// header check and failed decompression or its CRC. A damaged archive also
    /// ends with 2: when the user gave the same password again (`repeated`), it
    /// is not the password, and the reason is told instead of asking for ever.
    public static func needsPasswordAgain(afterStatus status: Int32, repeated: Bool = false) -> Bool {
        return status == 5 || status == 82 || status == 1 || (status == 2 && !repeated)
    }
}

/// Why a ZIP archive was not expanded, read from `unzip`'s termination
/// status, for the alert that refuses it: "could not be prepared" alone left
/// the user, and whoever they wrote to, nothing to go by.
public enum ArchiveExpansionFailure: Equatable, Sendable {
    /// The archive is damaged or cut short (2, 3, 9, 51).
    case damaged
    /// The disk filled up (50).
    case diskFull
    /// A compression or encryption method `unzip` does not have (81).
    case unsupportedMethod
    /// `unzip` ended well or with warnings, and files are missing or empty
    /// (0, 1, 11).
    case incomplete
    /// Anything else, and `unzip` that did not run (-1).
    case other

    public init(unzipStatus status: Int32) {
        switch status {
        case 2, 3, 9, 51: self = .damaged
        case 50: self = .diskFull
        case 81: self = .unsupportedMethod
        case 0, 1, 11: self = .incomplete
        default: self = .other
        }
    }
}

/// Whether files imported from outside the database are copied into it or
/// only linked, under the "Copy files" preference (`COPYDATABASE`) and its
/// mode (`COPYDATABASEMODE`).
public enum DatabaseCopyRule {
    /// The modes of `COPYDATABASEMODE`.
    public static let always = 0, cdOnly = 1, notMainDrive = 2, ask = 3

    public enum Decision: Equatable, Sendable {
        case copy
        case link
        /// The user is asked to copy, link or cancel.
        case askUser
    }

    /// Only the data folder owns the files the index may store by basename,
    /// replace or discard. The configured folder itself may be a resolved
    /// volume link. A link below it must never give the index ownership of
    /// its target, nor may a similarly named folder or a parent traversal.
    public static func isManagedFile(_ path: String?, in dataDirectory: String?) -> Bool {
        managedPath(path, in: dataDirectory, allowMissing: false)
    }

    private static func managedPath(_ path: String?, in dataDirectory: String?, allowMissing: Bool) -> Bool {
        guard let path, var directory = dataDirectory, directory.hasPrefix("/"), !path.utf8.contains(0) else { return false }
        while directory.hasSuffix("/") { directory.removeLast() }
        guard !directory.isEmpty, path.utf8.starts(with: (directory + "/").utf8) else { return false }

        let relative = (path as NSString).substring(from: directory.utf16.count + 1)
        let components = (relative as NSString).pathComponents.filter { $0 != "." && $0 != "/" }
        guard !components.isEmpty, !components.contains("..") else { return false }
        for (index, component) in components.enumerated() {
            directory += "/" + component
            var info = stat()
            guard lstat((directory as NSString).fileSystemRepresentation, &info) == 0 else { return allowMissing && errno == ENOENT }
            let expected = index == components.count - 1 ? S_IFREG : S_IFDIR
            guard info.st_mode & S_IFMT == expected else { return false }
        }
        return true
    }

    /// Whether an image already indexed keeps the file the database holds for
    /// it when another file of the same image arrives. Only a file of the data
    /// folder takes the place of one: a link would leave the image depending
    /// on a medium or a folder that can go away, and the copy, which nothing
    /// would name any more, would be deleted. When the stored file is missing
    /// or is itself a link, the file that arrives is taken.
    public static func keepsStoredCopy(_ storedFile: String?, whenManagedFileArrives arrivingIsManaged: Bool, in dataDirectory: String?) -> Bool {
        !arrivingIsManaged && isManagedFile(storedFile, in: dataDirectory)
    }

    /// Whether an image already indexed takes the file that arrives for it because
    /// its own is a link, to a file outside the data folder, and the one that
    /// arrives is a copy inside it: that copy is the only one the database has.
    public static func takesPlaceOfLink(_ storedFile: String?, isInDatabaseFolder: Bool, whenManagedFileArrives arrivingIsManaged: Bool,
                                        in dataDirectory: String?) -> Bool {
        arrivingIsManaged && !isInDatabaseFolder && storedFile?.isEmpty == false && !isManagedFile(storedFile, in: dataDirectory)
    }

    /// Whether a file that arrives under the identifiers of a stored one is
    /// another file and not a copy of it, for identifiers that come from a name.
    /// False when either is missing, or they are the same file.
    public static func isOtherContent(_ arrivingFile: String, thanStored storedFile: String?) -> Bool {
        let files = FileManager.default
        guard let storedFile, storedFile != arrivingFile, files.fileExists(atPath: storedFile), files.fileExists(atPath: arrivingFile) else { return false }
        return !files.contentsEqual(atPath: storedFile, andPath: arrivingFile)
    }

    public static func filesOutside(dataDirectory: String, in paths: [String]) -> [String] {
        // Copy planning also accepts prospective paths. Indexing and deletion
        // require a regular file that is still present.
        paths.filter { !managedPath($0, in: dataDirectory, allowMissing: true) }
    }

    /// Of the files and folders `given` to an import, those that `linked`, the
    /// files it indexed where they are, are or lie in: what has to be read
    /// again after the application is opened again. What only gave files that
    /// were copied, or none, is left out.
    public static func origins(_ given: [String], ofLinked linked: [String]) -> [String] {
        func plain(_ path: String) -> String { path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path }
        let wanted = Set(given.map(plain))
        var found = Set<String>()
        for file in linked {
            var path = file
            while !wanted.contains(path) {
                let parent = (path as NSString).deletingLastPathComponent
                if parent.isEmpty || parent == path { break }
                path = parent
            }
            if wanted.contains(path) { found.insert(path) }
        }
        return given.filter { found.contains(plain($0)) }
    }

    /// `firstPath` is the first file of the import, which stands for all of
    /// them; `isOnCD` is asked only in the CD mode. Into a shared database
    /// (`isShared`) the files are always copied, whatever the preference: what
    /// goes to its server is the copy, and a link would name a file of this
    /// computer in the index of another.
    public static func decision(copyEnabled: Bool, mode: Int, hasFilesOutside: Bool, firstPath: String,
                                isShared: Bool = false, isOnCD: (String) -> Bool) -> Decision {
        if isShared { return hasFilesOutside ? .copy : .link }
        guard copyEnabled && hasFilesOutside else { return .link }
        switch mode {
        case notMainDrive:
            // "/Volumes/<name>/..." is a file on anything but the boot volume.
            let components = (firstPath as NSString).pathComponents
            return components.count > 1 && (components[1] as NSString).uppercased == "VOLUMES" ? .copy : .link
        case cdOnly:
            return isOnCD(firstPath) ? .copy : .link
        case ask:
            return .askUser
        default:
            return .copy
        }
    }
}

/// The extension a file gets in the database's data folder.
public enum DataFileExtension {
    /// A file copied in by an import: DICOM files, files without an
    /// extension and extensions that are not three or four characters long
    /// become `dcm`.
    public static func forImportedFile(pathExtension: String, isDICOM: Bool) -> String {
        let length = (pathExtension as NSString).length
        if isDICOM || length == 0 || length > 4 || length < 3 { return "dcm" }
        return pathExtension
    }

    /// A linked file copied in on request: DICOM files and files without an
    /// extension become `dcm`.
    public static func forLinkedFile(pathExtension: String, isDICOM: Bool) -> String {
        if isDICOM || (pathExtension as NSString).length == 0 { return "dcm" }
        return pathExtension
    }
}

/// How often an import that reports batch after batch refreshes the study
/// list and the album counts: the first report of a quiet period at once,
/// then at most every `listInterval` and `albumsInterval` seconds, with a
/// last refresh for the end of a burst.
public enum ImportRefreshSchedule {
    public static let listInterval: TimeInterval = 5
    public static let albumsInterval: TimeInterval = 20

    /// Seconds to wait before the refresh; zero or less means now.
    public static func wait(lastRefresh: TimeInterval, interval: TimeInterval, now: TimeInterval) -> TimeInterval {
        return lastRefresh + interval - now
    }
}
