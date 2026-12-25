/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation
import IsiXContracts

/// The ROI archives of the images of a series, the app's `ROIStoring`: the
/// ROI reports of their study (the "OsiriX ROI SR" series, one report per
/// image and frame) and the ROIs folder of their database, which has those of
/// the images that are not DICOM (DicomImage+ROIFile.swift) and of former versions.
///
/// The process graph makes one over the images a viewer loads or saves, on
/// the main thread, where their database objects are read. It keeps the
/// images and their database, never the viewer. The reports of a study are
/// listed once, the first time one of its images is asked for.
@MainActor final class ViewerROIArchiveStore: ROIStoring {
    /// The database of the images, where new reports are made and indexed.
    let database: DicomDatabase
    private let ingest: DatabaseIngest
    private var images: [ROIImageReference: DicomImage] = [:]
    /// The reports of each study, as the study's ROI series held them when first asked.
    private var reports = StudyROIReports()

    init(images: [DicomImage], database: DicomDatabase, ingest: DatabaseIngest) {
        self.database = database
        self.ingest = ingest
        for image in images {
            let reference = Self.reference(of: image)
            if self.images[reference] == nil { self.images[reference] = image }
        }
    }

    /// The SOP Instance UID and the frame of `image`, as its report is filed.
    static func reference(of image: DicomImage) -> ROIImageReference {
        ROIImageReference(sopInstanceUID: image.roiFileName ?? image.sopInstanceUID() ?? "", frame: image.frameID?.intValue ?? 0)
    }

    /// The image of `reference`, when the store holds it.
    func image(of reference: ROIImageReference) -> DicomImage? {
        images[reference]
    }

    /// A filter or a reslice can reopen only a subset, including an anchor.
    func overlaps(_ other: ViewerROIArchiveStore) -> Bool {
        guard database === other.database else { return false }
        return images.keys.contains { other.images[$0] != nil }
    }

    /// Lists the reports again when next asked: a store kept for a later
    /// attempt does not know those indexed meanwhile.
    func forgetReports() {
        reports = StudyROIReports()
    }

    // MARK: - ROIStoring

    func storedArchive(of reference: ROIImageReference) -> StoredROIArchive? {
        guard let image = images[reference], let path = path(of: image) else { return nil }
        if image.roiFileName == nil, let report = SRAnnotation.roi(fromDICOM: path) {
            return StoredROIArchive(archive: report, isReport: true)
        }
        // A file of the ROIs folder is the archive itself.
        return FileManager.default.contents(atPath: path).map { StoredROIArchive(archive: $0, isReport: false) }
    }

    func destination(of reference: ROIImageReference) -> ROIArchiveDestination? {
        guard let image = images[reference] else { return nil }
        guard image.roiFileName == nil else {
            // A file of a former version, under the name of a report, is read until this one is there, and stays:
            // other images whose names the database packs alike have it too.
            return image.roiFilePath.map { ROIArchiveDestination(path: $0, exists: path(of: image) != nil, replacesFormerFile: false, isIndexed: false) }
        }
        if let path = path(of: image) {
            let exists = FileManager.default.fileExists(atPath: path)
            // The former ROIs folder: its ROIs go to a new report, and then the file goes.
            guard exists, path == image.srPath() else {
                return ROIArchiveDestination(path: path, exists: exists, replacesFormerFile: false)
            }
            return newDestination(replacesFormerFile: true)
        }
        return newDestination(replacesFormerFile: false)
    }

    func write(_ archive: Data, to destination: ROIArchiveDestination, of reference: ROIImageReference) throws(ROIArchiveFailure) -> String {
        guard let image = images[reference] else { throw .notWritten }
        guard destination.isIndexed else {
            try writeFile(archive, at: destination.path, of: image)
            return destination.path
        }
        let path: String
        do {
            path = try image.series?.study?.roiFile(toWriteOver: destination.path) ?? destination.path
        } catch {
            NSLog("saveROI: the linked ROI report could not be copied: %@", error.localizedDescription as NSString)
            throw Self.failure(of: image, at: nil)
        }
        // A report that a merge of the database alone brought still says it is of the study that is gone, which
        // indexing it would bring back. Without the change no other file is made: the ROIs would be in both.
        guard !destination.exists || StudyMergeContents.archiveFile(path, ofStudyWithUID: image.series?.study?.studyInstanceUID) != nil else {
            throw Self.failure(of: image, at: path)
        }
        guard let report = SRAnnotation(rois: [], path: path, forImage: image) else { throw .notWritten }
        if let seriesInstanceUID = image.series?.study?.roiSRSeries()?.seriesDICOMUID {
            report.setSeriesInstanceUID(seriesInstanceUID)
        }
        report.horos_dataEncapsulated = archive as NSData
        guard report.writeToFile(atPath: path) else { throw Self.failure(of: image, at: path) }
        if destination.replacesFormerFile, let former = image.srPath() {
            try? FileManager.default.removeItem(atPath: former)
        }
        return path
    }

    /// Writes the ROIs of an image that is not DICOM. Without any left the file
    /// goes; it says that there are none where one of a former version has some.
    private func writeFile(_ archive: Data, at path: String, of image: DicomImage) throws(ROIArchiveFailure) {
        let files = FileManager.default
        do {
            if RestrictedUnarchiver.unarchiveROIs(with: archive)?.count == 0 {
                if files.fileExists(atPath: path) { try files.removeItem(atPath: path) }
                if self.path(of: image) == nil { return }
            }
            try files.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try archive.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw Self.failure(of: image, at: path)
        }
    }

    /// Why the report of `image` was not written at `path`, or, without one,
    /// got no file in the data folder, from what can be seen now: the writer
    /// only answers that it was not.
    static func failure(of image: DicomImage, at path: String?) -> ROIArchiveFailure {
        guard image.roiFileName != nil || image.series?.study?.studyInstanceUID?.isEmpty == false else { return .studyWithoutUID }
        guard let folder = path.map({ ($0 as NSString).deletingLastPathComponent }) ?? DicomDatabase(for: image.managedObjectContext)?.dataDirPath() else { return .notWritten }
        guard FileManager.default.isWritableFile(atPath: folder) else { return .folderNotWritable(folder) }
        let free = try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if let free, free < fullVolumeCapacity { return .volumeFull(folder) }
        return .notWritten
    }

    /// Less than this left on its volume, in bytes, explains a report that was not written.
    private static let fullVolumeCapacity = 16 << 20

    func index(_ paths: [String]) {
        index(paths, quietly: false)
    }

    /// `quietly`: without the notification, which can load again the series of
    /// a viewer that is showing it.
    func index(_ paths: [String], quietly: Bool) {
        guard !paths.isEmpty else { return }
        ingest.index(paths, preset: quietly ? .generatedQuiet : .generated, in: database)
    }

    // MARK: - Files

    /// The file of the ROIs of `image`: its report, or a file of the ROIs
    /// folder; nil when it has neither.
    private func path(of image: DicomImage) -> String? {
        if image.roiFileName != nil { return image.srPath() }
        guard let study = image.series?.study else { return nil }
        return study.roiPath(forImage: image, inArray: reports.reports(of: image) as NSArray?)
    }

    private func newDestination(replacesFormerFile: Bool) -> ROIArchiveDestination? {
        guard let path = database.uniquePathForNewDataFile(withExtension: "dcm") else { return nil }
        return ROIArchiveDestination(path: path, exists: FileManager.default.fileExists(atPath: path), replacesFormerFile: replacesFormerFile)
    }
}
