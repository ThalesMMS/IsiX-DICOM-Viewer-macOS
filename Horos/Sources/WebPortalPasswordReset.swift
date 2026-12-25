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
import IsiXHTTPServer
import IsiXMail

/// Requesting a link only needs read access to the account.
protocol WebPortalResettableAccount: AnyObject {
    var name: String! { get }
    var email: String! { get }
    var resetIdentity: PortalResetLinks.Account? { get }
}

extension WebPortalUser: WebPortalResettableAccount {
    var resetIdentity: PortalResetLinks.Account? {
        guard !objectID.isTemporaryID, !isDeleted, let name, let email else { return nil }
        return .init(id: objectID.uriRepresentation(), name: name, email: email, passwordDate: passwordCreationDate)
    }
}

/// The answer to "Password Forgotten?" on the login page, which anyone who
/// reaches the portal can ask for: a one-use link for one account at most,
/// sent to the address registered with it.
///
/// The person who asks learns nothing about the accounts. An account that was
/// found, one that was not and one that was reset too often get the same
/// answer; the difference is in the log the administrator reads.
struct WebPortalPasswordReset {
    enum Outcome {
        case answered
        /// No email leaves this portal, whoever it is for.
        case mailUnavailable
        case tooManyRequests
    }

    /// Shared by every connection. An office may use one address.
    static let requestsByOrigin = PortalAttemptLimiter(limit: 10, period: 3600)
    static let resetsByAccount = PortalAttemptLimiter(limit: 2, period: 3600)

    var requests = requestsByOrigin
    var resets = resetsByAccount
    /// The title and the address of the portal, and who its emails are from.
    let title: String
    let address: String
    let sender: String
    /// True, once recorded, for an email that is known not to leave.
    let refuses: (PortalMail) -> Bool
    let send: (PortalMail) -> Void
    let links: PortalResetLinks
    let log: (_ event: String, _ account: String?) -> Void

    func request(from origin: String, for typed: String, account: () -> (any WebPortalResettableAccount)?) -> Outcome {
        guard requests.admits(origin) else {
            log("Password reset refused: too many requests from this address", typed)
            return .tooManyRequests
        }
        // Asked with the portal's own address, before any account is looked
        // for: this answer is the same for everyone.
        if refuses(mail(to: sender, body: "")) { return .mailUnavailable }

        guard let account = account() else {
            log("Password reset refused: no single account matches", typed)
            return .answered
        }
        // An email that would reach no one resets nothing.
        let email = account.email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !email.isEmpty, !refuses(mail(to: email, body: "")) else {
            log("Password reset refused: no email reaches this account", account.name)
            return .answered
        }
        guard resets.admits(account.name ?? "") else {
            log("Password reset refused: this account was just reset", account.name)
            return .answered
        }
        guard let identity = account.resetIdentity,
              var url = URLComponents(string: address), ["http", "https"].contains(url.scheme),
              url.host != nil else {
            log("Password reset link unavailable", account.name)
            return .answered
        }
        url.path = "/password_reset"
        url.fragment = nil
        url.queryItems = [URLQueryItem(name: "code", value: links.issue(for: identity))]
        guard let link = url.string else { return .answered }
        send(mail(to: email, body: body(for: account, link: link)))
        log("Password reset link requested", account.name)
        return .answered
    }

    private func mail(to recipient: String, body: String) -> PortalMail {
        PortalMail(body: body, subject: NSLocalizedString("Reset your password", comment: ""),
                   sender: sender, recipients: recipient)
    }

    private func body(for account: any WebPortalResettableAccount, link: String) -> String {
        func html(_ text: String?) -> String { ((text ?? "") as NSString).xmlEscapedString() as String }
        let space = "<br><br><br><br>"
        return html(title) + space
            + NSLocalizedString("Username:<br><br>", comment: "") + html(account.name) + "<br><br>"
            + "<a href=\"\(html(link))\">" + NSLocalizedString("Choose a new password", comment: "") + "</a><br>"
            + NSLocalizedString("This link expires in 30 minutes. If you did not request it, ignore this email.", comment: "")
    }
}
