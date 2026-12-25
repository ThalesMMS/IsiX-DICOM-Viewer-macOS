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

/// The end of the launch, and what waits for it to be shown.
///
/// A link may be what launched the application, and it is handed over only as
/// the launch ends. A modal window asked for during the launch, while the main
/// nib loads, would keep that link waiting for an answer with it. Such a
/// window is given here instead: it is kept until the launch has ended and
/// then run from the main run loop, not from the main queue or the main actor,
/// which the link's request uses and which go on being served while the
/// window is unanswered.
///
/// Once the launch has ended nothing is kept: the caller shows its window
/// where it is, as it did.
@MainActor
enum LaunchEnd {
    /// Whether the launch has ended.
    private(set) static var reached = false

    /// What waits, in the order it was asked for, each under its name.
    private static var waiting: [(name: String, show: @MainActor @Sendable () -> Void)] = []

    /// Keeps `show` for the end of the launch and answers true; false once the
    /// launch has ended, when the caller goes on by itself. What is asked for
    /// again under a name that already waits is kept once.
    static func keeps(_ name: String, _ show: @escaping @MainActor @Sendable () -> Void) -> Bool {
        guard !reached else { return false }
        if !waiting.contains(where: { $0.name == name }) {
            waiting.append((name, show))
        }
        return true
    }

    /// The launch has ended: what waited is run from the main run loop, one
    /// after the other in the order it was asked for, after this returns.
    static func reach() {
        guard !reached else { return }
        reached = true
        let kept = waiting.map(\.show)
        waiting = []
        guard !kept.isEmpty else { return }
        onMainRunLoop {
            for show in kept { show() }
        }
    }
}

/// The window a launch leaves on the screen, when a modal session ran before the
/// application did: that of the upgrade of an index, or an alert.
///
/// macOS keeps the windows of an application that is being launched off the screen
/// until it has become active, or a modal session begins. A session during the launch
/// uses that up: a window ordered in after it counts as visible and is on no screen,
/// however it is ordered, until the user activates the application. The beginning of
/// another session, of a panel nobody sees and with no event served, lets it through,
/// behind the windows of the application in front and without activating this one.
@MainActor
enum LaunchedWindow {
    /// Looks at `window` once what the launch drew has had the time to arrive.
    static func checkSoon(_ window: NSWindow?) {
        RunLoop.main.add(Timer(timeInterval: 0.5, repeats: false) { [weak window] _ in
            MainActor.assumeIsolated { bringToScreen(window) }
        }, forMode: .common)
    }

    private static func isOnScreen(_ window: NSWindow) -> Bool {
        let found = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber)) as? [[String: Any]]
        return found?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    private static func bringToScreen(_ window: NSWindow?) {
        // An alert open now has let the windows through already.
        guard let window, window.isVisible, window.isOnActiveSpace, NSApp.modalWindow == nil, !isOnScreen(window) else { return }
        NSLog("---- the window of the launch is not on the screen: it is shown now")
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        NSApp.endModalSession(NSApp.beginModalSession(for: panel))
        panel.orderOut(nil)
        if NSApp.isActive { window.makeKey() }
    }
}
