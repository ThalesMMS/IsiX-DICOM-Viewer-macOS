//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Testing
@testable import IsiXHTTPServer

@Suite struct PortalPasswordDigestTests {
    /// The digest of a browser: the SHA-1 of the password and the name.
    private let digest = "2fd4e1c67a2d28fced849ee1bb76e7391b93eb12"

    @Test func onlyTheDigestOfThePasswordMatchesWhatIsKept() {
        let stored = PortalPasswordDigest.stored(for: digest, rounds: 10)
        #expect(PortalPasswordDigest.matches(digest, stored: stored))
        #expect(PortalPasswordDigest.matches(digest.uppercased(), stored: stored))
        #expect(!PortalPasswordDigest.matches(stored, stored: stored), "a copy of the accounts signs in")
        #expect(!PortalPasswordDigest.matches(String(stored.split(separator: "$")[3]), stored: stored))
        #expect(!PortalPasswordDigest.matches("3" + digest.dropFirst(), stored: stored))
        #expect(!PortalPasswordDigest.matches("", stored: PortalPasswordDigest.stored(for: "", rounds: 10)))
    }

    @Test func whatIsKeptIsSaltedAndSaysHowItWasMade() {
        let first = PortalPasswordDigest.stored(for: digest), second = PortalPasswordDigest.stored(for: digest)
        #expect(first != second)
        #expect(first.hasPrefix("pbkdf2-sha256$600000$") && !first.contains(digest))
        #expect(PortalPasswordDigest.matches(digest, stored: first) && PortalPasswordDigest.matches(digest, stored: second))
    }

    /// The known answer of PBKDF2 with HMAC-SHA-256 for "password", "salt" and 4096 rounds.
    @Test func theDerivationIsTheStandardOne() {
        let known = "pbkdf2-sha256$4096$73616c74$c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a"
        #expect(PortalPasswordDigest.matches("password", stored: known))
    }

    @Test func aFormerValueIsConvertedWithoutThePassword() {
        #expect(PortalPasswordDigest.isFormer(digest) && !PortalPasswordDigest.isFormer(""))
        #expect(!PortalPasswordDigest.matches(digest, stored: digest), "a former value signs in as it is")
        let converted = PortalPasswordDigest.stored(for: digest, rounds: 10)
        #expect(!PortalPasswordDigest.isFormer(converted) && PortalPasswordDigest.matches(digest, stored: converted))
    }

    @Test(arguments: [nil, "", "pbkdf2-sha256$10$00", "pbkdf2-sha256$0$00$00", "pbkdf2-sha256$99999999999$00$00", "pbkdf2-sha256$10$zz$00", "pbkdf2-sha256$10$$"])
    func aDamagedValueMatchesNothing(_ stored: String?) {
        #expect(!PortalPasswordDigest.matches(digest, stored: stored))
    }
}
