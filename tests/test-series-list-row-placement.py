#!/usr/bin/env python3
"""The series list across the top or the bottom shows and clicks every thumbnail.

A docked list on the top or bottom edge lays its thumbnails in one row. The
viewer's O2ViewerThumbnailsMatrix measured, drew and hit-tested its cells by
row only, so a row showed and clicked only its first cell, the study's; and
the viewer filled the cells by row, so after a rebuild the series cells of a
row stayed empty. Auto Layout sizes the matrix from its intrinsic size, which
has to follow the list when it changes length. The floating panel is a column at the side of the screen on
any edge, so its list stays a column. The real geometry of the matrix and the
real SeriesListLayout run on AppKit views; the viewer's fill and layout calls
are read from ViewerController.m. Two consecutive gestures at the edge must
leave the strip in bounds when AppKit runs deferred scroll callbacks.

`<git revision>` as an optional argument reads the three sources from that
revision, the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', revision + ':' + path]).decode('latin1')
    return ((root / path).read_bytes() if (root / path).exists() else b'').decode('latin1')


def exists(path):
    if revision:
        return subprocess.run(['git', '-C', str(root), 'cat-file', '-e', revision + ':' + path], capture_output=True).returncode == 0
    return (root / path).exists()


def fail(message):
    print('FAIL: ' + message, file=sys.stderr)
    sys.exit(1)


matrix = read('Horos/Sources/O2ViewerThumbnailsMatrix.swift')
geometry = matrix[matrix.index('    /// The frame of each cell'):matrix.index('    @objc(startDrag:)')]
geometry += matrix[matrix.index('    public override func cellFrame(atRow'):matrix.index('\n}\n\n/// What a thumbnail')]
layout = read('Horos/Sources/SeriesListLayout.swift')

driver = r'''
import AppKit

func check(_ value: Bool, _ message: String) {
    if !value { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

/// A thumbnail of the list: the study's cell is half as tall as a series'.
final class Cell: NSButtonCell {
    nonisolated(unsafe) static var drawn: [Int] = []
    override var cellSize: NSSize { NSSize(width: 100, height: tag == 0 ? 60 : 120) }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) { Cell.drawn.append(tag) }
}

/// The viewer's matrix, with the production geometry.
final class Matrix: NSMatrix {
GEOMETRY
}

/// SeriesListLayout's Objective-C entry points the viewer calls, looked up by
/// selector so an older SeriesListLayout still compiles.
@MainActor func classMethod<T>(_ name: String, as type: T.Type) -> T? {
    guard let method = class_getClassMethod(SeriesListLayout.self, NSSelectorFromString(name)) else { return nil }
    return unsafeBitCast(method_getImplementation(method), to: type)
}

@MainActor func layOutShown(_ m: NSMatrix, _ count: Int, _ placement: SeriesListPlacement, floating: Bool) {
    typealias F = @convention(c) (AnyObject, Selector, NSMatrix, Int, Int, Bool) -> Void
    guard let f = classMethod("layOutMatrix:count:placement:floating:", as: F.self) else {
        check(false, "the viewer can lay the list out for the floating panel"); return
    }
    f(SeriesListLayout.self, NSSelectorFromString("layOutMatrix:count:placement:floating:"), m, count, placement.rawValue, floating)
}

@MainActor func cellAt(_ m: NSMatrix, _ index: Int) -> NSCell? {
    typealias F = @convention(c) (AnyObject, Selector, NSMatrix, Int) -> Unmanaged<NSCell>?
    guard let f = classMethod("cellOfMatrix:atIndex:", as: F.self) else {
        check(false, "the viewer can fill a cell by its position in the list"); return nil
    }
    return f(SeriesListLayout.self, NSSelectorFromString("cellOfMatrix:atIndex:"), m, index)?.takeUnretainedValue()
}

@MainActor func scrollTo(_ m: NSMatrix, _ index: Int) {
    typealias F = @convention(c) (AnyObject, Selector, NSMatrix, Int) -> Void
    guard let f = classMethod("scrollMatrix:toCellAtIndex:", as: F.self) else {
        check(false, "the viewer can scroll to a cell by its position in the list"); return
    }
    f(SeriesListLayout.self, NSSelectorFromString("scrollMatrix:toCellAtIndex:"), m, index)
}

let count = 5

/// Use the scroll view directly in an offscreen window. Nothing is posted
/// to the system or to the application event queue.
@MainActor func checkEdgeGestures(_ scroll: NSScrollView, _ step: String, row: Bool) {
    func send(_ phase: CGScrollPhase) {
        let delta: Int32 = phase == .ended ? 0 : 90
        let data = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                           wheel1: row ? 0 : delta, wheel2: row ? delta : 0, wheel3: 0)!
        data.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        scroll.scrollWheel(with: NSEvent(cgEvent: data)!)
    }
    let clip = scroll.contentView
    // Start just inside the document so ignoring the events cannot pass.
    let start = row ? NSPoint(x: 4, y: 0) : NSPoint(x: 0, y: 4)
    clip.scroll(to: start)
    check(clip.bounds.origin == start, "\(step): the list can scroll along its strip")
    for phase in [CGScrollPhase.began, .changed, .changed] {
        send(phase)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
    }
    // A second gesture can cancel a pending bounce before its block runs.
    // There must be no turn of the run loop between these two events.
    send(.ended)
    send(.began)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
    check(clip.bounds.origin == .zero, "\(step): a new gesture at the edge stays in bounds")
    send(.ended)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
    check(clip.bounds.origin == .zero, "\(step): no delayed bounce after the gesture ends")
}

/// The whole list as the user sees it: every cell drawn, and a click at the
/// centre of each finds that cell.
@MainActor func checkList(_ m: Matrix, _ step: String, row: Bool) {
    for (i, cell) in m.cells.enumerated() { cell.tag = i }
    m.sizeToCells()
    let length = row ? m.frame.width : m.frame.height
    check(length >= CGFloat(count) * 99 - 40, "\(step): the matrix is as long as its \(count) thumbnails (\(length))")
    // The study's cell is shorter than a series': NSMatrix's own intrinsic
    // size, rows or columns times one cell size, is not the list's.
    check(m.intrinsicContentSize == m.frame.size,
          "\(step): Auto Layout sizes the matrix as the list (\(m.intrinsicContentSize) vs \(m.frame.size))")
    Cell.drawn = []
    m.draw(m.bounds)
    check(Cell.drawn == Array(0..<count), "\(step): every thumbnail is drawn, not only the study's (drawn \(Cell.drawn))")
    var expected = NSZeroPoint
    for i in 0..<count {
        let size = m.cells[i].cellSize
        let centre = NSPoint(x: expected.x + size.width / 2, y: expected.y + size.height / 2)
        var r = -1, c = -1
        check(m.getRow(&r, column: &c, for: centre), "\(step): a click on thumbnail \(i) finds a cell")
        check((row ? (r, c) == (0, i) : (r, c) == (i, 0)), "\(step): a click on thumbnail \(i) finds that thumbnail (row \(r), column \(c))")
        check(m.cell(atRow: r, column: c) === m.cells[i], "\(step): the cell found is thumbnail \(i)")
        check(NSPointInRect(centre, m.cellFrame(atRow: r, column: c)), "\(step): thumbnail \(i)'s frame is where it is drawn")
        check(cellAt(m, i) === m.cells[i], "\(step): the viewer fills thumbnail \(i) by its position")
        if row { expected.x += size.width + m.intercellSpacing.width } else { expected.y += size.height + m.intercellSpacing.height }
    }
    check(cellAt(m, count) == nil, "\(step): no cell past the end of the list")
    let clip = m.enclosingScrollView!.contentView
    scrollTo(m, count - 1)
    // Along the list only: a legacy scroller across the strip takes height from the clip view.
    let visible = clip.documentVisibleRect, last = m.cellFrame(atRow: row ? 0 : count - 1, column: row ? count - 1 : 0)
    check(row ? (last.minX >= visible.minX - 1 && last.maxX <= visible.maxX + 1) : (last.minY >= visible.minY - 1 && last.maxY <= visible.maxY + 1),
          "\(step): the list scrolls to the current series")
    scrollTo(m, 0)
    // Shown narrower than its thumbnails, the list still moves along its strip
    // only: sideways, a column would show its thumbnails cut on one side.
    let scroll = m.enclosingScrollView!, shown = scroll.frame
    scroll.frame = row ? NSRect(x: shown.minX, y: shown.minY, width: shown.width, height: 60)
                       : NSRect(x: shown.minX, y: shown.minY, width: 60, height: shown.height)
    scroll.tile()
    m.scroll(NSPoint(x: 30, y: 30))
    check(row ? clip.bounds.minY == 0 : clip.bounds.minX == 0,
          "\(step): the list does not move across its strip (\(clip.bounds.origin))")
    check(row ? clip.bounds.minX == 30 : clip.bounds.minY == 30, "\(step): the list moves along its strip (\(clip.bounds.origin))")
    scroll.frame = shown
    scroll.tile()
    scrollTo(m, 0)
    for style in [NSScroller.Style.legacy, .overlay] {
        scroll.scrollerStyle = style
        scroll.tile()
        checkEdgeGestures(scroll, "\(step) (scroller \(style.rawValue))", row: row)
    }
    check(scroll.verticalScrollElasticity == .none && scroll.horizontalScrollElasticity == .none,
          "\(step): the list must not queue a bounce on either axis before changing windows")
}

@main struct Check {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        // Shorter than the list either way, so reaching the last thumbnail scrolls.
        let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        let window = NSWindow(contentRect: split.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView!.addSubview(split)
        defer { window.orderOut(nil) }
        let dock = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 300))
        let image = NSView(frame: NSRect(x: 109, y: 0, width: 191, height: 300))
        split.isVertical = true
        split.addSubview(dock); split.addSubview(image)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 600))
        dock.addSubview(scroll)
        let m = Matrix(frame: NSRect(x: 0, y: 0, width: 100, height: 600), mode: .radioModeMatrix,
                       cellClass: Cell.self, numberOfRows: 0, numberOfColumns: 0)
        m.intercellSpacing = NSSize(width: -1, height: -1)
        scroll.documentView = m

        for placement in [SeriesListPlacement.top, .bottom] {
            SeriesListLayout.place(scroll, in: split, floating: false, visible: true, thumbnailWidth: 120, placement: placement)
            // The study collapsed to its own cell, then opened again.
            SeriesListLayout.layOut(m, count: 1, placement: placement)
            SeriesListLayout.layOut(m, count: count, placement: placement)
            check(m.numberOfRows == 1 && m.numberOfColumns == count, "docked \(placement.name): one row")
            checkList(m, "docked \(placement.name)", row: true)
        }
        for placement in [SeriesListPlacement.top, .bottom] {
            SeriesListLayout.place(scroll, in: split, floating: true, visible: true, thumbnailWidth: 120, placement: placement)
            check(scroll.hasVerticalScroller && !scroll.hasHorizontalScroller, "floating \(placement.name): the panel's list scrolls down")
            // Lent to the panel, the list fills the panel's column.
            scroll.frame = NSRect(x: 0, y: 0, width: 120, height: 300)
            layOutShown(m, count, placement, floating: true)
            check(m.numberOfRows == count && m.numberOfColumns == 1, "floating \(placement.name): the panel shows a column")
            checkList(m, "floating \(placement.name)", row: false)
        }
        SeriesListLayout.place(scroll, in: split, floating: false, visible: true, thumbnailWidth: 120, placement: .bottom)
        layOutShown(m, count, .bottom, floating: false)
        check(m.numberOfRows == 1 && m.numberOfColumns == count, "docked bottom again: one row")
        checkList(m, "docked bottom again", row: true)
        SeriesListLayout.place(scroll, in: split, floating: false, visible: true, thumbnailWidth: 120, placement: .left)
        layOutShown(m, count, .left, floating: false)
        check(m.numberOfRows == count && m.numberOfColumns == 1, "docked left: one column")
        checkList(m, "docked left", row: false)

        // The database replaces its matrix contents when the selected study
        // changes. Both scroller styles must still reach the last thumbnail.
        for style in [NSScroller.Style.legacy, .overlay] {
            let browser = NSScrollView(frame: NSRect(x: 0, y: 0, width: 140, height: 240))
            browser.scrollerStyle = style
            browser.hasVerticalScroller = true
            browser.constrainThumbnailScrolling()
            let thumbnails = NSMatrix(frame: browser.bounds, mode: .listModeMatrix,
                                      cellClass: NSButtonCell.self, numberOfRows: 1, numberOfColumns: 1)
            browser.documentView = thumbnails
            thumbnails.cellSize = NSSize(width: 100, height: 80)
            thumbnails.renewRows(count, columns: 1)
            thumbnails.sizeToCells()
            browser.tile()
            thumbnails.selectCell(atRow: count - 1, column: 0)
            thumbnails.scrollCellToVisible(atRow: count - 1, column: 0)
            check(browser.documentVisibleRect.contains(thumbnails.cellFrame(atRow: count - 1, column: 0)),
                  "the browser scrolls to the selected thumbnail")
            check(browser.horizontalScrollElasticity == .none && browser.verticalScrollElasticity == .none,
                  "rebuilding the database matrix must not restore bounce")
        }
        print("PASS: docked top and bottom rows and the floating column draw and click all \(count) thumbnails")
    }
}
'''.replace('GEOMETRY', geometry)

# Keep the viewer regression runnable on revisions before the database
# shared its elasticity policy. The database assertions still apply.
if revision and 'func constrainThumbnailScrolling()' not in layout:
    driver = driver.replace('browser.constrainThumbnailScrolling()', '')

with tempfile.TemporaryDirectory(prefix='horos-series-list-row-placement-') as folder:
    folder = Path(folder)
    (folder / 'SeriesListLayout.swift').write_text(layout)
    (folder / 'Check.swift').write_text(driver)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    str(folder / 'SeriesListLayout.swift'), str(folder / 'Check.swift'),
                    '-o', str(folder / 'series-list-row-placement')], check=True)
    outcome = subprocess.run([str(folder / 'series-list-row-placement')])
    if outcome.returncode:
        sys.exit(outcome.returncode)

if 'horos_thumbnailsScrollView?.constrainThumbnailScrolling()' not in read('Horos/Sources/BrowserController+Window.swift'):
    fail('the database window does not constrain its thumbnail matrix')

# The viewer builds the list through the same entry points: it lays the list
# out for where it is shown and fills and scrolls to cells by list position.
viewer = read('Horos/Sources/ViewerController.m')
if '- (void) buildMatrixPreview: (BOOL) showSelected' in viewer:
    start = viewer.index('- (void) buildMatrixPreview: (BOOL) showSelected')
    build = viewer[start:viewer.index('\n- (void) buildMatrixPreview\n', start)]
    code = '\n'.join(line for line in build.splitlines() if not line.lstrip().startswith('//'))
    if re.search(r'\[previewMatrix\s+cellAtRow:', code) or re.search(r'\[previewMatrix\s+scrollCellToVisibleAtRow:', code):
        fail('buildMatrixPreview fills or scrolls to cells by row, which leaves a row of series empty')
    if 'cellOfMatrix: previewMatrix atIndex: index' not in code:
        fail('buildMatrixPreview fills the cells by their position in the list')
    if not re.search(r'layOutMatrix: previewMatrix count: i\+\[studiesArray count\]\s+placement:[^;]*floating:', code):
        fail('buildMatrixPreview lays the list out for the floating panel')
    update = viewer[viewer.index('- (void) updateSeriesListMode'):]
    update = update[:update.index('\n}\n')]
    if 'placement: placement floating: floating]' not in update:
        fail('updateSeriesListMode lays the list out for the floating panel')
elif exists('Horos/Sources/SeriesListPresenter.swift'):
    # The list is built and placed by SeriesListPresenter.swift.
    presenter = read('Horos/Sources/SeriesListPresenter.swift')
    start = presenter.index('// MARK: - Building the list')
    code = '\n'.join(line for line in presenter[start:].splitlines() if not line.lstrip().startswith('//'))
    if re.search(r'\.cell\(atRow:', code) or re.search(r'scrollCellToVisible\(atRow:', code):
        fail('buildMatrixPreview fills or scrolls to cells by row, which leaves a row of series empty')
    if 'SeriesListLayout.cell(of: $0, at: index)' not in presenter or 'self.cell(at: index)' not in code:
        fail('buildMatrixPreview fills the cells by their position in the list')
    if not re.search(r'SeriesListLayout\.layOut\(matrix, count: build\.model\.cellCount, placement: placement, floating: isFloating\)', code):
        fail('buildMatrixPreview lays the list out for the floating panel')
    update = presenter[presenter.index('func updateMode()'):presenter.index('func setListVisible(')]
    if 'placement: placement, floating: floating)' not in update:
        fail('updateSeriesListMode lays the list out for the floating panel')
else:
    # The list is built by the Swift of ViewerController+SeriesThumbnails.swift
    # and placed by ViewerController+SeriesListDock.swift.
    thumbnails = read('Horos/Sources/ViewerController+SeriesThumbnails.swift')
    start = thumbnails.index('func buildMatrixPreview(_ showSelected: Bool)')
    build = thumbnails[start:thumbnails.index('func matrixPreviewSelectCurrentSeries()', start)]
    code = '\n'.join(line for line in build.splitlines() if not line.lstrip().startswith('//'))
    if re.search(r'\.cell\(atRow:', code) or re.search(r'scrollCellToVisible\(atRow:', code):
        fail('buildMatrixPreview fills or scrolls to cells by row, which leaves a row of series empty')
    if 'SeriesListLayout.cell(of: $0, at: index)' not in code:
        fail('buildMatrixPreview fills the cells by their position in the list')
    if not re.search(r'SeriesListLayout\.layOut\(matrix, count: i \+ shownStudies\.count,\s+placement:.{0,120}?floating:', code, re.S):
        fail('buildMatrixPreview lays the list out for the floating panel')
    dock = read('Horos/Sources/ViewerController+SeriesListDock.swift')
    update = dock[dock.index('func updateSeriesListMode()'):dock.index('func setMatrixVisible(')]
    if 'placement: placement, floating: floating)' not in update:
        fail('updateSeriesListMode lays the list out for the floating panel')
print('PASS: the viewer fills, scrolls and lays out its list by position and for the floating panel')
