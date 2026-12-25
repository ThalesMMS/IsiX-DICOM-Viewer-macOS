//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXPreferences

/// Layout for the existing database controls; their outlets, bindings and actions stay intact.
// Main actor: it lays out the database window's views.
@MainActor
@objc(HorosDatabaseBrowserLayout)
public final class DatabaseBrowserLayout: NSObject {
    /// The view of the toolbar's filters: the pop-ups of the nib's views one
    /// above the other, of one width, each named by its title for the pointer
    /// and for assistive applications, as the item's label names neither.
    static func filtersView(_ filters: [(view: NSView?, title: String)]) -> NSView {
        let container = NSView()
        for (view, title) in filters {
            guard let popup = view?.subviews.first as? NSPopUpButton else { continue }
            popup.toolTip = title
            popup.setAccessibilityLabel(title)
        }
        let views = filters.compactMap(\.view)
        layFilters(views)
        installRows(views, in: container)
        return container
    }

    /// One filter alone, for a toolbar item of its own.
    @objc(prepareFilterView:)
    public static func prepareFilterView(_ view: NSView) {
        layFilters([view])
        view.setFrameSize(view.fittingSize)
    }

    /// The pop-ups of `views` over the whole of each, all as wide as the widest item needs.
    private static func layFilters(_ views: [NSView]) {
        var popups: [NSPopUpButton] = [], widths: [CGFloat] = []
        for view in views {
            guard let popup = view.subviews.first as? NSPopUpButton, popup.translatesAutoresizingMaskIntoConstraints else { continue }
            popup.controlSize = .regular
            popup.font = .systemFont(ofSize: NSFont.systemFontSize)
            popup.translatesAutoresizingMaskIntoConstraints = false
            // The items of both filters are the ones of the nib, in the language of the application: nothing fills
            // either menu later, so the widest of them is known here, once the font is the one they are drawn in.
            let attributes: [NSAttributedString.Key: Any] = [.font: popup.font ?? .systemFont(ofSize: NSFont.systemFontSize)]
            widths += popup.itemArray.filter { !$0.isSeparatorItem && !$0.isHidden }
                .map { NSAttributedString(string: $0.title, attributes: attributes).size().width }
            NSLayoutConstraint.activate([
                popup.leadingAnchor.constraint(equalTo: view.leadingAnchor), popup.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                popup.topAnchor.constraint(equalTo: view.topAnchor), popup.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
            popups.append(popup)
        }
        for popup in popups { popup.widthAnchor.constraint(equalToConstant: filterWidth(itemWidths: widths)).isActive = true }
    }

    /// The height of each of the two rows of the toolbar's filters and search.
    /// The toolbar grows to the highest of its items and centres the others.
    static let toolbarRowHeight: CGFloat = 24

    /// `rows` one above the other in `view`, as wide as it, each in the middle
    /// of a row of the toolbar: the rows of two items are on the same lines.
    private static func installRows(_ rows: [NSView], in view: NSView) {
        view.heightAnchor.constraint(equalToConstant: CGFloat(rows.count) * toolbarRowHeight).isActive = true
        for (index, row) in rows.enumerated() {
            row.translatesAutoresizingMaskIntoConstraints = false
            if row.superview !== view { view.addSubview(row) }
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                row.centerYAnchor.constraint(equalTo: view.topAnchor, constant: (CGFloat(index) + 0.5) * toolbarRowHeight)
            ])
        }
        view.setFrameSize(view.fittingSize)
    }

    /// The least width of a filter's pop-up, the one it had whatever its items.
    static let filterMinimumWidth: CGFloat = 124
    /// What a pop-up of the regular size needs in a toolbar beside the title it draws, for its bezel and its arrows.
    static let filterTitleMargin: CGFloat = 26

    /// The width of a filter's pop-up: its widest item in whole points and the margin, so that no item is cut
    /// when it is the chosen one, and never less than the least width. A fixed width cut «Все модальности»,
    /// which needs 137 points, and «Todas las modalidades», which needs 164.
    static func filterWidth(itemWidths: [CGFloat]) -> CGFloat {
        max(filterMinimumWidth, (itemWidths.max() ?? 0).rounded(.up) + filterTitleMargin)
    }

