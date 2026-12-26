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

import AVFoundation
import CoreMedia
import Foundation

/// One tick per encoded frame. A fixed 600 Hz clock would round the period
/// of rates such as 29 frames per second at every presentation timestamp.
public struct MovieTiming: Sendable {
    /// The rate of the images, whether the movie has them all or not.
    public let framesPerSecond: CMTimeScale
    /// How many images each frame stands for: a movie that has one image in
    /// `step` shows each for as long as the images it stands for, and lasts as
    /// long as the exam. The duration is exact, which a divided rate is not.
    public let step: Int
    public var frameDuration: CMTime { CMTime(value: CMTimeValue(step), timescale: framesPerSecond) }
    /// The frames the movie has in a second.
    public var encodedFramesPerSecond: Double { Double(framesPerSecond) / Double(step) }

    public init(framesPerSecond rate: Int, step: Int = 1) {
        framesPerSecond = rate > 0 ? (CMTimeScale(exactly: rate) ?? 10) : 10
        self.step = max(step, 1)
    }

    /// The step that shortens `count` images to at most `limit` frames: a
    /// series that reaches the limit is halved until it fits. A limit of two
    /// frames or less is none.
    public static func step(shortening count: Int, to limit: Int) -> Int {
        guard limit > 2, count >= limit else { return 1 }
        var step = 2
        while (count + step - 1) / step > limit { step *= 2 }
        return step
    }
}

/// The container of an exported movie, as the extension of its file says it:
/// MPEG-4 for .mp4, QuickTime for .mov and any other.
public enum MovieContainer {
    public static func fileType(of file: URL) -> AVFileType {
        file.pathExtension.lowercased() == "mp4" ? .mp4 : .mov
    }
}

// The rules of the browser's export and sending functions that need no
// AppKit, database or DICOM toolkit: how names become folder and file names
// (and DICOMDIR components), where a movie export records its files, the
// arguments given to /usr/bin/zip, which series an export leaves out, and
// what the e-mail sheets accept.

/// Folder and file names of the exports.
public enum ExportNaming {

    /// +replaceNotAdmitted:preserveHyphens: — spaces become underscores, and
    /// . , ^ / \ | - : * < > ? # % are removed (the hyphen is kept when asked).
    /// Searched as NSString does with no options, character by character.
    public static func replacingNotAdmitted(_ name: String, preserveHyphens: Bool) -> String {
        let text = NSMutableString(string: name)
        func replace(_ target: String, _ replacement: String) {
            text.replaceOccurrences(of: target, with: replacement, options: [], range: NSRange(location: 0, length: text.length))
        }
        replace(" ", "_")
        for removed in [".", ",", "^", "/", "\\", "|"] { replace(removed, "") }
        if !preserveHyphens { replace("-", "") }
        for removed in [":", "*", "<", ">", "?", "#", "%"] { replace(removed, "") }
        return text as String
    }

    /// The name of a patient's or study's folder, or of a series' files, in an
    /// export of images or movies: in ASCII when that loses no letter, as such
    /// names always were ("João Conceição" is Joao_Conceicao), else as it is
    /// written, since a name in Cyrillic, Arabic, Chinese, Korean or Japanese
    /// has nothing left in ASCII and every patient got the same folder. When
    /// nothing readable is left, the patient ID, and "AAA" without one.
    public static func mediaName(_ name: String?, patientID: String? = nil) -> String {
        let own = readableMediaName(name ?? "")
        if own.contains(where: { $0 != "_" }) { return own }
        let identifier = readableMediaName(patientID ?? "")
        if identifier.contains(where: { $0 != "_" }) { return identifier }
        return own.isEmpty ? "AAA" : own
    }

