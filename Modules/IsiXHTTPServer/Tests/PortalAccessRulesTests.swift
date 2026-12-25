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
import Synchronization
import Testing
@testable import IsiXHTTPServer

/// What the portal gives without a sign-in, which bodies it reads, and how
/// often a password may be asked for.
struct PortalAccessRulesTests {

    @Test func theLoginPageAndWhatItNeedsArePublic() {
        for path in ["/", "/index", "/index.html", "/favicon.ico", "/password_forgotten", "/testdbalive", "/wado",
                     "/sha1-min.js", "/functions.js", "/style.css", "/style+iOS.css", "/slider/slider.css",
                     "/images/logo.png", "/weasis/weasis-launcher.jar"] {
            #expect(PortalPublicPaths.contains(path), "\(path)")
        }
    }

    @Test func pagesOfDataAreNotPublicWhateverTheirPathLooksLike() {
        for path in ["/main", "/studyList", "/studyList.json", "/study", "/series", "/series.json", "/series.pdf", "/thumbnail",
                     "/account", "/admin/", "/admin/user", "/movie.mp4", "/weasis.xml", "/logs", "/keyroisimages",
                     // The router knows these by how they begin or end.
                     "/report", "/report.js", "/report.css", "/image.jpg", "/image.js", "/image.css",
                     "/imageAsScreenCapture.png", "/imageAsScreenCapture.js",
                     "/a.zip", "/a.osirixzip", "/images/a.zip", "/images/a.osirixzip", "/images/weasis.jnlp",
                     "/weasis.jnlp", "/wado.zip", "/password_forgotten.zip", "/password_forgotten.osirixzip",
                     "/wadoweasis.jnlp", "/wadox", "/password_forgottenx", "/favicon.icox",
                     // A query is no part of a path; one left on it exempts nothing by its end.
                     "/study?xid=1", ""] {
            #expect(!PortalPublicPaths.contains(path), "\(path)")
        }
    }

    @Test func thePortalForWADOAloneAnswersNothingElseAndReadsNoBody() {
        #expect(PortalWADOOnlyRules.refusal(path: "/wado") == nil)
        #expect(PortalWADOOnlyRules.bodyRefusal(path: "/wado") == 405)
        for path in ["/", "/main", "/studyList", "/studyList.json", "/albums.json", "/series.json", "/image.jpg", "/a.zip", "/report", "/thumbnail",
                     "/weasis.xml", "/weasis/weasis-launcher.jar", "/wado.zip", "/wadox", "/wado/", "/WADO", "", nil] as [String?] {
            #expect(PortalWADOOnlyRules.refusal(path: path) == 404, "\(path ?? "nil")")
            #expect(PortalWADOOnlyRules.bodyRefusal(path: path) == 404, "\(path ?? "nil")")
        }
    }

    @Test func aFormIsReadFromAnyoneAndAnUploadOnlyFromWhoMaySendIt() {
        let form = HTTPServerLimits.portalFormBody, upload = HTTPServerLimits.portalUploadBody
        for length in [0, 1, form] {
            #expect(PortalBodyRules.refusal(length: length) { Issue.record("the sender of a form is not looked up"); return .unknown } == nil)
        }
        #expect(PortalBodyRules.refusal(length: form + 1) { .unknown } == 401)
        #expect(PortalBodyRules.refusal(length: form + 1) { .forbidden } == 403)
        #expect(PortalBodyRules.refusal(length: form + 1) { .allowed } == nil)
        #expect(PortalBodyRules.refusal(length: upload) { .allowed } == nil)
        #expect(PortalBodyRules.refusal(length: upload + 1) { .allowed } == 413)
        #expect(PortalBodyRules.refusal(length: .max) { .unknown } == 401)
    }