    /// The widths of the search field in the toolbar: the one it has while the toolbar has room, and the least
    /// it is taken down to before an item goes to the overflow menu.
    static let searchFieldWidths: ClosedRange<CGFloat> = 160...180

    @objc(prepareSearchView:)
    public static func prepareSearchView(_ view: NSView) {
        guard let search = view.subviews.first as? NSSearchField, view.identifier != preparedSearchView else { return }
        view.identifier = preparedSearchView
        let options = Array(view.subviews.dropFirst())
        search.controlSize = .regular
        search.font = .systemFont(ofSize: NSFont.systemFontSize)
        search.translatesAutoresizingMaskIntoConstraints = false
        // A toolbar reads the range of an item from the constraints of its view: the least size they allow is
        // the least the item gets, the greatest the most, and the item has the most while the toolbar has room
        // and comes down to the least before any item leaves for the overflow menu. A width the field prefers
        // at a high priority is no range: the least size that satisfies it is the preferred one, so the field
        // kept its 180 points while items left the toolbar.
        let widest = search.widthAnchor.constraint(lessThanOrEqualToConstant: searchFieldWidths.upperBound)
        widest.priority = .init(NSLayoutConstraint.Priority.required.rawValue - 1)
        NSLayoutConstraint.activate([
            search.widthAnchor.constraint(greaterThanOrEqualToConstant: searchFieldWidths.lowerBound),
            widest
        ])
        for case let button as NSButton in options {
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        // Soundex is under the field and as wide. The result button of the whole database shares its row while
        // there is one, and the field widens with the row when both need more than the field has.
        let row = NSStackView(views: options)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 8
        row.detachesHiddenViews = true
        options.first?.setContentHuggingPriority(.init(1), for: .horizontal)
        installRows([search, row], in: view)
    }

    private static let preparedSearchView = NSUserInterfaceItemIdentifier("HorosDatabaseSearch")

    // MARK: Side columns

    /// The width the sidebar and the History column start at, and come back to.
    @objc public static let defaultColumnWidth: CGFloat = 192
    static let sidebarWidths: ClosedRange<CGFloat> = 160...400
    static let historyWidths: ClosedRange<CGFloat> = 150...400
    /// What a side column leaves the study list, unless the window is too narrow.
    static let minimumStudyListWidth: CGFloat = 400
    /// The sidebar's width as the user last left it.
    @objc public static let sidebarWidthDefaultsKey = "DatabaseSidebarWidth"
    /// The last visible width, independent of the History pane's collapsed frame.
    @objc public static let historyWidthDefaultsKey = DatabasePreferences.databaseHistoryWidth.name

    @MainActor private final class HistoryWidthState {
        let initialWidth = CGFloat(PreferencesSource.process.preferences[DatabasePreferences.databaseHistoryWidth])
        var restored = false
    }
    private static let historyWidthStates = NSMapTable<NSSplitView, HistoryWidthState>.weakToStrongObjects()

    /// The widest a side column can be: its range's top, what leaves the study
    /// list its minimum, and never more than half of what there is.
    static func maximumWidth(in range: ClosedRange<CGFloat>, available: CGFloat) -> CGFloat {
        max(0, min(max(range.lowerBound, min(range.upperBound, available - minimumStudyListWidth)), available / 2))
    }

    static func minimumWidth(in range: ClosedRange<CGFloat>, available: CGFloat) -> CGFloat {
        max(0, min(range.lowerBound, available / 2))
    }

    /// A side column's width kept within its limits; a width that is not one
    /// (zero, infinite, not a number) is the default.
    static func columnWidth(_ proposed: CGFloat, in range: ClosedRange<CGFloat>, available: CGFloat) -> CGFloat {
        let wanted = proposed.isFinite && proposed > 0 ? proposed : defaultColumnWidth
        return min(max(wanted, minimumWidth(in: range, available: available)), maximumWidth(in: range, available: available))
    }

    @objc(sidebarWidth:available:)
    public static func sidebarWidth(_ proposed: CGFloat, available: CGFloat) -> CGFloat {
        columnWidth(proposed, in: sidebarWidths, available: available)
    }

    @objc(historyWidth:available:)
    public static func historyWidth(_ proposed: CGFloat, available: CGFloat) -> CGFloat {
        columnWidth(proposed, in: historyWidths, available: available)
    }

    /// Where the sidebar's divider may go: the sidebar's width range.
    @objc(sidebarDividerLimitsForAvailable:)
    public static func sidebarDividerLimits(available: CGFloat) -> NSRange {
        let low = minimumWidth(in: sidebarWidths, available: available)
        let high = maximumWidth(in: sidebarWidths, available: available)
        return NSRange(location: Int(low.rounded(.up)), length: Int(max(0, high - low).rounded(.down)))
    }

    /// Where the History column's divider may go, measured from the left.
    @objc(historyDividerLimitsForAvailable:)
    public static func historyDividerLimits(available: CGFloat) -> NSRange {
        let low = available - maximumWidth(in: historyWidths, available: available)
        let high = available - minimumWidth(in: historyWidths, available: available)
        return NSRange(location: Int(low.rounded(.up)), length: Int(max(0, high - low).rounded(.down)))
    }

    /// The nib also autosaved the drawer and History splits through AppKit,
    /// which restored its own frames over the controller's.
    @objc(prepareColumnsOfDrawer:comparative:)
    public static func prepareColumns(drawer: NSSplitView?, comparative: NSSplitView?) {
        drawer?.autosaveName = nil
        comparative?.autosaveName = nil
        if let comparative {
            historyWidthStates.setObject(HistoryWidthState(), forKey: comparative)
        }
    }

    private static let minimumStudyListHeight: CGFloat = 60

    /// The study list above the thumbnails, as the window left it. The nib also
    /// autosaved this split through AppKit, which restored a list dragged to
    /// nothing collapsed at every launch, over the controller's frames. A list
    /// left collapsed, or thinner than a few rows, is shown again.
    static func restoreStudyList(in split: NSSplitView?) {
        guard let split else { return }
        split.autosaveName = nil
        split.restoreDefault("SplitHorz2")
        guard split.subviews.count > 1 else { return }
        let list = split.subviews[0], saved = list.frame.height
        if list.isHidden || split.isSubviewCollapsed(list) || saved < minimumStudyListHeight {
            list.isHidden = false
            layStudyList(in: split, height: saved)
        }
        if PreferencesSource.process.preferences[previewsHidden] { hidePreviews(in: split) }
    }

    /// The study list `height` high and the pane below it with the rest: half
    /// each when that leaves either too little.
    private static func layStudyList(in split: NSSplitView, height proposed: CGFloat) {
        let available = max(0, split.bounds.height - split.dividerThickness)
        let fits = proposed >= minimumStudyListHeight && proposed <= available - minimumStudyListHeight
        let height = fits ? proposed : (available / 2).rounded()
        split.subviews[0].frame = NSRect(x: 0, y: 0, width: split.bounds.width, height: height)
        split.subviews[1].frame = NSRect(x: 0, y: height + split.dividerThickness, width: split.bounds.width, height: available - height)
        split.adjustSubviews()
    }

    // MARK: The pane of the series and the preview

    private static let previewsHidden = PreferenceKey<Bool>("SplitPreviewsHidden")
    private static let previewsHeight = PreferenceKey<Double>("DatabasePreviewsHeight")

    /// Whether the pane at `index` is in sight: no without the split or the pane.
    static func isPaneShown(_ index: Int, in split: NSSplitView?) -> Bool {
        guard let split, split.subviews.indices.contains(index) else { return false }
        let pane = split.subviews[index]
        return !pane.isHidden && !split.isSubviewCollapsed(pane)
    }

    private static func hidePreviews(in split: NSSplitView) {
        split.subviews[1].isHidden = true
        split.adjustSubviews()
        // The line of the divider moves with the layout only: it stayed across the list, where the divider had been.
        split.needsLayout = true
    }

    /// Hides the series and the preview under the study list, which takes
    /// their place, or shows them again as high as they were.
    static func togglePreviews(in split: NSSplitView?) {
        guard let split, split.subviews.count > 1 else { return }
        let previews = split.subviews[1], preferences = PreferencesSource.process.preferences
        if isPaneShown(1, in: split) {
            preferences.set(Double(previews.frame.height), for: previewsHeight)
            hidePreviews(in: split)
        } else {
            previews.isHidden = false
            layStudyList(in: split, height: split.bounds.height - split.dividerThickness - CGFloat(preferences[previewsHeight]))
        }
        preferences.set(!isPaneShown(1, in: split), for: previewsHidden)
    }

    /// The heights and whether the lower pane is hidden, for the next launch.
    static func saveStudyList(in split: NSSplitView?) {
        guard let split else { return }
        split.saveDefault("SplitHorz2")
        PreferencesSource.process.preferences.set(!isPaneShown(1, in: split), for: previewsHidden)
    }

    /// Restore after the generic split frames and visibility flags. Resize
    /// notifications during startup must not replace the user's saved width.
    @objc(restoreHistoryWidthIn:)
    public static func restoreHistoryWidth(in split: NSSplitView?) {
        guard let split, split.isVertical, split.subviews.count > 1 else { return }
        let state = historyWidthStates.object(forKey: split) ?? HistoryWidthState()
        historyWidthStates.setObject(state, forKey: split)
        let right = split.subviews[1]
        if !right.isHidden && !split.isSubviewCollapsed(right) {
            let available = max(0, split.bounds.width - split.dividerThickness)
            right.setFrameSize(NSSize(width: historyWidth(state.initialWidth, available: available), height: right.frame.height))
            split.resizeSubviews(withOldSize: split.bounds.size)
        }
        state.restored = true
        saveHistoryWidth(in: split)
    }

    static func saveHistoryWidth(in split: NSSplitView?) {
        guard let split, split.isVertical, split.subviews.count > 1,
              historyWidthStates.object(forKey: split)?.restored == true else { return }
        let right = split.subviews[1]
        let width = right.frame.width
        guard !right.isHidden, !split.isSubviewCollapsed(right), width.isFinite, width > 0 else { return }
        PreferencesSource.process.preferences.set(Double(width), for: DatabasePreferences.databaseHistoryWidth)
    }

    @objc(prepareSidebar:)
    public static func prepareSidebar(_ split: NSSplitView) {
        // The nib also autosaved this split through AppKit. Use the controller's
        // SplitAlbums geometry only, so a second restore cannot collapse it later.
        split.autosaveName = nil
        for pane in split.subviews {
            let content: NSView
            if let box = pane as? NSBox {
                box.contentViewMargins = .zero
                content = box.contentView ?? box
            } else {
                content = pane
            }
            for case let scroll as NSScrollView in content.subviews {
                scroll.autoresizingMask = [.width, .height]
                scroll.frame = content.bounds
                (scroll as? DatabaseSidebarScrollView)?.reserveHeaderSpace()
            }
        }
    }

    @objc(minimumPaneHeightInSplit:atIndex:)
    public static func minimumPaneHeight(in split: NSSplitView, at index: Int) -> CGFloat {
        guard split.subviews.indices.contains(index) else { return 0 }
        let minima = split.subviews.indices.map { $0 == 0 ? CGFloat(160) : CGFloat(80) }
        let available = max(0, split.bounds.height - CGFloat(split.subviews.count - 1) * split.dividerThickness)
        return minima[index] * min(1, available / minima.reduce(0, +))
    }

    @objc(layoutSidebar:)
    public static func layoutSidebar(_ split: NSSplitView) {
        let panes = split.subviews
        guard !panes.isEmpty else { return }
        let divider = split.dividerThickness
        let available = max(0, split.bounds.height - CGFloat(panes.count - 1) * divider)
        let minima = panes.indices.map { minimumPaneHeight(in: split, at: $0) }
        let extra = max(0, available - minima.reduce(0, +))
        let valid = panes.enumerated().allSatisfy {
            !$0.element.isHidden && $0.element.frame.height.isFinite && $0.element.frame.height >= minima[$0.offset]
        }
        var weights = panes.enumerated().map {
            valid ? max(0, $0.element.frame.height - minima[$0.offset]) : ($0.offset == 0 ? CGFloat(3) : CGFloat(1))
        }
        if weights.reduce(0, +) == 0 { weights = panes.map { _ in 1 } }
        let totalWeight = weights.reduce(0, +)
        var position: CGFloat = 0
        for (index, pane) in panes.enumerated() {
            let end = index == panes.count - 1 ? split.bounds.height :
                (position + minima[index] + extra * weights[index] / totalWeight).rounded()
            pane.isHidden = false
            pane.frame = NSRect(x: 0, y: position, width: max(0, split.bounds.width), height: max(0, end - position))
            position = end + divider
        }
    }
}

/// Keep the column header outside the scrollable rows, including after a saved
/// scroll offset or scrollRowToVisible puts the first album at document origin.
@objc(HorosDatabaseSidebarScrollView)
public final class DatabaseSidebarScrollView: NSScrollView {
    private var reservesHeader = false

