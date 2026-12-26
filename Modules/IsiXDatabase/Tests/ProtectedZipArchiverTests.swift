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
import Testing
@testable import IsiXDatabase

/// A folder of its own for one test, removed at the end.
private final class Scratch {
    let root: String

    init() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("zip-archiver-" + UUID().uuidString)
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(atPath: root)
    }

    func path(_ component: String) -> String {
        (root as NSString).appendingPathComponent(component)
    }

    /// A folder holding image.txt.
    func folder(_ name: String, text: String = "synthetic archive bytes") throws -> String {
        let folder = path(name)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try text.write(toFile: (folder as NSString).appendingPathComponent("image.txt"), atomically: true, encoding: .utf8)
        return folder
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    func text(_ path: String) -> String? {
        try? String(contentsOfFile: path, encoding: .utf8)
    }

    /// Nothing left of the private folders zip wrote in.
    var stagingLeft: Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).contains { $0.hasPrefix(".horos-zip-") }
    }
}

/// What /usr/bin/zipinfo lists of an archive: one line per entry, its
/// encryption flag first (an uppercase letter when encrypted) and its name last.
private func entries(of archive: String) throws -> [(name: String, encrypted: Bool)] {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
    task.arguments = ["-l", archive]
    let output = Pipe()
    task.standardOutput = output
    try task.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
    return lines.compactMap { line in
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 10, let mode = fields.first, mode.hasPrefix("-") || mode.hasPrefix("d") else { return nil }
        // Field 5 is the text/binary and encryption flag pair, e.g. "TX" or "tx".
        let flags = fields[4]
        return (String(fields[fields.count - 1]), flags.first?.isUppercase ?? false)
    }
}

/// What /usr/bin/unzip prints of one entry, with the password if given.
private func extracted(_ entry: String, from archive: String, password: String? = nil) throws -> String? {
    try extractedData(entry, from: archive, password: password).map { String(decoding: $0, as: UTF8.self) }
}

private func extractedData(_ entry: String, from archive: String, password: String? = nil) throws -> Data? {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    task.arguments = (password.map { ["-P", $0] } ?? []) + ["-p", archive, entry]
    let output = Pipe()
    task.standardOutput = output
    task.standardError = Pipe()
    try task.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    return task.terminationStatus == 0 ? data : nil
}

@Suite struct ProtectedZipArchiverTests {

    private let archiver = ProtectedZipArchiver()

    @Test(arguments: [false, true]) func theExportPanelOnlyProtectsAZIPWithATypedPassword(strong: Bool) {
        func selection(_ password: String?, zip: Bool = true) -> DICOMExportPackage? {
            DICOMExportPackage.fromPanel(zip: zip, password: password, strongEncryption: strong)
        }
        #expect(selection("unused", zip: false) == .folders)
        #expect(selection(nil, zip: false) == .folders)
        #expect(selection(nil) == nil)
        #expect(selection("") == .zip)
        #expect(selection(" test ") == .protectedZIP(password: " test ", strongEncryption: strong))
    }

    @Test func theFoldersOfOneExportGoIntoOneEncryptedArchiveUnderTheirNames() throws {
        let scratch = try Scratch()
        let folders = [try scratch.folder("SMITH"), try scratch.folder("SMITH_2")]
        let archive = scratch.path("SMITH.zip")
        try archiver.archive(items: folders, to: archive, password: "synthetic-password", deletingSources: true)

        let listed = try entries(of: archive).filter { !$0.name.hasSuffix("/") }
        #expect(listed.map(\.name).sorted() == ["SMITH/image.txt", "SMITH_2/image.txt"])
        #expect(listed.filter { !$0.encrypted }.isEmpty)
        #expect(try extracted("SMITH/image.txt", from: archive, password: "synthetic-password") == "synthetic archive bytes")
        #expect(try extracted("SMITH/image.txt", from: archive) == nil)
        #expect(folders.filter { scratch.exists($0) }.isEmpty)
        #expect(!scratch.stagingLeft)
    }

