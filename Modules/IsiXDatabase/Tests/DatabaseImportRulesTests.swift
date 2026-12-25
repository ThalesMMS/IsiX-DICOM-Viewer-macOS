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

@Suite struct DatabaseImportRulesTests {
    @Test func onlyFilesUnderTheDataFolderAreManaged() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let directory = root.appendingPathComponent("DATABASE.noindex").path
        let backup = directory + "-backup"
        for parent in [directory, backup] {
            try manager.createDirectory(atPath: parent + "/1000", withIntermediateDirectories: true)
            try Data([1]).write(to: URL(fileURLWithPath: parent + "/1000/2.dcm"))
        }
        let local = directory + "/1000/2.dcm"
        let external = backup + "/1000/2.dcm"
        try manager.createSymbolicLink(atPath: directory + "/link", withDestinationPath: backup)
        try manager.createSymbolicLink(atPath: directory + "/leaf", withDestinationPath: external)
        try manager.createSymbolicLink(atPath: backup + "/link", withDestinationPath: directory)
        let others = [external, directory + "/../DATABASE.noindex-backup/1000/2.dcm",
                      directory + "/link/1000/2.dcm", directory + "/leaf", backup + "/link/1000/2.dcm"]
        #expect(DatabaseCopyRule.filesOutside(dataDirectory: directory, in: [local] + others) == others)
        #expect(DatabaseCopyRule.isManagedFile(directory + "/./1000//2.dcm", in: directory + "/"))
        for original in others + [directory, directory + "/1000", directory + "/missing"] {
            #expect(!DatabaseCopyRule.isManagedFile(original, in: directory))
        }
        #expect(!DatabaseCopyRule.isManagedFile(local, in: ""))
        #expect(!DatabaseCopyRule.isManagedFile(local, in: "/"))