    private static func readableMediaName(_ name: String) -> String {
        // As NSString converts it, accents taken off: String's own conversion marks what it loses with another byte.
        let ascii = (name as NSString).data(using: String.Encoding.ascii.rawValue, allowLossyConversion: true).map { String(decoding: $0, as: UTF8.self) } ?? ""
        // A letter with no equivalent becomes a question mark.
        func questions(_ text: String) -> Int { text.unicodeScalars.count { $0 == "?" } }
        if questions(ascii) <= questions(name) { return replacingNotAdmitted(ascii, preserveHyphens: false) }

        // By scalar too: a separator that carries a combining mark is not found as a character.
        let refused = CharacterSet.controlCharacters.union(.newlines).union(CharacterSet(charactersIn: "/:"))
        let kept = String(String.UnicodeScalarView(name.precomposedStringWithCanonicalMapping.unicodeScalars.filter { !refused.contains($0) }))
        // A file name has 255 bytes, some of them for what the export adds to this one.
        var room = 200
        return String(replacingNotAdmitted(kept, preserveHyphens: false).prefix { character in
            room -= String(character).utf8.count
            return room >= 0
        })
    }

    /// The name of the file that shows an encapsulated PDF in another
    /// application, from the title of the document: one name, never a path,
    /// whatever the title holds. "/" and ":" become hyphens ("Report
    /// 10/12/2026"), the empty, "." and ".." parts between them go, control
    /// characters and line breaks become spaces, and no dot is left in front,
    /// which would hide the file. The name ends in ".pdf" and fits in the 255
    /// bytes of a file name, counted with its accents apart, as the file
    /// system may be given them. "PDFFile.pdf" when nothing is left.
    public static func pdfFile(title: String?) -> String {
        let breaks = CharacterSet.newlines.union(CharacterSet(charactersIn: "\u{0}"..."\u{1F}")).union(CharacterSet(charactersIn: "\u{7F}"..."\u{9F}"))
        let line = (title ?? "").components(separatedBy: breaks).joined(separator: " ")
        let parts = line.components(separatedBy: CharacterSet(charactersIn: "/:")).map { $0.trimmingCharacters(in: .whitespaces) }
        var name = String(parts.filter { !["", ".", ".."].contains($0) }.joined(separator: "-").drop { $0 == "." || $0.isWhitespace })
        var ending = ".pdf"
        if name.lowercased().hasSuffix(ending) {
            ending = String(name.suffix(ending.count))
            name.removeLast(ending.count)
        }
        var room = 255 - ending.utf8.count
        name = String(name.prefix { character in
            room -= String(character).decomposedStringWithCanonicalMapping.utf8.count
            return room >= 0
        }).trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? "PDFFile" : name) + ending
    }

    /// Keep the usual abbreviation for long names. Bound the final ASCII
    /// spelling too, since uppercasing can expand a single character.
    public static func dicomdirComponent(_ text: String, truncate: Bool) -> String {
        let source = text as NSString
        let short = truncate && source.length > 8 ? source.substring(to: 7) : text
        let ascii = ((short as NSString).uppercased as NSString).data(using: String.Encoding.ascii.rawValue, allowLossyConversion: true) ?? Data()
        let component = NSMutableString(data: ascii, encoding: String.Encoding.ascii.rawValue).map { $0 as String } ?? ""
        let allowed = component.replacingOccurrences(of: " ", with: "_").utf8.filter {
            (65...90).contains($0) || (48...57).contains($0) || $0 == UInt8(ascii: "_")
        }
        return String(decoding: allowed.prefix(8), as: UTF8.self)
    }

    /// The patient folder of a DICOM export: the patient name (DICOMDIR: its
    /// component), "unnamed"/"UNNAMED" when nothing is left.
    public static func patientFolder(name: String?, addDICOMDIR: Bool) -> String {
        let name = (name ?? "").isEmpty ? "unnamed" : name!
        let component = addDICOMDIR ? dicomdirComponent(name, truncate: true) : replacingNotAdmitted(name, preserveHyphens: true)
        return component.isEmpty ? (addDICOMDIR ? "UNNAMED" : "unnamed") : component
    }

    /// The study folder of a DICOM export: "name - ID" (DICOMDIR: the ID's
    /// component), "unnamed" and "0" standing for what is missing or empty.
    public static func studyFolder(name: String?, id: String?, addDICOMDIR: Bool) -> String {
        let name = (name ?? "").isEmpty ? "unnamed" : name!
        var studyID = replacingNotAdmitted(id ?? "0", preserveHyphens: !addDICOMDIR)
        var studyName = replacingNotAdmitted(name, preserveHyphens: !addDICOMDIR)
        if studyID.isEmpty { studyID = "0" }
        if studyName.isEmpty { studyName = "unnamed" }
        if addDICOMDIR {
            let component = dicomdirComponent(studyID, truncate: true)
            // The study folder and the directory file share the same parent.
            return component.isEmpty || component == "DICOMDIR" ? "0" : component
        }
        return "\(studyName) - \(studyID)"
    }

    /// The series folder of a DICOM export: "name_number" (DICOMDIR: the
    /// number), "series" for no name and "unnamed" when nothing is left.
    /// `number` is the series number as text ("0" when there is none).
    public static func seriesFolder(name: String?, number: String, addDICOMDIR: Bool) -> String {
        let name = (name ?? "").isEmpty ? "series" : name!
        var seriesName = replacingNotAdmitted(name, preserveHyphens: !addDICOMDIR)
        if seriesName.isEmpty { seriesName = "unnamed" }
        if addDICOMDIR {
            let component = dicomdirComponent(number, truncate: false)
            return component.isEmpty ? "0" : component
        }
        return replacingNotAdmitted(seriesName, preserveHyphens: true) + "_" + number
    }

    /// The file of an exported image: IM-<series>-<image>.<extension>, or
    /// <series><image> in a DICOMDIR export when each fits in four digits.
    /// Every 32-bit pattern fits in seven base-36 digits. A letter keeps
    /// these alternatives separate from the usual numeric file IDs.
    public static func imageFile(folder: String, seriesCount: Int32, imageNumber: Int32, pathExtension: String, addDICOMDIR: Bool) -> String {
        guard addDICOMDIR else { return String(format: "%@/IM-%4.4d-%4.4d.%@", folder, seriesCount, imageNumber, pathExtension) }
        if (0...9999).contains(seriesCount), (0...9999).contains(imageNumber) {
            return String(format: "%@/%4.4d%4.4d", folder, seriesCount, imageNumber)
        }
        return folder + "/I" + String(UInt32(bitPattern: imageNumber), radix: 36, uppercase: true)
    }

    /// The `attempt`th file (2, 3…) of an image whose name is taken; the
    /// first one, renamed afterwards for ordinary exports, is attempt 1.
    /// Keep trying distinct file IDs even for large or negative numbers.
    public static func imageFile(folder: String, seriesCount: Int32, imageNumber: Int32, pathExtension: String, addDICOMDIR: Bool, attempt: Int32) -> String {
        guard addDICOMDIR else { return String(format: "%@/IM-%4.4d-%4.4d-%4.4d.%@", folder, seriesCount, imageNumber, attempt, pathExtension) }
        if (0...9999).contains(imageNumber), (1...9999).contains(attempt) {
            return String(format: "%@/%4.4d%d", folder, imageNumber, attempt)
        }
        let candidate = UInt32(bitPattern: imageNumber) &+ UInt32(bitPattern: attempt)
        return folder + "/R" + String(candidate, radix: 36, uppercase: true)
    }
}

