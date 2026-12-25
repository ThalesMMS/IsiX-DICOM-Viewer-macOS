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

/// A folder of its own for one test, removed at the end, with synthetic files
/// and the archives /usr/bin/zip makes of them.
private final class ExtractionScratch {
    let root: String

    init() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("zip-extraction-" + UUID().uuidString)
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(atPath: root)
    }

    func path(_ component: String) -> String {
        (root as NSString).appendingPathComponent(component)
    }

    func write(_ text: String, to name: String) throws {
        try text.write(toFile: path(name), atomically: true, encoding: .utf8)
    }

    func text(_ path: String) -> String? {
        try? String(contentsOfFile: path, encoding: .utf8)
    }

    /// Adds `names` to `archive` with zip, encrypted with -P when a password
    /// is given (Process passes it as the file-system representation, as the
    /// archives made before by the application).
    func zip(_ archive: String, _ names: [String], password: String? = nil) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: ProtectedZipArchiver.systemZip)
        task.arguments = ["-q"] + (password.map { ["-P", $0] } ?? []) + [path(archive)] + names
        task.currentDirectoryURL = URL(fileURLWithPath: root)
        try task.run()
        task.waitUntilExit()
        #expect(task.terminationStatus == 0)
    }

    func extract(_ archive: String, password: String?, into folder: String, tool: String = ProtectedZipArchiver.systemUnzip,
                 continuing: () -> Bool = { true }) throws -> Int32 {
        try ProtectedZipArchiver.extract(path(archive), to: path(folder), password: password, in: root, tool: tool,
                                         continuing: continuing)
    }
}

@Suite struct ProtectedZipExtractionTests {

    @Test func theCommandCarriesNoPassword() {
        let arguments = ProtectedZipArchiver.extractionArguments(archive: "/in/a.zip", destination: "/out/folder")
        #expect(arguments == ["-qq", "-o", "-d", "/out/folder", "/in/a.zip"])
        #expect(!arguments.contains("-P"))
    }