    @Test func anAccountMayDoWhatItWasGivenAndNothingElse() {
        #expect(PortalPermissions(account: .init(), adminsDelete: true) == permissions())
        #expect(PortalPermissions(account: account { $0.downloadZIP = true }, adminsDelete: true) == permissions(archives: true))
        #expect(PortalPermissions(account: account { $0.downloadReport = true }, adminsDelete: true) == permissions(reports: true))
        #expect(PortalPermissions(account: account { $0.canSeeAlbums = true }, adminsDelete: true) == permissions(albums: true))
        #expect(PortalPermissions(account: account { $0.sendDICOMtoSelfIP = true }, adminsDelete: true) == permissions(sends: true))
        #expect(PortalPermissions(account: account { ($0.sendDICOMtoSelfIP, $0.sendDICOMtoAnyNodes) = (true, true) }, adminsDelete: true)
            == permissions(sends: true, nodes: true))
        #expect(PortalPermissions(account: account { $0.sendDICOMtoAnyNodes = true }, adminsDelete: true) == permissions(),
                "the switch of the nodes is off with that of the own computer, whatever it kept")
    }

    @Test func onlyAnAdministratorDeletesAndOnlyWithThePreference() {
        #expect(PortalPermissions(account: account { $0.isAdmin = true }, adminsDelete: true) == permissions(deletes: true))
        #expect(PortalPermissions(account: account { $0.isAdmin = true }, adminsDelete: false) == permissions())
    }

    @Test func aPortalWithoutSignInAsksForNoPermissionAndDeletesNothing() {
        #expect(PortalPermissions(account: nil, adminsDelete: true)
            == permissions(archives: true, reports: true, sends: true, nodes: true, albums: true))
    }

    private func account(_ change: (inout PortalPermissions.Account) -> Void) -> PortalPermissions.Account {
        var account = PortalPermissions.Account()
        change(&account)
        return account
    }

    private func permissions(archives: Bool = false, reports: Bool = false, sends: Bool = false, nodes: Bool = false,
                             albums: Bool = false, deletes: Bool = false) -> PortalPermissions {
        PortalPermissions(downloadsArchives: archives, readsReports: reports, sendsImages: sends, sendsToNodes: nodes,
                          seesAlbums: albums, deletesImages: deletes)
    }

    private final class Clock: Sendable {
        private let date = Mutex(Date(timeIntervalSinceReferenceDate: 1_000_000))
        func now() -> Date { date.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { date.withLock { $0 += seconds } }
    }

    @Test func attemptsAreCountedByKeyWithinThePeriod() {
        let clock = Clock()
        let limiter = PortalAttemptLimiter(limit: 2, period: 60, now: { clock.now() })
        #expect(limiter.admits("a"))
        clock.advance(30)
        #expect(limiter.admits("a"))
        #expect(!limiter.admits("a"))
        #expect(limiter.admits("b"), "one key does not spend the attempts of another")
        // A refused attempt does not push the end of the wait away.
        clock.advance(29)
        #expect(!limiter.admits("a"))
        clock.advance(1)
        #expect(limiter.admits("a"), "the first attempt is out of the period")
        #expect(!limiter.admits("a"))
    }

    @Test func theKeysCountedAreBoundedAndAClockSetBackLocksNoOneOut() {
        let clock = Clock()
        let limiter = PortalAttemptLimiter(limit: 2, period: 60, keys: 2, now: { clock.now() })
        #expect(limiter.admits("a") && limiter.admits("b"))
        #expect(!limiter.admits("c"), "a third key waits")
        #expect(limiter.admits("a"), "a key already counted keeps its attempts")
        clock.advance(60)
        #expect(limiter.admits("c"))
        #expect(limiter.admits("c") && !limiter.admits("c"))
        clock.advance(-3600)
        #expect(limiter.admits("c"))
    }

    @Test func wrongPasswordsRefuseAnAccountAtTheAddressTheyCameFromUntilThePeriodEnds() {
        let clock = Clock()
        let signIns = PortalSignInLimiter(perAccount: 3, perAddress: 100, period: 60, now: { clock.now() })
        #expect(!signIns.countFailure(account: "Ana", address: "10.0.0.1"))
        #expect(!signIns.countFailure(account: "ana", address: "10.0.0.1"))
        #expect(!signIns.refuses(account: "Ana", address: "10.0.0.1"))
        #expect(signIns.countFailure(account: "\u{00C1}NA", address: "10.0.0.1"), "the accounts are found whatever the case and the accents")
        #expect(signIns.refuses(account: "ana", address: "10.0.0.1"))
        #expect(!signIns.refuses(account: "Ana", address: "10.0.0.2"), "nobody locks an account out from another address")
        #expect(!signIns.refuses(account: "Bruno", address: "10.0.0.1"))
        clock.advance(59)
        #expect(signIns.refuses(account: "Ana", address: "10.0.0.1"))
        clock.advance(1)
        #expect(!signIns.refuses(account: "Ana", address: "10.0.0.1"), "the right password signs in again")
    }

    @Test func anAddressThatTriesManyAccountsIsRefusedToAllOfThem() {
        let signIns = PortalSignInLimiter(perAccount: 3, perAddress: 5, period: 60)
        for index in 0..<4 { #expect(!signIns.countFailure(account: "user \(index)", address: "10.0.0.1")) }
        #expect(signIns.countFailure(account: "user 4", address: "10.0.0.1"))
        #expect(signIns.refuses(account: "never tried", address: "10.0.0.1"))
        #expect(!signIns.refuses(account: "user 0", address: "10.0.0.2"))
    }
}
