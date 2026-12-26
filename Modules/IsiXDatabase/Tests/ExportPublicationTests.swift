//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreMedia
import Foundation
import Testing
@testable import IsiXDatabase

@Suite struct ExportPublicationTests {
    @Test func patientArchivesGroupByIdentityAndAvoidBothDestinationsAndStagedNames() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: base) }
        try Data([9]).write(to: base.appendingPathComponent("A.zip"))
        let publication = try ExportPublication(directory: base.path)
        var archives = DICOMExportArchives(perPatient: true)
        archives.add(folder: "/work/A", patient: "first")
        archives.add(folder: "/work/A 2", patient: "second")
        archives.add(folder: "/work/B", patient: "first")
        var seen: [[String]] = []
        try archives.stage(in: publication, combinedPath: { _ in "combined.zip" }, cancelled: { false }) { folders, path in
            seen.append(folders)
            try Data([UInt8(seen.count)]).write(to: URL(fileURLWithPath: path))
        }
        #expect(seen == [["/work/A", "/work/B"], ["/work/A 2"]])
        try publication.publish(replacing: [], cancelled: { false })
        for (name, value) in [("A.zip", UInt8(9)), ("A 2.zip", 1), ("A 2 2.zip", 2)] {
            #expect(try Data(contentsOf: base.appendingPathComponent(name)) == Data([value]))
        }
    }

    @Test(arguments: [false, true]) func unfinishedPatientArchivesLeaveNoPartialBatch(cancel: Bool) throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: base) }
        let publication = try ExportPublication(directory: base.path)
        var archives = DICOMExportArchives(perPatient: true)
        for name in ["A", "B", "C"] { archives.add(folder: "/work/" + name, patient: name) }
        var started = 0
        #expect(throws: CocoaError.self) {
            try archives.stage(in: publication, combinedPath: { _ in "combined.zip" }, cancelled: { cancel && started == 1 }) { _, path in
                started += 1
                if started == 2 { throw CocoaError(.fileWriteOutOfSpace) }
                try Data([1]).write(to: URL(fileURLWithPath: path))
            }
        }
        #expect(started == (cancel ? 1 : 2))
        publication.withdraw()
        #expect(try files.contentsOfDirectory(atPath: base.path).isEmpty)
    }

    @Test func singleFileSurvivesCancellationAndFailure() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let movie = base.appendingPathComponent("video.mov")
        let original = Data([7, 8]), replacement = Data([9, 10])
        try original.write(to: movie)
        var drafts: [URL] = []
        func stage(_ draft: URL) throws {
            drafts.append(draft.deletingLastPathComponent())
            try replacement.write(to: draft)
            #expect(try Data(contentsOf: movie) == original)
        }
        let cancelled = try ExportPublication.writeFile(at: movie) { draft in
            try stage(draft)
            return false
        }
        #expect(!cancelled)
        #expect(try Data(contentsOf: movie) == original)
        #expect(throws: CocoaError.self) {
            try ExportPublication.writeFile(at: movie) { draft in
                try stage(draft)
                throw CocoaError(.fileWriteUnknown)
            }
        }
        #expect(try Data(contentsOf: movie) == original)
        // A writer reporting success without producing a file must fail publication.
        #expect(throws: POSIXError.self) {
            try ExportPublication.writeFile(at: movie) { draft in
                drafts.append(draft.deletingLastPathComponent())
                return true
            }
        }
        #expect(try Data(contentsOf: movie) == original)
        let delivered = try ExportPublication.writeFile(at: movie) { draft in
            try stage(draft)
            return true
        }
        #expect(delivered)
        #expect(try Data(contentsOf: movie) == replacement)
        let other = base.appendingPathComponent("new.mov")
        #expect(throws: POSIXError.self) {
            try ExportPublication.writeFile(at: other) { draft in
                drafts.append(draft.deletingLastPathComponent())
                try replacement.write(to: draft)
                try original.write(to: other)
                return true
            }
        }
        #expect(try Data(contentsOf: other) == original)
        #expect(drafts.allSatisfy { !fm.fileExists(atPath: $0.path) })
    }

    @Test func aVolumeWithoutExclusiveRenameTakesNewFiles() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let movie = base.appendingPathComponent("video.mov"), volume = VolumeRename.stepped()
        #expect(try ExportPublication.writeFile(at: movie, rename: volume) { try Data([1]).write(to: $0); return true })
        #expect(try Data(contentsOf: movie) == Data([1]))
        let other = base.appendingPathComponent("other.mov")
        #expect(throws: POSIXError(.EEXIST)) {
            try ExportPublication.writeFile(at: other, rename: volume) { draft in
                try Data([2]).write(to: draft)
                try Data([3]).write(to: other)
                return true
            }
        }
        #expect(try Data(contentsOf: other) == Data([3]))

        try Data([4]).write(to: base.appendingPathComponent("cropped-0000.dcm"))
        var crops = CropExportResult(total: 2, destination: base, rename: volume)
        for value in [5, 6] as [UInt8] { crops.write { try Data([value]).write(to: $0) } }
        #expect(crops.state == .complete)
        #expect(crops.outputs.map(\.lastPathComponent) == ["cropped-0001.dcm", "cropped-0002.dcm"])
        #expect(try Data(contentsOf: base.appendingPathComponent("cropped-0000.dcm")) == Data([4]))
    }

    @Test func moviePresentationTimesRemainExact() {
        for fps in 1...30 {
            let timing = MovieTiming(framesPerSecond: fps)
            var presentation = CMTime.zero
            for _ in 0..<(60 * fps) { presentation = CMTimeAdd(presentation, timing.frameDuration) }
            #expect(presentation == CMTime(value: 60, timescale: 1))
            #expect(timing.framesPerSecond == Int32(fps))
        }
        for fps in [-1, 0, Int.max] {
            #expect(MovieTiming(framesPerSecond: fps).frameDuration == CMTime(value: 1, timescale: 10))
        }
    }

    @Test func aMovieOfFewerImagesLastsAsLongAsTheExam() {
        for (count, step, frames) in [(399, 1, 399), (400, 2, 200), (600, 2, 300), (800, 2, 400), (801, 4, 201), (1_700, 8, 213)] {
            #expect(MovieTiming.step(shortening: count, to: 400) == step)
            #expect(Array(stride(from: 0, to: count, by: step)).count == frames)
        }
        #expect(MovieTiming.step(shortening: 600, to: 2) == 1 && MovieTiming.step(shortening: 600, to: 0) == 1)
        for step in [1, 2, 8] {
            // 25 / 2 is not a rate: 600 images at 25 per second last 24 seconds whatever the step.
            for (rate, seconds) in [(30, 20), (25, 24)] {
                let timing = MovieTiming(framesPerSecond: rate, step: step)
                var end = CMTime.zero
                for _ in 0..<(600 / step) { end = CMTimeAdd(end, timing.frameDuration) }
                #expect(end == CMTime(value: CMTimeValue(seconds), timescale: 1))
                #expect(timing.framesPerSecond == Int32(rate) && timing.encodedFramesPerSecond == Double(rate) / Double(step))
            }
        }
        #expect(MovieTiming(framesPerSecond: 30, step: 0).frameDuration == MovieTiming(framesPerSecond: 30).frameDuration)
    }

    @Test func stagedMediumSurvivesCancellationAndConflicts() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let destination = base.appendingPathComponent("volume")
        let source = base.appendingPathComponent("input")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: base) }
        for path in [destination, source] {
            try fm.createDirectory(at: path, withIntermediateDirectories: true)
        }
        let old = destination.appendingPathComponent("DICOMDIR")
        try Data([1]).write(to: old)
        try Data([2]).write(to: source.appendingPathComponent("DICOMDIR"))
        try Data([3]).write(to: source.appendingPathComponent("DICOM"))
        for stop in 1...6 {
            var pass = 0
            #expect(throws: CocoaError.self) {
                try ExportPublication.writeMedium(from: source, to: destination.path) {
                    pass += 1
                    return pass == stop
                }
            }
            #expect(try Data(contentsOf: old) == Data([1]))
            #expect(try fm.contentsOfDirectory(atPath: destination.path) == ["DICOMDIR"])
        }
        do {
            let batch = try ExportPublication(directory: destination.path)
            try Data([4]).write(to: batch.staging.appendingPathComponent("DICOMDIR"))
            #expect(throws: (any Error).self) { try batch.publish(replacing: [], cancelled: { false }) }
            #expect(try Data(contentsOf: old) == Data([1]))
        }
        try ExportPublication.writeMedium(from: source, to: destination.path) { false }
        #expect(try Data(contentsOf: old) == Data([2]))
        #expect(try fm.contentsOfDirectory(atPath: destination.path).sorted() == ["DICOM", "DICOMDIR"])
    }

    /// A folder with the medium's previous contents, the item named locked as
    /// the Finder does, and new contents to write over them.
    private func withLockedMedium(_ locked: String, _ body: (_ medium: URL, _ source: URL) throws -> Void) throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let medium = base.appendingPathComponent("volume"), source = base.appendingPathComponent("input")
        defer {
            for path in (try? fm.subpathsOfDirectory(atPath: base.path)) ?? [] { _ = lchflags(base.appendingPathComponent(path).path, 0) }
            try? fm.removeItem(at: base)
        }
        for folder in [medium.appendingPathComponent("PACA"), source] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for name in ["PACA/1", "PACA/2", "PACA/3", "ROOT"] {
            try Data(name.utf8).write(to: medium.appendingPathComponent(name))
        }
        try Data([2]).write(to: source.appendingPathComponent("DICOMDIR"))
        try #require(lchflags(medium.appendingPathComponent(locked).path, UInt32(UF_IMMUTABLE)) == 0)
        try body(medium, source)
    }

    @Test(arguments: ["PACA/2", "PACA", "ROOT"]) func lockedFilesDoNotStayOnTheMedium(locked: String) throws {
        let fm = FileManager.default
        try withLockedMedium(locked) { medium, source in
            // Cancelled at each step, everything is back as it was, the lock too.
            var stop = 1, finished = false
            while !finished {
                var pass = 0
                do {
                    try ExportPublication.writeMedium(from: source, to: medium.path) {
                        pass += 1
                        return pass == stop
                    }
                    finished = true
                } catch let error as CocoaError {
                    #expect(error.code == .userCancelled)
                    #expect(try fm.contentsOfDirectory(atPath: medium.path).sorted() == ["PACA", "ROOT"])
                    for name in ["PACA/1", "PACA/2", "PACA/3", "ROOT"] {
                        #expect(try Data(contentsOf: medium.appendingPathComponent(name)) == Data(name.utf8))
                    }
                    var info = stat()
                    #expect(lstat(medium.appendingPathComponent(locked).path, &info) == 0)
                    #expect(info.st_flags & UInt32(UF_IMMUTABLE) != 0)
                }
                stop += 1
                try #require(stop < 20)
            }
            #expect(stop > 6)
            #expect(try fm.subpathsOfDirectory(atPath: medium.path) == ["DICOMDIR"])
        }
    }

    @Test func previousContentsThatStayAreReported() throws {
        let fm = FileManager.default
        try withLockedMedium("ROOT") { medium, source in
            // Nothing can be deleted from a folder that is not to be written.
            let closed = medium.appendingPathComponent("PACA/closed")
            try fm.createDirectory(at: closed, withIntermediateDirectories: false)
            try Data([1]).write(to: closed.appendingPathComponent("4"))
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: closed.path)
            var left: URL?
            do {
                try ExportPublication.writeMedium(from: source, to: medium.path) { false }
                Issue.record("The files left behind were not reported")
            } catch let error as ExportPublication.PreviousContentsLeft {
                left = error.folder
                #expect(error.localizedDescription.contains(error.folder.path))
            }
            let folder = try #require(left)
            #expect(try Data(contentsOf: medium.appendingPathComponent("DICOMDIR")) == Data([2]))
            #expect(fm.fileExists(atPath: folder.appendingPathComponent("PACA/closed/4").path))
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.appendingPathComponent("PACA/closed").path)
        }
    }

    @Test func fullMediumRetriesWithRecoveryAndRestoresOnFailureOrCancellation() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let source = base.appendingPathComponent("new")
        let volume = base.appendingPathComponent("volume")
        let backup = base.appendingPathComponent("recovery")
        let old = volume.appendingPathComponent("DICOM/old")
        for folder in [old.deletingLastPathComponent(), source, backup] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data([1]).write(to: old)
        try Data([2]).write(to: source.appendingPathComponent("replacement"))
        for scenario in ["failure", "cancellation", "success"] {
            var attempts = 0
            func run() throws {
                try ExportPublication.writeMedium(from: source, to: volume.path, cancelled: {
                    scenario == "cancellation" && attempts == 2
                }, recoveryParent: backup) { file, draft in
                    attempts += 1
                    if attempts == 1 {
                        try Data([0]).write(to: draft)
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    #expect(!fm.fileExists(atPath: old.path))
                    let saved = try #require(fm.contentsOfDirectory(at: backup, includingPropertiesForKeys: nil).first)
                    #expect(try Data(contentsOf: saved.appendingPathComponent("DICOM/old")) == Data([1]))
                    if scenario == "failure" { throw CocoaError(.fileWriteNoPermission) }
                    try fm.copyItem(at: file, to: draft)
                }
            }
            if scenario == "success" {
                try run()
                #expect(try Data(contentsOf: volume.appendingPathComponent("replacement")) == Data([2]))
            } else {
                #expect(throws: CocoaError.self) { try run() }
                #expect(try Data(contentsOf: old) == Data([1]))
                #expect(try fm.contentsOfDirectory(atPath: volume.path) == ["DICOM"])
            }
            #expect(attempts == 2)
            #expect(try fm.contentsOfDirectory(atPath: backup.path).isEmpty)
        }
    }
}

