//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
@testable import IsiXHTTPServer

/// When the settings ask before the web portal shows its studies to everyone.
struct PortalExposureTests {
    private func portal(on: Bool, signIn: Bool, secondFactor: Bool = false) -> PortalExposure {
        PortalExposure(isOn: on, requiresSignIn: signIn, requiresSecondFactor: secondFactor)
    }

    @Test func eitherSwitchThatOpensThePortalToEveryoneIsConfirmed() {
        #expect(portal(on: false, signIn: false).needsConfirmation(toBecome: portal(on: true, signIn: false)), "switched on without a login")
        #expect(portal(on: true, signIn: true).needsConfirmation(toBecome: portal(on: true, signIn: false)), "the login switched off while on")
        #expect(portal(on: true, signIn: false, secondFactor: true).needsConfirmation(toBecome: portal(on: true, signIn: false)),
                "the two-step sign-in was the only one asked for")
    }

    @Test func nothingElseIsConfirmed() {
        #expect(!portal(on: false, signIn: true).needsConfirmation(toBecome: portal(on: true, signIn: true)))
        #expect(!portal(on: false, signIn: true).needsConfirmation(toBecome: portal(on: false, signIn: false)), "nobody reaches a portal that is off")
        #expect(!portal(on: true, signIn: false).needsConfirmation(toBecome: portal(on: false, signIn: false)))
        #expect(!portal(on: true, signIn: false).needsConfirmation(toBecome: portal(on: true, signIn: true)))
        #expect(!portal(on: false, signIn: false, secondFactor: true).needsConfirmation(toBecome: portal(on: true, signIn: false, secondFactor: true)))
        // A portal that is open already, as when the application starts, stays as it is.
        #expect(!portal(on: true, signIn: false).needsConfirmation(toBecome: portal(on: true, signIn: false)))
    }

    @Test func aPortalIsOpenToEveryoneOnlyWhileItIsOnAndAsksForNoAccount() {
        #expect(portal(on: true, signIn: false).isOpenToEveryone)
        for closed in [portal(on: false, signIn: false), portal(on: true, signIn: true), portal(on: true, signIn: false, secondFactor: true)] {
            #expect(!closed.isOpenToEveryone)
        }
    }
}