        // A link never takes the place of the file the database holds.
        #expect(DatabaseCopyRule.keepsStoredCopy(local, whenManagedFileArrives: false, in: directory))
        #expect(!DatabaseCopyRule.keepsStoredCopy(local, whenManagedFileArrives: true, in: directory))
        for stored in [external, directory + "/missing.dcm", nil] {
            #expect(!DatabaseCopyRule.keepsStoredCopy(stored, whenManagedFileArrives: false, in: directory))
        }
    }

    @Test func aTakenNameGetsANumberAndKeepsItsExtension() {
        var taken: Set<String> = ["/in/readme.txt", "/in/readme-1.txt", "/in/IM1"]
        #expect(AvailablePath.inDirectory("/in", name: "other.txt", exists: { taken.contains($0) }) == "/in/other.txt")
        #expect(AvailablePath.inDirectory("/in", name: "readme.txt", exists: { taken.contains($0) }) == "/in/readme-2.txt")
        #expect(AvailablePath.inDirectory("/in", name: "IM1", exists: { taken.contains($0) }) == "/in/IM1-1")
        taken = []
        #expect(AvailablePath.inDirectory("/in", name: "a.tar.gz", exists: { _ in true }) == "/in/a.tar-999.gz")
    }

    @Test func theVolumeIsFullBelow300MegabytesOrAHundredthOfASmallDisk() {
        let mega: UInt64 = 1024 * 1024
        #expect(StorageFreeSpace.isBelowLimit(sizeBytes: 1_000_000 * mega, freeBytes: 299 * mega))
        #expect(!StorageFreeSpace.isBelowLimit(sizeBytes: 1_000_000 * mega, freeBytes: 300 * mega))
        #expect(StorageFreeSpace.isBelowLimit(sizeBytes: 10_000 * mega, freeBytes: 99 * mega))
        #expect(!StorageFreeSpace.isBelowLimit(sizeBytes: 10_000 * mega, freeBytes: 100 * mega))
        #expect(!StorageFreeSpace.isBelowLimit(sizeBytes: 50 * mega, freeBytes: 0))
    }

    @Test func theScanRemovesLitterAndLeavesHiddenNames() {
        #expect(IncomingScanRules.entry(named: ".DS_Store") == .systemLitter)
        #expect(IncomingScanRules.entry(named: "__MACOSX") == .systemLitter)
        #expect(IncomingScanRules.entry(named: "__macosx") == .systemLitter)
        #expect(IncomingScanRules.entry(named: ".horos-extract-1") == .hidden)
        #expect(IncomingScanRules.entry(named: "IM1") == .candidate)
        #expect(IncomingScanRules.entry(named: "") == .candidate)
        #expect(IncomingScanRules.maximumFiles(preference: 0) == 100)
        #expect(IncomingScanRules.maximumFiles(preference: 5000) == 5000)
        #expect(IncomingScanRules.maximumFiles(preference: 99999) == 30000)
    }

    @Test func onlyAFileWorthCompressingIsReadForIt() {
        var asked = 0
        let worth: () -> Bool = { asked += 1; return true }
        #expect(IncomingScanRules.queuesForConversion(mayTranscode: true, isCompressed: true, listenerCompressionSettings: 1, needsCompression: worth))
        #expect(!IncomingScanRules.queuesForConversion(mayTranscode: false, isCompressed: true, listenerCompressionSettings: 1, needsCompression: worth))
        #expect(asked == 0)
        #expect(IncomingScanRules.queuesForConversion(mayTranscode: true, isCompressed: false, listenerCompressionSettings: 2, needsCompression: worth))
        #expect(asked == 1)
        #expect(!IncomingScanRules.queuesForConversion(mayTranscode: true, isCompressed: false, listenerCompressionSettings: 2, needsCompression: { false }))
        #expect(IncomingScanRules.conversion(forListenerCompressionSettings: 0) == .decompress)
        #expect(IncomingScanRules.conversion(forListenerCompressionSettings: 1) == .decompress)
        #expect(IncomingScanRules.conversion(forListenerCompressionSettings: 2) == .compress)
        #expect(IncomingScanRules.conversion(forListenerCompressionSettings: 3) == nil)
        #expect(IncomingScanRules.takesFile(isDICOM: false, readableOtherwise: { true }, destinationTaken: { true }) == false)
        #expect(IncomingScanRules.takesFile(isDICOM: true, readableOtherwise: { false }, destinationTaken: { true }))
    }

    @Test func triageAndTheLastingRulesOfTheScan() {
        #expect(IncomingScanRules.scanDuration(checkInterval: 10) == 30)
        #expect(IncomingScanRules.scanDuration(checkInterval: 0) == 0)
        #expect(IncomingScanRules.isUnexpandedArchive(named: "a.zip.horos-unexpanded"))
        #expect(!IncomingScanRules.isUnexpandedArchive(named: "a.zip"))

        #expect(IncomingScanRules.triageRefusal(stackMayMerge: true, stackError: "ignored", ivusApplies: false, ivusMayMerge: false, ivusError: "ignored") == nil)
        #expect(IncomingScanRules.triageRefusal(stackMayMerge: false, stackError: "stack", ivusApplies: false, ivusMayMerge: true, ivusError: nil) == "stack")
        #expect(IncomingScanRules.triageRefusal(stackMayMerge: false, stackError: "", ivusApplies: false, ivusMayMerge: true, ivusError: nil) == "the pixel/thumbnail stack cannot load this object")
        #expect(IncomingScanRules.triageRefusal(stackMayMerge: false, stackError: nil, ivusApplies: false, ivusMayMerge: true, ivusError: nil) == "the pixel/thumbnail stack cannot load this object")
        // An object the IVUS gate applies to answers for itself.
        #expect(IncomingScanRules.triageRefusal(stackMayMerge: false, stackError: "stack", ivusApplies: true, ivusMayMerge: true, ivusError: nil) == nil)
        #expect(IncomingScanRules.triageRefusal(stackMayMerge: true, stackError: nil, ivusApplies: true, ivusMayMerge: false, ivusError: "ivus") == "ivus")
        #expect(IncomingScanRules.triageRefusal(stackMayMerge: true, stackError: nil, ivusApplies: true, ivusMayMerge: false, ivusError: "") == "the thumbnail stack cannot load this IVUS/US object")
    }

    private func multipart(_ parts: [Data], closed: Bool = true) -> Data {
        var body = Data("--frontier\r\n".utf8)
        for (index, part) in parts.enumerated() {
            body += Data("Content-Type: application/dicom;transfer-syntax=1.2.840.10008.1.2.1\r\n\r\n".utf8)
            body += part
            body += Data((index == parts.count - 1 ? (closed ? "\r\n--frontier--\r\n" : "\r\n") : "\r\n--frontier\r\n").utf8)
        }
        return body
    }

    private func dicom(_ fill: UInt8, _ size: Int) -> Data {
        return Data(repeating: 0, count: 128) + Data("DICM".utf8) + Data(repeating: fill, count: size)
    }

    @Test func aMultipartBodyIsCutIntoItsDICOMFiles() {
        let one = dicom(1, 2000), two = dicom(2, 3000)
        let body = multipart([one, two])
        #expect(WADORSMultipart.announcesDICOMParts(body.prefix(WADORSMultipart.probeLength)))
        #expect(!WADORSMultipart.announcesDICOMParts(Data(repeating: 0, count: 2000)))
        #expect(!WADORSMultipart.announcesDICOMParts(Data("application/dicom;".utf8)))
        let cut = WADORSMultipart.dicomParts(in: body)
        #expect(!cut.malformed)
        #expect(cut.parts.map { body.subdata(in: $0) } == [one, two])
        // Without its closing boundary the last part claims more than the body has.
        let open = WADORSMultipart.dicomParts(in: multipart([one, two], closed: false))
        #expect(open.malformed && open.parts.count == 1)
        #expect(WADORSMultipart.dicomParts(in: Data("--x".utf8)).malformed)
        #expect(WADORSMultipart.dicomParts(in: Data(repeating: 0x41, count: 4000)) == ([], false))
    }

    @Test func aBodyCutShortIsKeptAsideBeforeItsPartsAreWritten() {
        let one = dicom(1, 2000), two = dicom(2, 3000)
        let body = multipart([one, two], closed: false)
        var steps: [String] = []
        var written: [Data] = []
        let kept = WADORSMultipart.unpack(body, keepAside: {
            steps.append("kept")
            return true
        }, write: {
            steps.append("written")
            written.append($0)
            return true
        })
        #expect(kept == .keptAside)
        #expect(steps == ["kept", "written"])
        #expect(written == [one])

        // Left in the folder it would give the same parts again on every scan.
        written = []
        let stays = WADORSMultipart.unpack(body, keepAside: { false }, write: { written.append($0); return true })
        #expect(stays == .stays)
        #expect(written.isEmpty)
    }

    @Test func aPartThatCouldNotBeWrittenKeepsTheBody() {
        let one = dicom(1, 2000), two = dicom(2, 3000), three = dicom(3, 1000)
        let body = multipart([one, two, three])
        var attempts = 0
        var keptAside = 0
        let kept = WADORSMultipart.unpack(body, keepAside: {
            keptAside += 1
            return true
        }, write: { _ in
            attempts += 1
            return attempts != 2
        })
        #expect(kept == .keptAside)
        #expect(attempts == 3)
        #expect(keptAside == 1)

        attempts = 0
        let stays = WADORSMultipart.unpack(body, keepAside: { false }, write: { _ in
            attempts += 1
            return attempts != 2
        })
        #expect(stays == .stays)
    }

    @Test func aWholeBodyIsNotKeptAside() {
        let body = multipart([dicom(1, 2000), dicom(2, 3000)])
        var written = 0
        let split = WADORSMultipart.unpack(body, keepAside: {
            Issue.record("a whole body has no reason to be kept aside")
            return false
        }, write: { _ in
            written += 1
            return true
        })
        #expect(split == .split)
        #expect(written == 2)
        #expect(WADORSMultipart.unpack(body, keepAside: { false }, write: { _ in false }) == .notSplit)
        #expect(WADORSMultipart.unpack(Data(repeating: 0x41, count: 4000), keepAside: { false }, write: { _ in true }) == .notSplit)
    }

    @Test func aReportFromTheCloudNeedsSomethingToSaySo() {
        #expect(CloudReportCandidate.looksLikeReport(isPDFOrStructuredReport: true, modality: nil, seriesDescription: nil, manufacturer: nil))
        #expect(CloudReportCandidate.looksLikeReport(isPDFOrStructuredReport: false, modality: "doc", seriesDescription: nil, manufacturer: nil))
        #expect(CloudReportCandidate.looksLikeReport(isPDFOrStructuredReport: false, modality: "CT", seriesDescription: "my cloud", manufacturer: nil))
        #expect(CloudReportCandidate.looksLikeReport(isPDFOrStructuredReport: false, modality: nil, seriesDescription: "", manufacturer: "CLOUD inc"))
        #expect(!CloudReportCandidate.looksLikeReport(isPDFOrStructuredReport: false, modality: "", seriesDescription: "", manufacturer: ""))
    }

    @Test func conversionWorkIsSharedOut() {
        #expect(ConversionBatches.minimumChunkSize(fileCount: 50) == 100)
        #expect(ConversionBatches.minimumChunkSize(fileCount: 5000) == 500)
        #expect(ConversionBatches.concurrentChunks(processorCount: 1) == 1)
        #expect(ConversionBatches.concurrentChunks(processorCount: 10) == 9)
    }

    @Test func anIncompleteCopySaysWhatIsMissing() {
        #expect(!ImportShortfall.copyIsIncomplete(failedCopies: 0, copied: 3, indexed: 3))
        #expect(ImportShortfall.copyIsIncomplete(failedCopies: 0, copied: 3, indexed: 2))
        #expect(ImportShortfall.copyLogLine(offered: 5, copied: 3, indexed: 2, failedCopies: 2, firstFailure: "gone")
                == "(copyFilesThread): 5 file(s) offered, 3 copied, 2 indexed, 2 could not be copied: gone")
        #expect(ImportShortfall.alertMessage(failedCopies: 0, firstFailure: nil, refusedFiles: [], copyFailed: "%lu %@",
                                             oneRefused: "one", manyRefused: "%lu") == nil)
        #expect(ImportShortfall.alertMessage(failedCopies: 2, firstFailure: "gone", refusedFiles: ["/a"], copyFailed: "%lu failed: %@",
                                             oneRefused: "one", manyRefused: "%lu many") == "2 failed: gone\n\none\n\n/a")
        #expect(ImportShortfall.alertMessage(failedCopies: 0, firstFailure: nil, refusedFiles: ["/a", "/b"], copyFailed: "",
                                             oneRefused: "one", manyRefused: "%lu many") == "2 many\n\n/a\n/b")
        #expect(ImportShortfall.progressDone(index: 4, total: 5) == 5)
        #expect(ImportShortfall.progressDone(index: 3, total: 5) == 3)
    }

    @Test func aFileBelongsToTheStudysPatientIgnoringCaseDiacriticsAndWidth() {
        #expect(ImportMatching.isSamePatient(file: "DOE^JOSE-19700101", study: "doe^josé-19700101"))
        #expect(ImportMatching.isSamePatient(file: "ＤＯＥ", study: "DOE"))
        #expect(!ImportMatching.isSamePatient(file: "DOE", study: "ROE"))
        // As the message to nil answered: a file without a patient UID joins
        // any study, a study without one takes no file that has one.
        #expect(ImportMatching.isSamePatient(file: nil, study: "DOE"))
        #expect(ImportMatching.isSamePatient(file: nil, study: nil))
        #expect(!ImportMatching.isSamePatient(file: "DOE", study: nil))
    }

    @Test func aStudyNamedByTheKeyOfItsFileIsKnownWithoutItsPatient() {
        #expect(ImportMatching.namesStudyByKey("3.nii-00112233aabbccdd") && ImportMatching.namesStudyByKey("-00112233aabbccdd"))
        #expect(ImportMatching.namesStudyByKey("sub-01.nii-00112233aabbccdd"))
        for other in [nil, "", "1.2.840.10008.1.2", "3.nii", "00112233aabbccdd", "3.nii-00112233AABBCCDD", "3.nii-00112233aabbccd", "3.nii-00112233aabbccdde"] {
            #expect(!ImportMatching.namesStudyByKey(other), "\(other ?? "nil")")
        }
    }

    @Test func aFileOfTheAppsOwnSRIsLookedForInEverySeriesOfItsId() {
        final class Series { let id: String?; init(_ id: String?) { self.id = id } }
        let picked = Series("OsiriX Annotations SR"), other = Series("OsiriX Annotations SR")
        let roi = Series("OsiriX ROI SR"), images = Series("1.2.3")
        let study = [roi, other, picked, images]
        let searched = ImportMatching.seriesHoldingRows(of: picked, ownSR: true, studySeries: study, id: { $0.id })
        // The series the lookup picked comes first, then the other one of the same id; no other kind.
        #expect(searched.count == 2)
        #expect(searched.first === picked)
        #expect(searched.last === other)
        // Any other file keeps to the series it was read into, whatever its siblings.
        let twin = Series("1.2.3")
        #expect(ImportMatching.seriesHoldingRows(of: images, ownSR: false, studySeries: study + [twin], id: { $0.id }).count == 1)
        #expect(ImportMatching.seriesHoldingRows(of: Series(nil), ownSR: true, studySeries: [Series(nil)], id: { $0.id }).count == 1)
    }

    @Test func anOlderVersionOfTheAppsOwnSRDoesNotReplaceTheStoredOne() {
        func version(created: String?, content: String? = nil, offset: String? = nil) -> OwnReportVersion {
            func half(_ text: String?, _ index: Int) -> String? { text?.components(separatedBy: " ")[index] }
            return OwnReportVersion(creationDate: half(created, 0), creationTime: half(created, 1), contentDate: half(content, 0),
                                    contentTime: half(content, 1), timezoneOffset: offset, timeZone: TimeZone(secondsFromGMT: 0)!)
        }
        func decide(_ kind: OwnReportKind, _ received: OwnReportVersion?, over stored: OwnReportVersion?, same: Bool = false) -> OwnReportArrival {
            OwnReportArrival.decide(kind, received: received, stored: stored) { same }
        }
        let first = version(created: "20260101 100000.000001"), second = version(created: "20260101 100000.000002")
        for kind in [OwnReportKind.report, .rois, .windowsState] {
            #expect(decide(kind, first, over: second) == .keepsStored)
            #expect(decide(kind, second, over: first) == .replaces)
            #expect(decide(kind, first, over: first, same: true) == .replaces)
            #expect(decide(kind, first, over: nil) == .replaces)
            #expect(decide(kind, nil, over: first) == .replaces)
        }

        // Written again by an earlier app: the creation date is the first writing's.
        let january = version(created: "20250101 090000", content: "20250101 090000")
        let march = version(created: "20250101 090000", content: "20250301 090000")
        #expect(decide(.rois, january, over: march) == .keepsStored)
        #expect(decide(.rois, march, over: january) == .replaces)
        #expect(decide(.rois, version(created: nil, content: "20250101 0900"), over: march) == .keepsStored)
        // Such ROIs, edited after a version of this app, are the newer ones.
        #expect(decide(.rois, version(created: "20250101 090000", content: "20250401 090000"),
                       over: version(created: "20250301 090000", content: "20250301 090000")) == .replaces)
        // Of a report nothing says which came last, unless it is the same document.
        #expect(decide(.report, january, over: march) == .replacesKeepingFile)
        #expect(decide(.report, january, over: march, same: true) == .replaces)
        #expect(decide(.report, version(created: nil), over: march) == .replacesKeepingFile)
        #expect(decide(.report, january, over: version(created: "20260101 090000", content: "20200101 090000")) == .keepsStored)
        // An old document attached later.
        #expect(decide(.report, version(created: "20260102 090000", content: "20100101 090000"),
                       over: version(created: "20260101 090000", content: "20260101 090000")) == .replaces)
        #expect(decide(.rois, version(created: nil), over: version(created: nil)) == .replaces)

        // Two computers in different time zones: 09:00 at -0300 is after 11:30 at +0000.
        #expect(decide(.report, version(created: "20260101 090000", offset: "-0300"), over: version(created: "20260101 113000", offset: "+0000")) == .replaces)
        #expect(decide(.report, version(created: "20260101 090000", offset: "+0100"), over: version(created: "20260101 083000")) == .keepsStored)
        #expect(OwnReportVersion.timezoneOffset(at: Date(), timeZone: TimeZone(secondsFromGMT: -12_600)!) == "-0330")
        #expect(OwnReportVersion.timezoneOffset(at: Date(), timeZone: TimeZone(secondsFromGMT: 20_700)!) == "+0545")

        // The document a study has, edited after the SR that comes or not.
        let ten = version(created: "20260101 100000").created!
        let archived = version(created: "20260101 100000.5", content: "20260101 100000")
        #expect(!archived.isOlder(thanDocumentModifiedAt: ten + 0.4))
        #expect(!archived.isOlder(thanDocumentModifiedAt: ten - 60))
        #expect(archived.isOlder(thanDocumentModifiedAt: ten + 60))
        // Attached there after the edit here, or written again by an earlier app.
        #expect(!version(created: "20260101 110000", content: "20250101 090000").isOlder(thanDocumentModifiedAt: ten))
        #expect(!version(created: "20250101 090000", content: "20260101 110000").isOlder(thanDocumentModifiedAt: ten))
        #expect(!version(created: nil, content: "20260101 100000").isOlder(thanDocumentModifiedAt: ten + 0.4))
        #expect(!version(created: nil).isOlder(thanDocumentModifiedAt: ten))

        // What is not a date and a time says nothing.
        for damaged in ["20260101 ", "2026 100000", "20261301 100000", "20260101 250000", "20260101 1000000", "20260101 100000.", "2026010a 100000"] {
            #expect(version(created: damaged).created == nil, "\(damaged)")
        }
        #expect(version(created: "20260101 10").created == version(created: "20260101 100000 ").created)

        #expect(OwnReportKind(seriesDescription: "OsiriX ROI SR") == .rois)
        #expect(OwnReportKind(seriesDescription: "OsiriX Annotations SR") == nil)
        #expect(OwnReportKind(seriesDescription: nil) == nil)
    }

    @Test func theVersionsOfAReportAreOneReport() {
        // Each names the first version and the one before it.
        let first = OwnReportLineage(instance: "1.1", replaced: []), second = OwnReportLineage(instance: "1.2", replaced: ["1.1"])
        let third = OwnReportLineage(instance: "1.3", replaced: ["1.1", "1.2"]), fourth = OwnReportLineage(instance: "1.4\0", replaced: ["1.1 ", "1.3", ""])
        // The second version edited on another computer, and the ROIs of another image.
        let elsewhere = OwnReportLineage(instance: "1.9", replaced: ["1.1"]), other = OwnReportLineage(instance: "2.1", replaced: [])
        for version in [first, second, third, fourth, elsewhere] {
            #expect(version.isSameReport(as: fourth) && fourth.isSameReport(as: version))
            #expect(!version.isSameReport(as: other) && !other.isSameReport(as: version))
            #expect(version.arrival(over: version) == nil)
        }
        #expect(second.arrival(over: first) == .replaces && fourth.arrival(over: third) == .replaces && fourth.arrival(over: first) == .replaces)
        #expect(first.arrival(over: second) == .keepsStored && first.arrival(over: fourth) == .keepsStored && third.arrival(over: fourth) == .keepsStored)
        // Neither takes the place of the other: the dates say.
        #expect(elsewhere.arrival(over: second) == nil && second.arrival(over: fourth) == nil)

        #expect(OwnReportLineage.replaced(among: [first, third, second]) == [0, 2])
        #expect(OwnReportLineage.replaced(among: [second, elsewhere, nil, other]) == [])
        #expect(OwnReportLineage.replaced(among: [first, nil, elsewhere, first]) == [0, 3])
    }

    @Test func aReportWrittenOverIsAnotherInstanceWhenItsContentIs() {
        #expect(OwnReportKind.report.renewsInstance && OwnReportKind.rois.renewsInstance && !OwnReportKind.windowsState.renewsInstance)
        #expect(OwnReportLineage.isSame(Data([1, 2]), asStored: Data([1, 2])))
        #expect(OwnReportLineage.isSame(Data([1, 2, 3]), asStored: Data([1, 2, 3, 0])))
        #expect(OwnReportLineage.isSame(nil, asStored: Data()) && OwnReportLineage.isSame(Data(), asStored: nil))
        #expect(!OwnReportLineage.isSame(Data([1, 2]), asStored: Data([1, 2, 0])) && !OwnReportLineage.isSame(Data([1]), asStored: Data([2, 0])))
        #expect(!OwnReportLineage.isSame(nil, asStored: Data([1, 2])))
    }

    @Test func anSROfTheAppIsFiledAtTheInstantItsHeaderSays() {
        let utc = ISO8601DateFormatter().date(from: "2026-07-01T17:00:00Z")!
        for (date, time, offset) in [("20260701", "140000.500000", "-0300"), ("20260701", "120000", "-0500"), ("20260702", "024500", "+0945")] {
            for name in ["OsiriX Annotations SR", "OsiriX ROI SR", "OsiriX Report SR", "OsiriX WindowsState SR"] {
                #expect(OwnReportVersion.filedDate(seriesDescription: name, contentDate: date, contentTime: time, timezoneOffset: offset) == utc)
            }
            // Read as local ones: any other object, and an SR of the app that says no time zone.
            #expect(OwnReportVersion.filedDate(seriesDescription: "Chest", contentDate: date, contentTime: time, timezoneOffset: offset) == nil)
            #expect(OwnReportVersion.filedDate(seriesDescription: "OsiriX Annotations SR", contentDate: date, contentTime: time, timezoneOffset: nil) == nil)
        }
    }

    @Test func aVolumeIndexedAsASeriesOfItsOwnStaysInIt() {
        let shared = "00000001 1.2.3-volume-64x64x12-860ed26d0358f692", former = "00000001 1.2.3-    1-1.2.3.1"
        func stays(_ formerKey: String?, in study: [String?]) -> Bool {
            ImportMatching.staysInFormerSeries(formerKey: formerKey) { study.contains($0) }
        }
        // A database indexed before: the file is in the series of its former key.
        #expect(stays(former, in: ["1.2.9", former]))
        // And stays there when files that came later made the shared series.
        #expect(stays(former, in: [shared, former, nil]))
        // A file the database does not have, or has in the shared series.
        #expect(!stays(former, in: []))
        #expect(!stays(former, in: [shared, "00000001 1.2.3-    2-1.2.3.2", nil]))
        // A file without a former key is never asked about.
        var asked = false
        #expect(!ImportMatching.staysInFormerSeries(formerKey: nil) { _ in asked = true; return true })
        #expect(!asked)
    }

    @Test func aStudyWithOnlyTheAlbumMarkerIsNewAgain() {
        #expect(ImportMatching.isAlbumMarkerOnly(seriesCount: 1, onlySeriesName: "OsiriX No Autodeletion", onlySeriesID: 5005))
        #expect(!ImportMatching.isAlbumMarkerOnly(seriesCount: 2, onlySeriesName: "OsiriX No Autodeletion", onlySeriesID: 5005))
        #expect(!ImportMatching.isAlbumMarkerOnly(seriesCount: 1, onlySeriesName: "OsiriX No Autodeletion", onlySeriesID: 1))
        #expect(!ImportMatching.isAlbumMarkerOnly(seriesCount: 1, onlySeriesName: "AXIAL", onlySeriesID: 5005))
        #expect(!ImportMatching.isAlbumMarkerOnly(seriesCount: 0, onlySeriesName: nil, onlySeriesID: 0))
    }

    @Test func aReportOrOtherObjectGivesWayToTheModalityOfTheImages() {
        #expect(ImportMatching.studyTakesFileModality(study: "SR"))
        #expect(ImportMatching.studyTakesFileModality(study: "OT"))
        #expect(!ImportMatching.studyTakesFileModality(study: "CT"))
        #expect(!ImportMatching.studyTakesFileModality(study: nil))
        #expect(ImportMatching.seriesGivesStudyModality(study: "SC", file: "MR"))
        #expect(ImportMatching.seriesGivesStudyModality(study: "OT", file: nil))
        #expect(!ImportMatching.seriesGivesStudyModality(study: "SC", file: "OT"))
        #expect(!ImportMatching.seriesGivesStudyModality(study: "CT", file: "MR"))
    }

    @Test func theEarliestRealDateWins() {
        let undefined = Date(timeIntervalSinceReferenceDate: 0)
        let early = Date(timeIntervalSinceReferenceDate: 1000), late = Date(timeIntervalSinceReferenceDate: 2000)
        #expect(ImportMatching.takesStudyDate(early, over: late, undefined: undefined))
        #expect(ImportMatching.takesStudyDate(early, over: early, undefined: undefined))
        #expect(!ImportMatching.takesStudyDate(late, over: early, undefined: undefined))
        #expect(ImportMatching.takesStudyDate(late, over: nil, undefined: undefined))
        #expect(ImportMatching.takesStudyDate(late, over: undefined, undefined: undefined))
        #expect(!ImportMatching.takesStudyDate(undefined, over: nil, undefined: undefined))
        #expect(!ImportMatching.takesStudyDate(nil, over: nil, undefined: undefined))
    }

    @Test func anEmptyOrUnnamedStudyNameSaysNothing() {
        #expect(ImportMatching.isMissingStudyName(nil))
        #expect(ImportMatching.isMissingStudyName(""))
        #expect(ImportMatching.isMissingStudyName("unnamed"))
        #expect(!ImportMatching.isMissingStudyName("Unnamed"))
        #expect(!ImportMatching.isMissingStudyName("HEAD"))
    }

    @Test func aStudyTakesFromAFileOnlyWhatSaysSomething() {
        for kind in [ImportMatching.StudyText.plain, .description, .studyID] {
            #expect(!ImportMatching.studyTakes(nil, kind))
            #expect(!ImportMatching.studyTakes("", kind))
            #expect(ImportMatching.studyTakes("Dr X", kind))
        }
        // What the reader gives for an attribute the file does not have.
        #expect(!ImportMatching.studyTakes("unnamed", .description))
        #expect(!ImportMatching.studyTakes("0", .studyID))
        #expect(ImportMatching.studyTakes("unnamed") && ImportMatching.studyTakes("0"))
        #expect(ImportMatching.studyTakes("10", .studyID))
    }

    @Test func onlyAFileOfTheDatabaseWrittenAgainEmptiesFields() {
        #expect(ImportMatching.rereadEmpties(hasInstance: true, isImported: false, isReport: false))
        #expect(!ImportMatching.rereadEmpties(hasInstance: false, isImported: false, isReport: false), "a new series of the study")
        #expect(!ImportMatching.rereadEmpties(hasInstance: true, isImported: true, isReport: false), "the same files dropped twice")
        #expect(!ImportMatching.rereadEmpties(hasInstance: true, isImported: false, isReport: true))
    }

    @Test func refusalsAddUpAndTheFullVolumeIsSaidOncePerEpisode() {
        let log = ImportFeedbackLog()
        log.addRefusals("a.dcm")
        log.addRefusals("")
        log.addRefusals(nil)
        log.addRefusals("b.dcm")
        #expect(log.refusalSummary == "a.dcm; b.dcm")
        log.setRefusalSummary(nil)
        #expect(log.refusalSummary == nil)
        #expect(log.recordStorage(unavailable: true))
        #expect(!log.recordStorage(unavailable: true))
        #expect(log.storageWarningShown)
        #expect(log.recordStorage(unavailable: false))
        #expect(!log.storageWarningShown)
    }

    /// The incoming scan refuses a file and indexes the good ones; a long copy
    /// refuses one in its first batch. Neither clears what it said.
    @Test func whatAnImportRefusedStaysUntilAnotherBegins() {
        let log = ImportFeedbackLog(), start = Date(timeIntervalSinceReferenceDate: 0)
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        let scan = UUID(), next = UUID(), copy = UUID()
        log.addRefusals("capture.dcm: cut", at: at(0))
        log.importBegins(scan, at: at(1))
        log.importEnds(scan, at: at(2))
        #expect(log.refusalSummary == "capture.dcm: cut", "the scan that refused it took good files too")
        log.importBegins(next, at: at(50))
        log.importEnds(next, at: at(55))
        #expect(log.refusalSummary == "capture.dcm: cut", "the next scan of the same exam")

        log.importEnds(UUID(), at: at(100))
        log.importBegins(copy, at: at(115))
        #expect(log.refusalSummary == nil, "another import, after a quiet while; the empty scan between them is no activity")
        log.addRefusals("IM1: cut", at: at(120))
        log.importBegins(copy, at: at(900))
        log.addRefusals("IM900: cut", at: at(1000))
        log.importEnds(copy, at: at(1000))
        #expect(log.refusalSummary == "IM1: cut; IM900: cut", "a batch that took long to index is of the same copy")
        log.addRefusals("other.dcm: cut", at: at(1100))
        #expect(log.refusalSummary == "other.dcm: cut")
    }

    @Test func aFileRefusedByEveryScanIsSaidOnceAndKeepsNothingElseShown() {
        let log = ImportFeedbackLog(), start = Date(timeIntervalSinceReferenceDate: 0), pass = UUID()
        log.addRefusals("old.dcm: cut", at: start)
        for scan in 0..<20 { log.addRefusals("stuck.dcm: no permission", at: start.addingTimeInterval(Double(scan) * 10)) }
        #expect(log.refusalSummary == "old.dcm: cut; stuck.dcm: no permission")
        log.importBegins(pass, at: start.addingTimeInterval(200))
        #expect(log.refusalSummary == nil)
    }

    @Test func theViewerOfADiscDoesNotHideItsDamagedImages() {
        let log = ImportFeedbackLog()
        for name in ["AUTORUN.INF", "LEIAME.TXT", "viewer.exe", "a.dll", "b.dll"] { log.addRefusals(name, ofDICOM: false) }
        log.addRefusals("IM7: cut")
        #expect(log.refusalSummary == "IM7: cut; AUTORUN.INF; LEIAME.TXT; viewer.exe; …")
        for index in 0..<5000 { log.addRefusals("IM\(index): cut") }
        #expect(log.refusalSummary?.count == ImportFeedbackLog.longestSummary)
    }

    @Test func whatIsOpenedWhileADiscIsBrowsedGoesToTheActiveLocalDatabase() {
        #expect(ImportDestination(shownIsLocal: true, shownIsReadOnly: true) == .activeLocal, "the index of a disc goes with the disc")
        #expect(ImportDestination(shownIsLocal: true, shownIsReadOnly: false) == .shown)
        // Shared: its server takes the files, an archive included.
        #expect(ImportDestination(shownIsLocal: false, shownIsReadOnly: false) == .shown)
        #expect(ImportDestination(shownIsLocal: false, shownIsReadOnly: true) == .shown)
    }

    @Test func concurrentRefusalsAreAllKept() {
        let log = ImportFeedbackLog()
        DispatchQueue.concurrentPerform(iterations: 200) { log.addRefusals("f\($0)") }
        #expect(log.refusalSummary?.components(separatedBy: "; ").count == 200)
    }
}
