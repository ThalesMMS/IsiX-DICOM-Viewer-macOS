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

import Cocoa
import IsiXPreferences
import Synchronization

/// The entities of the portal's model.

/// The database of the web portal's users and of the studies they are given.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/WebPortalDatabase.h> are those of the former class. Its superclass,
/// N2ManagedDatabase, keeps the interface of N2ManagedDatabase.h.
@objc(WebPortalDatabase)
public final class WebPortalDatabase: N2ManagedDatabase {
    /// Portal databases are opened on the connection threads too, so the
    /// shared model is made and read under a lock; Core Data shares a model
    /// between threads once a coordinator uses it.
    private static let model = Mutex<NSManagedObjectModel?>(nil)

    public override class func modelName() -> String! {
        return "WebPortalDB.momd"
    }

    public override var managedObjectModel: NSManagedObjectModel! {
        return WebPortalDatabase.model.withLock { model in
            if model == nil {
                model = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: ((Bundle.main.resourcePath ?? "") as NSString).appendingPathComponent(WebPortalDatabase.modelName())))
            }
            return model
        }
    }

    @objc(userEntity)
    public func userEntity() -> NSEntityDescription! {
        return self.entity(forName: WebPortalDatabaseUserEntityName)
    }

    @objc(studyEntity)
    public func studyEntity() -> NSEntityDescription! {
        return self.entity(forName: WebPortalDatabaseStudyEntityName)
    }

    @objc(usersWithPredicate:)
    public func users(with p: NSPredicate!) -> [Any]! {
        return self.objects(forEntity: self.userEntity(), predicate: p)
    }

    @objc(userWithName:)
    public func user(withName name: String!) -> WebPortalUser! {
        let res = self.users(with: WebPortalUserLookup.predicate(forName: name ?? ""))
        return WebPortalUserLookup.user(among: (res as? [NSManagedObject]) ?? [], forName: name ?? "") as? WebPortalUser
    }

    /// -newUser. Swift returns it retained (+1), as the "new" family says; the
    /// former implementation returned it autoreleased.
    @objc(newUser)
    public func newUser() -> WebPortalUser! {
        let newUser = NSEntityDescription.insertNewObject(forEntityName: WebPortalDatabaseUserEntityName, into: self.managedObjectContext)

        newUser.setValue(WebPortalUser.defaultDeletionDate(), forKey: "deletionDate")

        return newUser as? WebPortalUser
    }
}

/// Each connection of the web portal has a context of its own over the file of
/// the accounts, and keeps it from one request to the next. A browser uses
/// several at once, so what one holds of an account may be older than what
/// another saved: Core Data refuses to save over it, and what was refused stays
/// pending and makes the next saves fail too.
extension NSManagedObjectContext {
    /// Leaves nothing of the requests before: what they did not save goes, and
    /// the accounts are read again as they are asked for.
    func beginPortalRequest() {
        if hasChanges { rollback() }
        refreshAllObjects()
    }

    /// Makes `change` on `objects`, read again before it, and saves it. When
    /// another connection saved one of them at the same time the change is made
    /// once more, on what that one left. False when it is not saved, or an
    /// object is no longer in the file: nothing of the change is left, and an
    /// object that `change` was given unsaved is gone.
    func savePortalChange(to objects: [NSManagedObject], _ change: () throws -> Void) rethrows -> Bool {
        let areStored = !objects.contains { $0.objectID.isTemporaryID }
        for attempt in 1 ... 2 {
            for object in objects where !object.objectID.isTemporaryID {
                refresh(object, mergeChanges: false)
                guard (try? existingObject(with: object.objectID)) != nil else {
                    beginPortalRequest()
                    return false
                }
            }
            do { try change() } catch {
                beginPortalRequest()
                throw error
            }
            do {
                try save()
                return true
            } catch {
                NSLog("****** Web Portal: a change of the accounts was not saved: %@", error.localizedDescription)
                beginPortalRequest()
                guard attempt == 1, areStored, (error as NSError).code == NSManagedObjectMergeError else { break }
            }
        }
        return false
    }
}
