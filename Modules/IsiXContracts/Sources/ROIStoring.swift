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

/// The image a ROI archive belongs to: its SOP Instance UID and the frame of
/// it. The ROIs of an image are stored once per frame, so both name them.
public struct ROIImageReference: Hashable, Sendable {
    /// The SOP Instance UID of the image; empty for an image that has none. For
    /// one that is not DICOM, what tells it from the others of its database.
    public let sopInstanceUID: String
    /// The frame of the image the ROIs were drawn on.
    public let frame: Int

    public init(sopInstanceUID: String, frame: Int) {
        self.sopInstanceUID = sopInstanceUID
        self.frame = frame
    }

    /// What the report of the image's ROIs is filed under in the database:
    /// "<SOP Instance UID>-<frame>".
    public var reportComment: String {
        "\(sopInstanceUID)-\(frame)"
    }
}

/// The ROIs stored for an image: the typedstream archive of their array.
public struct StoredROIArchive: Equatable, Sendable {
    /// The archive of the array of ROIs.
    public let archive: Data
    /// It is the content of the image's ROI report. False for a file of the
    /// former ROIs folder, or a report whose content could not be read: the
    /// file itself is the archive then.
    public let isReport: Bool

    public init(archive: Data, isReport: Bool) {
        self.archive = archive
        self.isReport = isReport
    }
}

/// Where the ROIs of an image are written.
public struct ROIArchiveDestination: Equatable, Sendable {
    /// The file.
    public let path: String
    /// A file is there already: its report is written over, as its next version.
    public let exists: Bool
    /// The image's ROIs are in a file of the former ROIs folder: they are
    /// written to the new file even when they did not change, and the former
    /// one goes once they are.
    public let replacesFormerFile: Bool
    /// The file is a report, which the database indexes. False for the file with
    /// the ROIs of an image that is not DICOM.
    public let isIndexed: Bool

    public init(path: String, exists: Bool, replacesFormerFile: Bool, isIndexed: Bool = true) {
        self.path = path
        self.exists = exists
        self.replacesFormerFile = replacesFormerFile
        self.isIndexed = isIndexed
    }

    /// Whether `roiCount` ROIs are written here: when the former file is
    /// replaced, or when there is something to write or a file to empty and
    /// the ROIs differ from the saved ones (`unchanged` is asked only then).
    public func needsWriting(roiCount: Int, unchanged: () -> Bool) -> Bool {
        if replacesFormerFile { return true }
        guard roiCount != 0 || exists else { return false }
        return !unchanged()
    }
}

/// Why the ROIs of an image could not be saved.
public enum ROIArchiveFailure: Error, Hashable, Sendable {
    /// The study of the image has no Study Instance UID to file a report under.
    case studyWithoutUID
    /// What is stored for the image cannot be read, and is never written over.
    case unreadableArchive
    /// The folder of the file is missing or takes no file.
    case folderNotWritable(String)
    /// The volume of the folder is full.
    case volumeFull(String)
    /// The file could not be written, and nothing says why.
    case notWritten
}

/// What saving the ROIs of an image did.
public enum ROIArchiveOutcome: Equatable, Sendable {
    /// The ROIs are as they were read or last saved: nothing was written.
    case unchanged
    /// They are in the store: in the file written at `path`, to be indexed, or,
    /// without one, in what was stored already or in a file that is not indexed. `archive` holds them as the viewer has
    /// them, which is what its next save compares them with; the file may
    /// also hold ROIs that others saved.
    case written(path: String?, archive: Data)
    /// They are not in the store: the viewer has the only copy.
    case failed(ROIArchiveFailure)
}

/// The ROI archives of images, read and written by SOP Instance UID and frame.
///
/// A port over the database's ROI reports and the ROIs folder, that of the
/// images that are not DICOM and of former versions: the app
/// implements it over the images of a series, on the main thread, where their
/// database objects are read. The ROIs themselves stay the caller's: what goes
/// through the port is the archive of their array, in the typedstream form the
/// reports have always carried.
@MainActor
public protocol ROIStoring: AnyObject {
    /// The archive stored for `image`; nil when it has none, or when the
    /// store does not hold the image.
    func storedArchive(of image: ROIImageReference) -> StoredROIArchive?

    /// Where the ROIs of `image` are written: its report, a new file, or a
    /// new file in place of the former ROIs folder's. Nil when the store does
    /// not hold the image or has no file to give.
    func destination(of image: ROIImageReference) -> ROIArchiveDestination?

    /// Writes `archive` as the ROIs of `image` at `destination`, then
    /// removes the file of the former ROIs folder it replaces, if any; throws
    /// why the report could not be written. Answers the file written, the one
    /// to index: that of `destination`, or a new one when the store must leave
    /// that file as it is, being only linked in the database.
    @discardableResult
    func write(_ archive: Data, to destination: ROIArchiveDestination, of image: ROIImageReference) throws(ROIArchiveFailure) -> String

    /// Adds the files written to the database, which refreshes its window.
    func index(_ paths: [String])
}
