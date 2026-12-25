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

@Suite struct ViewerTilingLayoutTests {

    typealias Layout = ViewerTilingLayout

    static let wide = Layout.Screen(visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                                    gridRect: CGRect(x: 0, y: 0, width: 1920, height: 1000),
                                    rowRect: CGRect(x: 0, y: 0, width: 1920, height: 1055))
    static let right = Layout.Screen(visibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                                     gridRect: CGRect(x: 1920, y: 0, width: 1920, height: 1000),
                                     rowRect: CGRect(x: 1920, y: 0, width: 1920, height: 1055))

    static func options(rows: Int32 = 0, columns: Int32 = 0, hangingProtocol: Bool = false, keepStudies: Bool = false,
                        byDate: Bool = false, bySeriesList: Bool = false, protocolOrdersSeries: Bool = false) -> Layout.Options {
        Layout.Options(rows: rows, columns: columns, hasHangingProtocol: hangingProtocol, keepsStudiesOnSameScreen: keepStudies,
                       stretchesWindows: true, ordersByStudyDate: byDate, reversesStudyDateOrder: false,
                       ordersBySeriesList: bySeriesList, protocolOrdersSeries: protocolOrdersSeries)
    }

    /// A visible viewer whose window sits at `x`, `y` on the first screen;
    /// `series` is the place of its series in the series list.
    static func viewer(_ x: CGFloat, _ y: CGFloat, screen: Int = 0, study: String? = "1.2.3", date: Date? = nil,
                       series: Int? = nil, visible: Bool = true, key: Bool = false) -> Layout.Viewer {
        Layout.Viewer(frame: CGRect(x: x, y: y, width: 400, height: 300), isVisible: visible, isKey: key,
                      orderedScreenIndex: screen, screenVisibleOriginY: 0, tilingScreenIndex: screen,
                      studyInstanceUID: study, studyDate: date, seriesListPlace: series)
    }

    @Test func screensFromLowestLeftmost() {
        let frames = [CGRect(x: 0, y: 0, width: 1512, height: 944), CGRect(x: 1512, y: 0, width: 2560, height: 1415),
                      CGRect(x: -1920, y: 0, width: 1920, height: 1080)]
        #expect(Layout.orderedScreens(visibleFrames: frames) == [2, 0, 1])
        // A frame the comparison never picks keeps its place after the others.
        let far = [CGRect(x: 2_000_000, y: 0, width: 10, height: 10), CGRect(x: 0, y: 0, width: 10, height: 10),
                   CGRect(x: CGFloat.nan, y: CGFloat.nan, width: 1, height: 1)]
        #expect(Layout.orderedScreens(visibleFrames: far) == [1, 0, 2])
        #expect(Layout.orderedScreens(visibleFrames: []) == [])
    }

