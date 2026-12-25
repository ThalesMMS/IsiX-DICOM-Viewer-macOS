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
import IsiXContracts

/// The ROI archives of a few images, kept in memory the way the port files
/// them: by SOP Instance UID and frame, the report's archive or a file of the
/// former ROIs folder, which goes when the image is written again.
@MainActor private final class StandInStore: ROIStoring {
    var reports: [ROIImageReference: Data] = [:]
    var formerFiles: [ROIImageReference: Data] = [:]
    var written: [String: Data] = [:]
    var indexed: [String] = []
    var refusal: ROIArchiveFailure?
    private var made = 0

    func storedArchive(of image: ROIImageReference) -> StoredROIArchive? {
        if let report = reports[image] { return StoredROIArchive(archive: report, isReport: true) }
        return formerFiles[image].map { StoredROIArchive(archive: $0, isReport: false) }
    }

    func destination(of image: ROIImageReference) -> ROIArchiveDestination? {
        if reports[image] != nil {
            return ROIArchiveDestination(path: image.reportComment, exists: true, replacesFormerFile: false)
        }
        made += 1
        return ROIArchiveDestination(path: "new-\(made)", exists: false, replacesFormerFile: formerFiles[image] != nil)
    }

    func write(_ archive: Data, to destination: ROIArchiveDestination, of image: ROIImageReference) throws(ROIArchiveFailure) -> String {
        if let refusal { throw refusal }
        written[destination.path] = archive
        reports[image] = archive
        formerFiles[image] = nil
        return destination.path
    }

    func index(_ paths: [String]) {
        indexed += paths
    }
}

/// What the viewer does with the port: save an image's ROIs when they changed,
/// read them back, and add the files written to the database.
@MainActor private func save(_ archive: Data, roiCount: Int, unchanged: Bool, of image: ROIImageReference,
                             in store: some ROIStoring) -> ROIArchiveOutcome {
    guard let destination = store.destination(of: image) else { return .failed(.notWritten) }
    guard destination.needsWriting(roiCount: roiCount, unchanged: { unchanged }) else { return .unchanged }
    do {
        try store.write(archive, to: destination, of: image)
        return .written(path: destination.path, archive: archive)
    } catch {
        return .failed(error)
    }
}

@MainActor struct ROIStoringTests {
    private let image = ROIImageReference(sopInstanceUID: "1.2.3.4", frame: 2)

    @Test func aReportIsFiledUnderTheUIDAndTheFrame() {
        #expect(image.reportComment == "1.2.3.4-2")
        #expect(ROIImageReference(sopInstanceUID: "", frame: 0).reportComment == "-0")
        #expect(image != ROIImageReference(sopInstanceUID: "1.2.3.4", frame: 3))
    }

    @Test func nothingIsWrittenWithoutROIsOrAFileToEmpty() {
        var asked = false
        let fresh = ROIArchiveDestination(path: "a", exists: false, replacesFormerFile: false)
        #expect(!fresh.needsWriting(roiCount: 0) { asked = true; return false })
        #expect(!asked, "nothing to compare without ROIs or a file")
        // ROIs that were all deleted empty the file there.
        let existing = ROIArchiveDestination(path: "a", exists: true, replacesFormerFile: false)
        #expect(existing.needsWriting(roiCount: 0) { false })
    }

    @Test func unchangedROIsAreNotWrittenAgainUnlessTheyLeaveTheFormerFolder() {
        let existing = ROIArchiveDestination(path: "a", exists: true, replacesFormerFile: false)
        #expect(!existing.needsWriting(roiCount: 2) { true })
        #expect(existing.needsWriting(roiCount: 2) { false })
        let moved = ROIArchiveDestination(path: "b", exists: false, replacesFormerFile: true)
        #expect(moved.needsWriting(roiCount: 2) { true })
        #expect(moved.needsWriting(roiCount: 0) { false }, "ROIs that were all deleted leave the former folder too")
    }

    @Test func aSavedArchiveIsReadBackAsTheImagesReport() {
        let store = StandInStore()
        let archive = Data("rois".utf8)
        #expect(save(archive, roiCount: 1, unchanged: false, of: image, in: store) == .written(path: "new-1", archive: archive))
        #expect(store.storedArchive(of: image) == StoredROIArchive(archive: archive, isReport: true))
        // Saved again unchanged: the report stays as it is.
        #expect(save(archive, roiCount: 1, unchanged: true, of: image, in: store) == .unchanged)
        store.index(["new-1"])
        #expect(store.indexed == ["new-1"])
        #expect(store.storedArchive(of: ROIImageReference(sopInstanceUID: "1.2.3.4", frame: 0)) == nil, "another frame has none")
    }

    @Test func aFormerFileIsReadThenReplacedByAReport() {
        let store = StandInStore()
        store.formerFiles[image] = Data("old".utf8)
        let stored = store.storedArchive(of: image)
        #expect(stored?.isReport == false)
        #expect(save(Data("old".utf8), roiCount: 1, unchanged: true, of: image, in: store) == .written(path: "new-1", archive: Data("old".utf8)),
                "unchanged ROIs of the former folder are written to their report")
        #expect(store.formerFiles.isEmpty)
        #expect(store.storedArchive(of: image)?.isReport == true)
    }

    @Test func aRefusedWriteIsToldFromNoChangeAndKeepsWhatWasStored() {
        let store = StandInStore()
        store.formerFiles[image] = Data("old".utf8)
        store.refusal = .volumeFull("/Volumes/Data")
        #expect(save(Data("new".utf8), roiCount: 1, unchanged: false, of: image, in: store) == .failed(.volumeFull("/Volumes/Data")))
        #expect(store.storedArchive(of: image)?.archive == Data("old".utf8), "the former file goes only once its ROIs are in a report")
        store.refusal = nil
        #expect(save(Data("new".utf8), roiCount: 1, unchanged: false, of: image, in: store) == .written(path: "new-2", archive: Data("new".utf8)))
        #expect(store.storedArchive(of: image) == StoredROIArchive(archive: Data("new".utf8), isReport: true))
    }
}