    @Test(arguments: [nil, "synthetic-secret"]) func anArchiveWhoseNameReadsAsAPatternIsExpandedAndNotItsNeighbours(password: String?) throws {
        // The archive, and the neighbours its name matches as a pattern.
        let cases = [("exame[1].zip", ["exame1.zip"]), ("exame[12].zip", ["exame1.zip", "exame2.zip"]), ("a*b.zip", ["ab.zip", "axb.zip"]),
                     ("a?b.zip", ["axb.zip"]), ("[!a].zip", ["b.zip"]), ("c[1]\\.zip", ["c1.zip"]), ("a\\b.zip", ["ab.zip"]),
                     ("a\\[1].zip", ["a[1].zip", "a1.zip"]), ("x\\\\y*.zip", ["x\\yz.zip"]), ("é[1].zip", ["é1.zip"])]
        for folder in ["plain", "folder [1]"] {
            for (name, neighbours) in cases {
                let scratch = try ExtractionScratch()
                try FileManager.default.createDirectory(atPath: scratch.path(folder), withIntermediateDirectories: false)
                for archive in neighbours + [name] {
                    try scratch.write("the image of \(archive)", to: "image.dcm")
                    try scratch.zip("made.zip", ["image.dcm"], password: password)
                    try FileManager.default.moveItem(atPath: scratch.path("made.zip"), toPath: scratch.path("\(folder)/\(archive)"))
                }
                for (index, archive) in (neighbours + [name]).enumerated() {
                    #expect(try scratch.extract("\(folder)/\(archive)", password: password, into: "out\(index)") == 0, "\(folder)/\(archive)")
                    #expect(scratch.text(scratch.path("out\(index)/image.dcm")) == "the image of \(archive)", "\(folder)/\(archive)")
                }
                // Without a neighbour to be taken for it.
                for neighbour in neighbours { try FileManager.default.removeItem(atPath: scratch.path("\(folder)/\(neighbour)")) }
                #expect(try scratch.extract("\(folder)/\(name)", password: password, into: "alone") == 0, "\(folder)/\(name)")
                #expect(scratch.text(scratch.path("alone/image.dcm")) == "the image of \(name)", "\(folder)/\(name)")
            }
        }
        for plain in ["/in/exam 1.zip", "/in/a]b.zip", "/in/a\\b.zip", "/in/é.zip"] {
            #expect(try ZipLiteralPath(plain).path == plain)
        }
        let linked = try ZipLiteralPath("/in/a[1].zip")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linked.path) == "/in/a[1].zip")
        linked.remove()
        #expect(!FileManager.default.fileExists(atPath: (linked.path as NSString).deletingLastPathComponent))
    }

    /// A password goes to no other process: as an argument every process reads
    /// it (ps), and typed on a terminal unzip does not get it in the App Sandbox.
    @Test func withAPasswordNoToolIsRun() throws {
        let scratch = try ExtractionScratch()
        try scratch.write("synthetic DICOM", to: "image.dcm")
        try scratch.zip("a.zip", ["image.dcm"], password: "synthetic-secret")
        #expect(try scratch.extract("a.zip", password: "synthetic-secret", into: "out", tool: "/usr/bin/false") == 0)
        #expect(scratch.text(scratch.path("out/image.dcm")) == "synthetic DICOM")
    }

    @Test func anEncryptedArchiveOpensWithItsPasswordAndNotWithAnother() throws {
        let scratch = try ExtractionScratch()
        try scratch.write("first synthetic DICOM", to: "image.dcm")
        try scratch.write("second synthetic DICOM", to: "other.dcm")
        try scratch.zip("encrypted.zip", ["image.dcm", "other.dcm"], password: "synthetic-secret")

        #expect(try scratch.extract("encrypted.zip", password: "synthetic-secret", into: "right") == 0)
        #expect(scratch.text(scratch.path("right/image.dcm")) == "first synthetic DICOM")
        #expect(scratch.text(scratch.path("right/other.dcm")) == "second synthetic DICOM")

        // unzip -P answered 82 here: no file found because of a bad password.
        // Once in 256 for an entry, a wrong password passes the one byte ZIP
        // checks it by, the entry fails as it is decompressed and unzip ends
        // with 2: the archive is made anew, with an encryption header of its
        // own, for each run.
        let started = ContinuousClock.now
        let status = try scratch.extract("encrypted.zip", password: "wrong", into: "wrong")
        #expect(status == 82 || status == 2)
        #expect(ContinuousClock.now - started < .seconds(10))
        if status == 82 {
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: scratch.path("wrong"))) ?? []).isEmpty)
        }
    }

    @Test func aWrongPasswordLeavesOnlyTheEncryptedEntriesOfAMixedArchive() throws {
        let scratch = try ExtractionScratch()
        try scratch.write("plain synthetic DICOM", to: "plain.dcm")
        try scratch.write("encrypted synthetic DICOM", to: "image.dcm")
        try scratch.zip("mixed.zip", ["plain.dcm"])
        try scratch.zip("mixed.zip", ["image.dcm"], password: "synthetic-secret")

        // 1, as with -P: the plain entry came out, the encrypted one was skipped.
        // 2 when the wrong password passes ZIP's check of one byte.
        let wrong = try scratch.extract("mixed.zip", password: "wrong", into: "wrong")
        #expect(wrong == 1 || wrong == 2)
        #expect(scratch.text(scratch.path("wrong/plain.dcm")) == "plain synthetic DICOM")
        if wrong == 1 {
            #expect(!FileManager.default.fileExists(atPath: scratch.path("wrong/image.dcm")))
        }

        #expect(try scratch.extract("mixed.zip", password: "synthetic-secret", into: "right") == 0)
        #expect(scratch.text(scratch.path("right/image.dcm")) == "encrypted synthetic DICOM")
    }

    @Test func archivesMadeWithAccentsOrControlCharactersInThePasswordStillOpen() throws {
        let scratch = try ExtractionScratch()
        try scratch.write("synthetic DICOM", to: "image.dcm")
        for (index, password) in ["pässwörd çà", "tab\tand space", "a\u{3}b"].enumerated() {
            try scratch.zip("archive\(index).zip", ["image.dcm"], password: password)
            #expect(try scratch.extract("archive\(index).zip", password: password, into: "out\(index)") == 0)
            #expect(scratch.text(scratch.path("out\(index)/image.dcm")) == "synthetic DICOM")
        }
    }

    /// What a tool in a shell of this Mac, or another system, gives for a
    /// letter with an accent: one character.
    @Test func anArchiveMadeInAShellWithAnAccentInThePasswordOpens() throws {
        let scratch = try ExtractionScratch()
        try scratch.write("synthetic DICOM", to: "image.dcm")
        try scratch.write("another synthetic DICOM", to: "other.dcm")
        let password = "senha \u{e7}\u{e3}"
        try scratch.write("cd '\(scratch.root)' && /usr/bin/zip -q -P '\(password)' a.zip image.dcm other.dcm\n", to: "make.sh")
        let shell = try Process.run(URL(fileURLWithPath: "/bin/sh"), arguments: [scratch.path("make.sh")])
        shell.waitUntilExit()
        #expect(try scratch.extract("a.zip", password: password, into: "out") == 0)
        #expect(scratch.text(scratch.path("out/image.dcm")) == "synthetic DICOM")
        #expect(scratch.text(scratch.path("out/other.dcm")) == "another synthetic DICOM")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path("out")).count == 2)
        #expect(ArchivePasswordRule.needsPasswordAgain(afterStatus: try scratch.extract("a.zip", password: "senha ca", into: "wrong")))
    }

    @Test func aPasswordOfAnyLengthOpensItsArchive() throws {
        let scratch = try ExtractionScratch()
        try scratch.write("synthetic DICOM", to: "image.dcm")
        let password = String(repeating: "x", count: 100)
        try scratch.zip("long.zip", ["image.dcm"], password: password)
        #expect(try scratch.extract("long.zip", password: password, into: "out") == 0)
        #expect(scratch.text(scratch.path("out/image.dcm")) == "synthetic DICOM")
    }

    /// A damaged archive asked for its password for ever, the right one given.
    @Test func aDamagedArchiveIsToldFromAWrongPassword() throws {
        let scratch = try ExtractionScratch()
        // Letters that do not compress, so that the change falls inside the data.
        for (index, name) in ["one.dcm", "two.dcm"].enumerated() { try CodePageZip.synthetic(UInt8(index)).write(to: URL(fileURLWithPath: scratch.path(name))) }
        func damaged(_ names: [String], as archive: String) throws {
            try scratch.zip(archive, names, password: "synthetic-secret")
            var bytes = try Data(contentsOf: URL(fileURLWithPath: scratch.path(archive)))
            // In the data of the last file: past its local header.
            let last = try #require(bytes.range(of: Data(names.last!.utf8))).upperBound
            for index in (last + 200) ..< (last + 240) { bytes[index] ^= 0xff }
            try bytes.write(to: URL(fileURLWithPath: scratch.path(archive)))
        }
        // The password opened the first file: it is right, and is not asked again.
        try damaged(["one.dcm", "two.dcm"], as: "two.zip")
        let known = try scratch.extract("two.zip", password: "synthetic-secret", into: "two")
        #expect(!ArchivePasswordRule.needsPasswordAgain(afterStatus: known))
        #expect(ArchiveExpansionFailure(unzipStatus: known) == .damaged)
        // Nothing opened: a wrong password looks the same once in 256. It is
        // asked again, and the same one given again ends it with the reason.
        try damaged(["one.dcm"], as: "one.zip")
        let doubtful = try scratch.extract("one.zip", password: "synthetic-secret", into: "one")
        #expect(ArchivePasswordRule.needsPasswordAgain(afterStatus: doubtful))
        #expect(!ArchivePasswordRule.needsPasswordAgain(afterStatus: doubtful, repeated: true))
        #expect(ArchiveExpansionFailure(unzipStatus: doubtful) == .damaged)
        // A password the archive refuses is asked for however often it is given.
        #expect(ArchivePasswordRule.needsPasswordAgain(afterStatus: 82, repeated: true) && ArchivePasswordRule.needsPasswordAgain(afterStatus: 1, repeated: true))
        // Cut short, no password opens it.
        let whole = try Data(contentsOf: URL(fileURLWithPath: scratch.path("one.zip")))
        try whole.prefix(whole.count / 2).write(to: URL(fileURLWithPath: scratch.path("cut.zip")))
        #expect(!ArchivePasswordRule.needsPasswordAgain(afterStatus: try scratch.extract("cut.zip", password: "synthetic-secret", into: "cut")))
    }

    @Test func stoppingEndsTheExpansionWithOrWithoutAPassword() throws {
        let scratch = try ExtractionScratch()
        let tool = scratch.path("slow-unzip.sh")
        try "#!/bin/sh\nexec /bin/sleep 30\n".write(toFile: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool)
        var calls = 0
        let started = ContinuousClock.now
        let status = try scratch.extract("a.zip", password: nil, into: "out", tool: tool) {
            calls += 1
            return calls < 3
        }
        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(status != 0)

        try scratch.write("synthetic DICOM", to: "image.dcm")
        try scratch.zip("b.zip", ["image.dcm"], password: "synthetic-secret")
        let stopped = try scratch.extract("b.zip", password: "synthetic-secret", into: "stopped") { false }
        #expect(stopped != 0 && !ArchivePasswordRule.needsPasswordAgain(afterStatus: stopped))
        #expect(!FileManager.default.fileExists(atPath: scratch.path("stopped/image.dcm")))
    }

    // MARK: AES

    @Test(arguments: [false, true]) func aPasswordIsAskedForAndAskedAgainInBothEncryptions(strong: Bool) throws {
        let scratch = try ExtractionScratch()
        try FileManager.default.createDirectory(atPath: scratch.path("STUDY"), withIntermediateDirectories: false)
        try scratch.write("synthetic DICOM", to: "STUDY/image.dcm")
        try scratch.write("another synthetic DICOM", to: "STUDY/other.dcm")
        try ProtectedZipArchiver().archive(items: [scratch.path("STUDY")], to: scratch.path("a.zip"), password: "synthetic-secret",
                                           strongEncryption: strong, deletingSources: false)
        #expect(ArchivePasswordRule.needsPassword(afterStatus: try scratch.extract("a.zip", password: nil, into: "none")))
        #expect(ArchivePasswordRule.needsPasswordAgain(afterStatus: try scratch.extract("a.zip", password: "wrong", into: "wrong")))
        #expect(try scratch.extract("a.zip", password: "synthetic-secret", into: "right") == 0)
        #expect(scratch.text(scratch.path("right/STUDY/image.dcm")) == "synthetic DICOM")
        #expect(scratch.text(scratch.path("right/STUDY/other.dcm")) == "another synthetic DICOM")
        #expect(scratch.text(scratch.path("wrong/STUDY/image.dcm")) != "synthetic DICOM" && scratch.text(scratch.path("none/STUDY/image.dcm")) == nil)
    }

    @Test func aChangedAESArchiveIsRefused() throws {
        let scratch = try ExtractionScratch()
        try scratch.write(String(repeating: "synthetic DICOM ", count: 400), to: "image.dcm")
        try ProtectedZipArchiver().archive(items: [scratch.path("image.dcm")], to: scratch.path("a.zip"), password: "synthetic-secret",
                                           strongEncryption: true, deletingSources: false)
        var bytes = try Data(contentsOf: URL(fileURLWithPath: scratch.path("a.zip")))
        // Past the local header, the salt and the two bytes that check the password.
        bytes[110] ^= 0xff
        try bytes.write(to: URL(fileURLWithPath: scratch.path("changed.zip")))
        #expect(try scratch.extract("changed.zip", password: "synthetic-secret", into: "out") != 0)
        #expect(scratch.text(scratch.path("out/image.dcm")) == nil)
    }

    // MARK: Names in the code page of Windows

    @Test func anArchiveWithNamesInACodePageOfWindowsExpandsWhole() throws {
        #expect(CodePageZip.bytes("CONCEIÇÃO", .dosLatin1) == [0x43, 0x4f, 0x4e, 0x43, 0x45, 0x49, 0x80, 0xc7, 0x4f])
        #expect(CodePageZip.bytes("山田", .dosJapanese) == [0x8e, 0x52, 0x93, 0x63])
        let one = CodePageZip.synthetic(1), two = CodePageZip.synthetic(2, 700_000), three = CodePageZip.synthetic(3, 1)
        // The names, their code page, the system, whether they are marked as
        // UTF-8, unzip's own end and what the names become.
        let cases: [([String], CFStringEncodings?, UInt8, Bool, Int32, [String])] = [
            (["CONCEIÇÃO MARIA/ST1/IM1", "CONCEIÇÃO MARIA/ST1/IM2", "SILVA/IM2"], .dosLatin1, 0, false, 2,
             ["CONCEI=80=C7O MARIA/ST1/IM1", "CONCEI=80=C7O MARIA/ST1/IM2", "SILVA/IM2"]),
            (["JOSÉ/IM1", "JOSè/IM1", "SILVA/IM2"], .dosLatinUS, 11, false, 2, ["JOS=90/IM1", "JOS=8A/IM1", "SILVA/IM2"]),
            (["山田太郎/IM1", "山田太郎/IM2", "表/IM3"], .dosJapanese, 0, false, 2,
             ["=8ER=93c=91=BE=98Y/IM1", "=8ER=93c=91=BE=98Y/IM2", "=95\\/IM3"]),
            (["PASTA/imagem número 1.dcm", "PASTA/IM2", "PASTA/IM3"], .dosLatin1, 0, false, 50,
             ["PASTA/imagem n=A3mero 1.dcm", "PASTA/IM2", "PASTA/IM3"]),
            // Marked as UTF-8, and still changed by unzip as if it was not.
            (["CONCEIÇÃO/IM1", "CONCEIÇÃO/IM2", "SILVA/IM2"], nil, 0, true, 2, ["CONCEIÇÃO/IM1", "CONCEIÇÃO/IM2", "SILVA/IM2"]),
        ]
        for (index, (names, codePage, system, marked, unzipStatus, expected)) in cases.enumerated() {
            let scratch = try ExtractionScratch()
            let encoded = names.map { CodePageZip.bytes($0, codePage) }
            try CodePageZip.make(scratch.path("a.zip"), Array(zip(encoded, [one, two, three])).map { (name: $0, contents: $1) },
                                 system: system, marked: marked)
            // The premise: when unzip does better, this way is not needed.
            #expect(try CodePageZip.unzipStatus(scratch.path("a.zip")) == unzipStatus, "case \(index)")

            #expect(try scratch.extract("a.zip", password: nil, into: "out") == 0, "case \(index)")
            let found = CodePageZip.contents(of: scratch.path("out"))
            #expect(Set(found.keys.map(\.precomposedStringWithCanonicalMapping)) == Set(expected), "case \(index)")
            for (name, contents) in zip(expected, [one, two, three]) {
                #expect(FileManager.default.contents(atPath: scratch.path("out/" + name)) == contents, "case \(index), \(name)")
            }
        }
    }

    @Test func aPasswordOpensAnArchiveWithACodePageFolderAndAWrongOneIsAskedAgain() throws {
        let scratch = try ExtractionScratch()
        let folder = CodePageZip.bytes("JOSÉ", .dosLatin1)
        let entries = [(name: folder + Array("/IM1".utf8), contents: CodePageZip.synthetic(1)),
                       (name: folder + Array("/IM2".utf8), contents: CodePageZip.synthetic(2, 600_000))]
        for password in ["synthetic-secret", "senha çã"] {
            try CodePageZip.make(scratch.path("a.zip"), entries, password: password)
            #expect(try scratch.extract("a.zip", password: password, into: "right") == 0)
            #expect(CodePageZip.contents(of: scratch.path("right")) == ["JOS=90/IM1": entries[0].contents, "JOS=90/IM2": entries[1].contents])

            #expect(ArchivePasswordRule.needsPassword(afterStatus: try scratch.extract("a.zip", password: nil, into: "none")))
            #expect(ArchivePasswordRule.needsPasswordAgain(afterStatus: try scratch.extract("a.zip", password: "wrong", into: "wrong")))
            #expect(CodePageZip.contents(of: scratch.path("wrong")).isEmpty)
            #expect(CodePageZip.contents(of: scratch.path("none")).isEmpty)
            for made in ["a.zip", "right", "wrong", "none"] { try? FileManager.default.removeItem(atPath: scratch.path(made)) }
        }
    }

    @Test func aDamagedCodePageArchiveIsStillRefused() throws {
        let scratch = try ExtractionScratch()
        let folder = CodePageZip.bytes("JOSÉ", .dosLatin1)
        try CodePageZip.make(scratch.path("a.zip"), [(name: folder + Array("/IM1".utf8), contents: CodePageZip.synthetic(1)),
                                                     (name: folder + Array("/IM2".utf8), contents: CodePageZip.synthetic(2))])
        let whole = try Data(contentsOf: URL(fileURLWithPath: scratch.path("a.zip")))
        // Cut short, it has no directory: unzip answers, as before.
        try whole.prefix(whole.count / 2).write(to: URL(fileURLWithPath: scratch.path("cut.zip")))
        let cut = try scratch.extract("cut.zip", password: nil, into: "cut")
        #expect(ArchiveExpansionFailure(unzipStatus: cut) == .damaged)
        // Changed inside the second file: nothing is left of it.
        var changed = whole
        let second = try #require(whole.range(of: Data(folder + Array("/IM2".utf8)))).upperBound
        for index in (second + 300) ..< (second + 340) { changed[index] ^= 0xff }
        try changed.write(to: URL(fileURLWithPath: scratch.path("changed.zip")))
        let status = try scratch.extract("changed.zip", password: nil, into: "changed")
        #expect(ArchiveExpansionFailure(unzipStatus: status) == .damaged)
        #expect(CodePageZip.contents(of: scratch.path("changed")) == ["JOS=90/IM1": CodePageZip.synthetic(1)])
        // More entries than its directory was read to have: not all came out.
        #expect(ZipNeutralExpansion.extract(scratch.path("a.zip"), entries: 1, to: scratch.path("fewer"), password: nil) { true } == 2)
    }

    @Test func codePageNamesStayInsideTheFolderAndReplaceNoOther() throws {
        let scratch = try ExtractionScratch()
        let accented: [UInt8] = [0x90]
        let names = [Array("../../up".utf8) + accented, Array("/root".utf8) + accented + Array("/IM1".utf8),
                     Array("same.dcm".utf8), Array("SAME.dcm".utf8), Array(repeating: 0x90, count: 200) + Array(".zip".utf8)]
        try CodePageZip.make(scratch.path("a.zip"), names.enumerated().map { (name: $1, contents: CodePageZip.synthetic(UInt8($0))) })
        #expect(try scratch.extract("a.zip", password: nil, into: "in/out") == 0)
        let found = CodePageZip.contents(of: scratch.path("in/out"))
        #expect(found["up=90"] == CodePageZip.synthetic(0) && found["root=90/IM1"] == CodePageZip.synthetic(1))
        #expect(Set(found.values) == Set((0 ..< 5).map { CodePageZip.synthetic($0) }))
        // What found no place under its own name keeps its extension.
        #expect(found.first { $0.value == CodePageZip.synthetic(4) }?.key.hasSuffix(".zip") == true)
        #expect(CodePageZip.contents(of: scratch.root).keys.allSatisfy { $0 == "a.zip" || $0.hasPrefix("in/out/") })
    }

    @Test func aCodePageArchiveIsStoppedAndDrawsFromItsBudget() throws {
        let scratch = try ExtractionScratch()
        try CodePageZip.make(scratch.path("a.zip"), [(name: [0x90, 0x2f, 0x31], contents: CodePageZip.synthetic(1)),
                                                     (name: [0x90, 0x2f, 0x32], contents: CodePageZip.synthetic(2))])
        #expect(try scratch.extract("a.zip", password: nil, into: "stopped", continuing: { false }) != 0)
        #expect(CodePageZip.contents(of: scratch.path("stopped")).isEmpty)

        func expand(_ files: Int, into folder: String) throws -> (Result<Int32, ArchiveExpansionRefusal>, ArchiveExpansionAccount) {
            let account = ArchiveExpansionAccount(budget: ArchiveExpansionBudget(bytes: 1 << 20, files: files, nesting: 0))
            return (try ProtectedZipArchiver.extract(scratch.path("a.zip"), to: scratch.path(folder), password: nil, in: nil,
                                                     share: ArchiveExpansionShare(account: account), continuing: { true }), account)
        }
        let (whole, account) = try expand(2, into: "whole")
        #expect(whole == .success(0) && account.used == (10_000, 2))
        #expect(try expand(1, into: "refused").0 == .failure(.files(limit: 1)))
        #expect(CodePageZip.contents(of: scratch.path("refused")).isEmpty)
    }

    @Test func unzipKeepsTheArchivesWhoseNamesItCanMake() throws {
        #expect(!ZipDirectoryNames.unzipRefuses(Array("SILVA/IM1".utf8), version: 20, system: 0))
        #expect(!ZipDirectoryNames.unzipRefuses(Array("JOSÉ/IM1".utf8), version: 30, system: 3))
        #expect(ZipDirectoryNames.unzipRefuses([0x90], version: 30, system: 3))
        #expect(ZipDirectoryNames.unzipRefuses(Array("JOSÉ/IM1".utf8), version: 20, system: 0))

        let scratch = try ExtractionScratch()
        try CodePageZip.make(scratch.path("plain.zip"), [(name: Array("SILVA/IM1".utf8), contents: CodePageZip.synthetic(1))])
        try CodePageZip.make(scratch.path("mac.zip"), [(name: Array("JOSÉ/IM1".utf8), contents: CodePageZip.synthetic(1))], system: 3, marked: true)
        for name in ["plain.zip", "mac.zip"] {
            let names = try #require(ZipDirectoryNames.read(scratch.path(name)))
            #expect(names.entries == 1 && !names.refusedByUnzip)
            #expect(try CodePageZip.unzipStatus(scratch.path(name)) == 0)
        }
        #expect(ZipDirectoryNames.read(scratch.path("missing.zip")) == nil)
        // Bytes before the archive and a comment after it move nothing.
        try CodePageZip.make(scratch.path("a.zip"), [(name: [0x90, 0x2f, 0x31], contents: CodePageZip.synthetic(1))])
        var moved = Data(repeating: 7, count: 1000) + (try Data(contentsOf: URL(fileURLWithPath: scratch.path("a.zip"))))
        moved[moved.count - 2] = 5
        moved += Data("later".utf8)
        try moved.write(to: URL(fileURLWithPath: scratch.path("moved.zip")))
        #expect(ZipDirectoryNames.read(scratch.path("moved.zip"))?.refusedByUnzip == true)
        #expect(try scratch.extract("moved.zip", password: nil, into: "moved") == 0)
        #expect(CodePageZip.contents(of: scratch.path("moved")) == ["=90/1": CodePageZip.synthetic(1)])
    }
}
