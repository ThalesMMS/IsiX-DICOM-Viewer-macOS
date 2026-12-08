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

// ThreadCell is implemented in Swift: the Objective-C name, the
// selectors and <Horos/ThreadCell.h> are those of the former class.
//
// Synchronization: every @synchronized (_thread) of the Objective-C is
// objc_sync_enter/objc_sync_exit on the same thread object and around the same
// statements; @synchronized of a nil thread took no lock, and neither does
// this. Where AppKit or a thread's observers may raise (-cleanup, the Cancel
// button) it is HorosObjCException.synchronized, which leaves the lock and
// raises again as @synchronized did; elsewhere defer leaves it.
// KVO observers are added and removed in the same order, and the handler goes
// to the main thread the same way.

/// `[object autorelease]`: released when the current pool drains, as before,
/// not when the reference goes away.
@inline(__always)
fileprivate func autoreleaseLater(_ object: AnyObject?) {
    if let object {
        _ = Unmanaged.passUnretained(object).retain().autorelease()
    }
}

/// A strong reference that NSCell's bitwise copy shares with the original:
/// the copy retains it again, so both can release it.
fileprivate func retainShared(_ copied: AnyObject?, _ original: AnyObject?) {
    if let shared = copied, shared === original {
        _ = Unmanaged.passUnretained(shared).retain()
    }
}

// The legacy image-only cell otherwise reports AXUnknown and is ignored by AppKit.
@objc(HorosActivityCancelButton)
public final class HorosActivityCancelButton: NSButton {
    @available(macOS, deprecated: 10.10)
    public override func accessibilityIsIgnored() -> Bool { return false }
    public override func isAccessibilityElement() -> Bool { return true }
    public override func accessibilityRole() -> NSAccessibility.Role? { return .button }
    public override func accessibilityPerformPress() -> Bool {
        if !isEnabled || isHidden { return false }
        performClick(nil)
        return true
    }
}

@objc(ThreadCell)
public final class ThreadCell: NSTextFieldCell {
    // The former ivars.
    // Two bars, one shown at a time: a determinate one, never animated, and
    // a sweeping one for a thread whose progress is unknown. A single bar
    // stopped and made determinate could keep AppKit's indeterminate
    // animation on its layers, depending on when it had been started: it
    // swept from side to side while its value, read back, followed the count
    // beside it. A bar that never animated cannot keep one.
    private var _progressIndicator: NSProgressIndicator?
    private var _sweepIndicator: NSProgressIndicator?
    private var _cancelButton: NSButton?
    // nonisolated(unsafe): the thread's KVO callbacks read both on the thread
    // that changed it, inside the @synchronized lock of _thread, under which
    // the main thread's -setThread: writes them.
    nonisolated(unsafe) private var _thread: Thread?
    nonisolated(unsafe) private var _retainedThreadDictionary: NSMutableDictionary?
    private var KVOObserving = false

    @objc public var progressIndicator: NSProgressIndicator! {
        // The bar shown: the accessibility rows list the one not hidden.
        get { return _progressIndicator?.isHidden == false ? _progressIndicator : (_sweepIndicator ?? _progressIndicator) }
        set { _progressIndicator = newValue }
    }

    @objc public var cancelButton: NSButton! {
        get { return _cancelButton }
        set { _cancelButton = newValue }
    }

    @objc public var activityAccessibilityRow: NSAccessibilityElement!

    /// Assign and read-only, as before: not retained. unowned(unsafe), not weak,
    /// because NSCell copies a cell bit by bit, which a weak reference does not
    /// survive; the manager is the shared ThreadsManager.
    @objc public private(set) unowned(unsafe) var manager: ThreadsManager!

    /// Assign and read-only, as before: not retained (unowned(unsafe), not weak,
    /// for the same reason). The activity table view, which outlives its cells.
    @objc public private(set) unowned(unsafe) var view: NSTableView!

    /// The graph of the database window the activity table is in, kept once
    /// a size of the browser's text has found it.
    private var browserWindow: BrowserWindowGraph?

