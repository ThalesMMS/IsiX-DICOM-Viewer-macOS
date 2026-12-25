/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit

// ThreadModalForWindowController and NSThread (ModalForWindow) are implemented
// in Swift: the Objective-C names, the selectors and
// <Horos/ThreadModalForWindowController.h> are those of before.
//
// Synchronization: every @synchronized of the Objective-C locks the same thread
// object around the same statements: with HorosObjCException.synchronized where
// the window's views are updated, which may raise, and with
// objc_sync_enter/objc_sync_exit and defer around the thread dictionary. KVO
// observers are added and removed in the same order, and the handler goes to
// the main thread the same way.

/// DLog of N2Debug.h: NSLog in a DEBUG build, otherwise only while N2Debug is
/// active.
fileprivate func threadModalForWindowControllerDLog(_ message: String) {
    #if DEBUG
    NSLog("%@", message)
    #else
    if N2Debug.isActive() { NSLog("%@", message) }
    #endif
}

/// The KVO context of the controller's observations of its thread.
fileprivate let ThreadModalForWindowControllerObservationContext = IdentityToken()

/// When the progress bar is drawn again. Work in a fast loop tells its progress
/// far more often than it is worth drawing.
enum ProgressBarRefresh {
    /// The least time between two values drawn.
    static let interval: TimeInterval = 0.1

    /// Whether what the bar shows is no longer the progress of the work; nil is
    /// a progress that is not known, for which the bar is animated.
    static func isStale(shown: Double?, progress: Double?) -> Bool {
        guard let shown, let progress else { return (shown == nil) != (progress == nil) }
        // The bar goes from 0 to 1, whatever the work tells.
        return min(max(shown, 0), 1) != min(max(progress, 0), 1)
    }

    /// Whether to draw `progress` now, `elapsed` after the last time. The change
    /// between a value and the animated bar never waits: the work that tells it
    /// may tell nothing more until it ends. A value left out is drawn by the
    /// window's timer.
    static func isDue(shown: Double?, progress: Double?, elapsed: TimeInterval) -> Bool {
        (shown == nil) != (progress == nil) || elapsed > interval
    }
}

/// What a thread made for it does, once.
/// `@unchecked Sendable`: the work is handed to that thread as it starts and let go
/// there, and the thread that made it only waits for the end.
private final class WorkOnItsOwnThread: @unchecked Sendable {
    private var work: (() -> Void)?
    private let end = DispatchSemaphore(value: 0)

    init(_ work: @escaping () -> Void) {
        self.work = work
    }

    func start(name: String?) {
        let thread = Thread { [self] in
            autoreleasepool {
                work?()
                work = nil
            }
            end.signal()
        }
        thread.name = name
        thread.qualityOfService = .userInitiated
        // As much as the main thread has, whose work this was.
        thread.stackSize = 8 << 20
        thread.start()
    }

    /// Whether the work ended, asked until it has.
    var hasEnded: Bool { end.wait(timeout: .now()) == .success }
}

@objc(ThreadModalForWindowController)
public final class ThreadModalForWindowController: NSWindowController {
    // The former ivars.
    // nonisolated(unsafe): set once by the initializer; the KVO callbacks
    // compare it on the thread that changed.
    nonisolated(unsafe) private let _thread: Thread?
    private let _retainedThreadDictionary: NSMutableDictionary?
    private let _docWindow: NSWindow?
    private var _isValid = false
    private var observingProgress = false
    private var sheetReleased = false
    private var completionTimer: Timer?
    /// A copy of the status text the status box was last sized for.
    private var _lastPositionedStatus: NSString?
    private var lastGUIUpdate: TimeInterval = 0

    /// Retained and read-only, as before. Set once, by the initializer.
    @objc public var thread: Thread! { return _thread }
    @objc public var docWindow: NSWindow! { return _docWindow }

    @IBOutlet @objc public var progressIndicator: NSProgressIndicator!
    @IBOutlet @objc public var cancelButton: NSButton!
    @IBOutlet @objc public var backgroundButton: NSButton!
    @IBOutlet @objc public var titleField: NSTextField!
    @IBOutlet @objc public var statusField: NSTextView!
    @IBOutlet @objc public var statusFieldScroll: NSScrollView!
    @IBOutlet @objc public var progressDetailsField: NSTextField!