    func reserveHeaderSpace() {
        if let table = documentView as? NSTableView { DatabaseSidebarHeaderView.install(in: table) }
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsetsZero
        contentView.automaticallyAdjustsContentInsets = false
        contentView.contentInsets = NSEdgeInsetsZero
        reservesHeader = true
        tile()
    }

    public override func tile() {
        super.tile()
        guard reservesHeader, let table = documentView as? NSTableView,
              let header = table.headerView, header.superview != nil else { return }
        // A scroller that comes to stay narrows the rows: the column gives its room, or the counts are under it.
        if table.tableColumns.count == 1, table.frame.width > contentView.frame.width + 0.5 { table.sizeLastColumnToFit() }
        let headerFrame = header.convert(header.bounds, to: self)
        var frame = contentView.frame
        guard frame.intersects(headerFrame) else { return }
        if isFlipped {
            let bottom = frame.maxY
            frame.origin.y = min(bottom, headerFrame.maxY)
            frame.size.height = max(0, bottom - frame.minY)
        } else {
            frame.size.height = max(0, min(frame.maxY, headerFrame.minY) - frame.minY)
        }
        contentView.frame = frame
        contentView.scroll(to: contentView.constrainBoundsRect(contentView.bounds).origin)
    }
}

/// The title of a sidebar pane (Albums, Sources, Activity), which the nib
/// draws as the column header of the pane's table. It only names the pane:
/// the column has no sort and no action, so the header must not look like a
/// control. It takes no clicks, keeps no hover or resize tracking, and the
/// column can be neither resized, reordered nor selected from it.
@MainActor
@objc(HorosDatabaseSidebarHeaderView)
final class DatabaseSidebarHeaderView: NSTableHeaderView {
    static func install(in table: NSTableView) {
        guard let current = table.headerView, !(current is DatabaseSidebarHeaderView) else { return }
        let header = DatabaseSidebarHeaderView(frame: current.frame)
        header.autoresizingMask = current.autoresizingMask
        header.menu = current.menu
        table.headerView = header
        // The square over a permanent scroller goes on with the title: it had a colour of its own beside it.
        table.cornerView = DatabaseSidebarCornerView(frame: NSRect(x: 0, y: 0, width: 16, height: current.frame.height))
        table.allowsColumnResizing = false
        table.allowsColumnReordering = false
        table.allowsColumnSelection = false
        // The single column still follows the pane's width, but not the mouse.
        for column in table.tableColumns { column.resizingMask.remove(.userResizingMask) }
    }

