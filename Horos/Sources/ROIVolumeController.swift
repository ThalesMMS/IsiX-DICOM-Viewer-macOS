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
import IsiXROI

/// What the ROI Volume window says of a measure: the volume, which also names
/// the series exported from the window, and the statistics below it. A value
/// the measure does not have is never a zero: with images without a contour,
/// the volume is said to be partial, the images are named and the statistics
/// are said not to be available.
struct ROIVolumeText {
    var volume: String
    var all: String

    /// `data` is the dictionary -computeVolume:... fills, and `imageNumber`
    /// the number shown for the image at an index.
    init(name: String?, data: [String: Any], imageNumber: (Int) -> Int) {
        // Floats promoted to double, as the former variadic arguments were.
        func value(_ key: String) -> Double? { (data[key] as? NSNumber).map { Double($0.floatValue) } }
        let missing = (data["missingImages"] as? [NSNumber] ?? []).map { imageNumber($0.intValue) }

        if let cm3 = value("volume") {
            volume = cm3 < 0.01
                ? String(format: NSLocalizedString("Volume : %2.4f mm\u{00B3}", comment: "mm\u{00B3} == mm3"), cm3 * 1000.0)
                : String(format: NSLocalizedString("Volume : %2.4f cm\u{00B3}", comment: "cm\u{00B3} == mm3"), cm3)
            if !missing.isEmpty {
                volume = String(format: NSLocalizedString("%@ (partial)", comment: "The volume of a ROI measured without the gaps between its contours, e.g. Volume : 12.0000 cm\u{00B3} (partial)"), volume)
            }
        } else {
            volume = NSLocalizedString("Not possible to compute a volume!", comment: "")
        }

        all = ""
        if let name, !name.isEmpty {
            all += String(format: NSLocalizedString("%@\r", comment: ""), name)
        }
        all += volume

        if !missing.isEmpty {
            all += "\r" + String(format: NSLocalizedString("Images without a contour, left out of the volume: %@", comment: "ROI Volume window: the numbers of the images, e.g. 4, 9\u{2013}12"), ROIVolumeJob.imageList(missing))
            all += "\r" + NSLocalizedString("Not available with these gaps: Mean, SDev, Total, Min, Max", comment: "ROI Volume window: the statistics that images without a contour keep from being measured")
        }
        if let problem = data["valuesProblem"] as? String { all += "\r" + problem }
        // The unit is that of the values the file maps the pixels to, which
        // can be small, as those of an ADC in mm\u{00B2}/s.
        let unit = data["unit"] as? String
        let scale = [data["quantity"] as? String, unit].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let decimals = unit == nil ? nil : MeasuredValueFormat.decimals(minimum: value("min") ?? 0, maximum: value("max") ?? 0)
        if let mean = value("mean"), let deviation = value("dev"), let total = value("total") {
            all += String(format: MeasuredValueFormat.format(NSLocalizedString("\rMean: %2.4f SDev: %2.4f Total: %2.4f", comment: ""), decimals: decimals), mean, deviation, total)
            if let unit, !unit.isEmpty { all += " " + unit }
        }
        if let minimum = value("min"), let maximum = value("max") {
            all += String(format: MeasuredValueFormat.format(NSLocalizedString("\rMin: %2.4f Max: %2.4f ", comment: ""), decimals: decimals), minimum, maximum) + scale
        }
        if let skewness = value("skewness"), let kurtosis = value("kurtosis") {
            all += String(format: NSLocalizedString("\rSkewness: %2.4f Kurtosis: %2.4f ", comment: ""), skewness, kurtosis)
        }
    }
}

/// Window Controller for ROI Volume display.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/ROIVolumeController.h> are those of the former class, the File's
/// Owner of ROIVolume.xib.
@objc(ROIVolumeController)
public final class ROIVolumeController: Window3DController {
    /// The former `IBOutlet ROIVolumeView *view` ivar, which the xib sets
    /// through -setView:. -view stays the one of Window3DController, as before.
    private var roiVolumeView: ROIVolumeView?
    private var volumeFieldOutlet: NSTextField?
    private var seriesNameOutlet: NSTextField?

