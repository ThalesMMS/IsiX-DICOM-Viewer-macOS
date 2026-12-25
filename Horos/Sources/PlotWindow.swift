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
import IsiXImaging
import IsiXROI

/// Window Controller for Plot
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/PlotWindow.h> are those of the former class.
///
/// As before, the controller owns itself while its window is open: code that
/// makes one does not release it, and -windowWillClose: autoreleases it.
@objc(PlotWindow)
public final class PlotWindow: NSWindowController {
    /// Not retained, as before. `unowned(unsafe)` and not `weak`: the ROI's
    /// removal notification comes from its -dealloc and is compared with it.
    private unowned(unsafe) var roi: ROI?
    /// YES from -windowWillClose: on, as the flag of OSIWindowController: the
    /// lookups by nib name that reuse this window skip it, since its
    /// -windowWillClose: autoreleased it.
    @objc(windowWillClose) public private(set) var closing = false

    private var data: UnsafeMutablePointer<Float>?
    private var maxValue: Float = 0
    private var minValue: Float = 0
    private var dataSize = 0

    @IBOutlet var plot: PlotView!
    @IBOutlet var maxX: NSTextField!
    @IBOutlet var minY: NSTextField!
    @IBOutlet var maxY: NSTextField!
    @IBOutlet var sizeT: NSTextField!

    /// The texts of the nib come from the catalog in a language that has no
    /// copy of it.
    public override func loadWindow() {
        if !loadWindowReadingCatalog() { super.loadWindow() }
    }

    /// Overridden so that -initWithWindowNibName: is inherited, unchanged.
    public override init(window: NSWindow?) {
        super.init(window: window)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    @objc(refresh)
    func refresh() {
        let measured = roi?.measuredValues()
        let values = measured?.values ?? []
        // The view keeps the address.
        if let data = data { free(data) }
        dataSize = values.count
        data = malloc(Swift.max(dataSize, 1) * MemoryLayout<Float>.size)?.assumingMemoryBound(to: Float.self)
        data?.initialize(repeating: 0, count: 1)
        data?.update(from: values, count: dataSize)

        // Where the file gives no value, the profile of a mapped image has a gap.
        let drawn = measured?.quantitative == nil ? values : values.filter { !$0.isNaN }
        var iY = drawn.first ?? 0
        var aY = iY
        for value in drawn {
            if iY > value { iY = value }
            if aY < value { aY = value }
        }

        let scale = measured?.quantitative?.scale.flatMap { $0.isMapped ? $0 : nil }
        let title = String(format: NSLocalizedString("Plot of '%@' line", comment: ""), (roi?.name ?? "(null)") as NSString)
        window?.title = MeasuredChartText.title(title, scale: scale)
        plot?.notice = measured?.quantitative?.notice
        plot?.hasGaps = measured?.quantitative != nil

        let format = ChartValueFormat(of: drawn), unit = scale.map { $0.unit.isEmpty ? "" : " " + $0.unit } ?? ""
        minY?.stringValue = format.text(iY)
        maxY?.stringValue = format.text(aY)
        sizeT?.stringValue = format.text(aY - iY)
        plot?.valueText = { format.text($0) + unit }

        // %d read the low 32 bits of the long.
        maxX?.stringValue = String(format: NSLocalizedString("%d pixels", comment: ""), Int32(truncatingIfNeeded: dataSize))

        plot?.setData(data, dataSize)
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)

        if let data = data { free(data) }
    }

    @objc(removeROI:)
    func removeROI(_ note: NSNotification!) {
        if (note.object as AnyObject?) === roi {
            // The ROI can be freed as soon as this returns, and another one
            // announced in the same event, before the pool lets this
            // controller go: neither pointer may outlive this notification.
            forgetROI()
            window?.close()
        }
    }

    /// Lets go of the pointers to the ROI, which nothing here retains.
    private func forgetROI() {
        roi = nil
        plot?.setCurROI(nil)
    }

    @objc(changeWLWW:)
    func changeWLWW(_ note: NSNotification!) {
        if (note.object as AnyObject?) === roi?.pix {
            plot?.needsDisplay = true
        }
    }

    @objc(roiChange:)
    func roiChange(_ note: NSNotification!) {
        if (note.name.rawValue as NSString).isEqual(to: NSNotification.Name.OsirixRecomputeROI.rawValue) || (note.object as AnyObject?) === roi {
            refresh()
        }
    }

    @objc(initWithROI:)
    public convenience init(roi iroi: ROI!) {
        self.init(windowNibName: "Plot")

        window?.setFrameAutosaveName("PlotWindow")

        data = nil
        roi = iroi

        plot?.setCurROI(roi)

        refresh()

        let fullwl = roiChartLong(Double(roi?.pix?.fullwl ?? 0))
        let fullww = roiChartLong(Double(roi?.pix?.fullww ?? 0))

        minValue = Float(fullwl &- fullww / 2)
        maxValue = Float(fullwl &+ fullww / 2)

        let nc = NotificationCenter.default
        nc.addObserver(self,
                       selector: #selector(removeROI(_:)),
                       name: NSNotification.Name.OsirixRemoveROI,
                       object: nil)

        nc.addObserver(self,
                       selector: #selector(roiChange(_:)),
                       name: NSNotification.Name.OsirixROIChange,
                       object: nil)

        nc.addObserver(self,
                       selector: #selector(changeWLWW(_:)),
                       name: NSNotification.Name.OsirixChangeWLWW,
                       object: nil)

        nc.addObserver(self,
                       selector: #selector(roiChange(_:)),
                       name: NSNotification.Name.OsirixRecomputeROI,
                       object: nil)
    }

    @objc(windowWillClose:)
    public func windowWillClose(_ notification: NSNotification!) {
        // The ROI's removal can close the window while it is closing already.
        if closing { return }
        closing = true
        // The controller lives on until the pool drains, and what is announced
        // until then is not for it.
        NotificationCenter.default.removeObserver(self)
        forgetROI()
        window?.acceptsMouseMovedEvents = false

        // [self autorelease]: the reference the code that made it kept.
        _ = Unmanaged.passUnretained(self).autorelease()
    }

    @objc(curROI)
    public func curROI() -> ROI! {
        return roi
    }
}
