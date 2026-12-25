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
import Foundation
import IsiXImaging

/// The detached toolbar panel of a 2D viewer goes with its viewer, by one way.
@Suite struct DetachedToolbarPanelPlacementTests {

    typealias Placement = DetachedToolbarPanelPlacement

    @Test func titlesCanCollapseWithoutCoveringAnAttachedToolbar() {
        #expect(Placement.canExtendImage(compact: true, attachedToolbarVisible: false, fullscreen: false))
        #expect(!Placement.canExtendImage(compact: true, attachedToolbarVisible: true, fullscreen: false))
        #expect(!Placement.canExtendImage(compact: true, attachedToolbarVisible: false, fullscreen: true))
        #expect(!Placement.canExtendImage(compact: false, attachedToolbarVisible: false, fullscreen: false))
    }

    @Test func topWindowsReclaimOnlyThePanelStrip() {
        let shown = CGRect(x: -1600, y: 40, width: 1600, height: 860)
        let hidden = CGRect(x: -1600, y: 40, width: 1600, height: 934)
        let top = CGRect(x: -1600, y: 470, width: 800, height: 430)
        let expanded = Placement.adjusting(top, from: shown, to: hidden)
        #expect(expanded.maxY == 974)
        #expect(Placement.adjusting(expanded, from: hidden, to: shown) == top)
        let lower = top.offsetBy(dx: 0, dy: -430)
        #expect(Placement.adjusting(lower, from: shown, to: hidden) == lower)
        #expect(Placement.adjusting(top, from: shown, to: .zero) == top)
    }

    @Test func eachScreenReservesItsOwnVisiblePartOfThePanel() {
        #expect(Placement.hiddenHeight(screenTop: 1282, visibleTop: 1252, panelHeight: 104) == 30)
        #expect(Placement.hiddenHeight(screenTop: -10, visibleTop: -32, panelHeight: 104) == 22)
        #expect(Placement.hiddenHeight(screenTop: 1080, visibleTop: 1080, panelHeight: 104) == 0)
        #expect(Placement.hiddenHeight(screenTop: 1080, visibleTop: 0, panelHeight: 104) == 0)
    }

    @Test func repeatedTogglesKeepEveryTileOnItsOwnDisplay() {
        let main = CGRect(x: 119, y: 0, width: 1254, height: 900)
        let above = CGRect(x: -220, y: 1008, width: 2160, height: 1170)
        for (shown, strip) in [(main, CGFloat(74)), (above, CGFloat(82))] {
            let hidden = CGRect(x: shown.minX, y: shown.minY, width: shown.width, height: shown.height + strip)
            for (columns, rows) in [(2, 2), (6, 3)] {
                let width = shown.width / CGFloat(columns)
                let height = shown.height / CGFloat(rows)
                for row in 0..<rows {
                    for column in 0..<columns {
                        let tile = CGRect(x: shown.minX + CGFloat(column) * width,
                                          y: shown.minY + CGFloat(row) * height, width: width, height: height)
                        var current = tile
                        for _ in 0..<3 {
                            let bigger = Placement.adjusting(current, from: shown, to: hidden)
                            #expect(bigger.minY == tile.minY)
                            #expect(bigger.height == tile.height + (row == rows - 1 ? strip : 0))
                            current = Placement.adjusting(bigger, from: hidden, to: shown)
                            #expect(current == tile)
                        }
                    }
                }
            }
        }
    }

    /// A viewer on screen, on a screen, on the desktop in view, unless told otherwise.
    func step(viewerVisible: Bool = true, viewerInView: Bool = true, viewerHasScreen: Bool = true,
              panelVisible: Bool, panelInView: Bool = true, panelOnViewerScreen: Bool = true) -> Placement.Step {
        Placement.step(viewerVisible: viewerVisible, viewerOnActiveSpace: viewerInView, viewerHasScreen: viewerHasScreen,
                       panelVisible: panelVisible, panelOnActiveSpace: panelInView, panelOnViewerScreen: panelOnViewerScreen)
    }

    @Test func aPanelOutOfTheScreenComesInWithItsViewer() {
        #expect(step(panelVisible: false, panelInView: false) == .orderIn)
        // Where a panel that is out was last does not matter: it is given its frame before it comes in.
        #expect(step(panelVisible: false, panelInView: false, panelOnViewerScreen: false) == .orderIn)
        #expect(step(panelVisible: false, panelInView: true, panelOnViewerScreen: false) == .orderIn)
    }

