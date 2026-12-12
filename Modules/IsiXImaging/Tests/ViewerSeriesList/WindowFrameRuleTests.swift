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
@testable import IsiXImaging

@Suite struct WindowFrameRuleTests {
    typealias Presence = WindowFrameRule.Presence
    typealias Frame = WindowFrameRule.Frame

    private let onScreen = Presence(isVisible: true, isMiniaturized: false, isOnActiveSpace: true)

    private func day(_ offset: Int, hour: Int = 10) -> Date {
        var components = DateComponents()
        (components.year, components.month, components.day, components.hour) = (2026, 3, 10 + offset, hour)
        return Calendar(identifier: .gregorian).date(from: components)!
    }

    /// A window opened with `opening` that now shows `shown`.
    private func studies(opening: StudyReference?, shown: StudyReference?) -> WindowStudies {
        var studies = WindowStudies()
        studies.show(opening)
        studies.show(shown)
        return studies
    }

    private var recent: StudyReference { StudyReference(uid: "1.2.2", date: day(0)) }
    private var older: StudyReference { StudyReference(uid: "1.2.1", date: day(-30)) }
    private var newer: StudyReference { StudyReference(uid: "1.2.3", date: day(30)) }

    // MARK: The windows on screen

    @Test func aWindowIsOnScreenWhenTheUserSeesItAmongTheOthers() {
        #expect(WindowFrameRule.isOnScreen(onScreen))
        // Ordered out, in the Dock, on another Space, closing, or the full screen one.
        #expect(!WindowFrameRule.isOnScreen(Presence(isVisible: false, isMiniaturized: false, isOnActiveSpace: true)))
        #expect(!WindowFrameRule.isOnScreen(Presence(isVisible: true, isMiniaturized: true, isOnActiveSpace: true)))
        #expect(!WindowFrameRule.isOnScreen(Presence(isVisible: true, isMiniaturized: false, isOnActiveSpace: false)))
        #expect(!WindowFrameRule.isOnScreen(Presence(isVisible: true, isMiniaturized: false, isOnActiveSpace: true, isClosing: true)))
        #expect(!WindowFrameRule.isOnScreen(Presence(isVisible: true, isMiniaturized: false, isOnActiveSpace: true, isFullScreen: true)))
    }

    @Test func onlyTheWindowsOnScreenAreCounted() {
        let miniaturized = Presence(isVisible: false, isMiniaturized: true, isOnActiveSpace: true)
        let elsewhere = Presence(isVisible: true, isMiniaturized: false, isOnActiveSpace: false)
        let closing = Presence(isVisible: true, isMiniaturized: false, isOnActiveSpace: true, isClosing: true)
        let fullScreen = Presence(isVisible: true, isMiniaturized: false, isOnActiveSpace: true, isFullScreen: true)
        #expect(!WindowFrameRule.severalOnScreen([]))
        #expect(!WindowFrameRule.severalOnScreen([onScreen]))
        #expect(WindowFrameRule.severalOnScreen([onScreen, onScreen]))
        // A second window in the Dock, on another Space, closing or full screen: one window.
        for other in [miniaturized, elsewhere, closing, fullScreen] {
            #expect(!WindowFrameRule.severalOnScreen([onScreen, other]))
            #expect(!WindowFrameRule.severalOnScreen([other, onScreen]))
            #expect(WindowFrameRule.severalOnScreen([onScreen, other, onScreen]))
        }
        #expect(!WindowFrameRule.severalOnScreen([miniaturized, elsewhere, closing, fullScreen]))
    }

    @Test func theWindowsAreAskedNoFurtherThanTheSecondOnScreen() {
        var asked = 0
        let windows = (0..<5).lazy.map { _ -> Presence in
            asked += 1
            return self.onScreen
        }
        #expect(WindowFrameRule.severalOnScreen(windows))
        #expect(asked == 2)
    }

    // MARK: The study a window was opened with

