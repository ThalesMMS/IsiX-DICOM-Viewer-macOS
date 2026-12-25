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

/// The three buttons at the lower left corner of the database window that show
/// or hide the panes around the study list: the albums, sources and activity
/// on its left, the series and the preview under it, and the patient's history
/// on its right. Each is in the accent colour while its pane is shown.
///
/// The nib has one button there, for the first of the panes; these take its
/// place, and the status line beside it gives them its room.
@MainActor final class DatabasePanelButtons: NSView {
    private enum Pane: Int, CaseIterable {
        case sidebar, previews, history

        var symbol: String {
            switch self {
            case .sidebar: "sidebar.left"
            case .previews: "rectangle.bottomthird.inset.filled"
            case .history: "sidebar.right"
            }
        }

        var title: String {
            switch self {
            case .sidebar: NSLocalizedString("Albums & Sources", comment: "")
            case .previews: NSLocalizedString("Series", comment: "")
            case .history: NSLocalizedString("History", comment: "")
            }
        }

        var help: String {
            switch self {
            case .sidebar: NSLocalizedString("Show or hide the albums, sources and activity", comment: "Tool tip of a button of the database window")
            case .previews: NSLocalizedString("Show or hide the series and the preview", comment: "Tool tip of a button of the database window")
            case .history: NSLocalizedString("Show or hide the patient's history", comment: "Tool tip of a button of the database window")
            }
        }
    }

    private static let buttonSize = NSSize(width: 24, height: 17)

    private weak var browser: BrowserController?
    private var buttons: [NSButton] = []
    private var hiding: [NSKeyValueObservation] = []

    /// Puts the buttons in `bar`, the split view under the panes, in the place
    /// of the nib's button.
    static func install(in bar: NSView?, browser: BrowserController) {
        guard let side = bar?.subviews.first, let former = side.subviews.first(where: {
            ($0 as? NSButton)?.action == #selector(BrowserController.drawerToggle(_:))
        }) else { return }
        let panel = DatabasePanelButtons(browser: browser)
        panel.setFrameOrigin(former.frame.origin)
        let added = panel.frame.maxX - former.frame.maxX
        for line in side.subviews where line.frame.minX >= former.frame.maxX {
            line.frame = NSRect(x: line.frame.minX + added, y: line.frame.minY, width: max(0, line.frame.width - added), height: line.frame.height)
        }
        side.replaceSubview(former, with: panel)
        panel.refresh()
    }

    private init(browser: BrowserController) {
        self.browser = browser
        super.init(frame: NSRect(x: 0, y: 0, width: Self.buttonSize.width * CGFloat(Pane.allCases.count), height: Self.buttonSize.height))
        autoresizingMask = [.maxXMargin, .maxYMargin]
        for pane in Pane.allCases {
            let button = NSButton(image: NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title) ?? NSImage(),
                                  target: self, action: #selector(pressed(_:)))
            button.setButtonType(.toggle)
            button.isBordered = false
            button.imageScaling = .scaleProportionallyDown
            button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            button.tag = pane.rawValue
            button.toolTip = pane.help
            button.setAccessibilityLabel(pane.title)
            button.frame = NSRect(origin: NSPoint(x: CGFloat(pane.rawValue) * Self.buttonSize.width, y: 0), size: Self.buttonSize)
            addSubview(button)
            buttons.append(button)
        }
        // A pane is hidden by its divider, by the menus and by Restore Views too, not all of which resize the panes.
        for split in [browser.horos_splitDrawer, browser.horos_splitViewHorz, browser.horos_splitComparative] {
            guard let split else { continue }
            NotificationCenter.default.addObserver(self, selector: #selector(panesChanged(_:)), name: NSSplitView.didResizeSubviewsNotification, object: split)
            hiding += split.subviews.map { pane in
                pane.observe(\.isHidden) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code only") }

    private func isShown(_ pane: Pane) -> Bool {
        switch pane {
        case .sidebar: DatabaseBrowserLayout.isPaneShown(0, in: browser?.horos_splitDrawer)
        case .previews: DatabaseBrowserLayout.isPaneShown(1, in: browser?.horos_splitViewHorz)
        case .history: DatabaseBrowserLayout.isPaneShown(BrowserController.horizontalHistory() ? 0 : 1, in: browser?.horos_splitComparative)
        }
    }

    private func refresh() {
        for (button, pane) in zip(buttons, Pane.allCases) {
            let shown = isShown(pane)
            button.state = shown ? .on : .off
            button.contentTintColor = shown ? .controlAccentColor : .secondaryLabelColor
        }
    }

    @objc private func panesChanged(_ notification: Notification) { refresh() }

    @objc private func pressed(_ sender: NSButton) {
        switch Pane(rawValue: sender.tag) {
        case .sidebar: browser?.drawerToggle(sender)
        case .previews: DatabaseBrowserLayout.togglePreviews(in: browser?.horos_splitViewHorz)
        case .history: browser?.comparativeToggle(sender)
        case nil: break
        }
        refresh()
    }
}
