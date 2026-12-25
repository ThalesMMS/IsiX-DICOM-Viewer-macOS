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
import IsiXHTTPServer
import IsiXMail
import IsiXPreferences

/// The page where the owner of an account of the web portal changes it, and
/// the page of the administration that makes, edits and deletes the accounts.
extension WebPortalConnection {
    @objc(processAccountHtml)
    public func processAccountHtml() {
        let response = self.response!
        guard let user else { return }

        let form = PortalAccountForm(parameters as? [AnyHashable: Any] ?? [:])
        switch form.fields["action"] {
        case "changePassword": changePassword(form, of: user)
        case "changeSettings": changeSettings(form, of: user)
        default: break
        }

        response.tokens.setObject(String(format: NSLocalizedString("Account information for: %@", comment: "Web portal, account, title format (%@ is user.name)"), user.name ?? ""), forKey: "PageTitle" as NSString)
        response.templateString = portal?.string(forPath: "account.html")
        response.mimeType = "text/html"
    }

    private func changePassword(_ form: PortalAccountForm, of user: WebPortalUser) {
        let tokens = response.tokens!
        // Without the current password, or without one stored, nothing matches.
        guard let sha1 = form.fields["sha1"], !sha1.isEmpty, user.hasPassword(withDigest: sha1) else {
            tokens.addError(NSLocalizedString("Wrong current password.", comment: ""))
            return
        }
        guard form.fields["password"] == form.fields["password2"] else {
            tokens.addError(NSLocalizedString("The new password wasn't repeated correctly.", comment: ""))
            return
        }
        var password = form.fields["password"] as NSString?
        do { try user.validatePassword(&password) } catch {
            tokens.addError(objcHTMLString(error.localizedDescription))
            return
        }
        guard save(user, {
            user.password = password as String?
            user.convertPasswordToHashIfNeeded()
        }) else { return }
        tokens.addMessage(NSLocalizedString("Password updated successfully!", comment: ""))
        portal?.updateLogEntry(forStudy: nil, withMessage: "User changed his password", forUser: user.name, ip: peerAddress)
    }

    private func changeSettings(_ form: PortalAccountForm, of user: WebPortalUser) {
        guard accepts(emailOf: form) else { return }
        guard save(user, {
            user.email = typedEmail(form)
            user.address = form.fields["address"]
            user.phone = form.fields["phone"]
            user.emailNotification = NSNumber(value: form.fields["emailNotification"]?.lowercased() == "on")
            user.showRecentPatients = NSNumber(value: form.fields["showRecentPatients"]?.lowercased() == "on")
        }) else { return }
        response.tokens.addMessage(NSLocalizedString("Personal information updated successfully!", comment: ""))
    }

    /// Saves `change` of `account`; when it cannot be, the page says so and
    /// nothing of it is left.
    func save(_ account: WebPortalUser, _ change: () throws -> Void) rethrows -> Bool {
        if try account.managedObjectContext?.savePortalChange(to: [account], change) ?? false { return true }
        response.tokens.addError(NSLocalizedString("The changes could not be saved. Try again.", comment: "web portal: a password, the information of an account, a shared study or the edition of an account was not saved; nothing changed"))
        return false
    }