    /// The background of the title, the same in the square beside it: the one
    /// AppKit gives a column header is another layer of the scroll view, which
    /// ends with the columns. A line parts it from the rows.
    static func drawBackground(in view: NSView) {
        let bounds = view.bounds
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.minX, y: bounds.maxY - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
    }

    /// The title alone. The header drew the divider that ends a column too, a
    /// line at the edge of the only one there is.
    override func draw(_ dirtyRect: NSRect) {
        guard let title = tableView?.tableColumns.first?.headerCell else { return }
        Self.drawBackground(in: self)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: title.stringValue, attributes: [
            .font: title.font ?? .systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.headerTextColor, .paragraphStyle: paragraph])
        let height = min(bounds.height, text.size().height.rounded(.up))
        text.draw(with: NSRect(x: bounds.minX + 4, y: bounds.midY - height / 2, width: max(0, bounds.width - 8), height: height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func mouseEntered(with event: NSEvent) {}
    override func mouseExited(with event: NSEvent) {}
    override func mouseMoved(with event: NSEvent) {}
    override func resetCursorRects() {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
    }
}

/// The square beside a pane's title, over a scroller that is always shown.
private final class DatabaseSidebarCornerView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { DatabaseSidebarHeaderView.drawBackground(in: self) }
}
