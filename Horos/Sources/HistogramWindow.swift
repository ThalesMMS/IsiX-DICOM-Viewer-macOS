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

/// Window Controller for histogram display
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/HistogramWindow.h> (with HISTOSIZE) are those of the former class.
///
/// As before, the controller owns itself while its window is open: code that
/// makes one does not release it, and -windowWillClose: autoreleases it.
@objc(HistoWindow)
public final class HistoWindow: NSWindowController {
    /// Retained, as before.
    private var roi: ROI?
    /// YES from -windowWillClose: on, as the flag of OSIWindowController: the
    /// lookups by nib name that reuse this window skip it, since its
    /// -windowWillClose: autoreleased it.
    @objc(windowWillClose) public private(set) var closing = false

    /// The values of the ROI's pixels, as its label measures them.
    private var data: [Float] = []
    /// The former `float histoData[HISTOSIZE]` instance variable, whose address
    /// the histogram view keeps.
    private let histoData: UnsafeMutablePointer<Float> = {
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: Int(HISTOSIZE))
        buffer.initialize(repeating: 0, count: Int(HISTOSIZE))
        return buffer
    }()
    private var bins = HistogramBins(from: 0, to: 0, count: Int(HISTOSIZE))
    /// What the values are of, where the file maps the pixels to them.
    private var scale: QuantitativeScale?

    @IBOutlet var histo: HistoView!
    @IBOutlet var binSlider: NSSlider!
    @IBOutlet var binText: NSTextField!
    @IBOutlet var maxText: NSTextField!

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

    @objc(initWithROI:)
    public convenience init(roi iroi: ROI!) {
        self.init(windowNibName: "Histogram")

        window?.setFrameAutosaveName("HistogramWindow")

        roi = iroi

        histo?.setCurROI(roi)

        readValues()
        changeBin(binSlider)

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
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)

        histoData.deallocate()
    }

    /// Reads the values and the range the bins divide: that of the image's
    /// pixels, or, of values the file maps the pixels to, their own.
    private func readValues() {
        let measured = roi?.measuredValues()
        data = measured?.measured ?? []
        scale = measured?.quantitative?.scale.flatMap { $0.isMapped ? $0 : nil }
        histo?.notice = measured?.quantitative?.notice

        let title = String(format: NSLocalizedString("Histogram of '%@' ROI", comment: ""), (roi?.name ?? "(null)") as NSString)
        window?.title = MeasuredChartText.title(title, scale: scale)

        if scale != nil, let least = data.min(), let greatest = data.max() {
            bins = HistogramBins(from: least, to: greatest, count: Int(HISTOSIZE))
        } else {
            bins = HistogramBins(level: roi?.pix?.fullwl ?? 0, width: roi?.pix?.fullww ?? 0, values: data, count: Int(HISTOSIZE))
        }
    }

    @objc(removeROI:)
    func removeROI(_ note: NSNotification!) {
        if (note.object as AnyObject?) === roi {
            window?.close()
        }
    }

    @objc(changeWLWW:)
    func changeWLWW(_ note: NSNotification!) {
        if (note.object as AnyObject?) === roi?.pix {
            changeBin(binSlider)
        }
    }

    @objc(roiChange:)
    func roiChange(_ note: NSNotification!) {
        if (note.object as AnyObject?) === roi {
            readValues()
            changeBin(binSlider)
        }
    }

    @IBAction @objc(changeBin:)
    public func changeBin(_ sender: Any!) {
        let counts = bins.counts(of: data), max = counts.max() ?? 0
        for (index, count) in counts.enumerated() { histoData[index] = Float(count) }

        // [sender intValue] of the bin slider.
        let binValue = (sender as? NSControl)?.intValue ?? 0

        // The whole numbers of -setRange:: say nothing of an SUV or of an ADC.
        histo?.exact = bins.isWhole ? nil : HistoView.Exact(lower: bins.lower, upper: bins.upper, scale: scale?.text ?? "")
        histo?.setRange(roiChartLong(Double(bins.lower)), roiChartLong(Double(bins.upper)))
        histo?.setMaxValue(Float(max), data.count)
        histo?.setData(histoData, Int(HISTOSIZE), Int(binValue))

        maxText?.intValue = Int32(truncatingIfNeeded: max)

        let width = (Float(binValue) * (bins.upper - bins.lower)) / Float(HISTOSIZE)
        if bins.isWhole {
            binText?.intValue = roiChartInt(Double(width))
        } else {
            binText?.stringValue = ChartValueFormat(from: 0, to: width, whole: false).text(width)
        }
    }

    @objc(windowWillClose:)
    public func windowWillClose(_ notification: NSNotification!) {
        closing = true
        window?.acceptsMouseMovedEvents = false

        // [self autorelease]: the reference the code that made it kept.
        _ = Unmanaged.passUnretained(self).autorelease()
    }

    @objc(curROI)
    public func curROI() -> ROI! {
        return roi
    }
}
