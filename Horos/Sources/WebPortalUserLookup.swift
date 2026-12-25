//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation

/// Finding a Web Portal user by the name someone typed.
///
/// Both the sign-in path and the administration page used
/// `name LIKE[cd] %@`. `LIKE` reads `*` and `?` as wildcards, so a name
/// carrying one matched other people's accounts; and the two paths then
/// disagreed about which of several matches to take — the administration page
/// kept the first and sign-in kept the last. An account edited in one place
/// could therefore be a different account from the one being signed in to.
@objc(HorosWebPortalUserLookup)
public final class WebPortalUserLookup: NSObject {
    /// Equality, not pattern matching, and still insensitive to case and
    /// diacritics so that existing sign-ins keep working.
    @objc(predicateForName:)
    public static func predicate(forName name: String) -> NSPredicate {
        NSPredicate(format: "name ==[cd] %@", name)
    }

    /// The account `name` means, resolved the same way everywhere:
    /// an exact match first, then a single match that differs only in case or
    /// diacritics. Several such matches resolve to none — picking one of them
    /// is what let an administrator edit one account while someone signed in to
    /// another.
    @objc(userAmong:forName:)
    public static func user(among matches: [NSManagedObject], forName name: String) -> NSManagedObject? {
        let named = matches.filter { $0.value(forKey: "name") is String }
        if let exact = named.first(where: { $0.value(forKey: "name") as? String == name }) {
            return exact
        }
        return named.count == 1 ? named.first : nil
    }

    /// The one account a forgotten password is about, named by its name, by its
    /// email, or by both, which then have to be of the same account. Accounts
    /// that share an email resolve to none by it. `fetch` answers the users a
    /// predicate finds.
    static func account(forName name: String, email: String, fetch: (NSPredicate) -> [NSManagedObject]) -> NSManagedObject? {
        let sameEmail = NSPredicate(format: "email ==[cd] %@", email)
        if name.isEmpty {
            let matches = email.isEmpty ? [] : fetch(sameEmail)
            return matches.count == 1 ? matches.first : nil
        }
        guard let match = user(among: fetch(predicate(forName: name)), forName: name),
              email.isEmpty || sameEmail.evaluate(with: match) else { return nil }
        return match
    }
}
