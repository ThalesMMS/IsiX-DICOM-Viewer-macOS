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

import CoreData
import Foundation
import IsiXDatabase

extension DicomStudy {
    /// What the reports of `image` are filed under, in their comment: its SOP
    /// Instance UID and its frame; nil for an image without a UID.
    @nonobjc static func roiReportName(of image: DicomImage?) -> String? {
        image?.sopInstanceUID().map { "\($0)-\(image?.frameID?.int32Value ?? 0)" }
    }

    /// The report with the ROIs of `image`, among `reports` or, without them,
    /// those of the study: the latest, into which those of the others go. In a
    /// shared database the files here are first the ones the server has now, unless
    /// what is here is not on the server yet. Without `readsFile`, to know whether
    /// the image has ROIs, the server is not asked, and the index says it.
    @nonobjc func roiReport(of image: DicomImage?, among reports: [Any]?, readsFile: Bool = true) -> DicomImage? {
        let name = Self.roiReportName(of: image)
        let shared = DicomDatabase(for: managedObjectContext) as? RemoteDicomDatabase
        let all: [DicomImage] = reports?.compactMap { $0 as? DicomImage } ?? roiSRSeries()?.images?.compactMap { $0 as? DicomImage } ?? []
        var found = all.filter { $0.comment == name }

        if !readsFile && shared != nil { return found.first { $0.scale.map { $0.intValue > 0 } ?? true } ?? found.first }

        for report in found { shared?.bringCurrentFile(of: report) }
        if found.count > 1 { found = withoutReplacedReports(found).compactMap { $0 as? DicomImage } }
        var report = found.last
        if found.count > 1 {
            found.sort { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
            NSLog("--- multiple rois array for same sopInstanceUID (roiForImage) : %d", Int32(truncatingIfNeeded: found.count))
            report = found.last
            HorosObjCException.logged("-[DicomStudy roiForImage:inArray:]", stack: true) { report = self.merge(found, of: image, in: shared) }
        }
        return report
    }

    /// Puts the ROIs of `reports` in the last of them that has any, empties the
    /// others once it has them, and answers it. The server of a shared database is
    /// sent them all, or it would go on having the ROIs of the others apart, and
    /// bring back beside the merged ones those changed or deleted since.
    ///
    /// One emptied so is written after the merged one, and can be the last once
    /// both are indexed again: with ROIs in one report alone nothing is written, or
    /// each reading would move them from one to the other.
    private func merge(_ reports: [DicomImage], of image: DicomImage?, in shared: RemoteDicomDatabase?) -> DicomImage? {
        func rois(_ report: DicomImage) -> [Any] {
            RestrictedUnarchiver.unarchiveROIs(with: SRAnnotation.roi(fromDICOM: report.completePathResolved())) as? [Any] ?? []
        }
        let full = reports.map { ($0, rois($0)) }.filter { !$0.1.isEmpty }, others = full.dropLast()
        guard let latest = full.last?.0 else { return reports.last }
        guard !others.isEmpty else { return latest }
        // Before any is written: one emptied with another left as it was would lose its ROIs, or have them twice.
        do {
            try takeLinkedFiles(of: full.map(\.0))
        } catch {
            NSLog("--- the linked ROI reports of an image could not be copied to be merged: each keeps its own: %@", error.localizedDescription as NSString)
            return latest
        }
        let merged = full.flatMap(\.1)
        write(merged, in: latest, of: image, shared: shared)
        guard rois(latest).count == merged.count else {
            NSLog("--- the ROIs of several reports of an image could not be written in one: each keeps its own")
            return latest
        }
        for (report, _) in others { write([], in: report, of: image, shared: shared) }
        shared?.sendAgain([latest] + others.map(\.0))
        return latest
    }

    /// The file the ROIs of an image are written in, `path` being the one they were
    /// read from: that one, or, for a report that is only linked where it was, a copy
    /// of it in the data folder, which the report has from then on. A linked file
    /// belongs to the folder or the application it is in, and stays as it is. A new
    /// file when it is on a volume that is out.
    @nonobjc func roiFile(toWriteOver path: String) throws -> String {
        guard let database = DicomDatabase(for: managedObjectContext), database.isLocal(),
              let reports = roiSRSeries()?.images?.lazy.compactMap({ $0 as? DicomImage }),
              let report = reports.first(where: { $0.inDatabaseFolder()?.boolValue == false && $0.completePath() == path }) else { return path }
        guard FileManager.default.fileExists(atPath: path) else {
            guard let new: String = database.uniquePathForNewDataFile(withExtension: "dcm") else { throw CocoaError(.fileWriteUnknown) }
            return new
        }
        try takeLinkedFiles(of: [report])
        return report.completePath()
    }

    /// Has those of `reports` that are only linked where they were be, from now
    /// on, copies of them in the data folder. Those of a shared database are files
    /// of its server, and are written in the copies here.
    private func takeLinkedFiles(of reports: [DicomImage]) throws {
        guard let database = DicomDatabase(for: managedObjectContext), database.isLocal() else { return }
        let linked = reports.filter { $0.inDatabaseFolder()?.boolValue == false }
        guard !linked.isEmpty else { return }
        for report in linked {
            guard let file: String = report.completePath(), let copy: String = database.uniquePathForNewDataFile(withExtension: "dcm") else { throw CocoaError(.fileWriteUnknown) }
            // The contents alone: the file of a disc is read only, and its copy is written.
            try Data(contentsOf: URL(fileURLWithPath: file)).write(to: URL(fileURLWithPath: copy), options: .atomic)
            report.takeDatabaseFile(named: (copy as NSString).lastPathComponent, in: report.series)
        }
        // Saved now: what is written in them is indexed through another context.
        try managedObjectContext?.save()
    }

    private func write(_ rois: [Any], in report: DicomImage, of image: DicomImage?, shared: RemoteDicomDatabase?) {
        guard let path = report.completePathResolved() else { return }
        _ = SRAnnotation.archiveROIs(asDICOM: rois, toPath: path, forImage: image)
        takeInstance(ofReport: report)
        // A shared database names the file here by the instance, which is another now. The former one can be on its way to the server.
        guard let copy = shared?.localPath(for: report), copy != path else { return }
        try? FileManager.default.removeItem(atPath: copy)
        try? FileManager.default.copyItem(atPath: path, toPath: copy)
    }
}

/// The ROI reports of the studies of some images, by the image each is of. The
/// reports of a study are listed and read once, the first time one of its images
/// is asked for: looking through all of them for every image took seconds in a
/// study with ROIs on hundreds of slices.
struct StudyROIReports {
    private var indexes: [DicomStudy: ROIReportIndex<DicomImage>] = [:]

