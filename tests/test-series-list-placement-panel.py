#!/usr/bin/env python3
"""Changing the series list placement keeps the floating panel on the front viewer's list.

With the floating list, the panel borrows the front viewer's scroll view. The
placement menu action makes every viewer re-place its list in its own dock,
and the dock is found from where the list is. A list still in the panel left
the panel showing nothing, and the panel's same-list early return never put it
back; with the dock on the right or at the bottom the image pane was taken for
the dock and hidden. The lists now go back first; but the dock was then found
from the edge just stored, with the panes still in the order of the former
one, and the image pane was hidden all the same: the presenter, made again for
each call, had forgotten the dock it had placed the list in.

The real menu action, the panel's real return of a borrowed list, the real
SeriesListLayout and the real dock of SeriesListPresenter, reached as the app
reaches it (a presenter for each call), run on AppKit views.

`<git revision>` as an optional argument reads these sources from that
revision, the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources
import harness_defaults  # the harness's preferences stay in its own process
import process_graph_stand_in  # the 2D viewer's sources read the catalog's keys through PreferencesSource

root = Path(__file__).resolve().parents[1]


def read(name):
    if len(sys.argv) > 1:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{sys.argv[1]}:Horos/Sources/{name}']).decode()
    return (root / 'Horos/Sources' / name).read_text()


menu = read('SeriesListPlacementMenu.swift')
action = menu[menu.index('    @IBAction @objc(setSeriesListPlacement:)'):menu.rindex('\n}')]
panel = sources.source_text('ThumbnailsListPanel')
g = panel.index('fileprivate var associatedScreen')
panel_globals = panel[g:panel.index('///', panel.index('fileprivate func pointerKey', g))]
r = panel.index('    public func returnBorrowedList()')
returning = panel[r:panel.index('    isolated deinit', r)]
# The presenter up to its dock's visibility, and what the viewer keeps for it.
source = read('SeriesListPresenter.swift')
presenter = source[source.index('@MainActor final class SeriesListPresenter {'):source.index('    /// Shows or hides the dock on the stored edge')] + '}\n'
state = read('ViewerController+SeriesListState.swift')
s = state.index('final class ViewerSeriesListState')
presenter += state[s:state.index('\n}\n', s) + 3]
if 'horos_seriesListDock' in state:
    a = state.index('    var horos_seriesListDock')
    presenter += 'extension ViewerController {\n' + state[a:state.index('\n    }\n', a) + 7] + '}\n'

driver = r'''
import AppKit
import IsiXPreferences

@MainActor func check(_ value: Bool, _ message: String) {
    if !value {
        UserDefaults.standard.removeObject(forKey: SeriesListLayout.placementDefaultsKey)
        fputs("FAIL: \(message)\n", stderr); exit(1)
    }
}

GLOBALS

/// The panel of one screen. The window stays on screen; `content` is its content view.
@MainActor public final class ThumbnailsListPanel: NSObject {
    public var thumbnailsView: NSView?
    public var viewer: ViewerController?
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 110, height: 700))
RETURNING
    /// What the production -setThumbnailsView:viewer: does with a list: the
    /// same list returns early; another one is borrowed once the previous one
    /// is back in its viewer's dock.
    public func setThumbnailsView(_ list: NSView?, viewer v: ViewerController?) {
        if list === thumbnailsView { return }
        if let previous = thumbnailsView { putBack(previous, of: viewer) }
        viewer = v
        thumbnailsView = list
        if let list = list { takeBack(list); content.addSubview(list); list.frame = content.bounds }
    }
}

enum ViewerWindowArranger { static let maximumScreens = 10 }
@MainActor func AppControllerCAPIThumbnailsListPanel(_ index: Int) -> ThumbnailsListPanel? {
    index == 0 ? AppController.panel : nil
}

PRESENTER

@MainActor struct ViewerSessionGraph { let processGraph = ProcessGraph.process }
enum ThumbnailCell { static func thumbnailCellWidth() -> Float { 100 } }
enum SeriesListDock { static func thumbnailHeight(cellHeight: CGFloat?) -> CGFloat { cellHeight ?? 120 } }

@MainActor public final class AppController: NSObject {
    static var panel: ThumbnailsListPanel!
    public static func thumbnailsListPanel(for screen: NSScreen!) -> ThumbnailsListPanel! { panel }
}

@MainActor public class ViewerController: NSObject {
    static var front: ViewerController?
    public static func frontMostDisplayed2DViewer(for screen: NSScreen!) -> ViewerController? { front }
    static func getDisplayed2DViewers() -> NSMutableArray? { nil }
    let sessionGraph = ViewerSessionGraph()
    let seriesListState = ViewerSeriesListState()
    let horos_windowWillClose = false, horos_needsToBuildSeriesMatrix = false
    let horos_previewMatrix: NSMatrix? = nil
    var horos_splitView: NSSplitView? { split }
    var horos_previewMatrixScrollView: NSScrollView? { scroll }
    func buildMatrixPreview(_ showSelected: Bool) {}
    let name: String
    let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    let dock = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 600))
    let image = NSView(frame: NSRect(x: 109, y: 0, width: 691, height: 600))
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 600))
    init(_ name: String) {
        self.name = name
        super.init()
        split.isVertical = true
        split.addSubview(dock); split.addSubview(image)
        dock.addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(updateSeriesListMode),
                                               name: NSNotification.Name(SeriesListLayout.placementDidChangeNotification), object: nil)
    }
    public func previewMatrixScrollView() -> NSScrollView { scroll }
    @objc func updateSeriesListMode() { seriesListPresenter.updateMode() }
}

extension ViewerController {
ACTION
}

@main struct Check {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard !NSScreen.screens.isEmpty else { print("SKIP: no screen to give a panel"); exit(2) }
        UserDefaults.standard.removeObject(forKey: SeriesListLayout.placementDefaultsKey)
        defer { UserDefaults.standard.removeObject(forKey: SeriesListLayout.placementDefaultsKey) }
        UserDefaults.standard.set(true, forKey: "UseFloatingThumbnailsList")
        UserDefaults.standard.set(true, forKey: "SeriesListVisible")
        let a = ViewerController("A"), b = ViewerController("B")
        let viewers = [a, b]
        for v in viewers { v.updateSeriesListMode() }
        AppController.panel = ThumbnailsListPanel()
        ViewerController.front = a
        AppController.panel.setThumbnailsView(a.scroll, viewer: a)
        let names = ["left", "right", "top", "bottom"]
        // Every edge from every edge, the front viewer changing halfway.
        let steps = [1, 0, 3, 2, 1, 2, 0, 2, 3, 1, 3, 0]
        for (index, tag) in steps.enumerated() {
            if index == steps.count / 2 { ViewerController.front = b }
            let front = ViewerController.front!
            let item = NSMenuItem(title: names[tag], action: nil, keyEquivalent: "")
            item.tag = tag
            front.setSeriesListPlacement(item)
            let step = "step \(index) (\(names[tag]), front \(front.name))"
            check(SeriesListLayout.storedPlacement(in: UserDefaults.standard).name == names[tag], "\(step): the placement is stored")
            let p = AppController.panel!
            check(p.thumbnailsView === front.scroll && front.scroll.superview === p.content && p.viewer === front,
                  "\(step): the panel shows the front viewer's list, and a click loads in that viewer")
            for v in viewers {
                check(v.split.subviews.count == 2 && v.split.subviews.contains(v.image) && !v.image.isHidden,
                      "\(step): viewer \(v.name) keeps its image pane on screen")
                check(v.image.frame.width > 0 && v.image.frame.height > 0, "\(step): viewer \(v.name)'s image pane has a size: \(v.image.frame)")
                check(!v.scroll.isDescendant(of: v.image), "\(step): viewer \(v.name)'s list is not inside its image pane")
                if v !== front {
                    check(v.scroll.superview === v.dock && v.dock.isHidden, "\(step): viewer \(v.name)'s list is home in its hidden dock")
                }
            }
            let dockIndex = (tag == 0 || tag == 2) ? 0 : 1
            check(front.split.subviews[dockIndex] === front.dock, "\(step): the dock moved to its edge")
        }
        print("PASS: \(steps.count) placement changes keep the floating panel on the front viewer's list and every image pane on screen")
    }
}
'''.replace('GLOBALS', panel_globals).replace('RETURNING', returning).replace('ACTION', action).replace('PRESENTER', presenter)

with tempfile.TemporaryDirectory(prefix='horos-series-list-placement-panel-') as folder:
    folder = Path(folder)
    (folder / 'Check.swift').write_text(driver)
    (folder / 'SeriesListLayout.swift').write_text(read('SeriesListLayout.swift'))
    (folder / 'defaults.m').write_text(harness_defaults.OBJC)
    subprocess.run(['xcrun', 'clang', '-c', str(folder / 'defaults.m'), '-o', str(folder / 'defaults.o')], check=True)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    str(folder / 'SeriesListLayout.swift'), str(folder / 'Check.swift'), str(folder / 'defaults.o'),
                    *process_graph_stand_in.swift_flags(folder / 'isix'), '-o', str(folder / 'series-list-placement-panel')], check=True)
    sys.exit(subprocess.run([str(folder / 'series-list-placement-panel')]).returncode)
