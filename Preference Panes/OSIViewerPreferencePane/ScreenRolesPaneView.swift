//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.


import AppKit
import IsiXImaging
import IsiXPreferences

/// What each screen is for, in the Windows & Screens pane: the arrangement of
/// the screens as they stand on the desk, a row for each with the screen of
/// the database (one) and those of the 2D viewers (one or more), and the
/// preferences that depend on the two.
///
/// The texts come from the catalog in every language: the nib only gives the
/// view its place. The pane asks for the content once its nib is loaded, and
/// mirrors it with the rest where the language is written from right to left.
@objc(IsiXScreenRolesPaneView)
final class ScreenRolesPaneView: NSView {
    private static let arrangementSize = NSSize(width: 210, height: 116)
    private static let rowHeight: CGFloat = 24
    private static let headerHeight: CGFloat = 20
    private static let gap: CGFloat = 14

    /// One row: a screen and its two controls.
    private struct Row {
        let id: String
        let database: NSButton
        let viewers: NSButton
    }

    private let arrangement = O2ScreensPrefsView(frame: NSRect(origin: .zero, size: ScreenRolesPaneView.arrangementSize))
    private let scroll = NSScrollView()
    private let document = ScreenRolesRowsView()
    private let note = ScreenRolesPaneView.smallText("", wraps: true)
    private let hides = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let last = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let lastHelp = ScreenRolesPaneView.smallText("", wraps: false)
    private var rows: [Row] = []
    private var shown: [ScreenRolesStore.Connected] = []
    /// The widths of the columns after the name: the database, the viewers.
    private var columns: (database: CGFloat, viewers: CGFloat) = (0, 0)
    private var observers: [any NSObjectProtocol] = []

    private var keeper: DatabaseWindowKeeper { PreferencesSource.process.processGraph.databaseWindowKeeper }

    override var isFlipped: Bool { true }

    // MARK: - Content

