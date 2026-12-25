//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import IsiXImaging
import Testing

/// The screen of the database window and those of the 2D viewers.
@Suite struct ScreenRolesTests {
    private let laptop = "laptop", external = "external", third = "third"
    private var both: [String] { [laptop, external] }

    private func roles(_ database: String? = nil, excluded: Set<String> = [], reserve: Bool = false) -> ScreenRoles {
        ScreenRoles(database: database, excluded: excluded, reservesDatabaseScreen: reserve)
    }

    // MARK: The two choices

    @Test func theDatabaseHasOneScreenAndLeavesTheViewersTheirs() {
        var roles = roles(laptop, excluded: [laptop])
        roles.chooseDatabase(external, connected: both, windowOn: laptop)
        #expect(roles.databaseScreen(connected: both, windowOn: laptop) == external)
        #expect(roles.viewerScreens(connected: both, windowOn: laptop) == [external])
        roles.chooseDatabase(laptop, connected: both, windowOn: external)
        #expect(roles.database == laptop)
        #expect(roles.viewerScreens(connected: both, windowOn: laptop) == [external])
    }

    @Test func theViewersUseOneOrSeveralScreensButNeverNone() {
        var roles = roles(external)
        #expect(roles.viewerScreens(connected: both, windowOn: external) == both)
        let cleared = roles.setViewers(false, on: laptop, connected: both, windowOn: external)
        #expect(cleared)
        #expect(roles.viewerScreens(connected: both, windowOn: external) == [external])
        #expect(!roles.mayExclude(external, connected: both, windowOn: external))
        let before = roles
        let clearedLast = roles.setViewers(false, on: external, connected: both, windowOn: external)
        #expect(!clearedLast)
        #expect(roles == before)
        let added = roles.setViewers(true, on: laptop, connected: both, windowOn: external)
        #expect(added)
        #expect(roles.viewerScreens(connected: both, windowOn: external) == both)
        #expect(roles.database == external)
    }

    @Test func aSingleScreenDoesBothWhateverWasChosen() {
        let roles = roles(external, excluded: [laptop], reserve: true)
        #expect(roles.databaseScreen(connected: [laptop], windowOn: laptop) == laptop)
        #expect(roles.viewerScreens(connected: [laptop], windowOn: laptop) == [laptop])
        #expect(!roles.mayExclude(laptop, connected: [laptop], windowOn: laptop))
    }

    // MARK: The database's screen last

    @Test func theDatabaseScreenGoesLastOnlyWhenTheViewersUseItAndAnother() {
        let shared = roles(external)
        #expect(shared.offersDatabaseScreenLast(connected: both, windowOn: external))
        #expect(shared.arrangementScreens(connected: both, windowOn: external, windows: 1, databaseLast: true) == [laptop])
        #expect(shared.arrangementScreens(connected: both, windowOn: external, windows: 2, databaseLast: true) == both)
        #expect(shared.arrangementScreens(connected: both, windowOn: external, windows: 1, databaseLast: false) == both)

        let apart = roles(external, excluded: [external])
        #expect(!apart.offersDatabaseScreenLast(connected: both, windowOn: external))
        #expect(apart.arrangementScreens(connected: both, windowOn: external, windows: 0, databaseLast: true) == [laptop])
        let alone = roles(external, excluded: [laptop])
        #expect(!alone.offersDatabaseScreenLast(connected: both, windowOn: external))
        #expect(alone.arrangementScreens(connected: both, windowOn: external, windows: 0, databaseLast: true) == [external])
    }

    // MARK: The choices of an earlier version

    @Test func theFirstLaunchTakesTheScreenOfTheSavedWindowAndTheReserve() {
        var reserved = roles(reserve: true)
        let before = reserved.viewerScreens(connected: both, windowOn: external)
        reserved.adopt(connected: both, windowOn: external)
        #expect(reserved == roles(external, excluded: [external]))
        #expect(reserved.viewerScreens(connected: both, windowOn: external) == before)

        // Without the reserve, or with the database's screen excluded by hand, nothing else changes.
        var open = roles()
        open.adopt(connected: both, windowOn: laptop)
        #expect(open == roles(laptop))
        var excluded = roles(excluded: [laptop], reserve: true)
        excluded.adopt(connected: both, windowOn: external)
        #expect(excluded == roles(external, excluded: [laptop]), "the reserve never took the last screen of the viewers")
    }

