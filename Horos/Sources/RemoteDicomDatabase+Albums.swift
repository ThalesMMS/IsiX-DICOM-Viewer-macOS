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
import IsiXDatabase

/// The albums of a shared database, whose studies its server is told of.
extension RemoteDicomDatabase {
    /// The commands, as the request starts with them.
    enum AlbumChange: String { case add = "ADDAL", remove = "REMAL" }

    /// The studies are out of the album here already.
    @objc(removeStudies:fromAlbum:)
    public func removeStudies(_ dicomStudies: [Any]?, fromAlbum dicomAlbum: DicomAlbum?) {
        self.tellServer(.remove, of: dicomStudies, in: dicomAlbum, members: (dicomStudies ?? []).compactMap { ($0 as? NSManagedObject)?.objectID })
    }

    /// Has the server put studies in an album, or take them out of it, where
    /// they are or are not already here. It finds a row by its identifier in the
    /// index it gave: a study added here has one that names nothing there, or a
    /// study of another patient, and waits for the update that brings it. An
    /// album made here goes by its name, and the server makes it.
    ///
    /// `members` are the studies of `dicomStudies` the album had before, for a
    /// change the server does not take: it is undone here and the person is
    /// told, or `failed` is called instead.
    func tellServer(_ change: AlbumChange, of dicomStudies: [Any]?, in dicomAlbum: DicomAlbum?, members: [NSManagedObjectID],
                    failed: (@Sendable () -> Void)? = nil) {
        guard let dicomAlbum else { return }
        let place = server.isAddedHere(dicomAlbum) ? SharedAlbum.named(dicomAlbum.name ?? "") : .row(dicomAlbum.objectID.uriRepresentation())
        let isMember = SharedRowEdit.Value.number(NSNumber(value: change == .add))
        var studies: [NSManagedObjectID] = []
        for case let study as DicomStudy in dicomStudies ?? [] {
            if server.isAddedHere(study) {
                server.wait(toSet: isMember, forKey: place.key, of: study)
            } else {
                studies.append(study.objectID)
            }
        }
        guard !studies.isEmpty else { return }

        let request = NSMutableData(bytes: change.rawValue, length: 6)
        let parameters: NSDictionary = ["albumStudies": studies.map { $0.uriRepresentation().absoluteString }, place.parameter.key: place.parameter.value]
        RemoteDicomDatabase._data(request, appendStringUTF8: parameters.description)
        if let failed { return server.send(change: request as Data, tells: false, taken: {}, failed: failed) }

        let journal = server.journal
        let edits = studies.map { ($0, journal.begin($0, place.key, former: .number(NSNumber(value: members.contains($0))))) }
        let context = UncheckedSendableBox(dicomAlbum.managedObjectContext), album = dicomAlbum.objectID, database = UncheckedSendableBox(server)
        server.send(change: request as Data, taken: { [studies] in for study in studies { journal.taken(study, place.key, isMember) } }, failed: {
            let back = edits.compactMap { study, edit in journal.refused(study, place.key, change: edit).map { (study, $0 == .number(true)) } }
            context.value?.perform {
                guard let album = (try? context.value?.existingObject(with: album)) as? DicomAlbum else { return }
                for (id, wasMember) in back {
                    guard let study = (try? context.value?.existingObject(with: id)) as? DicomStudy else { continue }
                    if wasMember { album.addStudiesObject(study) } else { album.removeStudiesObject(study) }
                    study.archiveAnnotationsAsDICOMSR()
                }
                _ = (context.value as? N2ManagedObjectContext)?.database?.save(nil)
                database.value.showWhatWentBack()
            }
        })
    }

    /// After an update brought `study`, which was added here: what waited is
    /// done in the album of the new index, `place`, and on the server. An album
    /// the server no longer has, or that became a smart one, takes no study.
    func setMembership(_ edit: SharedRowEdit, of study: DicomStudy, in place: SharedAlbum) {
        let isMember = edit.value == .number(true)
        var album: DicomAlbum?
        N2ManagedObjectContextPerformAndWait(study.managedObjectContext) {
            album = switch place {
            case .row(let uri): self.object(withID: uri.absoluteString) as? DicomAlbum
            case .named(let name): CoreDataAlbumStore(database: self).sharedAlbum(named: name, creating: isMember)
            }
            if isMember { album?.addStudiesObject(study) } else { album?.removeStudiesObject(study) }
        }
        let database = UncheckedSendableBox(self)
        self.tellServer(isMember ? .add : .remove, of: [study], in: album, members: []) { database.value.keepWaiting(edit) }
    }
}