    /// Fills the view, once.
    func loadContent() {
        guard observers.isEmpty else { return }
        // Its rows say the same to VoiceOver, control by control.
        arrangement.setAccessibilityElement(false)
        addSubview(arrangement)

        let screenHeader = Self.header(NSLocalizedString("Screen", comment: "Windows & Screens pane: header of the names of the screens"))
        let databaseHeader = Self.header(NSLocalizedString("Database", comment: ""))
        let viewersHeader = Self.header(NSLocalizedString("2D Viewers", comment: "Windows & Screens pane: header of the screens the 2D viewers use"))
        columns = (max(databaseHeader.frame.width, 60) + 16, max(viewersHeader.frame.width, 60) + 16)
        let table = NSRect(x: Self.arrangementSize.width + Self.gap, y: 0,
                           width: bounds.width - Self.arrangementSize.width - Self.gap, height: Self.arrangementSize.height)
        let name = table.width - columns.database - columns.viewers
        screenHeader.setFrameOrigin(NSPoint(x: table.minX, y: 0))
        databaseHeader.setFrameOrigin(NSPoint(x: table.minX + name + (columns.database - databaseHeader.frame.width) / 2, y: 0))
        viewersHeader.setFrameOrigin(NSPoint(x: table.maxX - columns.viewers + (columns.viewers - viewersHeader.frame.width) / 2, y: 0))
        for header in [screenHeader, databaseHeader, viewersHeader] { addSubview(header) }

        scroll.frame = NSRect(x: table.minX, y: Self.headerHeight, width: table.width, height: table.height - Self.headerHeight)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        addSubview(scroll)

        var y = Self.arrangementSize.height + 6
        note.frame = NSRect(x: 0, y: y, width: bounds.width, height: 30)
        addSubview(note)
        y = note.frame.maxY + 6

        let defaults = NSUserDefaultsController.shared
        hides.title = NSLocalizedString("Hide the database window while 2D viewers are open", comment: "Windows & Screens pane")
        hides.bind(.value, to: defaults, withKeyPath: "values." + ViewerPreferences.hidesDatabaseWindowWhileReading.name, options: nil)
        let hidesHelp = Self.smallText(NSLocalizedString("It comes back when the last viewer closes, or with File > Show Database Window.",
                                                         comment: "Windows & Screens pane: explains hiding the database window; the menu and its command are named as the menu bar shows them"),
                                       wraps: false)
        y = place(hides, hidesHelp, at: y)

        last.title = NSLocalizedString("When arranging windows, use the database screen last", comment: "Windows & Screens pane")
        last.bind(.value, to: defaults, withKeyPath: "values." + ViewerPreferences.usesDatabaseScreenLast.name, options: nil)
        lastHelp.stringValue = NSLocalizedString("With fewer windows than selected screens, the database screen stays free.",
                                                 comment: "Windows & Screens pane: explains using the database screen last")
        _ = place(last, lastHelp, at: y)

        let center = NotificationCenter.default
        for name in [NSApplication.didChangeScreenParametersNotification, NSWindow.didChangeScreenNotification, UserDefaults.didChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard Thread.isMainThread, let self else { return }
                MainActor.assumeIsolated { self.refreshSoon() }
            })
        }
        refresh()
    }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// A checkbox and what explains it; returns where the next one goes.
    private func place(_ check: NSButton, _ help: NSTextField, at y: CGFloat) -> CGFloat {
        check.sizeToFit()
        check.setFrameOrigin(NSPoint(x: 0, y: y))
        check.setAccessibilityHelp(help.stringValue)
        help.frame = NSRect(x: 20, y: check.frame.maxY + 1, width: bounds.width - 20, height: 15)
        addSubview(check)
        addSubview(help)
        return help.frame.maxY + 6
    }

    private static func header(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.sizeToFit()
        return label
    }

    private static func smallText(_ text: String, wraps: Bool) -> NSTextField {
        let label = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        // One side and not the natural one, which the mirror of the pane leaves where it is.
        label.alignment = .left
        label.isSelectable = false
        return label
    }

    // MARK: - Rows

    private func makeRows(_ connected: [ScreenRolesStore.Connected]) {
        document.subviews.forEach { $0.removeFromSuperview() }
        let width = scroll.frame.width
        document.setFrameSize(NSSize(width: width, height: CGFloat(connected.count) * Self.rowHeight))
        let names = O2ScreensPrefsView.titles(of: connected.map(\.screen))
        rows = zip(connected, names).enumerated().map { index, entry in
            let (screen, name) = entry
            let title = index == 0
                ? String(format: NSLocalizedString("%@ (main screen)", comment: "Windows & Screens pane: the name of the screen with the menu bar"), name) : name
            let y = CGFloat(index) * Self.rowHeight
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12)
            label.alignment = .left
            // The end says which one is the main screen, or tells two of the same name apart.
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = title
            label.frame = NSRect(x: 0, y: y + 4, width: width - columns.database - columns.viewers - 4, height: 17)
            document.addSubview(label)

            // Side by side in one view with one action, the radio buttons are one group, which the arrow keys go through.
            let database = NSButton(radioButtonWithTitle: "", target: self, action: #selector(chooseDatabase(_:)))
            let viewers = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleViewers(_:)))
            database.setAccessibilityLabel(String(format: NSLocalizedString("Database window on %@", comment: "VoiceOver: a screen's radio button; the name of the screen"), title))
            viewers.setAccessibilityLabel(String(format: NSLocalizedString("2D viewers on %@", comment: "VoiceOver: a screen's checkbox; the name of the screen"), title))
            for (button, middle) in [(database, width - columns.viewers - columns.database / 2), (viewers, width - columns.viewers / 2)] {
                button.imagePosition = .imageOnly
                button.tag = index
                button.sizeToFit()
                button.setFrameOrigin(NSPoint(x: middle - button.frame.width / 2, y: y + (Self.rowHeight - button.frame.height) / 2))
                document.addSubview(button)
            }
            return Row(id: screen.id, database: database, viewers: viewers)
        }
        // The pane mirrors the first rows with everything else.
        if !shown.isEmpty, PaneMirror.isNeeded() { PaneMirror.mirror(contentsOf: document) }
        shown = connected
        window?.recalculateKeyViewLoop()
    }

    private var isRefreshing = false

    /// After what changed has been answered: the window keeper hears of new
    /// screens by the same notification.
    private func refreshSoon() {
        guard !isRefreshing else { return }
        isRefreshing = true
        DispatchQueue.main.async { [weak self] in
            self?.isRefreshing = false
            self?.refresh()
        }
    }

    private func refresh() {
        let screens = keeper.screens
        let roles = screens.roles, ids = screens.ids, on = screens.windowOn
        guard !ids.isEmpty else { return }
        if screens.connected != shown { makeRows(screens.connected) }

        let database = roles.databaseScreen(connected: ids, windowOn: on)
        let used = roles.viewerScreens(connected: ids, windowOn: on)
        let needed = NSLocalizedString("The 2D viewers need at least one screen. To clear this one, select another one first.",
                                       comment: "Windows & Screens pane: why the checkbox of the only screen of the 2D viewers cannot be cleared")
        for row in rows {
            let isLast = used.contains(row.id) && !roles.mayExclude(row.id, connected: ids, windowOn: on)
            row.database.state = row.id == database ? .on : .off
            row.database.isEnabled = ids.count > 1
            row.viewers.state = used.contains(row.id) ? .on : .off
            row.viewers.isEnabled = !isLast
            row.viewers.toolTip = isLast && ids.count > 1 ? needed : nil
            row.viewers.setAccessibilityHelp(isLast && ids.count > 1 ? needed : nil)
        }

        var notes: [String] = []
        if ids.count == 1 {
            notes.append(NSLocalizedString("The only connected screen shows the database and the 2D viewers.", comment: "Windows & Screens pane"))
        } else if used.count == 1 {
            notes.append(needed)
        }
        if let chosen = roles.database, !ids.contains(chosen) {
            notes.append(NSLocalizedString("The screen chosen for the database is not connected. The database window returns to it when it is connected again.",
                                           comment: "Windows & Screens pane"))
        }
        note.stringValue = notes.joined(separator: " ")

        let offersLast = roles.offersDatabaseScreenLast(connected: ids, windowOn: on)
        last.isHidden = !offersLast
        lastHelp.isHidden = !offersLast
        arrangement.needsDisplay = true
    }

    // MARK: - Actions

    @objc private func chooseDatabase(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        keeper.choose(rows[sender.tag].id)
        refresh()
    }

    @objc private func toggleViewers(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        keeper.setViewers(sender.state == .on, on: rows[sender.tag].id)
        // The checkbox shows what was kept.
        refresh()
    }
}

/// The rows of the screens, from the top.
private final class ScreenRolesRowsView: NSView {
    override var isFlipped: Bool { true }
}