/// The hidden folder an export prepares its files in.
extension ExportPublicationTests {
    private func withDestination(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    private func names(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    /// Writes files at their paths under `folder`, their contents being the paths.
    private func write(_ files: [String], in folder: URL) throws {
        for file in files {
            let url = folder.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(file.utf8).write(to: url)
        }
    }

    /// The number of a process that ended.
    private func endedProcess() throws -> pid_t {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        return process.processIdentifier
    }

    @Test func theStagingFolderGoesWithTheEndOfThePublication() throws {
        try withDestination { destination in
            // Each stays referenced past its end, as by a caller with a message on screen.
            var kept: [ExportPublication] = []
            func start() throws -> ExportPublication {
                let publication = try ExportPublication(directory: destination.path)
                try write(["SMITH/1"], in: publication.staging)
                kept.append(publication)
                return publication
            }
            try start().publish(replacing: [], cancelled: { false })
            #expect(try names(destination) == ["SMITH"])
            // SMITH is there and its replacement was not confirmed.
            #expect(throws: CocoaError.self) { try start().publish(replacing: [], cancelled: { false }) }
            #expect(try names(destination) == ["SMITH"])
            #expect(throws: CocoaError.self) { try start().publishMedia(confirm: { _ in false }, cancelled: { false }) }
            #expect(try names(destination) == ["SMITH"])
            try start().withdraw()
            #expect(try names(destination) == ["SMITH"])
            #expect(kept.count == 4)
        }
    }

    @Test func leftoversOfAnEndedProcessGoWithTheNextExport() throws {
        try withDestination { destination in
            let ended = try endedProcess()
            let left = ExportPublication.stagingName(process: ended)
            let another = ExportPublication.stagingName(process: getppid())
            // Of a process that ended, whose number another one has now.
            let reused = ExportPublication.stagingName(process: getppid(), started: 1)
            let elsewhere = ExportPublication.stagingName(mac: "0", process: ended)
            let earlier = ".isix-export-" + UUID().uuidString
            try write([left, reused, another, elsewhere, earlier].map { $0 + "/SMITH/1" } + [".isix-export-notes/1"], in: destination)
            let first = try ExportPublication(directory: destination.path)
            try write(["JONES/1"], in: first.staging)
            // An export beside it leaves alone all that may still be under way.
            let second = try ExportPublication(directory: destination.path)
            let staging = [first, second].map(\.staging.lastPathComponent)
            #expect(try names(destination) == ([another, elsewhere, earlier, ".isix-export-notes"] + staging).sorted())
            try first.publish(replacing: [], cancelled: { false })
            #expect(try names(destination.appendingPathComponent("JONES")) == ["1"])
            // Those that do not say whether they are go once nothing changes them for a day.
            ExportPublication.recover(in: destination, now: Date().addingTimeInterval(90_000))
            #expect(try names(destination) == ([another, ".isix-export-notes", "JONES"] + staging.suffix(1)).sorted())
            second.withdraw()
        }
    }

    /// A process killed while it published: between taking the previous folder
    /// away and putting the new one in its place, or once all was in place.
    @Test func aPublicationCutShortIsUndoneNotLost() throws {
        try withDestination { destination in
            let ended = try endedProcess()
            let backup = "/.isix-previous-" + UUID().uuidString
            let cut = ExportPublication.stagingName(process: ended), done = ExportPublication.stagingName(process: ended)
            let taken = ExportPublication.stagingName(process: ended)
            try write([cut + "/B/new", cut + backup + "/A/old", cut + backup + "/B/old", "A/new",
                       done + backup + "/C/old",
                       taken + "/D/new", taken + backup + "/D/old", "D/other"], in: destination)
            ExportPublication.recover(in: destination)
            // D was taken by something else: its previous contents are nowhere but there.
            #expect(try names(destination) == [taken, "A", "B", "D"].sorted())
            #expect(try names(destination.appendingPathComponent("A")) == ["new"])
            #expect(try names(destination.appendingPathComponent("B")) == ["old"])
            #expect(FileManager.default.fileExists(atPath: destination.appendingPathComponent(taken + backup + "/D/old").path))

            // A medium is replaced whole, with what is put back in it.
            let source = destination.appendingPathComponent("input"), medium = destination.appendingPathComponent("medium")
            try write(["DICOMDIR"], in: source)
            try write([cut + "/DICOMDIR", cut + backup + "/OLD"], in: medium)
            try ExportPublication.writeMedium(from: source, to: medium.path) { false }
            #expect(try names(medium) == ["DICOMDIR"])
        }
    }
}

/// Quitting withdraws the exports of the whole process: in a process of its
/// own, away from those of the tests beside it.
@Suite struct ExportPublicationQuitTests {
    @Test func quittingTakesAwayWhatIsPreparedAndWaitsForWhatIsPublished() async {
        await #expect(processExitsWith: .success) { try Self.quitWithExportsUnderWay() }
    }

    private static func quitWithExportsUnderWay() throws {
        let files = FileManager.default
        let destination = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: destination, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: destination) }
        let path = destination.path
        let preparing = try ExportPublication(directory: path)
        try Data([1]).write(to: preparing.staging.appendingPathComponent("SMITH"))
        let moving = DispatchSemaphore(value: 0)
        Task.detached {
            let publication = try ExportPublication(directory: path)
            try Data([2]).write(to: publication.staging.appendingPathComponent("JONES"))
            try publication.publish(replacing: []) {
                moving.signal()
                Thread.sleep(forTimeInterval: 0.2)
                return false
            }
        }
        try #require(moving.wait(timeout: .now() + 20) == .success)
        ExportPublication.withdrawAll(before: Date().addingTimeInterval(20))
        #expect(try files.contentsOfDirectory(atPath: path) == ["JONES"])
        #expect(throws: CocoaError.self) { try preparing.publish(replacing: [], cancelled: { false }) }
        #expect(try files.contentsOfDirectory(atPath: path) == ["JONES"])
    }
}

