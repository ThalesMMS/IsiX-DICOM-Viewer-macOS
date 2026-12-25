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

import Cocoa
import IsiXGeometry
import IsiXImaging

/// The former `NSInteger width = bounds.size.width`: truncated toward zero,
/// without trapping where the conversion to NSInteger did not (NaN gives 0,
/// infinities saturate, as on arm64).
private func integerPart(_ value: CGFloat) -> Int {
    if value.isNaN { return 0 }
    if value >= CGFloat(Int.max) { return Int.max }
    if value <= CGFloat(Int.min) { return Int.min }
    return Int(value)
}

/// A screen's thumbnail in O2ScreensPrefsView.
@objc(_O2ScreensPrefsViewScreenRecord)
private final class _O2ScreensPrefsViewScreenRecord: NSObject {
    @objc var frame: NSRect = .zero
    @objc var screen: NSScreen?
}

/// The thumbnails of the screens in the Viewers preference pane, with a menu
/// that picks the screens used for viewers.
///
/// Implemented in Swift: the Objective-C name, the selectors,
/// the xib `customClass` and <Horos/O2ScreensPrefsView.h> are those of the
/// former class.
@objc(O2ScreensPrefsView)
public final class O2ScreensPrefsView: NSControl {
    private let _records = NSMutableArray()
    /// Unretained in the former class; the record is held by _records.
    private weak var _activeRecord: _O2ScreensPrefsViewScreenRecord?