    @Test func theReserveWaitsForASecondScreen() {
        var roles = roles(reserve: true)
        roles.adopt(connected: [laptop], windowOn: laptop)
        #expect(roles.database == laptop)
        #expect(roles.reservesDatabaseScreen)
        roles.adopt(connected: both, windowOn: laptop)
        #expect(roles == ScreenRoles(database: laptop, excluded: [laptop], reservesDatabaseScreen: false))
    }

    @Test func aSavedWindowOnNoConnectedScreenLeavesTheChoiceOpen() {
        var roles = roles(reserve: true)
        roles.adopt(connected: [laptop], windowOn: nil)
        #expect(roles.database == nil)
        roles.adopt(connected: both, windowOn: external)
        #expect(roles == ScreenRoles(database: external, excluded: [external], reservesDatabaseScreen: false))
    }

    // MARK: Screens that go and come back

    @Test func theChoiceWaitsForItsScreen() {
        var roles = roles(external, excluded: [laptop])
        #expect(roles.databaseScreen(connected: [laptop], windowOn: laptop) == laptop)
        #expect(roles.viewerScreens(connected: [laptop], windowOn: laptop) == [laptop])
        // Moving the window meanwhile, or starting the app again, is no choice.
        roles.windowMoved(to: laptop, connected: [laptop])
        roles.windowMoved(to: third, connected: [laptop, third])
        roles.adopt(connected: [laptop], windowOn: laptop)
        #expect(roles.database == external)
        // The system lists the screens in another order when it comes back.
        #expect(roles.databaseScreen(connected: [external, laptop], windowOn: laptop) == external)
        #expect(roles.viewerScreens(connected: [external, laptop], windowOn: laptop) == [external])
    }

    @Test func theChoiceFollowsAWindowTheUserMoves() {
        var roles = roles(external, reserve: true)
        roles.windowMoved(to: laptop, connected: both)
        #expect(roles.database == laptop)
        #expect(roles.viewerScreens(connected: both, windowOn: laptop) == [laptop], "the viewers keep the screens they had")
    }

    // MARK: Frames

    @Test func aWindowIsOnTheScreenThatHoldsMostOfIt() {
        let frames = [CGRect(x: 0, y: 0, width: 1500, height: 900), CGRect(x: -2000, y: 100, width: 2000, height: 1200)]
        #expect(ScreenRoles.screen(holding: CGRect(x: -300, y: 200, width: 1000, height: 500), among: frames) == 0)
        #expect(ScreenRoles.screen(holding: CGRect(x: -900, y: 200, width: 1000, height: 500), among: frames) == 1)
        #expect(ScreenRoles.screen(holding: CGRect(x: 3000, y: 0, width: 1000, height: 500), among: frames) == nil)
        #expect(ScreenRoles.screen(holding: .zero, among: frames) == nil)
    }

    @Test func aFrameReturnsToItsPlaceOnAScreenThatMoved() {
        let window = CGRect(x: 1600, y: 150, width: 1000, height: 700)
        let kept = ScreenRoles.offset(of: window, in: CGRect(x: 1500, y: 50, width: 2000, height: 1200))
        #expect(ScreenRoles.frame(at: kept, in: CGRect(x: -2000, y: 0, width: 2000, height: 1200)) == CGRect(x: -1900, y: 100, width: 1000, height: 700))
    }
}

/// The database window while 2D viewers are open.
@Suite struct DatabaseWindowHidingTests {
    /// The rule, asked in the middle of an expectation.
    private final class Hiding {
        private var rule = DatabaseWindowHiding<Int>()
        var hidWindow: Bool { rule.hidWindow }

        func settle(viewers: Set<Int>, hides: Bool, window: DatabaseWindowHiding<Int>.Window) -> DatabaseWindowHiding<Int>.Step {
            rule.settle(viewers: viewers, hides: hides, window: window)
        }
    }