    @Test func withoutAPasswordTheArchiveIsPlainAndTheSourcesStayUnlessAsked() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("source")
        let archive = scratch.path("plain.zip")
        try "old archive bytes".write(toFile: archive, atomically: true, encoding: .utf8)
        try archiver.archive(items: [folder], to: archive, password: "", deletingSources: false)

        let listed = try entries(of: archive).filter { !$0.name.hasSuffix("/") }
        #expect(listed.map(\.name) == ["source/image.txt"])
        #expect(listed.filter { $0.encrypted }.isEmpty)
        #expect(try extracted("source/image.txt", from: archive) == "synthetic archive bytes")
        #expect(scratch.exists(folder))
    }

    /// zip took the folder of a patient named "-DOE" for options, and the
    /// archive of all the patients exported with it failed.
    @Test(arguments: [nil, "synthetic-password"]) func aFolderNamedWithAHyphenInFrontIsArchivedUnderItsName(password: String?) throws {
        let scratch = try Scratch()
        let name = ExportNaming.patientFolder(name: "-DOE JOHN", addDICOMDIR: false)
        #expect(name == "-DOE_JOHN")
        let folders = [try scratch.folder(name), try scratch.folder("SILVA_JOSE")]
        let archive = scratch.path("DICOM Export.zip")
        try archiver.archive(items: folders, to: archive, password: password, deletingSources: false)
        let listed = try entries(of: archive).filter { !$0.name.hasSuffix("/") }
        #expect(listed.map(\.name).sorted() == ["-DOE_JOHN/image.txt", "SILVA_JOSE/image.txt"])
        #expect(listed.allSatisfy { $0.encrypted == (password != nil) })
        guard let password else { return }
        // As the encrypted export and the e-mail make it.
        try archiver.archiveHidingNames(items: folders, to: archive, password: password, deletingSources: true)
        #expect(try entries(of: archive).map(\.name) == ["Images.zip"])
        #expect(folders.filter { scratch.exists($0) }.isEmpty)
    }

    /// A report is named after the patient identifier, which begins with a
    /// hyphen when the name of the patient is not part of it. Its DICOM SR holds
    /// this archive.
    @Test(arguments: ["-12345-19700101-ACC1.rtf", "-HC55-19700101-A.docx", "-MRN001-19700101-ACC1.pages"])
    func aReportNamedWithAHyphenInFrontIsArchivedUnderItsName(name: String) throws {
        let scratch = try Scratch()
        let isPackage = name.hasSuffix(".pages")
        let report = isPackage ? try scratch.folder(name, text: "text of the report") : scratch.path(name)
        if !isPackage { try "text of the report".write(toFile: report, atomically: true, encoding: .utf8) }
        let archive = scratch.path("report.zip")
        try archiver.archive(items: [report], to: archive, password: nil, deletingSources: false)
        let entry = isPackage ? "\(name)/image.txt" : name
        #expect(try entries(of: archive).map(\.name).filter { !$0.hasSuffix("/") } == [entry])
        let expanded = scratch.path("expanded")
        #expect(try ProtectedZipArchiver.extract(archive, to: expanded, password: nil, in: scratch.root) { true } == 0)
        #expect(scratch.text(expanded + "/" + entry) == "text of the report")
    }

    @Test func aFailedArchiveKeepsTheSourcesAndThePreviousArchive() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("kept")
        let elsewhere = try scratch.folder("elsewhere/DOE")
        let archive = scratch.path("previous.zip")
        try "old archive bytes".write(toFile: archive, atomically: true, encoding: .utf8)

        // Items of different folders, and a missing item, are refused.
        for items in [[folder, elsewhere], [scratch.path("missing")]] {
            #expect {
                try archiver.archive(items: items, to: archive, password: "", deletingSources: true)
            } throws: { error in
                let error = error as NSError
                return error.domain == NSCocoaErrorDomain && error.code == NSFileWriteUnknownError
                    && error.userInfo[NSFilePathErrorKey] as? String == archive && !error.localizedDescription.isEmpty
            }
        }
        #expect(scratch.text(archive) == "old archive bytes")
        #expect(scratch.exists(folder) && scratch.exists(elsewhere))
        #expect(!scratch.stagingLeft)
    }

    @Test func aSourceAndADestinationAreRequired() throws {
        let scratch = try Scratch()
        for (items, destination) in [([String](), scratch.path("a.zip")), ([""], scratch.path("a.zip")), ([try scratch.folder("x")], "")] {
            #expect {
                try archiver.archive(items: items, to: destination, password: nil, deletingSources: true)
            } throws: { error in
                (error as NSError).code == NSFileWriteInvalidFileNameError
            }
        }
        #expect(scratch.exists(scratch.path("x")))
    }

    @Test func aDestinationThatCannotBeStagedFailsWithItsOwnError() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("source")
        // The destination's parent is a file: no private folder can be made beside it.
        let destination = (scratch.path("source/image.txt") as NSString).appendingPathComponent("invalid.zip")
        #expect(throws: (any Error).self) {
            try archiver.archive(items: [folder], to: destination, password: nil, deletingSources: true)
        }
        #expect(scratch.exists(folder))
    }

    @Test func flatArchivesHoldTheFilesAtTheirRoot() throws {
        let scratch = try Scratch()
        let first = (try scratch.folder("a") as NSString).appendingPathComponent("image.txt")
        let second = scratch.path("b.txt")
        try "second bytes".write(toFile: second, atomically: true, encoding: .utf8)
        let archive = scratch.path("flat.zip")
        try "old archive bytes".write(toFile: archive, atomically: true, encoding: .utf8)
        archiver.archiveFlat(files: [first, second], to: archive, password: "synthetic-password")

        let listed = try entries(of: archive)
        #expect(listed.map(\.name).sorted() == ["b.txt", "image.txt"])
        #expect(listed.filter { !$0.encrypted }.isEmpty)
        #expect(try extracted("b.txt", from: archive, password: "synthetic-password") == "second bytes")
    }

    @Test func filesOfTheSameNameInDifferentFoldersAreAllInAFlatArchive() throws {
        #expect(ZipCommand.flatEntries(["/a/IM1", "/b/IM1", "/a/IM1", "/b/im1", "/c/IM1-2", "/a/x.dcm", "/b/x.dcm", "/a/1.2.840", "/b/1.2.840"]).map(\.name)
            == ["IM1", "IM1-3", "im1-4", "IM1-2", "x.dcm", "x-2.dcm", "1.2.840", "1.2.840-2"])

        for password in [nil, "synthetic-password"] {
            let scratch = try Scratch()
            let first = (try scratch.folder("SE1", text: "first bytes") as NSString).appendingPathComponent("image.txt")
            let second = (try scratch.folder("SE2", text: "second bytes") as NSString).appendingPathComponent("image.txt")
            let archive = scratch.path("flat.zip")
            // A file of several frames comes once for each.
            try archiver.archiveFlat(files: [first, first, second, second], to: archive, password: password).get()
            #expect(try entries(of: archive).map(\.name).sorted() == ["image-2.txt", "image.txt"])
            #expect(try extracted("image.txt", from: archive, password: password) == "first bytes")
            #expect(try extracted("image-2.txt", from: archive, password: password) == "second bytes")
        }
    }

    @Test func aFlatArchiveOfSeveralGroupsHoldsEveryFile() throws {
        let scratch = try Scratch()
        var files: [String] = []
        for series in ["SE1", "SE2", "SE3"] {
            let folder = try scratch.folder(series)
            for index in 0 ..< 500 {
                let file = (folder as NSString).appendingPathComponent("IM\(index)")
                try Data("\(series) \(index)".utf8).write(to: URL(fileURLWithPath: file))
                files.append(file)
            }
        }
        let archive = scratch.path("flat.zip")
        try archiver.archiveFlat(files: files, to: archive, password: nil).get()
        #expect(try Set(entries(of: archive).map(\.name)).count == files.count)
        #expect(try extracted("IM7", from: archive) == "SE1 7")
        #expect(try extracted("IM7-2", from: archive) == "SE2 7")
        #expect(try extracted("IM7-3", from: archive) == "SE3 7")
    }

    @Test func aFlatArchiveThatFailsLeavesNothingAndSaysSo() throws {
        let scratch = try Scratch()
        // A stand-in for zip that makes the first group and refuses the second.
        let tool = scratch.path("zip-stand-in.sh")
        try """
        #!/bin/sh
        [ -e "$3" ] && exit 16
        echo partial > "$3"
        """.write(toFile: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool)
        let archive = scratch.path("flat.zip")
        let files = (0 ... ZipCommand.chunkSize).map { scratch.path("IM\($0)") }
        for file in files { try Data().write(to: URL(fileURLWithPath: file)) }
        #expect(throws: (any Error).self) { try ProtectedZipArchiver(tool: tool).archiveFlat(files: files, to: archive, password: nil).get() }
        #expect(!scratch.exists(archive))
        #expect(throws: Never.self) { try ProtectedZipArchiver(tool: tool).archiveFlat(files: Array(files.dropLast()), to: archive, password: nil).get() }
        #expect(scratch.exists(archive))
    }

    /// zip takes a password as an argument, which every process of the machine
    /// reads (ps), or typed on a terminal, which the App Sandbox does not give.
    @Test func withAPasswordNoToolIsRunAndAFolderIsLeftOut() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("STUDY")
        let withoutTool = ProtectedZipArchiver(tool: "/usr/bin/false")
        try withoutTool.archiveFlat(files: [folder + "/image.txt", folder], to: scratch.path("flat.zip"), password: "synthetic pass phrase").get()
        #expect(try entries(of: scratch.path("flat.zip")).map(\.name) == ["image.txt"])
        #expect(try extracted("image.txt", from: scratch.path("flat.zip"), password: "synthetic pass phrase") == "synthetic archive bytes")
        try withoutTool.archive(items: [folder], to: scratch.path("study.zip"), password: "synthetic pass phrase", deletingSources: false)
        #expect(try extracted("STUDY/image.txt", from: scratch.path("study.zip"), password: "synthetic pass phrase") == "synthetic archive bytes")
        // Nothing to put in it leaves nothing, not an empty archive.
        #expect(throws: (any Error).self) { try withoutTool.archiveFlat(files: [folder], to: scratch.path("flat.zip"), password: "p").get() }
        #expect(!scratch.exists(scratch.path("flat.zip")))
    }

    /// zip only warns of a file that is not there, and ends as if all were in
    /// the archive: who receives it cannot tell that an image is missing.
    @Test(arguments: [nil, "synthetic pass phrase"]) func aFlatArchiveWithAMissingFileIsNotMade(password: String?) throws {
        let scratch = try Scratch()
        let present = (try scratch.folder("STUDY") as NSString).appendingPathComponent("image.txt")
        let gone = scratch.path("gone.txt"), dangling = scratch.path("dangling.txt")
        try FileManager.default.createSymbolicLink(atPath: dangling, withDestinationPath: gone)
        let archive = scratch.path("flat.zip")
        // "" stands for an image of the database without a path.
        for missing in [gone, dangling, ""] {
            let error = #expect(throws: CocoaError.self) { try archiver.archiveFlat(files: [present, missing], to: archive, password: password).get() }
            #expect(error?.code == .fileReadNoSuchFile)
            #expect(error?.filePath == missing)
            #expect(!scratch.exists(archive))
        }
        try archiver.archiveFlat(files: [present], to: archive, password: password).get()
        #expect(try entries(of: archive).map(\.name) == ["image.txt"])
    }

    @Test func protectedArchivesOpenWithTheSamePasswordGivenToUnzip() throws {
        let scratch = try Scratch()
        // Spaces, a quote, non-ASCII letters and a control character reach zip unchanged.
        let password = "Synthetic pä\"ss \u{15}wörd 9"
        let folder = try scratch.folder("STUDY", text: "synthetic study bytes")
        let original = scratch.path("export.zip")
        try archiver.archive(items: [folder], to: original, password: password, deletingSources: false)
        #expect(try extracted("STUDY/image.txt", from: original, password: password) == "synthetic study bytes")
        #expect(try extracted("STUDY/image.txt", from: original, password: "wrong password") == nil)

        let attachment = scratch.path("Images-attachment.zip")
        try archiver.protectedAttachment(from: original, to: attachment, password: password)
        let inner = scratch.path("inner.zip")
        let payload = try #require(try extractedData("Images.zip", from: attachment, password: password))
        try payload.write(to: URL(fileURLWithPath: inner))
        #expect(try extracted("STUDY/image.txt", from: inner, password: password) == "synthetic study bytes")
        #expect(try extractedData("Images.zip", from: attachment, password: "wrong password") == nil)
        #expect(!scratch.stagingLeft)
    }

    @Test func theEmailAttachmentShowsOnlyAGenericEncryptedEntry() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("PATIENT NAME")
        let original = scratch.path("export.zip")
        try archiver.archive(items: [folder], to: original, password: "synthetic-password", deletingSources: false)
        let attachment = scratch.path("Images-attachment.zip")
        try archiver.protectedAttachment(from: original, to: attachment, password: "synthetic-password")

        let listed = try entries(of: attachment)
        #expect(listed.map(\.name) == ["Images.zip"])
        #expect(listed.filter { !$0.encrypted }.isEmpty)
        #expect(scratch.exists(original))

        // No password, or a missing source: refused, and the attachment made before stays.
        let saved = try Data(contentsOf: URL(fileURLWithPath: attachment))
        #expect(throws: (any Error).self) { try archiver.protectedAttachment(from: original, to: attachment, password: "") }
        #expect(throws: (any Error).self) { try archiver.protectedAttachment(from: original, to: attachment, password: nil) }
        #expect(throws: (any Error).self) {
            try archiver.protectedAttachment(from: scratch.path("missing"), to: attachment, password: "synthetic-password")
        }
        #expect(try Data(contentsOf: URL(fileURLWithPath: attachment)) == saved)
        #expect(!scratch.stagingLeft)
    }

    // MARK: Both encryptions

    /// Expands `archive` as the import does, and what it has opened inside.
    private func imported(_ archive: String, password: String?, in scratch: Scratch) throws -> (status: Int32, folder: String) {
        let folder = scratch.path("imported-" + UUID().uuidString)
        let status = try ProtectedZipArchiver.extract(archive, to: folder, password: password, in: scratch.root) { true }
        return (status, folder)
    }

    @Test(arguments: [false, true]) func anArchiveThatHidesNamesListsOneEntryAndOpensWithOnePassword(strong: Bool) throws {
        let scratch = try Scratch()
        let folders = [try scratch.folder("work/SILVA_MARIA/CT_ABDOMEN"), try scratch.folder("work/SOUZA")]
        let items = [scratch.path("work/SILVA_MARIA"), folders[1]]
        let archive = scratch.path("export.zip")
        try archiver.archiveHidingNames(items: items, to: archive, password: "synthetic-password", strongEncryption: strong, deletingSources: true)

        #expect(try entries(of: archive).map(\.name) == ["Images.zip"])
        #expect(try Data(contentsOf: URL(fileURLWithPath: archive)).range(of: Data("SILVA".utf8)) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path("work")).isEmpty)
        #expect(!scratch.stagingLeft)

        let outer = try imported(archive, password: "synthetic-password", in: scratch)
        #expect(outer.status == 0)
        let inner = try imported(outer.folder + "/Images.zip", password: nil, in: scratch)
        #expect(inner.status == 0)
        #expect(scratch.text(inner.folder + "/SILVA_MARIA/CT_ABDOMEN/image.txt") == "synthetic archive bytes")
        #expect(scratch.text(inner.folder + "/SOUZA/image.txt") == "synthetic archive bytes")
        // unzip opens the old cipher, and has no AES.
        #expect((try extractedData("Images.zip", from: archive, password: "synthetic-password") != nil) == !strong)
    }

    @Test func anArchiveThatHidesNamesNeedsAPasswordAndKeepsWhatItCannotPack() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("PATIENT")
        for (items, password) in [([folder], ""), ([folder], nil), ([folder, scratch.path("missing")], "synthetic-password")] {
            #expect(throws: (any Error).self) {
                try archiver.archiveHidingNames(items: items, to: scratch.path("a.zip"), password: password, deletingSources: true)
            }
        }
        #expect(scratch.exists(folder) && !scratch.exists(scratch.path("a.zip")) && !scratch.stagingLeft)
    }

    @Test func strongEncryptionIsAES256AndKeepsNamesAndContents() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("ESTUDO/série 1")
        let large = Data((0 ..< 700_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        try large.write(to: URL(fileURLWithPath: folder + "/large.dcm"))
        try Data().write(to: URL(fileURLWithPath: folder + "/empty.dcm"))
        try FileManager.default.createDirectory(atPath: scratch.path("ESTUDO/no files"), withIntermediateDirectories: false)
        let archive = scratch.path("a.zip")
        try archiver.archive(items: [scratch.path("ESTUDO")], to: archive, password: "senha çã 9", strongEncryption: true, deletingSources: false)

        // Method 99, and in the field of AES the strength 3, 256 bits.
        let bytes = try Data(contentsOf: URL(fileURLWithPath: archive))
        #expect(bytes.range(of: Data([0x01, 0x99, 0x07, 0x00, 0x02, 0x00, 0x41, 0x45, 0x03])) != nil
            || bytes.range(of: Data([0x01, 0x99, 0x07, 0x00, 0x01, 0x00, 0x41, 0x45, 0x03])) != nil)
        #expect(bytes.range(of: Data("synthetic archive bytes".utf8)) == nil)
        #expect(try extracted("ESTUDO/série 1/image.txt", from: archive, password: "senha çã 9") == nil)

        let expanded = try imported(archive, password: "senha çã 9", in: scratch)
        #expect(expanded.status == 0)
        #expect(scratch.text(expanded.folder + "/ESTUDO/série 1/image.txt") == "synthetic archive bytes")
        #expect(FileManager.default.contents(atPath: expanded.folder + "/ESTUDO/série 1/large.dcm") == large)
        #expect(FileManager.default.contents(atPath: expanded.folder + "/ESTUDO/série 1/empty.dcm") == Data())
        #expect(scratch.exists(expanded.folder + "/ESTUDO/no files"))
    }

    @Test func aFailedStrongArchiveKeepsThePreviousOneAndNoPasswordMakesAPlainOne() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("source")
        let archive = scratch.path("a.zip")
        try "old archive bytes".write(toFile: archive, atomically: true, encoding: .utf8)
        // A link that leads to itself has no contents to archive.
        try FileManager.default.createSymbolicLink(atPath: folder + "/loop", withDestinationPath: "loop")
        #expect(throws: (any Error).self) {
            try archiver.archive(items: [folder], to: archive, password: "synthetic-password", strongEncryption: true, deletingSources: true)
        }
        #expect(scratch.text(archive) == "old archive bytes" && scratch.exists(folder) && !scratch.stagingLeft)

        try FileManager.default.removeItem(atPath: folder + "/loop")
        try archiver.archive(items: [folder], to: archive, password: "", strongEncryption: true, deletingSources: false)
        #expect(try extracted("source/image.txt", from: archive) == "synthetic archive bytes")
    }
}