    /// The texts of the nib come from the catalog in a language that has no
    /// copy of it.
    public override func loadWindow() {
        if !loadWindowReadingCatalog() { super.loadWindow() }
    }

    public override var windowNibName: NSNib.Name? {
        return "ThreadModalForWindow"
    }

    /// -initWithWindowNibName:@"ThreadModalForWindow". The sheet begins here,
    /// which loads the window, and the controller keeps itself until the sheet
    /// ends, as the former [self retain].
    @objc(initWithThread:window:)
    public init(thread: Thread!, window docWindow: NSWindow!) {
        _docWindow = docWindow
        _thread = thread
        _retainedThreadDictionary = thread?.threadDictionary
        super.init(window: nil)

        _isValid = true

        thread?.threadDictionary.setObject(self, forKey: NSThreadModalForWindowControllerKey as NSString)

        NotificationCenter.default.addObserver(self, selector: #selector(threadWillExitNotification(_:)), name: N2BlockThread.completionNotification, object: _thread)

        if let docWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(closeNotification(_:)), name: NSWindow.willCloseNotification, object: docWindow)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(closeNotification(_:)), name: NSApplication.willTerminateNotification, object: nil)
        // Compatibility for legacy and SDK-supplied NSThread subclasses/target selectors.
        // The timer and all lifecycle cleanup belong to main.
        completionTimer = Timer(timeInterval: ProgressBarRefresh.interval, target: self, selector: #selector(checkCompletion(_:)), userInfo: nil, repeats: true)
        RunLoop.main.add(completionTimer!, forMode: .common)

        _ = Unmanaged.passUnretained(self).retain()
        if let sheet = self.window, let parent = self.docWindow {
            parent.beginSheet(sheet) { [self] response in
                sheetDidEnd(sheet, returnCode: response.rawValue, contextInfo: nil)
            }
        } else {
            self.window?.makeKeyAndOrderFront(self)
            showWhileMainThreadWorks()
        }
    }

    /// Whether the main thread serves this window while another does the work.
    private var isServed = false

    /// Whether the work this window shows holds the main thread: its run loop
    /// does not turn until the work ends.
    private var showsWorkOfMainThread: Bool { return !isServed && _docWindow == nil && _thread?.isMainThread == true }