/// Where a movie (QuickTime/HTML) export records the files of each series.
public enum MovieExportPaths {

    /// +setPath:relativeTo:forSeriesId:kind:toSeriesPaths: — the path, less
    /// as many characters as `directory` has and a leading "/", under
    /// paths[seriesID][kind]. Nothing is recorded without a dictionary.
    public static func record(_ path: String, relativeTo directory: String, seriesID: Int32, kind: String, in seriesPaths: NSMutableDictionary?) {
        guard let seriesPaths else { return }
        var relative = (path as NSString).replacingCharacters(in: NSRange(location: 0, length: (directory as NSString).length), with: "") as NSString
        if relative.character(at: 0) == UInt16(UInt8(ascii: "/")) {
            relative = relative.replacingCharacters(in: NSRange(location: 0, length: 1), with: "") as NSString
        }
        let key = NSNumber(value: seriesID)
        let pathsForSeries: NSMutableDictionary
        if let existing = seriesPaths[key] as? NSMutableDictionary {
            pathsForSeries = existing
        } else {
            pathsForSeries = NSMutableDictionary()
            seriesPaths[key] = pathsForSeries
        }
        pathsForSeries[kind] = relative
    }
}

/// Only the DICOM export panel offers a ZIP with an optional password.
/// Callers requesting protection must keep that intent even if their
/// password is missing, so the export can reject the request.
public enum DICOMExportPackage: Equatable, Sendable {
    case folders
    case zip
    case protectedZIP(password: String, strongEncryption: Bool)

