//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import CryptoKit
import Foundation

/// The name of a study's report file in the reports folder.
///
/// An order can ask for several procedures, so studies of one patient can have
/// the same accession number, and many have the same Study ID. The names given
/// before were made of the patient and of one of the two, and gave those
/// studies one file. The name given now says the study. The files with a former
/// name stay as they are: the index has the path of each, and one the index
/// lost is given back only while a single study can claim it.
public enum ReportFileName {
    /// The longest name in UTF-8, which leaves room for a number and an
    /// extension in the 255 bytes a volume takes.
    static let longest = 240

    /// The name of the report of a study with an accession number: the patient
    /// and the accession number, which people read, and a digest of the Study
    /// Instance UID, always the same for the same study.
    public static func name(patientAndAccession: String, studyInstanceUID: String) -> String {
        let digest = digest(ofStudy: studyInstanceUID)
        var readable = patientAndAccession
        while readable.utf8.count + 1 + digest.utf8.count > longest { readable.removeLast() }
        return "\(readable)-\(digest)"
    }

    private static func digest(ofStudy uid: String) -> String {
        SHA256.hash(data: Data(uid.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// What says the study in the name of a report file: the digest of its
    /// Study Instance UID or, without an accession number, the UID itself.
    public static func keys(ofStudy uid: String) -> [String] {
        [digest(ofStudy: uid), uid]
    }

    /// What may say the study in the name `name` of a report file, to look for
    /// among the keys of the studies: its last part, or the one before a number
    /// that `unused` added. The patient before it is no matter: the name of the
    /// file stays when the patient is corrected.
    public static func keys(inFileNamed name: String) -> [String] {
        let parts = (withoutImportIdentifiers(name) as NSString).deletingPathExtension.split(separator: "-")
        guard parts.count > 1, let last = parts.last else { return [] }
        let isNumbered = parts.count > 2 && last.allSatisfy { ("0"..."9").contains($0) }
        return [String(last)] + (isNumbered ? [String(parts[parts.count - 2])] : [])
    }

    /// The name a document had before it came in an SR: the import of a report
    /// puts an identifier and a dash before the name of the document in it, and
    /// former versions put another when the document came back in an SR.
    public static func withoutImportIdentifiers(_ name: String) -> String {
        var rest = Substring(name)
        while let dash = rest.index(rest.startIndex, offsetBy: 36, limitedBy: rest.endIndex), dash < rest.endIndex, rest[dash] == "-",
              UUID(uuidString: String(rest[..<dash])) != nil {
            rest = rest[rest.index(after: dash)...]
        }
        return String(rest)
    }

    /// The name of the file of a report that comes in an SR as `name`: a new
    /// identifier, so that it takes the place of no other file, and the name
    /// the document had before. The identifiers of former imports go: one more
    /// each time a report went to another computer and back made a name no
    /// volume takes.
    public static func imported(_ name: String) -> String {
        "\(UUID().uuidString)-\(beforeImports(name))"
    }

    /// The name of a document without what an import puts before it, short
    /// enough for that: the same for all the files made from one document.
    public static func beforeImports(_ name: String) -> String {
        shortened(withoutImportIdentifiers(name), to: 255 - 37)
    }

    /// `name` with at most `limit` bytes, decomposed as the file system may get
    /// it. The end of what is readable goes: what says the study and the
    /// extension stay.
    private static func shortened(_ name: String, to limit: Int) -> String {
        func isTooLong(_ name: String) -> Bool { name.decomposedStringWithCanonicalMapping.utf8.count > limit }
        guard isTooLong(name) else { return name }
        let pathExtension = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var end = keys(inFileNamed: name).reversed().map { "-" + $0 }.joined()
        if !stem.hasSuffix(end) || isTooLong(end + end) { end = "" }
        var readable = String(stem.dropLast(end.count))
        if !pathExtension.isEmpty { end += "." + pathExtension }
        while !readable.isEmpty && isTooLong(readable + end) { readable.removeLast() }
        return readable + end
    }

    /// Where a new report goes: `path`, or the first number after its name that
    /// is free. What is already there is a report of somebody, or was: a new
    /// one never takes its place.
    public static func unused(_ path: String, fileExists: (String) -> Bool) -> String {
        guard fileExists(path) else { return path }
        let name = (path as NSString).deletingPathExtension, pathExtension = (path as NSString).pathExtension
        var number = 2
        while fileExists("\(name)-\(number).\(pathExtension)") { number += 1 }
        return "\(name)-\(number).\(pathExtension)"
    }

    /// Whether a file with the former name `name`, which no other study has as
    /// its report, is of the study that looks for it: `others` are the former
    /// names of the other studies of the patient. In doubt it is not. A study
    /// without a report gets its own back from its SR; one given the report of
    /// another shows it, and archives it, as its own.
    public static func isOfOneStudy(formerName name: String, others: [String]) -> Bool {
        !others.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }
}

/// The studies of an index that have a report file.
public enum ReportFileUse {
    /// Whether a study of `context`, other than `study`, has the file at `path`
    /// as its report. The file is looked for by its name: the index keeps a
    /// report inside the database relative to it, and a shared database keeps
    /// its copy in another folder. When the index cannot be read it has one:
    /// who asks is about to remove the file or to give it to a study.
    public static func isUsed(_ path: String, besides study: NSManagedObject? = nil, in context: NSManagedObjectContext) -> Bool {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Study")
        request.predicate = NSPredicate(format: "reportURL ENDSWITH[cd] %@", "/" + (path as NSString).lastPathComponent)
        guard let studies = try? context.fetch(request) else { return true }
        return studies.contains { $0.objectID != study?.objectID }
    }

    /// The studies whose report has a name that begins with a hyphen and no SR.
    /// The name begins with the patient identifier, and that one with a hyphen
    /// when the name of the patient is not part of it: zip took such a name for
    /// options, and no SR was made. A report that is a web address is no file.
    public static var leftOutOfArchive: NSPredicate {
        NSPredicate(format: "hasDICOM == YES AND reportURL CONTAINS %@ AND NOT (reportURL BEGINSWITH %@) AND SUBQUERY(series, $s, $s.name == %@).@count == 0",
                    "/-", "http", "OsiriX Report SR")
    }

    /// Removes the file of a report that `study` no longer has, unless another
    /// study has it: studies with one accession number were given one file.
    public static func remove(_ path: String, besides study: NSManagedObject? = nil, in context: NSManagedObjectContext?) {
        if let context, isUsed(path, besides: study, in: context) { return }
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// A document a study had as its report, and has no more: an SR brought another.
public enum FormerReport {
    public enum Outcome: Equatable, Sendable {
        /// A study has it, or it is not there.
        case left
        case removed
        /// Nothing else had what it holds: it is in this copy.
        case recovered(String)
    }

    /// Takes the document at `path` out of the reports folder, unless a study
    /// has it. It goes when it holds what one of the `archived` digests
    /// (ReportContents) says a report SR of its study does. Any other holds
    /// text that is nowhere else, which an editor may have saved a moment ago,
    /// and is copied to `folder` first; when it cannot be, it stays.
    public static func retire(_ path: String, archived: Set<String>, recoveringIn folder: String, in context: NSManagedObjectContext) throws -> Outcome {
        let files = FileManager.default
        guard files.fileExists(atPath: path), !ReportFileUse.isUsed(path, in: context) else { return .left }
        if let contents = ReportContents.digest(ofPath: path), archived.contains(contents) {
            try files.removeItem(atPath: path)
            return .removed
        }
        let copy = try RecoveredReport.keep(path, in: folder)
        try files.removeItem(atPath: path)
        return .recovered(copy)
    }
}

/// What a report document holds, whatever the dates and the attributes of its
/// files say.
public enum ReportContents {
    /// A digest of the file at `path` or, for a package, of the name and the
    /// contents of every item in it. Nil when one of them cannot be read.
    public static func digest(ofPath path: String) -> String? {
        let files = FileManager.default
        var isPackage: ObjCBool = false
        guard files.fileExists(atPath: path, isDirectory: &isPackage) else { return nil }
        var hash = SHA256()
        if isPackage.boolValue {
            guard let items = try? files.subpathsOfDirectory(atPath: path) else { return nil }
            for item in items.sorted() {
                let itemPath = (path as NSString).appendingPathComponent(item)
                var isFolder: ObjCBool = false
                guard files.fileExists(atPath: itemPath, isDirectory: &isFolder) else { return nil }
                var contents = Data()
                if !isFolder.boolValue {
                    guard let read = files.contents(atPath: itemPath) else { return nil }
                    contents = read
                }
                // The lengths keep a name apart from the contents beside it.
                hash.update(data: Data("\(item.utf8.count) \(isFolder.boolValue) \(contents.count) \(item)".utf8))
                hash.update(data: contents)
            }
        } else {
            guard let contents = files.contents(atPath: path) else { return nil }
            hash.update(data: contents)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// The copies of a shared database's reports with changes it could not take:
/// their study is gone from it, or they could not be archived before it closed.
///
/// The document of a shared report lies in a temporary folder, which goes with
/// the database. What its archive brought to the other computer is safe there;
/// anything else the editor saved has nowhere to go but here.
///
/// An import keeps here, in the folder of its own database, the SR of a report
/// it replaced without knowing which of the two is the newer, and so do an
/// import and a rebuild a document that was replaced and is in no SR.
public enum RecoveredReport {
    /// The folder of the copies, inside the one of a database: the default one
    /// for the reports of a shared database, which has none here.
    public static let folderName = "RECOVERED REPORTS"

    /// Copies the document at `path` into `folder`, which is made when it is
    /// not there, and answers the path of the copy: the name of the document,
    /// or the first number after it that is free, so that no copy takes the
    /// place of an earlier one. A copy that fails leaves nothing behind.
    public static func keep(_ path: String, in folder: String) throws -> String {
        let files = FileManager.default
        try files.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let unfinished = (folder as NSString).appendingPathComponent("." + UUID().uuidString)
        defer { try? files.removeItem(atPath: unfinished) }
        try files.copyItem(atPath: path, toPath: unfinished)
        let copy = ReportFileName.unused((folder as NSString).appendingPathComponent((path as NSString).lastPathComponent),
                                         fileExists: files.fileExists(atPath:))
        try files.moveItem(atPath: unfinished, toPath: copy)
        return copy
    }

    /// When the user is told what became of the changes of a report.
    public enum Telling: Sendable, Equatable {
        case now, atNextLaunch
    }

    /// An alert that waits for an answer holds back the log out or the shut
    /// down the application quits for. With the changes safe in `copies` it is
    /// shown at the next launch. Without a copy it cannot wait: the document
    /// goes with the application, and this is the last moment to save it.
    public static func telling(ofCopies copies: [String], whileQuitting quitting: Bool) -> Telling {
        quitting && !copies.isEmpty ? .atNextLaunch : .now
    }
}
