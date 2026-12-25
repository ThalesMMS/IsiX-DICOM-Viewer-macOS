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

import IsiXImaging
import IsiXROI
import AppKit
import UniformTypeIdentifiers

/// `[a isEqualToString: b]`: NO when either is nil, and a comparison of the
/// UTF-16 units, where Swift's == would also match canonically equivalent
/// strings.
private func objcEqualStrings(_ a: String?, _ b: String?) -> Bool {
    guard let a = a, let b = b else { return false }
    return (a as NSString).isEqual(to: b)
}

/// Window Controller for ROI
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/ROIWindow.h> are those of the former class.
///
/// As before, the controller owns itself while its window is open: code that
/// makes one does not release it, and -windowWillClose: autoreleases it. The
/// name timer also retains it until the window closes.
@objc(ROIWindow)
public final class ROIWindow: NSWindowController, NSComboBoxDataSource {
    /// Not retained, as before. `unowned(unsafe)` and not `weak`: the ROI's
    /// removal notification comes from its -dealloc and is compared with it.
    private unowned(unsafe) var roi: ROI?
    /// Not retained, as before; compared by identity with the object of the
    /// viewer's close notification.
    private unowned(unsafe) var curController: ViewerController?

    /// YES from -windowWillClose: on, as the flag of OSIWindowController: the
    /// lookups by nib name that reuse this window skip it, since its
    /// -windowWillClose: autoreleased it.
    @objc(windowWillClose) public private(set) var closing = false

    /// The "All with same name" check box. Its outlet has the name of the
    /// -allWithSameName method, so the nib sets it through -setAllWithSameName:.
    private(set) var allWithSameNameButton: NSButton?

    /// The "Show label" check box: whether the ROI's label, its name and
    /// measurements, is written beside it on the image.
    @IBOutlet var showLabelButton: NSButton!
    private var axesButton: NSButton?
    private var labelSpacing: NSLayoutConstraint?

    @IBOutlet var name: NSComboBox!
    /// A MyNSTextView in the nib.
    @IBOutlet var comments: MyNSTextView!
    @IBOutlet var colorButton: NSColorWell!
    @IBOutlet var thicknessSlider: NSSlider!
    @IBOutlet var opacitySlider: NSSlider!
    /// The outlet named `recalibrate`, beside the -recalibrate: action.
    @IBOutlet @objc(recalibrate) var recalibrateButton: NSButton!
    @IBOutlet var xyPlot: NSButton!
    @IBOutlet var exportToXMLButton: NSButton!
    @IBOutlet var recalibrateWindow: NSWindow!
    @IBOutlet var recalibrateValue: NSTextField!

    private var roiNames: NSArray?

    private var getName: Timer?

    /// What the name and the comments fields were last filled with, or gave
    /// the ROI. A field that still has it was not typed in: its text is not
    /// written to the ROI, which may have been renamed elsewhere since.
    private var previousName: String?
    private var previousComments: String?

    /// The ROIs that had the name of this one when it began to be edited, nil
    /// while it is not. They are kept, and not the name: one typed on the way
    /// to another can be that of other ROIs.
    private var namesakes: [ROI]?
    /// Those that took the name last typed here, nil when none was: they are
    /// told from the ROIs that had that name before.
    private var renamed: Set<ObjectIdentifier>?

    /// The undo steps of the edits made here.
    private let undoSteps = ROIEditSteps()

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

    @objc(setAllWithSameName:)
    func setAllWithSameName(_ button: NSButton?) {
        allWithSameNameButton = button
    }

    @objc(comboBoxWillPopUp:)
    public func comboBoxWillPopUp(_ notification: NSNotification!) {
        NSLog("will display...")
        let updatedNames = curController?.generateROINamesArray()?.copy() as? NSArray
        roiNames = updatedNames
        let comboBox = notification.object as? NSComboBox
        comboBox?.dataSource = self

        comboBox?.noteNumberOfItemsChanged()
        comboBox?.reloadData()
    }

    public func comboBox(_ aComboBox: NSComboBox, indexOfItemWithStringValue aString: String) -> Int {
        if roiNames == nil { roiNames = curController?.generateROINamesArray()?.copy() as? NSArray }

        let names = roiNames ?? NSArray()
        for i in 0..<names.count {
            if let name = names.object(at: i) as? NSString, name.isEqual(to: aString) { return i }
        }

        return NSNotFound
    }

    public func numberOfItems(in aComboBox: NSComboBox) -> Int {
        if roiNames == nil { roiNames = curController?.generateROINamesArray()?.copy() as? NSArray }
        return roiNames?.count ?? 0
    }

