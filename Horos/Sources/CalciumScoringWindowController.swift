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
import IsiXPreferences
import IsiXROI

/// Manages the Window for creating Calcium Scoring ROIs (CalciumScoring.xib):
/// a click in the viewer is the seed of a region growing between the
/// scanner's thresholds, whose ROI is named after the chosen vessel; the
/// table sums the score, mass and volume of each vessel's ROIs.
///
/// Implemented in Swift: the Objective-C name, the selectors and the keys the
/// nib binds are those of the former class. The region growing and the
/// overlap of ROIs are in CalciumScoringWindowController+Segmentation.swift,
/// the report and its DICOM PDF in CalciumScoringWindowController+Report.swift,
/// the rules in IsiXROI's CalciumScoring.
///
/// The viewer creates the window with alloc/init and keeps no reference to it:
/// the window controller releases itself when its window closes.
@objc(CalciumScoringWindowController)
public final class CalciumScoringWindowController: NSWindowController, NSWindowDelegate {
    /// Not retained, as the former ivar: the window closes when its viewer does.
    unowned(unsafe) var viewer: ViewerController?
    /// YES from -windowWillClose: on, as the flag of OSIWindowController:
    /// -[ViewerController calciumScoring:] does not reuse a window whose
    /// controller is closing, since its -windowWillClose: autoreleased it.
    @objc(windowWillClose) public private(set) var closing = false

    // The instance variables of the former Horos and OsiriX plugin SDK, each
    // a stored field with the type its header declared: a plugin reads and
    // writes them at the exported offset, and no setter runs. With the viewer
    // above, the seed and the outlet of the printed view below, they are the
    // window's state; the controller releases the objects when it goes.
    // Nothing stands behind _resultsViewer, which that SDK never wrote.
    var storedCTType: Int32 = 0
    var storedLowerThreshold: Int32 = 0
    var storedUpperThreshold: Int32 = 0
    var _rois: NSMutableSet? = NSMutableSet()
    var _roiName: NSString?
    var _vessels: NSArray? = NSMutableArray()
    var _vesselNames: NSArray? = NSArray()
    var _startingPointPixelPosition: NSString?
    var _startingPointWorldPosition: NSString?
    var _startingPointValue: NSString?
    var storedTotalCalciumScore: Float = 0
    var storedTotalCalciumMass: Float = 0
    var storedTotalCalciumVolume: Float = 0
    unowned(unsafe) var _resultsViewer: ViewerController?

    /// The objects above as the window's code uses them: a set or a list a
    /// plugin set to nil is an empty one.
    private var storedROIs: NSMutableSet {
        get {
            if let rois = _rois { return rois }
            let rois = NSMutableSet()
            _rois = rois
            return rois
        }
        set { _rois = newValue }
    }
    private var storedROIName: String? {
        get { _roiName as String? }
        set { _roiName = newValue as NSString? }
    }
    private var storedVessels: NSArray {
        get { _vessels ?? NSArray() }
        set { _vessels = newValue }
    }
    private var storedVesselNames: NSArray {
        get { _vesselNames ?? NSArray() }
        set { _vesselNames = newValue }
    }
    private var storedStartingPointPixelPosition: String? {
        get { _startingPointPixelPosition as String? }
        set { _startingPointPixelPosition = newValue as NSString? }
    }
    private var storedStartingPointWorldPosition: String? {
        get { _startingPointWorldPosition as String? }
        set { _startingPointWorldPosition = newValue as NSString? }
    }
    private var storedStartingPointValue: String? {
        get { _startingPointValue as String? }
        set { _startingPointValue = newValue as NSString? }
    }

    /// The seed of the region growing, in pixels of the current image; none
    /// at 0 on either axis.
    var startingPoint = NSPoint.zero

    /// The view printed and saved as a PDF.
    @IBOutlet var _printView: NSView?

    /// The time points whose lesions the table sums: the one shown when the
    /// window opened and each one clicked on, or given a lesion, since.
    var scoredTimePoints: Set<Int32> = []

    /// The texts of the nib come from the catalog in a language that has no
    /// copy of it.
    public override func loadWindow() {
        if !loadWindowReadingCatalog() { super.loadWindow() }
    }

    public override var windowNibName: NSNib.Name? {
        return "CalciumScoring"
    }

    /// The localized names of the four vessels, in the table's order.
    static var defaultVesselNames: [String] {
        [NSLocalizedString("Left Coronary Artery", comment: ""),
         NSLocalizedString("Left Anterior Descending Artery", comment: ""),
         NSLocalizedString("Left Circumflex Artery", comment: ""),
         NSLocalizedString("Right Coronary Artery", comment: "")]
    }

    /// Which vessel a lesion counts for, by the name it was saved with in any
    /// language of the application.
    static let lesionNames = CalciumScoringNames(
        arteries: zip(defaultVesselNames, ["Left Coronary Artery", "Left Anterior Descending Artery",
                                           "Left Circumflex Artery", "Right Coronary Artery"]).map { ($0, savedTexts(of: $1)) },
        previews: savedTexts(of: "Segmentation Preview"))

