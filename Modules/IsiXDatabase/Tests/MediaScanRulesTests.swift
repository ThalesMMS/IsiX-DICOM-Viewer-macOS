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

@Suite struct MediaScanRulesTests {

    @Test func skipsPicturesMoviesDocumentsHiddenFilesAndApplications() {
        let expected: [(MediaScanRules.SkipRule?, [String])] = [
            (.fileType, ["A.JPG", "sub/b.tiff", "c.Mov", "readme.txt", "setup.exe"]),
            (.weasis, ["Weasis/viewer.jar", "sub/WEASIS/IM1"]),
            (.hidden, [".hidden/IM1", "sub/.IM1"]),
            (.application, ["Viewer.app/Contents/x", "Viewer.APP/Contents/x", "sub/tools/Viewer.app/Contents/MacOS/x"]),
            (nil, ["IMAGES/IM000001", "DICOM/1.dcm", "a.jpg2", "weasis", "Weasis.old/IM1"]),
        ]
        for (rule, paths) in expected {
            for path in paths { #expect(MediaScanRules.skipRule(forFileAt: path) == rule, "\(path)") }
        }
    }

    /// Names that have ".app" inside, as a patient's may.
    @Test(arguments: ["Dr.Appleton/CT/IM0001", "exames.app.2026/IM1", "My.Application Data/IM1", "DR.APPEL/IM1",
                      "Silva.Ana.Appendice/IM1", "CT.APPENDIX.20240102/IM1"])
    func readsAFolderWithTheExtensionOfAnApplicationInsideItsName(_ path: String) {
        #expect(MediaScanRules.skipRule(forFileAt: path) == nil)
        #expect(MediaScanRules.skipRule(forFileAt: "Viewer.app/" + path) == .application)
    }

    @Test func countsTheFilesNotOpenedByRule() {
        var skipped = MediaScanRules.SkippedFiles()
        for rule in [.application, .hidden, .application, .fileType] as [MediaScanRules.SkipRule] { skipped.add(rule) }
        #expect(skipped.summary == "not opened: 2 in applications, 1 hidden, 0 of Weasis, 1 of other file types")
    }

    @Test func readsTheMediumAsThePreferencesSay() {
        func reads(uses: Bool, named: Int, empty: Bool, beyond: Bool) -> Bool {
            MediaScanRules.readsMedium(usesDicomdir: uses, namedByIndex: named, readIfIndexIsEmpty: empty, readBeyondIndex: beyond)
        }
        #expect(reads(uses: false, named: 0, empty: false, beyond: false))
        #expect(reads(uses: false, named: 5, empty: false, beyond: false))
        #expect(!reads(uses: true, named: 0, empty: false, beyond: true))
        #expect(reads(uses: true, named: 0, empty: true, beyond: false))
        #expect(!reads(uses: true, named: 5, empty: true, beyond: false))
        #expect(reads(uses: true, named: 5, empty: false, beyond: true))
    }

    @Test func aMediumThatMayNotBeReadIsNotOneWithoutImages() {
        #expect(MediaScanRules.content(isKept: true, images: 0) == .notPermitted)
        #expect(MediaScanRules.content(isKept: false, images: 0) == .withoutImages)
        #expect(MediaScanRules.content(isKept: false, images: 3) == .withImages)
        #expect(MediaScanRules.content(isKept: true, images: 3) == .withImages)
    }

    @Test func asksWhatToDoWhenTheModeSaysSoOrCommandIsDown() {
        #expect(MediaScanRules.asksWhatToDo(mountMode: MediaScanRules.askMode, commandDown: false))
        #expect(MediaScanRules.asksWhatToDo(mountMode: MediaScanRules.copyMode, commandDown: true))
        #expect(!MediaScanRules.asksWhatToDo(mountMode: MediaScanRules.copyMode, commandDown: false))
        #expect(!MediaScanRules.asksWhatToDo(mountMode: 0, commandDown: false))
    }

    @Test func ejectsOnlyAVolumeWhoseCopyFinished() {
        #expect(MediaScanRules.ejectsAfterCopy(isVolume: true, ejectPreference: true, copyStopped: false, lostFiles: 0))
        #expect(!MediaScanRules.ejectsAfterCopy(isVolume: true, ejectPreference: true, copyStopped: false, lostFiles: 1))
        #expect(!MediaScanRules.ejectsAfterCopy(isVolume: true, ejectPreference: true, copyStopped: true, lostFiles: 0))
        #expect(!MediaScanRules.ejectsAfterCopy(isVolume: false, ejectPreference: true, copyStopped: false, lostFiles: 0))
        #expect(!MediaScanRules.ejectsAfterCopy(isVolume: true, ejectPreference: false, copyStopped: false, lostFiles: 0))
        #expect(MediaScanRules.ejectsAfterImport(asked: true, copied: true, failedCopies: 0, ejectPreference: true))
        #expect(!MediaScanRules.ejectsAfterImport(asked: true, copied: true, failedCopies: 1, ejectPreference: true))
        #expect(!MediaScanRules.ejectsAfterImport(asked: false, copied: true, failedCopies: 0, ejectPreference: true))
        #expect(!MediaScanRules.ejectsAfterImport(asked: true, copied: false, failedCopies: 0, ejectPreference: true))
        #expect(!MediaScanRules.ejectsAfterImport(asked: true, copied: true, failedCopies: 0, ejectPreference: false))
    }

    @Test func aMediumIsNotValidatedBeforeIndexing() {
        #expect(MediaScanRules.validatesBeforeIndexing(preference: true, mountedVolume: false))
        #expect(!MediaScanRules.validatesBeforeIndexing(preference: true, mountedVolume: true))
        #expect(!MediaScanRules.validatesBeforeIndexing(preference: false, mountedVolume: false))
    }

    @Test func trustsTheParseOnlyWhenItFoundMoreThanTwiceTheEntries() {
        #expect(MediaScanRules.trustsParseOverEntries(parsedFiles: 5, entries: 2))
        #expect(!MediaScanRules.trustsParseOverEntries(parsedFiles: 4, entries: 2))
        #expect(MediaScanRules.trustsParseOverEntries(parsedFiles: 1, entries: 0))
    }

    @Test func choosesTheShortestDicomdir() {
        #expect(MediaScanRules.dicomdir(in: ["/V/sub/DICOMDIR", "/V/dicomdir.", "/V/x"]) == "/V/dicomdir.")
        #expect(MediaScanRules.dicomdir(in: ["/V/a/DICOMDIR", "/V/b/DICOMDIR"]) == "/V/a/DICOMDIR")
        #expect(MediaScanRules.dicomdir(in: ["/V/DICOMDIR.BAK"]) == nil)
        #expect(MediaScanRules.isDicomdirName("/V/IMAGES/DicomDir.old"))
        #expect(!MediaScanRules.isDicomdirName("/V/DIR/IM1"))
    }

    @Test func findsAListedFileIgnoringCaseAndExtension() {
        let listed = MediaScanRules.ListedFiles(["/V/IMAGES/IM0001.DCM", "/V/IMAGES/IM0002"])
        #expect(MediaScanRules.listedPath(matching: "/V/images/im0001", in: listed) == "/V/IMAGES/IM0001.DCM")
        #expect(MediaScanRules.listedPath(matching: "/V/IMAGES/IM0002.dcm", in: listed) == "/V/IMAGES/IM0002")
        #expect(MediaScanRules.listedPath(matching: "/V/IMAGES/IM0003", in: listed) == nil)
    }

    @Test func takesTheFirstListedOfTwoEquivalentFiles() {
        let paths = ["/V/images/im1.ima", "/V/IMAGES/IM1.DCM", "/V/IMAGES/IM1"]
        for listed in [paths, paths.reversed()] {
            #expect(MediaScanRules.listedPath(matching: "/V/IMAGES/IM1.X", in: MediaScanRules.ListedFiles(listed)) == listed[0])
        }
    }

    /// Going through the list for each of these compares four hundred million
    /// pairs of paths, which takes minutes.
    @Test(.timeLimit(.minutes(1))) func findsTheFilesOfALargeMediumWithoutGoingThroughTheListForEach() {
        let names = (0..<20_000).map { "/V/IMAGES/IM\($0)" }
        let listed = MediaScanRules.ListedFiles(names.map { $0 + ".DCM" })
        #expect(names.allSatisfy { MediaScanRules.listedPath(matching: $0.lowercased(), in: listed) == $0 + ".DCM" })
    }

    @Test func tellsTheNamedFilesThatAreNotOnTheMedium() {
        func missing(_ named: [String], _ listed: [String]) -> [String] {
            MediaScanRules.missingFiles(named: named.map { "/V/IMAGES/" + $0 }, listed: listed.map { "/V/" + $0 }).map { ($0 as NSString).lastPathComponent }
        }
        // A copy cut short, its index whole; a file named by two records is one.
        #expect(missing(["IM1", "IM2", "IM3", "IM3"], ["DICOMDIR", "IMAGES/IM1", "OTHER/IM2"]) == ["IM2", "IM3"])
        #expect(missing(["IM1", "IM2"], ["DICOMDIR", "IMAGES/IM1", "IMAGES/IM2"]) == [])
        // The same files, written another way.
        #expect(missing(["IM1", "IM2.DCM", "IM3.DCM", "IM4.", "IM5.001"], ["images/im1.dcm", "images/im2", "images/im3.ima", "images/im4", "images/im5"]) == [])
        // Names made of a UID differ in what follows the last dot.
        #expect(missing(["1.2.3.4", "1.2.3.5", "1.2.3.6"], ["IMAGES/1.2.3.4", "IMAGES/1.2.3.6.dcm"]) == ["1.2.3.5"])
    }

    @Test func anEntryWithoutSeriesIsAlone() {
        #expect(MediaScanRules.isOnlyEntryOfItsSeries(at: 0, seriesIDs: ["a", "b", nil]))
        #expect(!MediaScanRules.isOnlyEntryOfItsSeries(at: 0, seriesIDs: ["a", "b", "a"]))
        #expect(MediaScanRules.isOnlyEntryOfItsSeries(at: 2, seriesIDs: [nil, nil, nil]))
    }

    /// The entries' keys come from their records: files of one series share the
    /// key when the records do not tell their frames.
    @Test func readsTheClipsWhoseRecordsDoNotTellTheirFrames() {
        func reads(_ frames: [Int]) -> [Bool] {
            let keys = frames.enumerated().map { index, frames in
                MediaScanRules.seriesID(seriesNumber: "1", seriesInstanceUID: "1.2.3", sopInstanceUID: "1.2.3.\(index)", numberOfFrames: frames)
            }
            return frames.indices.map { MediaScanRules.readsFile(ofMultiframeEntryAt: $0, numberOfFrames: frames[$0], seriesIDs: keys) }
        }
        #expect(reads([0, 0]) == [true, true])
        #expect(reads([0]) == [true])
        #expect(reads([1, 1]) == [false, false])
        // Read before too: a file with frames has a key of its own.
        #expect(reads([30, 45]) == [true, true])
    }

    @Test func buildsTheFileOfARecord() {
        #expect(MediaScanRules.referencedFilePath("IMAGES\\IM1", basePath: "/V") == "/V/IMAGES/IM1")
        #expect(MediaScanRules.acceptsReferencedFilePath("/V/" + String(repeating: "a", count: 1020)))
        #expect(!MediaScanRules.acceptsReferencedFilePath("/V/" + String(repeating: "a", count: 1021)))
        #expect(MediaScanRules.fileType(forTransferSyntax: "1.2.840.10008.1.2.4.101") == "DICOMMPEG2")
        #expect(MediaScanRules.fileType(forTransferSyntax: "1.2.840.10008.1.2.4.100") == "DICOMMPEG2")
        #expect(MediaScanRules.fileType(forTransferSyntax: nil) == "DICOM")
    }

    /// The key of a single-frame entry is made of the series number and the
    /// series UID alone: the SOP instance UID takes no part, whatever the
    /// record says of its frames below two.
    @Test(arguments: [0, 1])
    func aSingleFrameEntryIsKeyedByItsSeries(_ frames: Int) {
        func key(_ number: String?, _ series: String?, _ instance: String? = "1.3") -> String? {
            MediaScanRules.seriesID(seriesNumber: number, seriesInstanceUID: series, sopInstanceUID: instance,
                                    numberOfFrames: frames)
        }
        #expect(key("7", "1.2") == "00000007 1.2")
        #expect(key("7", "1.2", nil) == "00000007 1.2")
        #expect(key("-1", nil) == "-00000001 (null)")
        #expect(key("abc", "1.2") == "00000000 1.2")
        #expect(key(nil, "1.2") == "1.2")
        #expect(key(nil, nil) == nil)
    }

    /// A multi-frame entry is a series of its own: its key carries the SOP
    /// instance UID after the series UID, each "(null)" when the record has
    /// none, so two files of one series never share a key.
    @Test func aMultiFrameEntryIsKeyedByItsSeriesAndInstance() {
        func key(_ number: String?, _ series: String?, _ instance: String?, frames: Int = 4) -> String? {
            MediaScanRules.seriesID(seriesNumber: number, seriesInstanceUID: series, sopInstanceUID: instance,
                                    numberOfFrames: frames)
        }
        #expect(key("7", "1.2", "1.3") == "00000007 1.2-1.3")
        #expect(key(nil, "1.2", "1.3") == "1.2-1.3")
        #expect(key("7", nil, "1.3") == "00000007 (null)-1.3")
        #expect(key("7", "1.2", nil) == "00000007 1.2-(null)")
        #expect(key(nil, nil, nil, frames: 2) == "(null)-(null)")
        #expect(key("7", "1.2", "1.3") != key("7", "1.2", "1.4"))
        #expect(key("7", "1.2", "1.3", frames: 2) == key("7", "1.2", "1.3", frames: 300))
    }

    @Test(arguments: ["", "..\\OUT", "DIR\\..\\IM1", ".\\IM1", "/OUT", "DIR/../OUT", "\\OUT", "DIR\\\\IM1", "DIR\\", "IM\0"])
    func rejectsInvalidReferencedFileIDs(_ id: String) {
        #expect(MediaScanRules.referencedFilePath(id, basePath: "/V") == nil)
    }

    @Test func theFallbackFindsOnlyFilesInTheFileSet() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fileSetPath = root.appendingPathComponent("media")
        let outsidePath = root.appendingPathComponent("media-sibling")
        try files.createDirectory(at: fileSetPath, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: outsidePath, withIntermediateDirectories: false)
        let external = outsidePath.appendingPathComponent("OUT.dcm")
        let local = fileSetPath.appendingPathComponent("img.dcm")
        try Data().write(to: external)
        try Data().write(to: local)
        let link = fileSetPath.appendingPathComponent("IMG")
        try files.createSymbolicLink(at: link, withDestinationURL: external)
        let fileSet = try #require(MediaScanRules.FileSetDirectory(fileSetPath.path))
        #expect(!fileSet.contains(link.path))
        #expect(!fileSet.contains(external.path))
        #expect(fileSet.contains(local.path))
        #expect(MediaScanRules.listedPath(matching: link.path, in: MediaScanRules.ListedFiles([link.path, local.path]), fileSet: fileSet) == local.path)
    }
}