    public func comboBox(_ aComboBox: NSComboBox, objectValueForItemAt index: Int) -> Any? {
        if index >= 0 {
            if roiNames == nil { roiNames = curController?.generateROINamesArray()?.copy() as? NSArray }
            if let names = roiNames, index < names.count { return names.object(at: index) }
        }

        return nil
    }

    @IBAction @objc(roiSaveCurrent:)
    public func roiSaveCurrent(_ sender: Any!) {
        let panel = NSSavePanel()

        // [NSMutableArray arrayWithObject:curROI] raised without a ROI, which
        // ended the action.
        guard let current = roi else { return }
        let selectedROIs = NSMutableArray(object: current)

        panel.canSelectHiddenExtension = false
        panel.allowedContentTypes = [UTType(filenameExtension: "roi")!]

        panel.nameFieldStringValue = (selectedROIs.object(at: 0) as? ROI)?.name ?? ""

        panel.begin { result in
            if result != NSApplication.ModalResponse.OK {
                return
            }

            if let path = panel.url?.path {
                // Compatibility: released Horos/OsiriX .roi readers expect a typedstream.
                ViewerROIInterchange.saveArchive(selectedROIs, toFile: path)
            }
        }
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        previousName = nil
        roiNames = nil
    }

    @objc(CloseViewerNotification:)
    func CloseViewerNotification(_ note: NSNotification!) {
        if (note.object as AnyObject?) === curController {
            close()
        }
    }

    @objc(removeROI:)
    func removeROI(_ note: NSNotification!) {
        if (note.object as AnyObject?) === roi {
            // The removal notification can be sent from ROI dealloc. Do not write back to it.
            roi = nil
            close()
        }
    }