    @Test func theFirstStudyShownIsTheOneTheWindowWasOpenedWith() {
        var studies = WindowStudies()
        #expect(studies.opening == nil && studies.shown == nil && !studies.showsAnotherStudy)
        studies.show(recent)
        #expect(studies.opening == recent && studies.shown == recent && !studies.showsAnotherStudy)
        // Another series of the same study, from the window's own list.
        studies.show(recent)
        #expect(studies.opening == recent && !studies.showsAnotherStudy)
        // A series of another study, from the window's own list.
        studies.show(older)
        #expect(studies.opening == recent && studies.shown == older && studies.showsAnotherStudy)
        // Back to the study it was opened with.
        studies.show(recent)
        #expect(studies.opening == recent && !studies.showsAnotherStudy)
    }

    @Test func anOpeningAskedForMakesTheStudyShownTheOpeningOne() {
        var studies = WindowStudies()
        studies.show(recent)
        studies.show(older)
        #expect(studies.showsAnotherStudy)
        studies.reopen()
        #expect(studies.opening == older && studies.shown == older && !studies.showsAnotherStudy)
        // A window that shows nothing keeps what it was opened with.
        studies.show(nil)
        studies.reopen()
        #expect(studies.opening == older && !studies.showsAnotherStudy)
        // Nothing opened yet: nothing to make the opening one.
        var empty = WindowStudies()
        empty.reopen()
        #expect(empty.opening == nil)
        empty.show(nil)
        empty.show(newer)
        #expect(empty.opening == newer)
    }

    @Test func aStudyIsOlderByItsDay() {
        #expect(studies(opening: recent, shown: older).shownIsOlder())
        #expect(!studies(opening: recent, shown: newer).shownIsOlder())
        #expect(!studies(opening: recent, shown: recent).shownIsOlder())
        // The same day, hours apart: neither is older.
        let morning = StudyReference(uid: "1.2.4", date: day(0, hour: 7))
        #expect(!studies(opening: recent, shown: morning).shownIsOlder())
        // A study without a date is older than none, and none is older than it.
        let undated = StudyReference(uid: "1.2.5", date: nil)
        #expect(!studies(opening: recent, shown: undated).shownIsOlder())
        #expect(!studies(opening: undated, shown: older).shownIsOlder())
    }

    // MARK: The frame