    @IBOutlet private var showSurfaces: NSButton?
    @IBOutlet private var showPoints: NSButton?
    @IBOutlet private var showWireframe: NSButton?
    @IBOutlet private var textured: NSButton?
    @IBOutlet private var color: NSButton?
    @IBOutlet private var colorWell: NSColorWell?
    @IBOutlet private var opacity: NSSlider?

    /// Retained, as are the viewer and the ROI of the former ivars.
    private var viewerStorage: ViewerController?
    private var roiStorage: ROI?

    @objc public var volumeField: NSTextField? {
        return volumeFieldOutlet
    }

    @objc public var seriesName: NSTextField? {
        return seriesNameOutlet
    }

    /// Where the xib sets the view outlet.
    @objc(setView:)
    private func setROIVolumeViewOutlet(_ view: ROIVolumeView?) {
        roiVolumeView = view
    }

    /// Where the xib sets the volumeField outlet.
    @objc(setVolumeField:)
    private func setVolumeFieldOutlet(_ field: NSTextField?) {
        volumeFieldOutlet = field
    }

    /// Where the xib sets the seriesName outlet.
    @objc(setSeriesName:)
    private func setSeriesNameOutlet(_ field: NSTextField?) {
        seriesNameOutlet = field
    }

    public override func viewer() -> ViewerController! {
        return viewerStorage
    }

    @IBAction public func changeParameters(_ sender: Any?) {
        roiVolumeView?.setOpacity(opacity?.floatValue ?? 0,
                                       showPoints: (showPoints?.state ?? .off) != .off,
                                       showSurface: (showSurfaces?.state ?? .off) != .off,
                                       showWireframe: (showWireframe?.state ?? .off) != .off,
                                       texture: (textured?.state ?? .off) != .off,
                                       useColor: (color?.state ?? .off) != .off,
                                       color: colorWell?.color.usingColorSpace(.genericRGB))
    }

    @IBAction public func reload(_ sender: Any?) {
        _ = roiVolumeView?.renderVolume()

        self.changeParameters(self)
    }

    @objc(CloseViewerNotification:)
    public func CloseViewerNotification(_ note: Notification?) {
        if (note?.object as AnyObject?) === viewerStorage {
            self.window?.close()
        }
    }

    /// -initWithWindowNibName:@"ROIVolume", through the Objective-C initializer
    /// the window controllers override. nil when the ROI gives no volume.
    @objc(initWithRoi:viewer:)
    public convenience init?(roi iroi: ROI?, viewer iviewer: ViewerController?) {
        self.init(windowNibName: "ROIVolume")
        self.setViewer(iviewer, roi: iroi)

        self.window?.delegate = self

        guard let data = roiVolumeView?.setPixSource(iroi) else {
            return nil
        }

        let view = iviewer?.imageView(), count = iviewer?.pixList()?.count ?? 0
        let text = ROIVolumeText(name: iroi?.name, data: data as? [String: Any] ?? [:]) { index in
            // The number the viewer shows as "Im: N/count".
            view?.flippedData == true ? count - index : index + 1
        }

        volumeFieldOutlet?.stringValue = text.all
        seriesNameOutlet?.stringValue = text.volume

        let nc = NotificationCenter.default
        nc.addObserver(self,
                       selector: #selector(CloseViewerNotification(_:)),
                       name: .OsirixCloseViewer,
                       object: nil)

        self.changeParameters(self)
    }

    /// viewer = [iviewer retain]; roi = [iroi retain]; of the initializer.
    private func setViewer(_ iviewer: ViewerController?, roi iroi: ROI?) {
        viewerStorage = iviewer
        roiStorage = iroi
    }

    deinit {
        NSLog("Dealloc ROIVolumeController")

        let nc = NotificationCenter.default
        nc.removeObserver(self)
    }

    public override func windowWillClose(_ notification: Notification) {
        self.window?.acceptsMouseMovedEvents = false
        self.window?.delegate = nil

        // Balances the alloc of the caller, which never releases the window controller.
        _ = Unmanaged.passUnretained(self).autorelease()
    }

    @objc public func roi() -> ROI? {
        return roiStorage
    }
}