    @IBAction @objc(recalibrate:)
    public func recalibrate(_ sender: Any!) {
        // The images calibrated are those of the viewer, so the ruler has to be
        // on one of them: one of a reconstructed plane, or of another viewer,
        // measures other pixels.
        guard let ruler = roi, let viewer = curController, !ROIEditSteps.listed([ruler], in: viewer).isEmpty else {
            NSSound.beep()
            return
        }
        // A line across separate ultrasound panels cannot calibrate their
        // individual axes. Its pixel count is not a reference in centimetres.
        if let roi, roi.hasUltrasoundRegions && !roi.hasPhysicalScale { return }
        var pixels: Float = 0
        let length: Float = (roi?.points?.count ?? 0) >= 2 ? (roi?.mesureLength(&pixels) ?? 0) : 0
        if !pixels.isFinite || pixels <= 0 || !length.isFinite {
            HorosAlertPanel.runCritical(title: NSLocalizedString("Error", comment: ""),
                                        message: NSLocalizedString("Use a measurement line with a finite, nonzero length to calibrate the image.", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }
        recalibrateValue.stringValue = roi?.hasPhysicalScale == true ? String(format: "%0.3f", Double(length)) : ""
        window!.beginSheet(recalibrateWindow, completionHandler: nil)
        let result = NSApp.runModal(for: recalibrateWindow).rawValue
        recalibrateWindow.sheetParent?.endSheet(recalibrateWindow)
        recalibrateWindow.orderOut(nil)
        if result == 0 { return }

        let parsed = CalibrationNumber.parse(recalibrateValue.stringValue, locale: Locale.current)
        let requestedLength = parsed ?? 0
        // Entered length is in cm; spacing is in mm (RulerCalibration).
        let resolution = RulerCalibration.resolution(requestedCentimetres: Double(requestedLength), pixels: Double(pixels))
        // What an ultrasound image's 2D regions are scaled by: the ruler may have been read with one's own scale.
        let factor = RulerCalibration.factor(requestedCentimetres: Double(requestedLength), measuredCentimetres: Double(length))
        guard parsed != nil, requestedLength > 0, ViewerRulerCalibration(viewer: viewer).apply(resolution: resolution, factor: factor) else {
            HorosAlertPanel.runCritical(title: NSLocalizedString("Error", comment: ""),
                                        message: NSLocalizedString("Enter a positive, finite length that produces valid pixel spacing for every image.", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }
        NotificationCenter.default.post(name: NSNotification.Name.OsirixRecomputeROI, object: viewer, userInfo: nil)
        NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateView, object: viewer, userInfo: nil)
    }

    @IBAction @objc(acceptSheet:)
    public func acceptSheet(_ sender: Any!) {
        // [sender tag]: the OK and Cancel buttons of the sheet.
        let tag = (sender as? NSView)?.tag ?? (sender as? NSMenuItem)?.tag ?? 0
        NSApp.stopModal(withCode: NSApplication.ModalResponse(rawValue: tag))
    }

    @objc(allWithSameName)
    public func allWithSameName() -> Bool {
        return allWithSameNameButton?.state == .on
    }

    /// Stores what was typed in the fields in the ROI, the comments as one undo
    /// step; whether they changed. A name typed last goes first, as the timer
    /// would send it, in the step of its own editing. A ROI without comments
    /// keeps none: an empty one would be a change, after which nothing undone
    /// can be done again.
    @discardableResult
    private func storeNameAndComments() -> Bool {
        guard let roi else { return false }
        getName(nil)
        shareName()
        // stringWithString is very important - see NSText string !
        // The String -string returns still wraps the text view's
        // storage, and bridges back to it: NSString(string:) copies it.
        let text = NSString(string: comments.string) as String
        guard text != previousComments else { return false }
        previousComments = text
        guard (roi.comments ?? "") != text else { return false }
        undoSteps.record([roi], in: curController)
        roi.comments = text
        // The text of a text ROI is its name and its comments, put together as it is named.
        let named = roi.name
        roi.name = named
        return true
    }

    /// Shows the name and the comments the ROI was given elsewhere, each in
    /// its field unless something was typed there since.
    private func reloadFields() {
        guard let roi else { return }
        let named = roi.name ?? "", commented = roi.comments ?? ""
        if let name, named != previousName, name.stringValue == previousName {
            name.stringValue = named
            previousName = name.stringValue
            namesakes = nil
            renamed = nil
        }
        if let comments, commented != previousComments, comments.string == previousComments {
            comments.string = commented
            previousComments = NSString(string: comments.string) as String
        }
    }

    /// The text view does not end its editing when the window is left for the
    /// viewer, whose undo puts copies in place of its ROIs and closes this
    /// window: what was typed is stored before.
    @objc(windowDidResignKey:)
    public func windowDidResignKey(_ notification: NSNotification!) {
        if closing { return }
        if storeNameAndComments(), let roi { ROIEventEmitter.changed(roi) }
    }

    /// Records the undo step of a change of `property`, before it is made:
    /// one for all the ROIs it is for, and none when it leaves each as it is.
    private func recordStep(_ property: ROIEditSteps.Property, changes: Bool) {
        // The ROIs of the name being typed are changed too.
        shareName()
        guard let roi, changes || othersWithSameName().contains(where: { !Self.sameLook($0, roi) }) else { return }
        undoSteps.record(property, of: [roi], in: curController)
    }

    /// The ROIs "All with same name" gives the look of this one.
    private func othersWithSameName() -> [ROI] {
        guard allWithSameName(), let roi else { return [] }
        return roisNamed(as: roi)
    }

    private static func sameLook(_ a: ROI, _ b: ROI) -> Bool {
        a.thickness == b.thickness && a.opacity == b.opacity && ROIEditSteps.sameColor(a.rgbcolor, b.rgbcolor)
    }

    /// The end of an editing of the name, whose keys make one undo step.
    @objc(controlTextDidEndEditing:)
    public func controlTextDidEndEditing(_ notification: Notification) {
        guard (notification.object as AnyObject?) === name else { return }
        getName(nil)
        endNameEditing()
    }

    /// Gives the ROI the name typed so far. The others that "All with same
    /// name" renames with it wait for the end of the editing.
    private func typeName(_ newName: String?) {
        guard let roi, (roi.name ?? "") != (newName ?? "") else { return }
        let others = namesakes ?? roisNamed(as: roi)
        undoSteps.record(.name, of: [roi], in: curController)
        roi.name = newName
        namesakes = others
        ROIEventEmitter.changed(roi)
    }

    /// The other ROIs of the time point shown that have the name of `roi`.
    private func roisNamed(as roi: ROI) -> [ROI] {
        ((curController?.roiList() as? [[ROI]]) ?? []).joined().filter { $0 !== roi && objcEqualStrings($0.name, roi.name) }
    }

    /// With "All with same name", gives the name and the look of the ROI to the
    /// ROIs that had its name when it began to be edited and are still there,
    /// in the undo step of the editing.
    private func shareName() {
        share(with: namesakes ?? [])
    }

    private func share(with rois: [ROI]) {
        guard allWithSameName(), let roi, let viewer = curController else { return }
        let others = ROIEditSteps.listed(rois, in: viewer).filter { !objcEqualStrings($0.name, roi.name) || !Self.sameLook($0, roi) }
        guard !others.isEmpty else { return }
        undoSteps.record(.name, of: [roi], in: viewer)
        for other in others {
            other.rgbcolor = roi.rgbcolor
            other.thickness = roi.thickness
            other.opacity = roi.opacity
            other.name = roi.name
            ROIEventEmitter.changed(other)
        }
    }

    private func endNameEditing() {
        shareName()
        if let namesakes { renamed = allWithSameName() ? Set(namesakes.map(ObjectIdentifier.init)) : nil }
        namesakes = nil
        undoSteps.endEditing()
    }

    /// The selection of `selected`, which every 2D view hears of and passes on
    /// with its own viewer: only the viewer that has the ROI, on any image and
    /// time point, is the one it is edited, renamed and calibrated in.
    func showSelected(_ selected: ROI?, of viewer: ViewerController?) {
        guard !closing, let selected, let viewer, selected !== roi || viewer !== curController,
              !ROIEditSteps.listed([selected], in: viewer).isEmpty else { return }
        setROI(selected, viewer)
    }

    @objc(setROI::)
    public func setROI(_ iroi: ROI!, _ c: ViewerController!) {
        if roi === iroi {
            // The same ROI, clicked in the viewer that has it.
            if c != nil { curController = c }
            return
        }

        storeNameAndComments()

        NotificationCenter.default.post(name: NSNotification.Name.OsirixROIChange, object: roi, userInfo: nil)

        curController = c
        roi = iroi
        namesakes = nil
        renamed = nil
        undoSteps.endEditing()

        let rgb = roi?.rgbcolor ?? RGBColor()
        // Match setColor: so applying the displayed color does not convert device RGB again.
        let color = NSColor(calibratedRed: CGFloat(Double(rgb.red) / 65535.0), green: CGFloat(Double(rgb.green) / 65535.0), blue: CGFloat(Double(rgb.blue) / 65535.0), alpha: 1.0)

        colorButton?.color = color

        thicknessSlider?.floatValue = roi?.thickness ?? 0
        opacitySlider?.floatValue = roi?.opacity ?? 0
        showLabelButton?.state = (roi?.displayTextualData ?? true) ? .on : .off
        updateAxesButton()

        // Filling the field ends the editing it was in, which sends its text:
        // that is no editing of the ROI now shown.
        let shown = roi
        roi = nil
        name?.stringValue = shown?.name ?? ""
        previousName = name?.stringValue
        name?.selectText(self)
        roi = shown
        comments?.string = roi?.comments ?? ""
        previousComments = comments.map { NSString(string: $0.string) as String }

        recalibrateButton?.isEnabled = roi?.type == .tMesure && (roi?.hasUltrasoundRegions != true || roi?.hasPhysicalScale == true)

        if roi?.type == .tMesure { xyPlot?.isEnabled = true } else { xyPlot?.isEnabled = false }

        if roi?.type == .tLayerROI { exportToXMLButton?.isEnabled = false } else { exportToXMLButton?.isEnabled = true }
    }

    @objc(roiChange:)
    func roiChange(_ notification: NSNotification!) {
        guard let changed = notification.object as AnyObject?, changed === roi else { return }
        reloadFields()
    }

    @objc(getName:)
    func getName(_ theTimer: Timer!) {
        if objcEqualStrings(name?.stringValue, previousName) == false {
            previousName = name?.stringValue
            typeName(previousName)
        }
        // The comments of a ROI change without an announcement.
        reloadFields()
    }

    @objc(initWithROI::)
    public convenience init(roi iroi: ROI!, _ c: ViewerController!) {
        self.init(windowNibName: "ROI")

        window?.setFrameAutosaveName("ROIInfoWindow")
        NotificationCenter.default.addObserver(self, selector: #selector(roiChange(_:)), name: NSNotification.Name.OsirixROIChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(removeROI(_:)), name: NSNotification.Name.OsirixRemoveROI, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(CloseViewerNotification(_:)), name: NSNotification.Name.OsirixCloseViewer, object: nil)

        getName = Timer.scheduledTimer(timeInterval: 0.1, target: self, selector: #selector(getName(_:)), userInfo: nil, repeats: true)

        setROI(iroi, c)
    }

    @objc(windowWillClose:)
    public func windowWillClose(_ notification: NSNotification!) {
        // Removal and viewer-close notifications can precede the window delegate callback.
        if closing { return }
        closing = true
        NotificationCenter.default.removeObserver(self)
        window?.acceptsMouseMovedEvents = false

        getName?.invalidate()
        getName = nil

        ROI.saveDefaultSettings()

        storeNameAndComments()
        roi = nil
        curController = nil

        NotificationCenter.default.post(name: NSNotification.Name.OsirixROIChange, object: roi, userInfo: nil)

        // [self autorelease]: the reference the code that made it kept.
        _ = Unmanaged.passUnretained(self).autorelease()
    }

    @objc(setAllMatchingROIsToSameParamsAs:withNewName:)
    func setAllMatchingROIsToSameParams(as iROI: ROI!, withNewName newName: String!) {
        setAllMatchingROIsToSameParams(as: iROI, matchingName: iROI?.name, withNewName: newName)
    }

    @objc(setAllMatchingROIsToSameParamsAs:matchingName:withNewName:)
    func setAllMatchingROIsToSameParams(as iROI: ROI!, matchingName: String!, withNewName newName: String!) {
        let roiSeriesList = curController?.roiList() ?? NSMutableArray()

        for case let roiImageList as NSArray in roiSeriesList {
            for case let candidate as ROI in roiImageList {
                if candidate === roi { continue }

                if objcEqualStrings(candidate.name, matchingName) {
                    candidate.rgbcolor = iROI?.rgbcolor ?? RGBColor()
                    candidate.thickness = iROI?.thickness ?? 0
                    candidate.opacity = iROI?.opacity ?? 0
                    if newName != nil {
                        candidate.name = newName
                    }
                    NotificationCenter.default.post(name: NSNotification.Name.OsirixROIChange, object: candidate, userInfo: nil)
                }
            }
        }
    }

    @objc(presentRenameFailure:previousName:)
    func presentRenameFailure(_ exception: NSException!, previousName: String!) {
        NSLog("ROIWindow: renaming failed (%@: %@); name kept as %@", exception.name.rawValue, exception.reason ?? "(null)", previousName ?? "(null)")

        if let previousName = previousName {
            name?.stringValue = previousName
        }

        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = NSLocalizedString("ROI Rename Error", comment: "")
        alert.informativeText = exception.name == .mallocException
            ? NSLocalizedString("There is not enough memory to rename the ROI. The previous name was kept.", comment: "")
            : String(format: NSLocalizedString("The ROI could not be renamed. The previous name was kept.\n\n%@", comment: ""), exception.reason ?? "")
        alert.runModal()
    }

    @objc(removeAllROIsWithName:)
    func removeAllROIsWithName(_ roiName: String!) {
        let roiSeriesList = curController?.roiList() ?? NSMutableArray()

        for case let roiImageList as NSMutableArray in roiSeriesList {
            var j = 0

            while j < roiImageList.count {
                let roi = roiImageList.object(at: j) as? ROI

                if objcEqualStrings(roi?.name, roiName) {
                    roiImageList.removeObject(at: j)
                    j -= 1
                }
                j += 1
            }
        }
        curController?.imageView()?.needsDisplay = true

        // Closes the window: its -windowWillClose: stores the name and
        // comments in the ROI and autoreleases this controller, as the direct
        // call did, but no longer leaves the window on screen without it.
        close()
    }

    /// The name entered, or chosen in the list: its editing is over. Entered as
    /// it was, the ROIs of that name take the look of this one. The field sends
    /// it once more when it is left: a group renamed as another one leaves the
    /// look of that one as it is.
    @IBAction @objc(setTextData:)
    public func setTextData(_ sender: Any!) {
        let newName = (sender as? NSControl)?.stringValue
        if let name, name.stringValue != newName { name.stringValue = newName ?? "" }
        previousName = name?.stringValue
        typeName(newName)
        if namesakes == nil, let roi { share(with: roisNamed(as: roi).filter { renamed?.contains(ObjectIdentifier($0)) ?? true }) }
        endNameEditing()
    }

    @IBAction @objc(setThickness:)
    public func setThickness(_ sender: NSSlider!) {
        // A ROI keeps the thickness rounded.
        recordStep(.thickness, changes: roi?.thickness != sender.floatValue.rounded())
        roi?.thickness = sender.floatValue
        NotificationCenter.default.post(name: NSNotification.Name.OsirixROIChange, object: roi, userInfo: nil)

        if allWithSameName() { setAllMatchingROIsToSameParams(as: roi, withNewName: roi?.name) }
    }

    @IBAction @objc(setOpacity:)
    public func setOpacity(_ sender: NSSlider!) {
        recordStep(.opacity, changes: roi?.opacity != sender.floatValue)
        roi?.opacity = sender.floatValue
        NotificationCenter.default.post(name: NSNotification.Name.OsirixROIChange, object: roi, userInfo: nil)

        if allWithSameName() { setAllMatchingROIsToSameParams(as: roi, withNewName: roi?.name) }
    }

    /// Insert the option below Show label only while inspecting an automatic
    /// structure. The original row spacing returns for other ROI types.
    private func updateAxesButton() {
        guard let link = roi?.structureLink else {
            axesButton?.removeFromSuperview()
            axesButton = nil
            labelSpacing?.isActive = true
            labelSpacing = nil
            return
        }
        if axesButton == nil, let label = showLabelButton, let panel = label.superview,
           let gap = panel.constraints.first(where: {
               $0.secondItem === label && $0.secondAttribute == .bottom && $0.firstAttribute == .top
           }), let next = gap.firstItem as? NSView {
            let button = NSButton(checkboxWithTitle: NSLocalizedString("Show 3D diameters", comment: "Automatic brush ROI"),
                                  target: self, action: #selector(setAxesShown(_:)))
            button.toolTip = NSLocalizedString("Project the three diameters of this structure onto each slice.", comment: "Automatic brush ROI")
            button.controlSize = label.controlSize
            button.font = label.font
            button.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(button)
            labelSpacing = gap
            gap.isActive = false
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                button.trailingAnchor.constraint(lessThanOrEqualTo: panel.trailingAnchor, constant: -10),
                button.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 5),
                next.topAnchor.constraint(equalTo: button.bottomAnchor, constant: gap.constant)
            ])
            axesButton = button
        }
        axesButton?.state = link.showsAxes ? .on : .off
    }

    /// Display choices follow the measured group in this phase, independently
    /// of manual ROIs that happen to share its name.
    private func updateStructure(_ change: (ROI) -> Void) {
        guard let edited = roi, let group = edited.structureLink?.group(named: edited.name), let viewer = curController,
              let slices = ViewerROISlices(viewer, movie: Int(viewer.horos_curMovieIndex)) else { return }
        let members = slices.all.joined().filter { $0.structureLink?.group(named: $0.name) == group }
        guard members.contains(where: { $0 === edited }) else { return }
        for member in members {
            change(member)
            ROIEventEmitter.changed(member)
        }
        viewer.needsDisplayUpdate()
    }

    @objc private func setAxesShown(_ sender: NSButton) {
        let shown = sender.state == .on
        if let roi { undoSteps.record([roi], in: curController) }
        updateStructure { $0.structureLink?.showsAxes = shown }
    }

    /// Shows or hides the label of the ROI on the image, and with "All with
    /// same name" checked the labels of the ROIs of its name. The ROI itself
    /// stays drawn and selectable. The choice is the ROI's own
    /// `displayTextualData`, saved and copied with it.
    @IBAction @objc(setLabelShown:)
    public func setLabelShown(_ sender: NSButton!) {
        guard let edited = roi else { return }
        let shown = sender.state == .on
        // The ROIs of the name being typed have their labels changed too.
        shareName()
        undoSteps.record([edited], in: curController)
        if edited.structureLink != nil {
            updateStructure { $0.displayTextualData = shown }
            return
        }
        edited.displayTextualData = shown
        ROIEventEmitter.changed(edited)

        if allWithSameName() {
            for slice in (curController?.roiList() as? [Any]) ?? [] {
                for case let other as ROI in (slice as? [Any]) ?? [] where other !== edited && objcEqualStrings(other.name, edited.name) {
                    other.displayTextualData = shown
                    ROIEventEmitter.changed(other)
                }
            }
        }
    }

    @IBAction @objc(setColor:)
    public func setColor(_ sender: NSColorWell!) {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0

        sender.color.usingColorSpace(.genericRGB)?.getRed(&r, green: &g, blue: &b, alpha: nil)

        var c = RGBColor()

        c.red = roiChartUInt16(Double(r) * 65535.0)
        c.green = roiChartUInt16(Double(g) * 65535.0)
        c.blue = roiChartUInt16(Double(b) * 65535.0)

        recordStep(.color, changes: roi.map { !ROIEditSteps.sameColor($0.rgbcolor, c) } ?? false)
        roi?.rgbcolor = c
        NotificationCenter.default.post(name: NSNotification.Name.OsirixROIChange, object: roi, userInfo: nil)

        if allWithSameName() { setAllMatchingROIsToSameParams(as: roi, withNewName: roi?.name) }

        comments?.textColor = nil
    }

    @objc(addROIValues:dictionary:)
    class func addROIValues(_ r: ROI!, dictionary d: NSMutableDictionary!) {
        if let name = r?.name, (name as NSString).length > 0 {
            d?.setObject(name, forKey: "Name" as NSString)
        }

        if let comments = r?.comments, (comments as NSString).length > 0 {
            d?.setObject(comments, forKey: "Comments" as NSString)
        }

        // The points alone do not say what they are of.
        if let r, let kind = ROIInterchangeType(rawValue: Int(r.type.rawValue)) {
            d?[ROIEditing.xmlTypeKey] = kind.name
            d?[ROIEditing.xmlSmoothedKey] = r.isSpline
        }

        let roiPoints = NSMutableArray()
        for case let p as MyPoint in r?.points ?? NSMutableArray() {
            roiPoints.add(NSStringFromPoint(p.point))
        }

        d?.setObject(roiPoints, forKey: "ROIPoints" as NSString)

        // Each is computed twice, as before.
        if r?.dataString() != nil {
            d?.setObject(r.dataString() as Any, forKey: "DataSummary" as NSString)
        }

        if r?.dataValues() != nil {
            d?.setObject(r.dataValues() as Any, forKey: "DataValues" as NSString)
        }
    }

    @IBAction @objc(exportData:)
    public func exportData(_ sender: Any!) {
        // The ROIs of the name being typed are exported too.
        shareName()
        var physicalLength = roi is HorosVolumeLengthROI
        if allWithSameName() {
            for case let slice as NSArray in curController?.roiList() ?? NSMutableArray() {
                for case let other as ROI in slice {
                    if objcEqualStrings(other.name, roi?.name) && other is HorosVolumeLengthROI { physicalLength = true }
                }
            }
        }
        if physicalLength {
            HorosAlertPanel.run(title: NSLocalizedString("Export to XML", comment: ""),
                                message: NSLocalizedString("XML cannot preserve a Length between slices. Use Export ROIs as JSON or save the ROI archive instead.", comment: ""),
                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }

        if roi?.type == .tPlain {
            let confirm = HorosAlertPanel.runInformational(title: NSLocalizedString("Export to XML", comment: ""), message: NSLocalizedString("Exporting this kind of ROI to XML will only export the contour line.", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil)
            if confirm == 0 { return }
        } else if roi?.type == .tLayerROI {
            HorosAlertPanel.run(title: NSLocalizedString("Export to XML", comment: ""), message: NSLocalizedString("This kind of ROI can not be exported to XML.", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }

        let panel = NSSavePanel()
        panel.canSelectHiddenExtension = false
        panel.allowedContentTypes = [UTType(filenameExtension: "xml")!]
        panel.nameFieldStringValue = roi?.name ?? ""

        panel.begin { result in
            if result != NSApplication.ModalResponse.OK {
                return
            }

            let xml = NSMutableDictionary()

            if self.allWithSameName() {
                xml.setObject(ROIXMLExport.entries(ofROIsNamed: self.roi?.name, in: self.curController), forKey: "ROI array" as NSString)
            } else { // Output curROI only
                ROIWindow.addROIValues(self.roi, dictionary: xml)
            }

            if let url = panel.url {
                ViewerROIInterchange.saveXML(xml, to: url)
            }
        }
    }

    @IBAction @objc(histogram:)
    public func histogram(_ sender: Any!) {
        let winList = NSApp.windows
        var found = false

        for loopItem in winList {
            if let controller = loopItem.windowController, controller.windowNibName == "Histogram", !horosWindowControllerIsClosing(controller) {
                if (controller as AnyObject).curROI?() === roi {
                    found = true
                    controller.window?.makeKeyAndOrderFront(self)
                }
            }
        }

        if found == false {
            if (roi?.points?.count ?? 0) > 0 {
                let roiWin = HistoWindow(roi: roi)
                // [[HistoWindow alloc] initWithROI:] was not released: the
                // controller releases itself when its window closes.
                _ = Unmanaged.passRetained(roiWin)
                roiWin.showWindow(self)
            } else {
                HorosAlertPanel.run(title: NSLocalizedString("Error", comment: ""), message: NSLocalizedString("Cannot create an histogram from this ROI.", comment: ""), defaultButton: nil, alternateButton: nil, otherButton: nil)
            }
        }
    }

    @IBAction @objc(plot:)
    public func plot(_ sender: Any!) {
        let winList = NSApp.windows
        var found = false

        for loopItem in winList {
            if let controller = loopItem.windowController, controller.windowNibName == "Plot", !horosWindowControllerIsClosing(controller) {
                if (controller as AnyObject).curROI?() === roi {
                    found = true
                    controller.window?.makeKeyAndOrderFront(self)
                }
            }
        }

        if found == false {
            let roiWin = PlotWindow(roi: roi)
            // [[PlotWindow alloc] initWithROI:] was not released: the
            // controller releases itself when its window closes.
            _ = Unmanaged.passRetained(roiWin)
            roiWin.showWindow(self)
        }
    }

    @objc(curROI)
    public func curROI() -> ROI! {
        return roi
    }
}

/// The calibration of a series with a ruler, on the images of every time point
/// of the viewer and on their ROIs: the same length measures the same on each.
@MainActor struct ViewerRulerCalibration {
    let viewer: ViewerController

    /// Gives every image the spacing `resolution`, in mm along X, and the Y one
    /// in its proportion; an image with ultrasound regions, and its 2D regions,
    /// are scaled by `factor` instead. Answers false, with nothing changed, when
    /// an image of any time point would have a spacing that is not valid.
    func apply(resolution: Double, factor: Double?) -> Bool {
        guard Self.isSpacing(resolution) else { return false }
        let stacks = (0..<max(Int(viewer.horos_maxMovieIndex), 1)).map { viewer.horos_pixList(at: $0) as? [DCMPix] ?? [] }
        // Time points can share an image, and the copy of an image shares its
        // regions with it: each is calibrated once, or it would take the factor twice.
        var images = Set<ObjectIdentifier>(), regions = Set<ObjectIdentifier>()
        var calibrations: [(pix: DCMPix, vertical: Double)] = []
        for pix in stacks.joined() where images.insert(ObjectIdentifier(pix)).inserted {
            let previousX = pix.pixelSpacingX
            let vertical = RulerCalibration.verticalSpacing(previousX: previousX, previousY: pix.pixelSpacingY, resolution: resolution)
            guard previousX.isFinite, previousX >= 0, Self.isSpacing(vertical) else { return false }
            calibrations.append((pix, vertical))
        }

        for (pix, vertical) in calibrations {
            pix.measurementScaleSource = .manual
            if let factor, pix.hasUSRegions(), pix.pixelSpacingX != 0, pix.pixelSpacingY != 0 {
                // The image and each of its 2D regions in centimetres keep
                // their proportions: a ruler inside a region is read with
                // that region's scale, not with the image's.
                pix.pixelSpacingX = Double(Float(pix.pixelSpacingX * factor))
                pix.pixelSpacingY = Double(Float(pix.pixelSpacingY * factor))
                for case let region as USRegion in pix.usRegions ?? []
                where region.pixelSpacing != nil && regions.insert(ObjectIdentifier(region)).inserted {
                    region.physicalDeltaX *= factor
                    region.physicalDeltaY *= factor
                }
                continue
            }
            pix.pixelSpacingX = Double(Float(resolution))
            pix.pixelSpacingY = Double(Float(vertical))
        }

        // Calibration changes physical units, not the ROI's image coordinates.
        // Update every ROI now; waiting for a draw leaves off-screen measurements stale.
        for (movie, stack) in stacks.enumerated() {
            let rois = ViewerROISlices(viewer, movie: movie)
            for (index, pix) in stack.enumerated() {
                for roi in rois?.rois(at: index) ?? [] {
                    roi.pixelSpacingX = pix.pixelSpacingX
                    roi.pixelSpacingY = pix.pixelSpacingY
                    ViewerIntersliceMeasure.expire(roi)
                }
            }
        }
        return true
    }

    /// Whether `value` can be a pixel spacing, also as the Float it is kept in.
    private static func isSpacing(_ value: Double) -> Bool {
        value.isFinite && value > 0 && value <= Double(Float.greatestFiniteMagnitude) && Float(value) > 0
    }
}

/// The ROIs that Export to XML writes with "All with same name" checked.
@MainActor enum ROIXMLExport {

    /// The values of the ROIs named `name` on every image of the time point
    /// shown, once for each image that lists them. Each is measured on that
    /// image: a ROI made since the series was opened has no image before its
    /// own is shown, or has the one shown then. The entry says which image it
    /// is by the number the viewer shows and by its file (ROIXMLPlacement).
    static func entries(ofROIsNamed name: String?, in viewer: ViewerController?) -> [NSMutableDictionary] {
        let lists = viewer?.roiList() as? [Any] ?? [], images = viewer?.pixList() as? [Any] ?? []
        let flipped = viewer?.imageView()?.flippedData ?? false
        var entries: [NSMutableDictionary] = []

        for (i, list) in lists.enumerated() {
            for case let roi as ROI in list as? [Any] ?? [] where objcEqualStrings(roi.name, name) {
                let entry = NSMutableDictionary(), pix = i < images.count ? images[i] as? DCMPix : nil
                addValues(of: roi, on: pix, to: entry)
                entry[ROIXMLPlacement.sliceKey] = ROIXMLPlacement.number(ofIndex: i, count: lists.count, flipped: flipped)
                if let image = ViewROIEditing.XMLImages.image(of: pix) {
                    entry[ROIXMLPlacement.instanceKey] = image.sopInstanceUID
                    entry[ROIXMLPlacement.frameKey] = image.frame
                }
                entries.append(entry)
            }
        }
        return entries
    }

    /// A ROI shown on every image is one ROI: its statistics are those of the
    /// last image it was measured on, taken again for each, and it is left on
    /// the image it had.
    private static func addValues(of roi: ROI, on pix: DCMPix?, to entry: NSMutableDictionary) {
        guard let pix else { return ROIWindow.addROIValues(roi, dictionary: entry) }
        let before = roi.isAliased ? roi.pix as DCMPix? : pix
        roi.pix = pix
        roi.forgetStatistics()
        ROIWindow.addROIValues(roi, dictionary: entry)
        if roi.isAliased {
            roi.pix = before
            roi.forgetStatistics()
        }
    }
}
