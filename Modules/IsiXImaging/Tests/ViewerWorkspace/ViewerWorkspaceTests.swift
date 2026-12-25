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
import Foundation
import Testing
@testable import IsiXImaging

@Suite struct ViewerWindowsStateTests {

    @Test func previewFitsMultipleScreensAndKeepsPartialSlots() {
        let box = CGRect(x: 4, y: 5, width: 300, height: 150)
        let frames = ViewerWindowsState.miniature(["-2000 -100 2000 1000", "0 -100 1000 1000"], in: box)
        #expect(frames == [CGRect(x: 4, y: 30, width: 200, height: 100), CGRect(x: 204, y: 30, width: 100, height: 100)])
        for missing: String? in [nil, "", "0 0 nan 10", "0 0 -1 1", "0 0 2 3 4"] {
            let fallback = ViewerWindowsState.miniature(["-2000 0 1000 500", missing, "10 10 20 20"], in: box)
            #expect(fallback.count == 3 && fallback.allSatisfy { box.contains($0) })
            #expect(fallback.first == CGRect(x: 4, y: 80, width: 150, height: 75))
        }
        #expect(ViewerWindowsState.miniature([], in: box).isEmpty)
    }

    static func entry(_ name: String) -> NSDictionary {
        NSDictionary(dictionary: ["name": name, "window position": "0 0 10 10", "screen": "{{0, 0}, {10, 10}}",
                                  "screenIndex": 0, "LastWindowsTilingRowsColumns": "11", "index": 3])
    }

    @Test func wholeLayoutOfOnePatient() {
        let state = [Self.entry("a"), Self.entry("b")]
        let own = ViewerWindowsState.entries(of: state, patients: ["Ãlvaro", "ÁLVARO"], patientUID: "álvaro")
        #expect(own.count == 2)
        #expect(own[0] === state[0] && own[1] === state[1])
    }

    @Test func partOfALayoutLosesTheLayoutKeys() throws {
        let state = [Self.entry("a"), Self.entry("b"), Self.entry("c")]
        let own = ViewerWindowsState.entries(of: state, patients: ["P1", "P2", "P1"], patientUID: "p1")
        #expect(own.map { $0["name"] as? String } == ["a", "c"])
        for entry in own {
            #expect(entry["index"] as? Int == 3)
            for key in ViewerWindowsState.layoutKeys { #expect(entry[key] == nil) }
        }
        #expect(state[0]["screen"] != nil)
    }

    @Test func missingPatientIsEmpty() {
        let own = ViewerWindowsState.entries(of: [Self.entry("a")], patients: [""], patientUID: nil)
        #expect(own.count == 1)
        #expect(ViewerWindowsState.entries(of: [Self.entry("a")], patients: ["X"], patientUID: nil).isEmpty)
        #expect(ViewerWindowsState.entries(of: [Self.entry("a")], patients: [], patientUID: "X").isEmpty)
    }

    @Test func aLayoutSavedAsTheViewersCloseReplacesOnlyWhatItMay() {
        func replaces(_ reason: ViewerWindowsState.SaveReason, automaticSave: Bool, isProtected: Bool) -> Bool {
            ViewerWindowsState.replacesLayout(savedFor: reason, automaticSave: automaticSave, isProtected: isProtected)
        }
        #expect(replaces(.automatic, automaticSave: true, isProtected: false))
        // The layout opened in part stays whole.
        #expect(!replaces(.automatic, automaticSave: true, isProtected: true))
        // Without the preference no layout is replaced by closing.
        #expect(!replaces(.automatic, automaticSave: false, isProtected: false))
        #expect(!replaces(.automatic, automaticSave: false, isProtected: true))
        // Save Workspace State always saves.
        for automaticSave in [true, false] {
            for isProtected in [true, false] {
                #expect(replaces(.requested, automaticSave: automaticSave, isProtected: isProtected))
            }
        }
    }

    @Test func seriesOfTheFrames() {
        #expect(ViewerWindowsState.seriesInstanceUID(of: []) == nil)
        #expect(ViewerWindowsState.seriesInstanceUID(of: ["1.2", "1.2"]) == "1.2")
        #expect(ViewerWindowsState.seriesInstanceUID(of: ["1.2", "1.3", "1.2"]) == "1.2\\**\\1.3\\**\\1.2")
    }

    @Test func windowPosition() {
        #expect(ViewerWindowsState.windowPosition(CGRect(x: 1.5, y: -2, width: 300, height: 200.25)) == "1.500000 -2.000000 300.000000 200.250000")
    }

    /// The zoom that a window fitted to its image needs: the framing is kept
    /// when the zoom follows the window once.
    @Test func zoomAndPanFollowTheWindowOnce() throws {
        let laptop = CGRect(x: 0, y: 30, width: 1440, height: 800), external = CGRect(x: 0, y: 0, width: 2560, height: 1340)
        for (from, to) in [(laptop, external), (external, laptop), (CGRect(x: 120, y: 0, width: 1392, height: 900), CGRect(x: 0, y: 0, width: 1512, height: 900))] {
            for columns in [1, 2] {
                let width = from.width / CGFloat(columns)
                for column in 0..<columns {
                    let window = CGRect(x: from.minX + CGFloat(column) * width, y: from.minY, width: width, height: from.height)
                    let position = ViewerWindowsState.windowPosition(window)
                    let frame = try #require(ViewerWindowsState.restoredFrame(position: position, screen: NSStringFromRect(from), usable: to))
                    #expect(ViewerWindowsState.fits(frame, in: to))
                    #expect(abs(frame.width - to.width / CGFloat(columns)) < 0.01 && abs(frame.height - to.height) < 0.01)
                    let factor = ViewerWindowsState.presentationFactor(position: position, size: frame.size)
                    let once = Float((to.width * to.height / (from.width * from.height)).squareRoot())
                    #expect(abs(factor / once - 1) < 0.0001)
                    // Taking the larger ratio of the screens twice, as was done, frames another part.
                    let larger = Float(max(to.width / from.width, to.height / from.height))
                    if from == laptop { #expect(larger * larger / once > 1.8) }
                }
            }
        }
    }

    @Test func theSameScreenGivesTheLayoutBack() {
        let usable = CGRect(x: 120, y: 33, width: 1392, height: 867)
        for window in [usable, CGRect(x: 120, y: 33, width: 696, height: 867), CGRect(x: 816, y: 33, width: 696, height: 434)] {
            let position = ViewerWindowsState.windowPosition(window)
            #expect(ViewerWindowsState.restoredFrame(position: position, screen: NSStringFromRect(usable), usable: usable) == window)
            #expect(ViewerWindowsState.presentationFactor(position: position, size: window.size) == 1)
        }
    }

    @Test func aWindowOutByLessThanAPointFits() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 949)
        #expect(ViewerWindowsState.fits(CGRect(x: -0.4, y: 0, width: 1512.8, height: 949.6), in: screen))
        #expect(!ViewerWindowsState.fits(CGRect(x: 0, y: 0, width: 1514, height: 949), in: screen))
        #expect(!ViewerWindowsState.fits(CGRect(x: -2, y: 0, width: 700, height: 949), in: screen))
    }