    @Test func theWindowIsHiddenOnceAndComesBackAfterTheLastViewer() {
        let hiding = Hiding()
        #expect(hiding.settle(viewers: [], hides: true, window: .shown) == .none)
        #expect(hiding.settle(viewers: [1], hides: true, window: .shown) == .hide)
        #expect(hiding.settle(viewers: [1], hides: true, window: .hidden) == .none)
        #expect(hiding.settle(viewers: [1, 2], hides: true, window: .hidden) == .none)
        #expect(hiding.settle(viewers: [2], hides: true, window: .hidden) == .none)
        // Another study took the place of the viewers: still hidden.
        #expect(hiding.settle(viewers: [3], hides: true, window: .hidden) == .none)
        #expect(hiding.settle(viewers: [], hides: true, window: .hidden) == .show)
        #expect(!hiding.hidWindow)
        #expect(hiding.settle(viewers: [4], hides: true, window: .shown) == .hide)
    }

    @Test func thePreferenceOffHidesNothingAndBringsTheWindowBack() {
        let hiding = Hiding()
        #expect(hiding.settle(viewers: [1], hides: false, window: .shown) == .none)
        #expect(hiding.settle(viewers: [1], hides: true, window: .shown) == .hide)
        #expect(hiding.settle(viewers: [1], hides: false, window: .hidden) == .show)
        #expect(hiding.settle(viewers: [], hides: false, window: .shown) == .none)
    }

    @Test(arguments: [DatabaseWindowHiding<Int>.Window.hidden, .miniaturized])
    func aWindowTheUserPutAwayStaysAway(_ window: DatabaseWindowHiding<Int>.Window) {
        let hiding = Hiding()
        #expect(hiding.settle(viewers: [1], hides: true, window: window) == .none)
        #expect(hiding.settle(viewers: [], hides: true, window: window) == .none)
    }

    @Test func aWindowTheUserCalledStaysForTheReading() {
        let hiding = Hiding()
        #expect(hiding.settle(viewers: [1], hides: true, window: .shown) == .hide)
        #expect(hiding.settle(viewers: [1], hides: true, window: .shown) == .none)
        #expect(!hiding.hidWindow)
        // One more viewer, then the first one closes: the same reading.
        #expect(hiding.settle(viewers: [1, 2], hides: true, window: .shown) == .none)
        #expect(hiding.settle(viewers: [2], hides: true, window: .shown) == .none)
        // Put away by the user afterwards, it is not brought back.
        #expect(hiding.settle(viewers: [2], hides: true, window: .miniaturized) == .none)
        #expect(hiding.settle(viewers: [], hides: true, window: .miniaturized) == .none)
    }

    @Test func anotherExamInPlaceOfTheFirstHidesTheWindowAgain() {
        let hiding = Hiding()
        _ = hiding.settle(viewers: [1, 2], hides: true, window: .shown)
        _ = hiding.settle(viewers: [1, 2], hides: true, window: .shown)
        #expect(hiding.settle(viewers: [3], hides: true, window: .shown) == .hide)
        #expect(hiding.settle(viewers: [], hides: true, window: .hidden) == .show)
    }

    @Test func aWindowWithAQuestionIsHiddenOnceItIsAnswered() {
        let hiding = Hiding()
        #expect(hiding.settle(viewers: [1], hides: true, window: .asking) == .none)
        #expect(hiding.settle(viewers: [1], hides: true, window: .shown) == .hide)
        // A question put on the hidden window brings it out, and it goes again.
        #expect(hiding.settle(viewers: [1], hides: true, window: .hidden) == .none)
        #expect(hiding.settle(viewers: [1], hides: true, window: .asking) == .none)
        #expect(hiding.settle(viewers: [1], hides: true, window: .shown) == .hide)
        #expect(hiding.settle(viewers: [], hides: true, window: .hidden) == .show)
        let full = Hiding()
        #expect(full.settle(viewers: [1], hides: true, window: .fullScreen) == .none)
        #expect(full.settle(viewers: [1], hides: true, window: .shown) == .none)
    }
}