    private var keeper: DatabaseWindowKeeper { PreferencesSource.process.processGraph.databaseWindowKeeper }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(self, selector: #selector(observeAppDidChangeScreenParamsNotification(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// The xib instantiates the view with -initWithFrame:; decoding sets up the
    /// same state.
    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        NotificationCenter.default.addObserver(self, selector: #selector(observeAppDidChangeScreenParamsNotification(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc(observeAppDidChangeScreenParamsNotification:)
    func observeAppDidChangeScreenParamsNotification(_ n: Notification) {
        _records.removeAllObjects()
        self.needsDisplay = true
    }

    public override func draw(_ refreshframe: NSRect) {
        NSGraphicsContext.current?.saveGraphicsState()

        if _records.count == 0 {
            let screens = NSScreen.screens

            var desktopBounds = screens[0].frame
            for i in stride(from: 1, to: screens.count, by: 1) {
                desktopBounds = NSUnionRect(desktopBounds, screens[i].frame)
            }

            var bounds = self.bounds
            bounds.size.width -= 1; bounds.size.height -= 1
            bounds.size = desktopBounds.size.scaledProportionally(toFit: bounds.size)

            let width = CGFloat(integerPart(bounds.size.width)), height = CGFloat(integerPart(bounds.size.height))

            NSColor.black.setStroke()

            for screen in screens {
                let screenFrame = screen.frame
                var frame = NSIntegralRect(NSMakeRect(bounds.origin.x + (screenFrame.origin.x - desktopBounds.origin.x) / desktopBounds.size.width * width,
                                                      bounds.origin.y + (screenFrame.origin.y - desktopBounds.origin.y) / desktopBounds.size.height * height,
                                                      screenFrame.size.width / desktopBounds.size.width * width,
                                                      screenFrame.size.height / desktopBounds.size.height * height))
                frame.origin.x += 0.5; frame.origin.y += 0.5; frame.size.width -= 1; frame.size.height -= 1

                if self.isFlipped {
                    frame = frame.flipped(in: bounds)
                }

                let record = _O2ScreensPrefsViewScreenRecord()
                record.screen = screen
                record.frame = frame

                _records.add(record)
            }
        }

        NSGraphicsContext.current?.shouldAntialias = true

        let roles = keeper.screens
        let viewerScreens = roles.viewerScreens()
        let database = roles.databaseScreen()
        let screens = NSScreen.screens
        let records = _records.compactMap { $0 as? _O2ScreensPrefsViewScreenRecord }
        let titles = Self.titles(of: records.compactMap(\.screen))
        for phase in 0..<2 {
            for (record, title) in zip(records, titles) {
                let isUsed = viewerScreens.contains { $0 === record.screen }
                if isUsed != (phase == 1) {
                    continue
                }

                NSColor.black.setStroke()

                if isUsed {
                    if self.isEnabled {
                        NSColor(deviceRed: 99.0/255, green: 157.0/255, blue: 214.0/255, alpha: 1).setFill()
                    } else {
                        NSColor(deviceWhite: 156.67/255, alpha: 1).setFill()
                    }
                } else {
                    NSColor.lightGray.setFill()
                }

                var frame = record.frame

                var path = NSBezierPath(rect: frame)
                path.fill(); path.stroke()

                if record.screen === screens[0] {
                    var menuFrame = NSRect.zero
                    NSDivideRect(frame, &menuFrame, &frame, 4, self.isFlipped ? .minY : .maxY)
                    path = NSBezierPath(rect: menuFrame)
                    NSColor.white.setFill()
                    path.fill(); path.stroke()
                }

                draw(title, isMain: record.screen === screens[0], isDatabase: record.screen === database, isUsedForViewers: isUsed,
                     in: frame.insetBy(dx: 4, dy: 2))

                if record === _activeRecord {
                    frame.origin.x += 1.5; frame.origin.y += 1.5; frame.size.width -= 3; frame.size.height -= 3
                    path = NSBezierPath(rect: frame)
                    NSColor.gray.setStroke()
                    path.stroke()
                }
            }
        }

        NSGraphicsContext.current?.restoreGraphicsState()
    }

    /// The title of each of the screens, no two the same.
    static func titles(of screens: [NSScreen]) -> [String] {
        ScreenTitles.titles(names: screens.map { $0.displayName() }, frames: screens.map(\.frame),
                            untitled: NSLocalizedString("Untitled Display", comment: ""))
    }

    /// The name of a screen and what it is for, one a line, as many as fit.
    private func draw(_ title: String, isMain: Bool, isDatabase: Bool, isUsedForViewers: Bool, in frame: NSRect) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold)])
        var lines: [String] = []
        if isDatabase { lines.append(NSLocalizedString("Database", comment: "")) }
        if isUsedForViewers {
            lines.append(NSLocalizedString("2D Viewers", comment: "Windows & Screens pane: header of the screens the 2D viewers use"))
        }
        if isMain {
            lines.append(NSLocalizedString("Main screen", comment: "Windows & Screens pane: in the picture of the screens, the one with the menu bar"))
        }
        for line in lines {
            text.append(NSAttributedString(string: "\n" + line, attributes: [.font: NSFont.systemFont(ofSize: 9)]))
        }
        text.addAttributes([.paragraphStyle: style, .foregroundColor: NSColor.black], range: NSRange(location: 0, length: text.length))
        // The number that tells two screens of one name apart is at the end of the title.
        let middle = NSMutableParagraphStyle()
        middle.lineBreakMode = .byTruncatingMiddle
        text.addAttribute(.paragraphStyle, value: middle, range: NSRange(location: 0, length: (title as NSString).length))
        text.draw(with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func recordAtPoint(_ p: NSPoint) -> _O2ScreensPrefsViewScreenRecord? {
        var t: [_O2ScreensPrefsViewScreenRecord] = []
        for case let record as _O2ScreensPrefsViewScreenRecord in _records {
            if NSPointInRect(p, record.frame) {
                t.append(record)
            }
        }

        for s in t {
            if keeper.screens.viewerScreens().contains(where: { $0 === s.screen }) {
                return s
            }
        }

        if !t.isEmpty {
            return t[0]
        }

        return nil
    }

    @objc(prefersTrackingUntilMouseUp)
    func prefersTrackingUntilMouseUp() -> Bool {
        return true
    }

    public override func rightMouseDown(with theEvent: NSEvent) {
        self.mouseDown(with: theEvent)
    }

    public override func mouseDown(with theEvent: NSEvent) {
        if !self.isEnabled {
            return
        }

        let currentPoint = theEvent.locationInWindow
//      BOOL trackContinously = [self startTrackingAt:currentPoint inView:controlView];

        guard let record = recordAtPoint(self.convert(currentPoint, from: nil)) else {
            return
        }

        _activeRecord = record
        self.display()

        let viewerScreens = keeper.screens.viewerScreens()

        let menu = NSMenu(title: "")
        var mi: NSMenuItem

        let connected = _records.compactMap { ($0 as? _O2ScreensPrefsViewScreenRecord)?.screen }
        for (screen, title) in zip(connected, Self.titles(of: connected)) where screen === record.screen {
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        }

        menu.addItem(NSMenuItem.separator())

        let isUsed = viewerScreens.contains { $0 === record.screen }
        // The viewers keep their last screen: its item says so and does nothing.
        mi = menu.addItem(withTitle: NSLocalizedString("Use this screen for viewers", comment: ""),
                          action: isUsed && viewerScreens.count == 1 ? nil : #selector(_toggleViewersOnScreen(_:)), keyEquivalent: "")
        mi.state = isUsed ? .on : .off
        mi.representedObject = record
        mi.target = self

        menu.addItem(NSMenuItem.separator())

        let screens = NSScreen.screens

        if !(viewerScreens.count == screens.count) {
            mi = menu.addItem(withTitle: NSLocalizedString("Use all screens for viewers", comment: ""), action: #selector(_useAllScreensForViewers(_:)), keyEquivalent: "")
            mi.target = self
        }

        if !(viewerScreens.count == 1 && viewerScreens[0] === screens.first) {
            mi = menu.addItem(withTitle: NSLocalizedString("Only use the current main screen for viewers", comment: ""), action: #selector(_useMainScreenForViewers(_:)), keyEquivalent: "")
            mi.target = self
        }

        NSMenu.popUpContextMenu(menu, with: theEvent, for: self)

        _activeRecord = nil
        self.display()
    }

//  -(NSString*)toolTip {
//      return NSLocalizedString(@"Click on every screen's thumbnail to enable or disable its usage", nil);
//  }

    @objc(_toggleViewersOnScreen:)
    func _toggleViewersOnScreen(_ mi: NSMenuItem) {
        guard let screen = (mi.representedObject as? _O2ScreensPrefsViewScreenRecord)?.screen else { return }
        let isUsed = keeper.screens.viewerScreens().contains { $0 === screen }
        keeper.setViewers(!isUsed, on: screen.displayIdentity)
    }

    @objc(_useAllScreensForViewers:)
    func _useAllScreensForViewers(_ mi: NSMenuItem) {
        for screen in NSScreen.screens { keeper.setViewers(true, on: screen.displayIdentity) }
    }

    @objc(_useMainScreenForViewers:)
    func _useMainScreenForViewers(_ mi: NSMenuItem) {
        // The main one first: the viewers are never left without a screen.
        for (index, screen) in NSScreen.screens.enumerated() { keeper.setViewers(index == 0, on: screen.displayIdentity) }
    }
}
