//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import IsiXDatabase

extension StudyIdentity {
    init?(of study: DicomStudy) {
        self.init(studyUID: study.studyInstanceUID, patientUID: study.patientUID)
    }
}

/// Keeps the studies given to the accounts of the web portal in their hands
/// when an index gives those studies another identity. An account has a study
/// by a copy of its Study Instance UID and of the identifier of its patient,
/// in a database of its own: a patient unified or corrected, a study merged
/// into another, or another choice of the fields of the identifier, and the
/// account no longer found it, without a word to anybody.
enum PortalLinkFollowing {
    /// Called in the queue of `context`, once it has saved `changes`. What an
    /// account may see never waits for the portal to be running, which it may
    /// not be: the accounts are read from their file then.
    static func follow(_ changes: [StudyIdentityChange], savedIn context: NSManagedObjectContext?) {
        guard !changes.isEmpty, let context, let (accounts, served) = WebPortal.accountsInUse(),
              let links = accounts.managedObjectContext else { return }
        // What is saved reaches the portal's own context through its database.
        defer { withExtendedLifetime(accounts) {} }

        // The studies given, by account, read before asking the indexes for them:
        // no queue is entered from another that may wait for it.
        var given: [NSManagedObjectID: [(link: NSManagedObjectID, study: StudyIdentity?)]] = [:]
        N2ManagedObjectContextPerformAndWait(links) {
            for link in studies(in: links) {
                guard let account = link.user else { continue }
                given[account.objectID, default: []].append((link.objectID, StudyIdentity(studyUID: link.studyInstanceUID, patientUID: link.patientUID)))
            }
        }

        // Of a large index made again whole, only what somebody was given matters.
        let linked = Set(given.values.joined().compactMap(\.study?.studyUID))
        let changes = changes.filter { linked.contains($0.former.studyUID) }
        guard !changes.isEmpty else { return }

        // The portal's own index too, when the change is of another one: a copy
        // of the study there keeps the identity it has.
        let other = served?.managedObjectContext?.persistentStoreCoordinator === context.persistentStoreCoordinator
            ? nil : served?.privateQueueIndependentDatabase() as? DicomDatabase
        func isTaken(_ link: StudyIdentity, _ exactly: Bool) -> Bool {
            if has(link, exactly, in: context) { return true }
            var isThere = false
            if let index = other?.managedObjectContext { N2ManagedObjectContextPerformAndWait(index) { isThere = has(link, exactly, in: index) } }
            return isThere
        }
        var outcomes: [NSManagedObjectID: WebPortalStudyLink.Following] = [:]
        for studies in given.values {
            for (link, outcome) in zip(studies, WebPortalStudyLink.following(changes, links: studies.map(\.study), isTaken: isTaken)) where outcome != .stays {
                outcomes[link.link] = outcome
            }
        }
        guard !outcomes.isEmpty else { return }

        var isSaved = false
        N2ManagedObjectContextPerformAndWait(links) {
            let rows = studies(in: links).filter { outcomes[$0.objectID] != nil }
            isSaved = links.savePortalChange(to: rows) {
                for row in rows {
                    switch outcomes[row.objectID] {
                    case .becomes(let study)?: (row.studyInstanceUID, row.patientUID) = (study.studyUID, study.patientUID)
                    case .goes?: links.delete(row)
                    case .stays?, nil: break
                    }
                }
            }
        }
        if isSaved {
            NSLog("Web portal: %d studies given to users have another identity and were kept", Int32(outcomes.count))
        } else {
            tellNotSaved()
        }
    }

    private static func studies(in context: NSManagedObjectContext) -> [WebPortalStudy] {
        (try? context.fetch(NSFetchRequest<WebPortalStudy>(entityName: "Study"))) ?? []
    }

    private static func has(_ link: StudyIdentity, _ exactly: Bool, in context: NSManagedObjectContext) -> Bool {
        let request = NSFetchRequest<DicomStudy>(entityName: "Study")
        let patient = exactly ? NSPredicate(format: "patientUID ==[cd] %@", link.patientUID) : NSPredicate(format: "patientUID BEGINSWITH[cd] %@", link.patientUID)
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [NSPredicate(format: "studyInstanceUID == %@", link.studyUID), patient])
        // An index that cannot be asked may have it.
        return (try? context.count(for: request)) != 0
    }

    private static func tellNotSaved() {
        NSLog("****** Web portal: the studies given to users could not follow their new identity")
        onMainRunLoop {
            _ = HorosAlertPanel.runCritical(
                title: NSLocalizedString("Error", comment: ""),
                message: NSLocalizedString("The studies given to web portal users could not follow the change of their patient or identifiers. Some users may no longer see these studies: add the studies to the users again.", comment: "After a patient was unified or corrected, studies were merged, or the fields of the patient identifier changed. Add: the command Add selected study(s) to user(s)"),
                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }
}