    @Test func fourViewersMakeTwoRowsInReadingOrder() {
        var layout = Layout()
        // Given bottom-right first: the order is by row from the top, then by centre.
        let viewers = [Self.viewer(900, 0), Self.viewer(0, 600), Self.viewer(0, 0), Self.viewer(900, 600)]
        let result = layout.arrange(viewers, on: [Self.wide], request: nil, options: Self.options())
        #expect(result.order == [1, 3, 2, 0])
        #expect(result.placements == [
            .init(viewer: 1, frame: CGRect(x: 0, y: 500, width: 960, height: 500)),
            .init(viewer: 3, frame: CGRect(x: 960, y: 500, width: 960, height: 500)),
            .init(viewer: 2, frame: CGRect(x: 0, y: 0, width: 960, height: 500)),
            .init(viewer: 0, frame: CGRect(x: 960, y: 0, width: 960, height: 500)),
        ])
        #expect(layout.lastRows == 2 && layout.lastColumns == 2 && layout.lastCount == 4)
        #expect(layout.lastRowsColumns(viewerScreens: 1) == "22")
    }

    @Test func threeViewersMakeOneRow() {
        var layout = Layout()
        let viewers = [Self.viewer(0, 600), Self.viewer(900, 600), Self.viewer(0, 0)]
        let result = layout.arrange(viewers, on: [Self.wide], request: nil, options: Self.options())
        // A wide screen grows columns before rows: one row of three, in the row area.
        #expect(result.placements.map(\.frame) == [
            CGRect(x: 0, y: 0, width: 640, height: 1055), CGRect(x: 640, y: 0, width: 640, height: 1055),
            CGRect(x: 1280, y: 0, width: 640, height: 1055),
        ])
        #expect(result.placements.map(\.viewer) == [0, 1, 2])
        #expect(layout.lastRows == 1 && layout.lastColumns == 3)
    }

    @Test func fiveViewersStretchTheLastRow() {
        var layout = Layout()
        let viewers = (0..<5).map { Self.viewer(CGFloat($0 % 3) * 600, $0 < 3 ? 600 : 0) }
        let result = layout.arrange(viewers, on: [Self.wide], request: nil, options: Self.options())
        // Three columns, two rows: the last window of the top row grows down
        // into the cell the bottom row leaves empty.
        #expect(result.placements.map(\.frame) == [
            CGRect(x: 0, y: 500, width: 640, height: 500), CGRect(x: 640, y: 500, width: 640, height: 500),
            CGRect(x: 1280, y: 0, width: 640, height: 1000),
            CGRect(x: 0, y: 0, width: 640, height: 500), CGRect(x: 640, y: 0, width: 640, height: 500),
        ])
    }

    @Test func oneViewerPerScreenTakesTheRowArea() {
        var layout = Layout()
        let viewers = [Self.viewer(2000, 0, screen: 1), Self.viewer(0, 0)]
        let result = layout.arrange(viewers, on: [Self.wide, Self.right], request: nil, options: Self.options())
        #expect(result.placements == [.init(viewer: 1, frame: Self.wide.rowRect), .init(viewer: 0, frame: Self.right.rowRect)])
        #expect(layout.lastRows == 1 && layout.lastColumns == 2)
        #expect(layout.lastRowsColumns(viewerScreens: 2) == "11")
    }

    @Test func fixedRowsFromTheMenu() {
        var layout = Layout()
        let viewers = [Self.viewer(0, 0), Self.viewer(500, 0), Self.viewer(1000, 0)]
        let result = layout.arrange(viewers, on: [Self.wide], request: Layout.Request(rows: 1), options: Self.options())
        // One row: three columns of the row area.
        #expect(result.placements.map(\.frame) == [
            CGRect(x: 0, y: 0, width: 640, height: 1055), CGRect(x: 640, y: 0, width: 640, height: 1055),
            CGRect(x: 1280, y: 0, width: 640, height: 1055),
        ])
    }

    @Test func tiledWindowsShareRoundedColumnEdges() {
        for (x, width, count) in [(23, 1801, 2), (119, 1257, 2), (-1824, 1801, 2), (-1801, 1801, 3), (0, 1801, 6)] {
            var layout = Layout()
            let row = CGRect(x: x, y: 1117, width: width, height: 968)
            let screen = Layout.Screen(visibleFrame: row, gridRect: row, rowRect: row)
            let viewers = (0..<count).map { Self.viewer(CGFloat($0 * 300), 1117) }
            let result = layout.arrange(viewers, on: [screen], request: Layout.Request(rows: 1), options: Self.options())
            let frames = result.placements.map(\.windowFrame)
            #expect(frames.count == count)
            #expect(frames.first?.minX == row.minX)
            #expect(frames.last?.maxX == row.maxX)
            for (left, right) in zip(frames, frames.dropFirst()) {
                #expect(left.maxX == right.minX)
                #expect(abs(left.width - right.width) <= 1)
            }
            for frame in frames {
                #expect(frame == frame.integral)
                #expect(row.contains(frame))
            }
        }
    }

    @Test func hangingProtocolGrid() {
        var layout = Layout()
        let viewers = (0..<6).map { Self.viewer(CGFloat($0 % 3) * 600, $0 < 3 ? 600 : 0) }
        let options = Self.options(rows: 2, columns: 3, hangingProtocol: true)
        let result = layout.arrange(viewers, on: [Self.wide], request: nil, options: options)
        #expect(result.placements.count == 6)
        #expect(result.placements[0].frame == CGRect(x: 0, y: 500, width: 640, height: 500))
        #expect(result.placements[5].frame == CGRect(x: 1280, y: 0, width: 640, height: 500))
        #expect(layout.lastRows == 2 && layout.lastColumns == 3)
        // Without the protocol the same viewers make a grid of the screen's shape.
        var plain = Layout()
        _ = plain.arrange(viewers, on: [Self.wide], request: nil, options: Self.options(rows: 2, columns: 3))
        #expect(plain.lastRows == 2 && plain.lastColumns == 3)
        // A protocol for more viewers than are open falls back to the default.
        var fewer = Layout()
        _ = fewer.arrange(Array(viewers.prefix(2)), on: [Self.wide], request: nil, options: options)
        #expect(fewer.lastRows == 1 && fewer.lastColumns == 2)
    }

    /// `count` screens side by side, of the size of a landscape or a portrait monitor.
    static func screens(_ count: Int, portrait: Bool) -> [Layout.Screen] {
        let size = portrait ? CGSize(width: 1200, height: 1600) : CGSize(width: 1920, height: 1080)
        return (0..<count).map { index in
            let area = CGRect(origin: CGPoint(x: size.width * CGFloat(index), y: 0), size: size)
            return Layout.Screen(visibleFrame: area, gridRect: area, rowRect: area)
        }
    }

    /// The rows and columns of windows on each screen, which none of them
    /// leaves and where no two of them overlap.
    static func gridOfEachScreen(_ placements: [Layout.Placement], _ screens: [Layout.Screen]) -> [[Int]] {
        for (index, placement) in placements.enumerated() {
            let frame = placement.frame.insetBy(dx: 1, dy: 1)
            #expect(screens.contains { $0.visibleFrame.contains(frame) })
            #expect(!placements[(index + 1)...].contains { $0.frame.insetBy(dx: 1, dy: 1).intersects(frame) })
        }
        return screens.map { screen in
            let frames = placements.map(\.frame).filter { screen.visibleFrame.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            return [Set(frames.map(\.minY)).count, Set(frames.map(\.minX)).count, frames.count]
        }
    }

    @Test(arguments: [2, 3], [false, true])
    func aFullHangingProtocolShowsItsGridOnEachScreen(count: Int, portrait: Bool) {
        let screens = Self.screens(count, portrait: portrait)
        for rows in 1...4 {
            for columns in 1...4 {
                let viewers = (0..<rows * columns * count).map { Self.viewer(CGFloat($0) * 10, 0) }
                let expected = Array(repeating: [rows, columns, rows * columns], count: count)
                // The protocol shown, and the one a sender asks for.
                var shown = Layout(), asked = Layout()
                let options = Self.options(rows: Int32(rows), columns: Int32(columns), hangingProtocol: true)
                let request = Layout.Request(protocolRows: Int32(rows), protocolColumns: Int32(columns))
                #expect(Self.gridOfEachScreen(shown.arrange(viewers, on: screens, request: nil, options: options).placements, screens) == expected)
                #expect(Self.gridOfEachScreen(asked.arrange(viewers, on: screens, request: request, options: Self.options()).placements, screens)
                        == expected)
            }
        }
    }

    @Test func aHangingProtocolNotFullSharesTheScreens() {
        func viewersOfEachScreen(_ viewerCount: Int, rows: Int32, columns: Int32, screens count: Int) -> [Int] {
            var layout = Layout()
            let screens = Self.screens(count, portrait: false)
            let result = layout.arrange((0..<viewerCount).map { Self.viewer(CGFloat($0) * 10, 0) }, on: screens, request: nil,
                                        options: Self.options(rows: rows, columns: columns, hangingProtocol: true))
            #expect(result.placements.count == viewerCount)
            return Self.gridOfEachScreen(result.placements, screens).map { $0[2] }
        }
        #expect(viewersOfEachScreen(5, rows: 1, columns: 3, screens: 2) == [3, 2])
        #expect(viewersOfEachScreen(5, rows: 1, columns: 4, screens: 3) == [2, 2, 1])
        #expect(viewersOfEachScreen(9, rows: 2, columns: 4, screens: 2) == [5, 4])
        #expect(viewersOfEachScreen(13, rows: 2, columns: 4, screens: 3) == [5, 4, 4])
        // More viewers than the protocol holds: the grid grows.
        #expect(viewersOfEachScreen(9, rows: 1, columns: 4, screens: 2) == [5, 4])

        // The studies on their screens: one fills the protocol's row, the other has one viewer.
        var layout = Layout()
        let screens = Self.screens(2, portrait: false)
        let viewers = (0..<5).map { Self.viewer(CGFloat($0) * 10, 0, study: $0 < 4 ? "A" : "B") }
        let result = layout.arrange(viewers, on: screens, request: nil,
                                    options: Self.options(rows: 1, columns: 4, hangingProtocol: true, keepStudies: true))
        #expect(Self.gridOfEachScreen(result.placements, screens) == [[1, 4, 4], [1, 1, 1]])
    }

    @Test(arguments: 1...6)
    func noWindowCoversAnotherOrLeavesItsScreen(count: Int) {
        let screens = Self.screens(count, portrait: false)
        for viewerCount in 1...16 {
            var layout = Layout()
            let result = layout.arrange((0..<viewerCount).map { Self.viewer(CGFloat($0) * 10, 0) }, on: screens, request: nil,
                                        options: Self.options())
            #expect(result.placements.count == viewerCount)
            let grids = Self.gridOfEachScreen(result.placements, screens)
            guard layout.lastRows == 1, viewerCount > count else { continue }
            // One row: the screens differ by one window at most, and each is filled.
            let windows = grids.map { $0[2] }
            #expect(windows == windows.sorted(by: >) && windows[0] - windows[count - 1] <= 1)
            for (screen, windowCount) in zip(screens, windows) {
                let widths = result.placements.map(\.frame).filter { screen.visibleFrame.contains(CGPoint(x: $0.midX, y: $0.midY)) }.map(\.width)
                #expect(widths.count == windowCount && abs(widths.reduce(0, +) - screen.rowRect.width) < 0.001)
            }
        }
    }

    @Test func theLastViewerTakesTheSizeOfItsOwnScreen() {
        let areas = [CGRect(x: 0, y: 0, width: 1920, height: 1055), CGRect(x: 1920, y: 0, width: 2560, height: 1415),
                     CGRect(x: 4480, y: 100, width: 1512, height: 945)]
        let screens = areas.map { Layout.Screen(visibleFrame: $0, gridRect: $0, rowRect: $0) }
        var layout = Layout()
        let result = layout.arrange((0..<4).map { Self.viewer(CGFloat($0) * 10, 0) }, on: screens, request: nil, options: Self.options())
        #expect(result.placements.map(\.frame) == [CGRect(x: 0, y: 0, width: 960, height: 1055), CGRect(x: 960, y: 0, width: 960, height: 1055),
                                                   areas[1], areas[2]])
    }

    @Test func moreColumnsThanViewersStillUseBothScreens() {
        var layout = Layout()
        let viewers = (0..<3).map { Self.viewer(CGFloat($0) * 10, 0) }
        let result = layout.arrange(viewers, on: [Self.wide, Self.right], request: Layout.Request(columns: 5), options: Self.options())
        #expect(result.placements.map(\.frame) == [CGRect(x: 0, y: 0, width: 960, height: 1055), CGRect(x: 960, y: 0, width: 960, height: 1055),
                                                   Self.right.rowRect])
    }

    @Test func anAddedViewerTakesTheNewColumn() {
        var layout = Layout()
        _ = layout.arrange([Self.viewer(0, 0), Self.viewer(960, 0)], on: [Self.wide], request: nil, options: Self.options())
        #expect(layout.lastColumns == 2 && layout.lastCount == 2)
        // A third viewer, hidden: it goes in the place of the new column, not last.
        let viewers = [Self.viewer(0, 0), Self.viewer(960, 0), Self.viewer(0, 0, visible: false)]
        let result = layout.arrange(viewers, on: [Self.wide], request: nil, options: Self.options())
        #expect(result.keyViewer == 2)
        #expect(result.order == [0, 1, 2])
        var three = Layout()
        _ = three.arrange([Self.viewer(0, 0), Self.viewer(600, 0), Self.viewer(1200, 0)], on: [Self.wide], request: nil,
                          options: Self.options())
        // Four viewers where three had three columns: the fourth goes at place 3 of a 2 × 2 grid already.
        let four = three.arrange([Self.viewer(0, 0), Self.viewer(600, 0), Self.viewer(1200, 0), Self.viewer(0, 0, visible: false)],
                                 on: [Self.wide], request: nil, options: Self.options())
        #expect(four.order == [0, 1, 2, 3])
        #expect(three.lastColumns == 2)
    }

    @Test func hiddenViewerOnTheOtherScreen() {
        var layout = Layout()
        // Two visible viewers on the first screen, a hidden one: one row over two screens.
        let viewers = [Self.viewer(0, 0), Self.viewer(960, 0), Self.viewer(0, 0, visible: false)]
        let result = layout.arrange(viewers, on: [Self.wide, Self.right], request: nil, options: Self.options())
        // The second place is on the first screen, the third on the second: the
        // hidden viewer is put where a viewer of another screen would go.
        #expect(result.placements.map(\.viewer) == [0, 1, 2])
        #expect(result.hidden.isEmpty)
        #expect(result.keyViewer == 2)
    }

    @Test func latestStudyFirst() {
        var layout = Layout()
        let old = Date(timeIntervalSinceReferenceDate: 0), new = Date(timeIntervalSinceReferenceDate: 1000)
        let viewers = [Self.viewer(0, 0, date: old), Self.viewer(960, 0, date: new), Self.viewer(0, 0, date: nil, visible: false)]
        let result = layout.arrange(viewers, on: [Self.wide], request: nil, options: Self.options(byDate: true))
        #expect(result.order == [1, 0, 2])
        #expect(result.hidden.isEmpty)
        // Equal dates keep their order.
        #expect(Layout.mergeSorted([3, 1, 2, 0]) { _, _ in .orderedSame } == [3, 1, 2, 0])
        #expect(Layout.compare(nil, old) == .orderedSame && Layout.compare(old, nil) == .orderedSame)
        #expect(Layout.compare(old, new) == .orderedAscending)
    }

    @Test func studiesStayOnTheirScreen() {
        var layout = Layout()
        let viewers = [Self.viewer(0, 0, study: "A"), Self.viewer(500, 0, study: "B"), Self.viewer(1000, 0, study: "A")]
        let result = layout.arrange(viewers, on: [Self.wide, Self.right], request: nil, options: Self.options(keepStudies: true))
        // Study A (viewers 0 and 2) on the first screen, B on the second.
        #expect(result.placements.map(\.viewer) == [0, 2, 1])
        #expect(result.placements[0].frame.minX < 1920 && result.placements[1].frame.minX < 1920)
        #expect(result.placements[2].frame.minX >= 1920)
        // A viewer without a study is a study of its own.
        #expect(!Layout.sameStudy(nil, nil) && Layout.sameStudy("A", "A") && !Layout.sameStudy("A", "B"))
    }

    @Test func aSeriesOpenedLaterEntersWhereTheSeriesListHasIt() {
        var layout = Layout()
        // The second and third series of the list are shown; the first one is opened after them.
        let viewers = [Self.viewer(0, 0, series: 1), Self.viewer(960, 0, series: 2), Self.viewer(0, 0, series: 0, visible: false)]
        let result = layout.arrange(viewers, on: [Self.wide], request: nil, options: Self.options(bySeriesList: true))
        #expect(result.order == [2, 0, 1])
        #expect(result.placements.map(\.viewer) == [2, 0, 1])
        // It takes the leftmost place of the row, and is still the key viewer.
        #expect(result.placements[0].frame == CGRect(x: 0, y: 0, width: 640, height: 1055))
        #expect(result.keyViewer == 2)
        #expect(result.hidden.isEmpty)
    }

    @Test func aFifthSeriesEntersAtTheTopLeftOfTheGrid() {
        let four = [Self.viewer(0, 600, series: 1), Self.viewer(900, 600, series: 2), Self.viewer(0, 0, series: 3),
                    Self.viewer(900, 0, series: 4)]
        let five = four + [Self.viewer(0, 0, series: 0, visible: false)]

        var layout = Layout()
        _ = layout.arrange(four, on: [Self.wide], request: nil, options: Self.options(bySeriesList: true))
        #expect(layout.lastColumns == 2 && layout.lastCount == 4)
        let result = layout.arrange(five, on: [Self.wide], request: nil, options: Self.options(bySeriesList: true))
        // Three columns where there were two: the order of the list holds, and
        // no viewer is taken out of it for the new column.
        #expect(layout.lastRows == 2 && layout.lastColumns == 3)
        #expect(result.order == [4, 0, 1, 2, 3])
        #expect(result.placements.first == .init(viewer: 4, frame: CGRect(x: 0, y: 500, width: 640, height: 500)))

        // Without the option the added viewer goes where the new column starts.
        var opened = Layout()
        _ = opened.arrange(four, on: [Self.wide], request: nil, options: Self.options())
        #expect(opened.arrange(five, on: [Self.wide], request: nil, options: Self.options()).order == [0, 1, 4, 2, 3])
    }

    @Test func studiesKeepTheirOrderAroundTheSeriesList() {
        let old = Date(timeIntervalSinceReferenceDate: 0), new = Date(timeIntervalSinceReferenceDate: 1000)
        // The prior study, then the current one, whose first series is opened last.
        let dated = [Self.viewer(0, 0, study: "A", date: old, series: 0), Self.viewer(960, 0, study: "B", date: new, series: 1),
                     Self.viewer(0, 0, study: "B", date: new, series: 0, visible: false)]
        var layout = Layout()
        let result = layout.arrange(dated, on: [Self.wide], request: nil, options: Self.options(byDate: true, bySeriesList: true))
        // The latest study first, its series in the order of the list; the prior study after it.
        #expect(result.order == [2, 1, 0])

        // Without the order by date, the viewers of a study exchange the places
        // they had, and the other study's viewer stays between them.
        let mixed = [Self.viewer(0, 0, study: "A", series: 1), Self.viewer(600, 0, study: "B", series: 0),
                     Self.viewer(1200, 0, study: "A", series: 0)]
        var other = Layout()
        #expect(other.arrange(mixed, on: [Self.wide], request: nil, options: Self.options(bySeriesList: true)).order == [2, 1, 0])
        // The same place in two studies orders nothing between them.
        #expect(Layout.orderedBySeriesList([0, 1], [Self.viewer(0, 0, study: "A", series: 1), Self.viewer(0, 0, study: "B", series: 0)])
                == [0, 1])
    }

    @Test func theSeriesListOrdersNothingWhenTheOptionIsOff() {
        let listed = [Self.viewer(0, 0, series: 1), Self.viewer(960, 0, series: 2), Self.viewer(0, 0, series: 0, visible: false)]
        let plain = [Self.viewer(0, 0), Self.viewer(960, 0), Self.viewer(0, 0, visible: false)]
        var first = Layout(), second = Layout()
        let result = first.arrange(listed, on: [Self.wide], request: nil, options: Self.options())
        // The order the windows were opened in, as without the places of the series.
        #expect(result.order == [0, 1, 2])
        #expect(result == second.arrange(plain, on: [Self.wide], request: nil, options: Self.options()))
        #expect(first == second)
        #expect(!Self.options().followsSeriesList && Self.options(bySeriesList: true).followsSeriesList)
    }

    @Test func theHangingProtocolsOrderPrevailsOverTheSeriesList() {
        var layout = Layout()
        let viewers = [Self.viewer(0, 0, series: 1), Self.viewer(960, 0, series: 2), Self.viewer(0, 0, series: 0, visible: false)]
        let options = Self.options(rows: 1, columns: 3, hangingProtocol: true, bySeriesList: true, protocolOrdersSeries: true)
        #expect(!options.followsSeriesList)
        // The order the protocol opened its series in.
        #expect(layout.arrange(viewers, on: [Self.wide], request: nil, options: options).order == [0, 1, 2])
        // A protocol that names no series leaves the order to the list.
        var free = Layout()
        let unordered = Self.options(rows: 1, columns: 3, hangingProtocol: true, bySeriesList: true)
        #expect(free.arrange(viewers, on: [Self.wide], request: nil, options: unordered).order == [2, 0, 1])
    }

    @Test func viewersTheSeriesListDoesNotPlaceKeepTheirPlaces() {
        var layout = Layout()
        // A series that is not in the list, a viewer without a study, and two viewers of one series.
        let viewers = [Self.viewer(0, 0, series: 2), Self.viewer(400, 0, series: nil), Self.viewer(800, 0, study: nil, series: 0),
                       Self.viewer(1200, 0, series: 0), Self.viewer(1600, 0, series: 0)]
        let result = layout.arrange(viewers, on: [Self.wide], request: nil, options: Self.options(bySeriesList: true))
        #expect(result.order == [3, 1, 2, 4, 0])
    }

    @Test func noScreenNoPlacement() {
        var layout = Layout()
        let result = layout.arrange([Self.viewer(0, 0)], on: [], request: nil, options: Self.options())
        #expect(result.placements.isEmpty && result.fitsNoGrid)
        #expect(layout.lastCount == 0)
    }
}