    /// `key` in every language, as the catalogs write it now and as they wrote it.
    private static func savedTexts(of key: String) -> Set<String> {
        AnyLanguage.texts(of: key).union(CalciumScoringNames.formerTexts[key, default: []])
    }

    /// The row of the table `roi` counts in.
    static func vessel(of roi: ROI) -> String {
        let name = roi.name ?? ""
        return lesionNames.vessel(of: name) ?? name
    }

    // MARK: - Life cycle

    /// -initWithWindowNibName:@"CalciumScoring"; the window loads when shown.
    @objc(initWithViewer:)
    public init(viewer: ViewerController!) {
        super.init(window: nil)

        self.viewer = viewer
        upperThreshold = CalciumScoringScanner.defaultUpperThreshold
        ctType = Int32(truncatingIfNeeded: PreferencesSource.process.preferences[ViewerPreferences.calciumScoreCTType])

        let vesselNames = Self.defaultVesselNames
        storedVesselNames = vesselNames as NSArray

        let vessels = NSMutableArray()
        storedVessels = vessels
        for name in vesselNames {
            vessels.add(CalciumScoringVessels.row(name: name))
        }
        vessels.add(CalciumScoringVessels.row(name: NSLocalizedString("Total", comment: "")))
        readROIs(adding: viewer.map { Int32($0.curMovieIndex()) })

        roiName = NSLocalizedString("Left Coronary Artery", comment: "")
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(mouseViewerDown(_:)), name: .OsirixMouseDown, object: nil)
        nc.addObserver(self, selector: #selector(drawStartingPoint(_:)), name: .HorosDrawObjectsCanvas, object: nil)
        nc.addObserver(self, selector: #selector(addedROI(_:)), name: .OsirixAddROI, object: nil)
        nc.addObserver(self, selector: #selector(removeROI(_:)), name: .OsirixRemoveROI, object: nil)
        nc.addObserver(self, selector: #selector(restoredROIs(_:)), name: ViewerUndoQueue.restoredROIs, object: nil)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    public override func windowDidLoad() {
        super.windowDidLoad()

        Self.showDashes(in: window?.contentView)
        Self.showDashes(in: _printView)
        updateTotals()

        window?.delegate = self

        NotificationCenter.default.addObserver(self, selector: #selector(updateTotalsAsMain(_:)),
                                               name: NSWindow.didBecomeMainNotification, object: window)

        NotificationCenter.default.addObserver(self, selector: #selector(closeViewerNotification(_:)),
                                               name: .OsirixCloseViewer, object: nil)
    }

    @objc public func windowWillClose(_ notification: Notification) {
        closing = true

        NotificationCenter.default.removeObserver(self)
        discardPreview()

        // The former [self autorelease]: balances the reference the viewer's
        // alloc/init left, once the current autorelease pool drains.
        _ = Unmanaged.passUnretained(self).autorelease()
    }

    @objc(CloseViewerNotification:)
    func closeViewerNotification(_ note: Notification!) {
        if (note.object as AnyObject?) === viewer {
            window?.close()
        }
    }

    // MARK: - What the nib binds

    /// The scanner type: 0 electron beam CT, 1 multi-slice CT. It sets the
    /// lower threshold, is remembered in the preferences and updates the totals.
    @objc public dynamic var ctType: Int32 {
        get { storedCTType }
        set {
            storedCTType = newValue
            if let lowerThreshold = CalciumScoringScanner.lowerThreshold(ctType: storedCTType) {
                self.lowerThreshold = lowerThreshold
            }
            PreferencesSource.process.preferences.set(Int(storedCTType), for: ViewerPreferences.calciumScoreCTType)
            updateTotals()
        }
    }

    @objc public dynamic var lowerThreshold: Int32 {
        get { storedLowerThreshold }
        set {
            NSLog("set Lower Threshold: %d", newValue)
            storedLowerThreshold = newValue
        }
    }

    @objc public dynamic var upperThreshold: Int32 {
        get { storedUpperThreshold }
        set { storedUpperThreshold = newValue }
    }

    @objc public dynamic var rois: NSMutableSet! {
        get { storedROIs }
        set { storedROIs = newValue ?? NSMutableSet() }
    }

    /// The name of the ROIs a click grows: a vessel of the table. A new name
    /// becomes a vessel, with a row before the Total row.
    @objc public dynamic var roiName: String! {
        get { storedROIName }
        set {
            storedROIName = newValue
            if let newValue { addVessel(Self.lesionNames.vessel(of: newValue) ?? newValue) }
        }
    }

    /// Offers `name` among the vessels and gives it a row before the Total row,
    /// unless it has them.
    func addVessel(_ name: String) {
        if CalciumScoringVessels.contains(storedVesselNames as? [String] ?? [], name: name) { return }
        vesselNames = storedVesselNames.adding(name) as NSArray
        let rowNames = storedVessels.compactMap { ($0 as AnyObject).value(forKey: "vesselName") as? String }
        if let index = CalciumScoringVessels.insertionIndex(forName: name, rowNames: rowNames) {
            let vessels = NSMutableArray(array: storedVessels)
            vessels.insert(CalciumScoringVessels.row(name: name), at: index)
            self.vessels = vessels
        }
    }

    @objc public dynamic var startingPointPixelPosition: String! {
        get { storedStartingPointPixelPosition }
        set { storedStartingPointPixelPosition = newValue }
    }

    @objc public dynamic var startingPointWorldPosition: String! {
        get { storedStartingPointWorldPosition }
        set { storedStartingPointWorldPosition = newValue }
    }

    @objc public dynamic var startingPointValue: String! {
        get { storedStartingPointValue }
        set { storedStartingPointValue = newValue }
    }

    @objc public dynamic var totalCalciumScore: Float {
        get { storedTotalCalciumScore }
        set { storedTotalCalciumScore = newValue }
    }

    @objc public dynamic var totalCalciumMass: Float {
        get { storedTotalCalciumMass }
        set { storedTotalCalciumMass = newValue }
    }

    @objc public dynamic var totalCalciumVolume: Float {
        get { storedTotalCalciumVolume }
        set { storedTotalCalciumVolume = newValue }
    }

    /// The rows of the table: one dictionary per vessel and the Total row.
    @objc public dynamic var vessels: NSArray! {
        get { storedVessels }
        set { storedVessels = newValue ?? NSArray() }
    }

    @objc public dynamic var vesselNames: NSArray! {
        get { storedVesselNames }
        set { storedVesselNames = newValue ?? NSArray() }
    }

    // MARK: - The viewer

    /// Whether the table sums `roi`: the masks this window marked, of every
    /// vessel, the previews left out.
    private func isLesion(_ roi: ROI) -> Bool {
        Self.lesionNames.isLesion(named: roi.name ?? "", isMask: roi.type == .tPlain, isScored: roi.displayCalciumScoring)
    }

    /// Reads from the viewer the lesions the table sums, those of `timePoint`
    /// from now on among them. The ones known stay: a click on a lesion
    /// renamed since still replaces it.
    func readROIs(adding timePoint: Int32? = nil) {
        if let timePoint { scoredTimePoints.insert(timePoint) }
        guard let viewer else { return }
        for timePoint in scoredTimePoints.sorted() {
            storedROIs.addObjects(from: ViewerROIQueries.rois(in: viewer, movie: Int(timePoint), matching: isLesion))
        }
    }

    /// An undo or a redo put copies in place of every ROI of the viewer, the
    /// scored lesions among them, after announcing the removal of each.
    @objc(restoredROIs:)
    func restoredROIs(_ note: Notification!) {
        guard let viewer, (note.object as AnyObject?) === viewer else { return }
        storedROIs = NSMutableSet()
        readROIs()
        updateTotals()
    }

    /// A ROI was pasted, imported or drawn in a viewer: a lesion of this one
    /// enters the table, on whichever time point it is. The notice comes from
    /// a view, a viewer or a tool, so the ROI is looked for in the lists.
    @objc(addedROI:)
    func addedROI(_ note: Notification!) {
        guard let viewer, let roi = note.userInfo?["ROI"] as? ROI, isLesion(roi),
              let timePoint = (0..<Int(viewer.horos_maxMovieIndex)).first(where: { timePoint in
                  ViewerROISlices(viewer, movie: timePoint)?.all.contains { $0.contains { $0 === roi } } ?? false
              }) else { return }
        readROIs(adding: Int32(timePoint))
        updateTotals()
    }

    @objc(removeROI:)
    func removeROI(_ note: Notification!) {
        if let roi = note.object {
            storedROIs.remove(roi)
        }
        updateTotals()
    }

    /// The window became main: the totals again. The selector keeps the former spelling.
    @objc(windowDidBeomeKey:)
    func updateTotalsAsMain(_ note: Notification!) {
        updateTotals()
    }

    /// A click in the viewer: the seed of the region growing, which grows the
    /// ROI of the current vessel.
    @objc(mouseViewerDown:)
    func mouseViewerDown(_ note: Notification!) {
        guard let viewer, (note.object as AnyObject?) === viewer else { return }

        let xpx = SegmentationSeedPoint.intValue(note.userInfo?["X"])
        let ypx = SegmentationSeedPoint.intValue(note.userInfo?["Y"])

        let texts = SegmentationSeedPoint.texts(viewer: viewer, x: xpx, y: ypx)
        startingPointPixelPosition = texts.pixel
        startingPointWorldPosition = texts.world
        startingPointValue = texts.value
        startingPoint = NSPoint(x: CGFloat(xpx), y: CGFloat(ypx))

        compute(self)
    }

    @objc(drawStartingPoint:)
    func drawStartingPoint(_ note: Notification!) {
        guard let imageView = viewer?.imageView(), (note.object as AnyObject?) === imageView else { return }
        SegmentationSeedPoint.drawCross(at: startingPoint, userInfo: note.userInfo,
                                        backingScaleFactor: window?.backingScaleFactor ?? 1)
    }
}
