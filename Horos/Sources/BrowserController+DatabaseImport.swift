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

import AppKit
import IsiXDatabase

// Adding files to the browser's database. What is dropped or chosen, the
// URLs and the WADO downloads are DroppedFilesImport (DroppedFilesImport.swift),
// the archives ArchiveImport (ArchiveImport.swift); the selectors the nib, the
// Objective-C, AppleScript and plugins send stay here as forwarding methods.
// Copying the linked files of the selection into the database folder is here.

extension BrowserController {

    // MARK: WADO, archives, files and folders (DroppedFilesImport, ArchiveImport)

    @objc(asyncWADOXMLDownloadURL:) @discardableResult
    nonisolated class func asyncWADOXMLDownloadURL(_ url: URL!) -> Bool {
        DroppedFilesImport.downloadWADOManifest(url)
    }

    @objc(expandArchiveIntoIncomingFolder:)
    func expandArchiveIntoIncomingFolder(_ archive: String!) {
        if let archive { archiveImport.expandIntoIncomingFolder(archive) }
    }

    @objc(addFilesAndFolderToDatabase:)
    func addFilesAndFolder(toDatabase filenames: [Any]!) {
        droppedFiles.add((filenames ?? []).compactMap { $0 as? String })
    }

    /// Adds the files a DICOMDIR lists to `files`.
    @objc(addDICOMDIR::)
    func addDICOMDIR(_ dicomdir: String!, _ files: NSMutableArray!) {
        DicomDirParser(dicomdir).parseArray(files)
    }

    /// The sheet's "Add" and "Cancel" (tag 1 and 0), or files chosen in
    /// Finder; the plugin bundles among them are installed.
    @objc(subSelectFilesAndFoldersToAdd:)
    func subSelectFilesAndFolders(toAdd filenames: [Any]!) {
        addChosenFiles((filenames ?? []).compactMap { $0 as? String }, inBackground: false)
    }

    /// The same, for what the user chose or opened: `inBackground` reads it on
    /// a thread of the Activity list.
    func addChosenFiles(_ paths: [String], inBackground: Bool) {
        let plugins = droppedFiles.addOrOpen(paths, inBackground: inBackground)
        if !plugins.isEmpty { AppController.shared()?.installPlugins(plugins) }
    }

    @objc(selectFilesAndFoldersToAdd:)
    func selectFilesAndFoldersToAdd(_ sender: Any!) {
        droppedFiles.chooseFilesAndFolders(sender)
    }

    // MARK: URLs (DroppedFilesImport)

    @discardableResult
    @objc(addURLToDatabaseFiles:)
    nonisolated func addURLToDatabaseFiles(_ URLs: [Any]!) -> [Any]! {
        return addURLToDatabaseFiles(URLs, report: nil)
    }

    /// A URL import, waited for on the calling thread, which must not be the
    /// main thread; the UI and AppleScript use -importURLs:completion:.
    @discardableResult
    @objc(addURLToDatabaseFiles:report:)
    nonisolated func addURLToDatabaseFiles(_ URLs: [Any]!, report: AutoreleasingUnsafeMutablePointer<NSString?>?) -> [Any]! {
        let result = DroppedFilesImport.importURLsWaiting((URLs ?? []).compactMap { $0 as? URL }, shownBy: self)
        report?.pointee = result.report as NSString?
        return result.files
    }

    @discardableResult
    @objc(importURLs:completion:)
    func importURLs(_ URLs: [Any]!, completion: (([Any]?, String?, Bool) -> Void)!) -> Thread! {
        return droppedFiles.importURLs((URLs ?? []).compactMap { $0 as? URL }, completion: completion ?? { _, _, _ in })
    }

    @objc(addURLToDatabaseEnd:)
    func addURLToDatabaseEnd(_ sender: Any!) {
        droppedFiles.endURLSheet(sender)
    }

    @objc(addURLToDatabase:)
    func addURLToDatabase(_ sender: Any!) {
        droppedFiles.showURLSheet()
    }

    // MARK: Copying into the database