    @Test func oneWindowOnScreenWithTheStudyItWasOpenedWithHasNoFrame() {
        for active in [true, false] {
            for study in [SeriesIdentity.Study.current, .previous] {
                #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: active, study: study,
                                              studies: studies(opening: recent, shown: recent), coloursLoneWindow: false) == Frame.none)
            }
        }
        // A window that shows nothing yet.
        for colours in [true, false] {
            #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .current, studies: WindowStudies(),
                                          coloursLoneWindow: colours) == Frame.none)
            #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .current,
                                          studies: studies(opening: recent, shown: recent), coloursLoneWindow: colours) == Frame.none)
        }
    }

    @Test func oneWindowOnScreenWithAnotherStudyHasTheFrameOfThatStudy() {
        for colours in [true, false] {
            // An older study than the one it was opened with: the previous study's colour.
            #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .current,
                                          studies: studies(opening: recent, shown: older), coloursLoneWindow: colours) == .study(.previous))
            // A more recent one, or one of the same day: the current study's colour.
            #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .current,
                                          studies: studies(opening: recent, shown: newer), coloursLoneWindow: colours) == .study(.current))
            #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .current,
                                          studies: studies(opening: recent, shown: StudyReference(uid: "1.2.4", date: day(0, hour: 7))),
                                          coloursLoneWindow: colours) == .study(.current))
            // The other views of the window, as beside any active view.
            #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: false, study: .current,
                                          studies: studies(opening: recent, shown: older), coloursLoneWindow: colours) == .neutral)
            // Back to the study it was opened with, or opened again with the other: none.
            var back = studies(opening: recent, shown: older)
            back.show(recent)
            #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .current, studies: back,
                                          coloursLoneWindow: colours) == Frame.none)
            var reopened = studies(opening: recent, shown: older)
            reopened.reopen()
            #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .current, studies: reopened,
                                          coloursLoneWindow: colours) == Frame.none)
        }
    }

    /// A window alone on screen whose mark says previous, and nothing else:
    /// the study it was opened with, or another that is not older than it.
    @Test func oneWindowOnScreenMarkedPreviousHasThatFrameUnlessTheUserTurnedItOff() {
        // Turned off by the user: no frame on the study it was opened with, and the frame of a window that
        // shows another study stays in the colour of the current one.
        #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .previous,
                                      studies: studies(opening: older, shown: older), coloursLoneWindow: false) == Frame.none)
        #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .previous,
                                      studies: studies(opening: recent, shown: newer), coloursLoneWindow: false) == .study(.current))
        // As the application is installed: the previous study's colour on the active view, the neutral one
        // on the others.
        #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .previous,
                                      studies: studies(opening: older, shown: older), coloursLoneWindow: true) == .study(.previous))
        #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: false, study: .previous,
                                      studies: studies(opening: older, shown: older), coloursLoneWindow: true) == .neutral)
        #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .previous,
                                      studies: studies(opening: recent, shown: newer), coloursLoneWindow: true) == .study(.previous))
        // A window that shows nothing yet has a mark of its own all the same.
        #expect(WindowFrameRule.frame(severalOnScreen: false, isActive: true, study: .previous, studies: WindowStudies(),
                                      coloursLoneWindow: true) == .study(.previous))
    }

    @Test func severalWindowsOnScreenTellTheActiveOne() {
        for colours in [true, false] {
            for studies in [studies(opening: recent, shown: recent), studies(opening: recent, shown: older), WindowStudies()] {
                #expect(WindowFrameRule.frame(severalOnScreen: true, isActive: true, study: .current, studies: studies,
                                              coloursLoneWindow: colours) == .study(.current))
                #expect(WindowFrameRule.frame(severalOnScreen: true, isActive: true, study: .previous, studies: studies,
                                              coloursLoneWindow: colours) == .study(.previous))
                #expect(WindowFrameRule.frame(severalOnScreen: true, isActive: false, study: .previous, studies: studies,
                                              coloursLoneWindow: colours) == .neutral)
            }
        }
    }

    // MARK: The study of a window

    @Test func besideOtherWindowsTheColoursAreThoseOfTheMark() {
        for colours in [true, false] {
            for marked in [SeriesIdentity.Study.current, .previous] {
                for shown in [recent, older, newer] {
                    #expect(WindowFrameRule.study(severalOnScreen: true, marked: marked, studies: studies(opening: recent, shown: shown),
                                                  coloursLoneWindow: colours) == marked)
                }
                #expect(WindowFrameRule.study(severalOnScreen: true, marked: marked, studies: WindowStudies(), coloursLoneWindow: colours) == marked)
            }
        }
    }

    @Test func aWindowAloneHasTheColoursOfItsMarkUnlessTheUserTurnedThemOff() {
        for window in [studies(opening: recent, shown: recent), studies(opening: recent, shown: newer), WindowStudies()] {
            // Turned off by the user: the current study's colours, whatever the mark.
            #expect(WindowFrameRule.study(severalOnScreen: false, marked: .previous, studies: window, coloursLoneWindow: false) == .current)
            #expect(WindowFrameRule.study(severalOnScreen: false, marked: .current, studies: window, coloursLoneWindow: false) == .current)
            // As installed: the mark's.
            #expect(WindowFrameRule.study(severalOnScreen: false, marked: .previous, studies: window, coloursLoneWindow: true) == .previous)
            #expect(WindowFrameRule.study(severalOnScreen: false, marked: .current, studies: window, coloursLoneWindow: true) == .current)
        }
    }

    @Test func aWindowAloneWithAnOlderStudyThanItWasOpenedWithHasTheColoursOfAPreviousOne() {
        for colours in [true, false] {
            // The newest study opened, then a series of the older one taken from the window's list: the
            // study the window was opened with says previous, whatever the mark and the user's choice.
            for marked in [SeriesIdentity.Study.current, .previous] {
                #expect(WindowFrameRule.study(severalOnScreen: false, marked: marked, studies: studies(opening: recent, shown: older),
                                              coloursLoneWindow: colours) == .previous)
            }
            #expect(WindowFrameRule.study(severalOnScreen: false, marked: .current, studies: studies(opening: recent, shown: newer),
                                          coloursLoneWindow: colours) == .current)
            // Back to the study it was opened with: the current one again.
            var back = studies(opening: recent, shown: older)
            back.show(recent)
            #expect(WindowFrameRule.study(severalOnScreen: false, marked: .current, studies: back, coloursLoneWindow: colours) == .current)
        }
    }

    @Test func previousIsSaidByTheMarkAndByAWindowAloneWithAnOlderStudyThanItWasOpenedWith() {
        // The mark says it, beside other windows or alone, whatever the colours the window is given.
        for several in [true, false] {
            for window in [studies(opening: recent, shown: recent), studies(opening: recent, shown: newer), studies(opening: recent, shown: older),
                           WindowStudies()] {
                #expect(WindowFrameRule.showsPreviousStudy(severalOnScreen: several, marked: .previous, studies: window))
            }
            #expect(!WindowFrameRule.showsPreviousStudy(severalOnScreen: several, marked: .current, studies: studies(opening: recent, shown: recent)))
            #expect(!WindowFrameRule.showsPreviousStudy(severalOnScreen: several, marked: .current, studies: studies(opening: recent, shown: newer)))
            #expect(!WindowFrameRule.showsPreviousStudy(severalOnScreen: several, marked: .current, studies: WindowStudies()))
        }
        // Alone, with a mark that compares nothing: the study the window was opened with does.
        #expect(WindowFrameRule.showsPreviousStudy(severalOnScreen: false, marked: .current, studies: studies(opening: recent, shown: older)))
        // Beside other windows the mark compares them.
        #expect(!WindowFrameRule.showsPreviousStudy(severalOnScreen: true, marked: .current, studies: studies(opening: recent, shown: older)))
    }

    /// The frame of the active view, the fill of the series shown and the
    /// colour behind its number all ask `study`: wherever a frame is drawn in
    /// the colour of a study, it is the study the others have. And a window
    /// never has the colours of a previous exam without "Previous" on it.
    @Test func theFrameHasTheColourOfTheStudyTheOtherMarksHave() {
        let undated = StudyReference(uid: "1.2.5", date: nil)
        let sameDay = StudyReference(uid: "1.2.4", date: day(0, hour: 7))
        var windows = [WindowStudies(), studies(opening: recent, shown: recent)]
        for opening in [recent, older, newer, undated] {
            for shown in [recent, older, newer, undated, sameDay] {
                windows.append(studies(opening: opening, shown: shown))
            }
        }
        for several in [true, false] {
            for colours in [true, false] {
                for marked in [SeriesIdentity.Study.current, .previous] {
                    for window in windows {
                        let study = WindowFrameRule.study(severalOnScreen: several, marked: marked, studies: window, coloursLoneWindow: colours)
                        let said = WindowFrameRule.showsPreviousStudy(severalOnScreen: several, marked: marked, studies: window)
                        let context: Comment = "several \(several), colours \(colours), marked \(marked), \(window)"
                        switch WindowFrameRule.frame(severalOnScreen: several, isActive: true, study: marked, studies: window, coloursLoneWindow: colours) {
                        case .study(let framed):
                            #expect(framed == study, context)
                        case .none:
                            // No frame: one window with the study it was opened with, in the current study's colours.
                            #expect(!several && !window.showsAnotherStudy && study == .current, context)
                        case .neutral:
                            Issue.record("the active view has the neutral frame")
                        }
                        if study == .previous { #expect(said, context) }
                        // Beside other windows, and alone unless the user turned the colours off there, the
                        // colours and "Previous" say the same.
                        if several || colours { #expect((study == .previous) == said, context) }
                        // The study does not change with what it is asked for a second time: a mark read
                        // through the rule and handed to it again names the same study.
                        #expect(WindowFrameRule.study(severalOnScreen: several, marked: study, studies: window, coloursLoneWindow: colours) == study)
                    }
                }
            }
        }
    }

    @Test func aSecondWindowInTheDockLeavesTheFirstAsIfAlone() {
        let miniaturized = Presence(isVisible: false, isMiniaturized: true, isOnActiveSpace: true)
        let several = WindowFrameRule.severalOnScreen([onScreen, miniaturized])
        #expect(WindowFrameRule.frame(severalOnScreen: several, isActive: true, study: .current,
                                      studies: studies(opening: recent, shown: recent), coloursLoneWindow: false) == Frame.none)
        #expect(WindowFrameRule.frame(severalOnScreen: several, isActive: true, study: .current,
                                      studies: studies(opening: recent, shown: older), coloursLoneWindow: false) == .study(.previous))
        // The window in the Dock has a newer study of the patient: the mark of the first says previous, and
        // alone on screen it has that frame unless the user turned it off.
        #expect(WindowFrameRule.frame(severalOnScreen: several, isActive: true, study: .previous,
                                      studies: studies(opening: recent, shown: recent), coloursLoneWindow: false) == Frame.none)
        #expect(WindowFrameRule.frame(severalOnScreen: several, isActive: true, study: .previous,
                                      studies: studies(opening: recent, shown: recent), coloursLoneWindow: true) == .study(.previous))
        // Out of the Dock again: the active window is told, as before.
        #expect(WindowFrameRule.frame(severalOnScreen: WindowFrameRule.severalOnScreen([onScreen, onScreen]), isActive: true, study: .current,
                                      studies: studies(opening: recent, shown: recent), coloursLoneWindow: false) == .study(.current))
    }

    @Test func whetherTheViewIsActiveIsAskedOnlyWhereAFrameIsDrawn() {
        var asked = 0
        func active() -> Bool {
            asked += 1
            return true
        }
        _ = WindowFrameRule.frame(severalOnScreen: false, isActive: active(), study: .current, studies: studies(opening: recent, shown: recent),
                                  coloursLoneWindow: false)
        _ = WindowFrameRule.frame(severalOnScreen: false, isActive: active(), study: .previous, studies: studies(opening: recent, shown: recent),
                                  coloursLoneWindow: false)
        #expect(asked == 0)
        _ = WindowFrameRule.frame(severalOnScreen: false, isActive: active(), study: .current, studies: studies(opening: recent, shown: older),
                                  coloursLoneWindow: false)
        _ = WindowFrameRule.frame(severalOnScreen: true, isActive: active(), study: .current, studies: studies(opening: recent, shown: recent),
                                  coloursLoneWindow: false)
        _ = WindowFrameRule.frame(severalOnScreen: false, isActive: active(), study: .previous, studies: studies(opening: recent, shown: recent),
                                  coloursLoneWindow: true)
        #expect(asked == 3)
    }

    // MARK: Widths

    @Test func theActiveFrameIsThinAndTheAnnotationsKeepClearOfIt() {
        #expect(WindowFrameRule.width(active: true) == 3)
        #expect(WindowFrameRule.width(active: false) == 2)
        #expect(WindowFrameRule.annotationReserve == 5)
        #expect(WindowFrameRule.annotationReserve >= WindowFrameRule.activeWidth + 2)
    }
}