    /// Does `work` on a thread of its own and returns once it has ended. Meanwhile
    /// the main thread runs a modal session of this window, a sheet or not: it is
    /// drawn as any other, its bar moves, and the user can reach no other window nor
    /// quit. For long work that the code on the main thread cannot go on without.
    ///
    /// The main run loop turns, with its timers, its main queue and what other
    /// threads send it: the caller must be ready for that. `work` must not wait for
    /// the main queue, which a caller inside one of its blocks keeps, nor for a lock
    /// the caller holds, and catches what it raises.
    ///
    /// What is served meanwhile can raise too, a timer of a plugin for one, and a
    /// modal session lets that through. It is reported, as the application's own
    /// loop does, and goes no further: the caller would take it for a failure of
    /// the work, and go on while the work is still being done.
    func serve(during work: @escaping () -> Void) {
        func reporting(_ body: () -> Void) {
            if let raised = HorosObjCException.caught(body) { NSApp.reportException(raised) }
        }
        let work = WorkOnItsOwnThread(work)
        isServed = true
        defer { isServed = false }
        work.start(name: _thread?.name)
        var session: NSApplication.ModalSession?
        reporting { session = self.window.map { NSApp.beginModalSession(for: $0) } }
        while !work.hasEnded {
            autoreleasepool {
                reporting { if let session { _ = NSApp.runModalSession(session) } }
                // The session returns at once with no event: wait for what comes next.
                reporting { _ = RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.03)) }
            }
        }
        reporting { if let session { NSApp.endModalSession(session) } }
    }

    /// Sends what was drawn to the screen now. AppKit orders a window in, gives
    /// it its size and shows its layers when the transaction of the main run loop
    /// is committed, which work on the main thread puts off until it ends: the
    /// window answered that it was visible, and was never on the screen.
    private func showWhileMainThreadWorks() {
        guard showsWorkOfMainThread else { return }
        self.window?.displayIfNeeded()
        CATransaction.flush()
    }

    public required init?(coder: NSCoder) {
        _docWindow = nil
        _thread = nil
        _retainedThreadDictionary = nil
        super.init(coder: coder)
    }

    public override func awakeFromNib() {
        // Here, once the nib has connected the buttons: the initializer set
        // these titles before the window loaded, on nil outlets.
        MainActor.assumeIsolated {
            self.cancelButton?.title = NSLocalizedString("Cancel", comment: "")
            self.backgroundButton?.title = NSLocalizedString("Background", comment: "")

            self.progressIndicator?.minValue = 0
            self.progressIndicator?.maxValue = 1
            self.progressIndicator?.usesThreadedAnimation = true
            self.progressIndicator?.isIndeterminate = true
            self.progressIndicator?.startAnimation(self)

            observingProgress = self.thread != nil
            self.thread?.addObserver(self, forKeyPath: NSThreadProgressKey, options: .initial, context: ThreadModalForWindowControllerObservationContext.pointer)
            self.thread?.addObserver(self, forKeyPath: NSThreadNameKey, options: .initial, context: ThreadModalForWindowControllerObservationContext.pointer)
            self.thread?.addObserver(self, forKeyPath: NSThreadStatusKey, options: .initial, context: ThreadModalForWindowControllerObservationContext.pointer)
            self.thread?.addObserver(self, forKeyPath: NSThreadProgressDetailsKey, options: .initial, context: ThreadModalForWindowControllerObservationContext.pointer)
            self.thread?.addObserver(self, forKeyPath: NSThreadSupportsCancelKey, options: .initial, context: ThreadModalForWindowControllerObservationContext.pointer)
            self.thread?.addObserver(self, forKeyPath: NSThreadIsCancelledKey, options: .initial, context: ThreadModalForWindowControllerObservationContext.pointer)
            self.thread?.addObserver(self, forKeyPath: NSThreadSupportsBackgroundingKey, options: .initial, context: ThreadModalForWindowControllerObservationContext.pointer)

            if self.docWindow == nil && Thread.isMainThread {
                // An animation, to open or to close, would wait for the run loop.
                if showsWorkOfMainThread { self.window?.animationBehavior = .none }
                self.window?.center()
                NSApp.activate(ignoringOtherApps: true)
                self.window?.makeKeyAndOrderFront(self)
            }
        }
    }

    @objc(sheetDidEndOnMainThread:)
    func sheetDidEndOnMainThread(_ sheet: NSWindow?) {
        guard !sheetReleased else { return }
        sheetReleased = true
        invalidateOnMainActor()
        sheet?.orderOut(self)
//        [NSApp endSheet:sheet];
        // The former [self autorelease], which balances the initializer's retain.
        _ = Unmanaged.passUnretained(self).autorelease()
    }

    @objc(sheetDidEnd:returnCode:contextInfo:)
    func sheetDidEnd(_ sheet: NSWindow?, returnCode: Int, contextInfo: UnsafeMutableRawPointer?) {
        performSelector(onMainThread: #selector(sheetDidEndOnMainThread(_:)), with: sheet, waitUntilDone: false)
    }

    // Isolated: the controller is released on the main thread, once the sheet
    // has ended and -invalidate has taken it out of the thread's dictionary.
    isolated deinit {
        threadModalForWindowControllerDLog("[ThreadModalForWindowController dealloc]")

        removeProgressObservers()
        completionTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    private func removeProgressObservers() {
        guard observingProgress else { return }
        observingProgress = false
        _thread?.removeObserver(self, forKeyPath: NSThreadProgressKey)
        _thread?.removeObserver(self, forKeyPath: NSThreadNameKey)
        _thread?.removeObserver(self, forKeyPath: NSThreadStatusKey)
        _thread?.removeObserver(self, forKeyPath: NSThreadProgressDetailsKey)
        _thread?.removeObserver(self, forKeyPath: NSThreadSupportsCancelKey)
        _thread?.removeObserver(self, forKeyPath: NSThreadIsCancelledKey)
        _thread?.removeObserver(self, forKeyPath: NSThreadSupportsBackgroundingKey)
    }

    @objc(closeNotification:)
    private nonisolated func closeNotification(_ notification: Notification) {
        invalidate()
    }

    @objc(checkCompletion:)
    private func checkCompletion(_ timer: Timer) {
        if _thread?.isFinished == true || (_thread as? N2BlockThread)?.operationFinished == true {
            invalidateOnMainActor()
        } else if let thread = _thread {
            HorosObjCException.synchronized(thread) { drawSkippedProgress(of: thread) }
        }
    }

    /// The last value of a fast loop, which came too soon after the one before
    /// to be drawn, and which nothing follows while the work does something else.
    private func drawSkippedProgress(of thread: Thread) {
        guard thread.threadDictionary === _retainedThreadDictionary, let bar = self.progressIndicator,
              ProgressBarRefresh.isStale(shown: bar.isIndeterminate ? nil : bar.doubleValue,
                                         progress: thread.progress < 0 ? nil : Double(thread.subthreadsAwareProgress)) else { return }
        drawProgress(of: thread)
    }

    private func drawProgress(of thread: Thread) {
        let value = Double(thread.subthreadsAwareProgress), isKnown = thread.progress >= 0
        guard ProgressBarRefresh.isDue(shown: self.progressIndicator?.isIndeterminate == false ? self.progressIndicator?.doubleValue : nil,
                                       progress: isKnown ? value : nil,
                                       elapsed: Date.timeIntervalSinceReferenceDate - lastGUIUpdate) else { return }
        if isServed || showsWorkOfMainThread { replaceProgressIndicator(value: value, isKnown: isKnown) }
        self.progressIndicator?.doubleValue = value
        self.progressIndicator?.isIndeterminate = !isKnown
        if !isKnown { self.progressIndicator?.startAnimation(self) }
        self.progressIndicator?.displayIfNeeded()
        lastGUIUpdate = Date.timeIntervalSinceReferenceDate
    }

    /// Puts a new bar, already at its value, in the place of the one shown. AppKit
    /// takes a bar from what it shows to its next value, and out of its animation
    /// for a progress not known, with animations that go on from one to the next
    /// when the main run loop says that one ended. Work that holds the main thread
    /// lets none end, and a modal session is slow to: the bar went on as if nothing
    /// were known, or stood at the start. The first value of a bar is drawn as it is.
    private func replaceProgressIndicator(value: Double, isKnown: Bool) {
        guard let shown = self.progressIndicator, let parent = shown.superview,
              isKnown || !shown.isIndeterminate else { return }
        let bar = NSProgressIndicator(frame: shown.frame)
        bar.autoresizingMask = shown.autoresizingMask
        bar.style = shown.style
        bar.controlSize = shown.controlSize
        bar.minValue = shown.minValue
        bar.maxValue = shown.maxValue
        bar.usesThreadedAnimation = shown.usesThreadedAnimation
        bar.isIndeterminate = !isKnown
        bar.doubleValue = value
        parent.replaceSubview(shown, with: bar)
        self.progressIndicator = bar
    }

    public override func close() {
        invalidateOnMainActor()
        super.close()
    }

    private func repositionViews() {
        var p: CGFloat = 0
        var frame: NSRect, oframe: NSRect

        /* position buttons horizontally */ do {
            var p: CGFloat = 14
            let w = self.window?.frame.size.width ?? 0
            // +arrayWithObjects: stopped at the first nil.
            var buttons: [NSButton] = []
            if let backgroundButton = self.backgroundButton {
                buttons.append(backgroundButton)
                if let cancelButton = self.cancelButton { buttons.append(cancelButton) }
            }
            for button in buttons {
                if !button.isHidden {
                    frame = button.frame
                    oframe = frame
                    p += frame.size.width
                    frame.origin.x = w - p
                    if !NSEqualRects(frame, oframe) { button.frame = frame }
                    p += 6
                }
            }
        }

        if !(self.cancelButton?.isHidden ?? false) || !(self.backgroundButton?.isHidden ?? false) {
            p += 12

            frame = self.cancelButton?.frame ?? NSZeroRect
            oframe = frame
            frame.origin.y = p
            if !NSEqualRects(frame, oframe) { self.cancelButton?.frame = frame }

            frame = self.backgroundButton?.frame ?? NSZeroRect
            oframe = frame
            frame.origin.y = p
            if !NSEqualRects(frame, oframe) { self.backgroundButton?.frame = frame }

            p += frame.size.height
        }

        p += 12
        frame = self.progressIndicator?.frame ?? NSZeroRect
        oframe = frame
        frame.origin.y = p
        if !NSEqualRects(frame, oframe) { self.progressIndicator?.frame = frame }
        p += frame.size.height

        // A copy: NSTextView answers its live backing string, which the next
        // status changes too. Kept as it was, it always matched the text, and
        // the box stayed at the height of the first status.
        let status = (self.statusField?.string as NSString?)?.copy() as? NSString
        if let status, status.length != 0 {
            p += 10
            frame = self.statusFieldScroll?.frame ?? NSZeroRect
            oframe = frame
            if !(_lastPositionedStatus?.isEqual(to: status as String) ?? false) {
                _lastPositionedStatus = status
                frame.size.height = self.statusField?.optimalSize(forWidth: frame.size.width).height ?? 0
            }
            frame.origin.y = p
            if !NSEqualRects(frame, oframe) { self.statusFieldScroll?.frame = frame }
            p += frame.size.height
        }

        if _docWindow != nil && (self.titleField?.stringValue.utf16.count ?? 0) != 0 && !(self.thread?.isMainThread ?? false) {
            p += 8
            frame = self.titleField?.frame ?? NSZeroRect
            oframe = frame
            frame.origin.y = p
            if !NSEqualRects(frame, oframe) { self.titleField?.frame = frame }
            self.titleField?.isHidden = false
            p += frame.size.height
        } else {
            self.titleField?.isHidden = true
        }

        p += 18

        guard let window = self.window else { return }
        frame = window.frame
        oframe = frame
        var contentRect = window.contentRect(forFrameRect: frame)
        contentRect.origin.y += contentRect.size.height - p
        contentRect.size.height = p
        frame = window.frameRect(forContentRect: contentRect)
        if !NSEqualRects(frame, oframe) {
            window.setFrame(frame, display: true)
        }
    }

    @objc(_observeValueForKeyPathOfObjectChangeContext:)
    func _observeValueForKeyPathOfObjectChangeContext(_ args: NSArray) {
        if _isValid {
            observeValue(forKeyPath: args.object(at: 0) as? String, of: args.object(at: 1),
                         change: args.object(at: 2) as? [NSKeyValueChangeKey: Any],
                         context: (args.object(at: 3) as! NSValue).pointerValue)
        }
    }

    /// Bound as the font of the status text in the nib.
    @objc(smallSystemFont)
    func smallSystemFont() -> NSFont! {
        return NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .small))
    }

    private func threadDidChange(_ obj: Thread, _ keyPath: String?) {
            let lastProgressDrawn = lastGUIUpdate
            HorosObjCException.synchronized(obj) {
                if obj.threadDictionary === _retainedThreadDictionary {
                    if keyPath == NSThreadProgressKey {
                        drawProgress(of: obj)
                    }

                    if keyPath == NSThreadNameKey {
                        self.window?.title = obj.name ?? NSLocalizedString("Task Progress", comment: "")
                        self.titleField?.stringValue = obj.name ?? ""
                        /* if ([obj isMainThread]) */ self.titleField?.displayIfNeeded()
                    }
                    if keyPath == NSThreadStatusKey {
                        self.statusField?.string = obj.status ?? ""
                        /* if ([obj isMainThread]) */ self.statusField?.displayIfNeeded()
                    }
                    if keyPath == NSThreadProgressDetailsKey {
                        self.progressDetailsField?.stringValue = obj.progressDetails ?? ""
                        /* if ([obj isMainThread]) */ self.progressDetailsField?.displayIfNeeded()
                    }
                    if keyPath == NSThreadSupportsCancelKey || keyPath == NSThreadIsCancelledKey {
                        self.cancelButton?.isHidden = !obj.supportsCancel && !obj.isCancelled
                        /* if ([obj isMainThread]) */ self.cancelButton?.displayIfNeeded()
                    }
                    if keyPath == NSThreadSupportsBackgroundingKey {
                        self.backgroundButton?.isHidden = !obj.supportsBackgrounding
                        /* if ([obj isMainThread]) */ self.backgroundButton?.displayIfNeeded()
                    }
                }
            }

            repositionViews()
            // The progress changes far more often than it is drawn.
            if keyPath != NSThreadProgressKey || lastGUIUpdate != lastProgressDrawn { showWhileMainThreadWorks() }
    }

    public override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if context == ThreadModalForWindowControllerObservationContext.pointer {
            if !Thread.isMainThread {
                // +arrayWithObjects: stopped at the first nil.
                let args = NSMutableArray()
                if let keyPath, let object {
                    args.add(keyPath)
                    args.add(object)
                    if let change {
                        args.add(change as NSDictionary)
                        args.add(NSValue(pointer: context))
                    }
                }
                performSelector(onMainThread: #selector(_observeValueForKeyPathOfObjectChangeContext(_:)), with: args.copy(), waitUntilDone: false)
            } else if let obj = object as? Thread, obj === _thread {
                // On the main thread, where the branch above sends the others.
                assumeMainActor((self, obj, keyPath)) { $0.0.threadDidChange($0.1, $0.2) }
            }

            return
        }

        super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
    }

    /// Any thread may signal completion; UI teardown belongs to main.
    @objc(invalidate)
    public nonisolated func invalidate() {
        if !Thread.isMainThread {
            return performSelector(onMainThread: #selector(invalidate), with: nil, waitUntilDone: false)
        } else {
            assumeMainActor(self) { $0.invalidateOnMainActor() }
        }
    }

    private func invalidateOnMainActor() {
        guard _isValid else { return }
        _isValid = false
        completionTimer?.invalidate()
        completionTimer = nil
        removeProgressObservers()
        do {
            threadModalForWindowControllerDLog("[ThreadModalForWindowController invalidate]")
            NotificationCenter.default.removeObserver(self)

            // A message to a nil thread answered 0.
            self.progressIndicator?.doubleValue = Double(self.thread?.subthreadsAwareProgress ?? 0)
            self.progressIndicator?.isIndeterminate = (self.thread?.progress ?? 0) < 0
            if (self.thread?.progress ?? 0) < 0 { self.progressIndicator?.startAnimation(self) }
            self.progressIndicator?.stopAnimation(self)
            self.progressIndicator?.displayIfNeeded()
            lastGUIUpdate = Date.timeIntervalSinceReferenceDate

            do {
                let lock = self.thread
                if let lock { objc_sync_enter(lock) }
                defer { if let lock { objc_sync_exit(lock) } }
                if (_retainedThreadDictionary?.object(forKey: NSThreadModalForWindowControllerKey) as? ThreadModalForWindowController) === self {
                    _retainedThreadDictionary?.removeObject(forKey: NSThreadModalForWindowControllerKey as NSString)
                }
            }

            if let sheet = self.window, let parent = sheet.sheetParent {
                parent.endSheet(sheet)
            } else {
                sheetDidEnd(self.window, returnCode: NSApplication.ModalResponse.stop.rawValue, contextInfo: nil)
            }
        }
    }

    @objc(threadWillExitNotification:)
    nonisolated func threadWillExitNotification(_ notification: Notification) {
        invalidate()
    }

    @IBAction @objc(cancelAction:)
    public func cancelAction(_ source: Any!) {
        self.thread?.setIsCancelled(true)
    }

    @IBAction @objc(backgroundAction:)
    public func backgroundAction(_ source: Any!) {
        invalidate()
    }
}

public extension Thread {

    /// Returns nil if not called on main thread.
    @objc(startModalForWindow:)
    func startModal(for window: NSWindow!) -> ThreadModalForWindowController! {
        if Thread.isMainThread {
            if !self.isFinished {
                return assumeMainActor((self, window)) { ThreadModalForWindowController(thread: $0.0, window: $0.1) }
            }
        } else {
            performSelector(onMainThread: #selector(startModal(for:)), with: window, waitUntilDone: false)
        }
        return nil
    }

    @objc(modalForWindowController)
    func modalForWindowController() -> ThreadModalForWindowController! {
        objc_sync_enter(self)
        defer { objc_sync_exit(self) }
        return self.threadDictionary.object(forKey: NSThreadModalForWindowControllerKey) as? ThreadModalForWindowController
    }
}

/// The class of the progress window in ThreadModalForWindow.xib.
@objc(MainThreadActiveWindow)
public final class MainThreadActiveWindow: NSWindow {
}