    /// A missing field cannot authorize a plain ZIP. An empty one can.
    public static func fromPanel(zip: Bool, password: String?, strongEncryption: Bool) -> Self? {
        guard zip else { return .folders }
        guard let password else { return nil }
        guard !password.isEmpty else { return .zip }
        return .protectedZIP(password: password, strongEncryption: strongEncryption)
    }
}

/// The arguments the exports give /usr/bin/zip, for the archives without a
/// password: it is never an argument, which any process of the machine can
/// read (`ps`), and an encrypted archive is made without zip
/// (`ZipEncryptedArchive`).
public enum ZipCommand {

    /// Files at the archive's root (-j), in groups of `chunkSize`.
    public static let chunkSize = 1000

    /// Whether a password asks for an encrypted archive.
    public static func encrypts(_ password: String?) -> Bool {
        !(password ?? "").isEmpty
    }

    /// The files of an archive without folders, each once, with the name each
    /// one takes in it: its own, or, when a file before it has that name
    /// whatever its case, the name with a number that no other file has:
    /// SE1/IM1 and SE2/IM1 are IM1 and IM1-2.
    public static func flatEntries(_ files: [String]) -> [(file: String, name: String)] {
        var found = Set<String>()
        let distinct = files.filter { found.insert($0).inserted }
        var reserved = Set(distinct.map { ($0 as NSString).lastPathComponent.lowercased() })
        var given = Set<String>()
        var next: [String: Int] = [:]
        return distinct.map { file in
            let name = (file as NSString).lastPathComponent
            let key = name.lowercased()
            if given.insert(key).inserted { return (file, name) }
            // The last number of an identifier is no extension.
            let pathExtension = (name as NSString).pathExtension
            let hasExtension = !pathExtension.allSatisfy(\.isNumber)
            let stem = hasExtension ? (name as NSString).deletingPathExtension : name
            var number = next[key] ?? 2
            var candidate: String
            repeat {
                candidate = "\(stem)-\(number)" + (hasExtension ? "." + pathExtension : "")
                number += 1
            } while !reserved.insert(candidate.lowercased()).inserted
            next[key] = number
            return (file, candidate)
        }
    }

    /// The command for one group of files stored without their folders.
    public static func flatArguments(archive: String, files: [String]) -> [String] {
        ["-q", "-j", archive] + files
    }

    /// The command for items of one folder, stored under their names, run in
    /// that folder (-r). The names come from the patients', and one may start
    /// with a hyphen, which zip would read as an option: "./" in front, which
    /// zip leaves out of the entry, makes each a path.
    public static func recursiveArguments(archive: String, names: [String]) -> [String] {
        ["-q", "-r", archive] + names.map { "./" + $0 }
    }