    @objc(copyFilesThread:)
    nonisolated func copyFilesThread(_ dict: NSDictionary!) {
        self.database?.copyFilesThread(dict as? [AnyHashable: Any])
    }

    /// Copies the linked files of the selection into the database folder.
    @objc(copyToDBFolder:)
    func copyToDBFolder(_ sender: Any!) {
        guard let database = self.database, database.isLocal() else { return }

        var fromThumbnails = false
        if isThumbnailMenuItem(sender) || self.window?.firstResponder === horos_oMatrix {
            fromThumbnails = true
            NSLog("copyToDBFolder from matrix")
        }
        let objects = NSMutableArray()
        let files = (fromThumbnails ? files(forDatabaseMatrixSelection: objects, onlyImages: false)
                                    : files(forDatabaseOutlineSelection: objects, onlyImages: false)) ?? NSMutableArray()

        let splash = Wait(string: NSLocalizedString("Copying linked files into Database...", comment: ""), true)
        splash?.showWindow(self)
        splash?.progress()?.maxValue = Double(objects.count)
        splash?.setCancel(true)

        files.removeDuplicatedStrings(inSyncWithThisArray: objects)

        let copy = LinkedFilesCopy(into: LinkedFilesFolder(database: database))
        for case let image as DicomImage in objects {
            if let exception = HorosObjCException.caught({
                if image.inDatabaseFolder()?.boolValue != true { copy.copy(image) }
            }) {
                copy.countFailure()
                BrowserObjC.log(exception, stack: true, "-[BrowserController copyToDBFolder:]")
            }
            splash?.increment(by: 1)
            if splash?.aborted() == true { break }
        }
        copy.finish()
        splash?.close()
        ImportFeedback.process.alertFilesNotCopied(copy.failures)
    }

    /// Imports files into the local database, copied or linked
    /// (DroppedFilesImport); cancelling empties `filesInput`.
    @objc(copyFilesIntoDatabaseIfNeeded:options:)
    func copyFilesIntoDatabaseIfNeeded(_ filesInput: NSMutableArray!, options: [AnyHashable: Any]!) {
        if !droppedFiles.importFiles((filesInput ?? []).compactMap { $0 as? String }, options: options ?? [:]) {
            filesInput?.removeAllObjects()
        }
    }
}

/// The local database whose linked files the command copies into its data
/// folder. A save that fails is told by the database itself.
private struct LinkedFilesFolder: LinkedFilesDatabase {
    let database: DicomDatabase

    func series(of image: DicomImage) -> DicomSeries? { image.series }

    func images(of series: DicomSeries) -> [DicomImage] {
        ((series.images as NSSet?)?.allObjects ?? []).compactMap { $0 as? DicomImage }
    }

    func file(of image: DicomImage) -> String? { image.completePath() }

    func copy(_ file: String, of image: DicomImage) throws -> String {
        let fileType: String? = image.fileType()
        let isDICOM = fileType?.hasPrefix("DICOM") ?? false
        let isHeader = HeaderImagePair.isHeader(file, fileType: fileType)
        let pathExtension = isHeader ? "hdr" : DataFileExtension.forLinkedFile(pathExtension: (file as NSString).pathExtension, isDICOM: isDICOM)
        guard let destination = database.uniquePathForNewDataFile(withExtension: pathExtension) else { throw CocoaError(.fileWriteUnknown) }
        if isHeader {
            // The voxels of an Analyze or NIfTI header go with it, under its new name.
            try DatabaseFileCopy.copyPair(header: file, image: HeaderImagePair.imagePath(forHeader: file), to: destination,
                                          beside: HeaderImagePair.imagePath(besideStoredHeader: destination), readOnly: false)
        } else {
            try DatabaseFileCopy.copy(file, to: destination, readOnly: false)
        }
        // Its name, which a rebuild of the index identifies it by, as it did where it was.
        if !isDICOM { ImportedFileOrigin(inPlace: file).write(at: destination) }
        return (destination as NSString).lastPathComponent
    }

    func open(_ name: String, for frame: DicomImage) {
        frame.keepROIFile { frame.takeDatabaseFile(named: name, in: frame.series) }
    }

    func save() -> Bool { database.save() }
}