    private func typedEmail(_ form: PortalAccountForm) -> String? {
        form.fields["email"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the e-mail typed in `form` may be stored; the page says when it
    /// may not. A line break in it would add commands of its own to those the
    /// portal gives the mail server.
    private func accepts(emailOf form: PortalAccountForm) -> Bool {
        guard let email = typedEmail(form), SMTPAddress.hasControlCharacters(email) else { return true }
        response.tokens.addError(String(format: NSLocalizedString("%@ is not an email address.", comment: ""), objcHTML(email)))
        return false
    }

    @objc(processAdminUserHtml)
    public func processAdminUserHtml() {
        let response = self.response!

        guard user?.isAdmin?.boolValue ?? false else {
            response.setStatusCode(401)
            portal?.updateLogEntry(forStudy: nil, withMessage: "Attempt to access admin area without being an admin", forUser: user?.name, ip: peerAddress)
            return
        }

        let database = independentWebDatabase
        let form = PortalAccountForm(parameters as? [AnyHashable: Any] ?? [:])
        var originalName: String?
        var account: WebPortalUser?
        /// What the form shows of an account that is not in the database, or
        /// not as the form has it: a new one, and one whose form was refused.
        var shown: [String: Any]?

        switch form.fields["action"] {
        case "delete":
            originalName = form.fields["originalName"]
            if let account = database?.user(withName: originalName) {
                if save(account, { database?.managedObjectContext.delete(account) }) {
                    response.tokens.addMessage(String(format: NSLocalizedString("User <b>%@</b> successfully deleted.", comment: "Web Portal, admin, user edition, delete ok (%@ is user.name)"), objcHTML(originalName)))
                }
            } else {
                response.tokens.addError(String(format: NSLocalizedString("Couldn't delete user <b>%@</b> because he doesn't exist.", comment: "Web Portal, admin, user edition, delete error (%@ is user.name)"), objcHTML(originalName)))
            }

        case "save":
            originalName = form.fields["originalName"]
            // The form of a new account comes without its former name. It is made
            // only now: the connection that answered "new" may be gone, and with
            // it whatever it had not saved.
            let existing = database?.user(withName: originalName)
            let made = existing == nil && originalName == "" ? database?.newUser() : nil
            if let edited = existing ?? made {
                var newPassword: String?
                if !accepts(form, for: edited) {
                    shown = shownAgain(form, of: edited)
                    // Left there, the next save of this connection would keep it.
                    if let made { database?.managedObjectContext.delete(made) }
                } else if save(edited, { newPassword = put(form, in: edited) }) {
                    if let newPassword {
                        response.tokens.addMessage(String(format: NSLocalizedString("User's name has changed. The password has been reset to a new password: %@", comment: ""), objcHTML(newPassword)))
                    }
                    response.tokens.addMessage(String(format: NSLocalizedString("Changes for user <b>%@</b> successfully saved.", comment: ""), objcHTML(edited.name)))
                    account = edited
                } else {
                    shown = shownAgain(form, of: existing)
                }
            } else {
                response.tokens.addError(String(format: NSLocalizedString("Couldn't save changes for user <b>%@</b> because he doesn't exist.", comment: "Web Portal, admin, user edition, save error (%@ is user.name)"), objcHTML(originalName)))
                shown = shownAgain(form, of: nil)
            }

        case "new":
            if let made = database?.newUser() {
                shown = newAccount(like: made)
                database?.managedObjectContext.delete(made)
            }

        case nil: // edit
            originalName = form.fields["name"]
            account = database?.user(withName: originalName)
            if account == nil {
                response.tokens.addError(String(format: NSLocalizedString("Couldn't find user with name <b>%@</b>.", comment: ""), objcHTML(originalName)))
            }

        default:
            break
        }

        let title = account?.name ?? originalName.flatMap { $0.isEmpty ? nil : $0 } ?? shown?["name"] as? String ?? ""
        response.tokens.setObject(String(format: NSLocalizedString("User Administration: %@", comment: ""), title), forKey: "PageTitle" as NSString)
        if let account {
            response.tokens.setObject(WebPortalProxy.create(with: account, transformer: WebPortalUserTransformer.create()) as Any, forKey: "EditedUser" as NSString)
        } else if let shown {
            response.tokens.setObject(shown, forKey: "EditedUser" as NSString)
        }

        response.templateString = portal?.string(forPath: "admin/user.html")
        response.mimeType = "text/html"
    }

    private func trimmed(_ field: String, _ form: PortalAccountForm) -> String? {
        form.fields[field]?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether every field of the form is acceptable for `account`, which stays
    /// as it is; the page says which are not.
    private func accepts(_ form: PortalAccountForm, for account: WebPortalUser) -> Bool {
        let tokens = response.tokens!
        var accepted = true
        func validate(_ validation: () throws -> Void) {
            do { try validation() } catch {
                accepted = false
                tokens.addError(objcHTMLString(error.localizedDescription))
            }
        }

        let password = trimmed("newPassword", form) ?? ""
        validate {
            // The password typed takes the place of the one the account has.
            let name = trimmed("name", form)
            var value = name as NSString?
            try account.validateName(&value, password: password.isEmpty || name == account.name ? account.password : password)
        }
        if !password.isEmpty {
            validate {
                var value: NSString? = password as NSString
                try account.validatePassword(&value)
            }
        }
        validate {
            var value = form.fields["studyPredicate"] as NSString?
            try account.validateStudyPredicate(&value)
        }
        validate {
            var value: NSNumber? = NSNumber(value: form.isChecked("downloadZIP"))
            try account.validateDownloadZIP(&value)
        }
        if !password.isEmpty && password != trimmed("newPassword2", form) {
            accepted = false
            tokens.addError(NSLocalizedString("Passwords are not identical.", comment: ""))
        }
        if form.isChecked("autoDelete") && form.term(current: account.deletionDate) == .refused {
            accepted = false
            tokens.addError(NSLocalizedString("The date to delete this user after has to be in the future.", comment: "Web Portal, admin, user edition, error"))
        }
        return accepts(emailOf: form) && accepted
    }

    /// Puts what the form asks for, which was accepted, in `account`. Answers
    /// the password the account gets when it is renamed without one.
    private func put(_ form: PortalAccountForm, in account: WebPortalUser) -> String? {
        let name = trimmed("name", form), password = trimmed("newPassword", form) ?? ""
        let expires = form.isChecked("autoDelete")
        let hadTerm = account.autoDelete?.boolValue ?? false, currentTerm = account.deletionDate
        let term = form.term(current: currentTerm)

        var newPassword: String?
        let renamed = account.name != name
        if renamed { account.name = name }
        if !password.isEmpty {
            account.password = password
            account.convertPasswordToHashIfNeeded()
        } else if renamed {
            newPassword = account.password
            account.convertPasswordToHashIfNeeded()
        }

        account.email = typedEmail(form)
        account.phone = form.fields["phone"]
        account.address = form.fields["address"]
        account.studyPredicate = form.fields["studyPredicate"]

        func checked(_ field: String) -> NSNumber { NSNumber(value: form.isChecked(field)) }
        account.downloadZIP = checked("downloadZIP")
        account.emailNotification = checked("emailNotification")
        account.showRecentPatients = checked("showRecentPatients")
        account.encryptedZIP = checked("encryptedZIP")
        account.uploadDICOM = checked("uploadDICOM")
        account.downloadReport = checked("downloadReport")
        account.sendDICOMtoSelfIP = checked("sendDICOMtoSelfIP")
        account.uploadDICOMAddToSpecificStudies = checked("uploadDICOMAddToSpecificStudies")
        account.sendDICOMtoAnyNodes = checked("sendDICOMtoAnyNodes")
        account.shareStudyWithUser = checked("shareStudyWithUser")
        account.createTemporaryUser = checked("createTemporaryUser")
        account.canAccessPatientsOtherStudies = checked("canAccessPatientsOtherStudies")
        account.canSeeAlbums = checked("canSeeAlbums")

        // Set to YES, autoDelete gives the account the term of the preferences,
        // which stays only when neither the form nor the account has one.
        account.autoDelete = NSNumber(value: expires)
        if expires {
            if case .date(let date) = term {
                account.deletionDate = date
            } else if hadTerm, let currentTerm, currentTerm > Date() {
                account.deletionDate = currentTerm
            }
        }

        let removed = form.removedStudies
        for study in studies(of: account) where removed.contains(study.xid()) { account.removeStudiesObject(study) }
        return newPassword
    }

    private func studies(of account: WebPortalUser?) -> [WebPortalStudy] {
        (account?.studies ?? []).compactMap { $0 as? WebPortalStudy }
    }

    /// Puts `study` among the recent studies of `account`, which keeps the
    /// last ones, as many as the preferences say.
    func remember(_ study: DicomStudy, for account: WebPortalUser) {
        let maximum = PreferencesSource.process.preferences[NetworkPreferences.webPortalMaximumNumberOfRecentStudies]
        guard let context = account.managedObjectContext else { return }
        _ = context.savePortalChange(to: [account]) {
            func recent() -> [WebPortalStudy] { (account.recentStudies ?? []).compactMap { $0 as? WebPortalStudy } }
            let link = recent().first { $0.studyInstanceUID == study.studyInstanceUID } ?? newLink("RecentStudy", to: study, for: account, in: context)
            link?.patientUID = study.patientUID
            link?.dateAdded = Date()
            if maximum >= 0 {
                for old in recent().sorted(by: { $0.dateAdded ?? .distantPast > $1.dateAdded ?? .distantPast }).dropFirst(maximum) { old.user = nil }
            }
        }
    }

    /// Gives `study` to `account`, unless it has it. False, and the page says
    /// so, when that is not saved: nobody is to be told of it then.
    func share(_ study: DicomStudy, with account: WebPortalUser) -> Bool {
        guard let context = account.managedObjectContext else { return false }
        var isNew = false
        guard save(account, {
            isNew = study.studyInstanceUID == nil || !studies(of: account).contains { $0.studyInstanceUID == study.studyInstanceUID }
            guard isNew else { return }
            newLink("Study", to: study, for: account, in: context)?.dateAdded = Date(timeIntervalSinceReferenceDate: PreferencesSource.process.preferences[WebPortalPreferences.lastNotificationsDate])
        }) else { return false }
        if isNew {
            response.tokens.addMessage(String(format: NSLocalizedString("This study is now shared with <b>%@</b>.", comment: "Web Portal, study, share, ok (%@ is destUser.name)"), objcHTML(account.name)))
        } else {
            response.tokens.addMessage(String(format: NSLocalizedString("This study is shared with <b>%@</b>.", comment: "Web Portal, study, share, ok (%@ is destUser.name)"), objcHTML(account.name)))
        }
        return true
    }

    private func newLink(_ entity: String, to study: DicomStudy, for account: WebPortalUser, in context: NSManagedObjectContext) -> WebPortalStudy? {
        let link = NSEntityDescription.insertNewObject(forEntityName: entity, into: context) as? WebPortalStudy
        link?.user = account
        link?.patientUID = study.patientUID
        link?.studyInstanceUID = study.studyInstanceUID
        return link
    }

    /// The values of a new account, and no former name, by which the form tells
    /// that the account is still to be made.
    private func newAccount(like account: WebPortalUser) -> [String: Any] {
        let attributes = account.entity.attributesByName.keys.filter { !$0.hasPrefix("password") }
        return account.dictionaryWithValues(forKeys: Array(attributes)).filter { !($0.value is NSNull) }
    }

    /// The form with what was typed in it, and with the studies and the term of
    /// `account`. Studies removed in the page stay removed, by the token the
    /// page sends back when it is sent again, and a valid date stays typed.
    private func shownAgain(_ form: PortalAccountForm, of account: WebPortalUser?) -> [String: Any] {
        let removed = form.removedStudies
        response.tokens.setObject(form.fields["removedStudies"] ?? "", forKey: "RemovedStudies" as NSString)
        var shown: [String: Any] = form.fields
        if form.fields["originalName"] == "" { shown["originalName"] = nil }
        shown["studies"] = studies(of: account).filter { !removed.contains($0.xid()) }
        if case .date(let typed) = form.term(current: account?.deletionDate) {
            shown["deletionDate"] = typed
        } else {
            shown["deletionDate"] = account?.proposedDeletionDate ?? WebPortalUser.defaultDeletionDate()
        }
        return shown
    }
}