/// The files of the portable viewer, a byte each.
private let packageFiles = ["Autorun.inf", "Licence.txt", "Readme.txt", "viewer-linux.sh", "viewer-win32.exe", "viewer-win32.l4j.ini",
                            "weasis/weasis-launcher.jar", "weasis/felix.jar", "weasis/substance.jar", "weasis/conf/config.properties",
                            "weasis/bundle/weasis-dicom-codec-3.6.0.jar.xz", "weasis/bundle/weasis-dicom-explorer-3.6.0.jar.xz"]

private func makePackage(at package: URL) throws {
    for name in packageFiles {
        let url = package.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([5]).write(to: url)
    }
}

extension ExportPublicationTests {
    /// An export with the viewer, then others of the same patient merged into
    /// its folder: the steps of the exporter, with the DICOMDIR standing for
    /// the list of the files it was made of.
    @Test func aMergeTakesTheViewerOutOfTheCopyAndInstallsItAgain() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        try makePackage(at: base.appendingPathComponent("weasis"))
        let destination = base.appendingPathComponent("destination"), exported = destination.appendingPathComponent("SMITH")
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        func files(_ folder: URL) throws -> Set<String> {
            Set(try fm.subpathsOfDirectory(atPath: folder.path).filter {
                var isFolder: ObjCBool = false
                return fm.fileExists(atPath: folder.appendingPathComponent($0).path, isDirectory: &isFolder) && !isFolder.boolValue
            })
        }
        func export(_ name: String, removing: Bool = true, cancel: Bool = false) throws {
            let publication = try ExportPublication(directory: destination.path)
            let folder = publication.staging.appendingPathComponent("SMITH")
            let merging = fm.fileExists(atPath: exported.path)
            if merging {
                try fm.copyItem(at: exported, to: folder)
                if removing {
                    #expect(try PortableMedia.removeInstalled(from: folder))
                    #expect(try files(folder).allSatisfy { $0 == "DICOMDIR" || $0.hasPrefix("DICOM/") })
                }
            }
            let image = folder.appendingPathComponent("DICOM/" + name)
            try fm.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(name.utf8).write(to: image)
            let indexed = try files(folder).filter { $0.hasPrefix("DICOM/") }.sorted()
            try Data(indexed.joined(separator: "\n").utf8).write(to: folder.appendingPathComponent("DICOMDIR"))
            try PortableMedia.install(from: base, into: folder, indexed: indexed.map { folder.appendingPathComponent($0).path },
                                      expected: [image.path], cancelled: { cancel })
            try publication.publish(replacing: merging ? ["SMITH"] : [], cancelled: { false })
        }
        try export("00001")
        let first = try files(exported)
        #expect(first == Set(packageFiles + ["DICOMDIR", "DICOM/00001"]))
        // With the viewer left in the copy, as before, the installation refuses
        // its files; so it does when cancelled. What was there is not touched.
        #expect(throws: CocoaError.self) { try export("00002", removing: false) }
        #expect(throws: CocoaError.self) { try export("00002", cancel: true) }
        #expect(try files(exported) == first)
        #expect(try fm.contentsOfDirectory(atPath: destination.path) == ["SMITH"])