    @Test func aPanelInPlaceIsOrderedAboveItsViewerAgain() {
        #expect(step(panelVisible: true) == .orderIn)
    }

    @Test func aPanelLeftOnAnotherDesktopComesBackToItsViewers() {
        #expect(step(panelVisible: true, panelInView: false) == .takeOutThenOrderIn)
    }

    /// The viewer was tiled or dragged to another display with its panel showing.
    @Test func aPanelShowingOnAnotherDisplayIsTakenOutBeforeItMoves() {
        #expect(step(panelVisible: true, panelOnViewerScreen: false) == .takeOutThenOrderIn)
        #expect(step(panelVisible: true, panelInView: false, panelOnViewerScreen: false) == .takeOutThenOrderIn)
    }

    @Test func noPanelForAViewerThatIsNotOnScreen() {
        #expect(step(viewerVisible: false, panelVisible: false, panelInView: false) == .leaveAsItIs)
        #expect(step(viewerVisible: false, panelVisible: true, panelOnViewerScreen: false) == .leaveAsItIs)
    }

    @Test func aViewerOnADesktopOutOfViewKeepsItsPanelAsItIs() {
        // It does not bring its panel to the desktop in view,
        #expect(step(viewerInView: false, panelVisible: false, panelInView: false) == .leaveAsItIs)
        // nor is the panel beside it taken out.
        #expect(step(viewerInView: false, panelVisible: true, panelInView: false) == .leaveAsItIs)
    }

    @Test func aViewerOnNoScreenHasNoPlaceForItsPanel() {
        #expect(step(viewerHasScreen: false, panelVisible: false, panelInView: false, panelOnViewerScreen: false) == .leaveAsItIs)
        #expect(step(viewerHasScreen: false, panelVisible: true, panelOnViewerScreen: false) == .leaveAsItIs)
    }

    /// Every combination: a panel comes on screen only for a viewer that is on
    /// screen, on a screen and in view, and only a panel that shows is taken out.
    @Test func thePanelNeverComesInWithoutItsViewer() {
        let both = [false, true]
        for viewerVisible in both { for viewerInView in both { for viewerHasScreen in both {
            for panelVisible in both { for panelInView in both { for panelOnViewerScreen in both {
                let found = step(viewerVisible: viewerVisible, viewerInView: viewerInView, viewerHasScreen: viewerHasScreen,
                                 panelVisible: panelVisible, panelInView: panelInView, panelOnViewerScreen: panelOnViewerScreen)
                if !(viewerVisible && viewerInView && viewerHasScreen) {
                    #expect(found == .leaveAsItIs)
                } else {
                    #expect(found != .leaveAsItIs)
                    #expect((found == .takeOutThenOrderIn) == (panelVisible && !(panelInView && panelOnViewerScreen)))
                }
            } } }
        } } }
    }

    @Test func withoutAScreenThePanelKeepsItsFrame() {
        for panelVisible in [false, true] {
            for panelOnViewerScreen in [false, true] {
                #expect(Placement.framing(viewerHasScreen: false, panelVisible: panelVisible,
                                          panelOnViewerScreen: panelOnViewerScreen) == .keepFrame)
            }
        }
    }

    @Test func aPanelOutOfTheScreenIsFramedWhereverItWas() {
        #expect(Placement.framing(viewerHasScreen: true, panelVisible: false, panelOnViewerScreen: false) == .setFrame)
        #expect(Placement.framing(viewerHasScreen: true, panelVisible: false, panelOnViewerScreen: true) == .setFrame)
    }

    @Test func aPanelShowingIsFramedOnlyOnItsOwnDisplay() {
        // The toolbar's items changed, the area of the screen changed: same display.
        #expect(Placement.framing(viewerHasScreen: true, panelVisible: true, panelOnViewerScreen: true) == .setFrame)
        // Its viewer is on another display: out, and in again only by the way a panel is asked on screen.
        #expect(Placement.framing(viewerHasScreen: true, panelVisible: true, panelOnViewerScreen: false) == .takeOut)
    }
}
