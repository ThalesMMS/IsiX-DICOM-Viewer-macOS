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
import IsiXDatabase

/// What becomes of the files an import does not index: a file inside the
/// database folder that cannot be indexed leaves it, for the NOT READABLE
/// folder or, with DELETEFILELISTENER, for good; and what a scan moved out of
/// the incoming folder and did not index goes back there. The indexer and the
/// scan of the incoming folder use it; the database gives the folders.
struct ImportDisposal {
    let database: DicomDatabase

    /// A name of its own in `directory`: two archives can each hold a
    /// readme.txt, and two senders can each send a file called IM1. Moving the
    /// second one onto the first fails, and the fallback then deleted it - the
    /// opposite of what the preference that keeps unreadable files asks for.
    func availablePath(inDirectory directory: String?, name: String) -> String? {
        guard let directory else { return nil }
        return AvailablePath.inDirectory(directory, name: name)
    }

    /// Verify rejected input before treating it as unknown content. A failed
    /// read anywhere in the file can otherwise be mistaken for a bad header.
    static func readFailure(_ path: String) -> String? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                return CocoaError(.fileReadUnsupportedScheme).localizedDescription
            }
            guard FileManager.default.isReadableFile(atPath: path) else {
                return CocoaError(.fileReadNoPermission).localizedDescription
            }
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            while let bytes = try handle.read(upToCount: 256 * 1024), !bytes.isEmpty {}
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// A file of the incoming folder that cannot be read stays there, for the
    /// scan after its cause is gone, and the person is told once, not at every
    /// scan. `reason` is why, or is looked for; one that can be read by now is
    /// not told of.
    func reportUnread(_ path: String, reason: String? = nil) {
        IncomingArrivals.shared.tellOnce(of: path) {
            guard let reason = reason ?? Self.readFailure(path) else { return false }
            let name = (path as NSString).lastPathComponent
            database.addImportRefusalSummary("\(name): \(reason)")
            NSLog("---- import: %@ cannot be read (%@); it stays in the incoming folder and is tried again on each scan", name, reason)
            return true
        }
    }

    /// A file inside the database folder that cannot be indexed has to leave it,
    /// or it sits there for ever with no row pointing at it. This used to be
    /// done only for a file that opened and produced no dictionary; a file that
    /// -[DicomFile init:] could not construct at all fell outside the enclosing
    /// if( curFile) and was left where it was. Measured on an import of 1204
    /// files, one truncated: the database folder ended with 1201 files for 1200
    /// images, and NOT READABLE was empty.
    func disposeOfUnreadable(_ unreadable: String, dataDirPath: String?, errorsDirPath: String?, deleteFileListener: Bool,
                             manager: FileManager = .default) {
        guard DatabaseCopyRule.isManagedFile(unreadable, in: dataDirPath) else { return }

        // The image stored beside an Analyze or NIfTI header leaves with it.
        let pairedImage = HeaderImagePair.imagePath(forHeader: unreadable)
        let name = (unreadable as NSString).lastPathComponent

        if deleteFileListener {
            do {
                try manager.removeItem(atPath: unreadable)
                NSLog("---- import: %@ could not be indexed; deleted (DELETEFILELISTENER)", name)
                if let pairedImage { try? manager.removeItem(atPath: pairedImage) }
            } catch {
                NSLog("---- import: %@ could not be indexed and could not be deleted (%@); it stays in the database folder",
                      name, DicomDatabaseObjC.arg((error as NSError).localizedDescription))
            }
            return
        }

        let kept = availablePath(inDirectory: errorsDirPath, name: name)
        do {
            guard let kept else { throw CocoaError(.fileNoSuchFile) }
            if let pairedImage {
                try DatabaseFileCopy.movePair(header: unreadable, image: pairedImage, to: kept,
                                              beside: HeaderImagePair.imagePath(besideStoredHeader: kept))
            } else {
                try manager.moveItem(atPath: unreadable, toPath: kept)
            }
            NSLog("---- import: %@ could not be indexed; kept in %@", name, DicomDatabaseObjC.arg((errorsDirPath as NSString?)?.lastPathComponent))
        } catch {
            NSLog("---- import: %@ could not be indexed and could not be kept in the errors folder (%@); it stays in the database folder",
                  name, DicomDatabaseObjC.arg((error as NSError).localizedDescription))
        }
    }

    /// A described file that turned out unreadable, inside the database folder:
    /// deleted with DELETEFILELISTENER, moved to NOT READABLE otherwise, and
    /// preserved in place if the move fails.
    func removeUnreadableDescribedFile(_ newFile: String?, dataDirPath: String?, errorsDirPath: String?, deleteFileListener: Bool) {
        guard let newFile, DatabaseCopyRule.isManagedFile(newFile, in: dataDirPath) else { return }
        guard Self.readFailure(newFile) == nil else { return }
        disposeOfUnreadable(newFile, dataDirPath: dataDirPath, errorsDirPath: errorsDirPath, deleteFileListener: deleteFileListener)
    }

    /// A file that is not DICOM and has the identifiers of an image of the
    /// database, but other content: they come from its name, which says nothing
    /// of what is in it. It neither takes the image's place nor is deleted as a
    /// second copy of it: the person is told, and it leaves the data folder for
    /// NOT READABLE, whatever DELETEFILELISTENER says.
    func keepOtherContent(_ file: String, dataDirPath: String?, rebuilding: Bool) {
        let name = ImportedFileNames.name(forPath: file) ?? (file as NSString).lastPathComponent
        NSLog("---- import: %@ (%@) was not indexed: the image of the same name in the database has other content", name, (file as NSString).lastPathComponent)
        database.addImportRefusalSummary(String(format: NSLocalizedString("%@ was not imported: the database has another file with the same name and different content",
                                                                          comment: "In the line of the last import; %@ is a file name"), name))
        if !rebuilding { disposeOfUnreadable(file, dataDirPath: dataDirPath, errorsDirPath: database.errorsDirPath(), deleteFileListener: false) }
    }

    // What a pass moved out of the incoming folder and did not index goes back
    // there, under the name it arrived with: left in the database folder it had no
    // row, and nothing would ever index it.
    func returnFilesToIncomingDir(_ paths: [String]) {
        if paths.isEmpty { return }

        NSLog("---- import: %lu file(s) not indexed go back to the incoming folder", UInt(paths.count))

        for path in paths {
            if !FileManager.default.fileExists(atPath: path) { // refused files were already disposed of
                continue
            }

            var name = ImportedFileNames.name(forPath: path) ?? ""
            if (name as NSString).length == 0 || name.hasPrefix(".") {
                name = (path as NSString).lastPathComponent
            }
            let back = availablePath(inDirectory: database.incomingDirPath(), name: name)
            let pairedImage = HeaderImagePair.imagePath(forHeader: path)
            do {
                guard let back else { throw CocoaError(.fileNoSuchFile) }
                // Whole, however recent: the next scan takes it at once.
                IncomingArrivals.shared.published(path)
                if let pairedImage { IncomingArrivals.shared.published(pairedImage) }
                try FileManager.default.moveItem(atPath: path, toPath: back)
                ImportedArchiveTracker.shared.moved(path, to: back)
                if let pairedImage, let besideBack = ((back as NSString).deletingPathExtension as NSString).appendingPathExtension((pairedImage as NSString).pathExtension) {
                    try? FileManager.default.moveItem(atPath: pairedImage, toPath: besideBack)
                }
            } catch {
                NSLog("---- import: %@ was not indexed and could not go back to the incoming folder (%@)",
                      (path as NSString).lastPathComponent, DicomDatabaseObjC.arg((error as NSError).localizedDescription))
            }
        }
    }
}