    @objc(initWithThread:manager:view:)
    public init(thread: Thread!, manager: ThreadsManager!, view: NSTableView!) {
        // -[NSTextFieldCell init] is [self initTextCell:@"Field"].
        super.init(textCell: "Field")

        self.view = view
        self.manager = manager

        let progressIndicator = NSProgressIndicator(frame: NSZeroRect)
        _progressIndicator = progressIndicator
        progressIndicator.isIndeterminate = false
        progressIndicator.minValue = 0
        progressIndicator.maxValue = 1
        progressIndicator.isHidden = true

        let sweepIndicator = NSProgressIndicator(frame: NSZeroRect)
        _sweepIndicator = sweepIndicator
        sweepIndicator.isIndeterminate = true
        sweepIndicator.usesThreadedAnimation = true

        let cancelButton = HorosActivityCancelButton(frame: NSZeroRect)
        _cancelButton = cancelButton
        cancelButton.image = NSImage(named: "Activity_Stop")
        cancelButton.alternateImage = NSImage(named: "Activity_StopPressed")
        cancelButton.isBordered = false
        cancelButton.setButtonType(.momentaryChange)
        cancelButton.target = self
        cancelButton.action = #selector(cancelThreadAction(_:))
        // Named from the start: the list names it again as it draws the row,
        // but a row not drawn yet (the Activity list collapsed, or scrolled)
        // was a button without a name to VoiceOver and to scripts.
        cancelButton.setAccessibilityLabel(String(format: NSLocalizedString("Cancel %@", comment: ""),
                                                  thread?.name ?? NSLocalizedString("Unspecified Task", comment: "")))

        // The setter, which starts observing the thread.
        self.thread = thread
    }

    public override init(textCell string: String) {
        super.init(textCell: string)
    }

    /// The column's cell in MainMenu.xib.
    public required init(coder: NSCoder) {
        super.init(coder: coder)
    }

    public override func copy(with zone: NSZone? = nil) -> Any {
        let cell = super.copy(with: zone) as! ThreadCell
        // NSCell copies the cell bit by bit: the copy shares these references
        // with the original, and retains them so that both can release them.
        retainShared(cell._progressIndicator, _progressIndicator)
        retainShared(cell._sweepIndicator, _sweepIndicator)
        retainShared(cell._cancelButton, _cancelButton)
        retainShared(cell._thread, _thread)
        retainShared(cell._retainedThreadDictionary, _retainedThreadDictionary)
        retainShared(cell.activityAccessibilityRow, activityAccessibilityRow)
        retainShared(cell.browserWindow, browserWindow)
        return cell
    }

    private func removeThreadObservers() {
        _thread?.removeObserver(self, forKeyPath: NSThreadSupportsCancelKey)
        _thread?.removeObserver(self, forKeyPath: NSThreadProgressKey)
        _thread?.removeObserver(self, forKeyPath: NSThreadStatusKey)
        _thread?.removeObserver(self, forKeyPath: NSThreadProgressDetailsKey)
        _thread?.removeObserver(self, forKeyPath: NSThreadIsCancelledKey)
    }

    @objc(cleanup)
    public func cleanup() {
        if _progressIndicator == nil && _sweepIndicator == nil && _cancelButton == nil && KVOObserving == false {
            return
        }

        if Thread.isMainThread == false {
            N2LogStackTraceMessage("We shoud be on MAIN thread")
        }

        HorosObjCException.synchronized(_thread) {
            self.activityAccessibilityRow?.setAccessibilityChildren([])
            _cancelButton?.setAccessibilityParent(nil)
            _progressIndicator?.setAccessibilityParent(nil)
            self.activityAccessibilityRow = nil
            _progressIndicator?.removeFromSuperview()
            autoreleaseLater(_progressIndicator); _progressIndicator = nil
            _sweepIndicator?.setAccessibilityParent(nil)
            _sweepIndicator?.stopAnimation(nil)
            _sweepIndicator?.removeFromSuperview()
            autoreleaseLater(_sweepIndicator); _sweepIndicator = nil

            _cancelButton?.target = nil
            _cancelButton?.action = nil
            _cancelButton?.removeFromSuperview()
            autoreleaseLater(_cancelButton); _cancelButton = nil

            self.view?.reloadData()
            self.view?.needsDisplay = true

            if KVOObserving {
                removeThreadObservers()
                KVOObserving = false
            }
        }
    }

    // Isolated: the activity table releases its cells on the main thread, and
    // -cleanup takes the views out of it.
    isolated deinit {
        cleanup()

        autoreleaseLater(_thread)
        autoreleaseLater(_retainedThreadDictionary)
    }

    @objc public dynamic var thread: Thread! {
        get { return _thread }
        set(thread) {
            // Removing an observer the thread does not have raises: that is
            // caught and logged, and nothing else here raises.
            let former = _thread
            if let former { objc_sync_enter(former) }
            defer { if let former { objc_sync_exit(former) } }

            if let e = HorosObjCException.caught({
                if self.KVOObserving {
                    self.removeThreadObservers()
                    self.KVOObserving = false
                }
            }) {
                _N2LogExceptionImpl(e, false, "-[ThreadCell setThread:]")
            }

            autoreleaseLater(_thread)
            autoreleaseLater(_retainedThreadDictionary)

            _thread = thread

            if let thread { objc_sync_enter(thread) }
            defer { if let thread { objc_sync_exit(thread) } }

            _retainedThreadDictionary = _thread?.threadDictionary

            if let thread = _thread, _retainedThreadDictionary != nil {
                thread.addObserver(self, forKeyPath: NSThreadIsCancelledKey, options: .initial, context: nil)
                thread.addObserver(self, forKeyPath: NSThreadStatusKey, options: .initial, context: nil)
                thread.addObserver(self, forKeyPath: NSThreadProgressDetailsKey, options: .initial, context: nil)
                thread.addObserver(self, forKeyPath: NSThreadProgressKey, options: .initial, context: nil)
                thread.addObserver(self, forKeyPath: NSThreadSupportsCancelKey, options: .initial, context: nil)

                KVOObserving = true
            }
        }
    }