    /// The reports of `image`, among which DicomStudy.roiReport(of:among:readsFile:)
    /// finds what it does among all those of its study; nil without a study.
    mutating func reports(of image: DicomImage) -> [DicomImage]? {
        guard let study = image.series?.study else { return nil }
        let index = indexes[study] ?? ROIReportIndex((study.roiSRSeries()?.images as NSSet?)?.allObjects.compactMap { $0 as? DicomImage } ?? []) { $0.comment }
        indexes[study] = index
        return index.reports(filedUnder: DicomStudy.roiReportName(of: image))
    }
}

extension RemoteDicomDatabase {
    /// Has the copy here of the file of `image` be the one the server has now,
    /// which the server or another client may have written again. The copy stays
    /// when the server does not give its own, and while it was written here and
    /// is not known to be there: it is the only one with what it holds.
    func bringCurrentFile(of image: DicomImage) {
        guard image.inDatabaseFolder()?.boolValue == true, let copy = localPath(for: image), !server.waitingUploads.isPending(fileAt: copy) else { return }
        // The download replaces the copy once it is whole, and raises when the server is away.
        if let raised = HorosObjCException.caught({ _ = self.refreshCacheData(for: image) }) {
            NSLog("---- shared database: the current file of a report was not brought: %@", raised.reason ?? raised.name.rawValue)
        }
    }

    /// Sends the server the files of `reports`, rows it has, written again here.
    func sendAgain(_ reports: [DicomImage]) {
        let files = reports.compactMap { report in report.completePathResolved().map { (report.objectID, SharedUpload(path: $0, generatedByViewer: true, isTemporary: true)) } }
        send(files.map(\.1), images: files.map { [$0.0] })
    }
}
