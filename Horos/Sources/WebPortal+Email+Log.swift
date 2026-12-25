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
import IsiXMail
import IsiXPreferences
import Synchronization

/// The preferences of the portal's emails and log, from the one source of the objects the process graph does not reach.
private var emailLogPreferences: UserDefaults { PreferencesSource.process.preferences }

/// The sender of the portal's emails as the Sender header carries it: empty when none is set.
private var emailLogSender: String { emailLogPreferences[WebPortalPreferences.notificationsEmailsSender] ?? "" }

/// The NSException an HorosObjCException error carries, or the error itself,
/// for %@.
private func emailLogCaught(_ error: Error) -> NSObject {
    return (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException ?? (error as NSError)
}

/// -setObject:forKey:, which raised NSInvalidArgumentException on a nil object.
private func emailLogSetObject(_ object: Any?, forKey key: String, in dictionary: NSMutableDictionary) {
    guard let object else {
        NSException(name: .invalidArgumentException, reason: "*** -[__NSDictionaryM setObject:forKey:]: object cannot be nil (key: \(key))",
                    userInfo: nil).raise()
        return
    }
    dictionary.setObject(object, forKey: key as NSString)
}

/// +dictionaryWithObjectsAndKeys:, whose list ended at the first nil object.
private func emailLogMessage(template: NSMutableString?, headers: NSMutableDictionary) -> NSDictionary {
    guard let template = template else { return NSDictionary() }
    return NSDictionary(objects: [template, headers], forKeys: ["template" as NSString, "headers" as NSString])
}

/// +predicateWithFormat: with object arguments that may be nil, passed as an
/// Objective-C argument list passes them: a nil object is a null pointer, which
/// the format reads as nil.
private func emailLogPredicate(_ format: String, _ objects: [AnyObject?], _ double: Double) -> NSPredicate {
    var arguments: [CVarArg] = objects.map { object -> CVarArg in (object as? NSObject) ?? Int(0) }
    arguments.append(double)
    return withVaList(arguments) { NSPredicate(format: format, arguments: $0) }
}

/// A property of the study, sent as the former message to whatever object the
/// caller passed.
private func emailLogMessage(_ object: NSManagedObject?, _ name: String) -> AnyObject? {
    return object?.perform(NSSelectorFromString(name))?.takeUnretainedValue()
}

/// The names of a study in the portal's log, read where the study may be read
/// and written later, when it is known how its email ended.
private struct LoggedStudy: Sendable {
    let patientName: String?
    let studyName: String?

    /// The study, or the one of a series of the list.
    init(_ row: NSManagedObject) {
        let study = (row as? DicomSeries)?.study ?? row
        patientName = emailLogMessage(study, "name") as? String
        studyName = emailLogMessage(study, "studyName") as? String
    }
}

/// The notices that have not left yet, by the path of the accounts they are
/// for: two portals open the same accounts.
private let noticeOutboxes = Mutex<[String: PortalNoticeOutbox]>([:])

/// The portal's notification e-mails, temporary users and log.
///
/// Implemented in Swift: the category's Objective-C name, its
/// selectors and <Horos/WebPortal+Email+Log.h> are those of the former
/// category. E-mails are handed to WebPortalMailDelivery on the main thread,
/// where the Mail application's client, one of its two routes, has to run.
extension WebPortal {

    @objc(sendEmailOnMainThread:)
    public func sendEmailOnMainThread(_ dict: NSDictionary!) {
        autoreleasepool {
            let ts = dict?.object(forKey: "template")
            let messageHeaders = dict?.object(forKey: "headers") as? NSDictionary

            // By the portal's mail server, or by the Mail application where there
            // is none and the build may: the delivery tells how it ended.
            WebPortalMailDelivery.process.send(PortalMail(body: ts as? String, headers: messageHeaders as? [String: Any]))
        }
    }

    @objc(sendNotificationsEmailsTo:aboutStudies:predicate:customText:)
    public func sendNotificationsEmails(to users: [Any]!, aboutStudies filteredStudies: [Any]!, predicate: String!, customText: String!) -> Bool {
        return sendNotificationsEmails(to: users, aboutStudies: filteredStudies, predicate: predicate, customText: customText, from: nil)
    }

    @objc(sendNotificationsEmailsTo:aboutStudies:predicate:customText:from:)
    public func sendNotificationsEmails(to users: [Any]!, aboutStudies filteredStudies: [Any]!, predicate: String!, customText: String!, from: WebPortalUser!) -> Bool {
        for case let user as WebPortalUser in (users as NSArray?) ?? [] {
            let studies = filteredStudies as NSArray?
            let notice = PortalNotice(account: user.objectID.uriRepresentation().absoluteString,
                                      studies: (studies ?? []).compactMap { ($0 as? DicomStudy ?? ($0 as? DicomSeries)?.study)?.studyInstanceUID },
                                      firstAttempt: Date(), listing: predicate, text: customText,
                                      sender: from?.objectID.uriRepresentation().absoluteString)
            sendEmail(of: notice, to: user, about: studies, from: from)
        }

        return true // succeeded
    }

    /// Kept beside the accounts; the portal's own passes send them again.
    private var pendingNotices: PortalNoticeOutbox {
        let accounts = self.database?.sqlFilePath ?? ""
        return noticeOutboxes.withLock { outboxes in
            if let outbox = outboxes[accounts] { return outbox }
            let file = accounts.isEmpty ? nil : URL(fileURLWithPath: accounts).deletingPathExtension().appendingPathExtension("notices.json")
            let outbox = PortalNoticeOutbox(file: file)
            outboxes[accounts] = outbox
            return outbox
        }
    }

    /// Writes the email of `notice` and hands it to the delivery. Each study
    /// gets its line in the portal's log when it is known how the email ended.
    private func sendEmail(of notice: PortalNotice, to user: WebPortalUser, about studies: NSArray?, from: WebPortalUser?) {
        let tokens = NSMutableDictionary()

        if let customText = notice.text { tokens.setObject(customText, forKey: "customText" as NSString) }
        tokens.setObject(user, forKey: "Destination" as NSString)
        if let from = from {
            tokens.setObject(from, forKey: "FromUser" as NSString)
        }
        emailLogSetObject(self.url(), forKey: "WebServerURL", in: tokens)
        emailLogSetObject(studies, forKey: "Studies", in: tokens)
        if let predicate = notice.listing { tokens.setObject(predicate, forKey: "predicate" as NSString) }

        let ts = (string(forPath: "emailTemplate.html") as NSString?)?.mutableCopy() as? NSMutableString
        WebPortalResponse.mutableString(ts, evaluateTokensWith: tokens, context: nil)

        let messageHeaders = NSMutableDictionary()
        emailLogSetObject(user.email, forKey: "To", in: messageHeaders)
        emailLogSetObject(emailLogSender, forKey: "Sender", in: messageHeaders)
        messageHeaders.setObject(NSLocalizedString("A new radiology exam is available for you", comment: ""), forKey: "Subject" as NSString)

        let logged = (studies ?? []).compactMap { ($0 as? NSManagedObject).map(LoggedStudy.init) }
        let account: String? = user.name
        let outbox = pendingNotices
        outbox.begin(notice)
        // The delivery takes the message on any thread, and goes to the main one for the Mail application.
        WebPortalMailDelivery.process.send(PortalMail(body: ts as String?, headers: messageHeaders as? [String: Any])) { report in
            let message = report.noticeLogMessage(isKept: outbox.end(notice, failure: report.failure))
            // The portal's log is written with the database of the thread: the main one's here.
            DispatchQueue.main.async {
                for study in logged {
                    WebPortal.default()?.updateLogEntry(for: study, withMessage: message, forUser: account, ip: nil)
                }
            }
        }
    }

    /// Sends again the notices that did not leave, to who still has the
    /// account, wants them and may see the studies. The others wait until they
    /// are too old.
    private func sendPendingNotices() {
        for notice in pendingNotices.due(at: Date()) {
            if let exception = HorosObjCException.caught({
                guard let context = self.database?.managedObjectContext,
                      let id = (self.database?.object(withID: notice.account) as? WebPortalUser)?.objectID,
                      let user = WebPortalUser.existing(id, in: context), ((user.email as NSString?)?.length ?? 0) > 2,
                      notice.listing == nil || user.emailNotification?.boolValue == true else { return }
                let studies = (self.dicomDatabase?.objects(forEntity: "Study", predicate: NSPredicate(format: "studyInstanceUID IN %@", notice.studies)) ?? [])
                    .compactMap { $0 as? DicomStudy }.filter { WebPortalUser.lists($0, for: user) } as NSArray
                guard studies.count > 0 else { return }
                self.sendEmail(of: notice, to: user, about: studies.sortedArray(using: [NSSortDescriptor(key: "date", ascending: false)]) as NSArray,
                               from: notice.sender.flatMap { self.database?.object(withID: $0) as? WebPortalUser })
            }) {
                NSLog("***** emailNotifications exception: %@", exception)
            }
        }
    }

    // TEMPORARY USERS
    @objc(deleteTemporaryUsers:)
    public func deleteTemporaryUsers(_ timer: Timer!) {
        let database = self.database
        N2ManagedObjectContextPerformAndWait(database?.managedObjectContext) {

        do {
            try HorosObjCException.perform {
                var toBeSaved = false

                let users = database?.objects(forEntity: database?.userEntity())

                for case let user as WebPortalUser in (users as NSArray?) ?? [] {
                    if user.autoDelete?.boolValue == true, let deletionDate = user.deletionDate, deletionDate.timeIntervalSinceNow < 0 {
                        NSLog("----- Temporary User reached the EOL (end-of-life) : %@", user.name ?? "(null)")

                        self.updateLogEntry(forStudy: nil, withMessage: "temporary user deleted", forUser: user.name, ip: nil)

                        toBeSaved = true
                        database?.managedObjectContext.delete(user)
                    }
                }

                if toBeSaved {
                    // -save:NULL; -save, which Swift sees under this name, sends it.
                    _ = database?.save()
                }
            }
        } catch {
            NSLog("***** deleteTemporaryUsers exception for deleting temporary users: %@", emailLogCaught(error))
        }

        }
    }

    @objc public func emailNotifications() {
        if !Thread.isMainThread {
            NSLog("********* emailNotifications: applescript needs to be in the main thread")
            return
        }

        let preferences = emailLogPreferences
        if !preferences[WebPortalPreferences.requiresAuthentication] {
            return
        }

        // Lets check if new studies are available for each users! and if temporary users reached the end of their life.....

        // Stored as the text of the number, as it always was.
        let lastCheck = WebPortalPreferences.lastNotificationsDate
        let lastCheckText = lastCheck.reading(as: String?.self)
        let lastCheckDate = Date(timeIntervalSinceReferenceDate: preferences[lastCheck])
        let newCheckString = String(format: "%lf", Date.timeIntervalSinceReferenceDate)

        if preferences[lastCheck.reading(as: PropertyListValue?.self)] == nil {
            preferences.set(String(format: "%lf", Date.timeIntervalSinceReferenceDate), for: lastCheckText)
            return
        }

        let database = self.database
        let dicomDatabase = self.dicomDatabase
        N2ManagedObjectContextPerformAndWait(database?.managedObjectContext) {
        N2ManagedObjectContextPerformAndWait(dicomDatabase?.managedObjectContext) {

        // CHECK dateAdded

        if self.notificationsEnabled {
            self.sendPendingNotices()

            do {
                try HorosObjCException.perform {
                    // The studies added since, found by the store: without any,
                    // none is read, however many the database has.
                    let added = (dicomDatabase?.objects(forEntity: "Study", predicate: NSPredicate(format: "dateAdded > %@", lastCheckDate as NSDate)) ?? [])
                        .compactMap { $0 as? DicomStudy }
                    guard !added.isEmpty else { return }

                    for case let user as WebPortalUser in database?.objects(forEntity: database?.userEntity()) ?? [] {
                        guard user.emailNotification?.boolValue == true, ((user.email as NSString?)?.length ?? 0) > 2 else { continue }
                        var told = NSArray()

                        do {
                            try HorosObjCException.perform {
                                let filter = DicomDatabase.predicate(forSmartAlbumFilter: user.studyPredicate)
                                let isLimited = ((user.studyPredicate as NSString?)?.length ?? 0) != 0
                                let studies = added.filter { filter?.evaluate(with: $0) == true || (isLimited && user.isGiven($0)) } as NSArray
                                told = studies.sortedArray(using: [NSSortDescriptor(key: "date", ascending: false)]) as NSArray
                            }
                        } catch {
                            // Nobody is told of studies without knowing that they are theirs.
                            NSLog("******* studyPredicate exception : %@ %@", emailLogCaught(error), user)
                        }

                        if told.count > 0 {
                            _ = self.sendNotificationsEmails(to: [user], aboutStudies: told as? [Any],
                                                             predicate: String(format: "browse=newAddedStudies&browseParameter=%lf", lastCheckDate.timeIntervalSinceReferenceDate),
                                                             customText: nil)
                        }
                    }
                }
            } catch {
                NSLog("***** emailNotifications exception: %@", emailLogCaught(error))
            }
        }
        }

        }

        preferences.set(newCheckString, for: lastCheckText)
    }

    @objc(updateLogEntryForStudy:withMessage:forUser:ip:)
    public func updateLogEntry(forStudy study: NSManagedObject!, withMessage message: String!, forUser user: String!, ip: String!) {
        updateLogEntry(for: study.map(LoggedStudy.init), withMessage: message, forUser: user, ip: ip)
    }

    /// Writes in the log, when it is called and from any thread, what became of
    /// `study`: its names are read now, where the study may be read.
    static func logEntryForLater(forStudy study: NSManagedObject?, forUser user: String?, ip: String?) -> @Sendable (_ message: String) -> Void {
        let named = study.map(LoggedStudy.init)
        return { message in
            // The portal's log is written with the database of the thread: the main one's here.
            DispatchQueue.main.async { WebPortal.default()?.updateLogEntry(for: named, withMessage: message, forUser: user, ip: ip) }
        }
    }

    /// `study` is read inside the queue of the database of this thread.
    private func updateLogEntry(for study: @autoclosure () -> LoggedStudy?, withMessage message: String?, forUser user: String?, ip: String?) {
        if !emailLogPreferences[WebPortalPreferences.logsActivity] { return }

        // The database of this thread, used inside its queue.
        let independentDatabase: DicomDatabase? = self.threadDicomDatabase()

        var message: String? = message
        var ip: String? = ip

        N2ManagedObjectContextPerformAndWait(independentDatabase?.managedObjectContext) {
        do {
            try HorosObjCException.perform {
                if let user = user {
                    message = user + ": " + (message ?? "(null)")
                }

                if ip == nil {
                    ip = String(utf8String: GetPrivateIP())
                }

                let named = study()

                // Search for same log entry during last 5 min
                var logs: NSArray?

                let predicate = emailLogPredicate("(patientName==%@) AND (studyName==%@) AND (message==%@) AND (originName==%@) AND (endTime >= CAST(%lf, \"NSDate\"))",
                                                  [named?.patientName as NSString?, named?.studyName as NSString?, message as NSString?, ip as NSString?],
                                                  Date(timeIntervalSinceNow: -5 * 60).timeIntervalSinceReferenceDate)
                logs = independentDatabase?.objects(forEntity: independentDatabase?.logEntryEntity(), predicate: predicate) as NSArray?

                if (logs?.count ?? 0) == 0 {
                    // -newObjectForEntity: answers an autoreleased object, which its
                    // declaration tells Swift (NS_RETURNS_NOT_RETAINED).
                    let logEntry = independentDatabase?.newObject(forEntity: independentDatabase?.logEntryEntity()) as? NSManagedObject
                    logEntry?.setValue(Date(), forKey: "startTime")
                    logEntry?.setValue(Date(), forKey: "endTime")
                    logEntry?.setValue("Web", forKey: "type")

                    if let named {
                        logEntry?.setValue(named.patientName, forKey: "patientName")
                        logEntry?.setValue(named.studyName, forKey: "studyName")
                    }

                    logEntry?.setValue(message, forKey: "message")

                    if let ip = ip {
                        logEntry?.setValue(ip, forKey: "originName")
                    }
                } else {
                    logs?.setValue(Date(), forKey: "endTime")
                }
            }
        } catch {
            NSLog("****** OsiriX HTTPConnection updateLogEntry exception : %@", emailLogCaught(error))
        }
        }
        _ = independentDatabase?.save()
    }

    @objc(newUserWithEmail:)
    public func newUser(withEmail email: String!) -> WebPortalUser! {
        // A typed or pasted address may come with spaces around it.
        let email: String! = email?.trimmingCharacters(in: .whitespacesAndNewlines)

        // create user

        //NSArray* users = [self usersWithPredicate:[NSPredicate predicateWithFormat:@"email ==[cd] %@", email]];
        //if (users.count)
        //	[NSException raise:NSGenericException format:NSLocalizedString(@"A user with email %@ already exists.", NULL), email];

        if !((email as NSString?)?.isEmail() ?? false) {
            NSException(name: .genericException,
                        reason: String(format: NSLocalizedString("%@ is not an email address.", comment: ""), email ?? "(null)"),
                        userInfo: nil).raise()
        }

        // One database for the lookup and the new user: this thread's.
        let webDatabase = self.threadWebDatabase()
        let existingUsers = webDatabase?.users(with: NSPredicate(format: "email == %@", email as NSString))

        var user: WebPortalUser?

        if let existing = existingUsers, existing.count != 0 {
            user = existing[0] as? WebPortalUser
        } else {
            user = webDatabase?.newUser()
            user?.email = email
            let name = (email as NSString).substring(to: (email as NSString).range(of: "@").location)
            user?.name = name

            var i: Int32 = 1
            while !((try? user?.validateForInsert()) != nil) {
                user?.name = name + String(format: "-%d", i)
                i += 1
            }

            user?.autoDelete = NSNumber(value: true)

            // The message is written while the account still has its password.
            let tokens = NSMutableDictionary()

            emailLogSetObject(user, forKey: "User", in: tokens)
            emailLogSetObject(self.url(), forKey: "WebServerURL", in: tokens)

            let ts = (string(forPath: "tempUserEmail.html") as NSString?)?.mutableCopy() as? NSMutableString
            WebPortalResponse.mutableString(ts, evaluateTokensWith: tokens, context: nil)

            user?.convertPasswordToHashIfNeeded()

            // Whoever gets the message signs in at once, on another connection.
            guard webDatabase?.save() == true else {
                if let user { webDatabase?.managedObjectContext.delete(user) }
                NSException(name: .genericException, reason: NSLocalizedString("The changes could not be saved. Try again.", comment: "web portal: a password, the information of an account, a shared study or the edition of an account was not saved; nothing changed"), userInfo: nil).raise()
                return nil
            }

            // send message
            let emailSubject = String(format: NSLocalizedString("Temporary account on %@", comment: ""), self.url() ?? "(null)")

            let messageHeaders = NSMutableDictionary()
            emailLogSetObject(user?.email, forKey: "To", in: messageHeaders)

            messageHeaders.setObject(emailLogSender, forKey: "Sender" as NSString)
            messageHeaders.setObject(emailSubject, forKey: "Subject" as NSString)

            // NSAttributedString initWithHTML is NOT thread-safe
            performSelector(onMainThread: #selector(sendEmailOnMainThread(_:)),
                            with: emailLogMessage(template: ts, headers: messageHeaders), waitUntilDone: false)
        }

        return user
    }
}