    @Test func anEntryWithoutAFrameKeepsItsZoom() {
        #expect(ViewerWindowsState.restoredFrame(position: nil, screen: "{{0, 0}, {10, 10}}", usable: CGRect(x: 0, y: 0, width: 20, height: 20)) == nil)
        #expect(ViewerWindowsState.restoredFrame(position: "0 0 10 10", screen: nil, usable: CGRect(x: 0, y: 0, width: 20, height: 20)) == nil)
        #expect(ViewerWindowsState.presentationFactor(position: nil, size: CGSize(width: 300, height: 200)) == 1)
    }

    @Test func onlyUpperScreenSelected() {
        let main = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let upper = CGRect(x: -96, y: main.maxY, width: 1920, height: 1080)
        let screens = [main, upper]
        let lowerViewer = ["screenIndex": 0]
        let upperViewer = ["screenIndex": 1]

        #expect(ViewerWindowsState.restorationScreens(for: [lowerViewer], screens: screens, viewerScreens: [upper]) == nil)
        #expect(ViewerWindowsState.restorationScreens(for: [upperViewer], screens: screens, viewerScreens: [upper]) == [upper])
        #expect(ViewerWindowsState.restorationScreens(for: [upperViewer, lowerViewer], screens: screens, viewerScreens: [upper]) == nil)
    }

    @Test func screenIndicesUseSystemOrderEvenWhenTilingOrderDiffers() {
        let viewers = [["screenIndex": 1], ["screenIndex": 0], ["screenIndex": 1]]
        let destinations = ViewerWindowsState.restorationScreens(for: viewers, screens: ["main", "external"],
                                                                 viewerScreens: ["external", "main"])
        #expect(destinations == ["external", "main", "external"])
    }

    @Test func disconnectedScreenAndLegacyLayout() {
        let screens = ["main"]
        let disconnected = [["screenIndex": 1]]
        #expect(ViewerWindowsState.restorationScreens(for: disconnected, screens: screens, viewerScreens: screens) == nil)
        #expect(ViewerWindowsState.restorationScreens(for: [["screenIndex": UInt.max]], screens: screens, viewerScreens: screens) == nil)
        #expect(ViewerWindowsState.restorationScreens(for: [[:]], screens: screens, viewerScreens: screens) == screens)
    }
}

@Suite struct ViewerWindowFrameTests {

    @Test func roundedAndAnimatedWhenLarge() {
        let change = ViewerWindowFrame.change(from: CGRect(x: 0, y: 0, width: 100, height: 100),
                                              to: CGRect(x: 10.4, y: 0.5, width: 200.6, height: 99.5), animate: true)
        #expect(change.frame == CGRect(x: 10, y: 1, width: 201, height: 100))
        #expect(!change.identical && change.animate)
    }

    @Test func smallMovesAreNotAnimated() {
        let change = ViewerWindowFrame.change(from: CGRect(x: 0, y: 0, width: 100, height: 100),
                                              to: CGRect(x: 4, y: 0, width: 100, height: 100), animate: true)
        #expect(!change.identical && !change.animate)
        let same = ViewerWindowFrame.change(from: CGRect(x: 0.6, y: 0, width: 100, height: 100),
                                            to: CGRect(x: 0.4, y: 0, width: 100, height: 100), animate: true)
        #expect(same.identical && !same.animate && same.frame.origin.x == 0)
    }

    @Test func zoomButton() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let first = ViewerWindowFrame.standardFrame(current: CGRect(x: 0, y: 0, width: 400, height: 300), screen: screen, standard: .zero)
        #expect(first.frame == screen && first.standard == CGRect(x: 0, y: 0, width: 400, height: 300))
        let back = ViewerWindowFrame.standardFrame(current: CGRect(x: 0, y: 0, width: 985, height: 790), screen: screen, standard: first.standard)
        #expect(back.frame == first.standard && back.standard == first.standard)
    }

    @Test func tilingMenu() {
        #expect(ViewerWindowFrame.tiling(tag: 23, screens: 2) == (2, 6))
        #expect(ViewerWindowFrame.tiling(tag: 11, screens: 1) == (1, 1))
    }
}