    /// The ranges of the groups of `count` files.
    public static func chunks(count: Int) -> [Range<Int>] {
        stride(from: 0, to: count, by: chunkSize).map { $0..<min($0 + chunkSize, count) }
    }

    /// The names of the items when all exist and share the first one's
    /// folder; nil otherwise (nothing is archived).
    public static func entryNames(_ items: [String], exists: (String) -> Bool) -> [String]? {
        guard let first = items.first else { return nil }
        let parent = (first as NSString).deletingLastPathComponent
        var names: [String] = []
        for item in items {
            guard exists(item), ((item as NSString).deletingLastPathComponent as NSString).isEqual(to: parent) else { return nil }
            names.append((item as NSString).lastPathComponent)
        }
        return names
    }
}

/// The series a DICOM export leaves out unless "Add ROIs" is on: the
/// private SR series, by name or by series number.
public enum ExportSeriesFilter {

    public static let privateSeries: [(name: String, number: String)] = [
        ("OsiriX ROI SR", "5002"), ("OsiriX Report SR", "5003"), ("OsiriX Annotations SR", "5004"),
        (SelectionImages.noAutodeletionName, String(SelectionImages.noAutodeletionID)), ("OsiriX WindowsState SR", "5006"),
    ]

    /// One predicate per private series, applied one after the other.
    public static func predicates() -> [NSPredicate] {
        privateSeries.map { NSPredicate(format: "!(series.name CONTAINS[c] %@) AND !(series.id == %@)", $0.name, $0.number) }
    }

    /// The images of those series, for a medium that must not identify the
    /// patient: their content does, whatever their header says. Any series may
    /// have one of the numbers, so the number tells only one of a structured
    /// report class (`reportClasses`): a series of pictures numbered 5003 is
    /// not left out of the medium. A series whose class the database does not
    /// have is told by its name.
    public static func ownReports(reportClasses: [String]) -> NSPredicate {
        let report = NSPredicate(format: "series.seriesSOPClassUID IN %@", reportClasses)
        let reportOrUnknown = NSCompoundPredicate(orPredicateWithSubpredicates: [NSPredicate(format: "series.seriesSOPClassUID == nil"), report])
        return NSCompoundPredicate(orPredicateWithSubpredicates: privateSeries.flatMap { own in
            [NSCompoundPredicate(andPredicateWithSubpredicates: [NSPredicate(format: "series.name CONTAINS[c] %@", own.name), reportOrUnknown]),
             NSCompoundPredicate(andPredicateWithSubpredicates: [NSPredicate(format: "series.id == %ld", (own.number as NSString).integerValue), report])]
        })
    }
}

/// What the e-mail sheets accept.
public enum EmailSheetRules {

    /// The archive password of "Send by e-mail" has 8 characters at least.
    public static let minimumPasswordLength = 8

    public static func acceptsPassword(_ password: String?) -> Bool {
        ((password ?? "") as NSString).length >= minimumPasswordLength
    }

    /// The answer to the notification sheet.
    public enum NotificationRecipients: Equatable {
        /// No user selected and no address typed.
        case noneSelected
        /// The typed address has no "@".
        case missingAt
        /// What comes before the "@" has fewer than 2 characters.
        case nameTooShort
        /// The selected users, and a new user for the typed address, if any.
        case accepted(newUserEmail: String?)
    }

    /// Selected users and a typed address, without the spaces around it (taken
    /// when longer than 3 characters).
    public static func notificationRecipients(selectedUsers: Int, typedAddress: String?) -> NotificationRecipients {
        let typed = (typedAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines) as NSString
        if selectedUsers == 0 && typed.length <= 3 { return .noneSelected }
        guard typed.length > 3 else { return .accepted(newUserEmail: nil) }
        let at = typed.range(of: "@")
        guard at.location != NSNotFound else { return .missingAt }
        guard (typed.substring(to: at.location) as NSString).length >= 2 else { return .nameTooShort }
        return .accepted(newUserEmail: typed as String)
    }
}
