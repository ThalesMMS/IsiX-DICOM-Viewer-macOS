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

/// Hides the database window while 2D viewers are open, for those who ask for
/// it in the Windows & Screens pane, by IsiXImaging's DatabaseWindowHiding.
///
/// It looks at the windows once the event that changed them is over, never in
/// the middle of it: opening a study closes and orders windows many times
/// before the last one is there. A window hidden here comes back when no viewer
/// is on screen, however the last one went, so that a viewer that failed to
/// open cannot leave the application without a window.
@MainActor final class DatabaseWindowDuringReading {
    /// How long there must be no viewer before the window comes back: one
    /// study may still be giving way to another.
    private static let returnDelay: TimeInterval = 0.3

    private let processGraph: ProcessGraph
    private weak var window: NSWindow?
    private unowned let keeper: DatabaseWindowKeeper

    private var hiding = DatabaseWindowHiding<ObjectIdentifier>()
    private var isWaitingToSettle = false
    private var pendingReturn: Timer?
    private var observers: [any NSObjectProtocol] = []

    init(processGraph: ProcessGraph, window: NSWindow, keeper: DatabaseWindowKeeper) {
        self.processGraph = processGraph
        self.window = window
        self.keeper = keeper
        let names = [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                     NSWindow.didEndSheetNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSApplication.didUnhideNotification, UserDefaults.didChangeNotification]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                // The preferences post on the thread that wrote them; the pane writes on the main one.
                guard Thread.isMainThread, let self else { return }
                MainActor.assumeIsolated { self.settleSoon() }
            }
        }
    }

    private var hides: Bool {
        processGraph.preferences[ViewerPreferences.hidesDatabaseWindowWhileReading]
    }

    /// Settles at the next turn of the run loop, in its default mode: not
    /// while a modal window or a menu is waited for.
    private func settleSoon() {
        guard !isWaitingToSettle, hides || hiding.hidWindow else { return }
        isWaitingToSettle = true
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.isWaitingToSettle = false
                self.settle(isReturnDue: false)
            }
        }
    }

    private func settle(isReturnDue: Bool) {
        // Every window of a hidden application is out of sight.
        guard let window, !NSApp.isHidden else { return }
        let viewers = viewersOnScreen

        if viewers.isEmpty, hides, hiding.hidWindow, !window.isVisible, !isReturnDue {
            // A return already awaited keeps its time: what goes on meanwhile must not put it off again and again.
            guard pendingReturn?.isValid != true else { return }
            pendingReturn = Timer.scheduledTimer(withTimeInterval: Self.returnDelay, repeats: false) { [weak self] _ in
                guard let self else { return }
                MainActor.assumeIsolated { self.settle(isReturnDue: true) }
            }
            return
        }
        pendingReturn?.invalidate()
        pendingReturn = nil

        switch hiding.settle(viewers: viewers, hides: hides, window: state(of: window)) {
        case .none: break
        case .hide: window.orderOut(nil)
        case .show: show(window)
        }
    }

    /// The 2D viewers with a window on screen, in the Dock or in full screen.
    private var viewersOnScreen: Set<ObjectIdentifier> {
        Set((processGraph.viewerRegistry.viewers ?? []).filter { viewer in
            guard viewer.isWindowLoaded, let window = viewer.window else { return false }
            return window.isVisible || window.isMiniaturized || viewer.fullScreenON()
        }.map { ObjectIdentifier($0) })
    }

    private func state(of window: NSWindow) -> DatabaseWindowHiding<ObjectIdentifier>.Window {
        if window.attachedSheet != nil { return .asking }
        if window.styleMask.contains(.fullScreen) { return .fullScreen }
        if window.isMiniaturized { return .miniaturized }
        return window.isVisible ? .shown : .hidden
    }

    /// Brings the window back on its screen: in front, or behind the window
    /// the user is working in.
    private func show(_ window: NSWindow) {
        keeper.placeForShowing()
        if let key = NSApp.keyWindow, key !== window, key.isVisible, !(key is NSPanel) {
            window.order(.below, relativeTo: key.windowNumber)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
    }
}
