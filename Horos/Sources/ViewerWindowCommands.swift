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

@MainActor
final class ViewerWindowCommands: NSObject, NSMenuItemValidation {
    static let shared = ViewerWindowCommands()

    static func install() {
        var parent: NSMenu?
        guard let anchor = ViewerROIInterchange.findItem(NSApp.mainMenu, #selector(AppController.tileWindows(_:)), &parent),
              let menu = parent, !menu.items.contains(where: { $0.target === shared }) else { return }
        let item = menu.insertItem(withTitle: NSLocalizedString("Show 2D Viewer Toolbar", comment: "Window menu"),
                                   action: #selector(toggleViewerToolbar(_:)), keyEquivalent: "", at: menu.index(of: anchor))
        item.target = shared
        let compact = menu.insertItem(withTitle: NSLocalizedString("Hide Tiled Viewer Titles", comment: "Window menu"),
                                      action: #selector(toggleViewerTitles(_:)), keyEquivalent: "", at: menu.index(of: anchor))
        compact.target = shared
        MenuShortcutCatalog.applyStoredAssignments(from: PreferencesSource.process.preferences, to: [menu])
    }

    private var viewers: [ViewerController] {
        (ViewerController.get2DViewers() as? [ViewerController] ?? []).filter { !$0.windowWillClose() }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let titles = menuItem.action == #selector(toggleViewerTitles(_:))
        menuItem.state = (titles ? compact : !ToolbarPolicy.viewerToolbarHidden) ? .on : .off
        if titles && !compact && !viewers.contains(where: { $0.window?.toolbar?.isVisible != true }) { return false }
        return !viewers.isEmpty && !viewers.contains {
            $0.fullScreenON() || $0.horos_toolbar?.customizationPaletteIsRunning == true
        }
    }

    @objc func toggleViewerToolbar(_ sender: Any?) {
        let open = viewers
        guard !open.isEmpty, !open.contains(where: { $0.fullScreenON() }) else { return }
        let before = NSScreen.screens.map { ($0, ViewerWindowArranger.usefulRect(for: $0, showFloatingWindows: true)) }
        ToolbarPolicy.viewerToolbarHidden.toggle()
        let hidden = ToolbarPolicy.viewerToolbarHidden
        for viewer in open {
            guard let window = viewer.window else { continue }
            if let toolbar = window.toolbar {
                let frame = window.frame
                toolbar.isVisible = !hidden
                window.setFrame(frame, display: true)
            } else {
                if hidden { viewer.toolbarPanel?.window?.orderOut(self) }
                if let (screen, old) = before.first(where: { $0.0 === window.screen }) {
                    let new = ViewerWindowArranger.usefulRect(for: screen, showFloatingWindows: true)
                    let frame = DetachedToolbarPanelPlacement.adjusting(window.frame, from: old, to: new)
                    if frame != window.frame { window.setFrame(frame, display: true) }
                }
            }
        }
        ThumbnailsListPanel.checkScreenParameters()
        ToolbarPanelController.checkForValidToolbar()
        refreshTitles()
    }

    private var compact = false
    private let saved = NSMapTable<NSWindow, TitleState>.weakToStrongObjects()
    private static let controls: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    private final class TitleState {
        let title: NSWindow.TitleVisibility
        let transparent: Bool
        let extended: Bool
        let hidden: [Bool]
        let movable: Bool

        @MainActor init(_ window: NSWindow) {
            title = window.titleVisibility
            transparent = window.titlebarAppearsTransparent
            extended = window.styleMask.contains(.fullSizeContentView)
            hidden = ViewerWindowCommands.controls.map { window.standardWindowButton($0)?.isHidden ?? true }
            movable = window.isMovable
        }
    }

    @objc func toggleViewerTitles(_ sender: Any?) {
        compact.toggle()
        refreshTitles()
    }

    func refreshTitles() {
        guard compact || saved.count > 0 else { return }
        for viewer in viewers {
            guard let window = viewer.window, window.styleMask.contains(.titled), !viewer.fullScreenON() else { continue }
            let extend = DetachedToolbarPanelPlacement.canExtendImage(
                compact: compact, attachedToolbarVisible: window.toolbar?.isVisible == true,
                fullscreen: window.styleMask.contains(.fullScreen))
            let prior = saved.object(forKey: window)
            guard extend != (prior != nil) else { continue }
            let frame = window.frame
            let original = prior ?? TitleState(window)
            if extend { saved.setObject(original, forKey: window) }
            else { saved.removeObject(forKey: window) }
            let first = window.firstResponder
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                ViewerWindowCommands.changingTitles = true
                defer { ViewerWindowCommands.changingTitles = false }
                if extend || original.extended { window.styleMask.insert(.fullSizeContentView) }
                else { window.styleMask.remove(.fullSizeContentView) }
                window.titlebarAppearsTransparent = extend || original.transparent
                window.titleVisibility = extend ? .hidden : original.title
                window.isMovable = !extend && original.movable
                for (button, hidden) in zip(Self.controls, original.hidden) {
                    window.standardWindowButton(button)?.isHidden = extend || hidden
                }
                if window.frame != frame { window.setFrame(frame, display: false) }
                window.contentView?.layoutSubtreeIfNeeded()
            }
            if let first, first !== window.firstResponder { window.makeFirstResponder(first) }
            viewer.imageView()?.needsDisplay = true
        }
    }

    private(set) static var changingTitles = false
}