    @objc(_observeValueForKeyPathOfObjectChangeContext:)
    func _observeValueForKeyPathOfObjectChangeContext(_ args: NSArray) {
        observeValue(forKeyPath: args.object(at: 0) as? String, of: args.object(at: 1),
                     change: args.object(at: 2) as? [NSKeyValueChangeKey: Any],
                     context: (args.object(at: 3) as! NSValue).pointerValue)
    }

    /// The row of the thread in the activity table: the one its list gives
    /// this cell, which is not the thread's place among the manager's threads
    /// once the retrieves waiting in line have been put in the line's order.
    /// Outside that list, as `[self.manager.threads indexOfObject:self.thread]`
    /// was: 0 without a manager, NSNotFound without a thread.
    private func rowOfThread() -> Int {
        if let row = (self.view?.delegate as? BrowserActivityHelper)?.row(of: self) { return row }
        guard let threads = manager?.threads() else { return 0 }
        guard let thread = self.thread else { return NSNotFound }
        return threads.index(of: thread)
    }

    private func threadDidChange(_ obj: Thread, _ keyPath: String?) {
        if keyPath == NSThreadStatusKey || keyPath == NSThreadProgressDetailsKey {
            self.view?.setNeedsDisplay(self.view?.rect(ofRow: rowOfThread()) ?? NSZeroRect)
            return
        } else if keyPath == NSThreadProgressKey {
            syncProgressIndicator()
            return
        } else if keyPath == NSThreadSupportsCancelKey || keyPath == NSThreadIsCancelledKey {
            self.cancelButton?.isHidden = (!self.thread.supportsCancel) || self.thread.isCancelled
            self.cancelButton?.isEnabled = self.thread.supportsCancel
            return
        }
    }

    /// Shows the bar of its thread's state: the determinate one, with the
    /// thread's value, while the progress is known; the sweeping one while it
    /// is not. The state is read from the thread, not taken from the last
    /// notification, so the activity list's clock makes up a notification
    /// that did not arrive.
    @objc public func syncProgressIndicator() {
        guard let bar = _progressIndicator, let sweep = _sweepIndicator, let thread = _thread else { return }
        if thread.progress >= 0 {
            let value = Double(thread.subthreadsAwareProgress)
            if bar.doubleValue != value { bar.doubleValue = value }
            if bar.isHidden { bar.isHidden = false }
            if !sweep.isHidden {
                sweep.stopAnimation(self)
                sweep.isHidden = true
            }
        } else {
            if !bar.isHidden { bar.isHidden = true }
            if sweep.isHidden {
                sweep.isHidden = false
                sweep.startAnimation(self)
            }
        }
    }

    public override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if let obj = object as? Thread, obj === _thread {
            let leave: Bool = {
                let lock = _thread
                if let lock { objc_sync_enter(lock) }
                defer { if let lock { objc_sync_exit(lock) } }
                return _thread?.isFinished == true || _retainedThreadDictionary !== _thread?.threadDictionary
            }()
            if leave {
                return
            }

            if !Thread.isMainThread {
                // +arrayWithObjects: stopped at the first nil.
                let args = NSMutableArray()
                if let keyPath {
                    args.add(keyPath)
                    args.add(obj)
                    if let change {
                        args.add(change as NSDictionary)
                        args.add(NSValue(pointer: context))
                    }
                }
                performSelector(onMainThread: #selector(_observeValueForKeyPathOfObjectChangeContext(_:)), with: args.copy(), waitUntilDone: false)
                return
            }

            // On the main thread, where the branch above sends the others.
            assumeMainActor((self, obj, keyPath)) { $0.0.threadDidChange($0.1, $0.2) }
            return
        }

        super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
    }

    @objc(cancelThreadAction:)
    func cancelThreadAction(_ source: Any?) {
        HorosObjCException.synchronized(_thread) {
            if let thread = _thread, thread.isFinished == false {
                thread.status = NSLocalizedString("Cancelling...", comment: "")
                thread.setIsCancelled(true)
            }
        }
    }

