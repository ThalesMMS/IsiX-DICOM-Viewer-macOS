#!/usr/bin/env python3
"""Exercise the shipped database nibs in AppKit, including real toolbar sizing.

The views of the three controls of the database window's toolbar - the time
interval, the modality filter and the search field - are taken from the main
nib of each language, laid out by DatabaseBrowserLayout and put in a toolbar:

- the filters are one item, one above the other and of one width, as wide as
  the widest item of the two needs and no wider, unless the least width is:
  the cell of each, in the toolbar, gives every item it shows a rect that holds
  the whole title, and at the least width the widest item is cut;
- Soundex is under the search field and as wide, and the rows of the two items
  are on the same lines; the toolbar is high enough for both and every item,
  an icon too, has its middle on one line, clear of its label;
- the title of a sidebar pane and the square over a permanent scroller are one
  background, with no divider;
- the search field has the greatest width of its range while the toolbar has
  room, and is at the least one at the narrowest window that still shows every
  item: it gives what it can before an item goes to the overflow menu, and the
  filters keep their widths.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from copy import deepcopy
from pathlib import Path
import subprocess
import tempfile
import plistlib
import xml.etree.ElementTree as ET

import process_graph_stand_in  # the layout reads the preferences through the process graph

root = Path(__file__).resolve().parents[1]
code = r'''
import AppKit

@MainActor final class Host: NSObject, NSToolbarDelegate, NSTableViewDataSource {
    var items: [NSToolbarItem] = []
    // Items with an image and a label, added beside the controls so that the toolbar has something to move to
    // its overflow menu.
    var fillers: [NSToolbarItem] = []
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        items.map(\.itemIdentifier)
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + fillers.map(\.itemIdentifier)
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        (items + fillers).first { $0.itemIdentifier == id }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { 20 }
    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        "Album \(row)"
    }
}
@MainActor func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(type, in: $0) }
}
@MainActor func settle(_ window: NSWindow) {
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    window.contentView?.layoutSubtreeIfNeeded()
}
@MainActor func checkPanes(_ split: NSSplitView) {
    for (index, pane) in split.subviews.enumerated() {
        precondition(!pane.isHidden && pane.frame.height > 0)
        precondition(split.bounds.contains(pane.frame))
        precondition(pane.frame.height >= DatabaseBrowserLayout.minimumPaneHeight(in: split, at: index) - 1)
        if index > 0 { precondition(split.subviews[index - 1].frame.maxY < pane.frame.minY) }
    }
}
@main @MainActor struct Test {
    static func main() {
        _ = NSApplication.shared
        // What a nib passed stays said when a later one fails.
        setvbuf(stdout, nil, _IONBF, 0)
        let host = Host()
        for path in CommandLine.arguments.dropFirst() {
            var objects: NSArray?
            let url = URL(fileURLWithPath: path)
            let bundle = Bundle(url: url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())!
            let nib = NSNib(nibNamed: url.deletingPathExtension().lastPathComponent, bundle: bundle)!
            precondition(nib.instantiate(withOwner: nil, topLevelObjects: &objects))
            let views = objects!.compactMap { $0 as? NSView }
            let split = views.first { $0 is NSSplitView } as! NSSplitView
            let filters = views.filter { $0.subviews.first is NSPopUpButton }
            let searchView = views.first { $0.subviews.first is NSSearchField }!
            let search = searchView.subviews.first as! NSSearchField
            let buttons = searchView.subviews.compactMap { $0 as? NSButton }
            let soundex = buttons[0], results = buttons[1]
            results.isHidden = true
            let filtersView = DatabaseBrowserLayout.filtersView(filters.enumerated().map { ($0.element, "Filter \($0.offset)") })
            DatabaseBrowserLayout.prepareSearchView(searchView)
            // Rebuilding/customizing the toolbar must not add duplicate constraints.
            let constraints = searchView.constraints.count
            DatabaseBrowserLayout.prepareSearchView(searchView)
            precondition(searchView.constraints.count == constraints)
            precondition(descendants(NSPopUpButton.self, in: filtersView).map { $0.toolTip } == ["Filter 0", "Filter 1"])

            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            // Toolbars of one identifier share their items, and this one is given more further down: each nib has its own.
            let toolbar = NSToolbar(identifier: .init("DatabaseLayoutTest-\(url.deletingPathExtension().lastPathComponent)"))
            let icon = NSView()
            icon.widthAnchor.constraint(equalToConstant: 32).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 32).isActive = true
            host.items = [icon, filtersView, searchView].enumerated().map { index, view in
                let item = NSToolbarItem(itemIdentifier: .init("control\(index)"))
                item.label = "Filter \(index)"
                item.view = view
                return item
            }
            toolbar.delegate = host
            toolbar.displayMode = .iconAndLabel
            window.toolbarStyle = .expanded
            window.toolbar = toolbar
            split.frame = NSRect(x: 0, y: 0, width: 192, height: 600)
            window.contentView!.addSubview(split)
            DatabaseBrowserLayout.prepareSidebar(split)
            for (index, pane) in split.subviews.enumerated() {
                pane.frame = NSRect(x: 0, y: 0, width: 192, height: index == 2 ? 598 : 0)
            }
            DatabaseBrowserLayout.layoutSidebar(split)
            checkPanes(split)
            precondition(split.autosaveName == nil)
            let saved = split.subviews.map(\.frame)
            DatabaseBrowserLayout.layoutSidebar(split)
            precondition(split.subviews.map(\.frame) == saved)
            for height in [350.0, 200.0, 830.0] {
                split.setFrameSize(NSSize(width: 192, height: height))
                DatabaseBrowserLayout.layoutSidebar(split)
                checkPanes(split)
            }
            for table in descendants(NSTableView.self, in: split) {
                table.dataSource = host
                table.reloadData()
            }
            window.orderFront(nil)
            settle(window)
            for table in descendants(NSTableView.self, in: split) {
                let scroll = table.enclosingScrollView!
                precondition(scroll is DatabaseSidebarScrollView)
                table.scrollRowToVisible(19)
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                table.scrollRowToVisible(0)
                settle(window)
                scroll.tile()
                let header = table.headerView!
                let headerFrame = header.convert(header.bounds, to: scroll)
                precondition(!headerFrame.intersects(scroll.contentView.frame), "Header overlaps scrollable rows")
                scroll.scrollerStyle = .legacy
                scroll.hasVerticalScroller = true
                scroll.tile()
                func picture(_ view: NSView) -> NSBitmapImageRep {
                    let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: image)
                    return image
                }
                // A column wider than what the scroller leaves goes under it with the counts of the albums.
                table.tableColumns[0].width = 400
                scroll.tile()
                precondition(table.frame.width <= scroll.contentView.frame.width + 0.5 && table.tableColumns[0].width > 100,
                             "The rows are \(table.frame.width) points in \(scroll.contentView.frame.width)")
                let corner = table.cornerView!
                precondition(corner.frame.width >= 10 && header.superview!.frame.width + corner.frame.width >= scroll.frame.width - 6,
                             "The pane's title and its corner end at \(header.superview!.frame.width + corner.frame.width) of \(scroll.frame.width) points")
                // One background from the title to the edge of the pane, line by line, with no divider in it.
                var drawn: [NSColor] = []
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    window.appearance = NSAppearance(named: appearance)
                    let image = picture(header), square = picture(corner)
                    for y in 0..<min(image.pixelsHigh, square.pixelsHigh) {
                        let edge = image.colorAt(x: 1, y: y)!
                        precondition(edge.alphaComponent == 1, "The title has no background of its own")
                        for x in (image.pixelsWide * 9 / 10)..<image.pixelsWide {
                            precondition(image.colorAt(x: x, y: y) == edge, "A divider in the pane's title, at \(x), \(y) of \(image.pixelsWide)")
                        }
                        precondition(square.colorAt(x: square.pixelsWide / 2, y: y) == edge, "The corner has another colour at line \(y)")
                    }
                    drawn.append(image.colorAt(x: 1, y: 2)!)
                }
                window.appearance = nil
                precondition(drawn[0] != drawn[1], "The title does not follow the appearance")
                // The pane's title names it and does nothing: no control look, no tracking, no resizing.
                precondition(header is DatabaseSidebarHeaderView, "Sidebar title is still a clickable column header")
                precondition(!(table.tableColumns.first?.headerCell.stringValue ?? "").isEmpty, "Sidebar title lost")
                precondition(!header.acceptsFirstMouse(for: nil))
                precondition(header.trackingAreas.allSatisfy { $0.owner !== header }, "Sidebar title tracks the mouse")
                precondition(!table.allowsColumnResizing && !table.allowsColumnReordering && !table.allowsColumnSelection)
                precondition(table.tableColumns.allSatisfy { !$0.resizingMask.contains(.userResizingMask) })
                let press = NSEvent.mouseEvent(with: .leftMouseDown, location: header.convert(NSPoint(x: header.bounds.midX, y: header.bounds.midY), to: nil),
                                               modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                               eventNumber: 0, clickCount: 1, pressure: 1)!
                header.mouseDown(with: press)
                precondition(table.selectedColumn == -1 && table.highlightedTableColumn == nil, "Sidebar title reacted to a click")
                precondition(scroll.frame.width <= scroll.superview!.bounds.width)
            }
            for mode in [NSToolbar.DisplayMode.iconAndLabel, .iconOnly] {
                toolbar.displayMode = mode
                for showResults in [false, true] {
                    results.isHidden = !showResults
                    settle(window)
                    let searchFrame = search.convert(search.bounds, to: searchView)
                    let soundexFrame = soundex.convert(soundex.bounds, to: searchView)
                    let above = searchView.isFlipped ? searchFrame.maxY <= soundexFrame.minY + 1 : searchFrame.minY + 1 >= soundexFrame.maxY
                    precondition(above, "Soundex overlaps search: \(searchFrame) \(soundexFrame)")
                    precondition(search.frame.height >= search.intrinsicContentSize.height)
                    precondition(searchView.bounds.insetBy(dx: -1, dy: -1).contains(searchFrame.union(soundexFrame)))
                    precondition(abs(searchFrame.width - searchView.bounds.width) < 1)
                    if showResults {
                        let resultFrame = results.convert(results.bounds, to: searchView)
                        precondition(soundexFrame.maxX + 4 <= resultFrame.minX && abs(resultFrame.midY - soundexFrame.midY) < 1)
                        precondition(resultFrame.maxX <= searchView.bounds.maxX + 1, "The result button is cut")
                        precondition(resultFrame.width >= results.intrinsicContentSize.width - 1)
                    } else {
                        // The nib's button is drawn within its alignment rectangle: the two controls share both edges.
                        let aligned = soundex.alignmentRect(forFrame: soundexFrame)
                        precondition(abs(aligned.width - search.alignmentRect(forFrame: searchFrame).width) <= 2, "Soundex is as wide as the field")
                    }
                    let popups = descendants(NSPopUpButton.self, in: filtersView)
                    let lines = popups.map { $0.convert($0.bounds, to: nil).midY }
                    precondition(popups.count == 2 && popups[0].frame.width == popups[1].frame.width && lines[0] > lines[1])
                    precondition(popups.allSatisfy { $0.frame.height >= $0.intrinsicContentSize.height })
                    precondition(filtersView.bounds.insetBy(dx: -1, dy: -1).contains(popups.map { $0.convert($0.bounds, to: filtersView) }.reduce(.null) { $0.union($1) }))
                    precondition(abs(lines[0] - search.convert(search.bounds, to: nil).midY) < 1 && abs(lines[1] - soundex.convert(soundex.bounds, to: nil).midY) < 1,
                                 "The rows of the filters and of the search are not on the same lines")
                    // The toolbar grows with them, and an icon stays in their middle.
                    let middles = [icon, filtersView, searchView].map { $0.convert($0.bounds, to: nil).midY }
                    precondition(middles.allSatisfy { abs($0 - middles[0]) < 1 }, "The items are not centred: \(middles)")
                    if mode == .iconAndLabel {
                        let bar = filtersView.superview!.convert(filtersView.superview!.bounds, to: nil)
                        precondition(filtersView.convert(filtersView.bounds, to: nil).minY >= bar.minY + 16, "The filters cover their label")
                    }
                }
            }
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            toolbar.displayMode = .iconAndLabel
            results.isHidden = true
            settle(window)
            // Each filter shows whichever of its items is chosen whole, and is no wider than the widest of both asks.
            var filterWidths: [CGFloat] = []
            var widestOfBoth: CGFloat = 0, isCut = false
            for view in filters {
                let popup = descendants(NSPopUpButton.self, in: view).first!
                let cell = popup.cell as! NSPopUpButtonCell
                var widest: CGFloat = 0
                var widestItem: NSMenuItem?
                for item in popup.itemArray where !item.isSeparatorItem && !item.isHidden && !item.title.isEmpty {
                    popup.select(item)
                    let text = cell.attributedTitle.size().width
                    precondition(cell.titleRect(forBounds: popup.bounds).width >= text.rounded(.up) - 0.5,
                                 "\(name): \"\(item.title)\" is cut in a filter of \(popup.frame.width) points")
                    if text > widest { (widest, widestItem) = (text, item) }
                }
                // The measure itself: a filter that grew by more than the few points a toolbar may spare cuts its
                // widest item at the least width, the one every filter had.
                let frame = popup.frame
                popup.select(widestItem)
                popup.setFrameSize(NSSize(width: DatabaseBrowserLayout.filterMinimumWidth, height: frame.height))
                let cutAtLeastWidth = cell.titleRect(forBounds: popup.bounds).width < widest.rounded(.up) - 0.5
                popup.frame = frame
                isCut = isCut || cutAtLeastWidth
                widestOfBoth = max(widestOfBoth, widest)
                popup.selectItem(at: 0)
                filterWidths.append(popup.frame.width)
            }
            precondition(filterWidths[0] < DatabaseBrowserLayout.filterMinimumWidth + 6 || isCut,
                         "\(name): every item is whole at the least width, in filters of \(filterWidths) points")
            precondition(filterWidths.allSatisfy { $0 == DatabaseBrowserLayout.filterWidth(itemWidths: [widestOfBoth]) },
                         "\(name): filters of \(filterWidths) points for an item of \(widestOfBoth)")
            // The search field: the greatest width of its range while the toolbar has room, the least one at the
            // narrowest window that still shows every item.
            host.fillers = (0..<8).map { index in
                let item = NSToolbarItem(itemIdentifier: .init("filler\(index)"))
                item.label = "Item \(index)"
                item.image = NSImage(named: NSImage.actionTemplateName)
                return item
            }
            for (index, filler) in host.fillers.enumerated() {
                toolbar.insertItem(withItemIdentifier: filler.itemIdentifier, at: index)
            }
            func showsEveryItem(at width: CGFloat) -> Bool {
                window.setContentSize(NSSize(width: width, height: 700))
                settle(window)
                return toolbar.visibleItems?.count == toolbar.items.count
            }
            let range = DatabaseBrowserLayout.searchFieldWidths
            var cut: CGFloat = 300, whole: CGFloat = 2000
            precondition(toolbar.items.count == host.items.count + host.fillers.count)
            precondition(showsEveryItem(at: whole), "\(name): a window of \(whole) points does not show every item")
            precondition(search.frame.width == range.upperBound,
                         "\(name): the search field has \(search.frame.width) points in a toolbar with room")
            precondition(!showsEveryItem(at: cut), "\(name): a window of \(cut) points shows every item")
            while whole - cut > 4 {
                let middle = ((cut + whole) / 2).rounded()
                if showsEveryItem(at: middle) { whole = middle } else { cut = middle }
            }
            precondition(showsEveryItem(at: whole))
            // The narrowest window is known to four points, and what is over goes to the field.
            precondition(search.frame.width >= range.lowerBound && search.frame.width < range.lowerBound + 4,
                         "\(name): the search field has \(search.frame.width) points at \(whole), the narrowest window with every item")
            precondition(filters.map { descendants(NSPopUpButton.self, in: $0).first!.frame.width } == filterWidths,
                         "\(name): a filter gave width to the toolbar")
            host.fillers = []
            window.close()
            print("PASS: \(URL(fileURLWithPath: path).lastPathComponent): sidebar recovery, resize, headers, toolbar controls and result button; "
                  + "filters of \(filterWidths.map { Int($0) }) points hold their items, search field \(Int(range.upperBound)) to \(Int(range.lowerBound)) "
                  + "before an item overflows (at \(Int(whole)) points)")
        }
    }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-database-browser-') as folder:
    work = Path(folder)
    resources = work / 'Probe.bundle/Contents/Resources'
    resources.mkdir(parents=True)
    (resources.parent / 'Info.plist').write_bytes(plistlib.dumps({
        'CFBundleIdentifier': 'org.horosproject.database-layout-test',
        'CFBundlePackageType': 'BNDL',
    }))
    nibs = []
    for locale in ('en', 'ja-JP', 'it-IT', 'es', 'ru', 'de', 'fr', 'pt-BR'):
        source = ET.parse(root / f'Horos/Resources/{locale}.lproj/MainMenu.xib').getroot()
        document = ET.Element('document', source.attrib)
        for dependency in source.findall('dependencies'):
            document.append(deepcopy(dependency))
        objects = ET.SubElement(document, 'objects')
        ET.SubElement(objects, 'customObject', id='-2', userLabel="File's Owner", customClass='NSObject')
        ET.SubElement(objects, 'customObject', id='-1', userLabel='First Responder', customClass='FirstResponder')
        ET.SubElement(objects, 'customObject', id='-3', userLabel='Application', customClass='NSObject')
        for identifier in ('11581', '14781', '11606', '14158'):
            view = deepcopy(source.find(f'.//*[@id="{identifier}"]'))
            for node in view.iter():
                if node.get('customClass') != 'HorosDatabaseSidebarScrollView':
                    node.attrib.pop('customClass', None)
                for connection in list(node.findall('connections')):
                    node.remove(connection)
            objects.append(view)
        xib = work / f'{locale}.xib'
        ET.ElementTree(document).write(xib, encoding='utf-8', xml_declaration=True)
        nib = resources / f'{locale}.nib'
        compiled = subprocess.run(['xcrun', 'ibtool', '--compile', str(nib), str(xib)], capture_output=True, text=True)
        if compiled.returncode:
            raise RuntimeError(compiled.stdout + compiled.stderr)
        nibs.append(nib)
    swift = work / 'Test.swift'
    swift.write_text(code)
    binary = work / 'test'
    subprocess.run(['xcrun', 'swiftc', *process_graph_stand_in.swift_flags(work / 'isix'),
                    str(root / 'Horos/Sources/DatabaseBrowserLayout.swift'), str(root / 'Horos/Sources/NSSplitViewSave.swift'),
                    str(swift), '-o', str(binary)], check=True)
    subprocess.run([str(binary), *map(str, nibs)], check=True)