        try export("00002")
        #expect(try files(exported) == first.union(["DICOM/00002"]))
        #expect(try String(contentsOf: exported.appendingPathComponent("DICOMDIR"), encoding: .utf8) == "DICOM/00001\nDICOM/00002")

        // Files of those names in a folder without the viewer are the user's.
        let own = base.appendingPathComponent("own")
        try fm.createDirectory(at: own, withIntermediateDirectories: false)
        try Data([9]).write(to: own.appendingPathComponent("Readme.txt"))
        #expect(try PortableMedia.removeInstalled(from: own) == false)
        #expect(try files(own) == ["Readme.txt"])
    }

    @Test func portableViewerRequiresCompleteResourcesAndRelativeImages() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let package = base.appendingPathComponent("weasis")
        let medium = base.appendingPathComponent("medium")
        let file = medium.appendingPathComponent("DICOM/00001")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([3]).write(to: file)
        try Data([4]).write(to: medium.appendingPathComponent("DICOMDIR"))
        #expect(!PortableMedia.available(in: base))
        #expect(PortableMedia.packageBytes(in: base) == 0)
        try makePackage(at: package)
        #expect(PortableMedia.available(in: base))
        #expect(PortableMedia.packageBytes(in: base) == 12)
        let larger = package.appendingPathComponent("weasis/bundle/data.bin")
        try Data(count: 18 * 1024 * 1024).write(to: larger)
        try Data(count: 500).write(to: package.appendingPathComponent("unselected"))
        #expect(PortableMedia.packageBytes(in: base) == 12 + 18 * 1024 * 1024)
        try fm.removeItem(at: larger)
        func install(_ paths: [String], cancel: Bool = false) throws {
            try PortableMedia.install(from: base, into: medium, indexed: paths, expected: [file.path], cancelled: { cancel })
        }
        #expect(throws: CocoaError.self) { try install([]) }
        #expect(throws: CocoaError.self) { try install([file.path, package.path]) }
        #expect(throws: CocoaError.self) { try install([file.path], cancel: true) }
        let link = package.appendingPathComponent("weasis/link")
        try fm.createSymbolicLink(at: link, withDestinationURL: base)
        #expect(PortableMedia.packageBytes(in: base) == 0)
        #expect(throws: CocoaError.self) { try install([file.path]) }
        try fm.removeItem(at: link)
        try install([file.path])
        #expect(try Data(contentsOf: medium.appendingPathComponent("Licence.txt")) == Data([5]))
        #expect(try Data(contentsOf: file) == Data([3]))
    }
}