    /// The size of a kind of the browser's text: 0 outside the database
    /// window. The graph of that window is found through the window of the
    /// table that draws the cell, or of its activity table, the first time a
    /// size is asked, and kept.
    private func browserFontSize(_ type: String, in view: NSView? = nil) -> CGFloat {
        if browserWindow == nil {
            let table: NSView? = view ?? self.view
            browserWindow = PreferencesSource.process.processGraph.browserWindow(of: table?.window)
        }
        return CGFloat(browserWindow?.browser.fontSize(type) ?? 0)
    }

    public override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        let finished: Bool = {
            let lock = _thread
            if let lock { objc_sync_enter(lock) }
            defer { if let lock { objc_sync_exit(lock) } }
            return _thread?.isFinished == true
        }()
        if finished {
            return
        }

        let paragraphStyle = NSParagraphStyle.default.mutableCopy() as! NSMutableParagraphStyle
        paragraphStyle.lineBreakMode = .byTruncatingTail
        // +dictionaryWithObjectsAndKeys: stopped at the first nil.
        var textAttributes: [NSAttributedString.Key: Any] = [:]
        if let textColor = self.textColor {
            textAttributes[.foregroundColor] = textColor
            textAttributes[.font] = NSFont.labelFont(ofSize: browserFontSize("threadNameSize", in: view))
            textAttributes[.paragraphStyle] = paragraphStyle
        }

        NSGraphicsContext.saveGraphicsState()

        var tempName: String?
        var tempStatus: String?
        var tempDetails: String?
        do {
            let lock = _thread
            if let lock { objc_sync_enter(lock) }
            defer { if let lock { objc_sync_exit(lock) } }
            tempName = _thread?.name
            tempStatus = _thread?.status
            tempDetails = _thread?.progressDetails
        }

        var nameFrame = NSMakeRect(frame.origin.x + 3, frame.origin.y - 1, frame.size.width - 23, frame.size.height)
        // The count of items done (123/1.234) sits at the right of the name,
        // which gives up the room it takes.
        if let details = tempDetails, !details.isEmpty {
            var detailsAttributes = textAttributes
            detailsAttributes[.font] = NSFont.monospacedDigitSystemFont(ofSize: browserFontSize("threadNameStatus", in: view), weight: .regular)
            let width = ceil((details as NSString).size(withAttributes: detailsAttributes).width)
            let detailsFrame = NSMakeRect(NSMaxX(nameFrame) - width, nameFrame.origin.y, width, nameFrame.size.height)
            (details as NSString).draw(with: detailsFrame, options: [.usesLineFragmentOrigin], attributes: detailsAttributes)
            nameFrame.size.width = max(0, nameFrame.size.width - width - 6)
        }
        if tempName == nil { tempName = NSLocalizedString("Unspecified Task", comment: "") }
        (tempName! as NSString).draw(with: nameFrame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: textAttributes)

        let statusFrame = self.statusFrame()
        textAttributes[.font] = NSFont.labelFont(ofSize: browserFontSize("threadNameStatus", in: view))
        if tempStatus == nil { tempStatus = "" }
        (tempStatus! as NSString).draw(with: statusFrame, options: [.usesLineFragmentOrigin], attributes: textAttributes)

        var added = false
        for bar in [_progressIndicator, _sweepIndicator].compactMap({ $0 }) where bar.superview == nil {
            view.addSubview(bar)
            added = true
        }
        if added {
            // A sweep shown before its bar was in the table starts here.
            _sweepIndicator?.isHidden = true
            syncProgressIndicator()
        }

        let progressFrame = NSMakeRect(frame.origin.x + 3, frame.origin.y + (frame.size.height - 12), frame.size.width - 6, 10)

        for bar in [_progressIndicator, _sweepIndicator].compactMap({ $0 }) where !NSEqualRects(bar.frame, progressFrame) {
            bar.frame = progressFrame
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    public override func draw(withFrame frame: NSRect, in view: NSView) {
        drawInterior(withFrame: frame, in: view)

        NSGraphicsContext.saveGraphicsState()

        NSColor.gray.withAlphaComponent(0.5).set()
        // frame.origin+NSMakeSize(-2, frame.size.height) to frame.origin+frame.size+NSMakeSize(2,0)
        NSBezierPath.strokeLine(from: NSMakePoint(frame.origin.x - 2, frame.origin.y + frame.size.height),
                                to: NSMakePoint(frame.origin.x + frame.size.width + 2, frame.origin.y + frame.size.height))

        NSGraphicsContext.restoreGraphicsState()
    }

    @objc(statusFrame)
    public func statusFrame() -> NSRect {
        let frame = self.view?.rect(ofRow: rowOfThread()) ?? NSZeroRect

        return NSMakeRect(frame.origin.x + 3, frame.origin.y + browserFontSize("threadCellLineSpace"), frame.size.width - 22, frame.size.height - (frame.origin.y + browserFontSize("threadCellLineSpace")))
    }
}
