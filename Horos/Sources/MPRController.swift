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
import IsiXDICOMFile
import IsiXImaging
import IsiXPreferences
import UniformTypeIdentifiers
import simd

// The file-level static of the former MPRController.m.
private let deg2rad: Float = Float(Double.pi / 180.0)

/// +[NSArray arrayWithObject:] and +[NSMutableArray arrayWithObject:], which
/// raise for nil as the former code did (inside its @try).
private func arrayWithObject(_ object: Any?) -> NSArray {
    return (NSArray.self as AnyObject).perform(NSSelectorFromString("arrayWithObject:"), with: object)!.takeUnretainedValue() as! NSArray
}

private func mutableArrayWithObject(_ object: Any?) -> NSMutableArray {
    return (NSMutableArray.self as AnyObject).perform(NSSelectorFromString("arrayWithObject:"), with: object)!.takeUnretainedValue() as! NSMutableArray
}

/// -[NSMutableArray addObject:], which raises for nil as the former code did.
private func addObject(_ array: NSMutableArray?, _ object: Any?) {
    _ = array?.perform(#selector(NSMutableArray.add(_:)), with: object)
}

/// The 3D MPR window: three MPRDCMView planes resliced by a hidden VRController.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/MPRController.h> are those of the former class, the File's Owner of
/// MPR.xib. Its superclass, Window3DController, stays in Objective-C; the ivars
/// it reads of it go through Window3DController+SwiftIvars.h. The messages to
/// the hidden VRView go through HorosMPRVRViewMessages, which VRView adopts in
/// VRView+CAPI.m.
@objc(MPRController)
public final class MPRController: Window3DController, NSToolbarDelegate, NSSplitViewDelegate {
    /// The preferences the window reads and writes: those of the process graph.
    let preferenceStore: any PreferenceStore = PreferencesSource.process.preferences
    /// The zooms of the planes kept together, whatever the window's own
    /// setting says, while an MPR or a curved MPR lays its planes out anew:
    /// their cross-reference lines ask this, and the setting is not written.
    nonisolated static let planesLayoutZoomSync = ForcedPreference(ReconstructionPreferences.syncsZoomLevelMPR, to: true)
    /// Sync Zoom turned on and the end of a pinch bring the planes to one zoom.
    private(set) lazy var zoomSync = MPRZoomSynchronizer(window: self)
    /// Whether one of the planes fills the window.
    let paneZoom = ReconstructionPaneZoom()

    // MARK: - Outlets

    // To avoid the Cocoa bindings memory leak bug...
    @IBOutlet private var ob: NSObjectController?

    // To be able to use Cocoa bindings with toolbar...
    @IBOutlet private var tbLOD: NSView?
    @IBOutlet private var tbThickSlab: NSView?
    @IBOutlet var thickSlabSlider: HorosMPRThickSlabSlider?
    @IBOutlet private var tbWLWW: NSView?
    @IBOutlet private var tbTools: NSView?
    @IBOutlet private var tbShading: NSView?
    @IBOutlet private var tbMovie: NSView?
    @IBOutlet private var tbBlending: NSView?
    @IBOutlet private var tbSyncZoomLevel: NSView?

    @IBOutlet private var toolsMatrix: NSMatrix?
    @IBOutlet private var popupRoi: NSPopUpButton?

    @objc public private(set) dynamic var mprView1: MPRDCMView!
    @objc public private(set) dynamic var mprView2: MPRDCMView!
    @objc public private(set) dynamic var mprView3: MPRDCMView!
    @objc public private(set) dynamic var horizontalSplit: NSSplitView!
    @objc public private(set) dynamic var verticalSplit: NSSplitView!

    @IBOutlet private var moviePosSlider: NSSlider?

    // Export Dcm & Quicktime
    @IBOutlet private var dcmWindow: NSWindow?
    @IBOutlet private var quicktimeWindow: NSWindow?
    @IBOutlet private var dcmSeriesView: NSView?

    @IBOutlet private var shadingPanel: NSPanel?
    @IBOutlet private var shadingsPresetsController: ShadingArrayController?
    @IBOutlet private var shadingCheck: NSButton?
    @IBOutlet private var shadingValues: NSTextField?
    @IBOutlet private var tbViewsPosition: NSView?
    @IBOutlet private var tbAxisColors: NSView?

    // MARK: - The former instance variables

    private var toolbar: NSToolbar?

    /// The Series Selection item, made in code so that the English and
    /// Japanese MPR nibs stay as they are.
    private var seriesPopupView: NSView?
    private var seriesPopup: NSPopUpButton?
    private var heldSourceSeries: [DicomSeries]?

    /// Sync item: the last centre sent, and whether the MPR is moving to
    /// follow a 2D viewer (it does not send that move back).
    private var lastSyncCenter: SIMD3<Double>?
    private var followingSync = false

    // Blending
    private var blendedMprView1: DCMView?
    private var blendedMprView2: DCMView?
    private var blendedMprView3: DCMView?
    private var _blendingPercentage: Float = 0
    private var _blendingMode: Int32 = 0
    private var _blendingModeAvailable = false
    private var startingOpacityMenu: String?

    private var undoQueue: NSMutableArray?
    private var redoQueue: NSMutableArray?
    private(set) var pressInPlane = false // A press in a plane under way: see planePressBegan().
    private weak var pressEntry: AnyObject?
    let roiDeletions = ReconstructionROIDeletions()

    /// viewer2D and fusedViewer2D: assigned, not retained; each viewer clears its field as it is released (UnretainedViewers).
    private unowned(unsafe) var viewer2D: ViewerController? = nil
    private unowned(unsafe) var fusedViewer2D: ViewerController? = nil
    /// hiddenVRController: made and retained by the initializer, a reference
    /// its own -windowWillClose: balances, released by -windowWillClose:.
    private unowned(unsafe) var hiddenVRController: VRController? = nil
    /// hiddenVRView: assigned, the view of hiddenVRController.
    private(set) unowned(unsafe) var hiddenVRView: (NSView & HorosMPRVRViewMessages)? = nil

    /// filesList, pixList and volumeData: assigned, not retained; the viewer
    /// that opened the MPR owns them.
    var filesListStorage = [Unretained<NSMutableArray>](repeating: Unretained(object: nil), count: Int(MAX4D))
    nonisolated(unsafe) var pixListStorage = [Unretained<NSMutableArray>](repeating: Unretained(object: nil), count: Int(MAX4D))
    unowned(unsafe) var _originalPix: DCMPix? = nil
    var volumeDataStorage = [Unretained<NSData>](repeating: Unretained(object: nil), count: Int(MAX4D))
    private var avoidReentry = false
    /// The plane that had the focus last, which it says itself.
    weak var lastSelectedPlane: MPRDCMView?
    private weak var planeFollowedWhileTyping: MPRDCMView?

    // Instance variables that only older copies of the headers of the former
    // Horos and OsiriX plugin SDK declare, which a plugin built with one reads
    // at the offsets the application exports for them. Those headers describe
    // an earlier window of this name. What this window still has under
    // another name or another shape is copied here where it is written, and
    // read by nothing: the list of the files (the first of filesList), the
    // fused viewer, its images and its volume and whether there is one, none
    // of them retained, as the viewers own them; the views of five toolbar
    // items (tbTools, tbWLWW, tbBlending, tbMovie, tbThickSlab), retained as
    // those outlets are; and whether the window is closing, which
    // Window3DController keeps.
    unowned(unsafe) var fileListOfOlderSDK: NSArray?
    unowned(unsafe) var blendingControllerOfOlderSDK: ViewerController?
    unowned(unsafe) var blendingPixListOfOlderSDK: NSMutableArray?, blendingVolumeDataOfOlderSDK: NSData?
    var blendingOfOlderSDK = false, windowWillCloseOfOlderSDK = false
    var toolsViewOfOlderSDK: NSView?, WLWWViewOfOlderSDK: NSView?, BlendingViewOfOlderSDK: NSView?
    var movieViewOfOlderSDK: NSView?, ThickSlabViewOfOlderSDK: NSView?
    // What that earlier window had and this one has not: the sliders of the
    // three axes and of the view with the view that held them, the slider of
    // the fusion, the button, the slider and the text of the movie and the
    // matrix of the planes, outlets that MPR.xib does not connect, and the
    // view itself, of a class the application does not have. Nil unless a
    // plugin stores one, and never released.
    unowned(unsafe) var XsliderOfOlderSDK: NSSlider?, YsliderOfOlderSDK: NSSlider?, ZsliderOfOlderSDK: NSSlider?
    unowned(unsafe) var viewSliderOfOlderSDK: NSSlider?, blendingSliderOfOlderSDK: NSSlider?, movieRateSliderOfOlderSDK: NSSlider?
    unowned(unsafe) var axesViewOfOlderSDK: NSView?, movieTextSlideOfOlderSDK: NSTextField?, moviePlayStopOfOlderSDK: NSButton?
    unowned(unsafe) var selectedPlaneMatrixOfOlderSDK: NSMatrix?, viewOfOlderSDK: AnyObject?

    // 4D Data support
    private var lastMovieTime: TimeInterval = 0
    private var movieTimer: Timer?
    nonisolated(unsafe) private var _curMovieIndex: Int32 = 0
    private var _maxMovieIndex: Int32 = 0
    private var _movieRate: Float = 0

    private var _mousePosition: Point3D?
    private var _mouseViewID: Int32 = 0

    private var _displayMousePosition = false

    // Export Dcm & Quicktime
    private var _dcmFrom: Int32 = 0, _dcmTo: Int32 = 0, _dcmMode: Int32 = 0, _dcmSeriesMode: Int32 = 0
    private var _dcmRotation: Int32 = 0, _dcmRotationDirection: Int32 = 0, _dcmNumberOfFrames: Int32 = 0
    private var _dcmQuality: Int32 = 0, _dcmBatchNumberOfFrames: Int32 = 0, _dcmFormat: Int32 = 0
    private var _dcmInterval: Float = 0, previousDcmInterval: Float = 0
    private var _dcmIntervalMin: Float = 0, _dcmIntervalMax: Float = 0
    private var _dcmSameIntervalAndThickness = false, _dcmBatchReverse = false
    private var _dcmSeriesName: NSString?
    /// curExportView: assigned, one of the three views.
    private unowned(unsafe) var curExportView: MPRDCMView? = nil
    private var quicktimeExportMode = false
    private var qtFileArray: NSMutableArray?

    private var _dcmmN: Int32 = 0

    // Clipping Range
    private var _clippingRangeThickness: Float = 0
    private var _clippingRangeMode: Int32 = 0

    private var _wlwwMenuItems: NSArray?

    private var _LOD: Float = 0
    private var _lowLOD = false

    private var shadingEditable = false
    private var _colorAxis1: NSColor?, _colorAxis2: NSColor?, _colorAxis3: NSColor?

    private var isInitializing = false
    private var rememberedPlaneStateLocation: (directory: URL, studyUID: String, seriesUID: String)?

    /// The Window3DController ivars, by their accessors.
    private var curWLWWMenu: String? {
        get { return self.horos_curWLWWMenu }
        set { self.horos_curWLWWMenu = newValue }
    }

    private var curCLUTMenu: String? {
        get { return self.horos_curCLUTMenu }
        set { self.horos_curCLUTMenu = newValue }
    }

    private var curOpacityMenu: String? {
        get { return self.horos_curOpacityMenu }
        set { self.horos_curOpacityMenu = newValue }
    }

    // MARK: - Properties

    @objc public dynamic var clippingRangeThickness: Float {
        get { return _clippingRangeThickness }
        set { self.setClippingRangeThicknessValue(newValue) }
    }

    @objc public dynamic var dcmInterval: Float {
        get { return _dcmInterval }
        set { self.setDcmIntervalValue(newValue) }
    }

    @objc public dynamic var blendingPercentage: Float {
        get { return _blendingPercentage }
        set { self.setBlendingPercentageValue(newValue) }
    }

    @objc public dynamic var dcmIntervalMin: Float {
        get { return _dcmIntervalMin }
        set {
            _dcmIntervalMin = newValue
            refreshThickSlabSliderPosition()
        }
    }

    @objc public dynamic var dcmIntervalMax: Float {
        get { return _dcmIntervalMax }
        set {
            _dcmIntervalMax = newValue
            refreshThickSlabSliderPosition()
        }
    }

    /// The thinnest slab of the window, in millimeters (ThickSlabSliderHost).
    var thickSlabThinEnd = 1.0 { didSet { refreshThickSlabSliderPosition() } }

    @objc public dynamic var dcmmN: Int32 {
        get { return _dcmmN }
        set { _dcmmN = newValue }
    }

    @objc public dynamic var clippingRangeMode: Int32 {
        get { return _clippingRangeMode }
        set { self.setClippingRangeModeValue(newValue) }
    }

    @objc public dynamic var mouseViewID: Int32 {
        get { return _mouseViewID }
        set { _mouseViewID = newValue }
    }

    @objc public dynamic var dcmFrom: Int32 {
        get { return _dcmFrom }
        set {
            _dcmFrom = newValue
            self.displayFromToSlices()
        }
    }

    @objc public dynamic var dcmTo: Int32 {
        get { return _dcmTo }
        set {
            _dcmTo = newValue
            self.displayFromToSlices()
        }
    }

    @objc public dynamic var dcmMode: Int32 {
        get { return _dcmMode }
        set {
            _dcmMode = newValue

            self.displayFromToSlices()
        }
    }

    @objc public dynamic var dcmSeriesMode: Int32 {
        get { return _dcmSeriesMode }
        set {
            _dcmSeriesMode = newValue

            self.displayFromToSlices()
        }
    }

    @objc public dynamic var dcmRotation: Int32 {
        get { return _dcmRotation }
        set {
            _dcmRotation = newValue
            self.displayFromToSlices()
        }
    }

    @objc public dynamic var dcmRotationDirection: Int32 {
        get { return _dcmRotationDirection }
        set {
            _dcmRotationDirection = newValue
            self.displayFromToSlices()
        }
    }

    @objc public dynamic var dcmNumberOfFrames: Int32 {
        get { return _dcmNumberOfFrames }
        set {
            _dcmNumberOfFrames = newValue
            self.displayFromToSlices()
        }
    }

    @objc public dynamic var dcmQuality: Int32 {
        get { return _dcmQuality }
        set { _dcmQuality = newValue }
    }

    @objc public dynamic var dcmBatchNumberOfFrames: Int32 {
        get { return _dcmBatchNumberOfFrames }
        set { _dcmBatchNumberOfFrames = newValue }
    }

    @objc public dynamic var dcmFormat: Int32 {
        get { return _dcmFormat }
        set { _dcmFormat = newValue }
    }

    @objc public dynamic var curMovieIndex: Int32 {
        get { return _curMovieIndex }
        set { self.setCurMovieIndexValue(newValue); titleFollows(time: Int(_curMovieIndex)) }
    }

    @objc public dynamic var maxMovieIndex: Int32 {
        get { return _maxMovieIndex }
        set { _maxMovieIndex = newValue }
    }

    @objc public dynamic var blendingMode: Int32 {
        get { return _blendingMode }
        set {
            _blendingMode = newValue

            mprView1?.blendingMode = Int(newValue)
            mprView2?.blendingMode = Int(newValue)
            mprView3?.blendingMode = Int(newValue)
        }
    }

    @objc public dynamic var mousePosition: Point3D! {
        get { return _mousePosition }
        set {
            _mousePosition = newValue

            mprView1?.needsDisplay = true
            mprView2?.needsDisplay = true
            mprView3?.needsDisplay = true
        }
    }

    /// The former property was atomic; it is read and written on the main thread.
    @objc public dynamic var wlwwMenuItems: NSArray! {
        get { return _wlwwMenuItems }
        set { _wlwwMenuItems = newValue }
    }

    /// The former property was atomic; it is read and written on the main thread.
    @objc public dynamic var dcmSeriesName: NSString! {
        get { return _dcmSeriesName }
        set { _dcmSeriesName = newValue }
    }

    @objc public dynamic var originalPix: DCMPix! {
        return _originalPix
    }

    @objc public dynamic var LOD: Float {
        get { return _LOD }
        set { self.setLODValue(newValue) }
    }

    @objc public dynamic var movieRate: Float {
        get { return _movieRate }
        set {
            _movieRate = newValue
            movieTimer = CinePlayback.updateRate(newValue, timer: movieTimer, target: self,
                                                 selector: #selector(performMovieAnimation(_:)))
        }
    }

    @objc public dynamic var lowLOD: Bool {
        get { return _lowLOD }
        set { _lowLOD = newValue }
    }

    @objc public dynamic var dcmSameIntervalAndThickness: Bool {
        get { return _dcmSameIntervalAndThickness }
        set {
            _dcmSameIntervalAndThickness = newValue

            if _dcmSameIntervalAndThickness {
                self.dcmInterval = Float(curExportView?.vrView?.getClippingRangeThicknessInMm() ?? 0)
            }
        }
    }

    @objc public dynamic var displayMousePosition: Bool {
        get { return _displayMousePosition }
        set { _displayMousePosition = newValue }
    }

    @objc public dynamic var blendingModeAvailable: Bool {
        get { return _blendingModeAvailable }
        set { _blendingModeAvailable = newValue }
    }

    @objc public dynamic var dcmBatchReverse: Bool {
        get { return _dcmBatchReverse }
        set {
            _dcmBatchReverse = newValue

            self.willChangeValue(forKey: "dcmFromString")
            self.didChangeValue(forKey: "dcmFromString")

            self.willChangeValue(forKey: "dcmToString")
            self.didChangeValue(forKey: "dcmToString")

            mprView1?.needsDisplay = true
            mprView2?.needsDisplay = true
            mprView3?.needsDisplay = true
        }
    }

    @objc public dynamic var colorAxis1: NSColor! {
        get { return _colorAxis1 }
        set {
            _colorAxis1 = ReconstructionAxisColour.chosen(newValue, over: _colorAxis1, axis: 1, in: self.preferenceStore)
            mprView1?.needsDisplay = true
            mprView2?.needsDisplay = true
            mprView3?.needsDisplay = true
        }
    }

    @objc public dynamic var colorAxis2: NSColor! {
        get { return _colorAxis2 }
        set {
            _colorAxis2 = ReconstructionAxisColour.chosen(newValue, over: _colorAxis2, axis: 2, in: self.preferenceStore)
            mprView1?.needsDisplay = true
            mprView2?.needsDisplay = true
            mprView3?.needsDisplay = true
        }
    }

    @objc public dynamic var colorAxis3: NSColor! {
        get { return _colorAxis3 }
        set {
            _colorAxis3 = ReconstructionAxisColour.chosen(newValue, over: _colorAxis3, axis: 3, in: self.preferenceStore)
            mprView1?.needsDisplay = true
            mprView2?.needsDisplay = true
            mprView3?.needsDisplay = true
        }
    }

    // MARK: - What the Metal host (MPRController+MetalHost.swift) reads, which were ivars

    /// The list of the current time, the very array the viewer that opened
    /// the MPR keeps: -[AppController FindRelatedViewers:] compares it by
    /// identity. An NSMutableArray, which Swift does not bridge, so the object
    /// itself is returned. Read on any thread, as the former ivar was.
    public override nonisolated func pixList() -> NSMutableArray! {
        return pixListStorage[Int(_curMovieIndex)].object
    }

    /// pixListStorage[curMovieIndex], as -pixList returns it.
    func horosMPRCurrentPixList() -> NSMutableArray? {
        return pixListStorage[Int(_curMovieIndex)].object
    }

    /// The slices of the series fused over the MPR, or nil; compared by identity.
    func horosMPRFusedPixList() -> AnyObject? { fusedViewer2D?.pixList() }

    /// volumeDataStorage[curMovieIndex].
    @objc(horosMPRCurrentVolumeData)
    func horosMPRCurrentVolumeData() -> NSData? {
        return volumeDataStorage[Int(_curMovieIndex)].object
    }

    /// hiddenVRController.
    @objc(horosMPRHiddenVRController)
    func horosMPRHiddenVRController() -> VRController? {
        return hiddenVRController
    }

    /// The viewer2D ivar, by its name: key-value coding read it directly.
    @objc(viewer2D)
    private func viewer2DValue() -> ViewerController? {
        return viewer2D
    }

    // MARK: -

    @objc(angleBetweenVector:andPlane:)
    public static func angleBetweenVector(_ a: UnsafeMutablePointer<Float>!, andPlane orientation: UnsafeMutablePointer<Float>!) -> Double {
        var sc = [Double](repeating: 0, count: 2)

        sc[0] = Double(a[0] * orientation[0] + a[1] * orientation[1] + a[2] * orientation[2])
        sc[1] = Double(a[0] * orientation[3] + a[1] * orientation[4] + a[2] * orientation[5])

        return (atan2(sc[1], sc[0])) / Double(deg2rad)
    }

    @objc(emptyPix:width:height:)
    public dynamic func emptyPix(_ oP: DCMPix!, width w: Int, height h: Int) -> DCMPix! {
        let size = MemoryLayout<Float>.size * w * h
        let imagePtr = malloc(size)?.assumingMemoryBound(to: Float.self)

        let emptyPix = DCMPix(data: imagePtr, 32, w, h, Float(oP?.pixelSpacingX ?? 0), Float(oP?.pixelSpacingY ?? 0),
                              Float(oP?.originX ?? 0), Float(oP?.originY ?? 0), Float(oP?.originZ ?? 0))

        free(imagePtr)

        emptyPix?.originIsFirstPixelCentre = MPRPlaneRules.originIsFirstPixelCentre
        emptyPix?.imageObjectID = oP?.imageObjectID
        emptyPix?.anatomicalOrientation = DCMPix.orientationOfVolume(viewer()?.pixList(), first: oP)
        emptyPix?.displayInverted = oP?.displayInverted ?? false
        emptyPix?.srcFile = oP?.srcFile
        emptyPix?.takeAnnotations(from: oP, placed: false)
        emptyPix?.takeValueUnit(from: oP)
        ReconstructionWindowLevel.giveDefaultWindow(of: pixListStorage[0].object?.firstObject as? DCMPix ?? oP, to: emptyPix)

        return emptyPix
    }

    /// The window controller of MPR.xib. The initializer runs inside
    /// HorosObjCException.perform, as it ran inside @try; after an exception it
    /// logs, undoes what the initializer did and returns nil, and the failable
    /// initializer releases the controller.
    @objc(initWithDCMPixList:filesList:volumeData:viewerController:fusedViewerController:)
    public convenience init?(dcmPixList pix: NSMutableArray!, filesList files: NSMutableArray!, volumeData volume: NSData!,
                             viewerController viewer: ViewerController!, fusedViewerController fusedViewer: ViewerController!) {
        let preferences = PreferencesSource.process.preferences
        if preferences[ViewerPreferences.annotations] == annotNone {
            preferences.set(Int(annotGraphics), for: ViewerPreferences.annotations)
        }

        self.init(windowNibName: "MPR")

        self.isInitializing = true
        self.viewer2D = viewer
        UnretainedViewers.note(self, keeps: viewer) { $0.viewer2D = nil; if $0.heldSourceSeries == nil { $0.forgetViewerSeries() } }
        self.keptViewerGraph = viewer?.sessionGraph
        self.capturePlaneStateLocation()

        do {
            try HorosObjCException.perform {
                self.initialize(pix: pix, files: files, volume: volume, viewer: viewer, fusedViewer: fusedViewer)
            }
        } catch {
            let exception = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException
            NSLog("MPR Init failed: %@", exception ?? (error as NSError))
            self.abandonInitialization()
            return nil
        }
    }

    /// A failure of the initializer: what it did that would keep the
    /// controller alive is undone, as -windowWillClose: undoes it for an open
    /// MPR, so that the release of the failable initializer deallocates it.
    /// The object controller of the nib holds the controller as its content;
    /// the hidden VRController, if made, holds two references that its own
    /// -windowWillClose: and this release give back.
    private func abandonInitialization() {
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        NotificationCenter.default.removeObserver(self)

        if let controller = hiddenVRController {
            controller.close()
            Unmanaged.passUnretained(controller).release()
        }
        hiddenVRController = nil
        hiddenVRView = nil

        ob?.content = nil
    }

    /// The body of the former initializer after [super initWithWindowNibName:@"MPR"].
    private func initialize(pix: NSMutableArray!, files: NSMutableArray!, volume: NSData!,
                            viewer: ViewerController!, fusedViewer: ViewerController!) {
        self.window?.windowController = self
        self.window?.toolbar?.delegate = self

        horizontalSplit?.delegate = self
        verticalSplit?.delegate = self

        _originalPix = pix?.lastObject as? DCMPix

        pixListStorage[0].object = pix
        filesListStorage[0].object = files
        volumeDataStorage[0].object = volume

        fusedViewer2D = fusedViewer
        UnretainedViewers.note(self, keeps: fusedViewer) { $0.fusedViewer2D = nil; $0.forgetFusedSeries() }
        fileListOfOlderSDK = files
        blendingControllerOfOlderSDK = fusedViewer
        blendingOfOlderSDK = fusedViewer != nil
        blendingPixListOfOlderSDK = fusedViewer?.pixList()
        blendingVolumeDataOfOlderSDK = fusedViewer?.volumeData()
        _clippingRangeMode = 1
        _LOD = 1
        if _LOD < 1 {
            _LOD = 1
        }

        if fusedViewer2D != nil {
            self.blendingModeAvailable = true
        }

        self.displayMousePosition = self.preferenceStore[ReconstructionPreferences.mprDisplaysMousePosition]
        self.maxMovieIndex = 0

        self.updateToolbarItems()

        var i = 0
        while i < (popupRoi?.numberOfItems ?? 0) {
            popupRoi?.item(at: i)?.image = self.image(forROI: ToolMode(rawValue: Int16(truncatingIfNeeded: popupRoi?.item(at: i)?.tag ?? 0))!)
            i += 1
        }

        var emptyPix = self.emptyPix(_originalPix, width: 100, height: 100)
        mprView1?.setDCMPixList(mutableArrayWithObject(emptyPix), filesList: arrayWithObject(files?.lastObject), roiList: nil, firstImage: 0, type: CChar(UInt8(ascii: "i")), reset: true)
        mprView1?.flippedData = viewer?.imageView()?.flippedData ?? false

        emptyPix = self.emptyPix(_originalPix, width: 100, height: 100)
        mprView2?.setDCMPixList(mutableArrayWithObject(emptyPix), filesList: arrayWithObject(files?.lastObject), roiList: nil, firstImage: 0, type: CChar(UInt8(ascii: "i")), reset: true)
        mprView2?.flippedData = viewer?.imageView()?.flippedData ?? false

        emptyPix = self.emptyPix(_originalPix, width: 100, height: 100)
        mprView3?.setDCMPixList(mutableArrayWithObject(emptyPix), filesList: arrayWithObject(files?.lastObject), roiList: nil, firstImage: 0, type: CChar(UInt8(ascii: "i")), reset: true)
        mprView3?.flippedData = viewer?.imageView()?.flippedData ?? false

        if let fusedViewer2D = fusedViewer2D {
            blendedMprView1 = DCMView(frame: mprView1?.frame ?? NSZeroRect)
            blendedMprView2 = DCMView(frame: mprView2?.frame ?? NSZeroRect)
            blendedMprView3 = DCMView(frame: mprView3?.frame ?? NSZeroRect)

            var blendedPix = fusedViewer2D.imageView()?.curDCM?.copy()
            blendedMprView1?.setPixels(mutableArrayWithObject(blendedPix), files: arrayWithObject(files?.lastObject), rois: nil, firstImage: 0, level: CChar(UInt8(ascii: "i")), reset: true)

            blendedPix = fusedViewer2D.imageView()?.curDCM?.copy()
            blendedMprView2?.setPixels(mutableArrayWithObject(blendedPix), files: arrayWithObject(files?.lastObject), rois: nil, firstImage: 0, level: CChar(UInt8(ascii: "i")), reset: true)

            blendedPix = fusedViewer2D.imageView()?.curDCM?.copy()
            blendedMprView3?.setPixels(mutableArrayWithObject(blendedPix), files: arrayWithObject(files?.lastObject), rois: nil, firstImage: 0, level: CChar(UInt8(ascii: "i")), reset: true)

            var aR: UnsafeMutablePointer<UInt8>? = nil, aG: UnsafeMutablePointer<UInt8>? = nil, aB: UnsafeMutablePointer<UInt8>? = nil
            fusedViewer2D.imageView()?.getCLUT(&aR, &aG, &aB)

            blendedMprView1?.setCLUT(aR, aG, aB)
            blendedMprView2?.setCLUT(aR, aG, aB)
            blendedMprView3?.setCLUT(aR, aG, aB)

            mprView1?.blending = blendedMprView1
            mprView2?.blending = blendedMprView2
            mprView3?.blending = blendedMprView3

            mprView1?.setBlendingFactor(0.5)
            mprView2?.setBlendingFactor(0.5)
            mprView3?.setBlendingFactor(0.5)

            blendedMprView1?.setWLWW(fusedViewer2D.imageView()?.curDCM?.wl ?? 0, fusedViewer2D.imageView()?.curDCM?.ww ?? 0)
            blendedMprView2?.setWLWW(fusedViewer2D.imageView()?.curDCM?.wl ?? 0, fusedViewer2D.imageView()?.curDCM?.ww ?? 0)
            blendedMprView3?.setWLWW(fusedViewer2D.imageView()?.curDCM?.wl ?? 0, fusedViewer2D.imageView()?.curDCM?.ww ?? 0)

            self.blendingPercentage = 50
            self.blendingMode = 0
        }

        // [[VRController alloc] initWithPix:...] and [hiddenVRController retain]:
        // two references, which -windowWillClose: of the VRController (its
        // autorelease) and of this controller (a release) give back. The
        // volume goes to VTK as the NSData the viewer holds: VRController takes
        // an NSData, which Swift does not bridge.
        let made = VRController(pix: pix, files, volume, fusedViewer2D, viewer, style: "noNib", mode: "MIP")
        if let made = made {
            _ = Unmanaged.passRetained(made)
            _ = Unmanaged.passRetained(made)
        }
        hiddenVRController = made

        // To avoid the "invalid drawable" message
        hiddenVRController?.window?.level = NSWindow.Level(rawValue: 0)
        hiddenVRController?.window?.orderBack(self)

        messagesView(hiddenVRController?.view())?.engine = 0 // CPU Engine !
        hiddenVRController?.load3DState()

        hiddenVRView = messagesView(hiddenVRController?.view())
        hiddenVRView?.clipRangeActivated = true
        hiddenVRView?.resetImage(self)
        hiddenVRView?.setLOD(20)
        hiddenVRView?.keep3DRotateCentered = true

        mprView1?.setVRView(hiddenVRView, viewID: 1)
        mprView1?.setWLWW(viewer?.imageView()?.curWL ?? 0, viewer?.imageView()?.curWW ?? 0)

        mprView2?.setVRView(hiddenVRView, viewID: 2)
        mprView2?.setWLWW(viewer?.imageView()?.curWL ?? 0, viewer?.imageView()?.curWW ?? 0)

        mprView3?.setVRView(hiddenVRView, viewID: 3)
        mprView3?.setWLWW(viewer?.imageView()?.curWL ?? 0, viewer?.imageView()?.curWW ?? 0)

        hiddenVRView?.setWLWW(viewer?.imageView()?.curWL ?? 0, viewer?.imageView()?.curWW ?? 0)
        // The Shading item shows the values the hidden view renders with: the
        // 3D state saved for the series, or those a VR window is made with.
        horosShowShadingValues()
        shadingCheck?.state = (hiddenVRView?.shading() ?? 0) != 0 ? .on : .off

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(defaultToolModified(_:)), name: NSNotification.Name.OsirixDefaultToolModified, object: nil)

        nc.addObserver(self, selector: #selector(UpdateWLWWMenu(_:)), name: NSNotification.Name.OsirixUpdateWLWWMenu, object: nil)
        curWLWWMenu = viewer2D?.curWLWWMenu()
        nc.post(name: NSNotification.Name.OsirixUpdateWLWWMenu, object: curWLWWMenu, userInfo: nil)

        nc.addObserver(self, selector: #selector(updateCLUTMenu(_:)), name: NSNotification.Name.OsirixUpdateCLUTMenu, object: nil)
        curCLUTMenu = viewer2D?.curCLUTMenu()
        nc.post(name: NSNotification.Name.OsirixUpdateCLUTMenu, object: curCLUTMenu, userInfo: nil)

        startingOpacityMenu = viewer2D?.curOpacityMenu()
        curOpacityMenu = startingOpacityMenu
        nc.addObserver(self, selector: #selector(UpdateOpacityMenu(_:)), name: NSNotification.Name.OsirixUpdateOpacityMenu, object: nil)
        nc.post(name: NSNotification.Name.OsirixUpdateOpacityMenu, object: curOpacityMenu, userInfo: nil)

        nc.addObserver(self, selector: #selector(CloseViewerNotification(_:)), name: NSNotification.Name.OsirixCloseViewer, object: nil)
        nc.addObserver(self, selector: #selector(changeWLWW(_:)), name: NSNotification.Name.OsirixChangeWLWW, object: nil)
        nc.addObserver(self, selector: #selector(horosMPRVolumeDataChanged(_:)), name: NSNotification.Name.OsirixUpdateVolumeData, object: nil)

        // Sync item: the state of the 2D synchronization, and the moves of the 2D viewers.
        nc.addObserver(self, selector: #selector(syncStateChanged(_:)), name: NSNotification.Name.OsirixSyncSeries, object: nil)
        nc.addObserver(self, selector: #selector(sliceChangedIn2DViewer(_:)), name: NSNotification.Name.OsirixDCMViewIndexChanged, object: nil)
        nc.addObserver(self, selector: #selector(patientCrosshairChanged(_:)),
                       name: NSNotification.Name(PatientCrosshairController.changeNotification), object: nil)

        shadingCheck?.action = #selector(switchShading(_:))
        shadingCheck?.target = self

        self.dcmNumberOfFrames = 50
        self.dcmRotationDirection = 0
        self.dcmRotation = 360
        self.dcmSeriesName = "MPR"
        var r1: Float, g1: Float, b1: Float, a1: Float, r2: Float, g2: Float, b2: Float, a2: Float, r3: Float, g3: Float, b3: Float, a3: Float
        r1 = self.preferenceStore[ReconstructionPreferences.mprAxis1Red]
        g1 = self.preferenceStore[ReconstructionPreferences.mprAxis1Green]
        b1 = self.preferenceStore[ReconstructionPreferences.mprAxis1Blue]
        a1 = self.preferenceStore[ReconstructionPreferences.mprAxis1Alpha]

        r2 = self.preferenceStore[ReconstructionPreferences.mprAxis2Red]
        g2 = self.preferenceStore[ReconstructionPreferences.mprAxis2Green]
        b2 = self.preferenceStore[ReconstructionPreferences.mprAxis2Blue]
        a2 = self.preferenceStore[ReconstructionPreferences.mprAxis2Alpha]

        r3 = self.preferenceStore[ReconstructionPreferences.mprAxis3Red]
        g3 = self.preferenceStore[ReconstructionPreferences.mprAxis3Green]
        b3 = self.preferenceStore[ReconstructionPreferences.mprAxis3Blue]
        a3 = self.preferenceStore[ReconstructionPreferences.mprAxis3Alpha]

        if r1 == 0.0 && g1 == 0.0 && b1 == 0.0 && a1 == 0.0 && r2 == 0.0 && g2 == 0.0 && b2 == 0.0 && a2 == 0.0 && r3 == 0.0 && g3 == 0.0 && b3 == 0.0 && a3 == 0.0 {
            r1 = 1.0; g1 = 0.67; b1 = 0.0; a1 = 0.8
            r2 = 0.6; g2 = 0.0; b2 = 1.0; a2 = 0.8
            r3 = 0.0; g3 = 0.5; b3 = 1.0; a3 = 0.8
        }

        self.colorAxis1 = NSColor(deviceRed: CGFloat(r1), green: CGFloat(g1), blue: CGFloat(b1), alpha: CGFloat(a1))
        self.colorAxis2 = NSColor(deviceRed: CGFloat(r2), green: CGFloat(g2), blue: CGFloat(b2), alpha: CGFloat(a2))
        self.colorAxis3 = NSColor(deviceRed: CGFloat(r3), green: CGFloat(g3), blue: CGFloat(b3), alpha: CGFloat(a3))

        NSColorPanel.shared.showsAlpha = true

        undoQueue = NSMutableArray(capacity: 0)
        redoQueue = NSMutableArray(capacity: 0)

        self.setToolIndex(.tWL)

        self.setupToolbar()
    }

    @objc(delayedFullLODRendering:)
    private dynamic func delayedFullLODRendering(_ sender: Any?) {
        if self.horos_windowWillClose { return }

        // The interaction is over: each one turns its coarser resolution on
        // itself, and what follows it (a thicker slab, another projection) is
        // reconstructed in full, for nothing redraws the planes after it.
        _lowLOD = false

        if (hiddenVRView?.lowResLODFactor ?? 0) > 1 || sender != nil {
            if let view = sender as? MPRDCMView {
                self.finishScroll(of: view)
            } else {
                self.updateViewsAccordingToFrame(sender)
            }
        }
    }

    /// The end of a scroll or a stack scroll drag of `view`'s plane: the other
    /// two planes are brought to the cross. A slab of up to 3 mm moved at full
    /// resolution (lowResLODFactor 1), so the plane `view` shows is already the
    /// final one and is not reconstructed again unless its camera moved; a
    /// thicker slab moved at a reduced resolution and is.
    @objc(finishScrollOf:)
    public dynamic func finishScroll(of view: MPRDCMView) {
        let movedAtFullResolution = (hiddenVRView?.lowResLODFactor ?? 0) <= 1
        self.updateViewsAccordingToFrame(view, keeping: movedAtFullResolution ? view : nil)
    }

    /// see setFrame in MPRDCMView.swift
    @objc(updateViewsAccordingToFrame:)
    public dynamic func updateViewsAccordingToFrame(_ sender: Any!) {
        self.updateViewsAccordingToFrame(sender, keeping: nil)
    }

    /// Every plane is reconstructed again, except `kept`'s when its camera has
    /// not moved.
    private func updateViewsAccordingToFrame(_ sender: Any!, keeping kept: MPRDCMView?) {
        if self.horos_windowWillClose { return }

        var win = self.window

        if self.horos_FullScreenOn {
            win = self.horos_FullScreenWindow
        }

        let view = win?.firstResponder
        // A field being typed in ends its edition, with what was typed so
        // far, when its editor loses the focus: it keeps it, and the plane the
        // others follow is said instead of selected.
        let isTyping = (view as? NSText)?.isFieldEditor == true
        defer { planeFollowedWhileTyping = nil }

        if mprView1 !== kept { mprView1?.camera?.forceUpdate = true }
        if mprView2 !== kept { mprView2?.camera?.forceUpdate = true }
        if mprView3 !== kept { mprView3?.camera?.forceUpdate = true }

        if let sender = sender {
            if isTyping {
                planeFollowedWhileTyping = sender as? MPRDCMView
            } else {
                self.window?.makeFirstResponder(sender as? NSResponder)
            }
            (sender as AnyObject).restoreCamera?()
            (sender as AnyObject).updateViewMPR?()
        } else {
            let selectedView = self.selectedView()
            if isTyping {
                planeFollowedWhileTyping = selectedView
            } else {
                self.window?.makeFirstResponder(selectedView)
            }
            selectedView?.restoreCamera()
            selectedView?.updateViewMPR()
        }

        if let view = view, !isTyping {
            self.window?.makeFirstResponder(view)
        }

        mprView1?.needsDisplay = true
        mprView2?.needsDisplay = true
        mprView3?.needsDisplay = true

    }

    public override dynamic func windowDidLoad() {
        super.windowDidLoad()
        NSLog("MPRController windowDidLoad")
        toolsViewOfOlderSDK = tbTools
        WLWWViewOfOlderSDK = tbWLWW
        BlendingViewOfOlderSDK = tbBlending
        movieViewOfOlderSDK = tbMovie
        ThickSlabViewOfOlderSDK = tbThickSlab
    }

    public override dynamic func windowDidBecomeKey(_ notification: Notification) {
        super.windowDidBecomeKey(notification)
        NSLog("MPRController windowDidBecomeKey")
    }

    public override dynamic func showWindow(_ sender: Any?) {
        // The opening caller may show the same window again after AppKit has
        // laid it out. Those requests must not reset a restored plane pose.
        guard isInitializing else {
            super.showWindow(sender)
            return
        }
        resetMPRPlanes(sender)
    }

    @IBAction @objc(resetMPRPlanes:)
    private dynamic func resetMPRPlanes(_ sender: Any?) {
        mprView1?.dontUseAutoLOD = true
        mprView2?.dontUseAutoLOD = true
        mprView3?.dontUseAutoLOD = true
        mprView1?.LOD = 40
        mprView2?.LOD = 40
        mprView3?.LOD = 40

        // The zooms of the planes go together while they are laid out anew.
        Self.planesLayoutZoomSync.whileWorking {
            // Default Init
            self.clippingRangeMode = 1 // MIP

            self.openSlab(of: pixListStorage[0].object as? [DCMPix] ?? [])

            self.window?.makeFirstResponder(mprView1)
            mprView1?.vrView?.resetImage(self)

            mprView1?.angleMPR = 0
            mprView2?.angleMPR = 0
            mprView3?.angleMPR = 0

            mprView1?.updateViewMPR(onLoading: isInitializing)

            mprView2?.camera?.viewUp = Point3D.point(withX: 0, y: -1, z: 0)

            self.window?.makeFirstResponder(mprView3)
            mprView3?.camera?.viewUp = Point3D.point(withX: 0, y: 0, z: 1)
            mprView3?.camera?.rollAngle = 0
            mprView3?.angleMPR = 0
            if let camera = mprView3?.camera {
                camera.parallelScale = Float(Double(camera.parallelScale) / 1.0)
            }
            mprView3?.restoreCamera()
            mprView3?.updateViewMPR(onLoading: isInitializing)

            super.showWindow(sender)

            self.setTool(toolsMatrix)
        }

        mprView1?.dontUseAutoLOD = false
        mprView2?.dontUseAutoLOD = false
        mprView3?.dontUseAutoLOD = false

        self.LOD = 1

        self.applyViewsPosition()

        // Remembered planes belong to the initial opening only. The explicit
        // Reset action always returns the planes to their orthogonal pose.
        if self.isInitializing {
            self.restoreRememberedPlanes()
        }

        // Enable VTK Render

        self.isInitializing = false

        hiddenVRController?.window?.orderOut(self)
    }

    @objc(splitViewWillResizeSubviews:)
    public dynamic func splitViewWillResizeSubviews(_ notification: Notification) {
        // The whole window redraws while the split view resizes its panes.
        self.window?.contentView?.needsDisplay = true
    }

    private func applyViewsPosition() {
        paneZoom.layoutReplaced()
        var r: NSRect
        let shownWindow = self.horos_FullScreenOn ? self.horos_FullScreenWindow : self.window
        let portrait = MPRPlaneRules.laysOutForPortrait(windowScreen: shownWindow?.screen?.frame.size,
                                                        viewerScreen: viewer2D?.get3DViewerScreen(viewer2D)?.frame.size,
                                                        isOpening: isInitializing)

        verticalSplit?.translatesAutoresizingMaskIntoConstraints = true
        horizontalSplit?.translatesAutoresizingMaskIntoConstraints = true

        horizontalSplit?.isVertical = false
        verticalSplit?.isVertical = false
        verticalSplit?.adjustSubviews()
        horizontalSplit?.adjustSubviews()

        let windowSize = { self.window?.frame.size ?? NSZeroSize }

        switch self.preferenceStore[ReconstructionPreferences.mpr2DViewsPosition] {
        case 0:
            if portrait {
                horizontalSplit?.isVertical = true
                verticalSplit?.isVertical = true
                verticalSplit?.adjustSubviews()
                horizontalSplit?.adjustSubviews()

                horizontalSplit?.isVertical = true
                verticalSplit?.isVertical = false
            } else {
                horizontalSplit?.isVertical = false
                verticalSplit?.isVertical = true
            }

            //

            if portrait {
                r = verticalSplit?.subviews[0].frame ?? NSZeroRect
                r.size.height = windowSize().height / 2
                verticalSplit?.subviews[0].frame = r

                r = verticalSplit?.subviews[1].frame ?? NSZeroRect
                r.size.height = windowSize().height / 2
                verticalSplit?.subviews[1].frame = r

                verticalSplit?.adjustSubviews()

                r = horizontalSplit?.subviews[0].frame ?? NSZeroRect
                r.size.width = windowSize().width / 2
                horizontalSplit?.subviews[0].frame = r

                r = horizontalSplit?.subviews[1].frame ?? NSZeroRect
                r.size.width = windowSize().width / 2
                horizontalSplit?.subviews[1].frame = r

                horizontalSplit?.adjustSubviews()
            } else {
                r = verticalSplit?.subviews[0].frame ?? NSZeroRect
                r.size.width = windowSize().width / 2
                verticalSplit?.subviews[0].frame = r

                r = verticalSplit?.subviews[1].frame ?? NSZeroRect
                r.size.width = windowSize().width / 2
                verticalSplit?.subviews[1].frame = r

                verticalSplit?.adjustSubviews()

                r = horizontalSplit?.subviews[0].frame ?? NSZeroRect
                r.size.height = windowSize().height / 2
                horizontalSplit?.subviews[0].frame = r

                r = horizontalSplit?.subviews[1].frame ?? NSZeroRect
                r.size.height = windowSize().height / 2
                horizontalSplit?.subviews[1].frame = r

                horizontalSplit?.adjustSubviews()
            }

        case 2:
            horizontalSplit?.isVertical = true
            verticalSplit?.isVertical = true

            r = verticalSplit?.subviews[0].frame ?? NSZeroRect
            r.size.width = 2 * windowSize().width / 3
            verticalSplit?.subviews[0].frame = r

            r = verticalSplit?.subviews[1].frame ?? NSZeroRect
            r.size.width = windowSize().width / 3
            verticalSplit?.subviews[1].frame = r
            verticalSplit?.adjustSubviews()

            //

            r = horizontalSplit?.subviews[0].frame ?? NSZeroRect
            r.size.width = windowSize().width / 3
            horizontalSplit?.subviews[0].frame = r

            r = horizontalSplit?.subviews[1].frame ?? NSZeroRect
            r.size.width = windowSize().width / 3
            horizontalSplit?.subviews[1].frame = r
            horizontalSplit?.adjustSubviews()

        case 1:
            if portrait {
                horizontalSplit?.isVertical = true
                verticalSplit?.isVertical = true
                verticalSplit?.adjustSubviews()
                horizontalSplit?.adjustSubviews()

                horizontalSplit?.isVertical = false
                verticalSplit?.isVertical = false
            } else {
                horizontalSplit?.isVertical = false
                verticalSplit?.isVertical = false
            }

            r = verticalSplit?.subviews[0].frame ?? NSZeroRect
            r.size.height = 2 * windowSize().height / 3
            verticalSplit?.subviews[0].frame = r

            r = verticalSplit?.subviews[1].frame ?? NSZeroRect
            r.size.height = windowSize().height / 3
            verticalSplit?.subviews[1].frame = r
            verticalSplit?.adjustSubviews()

            //

            r = horizontalSplit?.subviews[0].frame ?? NSZeroRect
            r.size.height = windowSize().height / 3
            horizontalSplit?.subviews[0].frame = r

            r = horizontalSplit?.subviews[1].frame ?? NSZeroRect
            r.size.height = windowSize().height / 3
            horizontalSplit?.subviews[1].frame = r
            horizontalSplit?.adjustSubviews()

        default:
            break
        }

    }

    public override dynamic func awakeFromNib() {
        MainActor.assumeIsolated {
            self.applyViewsPosition()

            shadingsPresetsController?.addObserver(self, forKeyPath: "selectedObjects", options: [], context: MPRController.kvoContext)

            shadingCheck?.action = #selector(switchShading(_:))
            shadingCheck?.target = self

            NSUserDefaultsController.shared.addObserver(self,
                                                        forKeyPath: ReconstructionPreferences.controllerKeyPath(ReconstructionPreferences.exportIncludesAllViews),
                                                        options: .new,
                                                        context: nil)

            NSUserDefaultsController.shared.addObserver(self, forKeyPath: ReconstructionPreferences.controllerKeyPath(ReconstructionPreferences.mpr2DViewsPosition), options: .new, context: nil)
            NSUserDefaultsController.shared.addObserver(self, forKeyPath: ReconstructionPreferences.controllerKeyPath(ReconstructionPreferences.logarithmicThickSlabSlider), options: .new, context: nil)

            observesPresetsAndDefaults = true
            _ = zoomSync // It observes the Sync Zoom setting from now on.
        }
    }

    /// Set once -awakeFromNib has added the observers that deinit removes: an
    /// initializer that fails while the nib loads leaves none to remove.
    private var observesPresetsAndDefaults = false

    /// MPRController.class, the context of the shading presets observation.
    nonisolated private static var kvoContext: UnsafeMutableRawPointer {
        return unsafeBitCast(MPRController.self as AnyClass, to: UnsafeMutableRawPointer.self)
    }

    isolated deinit {
        if observesPresetsAndDefaults {
            shadingsPresetsController?.removeObserver(self, forKeyPath: "selectedObjects", context: MPRController.kvoContext)

            NSUserDefaultsController.shared.removeObserver(self, forKeyPath: ReconstructionPreferences.controllerKeyPath(ReconstructionPreferences.exportIncludesAllViews))
            NSUserDefaultsController.shared.removeObserver(self, forKeyPath: ReconstructionPreferences.controllerKeyPath(ReconstructionPreferences.mpr2DViewsPosition))
            NSUserDefaultsController.shared.removeObserver(self, forKeyPath: ReconstructionPreferences.controllerKeyPath(ReconstructionPreferences.logarithmicThickSlabSlider))
        }

        // The retained ivars (mousePosition, wlwwMenuItems, toolbar, dcmSeriesName,
        // the axis colours, the undo queues, movieTimer, the blended views,
        // startingOpacityMenu) are released with the Swift properties.

        NSLog("dealloc MPRController")
    }

    @objc(is2DViewer)
    private dynamic func is2DViewer() -> Bool {
        return false
    }

    /// The planes and renderer own the old volume through PreviousSeriesHold.
    /// Keep the series menu anchored to those phases and stop sending point,
    /// phase or synchronization edits to the viewer taking on a new series.
    func detachSource(_ source: ViewerController) {
        guard viewer2D === source else { return }
        heldSourceSeries = displayedSeries()
        PatientCrosshairController.shared.clear(owner: self)
        viewer2D = nil
        hiddenVRController?.viewer2DStorage = nil
    }

    @objc(CloseViewerNotification:)
    private dynamic func CloseViewerNotification(_ note: Notification!) {
        if PreviousSeriesHold.window(self, keepsSeriesReleasedBy: note) { return }
        if (note?.object as AnyObject?) === viewer2D || (note?.object as AnyObject?) === fusedViewer2D {
            self.offFullScreen()
            self.window?.close()
        }
    }

    @objc(setToolIndex:)
    public dynamic func setToolIndex(_ toolIndex: ToolMode) {
        mprView1?.currentTool = toolIndex
        mprView2?.currentTool = toolIndex
        mprView3?.currentTool = toolIndex
        mprView1?.vrView?.setCurrentTool(toolIndex)
        mprView2?.vrView?.setCurrentTool(toolIndex)
        mprView3?.vrView?.setCurrentTool(toolIndex)
    }

    @IBAction @objc(setTool:)
    public dynamic func setTool(_ sender: Any!) {
        var toolIndex = 0

        if let matrix = sender as? NSMatrix {
            toolIndex = matrix.selectedCell()?.tag ?? 0
        } else if (sender as AnyObject?)?.responds(to: #selector(getter: NSView.tag)) ?? false {
            toolIndex = ((sender as AnyObject?)?.value(forKey: "tag") as AnyObject?)?.intValue ?? 0
        }

        let tool = ToolMode(rawValue: Int16(truncatingIfNeeded: Int32(truncatingIfNeeded: toolIndex)))!
        self.setToolIndex(tool)
        self.setROIToolTag(tool)
    }

    /// The former `float[2][3]` result, as the six floats it holds.
    private func computeCrossReferenceLinesBetween(_ mp1: MPRDCMView?, and mp2: MPRDCMView?, result s: inout [Float]) {
        var vectorA = [Float](repeating: 0, count: 9), vectorB = [Float](repeating: 0, count: 9)
        var originA = [Float](repeating: 0, count: 3), originB = [Float](repeating: 0, count: 3)

        s[0] = Float.infinity; s[1] = Float.infinity; s[2] = Float.infinity
        s[3] = Float.infinity; s[4] = Float.infinity; s[5] = Float.infinity

        if (mp2?.frame.size.height ?? 0) > 10 && (mp2?.frame.size.width ?? 0) > 10 {
            originA[0] = Float(mp2?.pix?.originX ?? 0); originA[1] = Float(mp2?.pix?.originY ?? 0); originA[2] = Float(mp2?.pix?.originZ ?? 0)
            originB[0] = Float(mp1?.pix?.originX ?? 0); originB[1] = Float(mp1?.pix?.originY ?? 0); originB[2] = Float(mp1?.pix?.originZ ?? 0)

            mp2?.pix?.orientation(&vectorA)
            mp1?.pix?.orientation(&vectorB)

            var slicePoint = [Float](repeating: 0, count: 3)
            var sliceVector = [Float](repeating: 0, count: 3)

            let intersects = vectorA.withUnsafeMutableBufferPointer { a in
                vectorB.withUnsafeMutableBufferPointer { b in
                    intersect3D_2Planes(a.baseAddress! + 6, &originA, b.baseAddress! + 6, &originB, &sliceVector, &slicePoint)
                }
            }
            if intersects == noErr {
                s.withUnsafeMutableBufferPointer { result in
                    result.baseAddress!.withMemoryRebound(to: (Float, Float, Float).self, capacity: 2) { sft in
                        mp1?.computeSliceIntersection(mp2?.pix, sliceFromTo: sft, vector: &vectorB, origin: &originB)
                    }
                }
            }
        }
    }

    @objc(propagateWLWW:)
    public dynamic func propagateWLWW(_ sender: MPRDCMView!) {
        // In volume rendering a plane's window is not the volume's, which its camera holds.
        guard _clippingRangeMode != 0 else { return }
        ReconstructionWindowLevel.show(level: sender?.curWL ?? 0, width: sender?.curWW ?? 0, in: [mprView1, mprView2, mprView3])
    }

    /// Whether the other planes are cut again through the centre of `plane`:
    /// the one with the focus, or the one an update names while a text field has it.
    private func leadsOtherPlanes(_ plane: MPRDCMView) -> Bool {
        plane.isKeyView || plane === planeFollowedWhileTyping
    }

    @objc(computeCrossReferenceLines:)
    public dynamic func computeCrossReferenceLines(_ sender: MPRDCMView!) {
        defer { IsiXPluginHost.shared.mpr.changed(self) }
        var a = [Float](repeating: 0, count: 6), b = [Float](repeating: 0, count: 6)
        if sender != nil {
            if Self.planesLayoutZoomSync.value(in: self.preferenceStore) {
                MPRZoomSynchronizer.carryZoom(of: self.selectedView(), to: [mprView1, mprView2, mprView3])
            }
        }

        // Center other views on the sender view
        if let sender = sender, self.leadsOtherPlanes(sender) && avoidReentry == false {
            avoidReentry = true

            var x: Float, y: Float, z: Float
            let cam = sender.camera
            var position = cam?.position
            let halfthickness = Float((sender.vrView?.clippingRangeThickness ?? 0) / 2.0)
            var cos = [Float](repeating: 0, count: 9)
            sender.pix?.orientation(&cos)

            // Correct slice position according to slice center (VR: position is the beginning of the slice)
            position = Point3D.point(withX: (position?.x ?? 0) + halfthickness * cos[6], y: (position?.y ?? 0) + halfthickness * cos[7], z: (position?.z ?? 0) + halfthickness * cos[8])

            if sender !== mprView1 { mprView1?.camera?.position = position }
            if sender !== mprView2 { mprView2?.camera?.position = position }
            if sender !== mprView3 { mprView3?.camera?.position = position }

            /// camera.position moved back by half the slab along `vector`.
            func correctedPosition(_ view: MPRDCMView?, _ vector: XYZ) {
                let p = view?.camera?.position
                view?.camera?.position = Point3D.point(withX: Float(Double(p?.x ?? 0) + Double(halfthickness) * -vector.x),
                                                       y: Float(Double(p?.y ?? 0) + Double(halfthickness) * -vector.y),
                                                       z: Float(Double(p?.z ?? 0) + Double(halfthickness) * -vector.z))
            }

            if sender === mprView1 {
                let angle = mprView1?.angleMPR ?? 0
                var vector = XYZ(), rotationVector = XYZ()
                rotationVector.x = Double(cos[6]); rotationVector.y = Double(cos[7]); rotationVector.z = Double(cos[8])

                vector.x = Double(cos[3]); vector.y = Double(cos[4]); vector.z = Double(cos[5])
                vector = ArbitraryRotate(vector, (Double(angle) - 180.0) * Double(deg2rad), rotationVector)
                x = Float(Double(position?.x ?? 0) + vector.x); y = Float(Double(position?.y ?? 0) + vector.y); z = Float(Double(position?.z ?? 0) + vector.z)
                mprView2?.camera?.focalPoint = Point3D.point(withX: x, y: y, z: z)

                // Correct slice position according to slice center (VR: position is the beginning of the slice)
                correctedPosition(mprView2, vector)

                vector.x = Double(cos[0]); vector.y = Double(cos[1]); vector.z = Double(cos[2])
                vector = ArbitraryRotate(vector, Double(angle) * Double(deg2rad), rotationVector)
                x = Float(Double(position?.x ?? 0) + vector.x); y = Float(Double(position?.y ?? 0) + vector.y); z = Float(Double(position?.z ?? 0) + vector.z)
                mprView3?.camera?.focalPoint = Point3D.point(withX: x, y: y, z: z)

                // Correct slice position according to slice center (VR: position is the beginning of the slice)
                correctedPosition(mprView3, vector)
            }

            if sender === mprView2 {
                let angle = mprView2?.angleMPR ?? 0
                var vector = XYZ(), rotationVector = XYZ()
                rotationVector.x = Double(cos[6]); rotationVector.y = Double(cos[7]); rotationVector.z = Double(cos[8])

                vector.x = Double(cos[3]); vector.y = Double(cos[4]); vector.z = Double(cos[5])
                vector = ArbitraryRotate(vector, Double(angle) * Double(deg2rad), rotationVector)
                x = Float(Double(position?.x ?? 0) + vector.x); y = Float(Double(position?.y ?? 0) + vector.y); z = Float(Double(position?.z ?? 0) + vector.z)
                mprView3?.camera?.focalPoint = Point3D.point(withX: x, y: y, z: z)

                // Correct slice position according to slice center (VR: position is the beginning of the slice)
                correctedPosition(mprView3, vector)

                vector.x = Double(cos[0]); vector.y = Double(cos[1]); vector.z = Double(cos[2])
                vector = ArbitraryRotate(vector, (Double(angle) - 180.0) * Double(deg2rad), rotationVector)
                x = Float(Double(position?.x ?? 0) + vector.x); y = Float(Double(position?.y ?? 0) + vector.y); z = Float(Double(position?.z ?? 0) + vector.z)
                mprView1?.camera?.focalPoint = Point3D.point(withX: x, y: y, z: z)

                // Correct slice position according to slice center (VR: position is the beginning of the slice)
                correctedPosition(mprView1, vector)
            }

            if sender === mprView3 {
                let angle = mprView3?.angleMPR ?? 0
                var vector = XYZ(), rotationVector = XYZ()
                rotationVector.x = Double(cos[6]); rotationVector.y = Double(cos[7]); rotationVector.z = Double(cos[8])

                vector.x = Double(cos[3]); vector.y = Double(cos[4]); vector.z = Double(cos[5])
                vector = ArbitraryRotate(vector, (Double(angle) - 180.0) * Double(deg2rad), rotationVector)
                x = Float(Double(position?.x ?? 0) + vector.x); y = Float(Double(position?.y ?? 0) + vector.y); z = Float(Double(position?.z ?? 0) + vector.z)
                mprView2?.camera?.focalPoint = Point3D.point(withX: x, y: y, z: z)

                // Correct slice position according to slice center (VR: position is the beginning of the slice)
                correctedPosition(mprView2, vector)

                vector.x = Double(-cos[0]); vector.y = Double(-cos[1]); vector.z = Double(-cos[2])
                vector = ArbitraryRotate(vector, Double(angle) * Double(deg2rad), rotationVector)
                x = Float(Double(position?.x ?? 0) + vector.x); y = Float(Double(position?.y ?? 0) + vector.y); z = Float(Double(position?.z ?? 0) + vector.z)
                mprView1?.camera?.focalPoint = Point3D.point(withX: x, y: y, z: z)

                // Correct slice position according to slice center (VR: position is the beginning of the slice)
                correctedPosition(mprView1, vector)
            }

            var l: Float = 0, w: Float = 0
            sender.vrView?.getWLWW(&l, &w)

            if sender !== mprView1 {
                mprView1?.restoreCamera()

                if _clippingRangeMode == 0 { // VR mode
                    mprView1?.vrView?.setOpacity(sender.vrView?.currentOpacityArray as? [Any])
                    mprView1?.vrView?.setWLWW(l, w)
                }

                mprView1?.updateViewMPR(onLoading: isInitializing)
            }

            if sender !== mprView2 {
                mprView2?.restoreCamera()

                if _clippingRangeMode == 0 { // VR mode
                    mprView2?.vrView?.setOpacity(sender.vrView?.currentOpacityArray as? [Any])
                    mprView2?.vrView?.setWLWW(l, w)
                }

                mprView2?.updateViewMPR(onLoading: isInitializing)
            }

            if sender !== mprView3 {
                mprView3?.restoreCamera()

                if _clippingRangeMode == 0 { // VR mode
                    mprView3?.vrView?.setOpacity(sender.vrView?.currentOpacityArray as? [Any])
                    mprView3?.vrView?.setWLWW(l, w)
                }

                mprView3?.updateViewMPR(onLoading: isInitializing)
            }

            if sender === mprView1 {
                var o = [Float](repeating: 0, count: 9), orientation = [Float](repeating: 0, count: 9)

                sender.pix?.orientation(&o)

                mprView2?.pix?.orientation(&orientation)
                mprView2?.angleMPR = Float(o.withUnsafeMutableBufferPointer { MPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) } - 180.0)

                mprView3?.pix?.orientation(&orientation)
                mprView3?.angleMPR = Float(o.withUnsafeMutableBufferPointer { MPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) } - 180.0)
            }

            if sender === mprView2 {
                var o = [Float](repeating: 0, count: 9), orientation = [Float](repeating: 0, count: 9)
                sender.pix?.orientation(&o)

                mprView1?.pix?.orientation(&orientation)
                mprView1?.angleMPR = Float(o.withUnsafeMutableBufferPointer { MPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) } + 90.0)

                mprView3?.pix?.orientation(&orientation)
                mprView3?.angleMPR = Float(o.withUnsafeMutableBufferPointer { MPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) } + 90.0)
            }

            if sender === mprView3 {
                var o = [Float](repeating: 0, count: 9), orientation = [Float](repeating: 0, count: 9)
                sender.pix?.orientation(&o)

                mprView1?.pix?.orientation(&orientation)
                mprView1?.angleMPR = Float(o.withUnsafeMutableBufferPointer { MPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) })

                mprView2?.pix?.orientation(&orientation)
                mprView2?.angleMPR = Float(o.withUnsafeMutableBufferPointer { MPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) } - 90.0)
            }
        }

        self.computeCrossReferenceLinesBetween(mprView1, and: mprView2, result: &a)
        self.computeCrossReferenceLinesBetween(mprView1, and: mprView3, result: &b)
        mprView1?.setCrossReferenceLines(&a, and: &b)

        self.computeCrossReferenceLinesBetween(mprView2, and: mprView1, result: &a)
        self.computeCrossReferenceLinesBetween(mprView2, and: mprView3, result: &b)
        mprView2?.setCrossReferenceLines(&a, and: &b)

        self.computeCrossReferenceLinesBetween(mprView3, and: mprView1, result: &a)
        self.computeCrossReferenceLinesBetween(mprView3, and: mprView2, result: &b)
        mprView3?.setCrossReferenceLines(&a, and: &b)

        mprView1?.needsDisplay = true
        mprView2?.needsDisplay = true
        mprView3?.needsDisplay = true

        avoidReentry = false

        self.publishSyncPosition()
    }

    public override dynamic func keyDown(with theEvent: NSEvent) {
        if ((theEvent.characters as NSString?)?.length ?? 0) == 0 { return }

        let c = (theEvent.characters! as NSString).character(at: 0)

        if c == 32 { // ' '
            self.toogleAxisVisibility(self)
        } else if c == 27 { // 27 : escape
            if self.horos_FullScreenOn { self.fullScreenMenu(self) }
        } else {
            super.keyDown(with: theEvent)
        }
    }

    public override dynamic func view() -> Any! {
        return mprView1
    }

    @objc(defaultToolModified:)
    private dynamic func defaultToolModified(_ note: Notification!) {
        let sender = note?.object as AnyObject?
        var tag: Int

        if let sender = sender {
            if let matrix = sender as? NSMatrix {
                let theCell = matrix.selectedCell() as? NSButtonCell
                tag = theCell?.tag ?? 0
            } else {
                tag = (sender.value(forKey: "tag") as AnyObject?)?.intValue ?? 0
            }
        } else {
            tag = (((note?.userInfo as NSDictionary?)?.value(forKey: "toolIndex")) as AnyObject?)?.intValue ?? 0
        }

        if tag >= 0 && !ToolModeCapability.needs2DViewer(toolMode: tag) {
            toolsMatrix?.selectCell(withTag: tag)
            let tool = ToolMode(rawValue: Int16(truncatingIfNeeded: Int32(truncatingIfNeeded: tag)))!
            self.setToolIndex(tool)
            self.setROIToolTag(tool)
        }
    }

    // MARK: - ROI

    @IBAction @objc(roiGetInfo:)
    public dynamic func roiGetInfo(_ sender: Any!) {
        let s = self.selectedView()

        for case let r as ROI in s?.curRoiList ?? NSMutableArray() {
            let mode = r.roImode

            if mode == ROI_selected || mode == ROI_selectedModify || mode == ROI_drawing {
                let winList = NSApp.windows
                var found = false

                for loopItem1 in winList {
                    if (loopItem1.windowController?.windowNibName as String?) == "ROI" && !horosWindowControllerIsClosing(loopItem1.windowController) {
                        if (loopItem1.windowController as? ROIWindow)?.curROI() === r {
                            found = true
                            loopItem1.windowController?.window?.makeKeyAndOrderFront(self)
                        }
                    }
                }

                if found == false {
                    let roiWin: ROIWindow = ROIWindow(roi: r, viewer2D)
                    // [[ROIWindow alloc] initWithROI:...] was not released: the
                    // window controller keeps that reference until it closes.
                    _ = Unmanaged.passRetained(roiWin)
                    roiWin.showWindow(self)
                }
                break
            }
        }
    }

    @objc(bringToFrontROI:)
    public dynamic func bring(toFrontROI roi: ROI!) {
    }

    @objc(imageForROI:)
    public dynamic func image(forROI i: ToolMode) -> NSImage! {
        var filename: String? = nil
        switch i {
        case .tMesure: filename = "Length"
        case .tAngle: filename = "Angle"
        case .tROI: filename = "Rectangle"
        case .tOval: filename = "Oval"
        case .tText: filename = "Text"
        case .tArrow: filename = "Arrow"
        case .tOPolygon: filename = "Opened Polygon"
        case .tCPolygon: filename = "Closed Polygon"
        case .tPencil: filename = "Pencil"
        case .t2DPoint: filename = "Point"
        case .tPlain: filename = "Brush"
        case .tRepulsor: filename = "Repulsor"
        case .tROISelector: filename = "ROISelector"
        case .tAxis: filename = "Axis"
        case .tDynAngle: filename = "DynamicAngle"
        case .tTAGT: filename = "PerpendicularLines"
        default: break
        }

        guard let name = filename else {
            return nil
        }

        return NSImage(named: name)
    }

    @objc(setROIToolTag:)
    public dynamic func setROIToolTag(_ roitype: ToolMode) {
        if roitype != .tRepulsor {
            let im = self.image(forROI: roitype)

            if let im = im {
                let cell = toolsMatrix?.cell(atRow: 0, column: 6) as? NSButtonCell
                cell?.tag = Int(roitype.rawValue)
                cell?.image = im

                toolsMatrix?.selectCell(atRow: 0, column: 6)
            }
        }
    }

    @IBAction @objc(roiDeleteAll:)
    private dynamic func roiDeleteAll(_ sender: Any!) {
        guard let view = self.selectedView() else { return }

        view.stopROIEditingForce(true)

        roiDeletions.recording(on: view, in: self) {
            // The points marked are those of the phase the planes show, which need not be the 2D viewer's.
            ReconstructionPlaneROIs.deleteUnlocked(in: view) { point in viewer2D.map { MPRSourcePoint.remove(point, from: $0, phase: Int(_curMovieIndex)) } }
            view.planeROIs.removeUnlocked() // Those of the view's other planes do not come back either.
        }

        self.showSeriesPoints()
    }

    func showSeriesPoints() {
        for plane in [mprView1, mprView2, mprView3] { plane?.detect2DPointInThisSlice() }
    }

    // MARK: - Remembered planes

    private func capturePlaneStateLocation() {
        // A database switch clears the browser's database before closing its
        // viewers. Keep the owning path and UIDs while the source is available.
        // Capture even when disabled: the preference can change while open.
        guard let viewer = viewer2D, !viewer.postprocessed(),
              let series = viewer.currentSeries(),
              let studyUID = series.study?.studyInstanceUID, !studyUID.isEmpty,
              let seriesUID = series.seriesInstanceUID, !seriesUID.isEmpty,
              let directory = browserWindowGraph?.database?.statesDirPath() else { return }
        rememberedPlaneStateLocation = (URL(fileURLWithPath: directory, isDirectory: true), studyUID, seriesUID)
    }

    private func planeStateLocation() -> (directory: URL, studyUID: String, seriesUID: String)? {
        guard self.preferenceStore[ReconstructionPreferences.rememberMPRPlaneAngles] else { return nil }
        return rememberedPlaneStateLocation
    }

    func saveRememberedPlanes() {
        guard !isInitializing, let location = planeStateLocation(),
              let factor = hiddenVRView?.factor(), factor.isFinite, factor > 0,
              let center = crossCenter() else { return }
        func coordinates(_ point: Point3D, divisor: Double) -> [Double] {
            [Double(point.x) / divisor, Double(point.y) / divisor, Double(point.z) / divisor]
        }
        let poses: [MPRPlaneState.Pose] = [mprView1, mprView2, mprView3].compactMap { view in
            guard let view, let camera = view.camera, let position = camera.position,
                  let focalPoint = camera.focalPoint, let viewUp = camera.viewUp else { return nil }
            return MPRPlaneState.Pose(position: coordinates(position, divisor: Double(factor)),
                                      focalPoint: coordinates(focalPoint, divisor: Double(factor)),
                                      viewUp: coordinates(viewUp, divisor: 1),
                                      rollAngle: Double(camera.rollAngle), angleMPR: Double(view.angleMPR))
        }
        let state = MPRPlaneState(poses: poses, crossCenter: [center.x, center.y, center.z])
        do {
            try MPRPlaneStateStore.save(state, in: location.directory,
                                        studyUID: location.studyUID, seriesUID: location.seriesUID)
        } catch {
            NSLog("Unable to save MPR plane geometry (%@)", String(describing: type(of: error)))
        }
    }

    private func restoreRememberedPlanes() {
        guard let location = planeStateLocation(),
              let factor = hiddenVRView?.factor(), factor.isFinite, factor > 0,
              let state = MPRPlaneStateStore.load(in: location.directory,
                                                 studyUID: location.studyUID, seriesUID: location.seriesUID) else { return }
        let views = [mprView1, mprView2, mprView3].compactMap { $0 }
        guard views.count == 3, views.allSatisfy({ $0.camera != nil }) else { return }
        func point(_ values: [Double], multiplier: Double) -> Point3D {
            Point3D.point(withX: Float(values[0] * multiplier),
                          y: Float(values[1] * multiplier), z: Float(values[2] * multiplier))
        }
        // Retain each fresh camera's windowing, scale, crop and slab settings.
        for (view, pose) in zip(views, state.poses) {
            view.camera.position = point(pose.position, multiplier: Double(factor))
            view.camera.focalPoint = point(pose.focalPoint, multiplier: Double(factor))
            view.camera.viewUp = point(pose.viewUp, multiplier: 1)
            view.camera.rollAngle = Float(pose.rollAngle)
            view.camera.forceUpdate = true
            view.angleMPR = Float(pose.angleMPR)
        }
        for view in views {
            view.restoreCamera()
            view.updateViewMPR(false)
        }
        // Slab thickness may differ from the saved session. Align the middle
        // of the reconstructed planes to the saved patient point afterward.
        moveCross(to: SIMD3(state.crossCenter[0], state.crossCenter[1], state.crossCenter[2]), halfSlice: 0)
        computeCrossReferenceLines(nil)
    }

    // MARK: - Undo

    @objc(prepareObjectForUndo:)
    public dynamic func prepareObject(forUndo string: String!) -> Any! {
        // A deletion of ROIs makes its own entry (ReconstructionROIDeletion); no other edit of them has one.
        if string == "mprCamera" {
            let cameras = NSMutableArray()

            addObject(cameras, mprView1?.camera?.copy())
            addObject(cameras, mprView2?.camera?.copy())
            addObject(cameras, mprView3?.camera?.copy())

            let angleMPRs = NSMutableArray()

            angleMPRs.add(NSNumber(value: mprView1?.angleMPR ?? 0))
            angleMPRs.add(NSNumber(value: mprView2?.angleMPR ?? 0))
            angleMPRs.add(NSNumber(value: mprView3?.angleMPR ?? 0))

            // With the thickness of the slab, at the start of which the cameras are.
            return NSDictionary(objects: [string as Any, cameras, angleMPRs, NSNumber(value: ReconstructionSlab.inCameraUnits(_clippingRangeThickness, self.preferenceStore))],
                                forKeys: ["type" as NSString, "cameras" as NSString, "angleMPRs" as NSString, "slab" as NSString])
        }

        return nil
    }

    @objc(executeUndo:)
    private dynamic func executeUndo(_ u: NSMutableArray!) {
        if (u?.count ?? 0) > 0 {
            let last = u.lastObject as? NSDictionary
            if (last?.object(forKey: "type") as? String) == "mprCamera" {
                let cameras = last?.object(forKey: "cameras") as? [Camera], angleMPRs = last?.object(forKey: "angleMPRs") as? [NSNumber]
                let slab = ReconstructionSlab.inCameraUnits(_clippingRangeThickness, self.preferenceStore), slabThen = (last?.object(forKey: "slab") as? NSNumber)?.doubleValue ?? slab
                for (index, plane) in [mprView1, mprView2, mprView3].enumerated() {
                    plane?.camera = cameras?[index]
                    // The thickness on screen stays too, about the middle of the slab of that time.
                    ReconstructionSlab.keepMiddle(of: plane?.camera, from: slabThen, to: slab)
                    // The phase on screen stays: the entry has that of its time,
                    // and the hidden view would render the planes in it.
                    plane?.camera?.movieIndexIn4D = Int(_curMovieIndex)
                    plane?.angleMPR = angleMPRs?[index].floatValue ?? 0
                }
                // The window stays too: the one the projections show, and so does their export, or the volume's.
                ReconstructionWindowLevel.giveToCameras(of: [mprView1, mprView2, mprView3], inVolumeRendering: _clippingRangeMode == 0)

                self.updateViewsAccordingToFrame(nil)
            }

            u.removeLastObject()
        }
    }

    @IBAction public override dynamic func redo(_ sender: Any!) {
        self.planePressEnded()
        while let deletion = redoQueue?.lastObject as? ReconstructionROIDeletion {
            redoQueue?.removeLastObject()
            if deletion.redo(in: self) { undoQueue?.add(deletion); return }
        }
        if (redoQueue?.count ?? 0) > 0 {
            let obj = self.prepareObject(forUndo: (redoQueue?.lastObject as? NSDictionary)?.object(forKey: "type") as? String)

            if let obj = obj {
                undoQueue?.add(obj)
            }

            self.executeUndo(redoQueue)
        } else {
            NSSound.beep()
        }
    }

    @IBAction public override dynamic func undo(_ sender: Any!) {
        self.planePressEnded()
        while let deletion = undoQueue?.lastObject as? ReconstructionROIDeletion {
            undoQueue?.removeLastObject()
            if deletion.undo(in: self) { redoQueue?.add(deletion); return }
        }
        if (undoQueue?.count ?? 0) > 0 {
            let obj = self.prepareObject(forUndo: (undoQueue?.lastObject as? NSDictionary)?.object(forKey: "type") as? String)

            if let obj = obj {
                redoQueue?.add(obj)
            }

            self.executeUndo(undoQueue)
        } else {
            NSSound.beep()
        }
    }

    /// OSIWindowController's -removeLastItemFromUndoQueue, which only its .m
    /// declares: a method with its selector overrides it.
    @objc(removeLastItemFromUndoQueue)
    private dynamic func removeLastItemFromUndoQueue() {
        if (undoQueue?.count ?? 0) > 0 {
            undoQueue?.removeLastObject()
        }
    }

    public override dynamic func add(toUndoQueue string: String!) { self.pushUndoEntry(self.prepareObject(forUndo: string)) }

    /// An entry on the undo queue, which keeps the last UndoQueueSize (none at 0).
    func pushUndoEntry(_ entry: Any?) {
        let size = self.preferenceStore[ReconstructionPreferences.undoQueueSize]
        guard size > 0, let entry else { return }
        undoQueue?.add(entry)
        if (undoQueue?.count ?? 0) > size { undoQueue?.removeObject(at: 0) }
        // Something new to undo: what was undone before it is no longer what a redo would bring back. A press settles it at its end.
        if !pressInPlane { redoQueue?.removeAllObjects() }
    }

    /// A plane's mouse down: the cameras as it began go on the queue, and stay there at its mouse up only if the press
    /// changed them or the lines' angles. Every click left an entry, so a few clicks that changed nothing used up the
    /// Cmd-Z; a click that changes nothing also keeps what can be redone. A press whose release never came ends at the
    /// next one, or at Cmd-Z.
    func planePressBegan() {
        self.planePressEnded()
        pressInPlane = true
        self.add(toUndoQueue: "mprCamera")
        pressEntry = undoQueue?.lastObject as AnyObject?
    }

    func planePressEnded() {
        guard pressInPlane else { return }
        pressInPlane = false
        guard let entry = pressEntry else { return }
        if undoQueue?.lastObject as AnyObject? === entry, ReconstructionUndoEntries.sameCameras(entry, self.prepareObject(forUndo: "mprCamera")) {
            undoQueue?.removeLastObject()
        } else {
            redoQueue?.removeAllObjects()
        }
    }

    // MARK: - LOD

    @objc(bestRendering:)
    private dynamic func bestRendering(_ sender: Any!) {
        let savedLOD = _LOD

        self.LOD = 1.0

        _LOD = savedLOD
        hiddenVRView?.setLOD(_LOD)
        mprView1?.LOD = _LOD
        mprView2?.LOD = _LOD
        mprView3?.LOD = _LOD
    }

    /// -setLOD:
    private func setLODValue(_ lod: Float) {
        var lod = lod
        if lod < 1 { lod = 1 }

        _LOD = lod
        hiddenVRView?.setLOD(lod)

        mprView1?.LOD = _LOD
        mprView2?.LOD = _LOD
        mprView3?.LOD = _LOD

        mprView1?.restoreCamera()
        mprView1?.camera?.forceUpdate = true
        mprView1?.updateViewMPR(onLoading: isInitializing)

        mprView2?.restoreCamera()
        mprView2?.camera?.forceUpdate = true
        mprView2?.updateViewMPR(onLoading: isInitializing)

        mprView3?.restoreCamera()
        mprView3?.camera?.forceUpdate = true
        mprView3?.updateViewMPR(onLoading: isInitializing)
    }

    // MARK: - Window Level / Window width

    @objc(createWLWWMenuItems)
    public dynamic func createWLWWMenuItems() {
        let titles = ReconstructionPreferences.windowLevelMenuTitles(in: self.preferenceStore)

        let tmp = NSMutableArray()
        tmp.add(NSMenuItem(title: curWLWWMenu ?? "", action: nil, keyEquivalent: ""))
        tmp.add(NSMenuItem(title: NSLocalizedString("Other", comment: ""), action: #selector(ApplyWLWW(_:)), keyEquivalent: ""))
        tmp.add(NSMenuItem(title: NSLocalizedString("Default WL & WW", comment: ""), action: #selector(ApplyWLWW(_:)), keyEquivalent: ""))
        tmp.add(NSMenuItem(title: NSLocalizedString("Full dynamic", comment: ""), action: #selector(ApplyWLWW(_:)), keyEquivalent: ""))
        tmp.add(NSMenuItem.separator())
        for title in titles {
            tmp.add(NSMenuItem(title: title, action: #selector(ApplyWLWW(_:)), keyEquivalent: ""))
        }

        self.wlwwMenuItems = tmp
    }

    @objc(UpdateWLWWMenu:)
    public dynamic func UpdateWLWWMenu(_ note: Notification!) {
        self.wlwwPopup()?.menu?.removeAllItems()

        self.createWLWWMenuItems()

        for case let item as NSMenuItem in (_wlwwMenuItems ?? NSArray()) {
            self.wlwwPopup()?.menu?.addItem(item)
        }

        self.wlwwPopup()?.setTitle(curWLWWMenu ?? "")
    }

    /// The name of the window level of this window's views, which tell it when a drag or a preset's hot key ends in them.
    @objc(setCurWLWWMenu:)
    public dynamic func setCurWLWWMenu(_ name: String!) {
        curWLWWMenu = name
    }

    @objc(ApplyWLWW:)
    public dynamic func ApplyWLWW(_ sender: Any!) {
        var menuString = ((sender as AnyObject?)?.value(forKey: "title") as? String) ?? ""

        let fixedItems = [NSLocalizedString("Other", comment: ""), NSLocalizedString("Default WL & WW", comment: ""), NSLocalizedString("Full dynamic", comment: "")]
        if !fixedItems.contains(menuString) {
            menuString = WindowLevel.presetName(fromMenuTitle: menuString) ?? ""
        }

        self.applyWLWW(for: menuString)

        NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateWLWWMenu, object: curWLWWMenu, userInfo: nil)
    }

    @objc(applyWLWWForString:)
    public dynamic func applyWLWW(for menuString: String!) {
        if menuString == NSLocalizedString("Other", comment: "") {
        } else if (NSApplication.shared.currentEvent?.modifierFlags ?? []).contains(.shift), ReconstructionWindowLevel.isPreset(menuString) {
            self.beginDeleteWLWWSheet(forPreset: menuString ?? "")
        } else {
            self.applyWindow(named: menuString)
        }

        self.wlwwPopup()?.menu?.item(at: 0)?.title = menuString ?? ""

        curWLWWMenu = menuString
    }

    /// The window of a name of the WL/WW menu, chosen there or by its hot key in a plane.
    func applyWindow(named name: String!) {
        let window = ReconstructionWindowLevel.window(named: name, of: pixListStorage[0].object?.firstObject as? DCMPix, in: self.preferenceStore)
        ReconstructionWindowLevel.apply(window, inVolumeRendering: _clippingRangeMode == 0, to: [mprView1, mprView2, mprView3])
    }

    // MARK: - CLUTs

    public override dynamic func updateCLUTMenu(_ note: Notification!) {
        //*** Build the menu
        // Presets VIEWER Menu

        let names = ReconstructionPreferences.menuNames(ImagePresetPreferences.colourTables, in: self.preferenceStore)

        self.clutPopup()?.menu?.removeAllItems()

        self.clutPopup()?.menu?.addItem(withTitle: NSLocalizedString("No CLUT", comment: ""), action: nil, keyEquivalent: "")
        self.clutPopup()?.menu?.addItem(withTitle: NSLocalizedString("No CLUT", comment: ""), action: #selector(Window3DController.applyCLUT(_:)), keyEquivalent: "")
        self.clutPopup()?.menu?.addItem(NSMenuItem.separator())

        for name in names {
            self.clutPopup()?.menu?.addItem(withTitle: name, action: #selector(Window3DController.applyCLUT(_:)), keyEquivalent: "")
        }

        self.clutPopup()?.menu?.item(at: 0)?.title = curCLUTMenu ?? ""

        // (The 16-bit CLUT entries stay disabled, as before.)
    }

    public override dynamic func applyCLUTString(_ str: String!) {
        guard var str = str else { return }

        self.opacityPopup()?.isEnabled = true

        self.applyOpacityString(curOpacityMenu)

        if !ReconstructionPreferences.holdsPreset(str, of: ImagePresetPreferences.colourTables, in: self.preferenceStore) {
            str = NSLocalizedString("No CLUT", comment: "")
        }

        if curCLUTMenu as NSString? !== str as NSString {
            curCLUTMenu = str
        }

        mprView1?.camera?.forceUpdate = true
        mprView2?.camera?.forceUpdate = true
        mprView3?.camera?.forceUpdate = true

        if _clippingRangeMode == 0 { //VR
            mprView1?.setCLUT(nil, nil, nil)
            mprView2?.setCLUT(nil, nil, nil)
            mprView3?.setCLUT(nil, nil, nil)

            ReconstructionRedraw.redraw([mprView1, mprView2, mprView3])
        }

        if str == NSLocalizedString("No CLUT", comment: "") {
            if _clippingRangeMode == 0 {
                mprView1?.vrView?.setCLUT(nil, nil, nil)

                mprView1?.restoreCamera()
                mprView1?.camera?.forceUpdate = true
                mprView1?.updateViewMPR()

                mprView2?.restoreCamera()
                mprView2?.camera?.forceUpdate = true
                mprView2?.updateViewMPR()

                mprView3?.restoreCamera()
                mprView3?.camera?.forceUpdate = true
                mprView3?.updateViewMPR()
            } else {
                mprView1?.setCLUT(nil, nil, nil)
                mprView2?.setCLUT(nil, nil, nil)
                mprView3?.setCLUT(nil, nil, nil)

                ReconstructionRedraw.redraw([mprView1, mprView2, mprView3])

                if str as NSString !== curCLUTMenu as NSString? {
                    curCLUTMenu = str
                }
            }

            NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateCLUTMenu, object: curCLUTMenu, userInfo: nil)

            self.clutPopup()?.menu?.item(at: 0)?.title = str
        } else {
            if let aCLUT = ReconstructionPreferences.preset(str, of: ImagePresetPreferences.colourTables, in: self.preferenceStore) {
                var red = ReconstructionPreferences.levels(aCLUT.red), green = ReconstructionPreferences.levels(aCLUT.green),
                    blue = ReconstructionPreferences.levels(aCLUT.blue)

                if _clippingRangeMode == 0 {
                    mprView1?.vrView?.setCLUT(&red, &green, &blue)

                    mprView1?.restoreCamera()
                    mprView1?.camera?.forceUpdate = true
                    mprView1?.updateViewMPR()

                    mprView2?.restoreCamera()
                    mprView2?.camera?.forceUpdate = true
                    mprView2?.updateViewMPR()

                    mprView3?.restoreCamera()
                    mprView3?.camera?.forceUpdate = true
                    mprView3?.updateViewMPR()
                } else {
                    mprView1?.setCLUT(&red, &green, &blue)
                    mprView2?.setCLUT(&red, &green, &blue)
                    mprView3?.setCLUT(&red, &green, &blue)

                    ReconstructionRedraw.redraw([mprView1, mprView2, mprView3])

                    if str as NSString !== curCLUTMenu as NSString? {
                        curCLUTMenu = str
                    }
                }

                NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateCLUTMenu, object: curCLUTMenu, userInfo: nil)

                self.clutPopup()?.menu?.item(at: 0)?.title = curCLUTMenu ?? ""
            }
        }
    }

    // MARK: - Opacity

    @objc(UpdateOpacityMenu:)
    private dynamic func UpdateOpacityMenu(_ note: Notification!) {
        //*** Build the menu
        // Presets VIEWER Menu

        let names = ReconstructionPreferences.menuNames(ImagePresetPreferences.opacityTables, in: self.preferenceStore)

        self.opacityPopup()?.menu?.removeAllItems()

        self.opacityPopup()?.menu?.addItem(withTitle: NSLocalizedString("Linear Table", comment: ""), action: #selector(Window3DController.applyOpacity(_:)), keyEquivalent: "")
        self.opacityPopup()?.menu?.addItem(withTitle: NSLocalizedString("Linear Table", comment: ""), action: #selector(Window3DController.applyOpacity(_:)), keyEquivalent: "")
        for name in names {
            self.opacityPopup()?.menu?.addItem(withTitle: name, action: #selector(Window3DController.applyOpacity(_:)), keyEquivalent: "")
        }

        self.opacityPopup()?.menu?.item(at: 0)?.title = curOpacityMenu ?? ""
    }

    @objc(OpacityChanged:)
    private dynamic func OpacityChanged(_ note: Notification!) {
        hiddenVRView?.setOpacity(((note?.object as AnyObject?)?.getPoints?() as NSArray?) as? [Any])

        mprView1?.restoreCamera()
        mprView1?.camera?.forceUpdate = true
        mprView1?.updateViewMPR()

        mprView2?.restoreCamera()
        mprView2?.camera?.forceUpdate = true
        mprView2?.updateViewMPR()

        mprView3?.restoreCamera()
        mprView3?.camera?.forceUpdate = true
        mprView3?.updateViewMPR()
    }

    public override dynamic func applyOpacityString(_ str: String!) {
        if _clippingRangeMode == 1 || _clippingRangeMode == 3 || _clippingRangeMode == 2 {
            self.Apply2DOpacityString(str)
        } else {
            self.Apply3DOpacityString(str)
        }
    }

    @objc(Apply3DOpacityString:)
    public dynamic func Apply3DOpacityString(_ str: String!) {
        guard let str = str else { return }

        if curOpacityMenu as NSString? !== str as NSString {
            curOpacityMenu = str
        }

        if AnyLanguage.says(str, "Linear Table") {
            mprView1?.vrView?.setOpacity([])
            NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateOpacityMenu, object: curOpacityMenu, userInfo: nil)

            self.opacityPopup()?.menu?.item(at: 0)?.title = str
        } else {
            if let aOpacity = ReconstructionPreferences.preset(str, of: ImagePresetPreferences.opacityTables, in: self.preferenceStore) {
                mprView1?.vrView?.setOpacity(ReconstructionPreferences.pointTexts(aOpacity))
                NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateOpacityMenu, object: curOpacityMenu, userInfo: nil)

                self.opacityPopup()?.menu?.item(at: 0)?.title = curOpacityMenu ?? ""
            }
        }

        mprView1?.restoreCamera()
        mprView1?.camera?.forceUpdate = true
        mprView1?.updateViewMPR()

        mprView2?.restoreCamera()
        mprView2?.camera?.forceUpdate = true
        mprView2?.updateViewMPR()

        mprView3?.restoreCamera()
        mprView3?.camera?.forceUpdate = true
        mprView3?.updateViewMPR()
    }

    @objc(Apply2DOpacityString:)
    public dynamic func Apply2DOpacityString(_ str: String!) {
        if AnyLanguage.says(str, "Linear Table") {

            if curOpacityMenu as NSString? !== str as NSString? {
                curOpacityMenu = str
            }

            NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateOpacityMenu, object: curOpacityMenu, userInfo: nil)

            self.opacityPopup()?.menu?.item(at: 0)?.title = str ?? ""

            mprView1?.pix?.transferFunction = nil
            mprView2?.pix?.transferFunction = nil
            mprView3?.pix?.transferFunction = nil

            ReconstructionRedraw.redraw([mprView1, mprView2, mprView3])
        } else {
            if let aOpacity = ReconstructionPreferences.preset(str, of: ImagePresetPreferences.opacityTables, in: self.preferenceStore) {
                if curOpacityMenu as NSString? !== str as NSString? {
                    curOpacityMenu = str
                }

                NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateOpacityMenu, object: curOpacityMenu, userInfo: nil)

                self.opacityPopup()?.menu?.item(at: 0)?.title = str ?? ""

                let table = OpacityTransferView.tableWith4096Entries(ReconstructionPreferences.pointTexts(aOpacity) as NSArray)

                mprView1?.pix?.transferFunction = table as Data
                mprView2?.pix?.transferFunction = table as Data
                mprView3?.pix?.transferFunction = table as Data
            }

            ReconstructionRedraw.redraw([mprView1, mprView2, mprView3])
        }
    }

    // MARK: - GUI ObjectController - Cocoa Bindings

    // The slab slider's position, thickSlabSliderPosition, is ThickSlabSliderHost's.

    @objc(getClippingRangeThicknessInMm)
    public dynamic func getClippingRangeThicknessInMm() -> Float {
        return Float(mprView1?.vrView?.getClippingRangeThicknessInMm() ?? 0)
    }

    /// The setter of the clippingRangeThicknessInMm key the xib binds.
    @objc(setClippingRangeThicknessInMm:)
    dynamic func setClippingRangeThicknessInMm(_ c: Float) {
        mprView1?.vrView?.setClippingRangeThicknessInMm(Double(c))

        self.clippingRangeThickness = Float(mprView1?.vrView?.getClippingRangeThickness() ?? 0)
    }

    /// -setClippingRangeThickness:
    private func setClippingRangeThicknessValue(_ f: Float) {
        var f = f
        let previousThickness = _clippingRangeThickness

        if f <= 0 {
            f = 0.5
        }

        _clippingRangeThickness = f

        if _clippingRangeThickness <= 3 {
            hiddenVRView?.lowResLODFactor = 1.0
        } else {
            if ProcessInfo.processInfo.processorCount >= 4 {
                hiddenVRView?.lowResLODFactor = 1.5
            } else {
                hiddenVRView?.lowResLODFactor = 2.5
            }
        }

        // The three planes, each along its own normal, whichever view has the focus: with a text field in it none would centre the others.
        let slab = ReconstructionSlab.inCameraUnits(f, self.preferenceStore), previousSlab = ReconstructionSlab.inCameraUnits(previousThickness, self.preferenceStore)
        for plane in [mprView1, mprView2, mprView3] { ReconstructionSlab.keepMiddle(of: plane?.camera, from: previousSlab, to: slab) }

        // Update all views
        mprView1?.restoreCamera()
        mprView1?.vrView?.dontResetImage = true
        mprView1?.vrView?.clippingRangeThickness = Double(f)
        mprView1?.updateViewMPR(onLoading: isInitializing)

        mprView2?.restoreCamera()
        mprView2?.vrView?.dontResetImage = true
        mprView2?.vrView?.clippingRangeThickness = Double(f)
        mprView2?.updateViewMPR(onLoading: isInitializing)

        mprView3?.restoreCamera()
        mprView3?.vrView?.dontResetImage = true
        mprView3?.vrView?.clippingRangeThickness = Double(f)
        mprView3?.updateViewMPR(onLoading: isInitializing)

        self.willChangeValue(forKey: "clippingRangeThicknessInMm")
        self.didChangeValue(forKey: "clippingRangeThicknessInMm")
        refreshThickSlabSliderPosition()
    }

    /// -setClippingRangeMode:
    private func setClippingRangeModeValue(_ f: Int32) {
        var pWL: Float = 0, pWW: Float = 0
        var bpWL: Float = 0, bpWW: Float = 0

        if _clippingRangeMode == 1 || _clippingRangeMode == 3 || _clippingRangeMode == 2 { // MIP
            mprView1?.getWLWW(&pWL, &pWW)
            blendedMprView1?.getWLWW(&bpWL, &bpWW)
        } else {
            mprView1?.vrView?.getWLWW(&pWL, &pWW)
            mprView1?.vrView?.getBlendingWLWW(&bpWL, &bpWW)
        }

        _clippingRangeMode = f

        mprView1?.vrView?.setMode(Int(_clippingRangeMode))
        mprView1?.vrView?.setBlendingMode(Int(_clippingRangeMode))

        if _clippingRangeMode == 1 || _clippingRangeMode == 3 || _clippingRangeMode == 2 { // MIP - Mean - minIP
            mprView1?.vrView?.prepareFullDepthCapture()

            // switch linear opacity table; the initializer observes
            // OsirixUpdateOpacityMenu once for the life of the controller
            curOpacityMenu = startingOpacityMenu
        } else {
            // VR mode
            mprView1?.vrView?.restoreFullDepthCapture()

            mprView1?.setWLWW(128, 256)
            mprView2?.setWLWW(128, 256)
            mprView3?.setWLWW(128, 256)

            blendedMprView1?.setWLWW(128, 256)
            blendedMprView2?.setWLWW(128, 256)
            blendedMprView3?.setWLWW(128, 256)

            // The presets are stored under their English names.
            curOpacityMenu = "Logarithmic Inverse Table"

            self.setTool(toolsMatrix)
        }
        self.applyCLUTString(curCLUTMenu)
        self.applyOpacityString(curOpacityMenu)

        mprView1?.restoreCamera()
        mprView1?.camera?.forceUpdate = true
        if _clippingRangeMode == 1 || _clippingRangeMode == 3 || _clippingRangeMode == 2 {
            mprView1?.setWLWW(pWL, pWW)
            blendedMprView1?.setWLWW(bpWL, bpWW)
        } else {
            mprView1?.vrView?.setWLWW(pWL, pWW)
            mprView1?.vrView?.setBlendingWLWW(bpWL, bpWW)
        }
        mprView1?.updateViewMPR(onLoading: isInitializing)

        mprView2?.restoreCamera()
        mprView2?.camera?.forceUpdate = true
        if _clippingRangeMode == 1 || _clippingRangeMode == 3 || _clippingRangeMode == 2 {
            mprView2?.setWLWW(pWL, pWW)
            blendedMprView2?.setWLWW(bpWL, bpWW)
        } else {
            mprView2?.vrView?.setWLWW(pWL, pWW)
            mprView2?.vrView?.setBlendingWLWW(bpWL, bpWW)
        }
        mprView2?.updateViewMPR(onLoading: isInitializing)

        mprView3?.restoreCamera()
        mprView3?.camera?.forceUpdate = true
        if _clippingRangeMode == 1 || _clippingRangeMode == 3 || _clippingRangeMode == 2 {
            mprView3?.setWLWW(pWL, pWW)
            blendedMprView3?.setWLWW(bpWL, bpWW)
        } else {
            mprView3?.vrView?.setWLWW(pWL, pWW)
            mprView3?.vrView?.setBlendingWLWW(bpWL, bpWW)
        }
        mprView3?.updateViewMPR(onLoading: isInitializing)
        // Every projection shows the first plane's window now: so do their cameras.
        if _clippingRangeMode != 0 { ReconstructionWindowLevel.giveToCameras(of: [mprView1, mprView2, mprView3]) }
    }

    // MARK: - Export

    @objc(getDcmFromString)
    private dynamic func getDcmFromString() -> String {
        if _dcmBatchReverse { return NSLocalizedString("To:", comment: "") }
        else { return NSLocalizedString("From:", comment: "") }
    }

    @objc(getDcmToString)
    private dynamic func getDcmToString() -> String {
        if _dcmBatchReverse { return NSLocalizedString("From:", comment: "") }
        else { return NSLocalizedString("To:", comment: "") }
    }

    @objc(selectedView)
    public dynamic func selectedView() -> MPRDCMView! {
        var v: MPRDCMView? = nil

        var win = self.window

        if self.horos_FullScreenOn {
            win = self.horos_FullScreenWindow
        }

        if win?.firstResponder === mprView1 {
            v = mprView1
        }
        if win?.firstResponder === mprView2 {
            v = mprView2
        }
        if win?.firstResponder === mprView3 {
            v = mprView3
        }

        // Typing in a field of the bar leaves the plane selected before.
        if v == nil, (win?.firstResponder as? NSText)?.isFieldEditor == true { v = lastSelectedPlane }
        if v == nil { v = mprView3 }

        return v
    }

    public override dynamic func observeValue(forKeyPath keyPath: String?, of obj: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if context == MPRController.kvoContext && keyPath == "selectedObjects" {
            // The shading presets controller changes on the main thread.
            assumeMainActor(obj) { obj in
                if (obj as AnyObject?) === self.shadingsPresetsController {
                    self.applyShading(self)
                }
            }
            return
        }

        // The defaults controller reports a default on the thread that wrote it.
        onMainActor {
            if keyPath == ReconstructionPreferences.controllerKeyPath(ReconstructionPreferences.exportIncludesAllViews) {
                self.dcmFormat = 0 // Screen capture
                self.preferenceStore.set(0, for: ReconstructionPreferences.exportMatrixFor3D)
            }

            if keyPath == ReconstructionPreferences.controllerKeyPath(ReconstructionPreferences.mpr2DViewsPosition) {
                self.applyViewsPosition()
            }

            if keyPath == ReconstructionPreferences.controllerKeyPath(ReconstructionPreferences.logarithmicThickSlabSlider) {
                self.refreshThickSlabSliderPosition()
            }
        }
    }

    @IBAction @objc(endDCMExportSettings:)
    public dynamic func endDCMExportSettings(_ sender: Any!) {
        dcmWindow?.makeFirstResponder(nil) // To force nstextfield validation.

        if movieTimer != nil {
            self.moviePlayStop(self)
        }

        let tag = ((sender as AnyObject?)?.value(forKey: "tag") as AnyObject?)?.intValue ?? 0

        if quicktimeExportMode {
            quicktimeWindow?.orderOutAndEndSheet(returnCode: NSApplication.ModalResponse(rawValue: tag))

            qtFileArray = NSMutableArray(capacity: 0)
        } else {
            dcmWindow?.orderOutAndEndSheet(returnCode: NSApplication.ModalResponse(rawValue: tag))
        }

        let c1: Camera?, c2: Camera?, c3: Camera?

        c1 = mprView1?.camera?.copy() as? Camera
        c2 = mprView2?.camera?.copy() as? Camera
        c3 = mprView3?.camera?.copy() as? Camera
        let shownPhase = _curMovieIndex

        mprView3?.viewExport = -1
        mprView2?.viewExport = -1
        mprView1?.viewExport = -1

        if tag != 0 {
            let savedLOD = _LOD

            let batch = SeriesExportBatch()

            // A batch or a rotation moves the plane of the exported view, and
            // -updateViewMPR takes the ROIs out of a view whose plane moves.
            let exportedROIs = (curExportView?.curRoiList?.copy() as? NSArray) ?? NSArray()

            curExportView?.restoreCamera()
            curExportView?.vrView?.bestRenderingMode = false // We will manually adapt the rendering level with setLOD

            if quicktimeExportMode {
                self.dcmFormat = 0 //RGB Capture
            }

            curExportView?.dontUseAutoLOD = true

            if self.dcmQuality == 1 {
                curExportView?.LOD = 1
            } else {
                curExportView?.LOD = _LOD
            }

            if self.dcmFormat != 0 {
                hiddenVRView?.setLOD(curExportView?.LOD ?? 0)
                curExportView?.vrView?.setViewSizeToMatrix3DExport()
            }

            if curExportView?.vrView != nil && curExportView?.vrView?.exportDCM == nil {
                curExportView?.vrView?.exportDCM = DICOMExport()
            }

            curExportView?.vrView?.dcmSeriesString = self.dcmSeriesName as String?

            curExportView?.vrView?.exportDCM?.setSeriesDescription(self.dcmSeriesName as String?)
            // A new series at each export: the exporter of the view is kept, and
            // with the same number the image went into the series of the
            // previous export and renamed it.
            curExportView?.vrView?.exportDCM?.beginSeries(withNumber: 9983)

            var resizeImage: Int32 = 0

            switch self.preferenceStore[ReconstructionPreferences.exportMatrixFor3D] {
            case 1: resizeImage = 512
            case 2: resizeImage = 768
            default: break
            }

            var views: NSMutableArray? = nil, viewsRect: NSMutableArray? = nil

            if self.preferenceStore[ReconstructionPreferences.exportIncludesAllViews] {
                views = NSMutableArray()
                viewsRect = NSMutableArray()

                addObject(views, mprView1)
                addObject(views, mprView2)
                addObject(views, mprView3)

                var i = (views?.count ?? 0) - 1
                while i >= 0 {
                    if NSEqualRects((views?.object(at: i) as? NSView)?.visibleRect ?? NSZeroRect, NSZeroRect) {
                        views?.removeObject(at: i)
                    }
                    i -= 1
                }

                for case let v as NSView in views ?? NSMutableArray() {
                    var bounds = v.bounds
                    let or = v.convert(bounds.origin, to: nil)
                    let r = NSRect(origin: or, size: NSZeroSize)
                    bounds.origin = self.window?.convertToScreen(r).origin ?? NSZeroPoint

                    bounds.origin.x *= v.window?.backingScaleFactor ?? 0
                    bounds.origin.y *= v.window?.backingScaleFactor ?? 0

                    bounds.size.width *= v.window?.backingScaleFactor ?? 0
                    bounds.size.height *= v.window?.backingScaleFactor ?? 0

                    viewsRect?.add(NSValue(rect: bounds))
                }
            }

            // An image of a series: the file written, or nil, which ends the
            // series. The user is told once, when it has ended.
            let writeImage = { () -> String? in
                if self.dcmFormat != 0 { return (self.curExportView?.vrView as? VRView)?.writeDCMCurrentImage(in16bit: true) }
                guard let view = self.curExportView else { return nil }
                return ViewSecondaryCapture(view: view).write(through: view.vrView?.exportDCM, size: resizeImage, views: views as? [Any],
                                                              viewsRect: viewsRect as? [Any], exportSpacingAndOrigin: true, reportsFailure: false)["file"] as? String
            }

            // CURRENT image only
            if _dcmMode == 1 {
                let written: [AnyHashable: Any]?
                if self.dcmFormat != 0 {
                    curExportView?.updateViewMPR(false)
                    written = curExportView?.vrView?.exportDCMCurrentImage()
                } else {
                    written = curExportView?.exportDCMCurrentImage(curExportView?.vrView?.exportDCM, size: resizeImage, views: views as? [Any], viewsRect: viewsRect as? [Any])
                }
                if let file = written?["file"] as? String { batch.take(file) }
            }
            // 4th dimension
            else if _dcmMode == 2 {
                let progress = Wait(string: NSLocalizedString("Creating series", comment: ""))
                progress?.showWindow(self)
                progress?.progress()?.maxValue = Double(_maxMovieIndex + 1)
                batch.total = Int(_maxMovieIndex) + 1

                curExportView?.vrView?.exportDCM = DICOMExport()
                curExportView?.vrView?.exportDCM?.setSeriesDescription(self.dcmSeriesName as String?)
                curExportView?.vrView?.exportDCM?.setSeriesNumber(8730 + Window3DController.horos_calendarMinuteOfHourPlusSecondOfMinute())

                var i: Int32 = 0
                while i < _maxMovieIndex + 1 {
                    self.curMovieIndex = i

                    self.window?.makeFirstResponder(curExportView)
                    curExportView?.restoreCamera()
                    curExportView?.updateViewMPR()
                    curExportView?.restoreCamera()

                    if quicktimeExportMode {
                        curExportView?.updateViewMPR(false)
                        addObject(qtFileArray, curExportView?.exportNSImageCurrentImage(withSize: resizeImage))
                    } else {
                        if self.dcmFormat != 0 { curExportView?.vrView?.setViewSizeToMatrix3DExport() }
                        curExportView?.updateViewMPR(false)
                        if !batch.take(writeImage()) { break }
                    }

                    progress?.increment(by: 1)
                    if progress?.aborted() ?? false {
                        break
                    }
                    i += 1
                }

                progress?.close()
            } else if _dcmMode == 0 { // A 3D rotation or batch sequence
                let progress = Wait(string: NSLocalizedString("Creating series", comment: ""))
                progress?.showWindow(self)
                progress?.setCancel(true)

                curExportView?.vrView?.exportDCM = DICOMExport()
                curExportView?.vrView?.exportDCM?.setSeriesDescription(self.dcmSeriesName as String?)
                curExportView?.vrView?.exportDCM?.setSeriesNumber(8930 + Window3DController.horos_calendarMinuteOfHourPlusSecondOfMinute())

                if _dcmSeriesMode == 1 { // 3D rotation
                    // This sequence rotates a single phase. Its frame count is independent of the cine.
                    progress?.progress()?.maxValue = Double(self.dcmNumberOfFrames)
                    batch.total = Int(self.dcmNumberOfFrames)

                    var i: Int32 = 0
                    while i < self.dcmNumberOfFrames {
                        let step = Float(_dcmRotation) / Float(self.dcmNumberOfFrames)
                        if curExportView === mprView3 {
                            switch _dcmRotationDirection {
                            case 0:
                                mprView2?.angleMPR += step

                                self.window?.makeFirstResponder(mprView2)
                                mprView2?.restoreCamera()
                                mprView2?.updateViewMPR()
                            case 1:
                                mprView1?.angleMPR += step

                                self.window?.makeFirstResponder(mprView1)
                                mprView1?.restoreCamera()
                                mprView1?.updateViewMPR()
                            default:
                                break
                            }
                        }

                        if curExportView === mprView2 {
                            switch _dcmRotationDirection {
                            case 0:
                                mprView3?.angleMPR += step

                                self.window?.makeFirstResponder(mprView3)
                                mprView3?.restoreCamera()
                                mprView3?.updateViewMPR()
                            case 1:
                                mprView1?.angleMPR += step

                                self.window?.makeFirstResponder(mprView1)
                                mprView1?.restoreCamera()
                                mprView1?.updateViewMPR()
                            default:
                                break
                            }
                        }

                        if curExportView === mprView1 {
                            switch _dcmRotationDirection {
                            case 0:
                                mprView2?.angleMPR += step

                                self.window?.makeFirstResponder(mprView2)
                                mprView2?.restoreCamera()
                                mprView2?.updateViewMPR()
                            case 1:
                                mprView3?.angleMPR += step

                                self.window?.makeFirstResponder(mprView3)
                                mprView3?.restoreCamera()
                                mprView3?.updateViewMPR()
                            default:
                                break
                            }
                        }

                        self.window?.makeFirstResponder(curExportView)

                        if self.preferenceStore[ReconstructionPreferences.exportIncludesAllViews] == false {
                            if curExportView !== mprView1 { mprView1?.LOD = 40 }
                            if curExportView !== mprView2 { mprView2?.LOD = 40 }
                            if curExportView !== mprView3 { mprView3?.LOD = 40 }

                            if self.dcmQuality == 1 {
                                curExportView?.LOD = 1
                            } else {
                                curExportView?.LOD = _LOD
                            }
                        } else {
                            if self.dcmQuality == 1 {
                                mprView1?.LOD = 1
                                mprView2?.LOD = 1
                                mprView3?.LOD = 1
                            } else {
                                mprView1?.LOD = _LOD
                                mprView2?.LOD = _LOD
                                mprView3?.LOD = _LOD
                            }
                        }

                        if self.dcmFormat != 0 {
                            hiddenVRView?.setLOD(curExportView?.LOD ?? 0)
                            curExportView?.vrView?.setViewSizeToMatrix3DExport()
                        }

                        curExportView?.restoreCameraAndCheckForFrame(false)

                        curExportView?.updateViewMPR(false)

                        if quicktimeExportMode {
                            addObject(qtFileArray, curExportView?.exportNSImageCurrentImage(withSize: resizeImage))
                        } else if !batch.take(writeImage()) {
                            break
                        }

                        progress?.increment(by: 1)

                        if progress?.aborted() ?? false {
                            break
                        }
                        i += 1
                    }
                } else { // A batch sequence
                    progress?.progress()?.maxValue = Double(_dcmBatchNumberOfFrames)

                    var cos = [Float](repeating: 0, count: 9)
                    let interval = _dcmInterval * (curExportView?.vrView?.factor() ?? 0)

                    curExportView?.pix?.orientation(&cos)

                    let camera = { self.curExportView?.camera }
                    if _dcmBatchReverse {
                        // Go to first position
                        camera()?.position = Point3D.point(withX: (camera()?.position?.x ?? 0) + interval * cos[6] * Float(0 &- _dcmTo),
                                                           y: (camera()?.position?.y ?? 0) + interval * cos[7] * Float(0 &- _dcmTo),
                                                           z: (camera()?.position?.z ?? 0) + interval * cos[8] * Float(0 &- _dcmTo))
                    } else {
                        // Go to first position
                        camera()?.position = Point3D.point(withX: (camera()?.position?.x ?? 0) + interval * cos[6] * Float(_dcmFrom),
                                                           y: (camera()?.position?.y ?? 0) + interval * cos[7] * Float(_dcmFrom),
                                                           z: (camera()?.position?.z ?? 0) + interval * cos[8] * Float(_dcmFrom))
                    }

                    camera()?.focalPoint = Point3D.point(withX: (camera()?.position?.x ?? 0) + cos[6], y: (camera()?.position?.y ?? 0) + cos[7], z: (camera()?.position?.z ?? 0) + cos[8])

                    if self.dcmFormat != 0 {
                        hiddenVRView?.setLOD(curExportView?.LOD ?? 0)
                        curExportView?.vrView?.setViewSizeToMatrix3DExport()
                    }

                    curExportView?.restoreCameraAndCheckForFrame(false)

                    if self.dcmBatchNumberOfFrames < 1 {
                        self.dcmBatchNumberOfFrames = 1
                    }
                    batch.total = Int(self.dcmBatchNumberOfFrames)

                    // The hidden render view has window constraints unrelated to the selected
                    // MPR pane. Keep Current geometry stable while progress pumps AppKit layout.
                    var batchLayout: VRExportLayout? = nil
                    if self.dcmFormat != 0 && resizeImage == 0, let exportVRView = curExportView?.vrView {
                        batchLayout = VRExportLayout(view: exportVRView, pixelSize: 0)
                    }
                    // The former @try/@finally: the layout is restored whatever
                    // happened, and an exception goes on to the caller.
                    var raised: NSException? = nil
                    do {
                        try HorosObjCException.perform {
                            var i: Int32 = 0
                            while i < self.dcmBatchNumberOfFrames {
                                self.curExportView?.updateViewMPR(false)

                                if self.quicktimeExportMode {
                                    addObject(self.qtFileArray, self.curExportView?.exportNSImageCurrentImage(withSize: resizeImage))
                                } else if !batch.take(writeImage()) {
                                    break
                                }

                                if self._dcmBatchReverse {
                                    camera()?.position = Point3D.point(withX: (camera()?.position?.x ?? 0) + interval * cos[6], y: (camera()?.position?.y ?? 0) + interval * cos[7], z: (camera()?.position?.z ?? 0) + interval * cos[8])
                                } else {
                                    camera()?.position = Point3D.point(withX: (camera()?.position?.x ?? 0) - interval * cos[6], y: (camera()?.position?.y ?? 0) - interval * cos[7], z: (camera()?.position?.z ?? 0) - interval * cos[8])
                                }
                                camera()?.focalPoint = Point3D.point(withX: (camera()?.position?.x ?? 0) + cos[6], y: (camera()?.position?.y ?? 0) + cos[7], z: (camera()?.position?.z ?? 0) + cos[8])

                                self.curExportView?.restoreCameraAndCheckForFrame(false)

                                progress?.increment(by: 1)

                                if progress?.aborted() ?? false {
                                    break
                                }
                                i += 1
                            }
                        }
                    } catch {
                        raised = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException
                    }
                    batchLayout?.restore()
                    batchLayout = nil
                    raised?.raise()
                }

                curExportView?.vrView?.endRenderImageWithBestQuality()

                progress?.close()
            }

            mprView1?.dontUseAutoLOD = false
            mprView2?.dontUseAutoLOD = false
            mprView3?.dontUseAutoLOD = false

            mprView1?.LOD = _LOD
            mprView2?.LOD = _LOD
            mprView3?.LOD = _LOD

            if quicktimeExportMode == false {
                GeneratedSeriesImport.process.add(batch.filesToImport())
            } else {
                let mov = QuicktimeExport(selector: self, #selector(image(forFrame:maxFrame:)), qtFileArray?.count ?? 0)
                mov?.createMovieQTKit(true, false, ((filesListStorage[0].object?.object(at: 0) as AnyObject?)?.value(forKeyPath: "series.study.name") as? String))
            }

            if self.dcmFormat != 0 {
                curExportView?.vrView?.restoreViewSizeAfterMatrix3DExport()
            }

            self.LOD = savedLOD

            self.preferenceStore.set(Int(_dcmMode), for: ReconstructionPreferences.lastMPRExportMode)

            // The export of the 4th dimension leaves its last phase in the
            // window: the hidden view goes back with it, not on its own.
            if _curMovieIndex != shownPhase { self.curMovieIndex = shownPhase }
            mprView1?.camera = c1
            mprView2?.camera = c2
            mprView3?.camera = c3

            self.updateViewsAccordingToFrame(nil)

            self.restoreExportedROIs(exportedROIs, in: curExportView)
        }

        qtFileArray = nil
        quicktimeExportMode = false
    }

    /// Puts back in `view`, which shows again the plane it had before the
    /// export, the ROIs of `rois` that the export took out of it, in the
    /// geometry of that plane, as -updateViewMPR gives it to the ROIs it keeps.
    /// The 2D points are not put back: -detect2DPointInThisSlice mirrors them
    /// for each plane.
    private func restoreExportedROIs(_ rois: NSArray, in view: MPRDCMView?) {
        guard let view = view, let list = view.curRoiList, let pix = view.pix else { return }

        var restored = false
        for case let r as ROI in rois where r.type != .t2DPoint && list.indexOfObjectIdentical(to: r) == NSNotFound {
            r.setOriginAndSpacing(Float(pix.pixelSpacingX), Float(pix.pixelSpacingY), DCMPix.originCorrected(accordingToOrientation: pix), false)
            list.add(r)
            restored = true
        }

        if restored {
            view.needsDisplay = true
        }
    }

    @objc(imageForFrame:maxFrame:)
    private dynamic func image(forFrame cur: NSNumber!, maxFrame max: NSNumber!) -> NSImage! {
        return qtFileArray?.object(at: Int(cur?.intValue ?? 0)) as? NSImage
    }

    @objc(exportDICOMFile:)
    private dynamic func exportDICOMFile(_ sender: Any!) {
        self.beginExport(asMovie: false)
    }

    /// Opens the sheet of the DICOM images or the one of the movie. The mode
    /// is the action's own, and is set only once a sheet does open: an export
    /// refused while the source arrives says nothing about the next one.
    private func beginExport(asMovie: Bool) {
        guard reconstructionSource?.allowsVolumeOperation() != false else { return }
        if quicktimeWindow?.isVisible ?? false {
            return
        }
        if dcmWindow?.isVisible ?? false {
            return
        }

        quicktimeExportMode = asMovie
        curExportView = self.selectedView()

        if quicktimeExportMode {
            if let quicktimeWindow = quicktimeWindow, let window = self.window {
                window.beginSheet(quicktimeWindow, completionHandler: nil)
            }
        } else {
            if let dcmWindow = dcmWindow, let window = self.window {
                window.beginSheet(dcmWindow, completionHandler: nil)
            }
        }

        if self.selectedView() !== mprView1 { mprView1?.displayCrossLines = true }
        if self.selectedView() !== mprView2 { mprView2?.displayCrossLines = true }
        if self.selectedView() !== mprView3 { mprView3?.displayCrossLines = true }

        if _clippingRangeThickness <= 3 {
            self.dcmInterval = Float(Double(self.getClippingRangeThicknessInMm()) * 5.0)
            self.dcmSameIntervalAndThickness = false
        } else {
            self.dcmSameIntervalAndThickness = true
        }

        self.dcmQuality = 1

        if _clippingRangeMode == 0 { // VR
            self.dcmFormat = 0 //SC in 8-bit
        } else {
            self.dcmFormat = 1 // full depth
        }

        if self.preferenceStore[ReconstructionPreferences.exportIncludesAllViews] {
            self.dcmFormat = 0 // screen cature
            self.preferenceStore.set(0, for: ReconstructionPreferences.exportMatrixFor3D) // Current size
        }

        if (self.selectedView()?.curRoiList?.count ?? 0) > 0 {
            self.dcmFormat = 0 //SC in 8-bit
        }

        self.dcmMode = Int32(truncatingIfNeeded: self.preferenceStore[ReconstructionPreferences.lastMPRExportMode])

        if quicktimeExportMode {
            if self.dcmMode == 1 { // Current Image is not supported for Quicktime Export
                self.dcmMode = 0
            }
        }

        if self.getMovieDataAvailable() == false && self.dcmMode == 2 {
            self.dcmMode = 0
        }
    }

    @objc(exportQuicktime:)
    private dynamic func exportQuicktime(_ sender: Any!) {
        self.beginExport(asMovie: true)
    }

    private func displayFromToSlices() {
        mprView3?.viewExport = -1
        mprView2?.viewExport = -1
        mprView1?.viewExport = -1

        if curExportView === mprView3 {
            if _dcmSeriesMode == 0 { // Batch
                mprView1?.toIntervalExport = Float(_dcmTo)
                mprView1?.fromIntervalExport = Float(_dcmFrom)
                mprView1?.viewExport = 1

                mprView2?.toIntervalExport = Float(_dcmTo)
                mprView2?.fromIntervalExport = Float(_dcmFrom)
                mprView2?.viewExport = 1
            } else { // Rotation
                if _dcmRotationDirection == 1 {
                    mprView1?.viewExport = 1
                } else {
                    mprView2?.viewExport = 1
                }
            }
        }

        if curExportView === mprView2 {
            if _dcmSeriesMode == 0 { // Batch
                mprView1?.toIntervalExport = Float(_dcmTo)
                mprView1?.fromIntervalExport = Float(_dcmFrom)
                mprView1?.viewExport = 0

                mprView3?.toIntervalExport = Float(_dcmTo)
                mprView3?.fromIntervalExport = Float(_dcmFrom)
                mprView3?.viewExport = 1
            } else { // Rotation
                if _dcmRotationDirection == 1 {
                    mprView1?.viewExport = 0
                } else {
                    mprView3?.viewExport = 1
                }
            }
        }

        if curExportView === mprView1 {
            if _dcmSeriesMode == 0 { // Batch
                mprView2?.toIntervalExport = Float(_dcmTo)
                mprView2?.fromIntervalExport = Float(_dcmFrom)
                mprView2?.viewExport = 0

                mprView3?.toIntervalExport = Float(_dcmTo)
                mprView3?.fromIntervalExport = Float(_dcmFrom)
                mprView3?.viewExport = 0
            } else { // Rotation
                if _dcmRotationDirection == 1 {
                    mprView3?.viewExport = 0
                } else {
                    mprView2?.viewExport = 0
                }
            }
        }

        mprView1?.needsDisplay = true
        mprView2?.needsDisplay = true
        mprView3?.needsDisplay = true

        self.dcmBatchNumberOfFrames = 1 &+ _dcmTo &+ _dcmFrom
    }

    /// -setDcmInterval:
    private func setDcmIntervalValue(_ f: Float) {
        _dcmInterval = f

        if previousDcmInterval != 0 {
            self.dcmTo = mprInt32(Double(roundf((Float(_dcmTo) * previousDcmInterval) / _dcmInterval)))
            self.dcmFrom = mprInt32(Double(roundf((Float(_dcmFrom) * previousDcmInterval) / _dcmInterval)))
        }

        previousDcmInterval = f

        self.displayFromToSlices()
    }

    @objc(sendMail:)
    private dynamic func sendMail(_ sender: Any!) {
        let im = self.selectedView()?.nsimage(false)

        self.sendMailImage(im)
    }

    @objc(exportJPEG:)
    private dynamic func exportJPEG(_ sender: Any!) {
        let panel = NSSavePanel()

        panel.canSelectHiddenExtension = true
        panel.allowedContentTypes = [UTType(filenameExtension: "jpg")!]
        panel.nameFieldStringValue = NSLocalizedString("MPR Image", comment: "")
        if !["jpg", "jpeg"].contains((panel.nameFieldStringValue as NSString).pathExtension.lowercased()) {
            panel.nameFieldStringValue += ".jpg"
        }

        panel.begin { result in
            if result != .OK {
                return
            }

            guard let url = panel.url else { return }
            PictureFileExport.save(self.selectedView()?.nsimage(false), as: .jpeg, to: url,
                                   opensFile: self.preferenceStore[ReconstructionPreferences.opensViewer])
        }
    }

    @objc(export2iPhoto:)
    private dynamic func export2iPhoto(_ sender: Any!) {
        let representations = self.selectedView()?.nsimage(false)?.representations
        let bitmapData = NSBitmapImageRep.representationOfImageReps(in: representations ?? [], using: .jpeg, properties: [.compressionFactor: NSDecimalNumber(value: Float(0.9))])
        Photos().importShowingFailure(jpeg: bitmapData, temporaryDirectory: browserWindowGraph?.database?.tempDirPath())
    }

    @objc(exportTIFF:)
    private dynamic func exportTIFF(_ sender: Any!) {
        let panel = NSSavePanel()

        panel.canSelectHiddenExtension = true
        panel.allowedContentTypes = [UTType(filenameExtension: "tif")!]
        panel.nameFieldStringValue = "3D MPR Image"
        if !["tif", "tiff"].contains((panel.nameFieldStringValue as NSString).pathExtension.lowercased()) {
            panel.nameFieldStringValue += ".tif"
        }

        panel.begin { result in
            if result != .OK {
                return
            }

            guard let url = panel.url else { return }
            PictureFileExport.save(self.selectedView()?.nsimage(false), as: .tiff, to: url,
                                   opensFile: self.preferenceStore[ReconstructionPreferences.opensViewer])
        }
    }

    // MARK: - NSWindow Notifications action

    public override dynamic func viewer() -> ViewerController! {
        return viewer2D
    }

    public override dynamic func windowWillClose(_ notification: Notification) {
        if (notification.object as AnyObject?) === self.window {
            self.window?.acceptsMouseMovedEvents = false
            // The Shading panel leaves the screen with its window: left open, it outlived this controller.
            CompanionPanels.takeOffScreen(shadingPanel)

            self.saveRememberedPlanes()

            self.horos_windowWillClose = true
            windowWillCloseOfOlderSDK = true

            self.preferenceStore.set(self.displayMousePosition, for: ReconstructionPreferences.mprDisplaysMousePosition)

            // Every request, whatever it was made with: a scroll asks for the full resolution with its plane, and that one, left pending, kept this controller alive after its window and its viewer.
            NSObject.cancelPreviousPerformRequests(withTarget: self)

            NotificationCenter.default.removeObserver(self)
            PatientCrosshairController.shared.clear(owner: self)

            NotificationCenter.default.post(name: NSNotification.Name.OsirixWindow3dClose, object: self, userInfo: nil)

            movieTimer?.invalidate()
            movieTimer = nil

            hiddenVRController?.close()
            if let controller = hiddenVRController {
                Unmanaged.passUnretained(controller).release()
            }
            hiddenVRController = nil
            hiddenVRView = nil
            // The window can outlive this controller and still draw its planes: they let go of both now.
            for view in [mprView1, mprView2, mprView3] { view?.detachFromWindowController() }
            horosMPRDropReslicers()
            // Once closed, the window no longer holds the viewer to its series, which it may free while this controller lives.
            forgetViewerSeries()
            forgetFusedSeries()
            heldSourceSeries = nil
            PreviousSeriesHold.release(for: self)

            ob?.content = nil // To allow the dealloc of MPRController ! otherwise memory leak

            // [self autorelease]: the reference the code that made it kept.
            _ = Unmanaged.passUnretained(self).autorelease()
        }
    }

    // MARK: - Shadings

    @IBAction @objc(switchShading:)
    private dynamic func switchShading(_ sender: Any!) {
        hiddenVRView?.switchShading(sender)
        horosRedrawShading()
    }

    @IBAction public override dynamic func applyShading(_ sender: Any!) {
        let dict = (shadingsPresetsController?.selectedObjects as NSArray?)?.lastObject as AnyObject?

        var ambient: Float, diffuse: Float, specular: Float, specularpower: Float

        ambient = (dict?.value(forKey: "ambient") as AnyObject?)?.floatValue ?? 0
        diffuse = (dict?.value(forKey: "diffuse") as AnyObject?)?.floatValue ?? 0
        specular = (dict?.value(forKey: "specular") as AnyObject?)?.floatValue ?? 0
        specularpower = (dict?.value(forKey: "specularPower") as AnyObject?)?.floatValue ?? 0

        var sambient: Float = 0, sdiffuse: Float = 0, sspecular: Float = 0, sspecularpower: Float = 0
        hiddenVRView?.getShadingValues(&sambient, &sdiffuse, &sspecular, &sspecularpower)

        if sambient != ambient || sdiffuse != diffuse || sspecular != specular || sspecularpower != specularpower {
            hiddenVRView?.setShadingValues(ambient, diffuse, specular, specularpower)
            horosShowShadingValues()
            horosRedrawShading()
        }
    }

    /// The shading values the hidden view renders with, beside the Shading
    /// check box in the text of the VR window (ShadingValuesText.localized).
    private func horosShowShadingValues() {
        var ambient: Float = 0, diffuse: Float = 0, specular: Float = 0, specularpower: Float = 0
        hiddenVRView?.getShadingValues(&ambient, &diffuse, &specular, &specularpower)
        shadingValues?.stringValue = ShadingValuesText.localized(.init(ambient: ambient, diffuse: diffuse, specular: specular, specularPower: specularpower))
    }

    /// The three views drawn again with the hidden view's new shading.
    private func horosRedrawShading() {
        for view in [mprView1, mprView2, mprView3] {
            view?.restoreCamera()
            view?.camera?.forceUpdate = true
            view?.updateViewMPR()
        }
    }

    @objc(findShadingPreset:)
    public dynamic func findShadingPreset(_ sender: Any!) {
        var ambient: Float = 0, diffuse: Float = 0, specular: Float = 0, specularpower: Float = 0

        hiddenVRView?.getShadingValues(&ambient, &diffuse, &specular, &specularpower)

        let shadings = shadingsPresetsController?.arrangedObjects as? NSArray
        var i = 0
        while i < (shadings?.count ?? 0) {
            let dict = shadings?.object(at: i) as AnyObject?
            if ambient == (dict?.value(forKey: "ambient") as AnyObject?)?.floatValue ?? 0
                && diffuse == (dict?.value(forKey: "diffuse") as AnyObject?)?.floatValue ?? 0
                && specular == (dict?.value(forKey: "specular") as AnyObject?)?.floatValue ?? 0
                && specularpower == (dict?.value(forKey: "specularPower") as AnyObject?)?.floatValue ?? 0 {
                shadingsPresetsController?.setSelectedObjects([dict as Any])
                break
            }
            i += 1
        }
    }

    @IBAction @objc(editShadingValues:)
    public dynamic func editShadingValues(_ sender: Any!) {
        shadingPanel?.makeKeyAndOrderFront(self)
        self.findShadingPreset(self)
    }

    // MARK: - Toolbar

    /// The former #ifdef EXPORTTOOLBARITEM block, compiled out, is not translated.
    @objc(setupToolbar)
    public dynamic func setupToolbar() {
        toolbar = NSToolbar(identifier: "3DMPR Toolbar Identifier")

        toolbar?.allowsUserCustomization = true
        toolbar?.autosavesConfiguration = true

        toolbar?.delegate = self

        // The three lines of the Shading item (Ambient, Diffuse, Specular)
        // do not fit in the title bar: the toolbar keeps a row of its own,
        // as the VR's does.
        self.window?.toolbarStyle = .expanded

        self.window?.toolbar = toolbar
        self.window?.showsToolbarButton = false
        self.window?.toolbar?.isVisible = true
        ToolbarPolicy.adopt(toolbar: toolbar, in: self.window)
        // A toolbar saved before the player was a default item gets it once; removed afterwards, it stays removed.
        if let toolbar {
            ViewAngleControl.reveal(item: "tbMovie", in: toolbar, after: "tbThickSlab",
                                    shownKey: ReconstructionPreferences.mprToolbarMovieInserted, in: self.preferenceStore)
        }
    }

    @IBAction @objc(customizeViewerToolBar:)
    private dynamic func customizeViewerToolBar(_ sender: Any!) {
        toolbar?.runCustomizationPalette(sender)
    }

    public dynamic func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdent: NSToolbarItem.Identifier, willBeInsertedIntoToolbar willBeInserted: Bool) -> NSToolbarItem? {
        if let spaceItem = ToolbarPolicy.spaceItem(for: itemIdent.rawValue) {
            return spaceItem
        }

        var toolbarItem: NSToolbarItem? = NSToolbarItem(itemIdentifier: itemIdent)

        func viewItem(_ label: String, _ view: NSView?) {
            toolbarItem?.label = NSLocalizedString(label, comment: "")
            toolbarItem?.paletteLabel = NSLocalizedString(label, comment: "")

            toolbarItem?.view = view
            let size = ToolbarPolicy.designedSize(of: view)
            ToolbarPolicy.constrainView(of: toolbarItem, minimum: size, maximum: size)
        }

        if itemIdent.rawValue == "tbLOD" {
            viewItem("LOD", tbLOD)
        } else if itemIdent.rawValue == "Reset.pdf" {
            toolbarItem?.label = NSLocalizedString("Reset", comment: "")
            toolbarItem?.paletteLabel = NSLocalizedString("Reset", comment: "")
            toolbarItem?.image = NSImage(named: "Reset.pdf")
            toolbarItem?.target = self
            toolbarItem?.action = #selector(resetMPRPlanes(_:))
        } else if itemIdent.rawValue == "Export.icns" {
            toolbarItem?.label = NSLocalizedString("DICOM", comment: "")
            toolbarItem?.paletteLabel = NSLocalizedString("DICOM", comment: "")
            toolbarItem?.toolTip = NSLocalizedString("Export this image in a DICOM file", comment: "")
            toolbarItem?.image = NSImage(named: "Export.icns")
            toolbarItem?.target = self
            toolbarItem?.action = #selector(exportDICOMFile(_:))
        } else if itemIdent.rawValue == "BestRendering.pdf" {
            toolbarItem?.label = NSLocalizedString("Best", comment: "")
            toolbarItem?.paletteLabel = NSLocalizedString("Best", comment: "")
            // Black artwork: keep it visible on a dark toolbar and palette.
            toolbarItem?.image = ToolbarImage.appearanceAdaptive(named: "BestRendering.pdf")
            toolbarItem?.target = self
            toolbarItem?.action = #selector(bestRendering(_:))
        } else if itemIdent.rawValue == "QTExport.pdf" {
            toolbarItem?.label = NSLocalizedString("Movie Export", comment: "")
            toolbarItem?.paletteLabel = NSLocalizedString("Movie Export", comment: "")
            toolbarItem?.image = NSImage(named: "QTExport.pdf")
            toolbarItem?.target = self
            toolbarItem?.action = #selector(exportQuicktime(_:))
        } else if itemIdent.rawValue == "tbBlending" {
            viewItem("Fusion", tbBlending)
        } else if itemIdent.rawValue == "tbThickSlab" {
            viewItem("Thick Slab", tbThickSlab)
        } else if itemIdent.rawValue == "tbWLWW" {
            viewItem("WL & WW", tbWLWW)
        } else if itemIdent.rawValue == "tbTools" {
            viewItem("Tools", tbTools)
        } else if itemIdent.rawValue == "tbMovie" {
            viewItem("4D Player", tbMovie)
            if willBeInserted { showPlayerItem(toolbarItem) }
        } else if itemIdent.rawValue == "tbShading" {
            let widest = ShadingValuesText.localized(.init(ambient: 0.44, diffuse: 0.44, specular: 0.44, specularPower: 44.44))
            MPRShadingItemLayout.fill(toolbarItem, view: tbShading, check: shadingCheck, values: shadingValues, widestText: widest)
        } else if itemIdent.rawValue == "AxisColors" {
            // Fixed at its designed size: with a free maximum the item took
            // every spare point of a wide bar.
            viewItem("Axis Colors", tbAxisColors)
        } else if itemIdent.rawValue == "ViewsPosition" && tbViewsPosition != nil {
            viewItem("Views", tbViewsPosition)
        } else if itemIdent.rawValue == "AxisShowHide" {
            toolbarItem?.paletteLabel = NSLocalizedString("Axis", comment: "")

            toolbarItem?.label = NSLocalizedString("Axis", comment: "")
            if !(self.selectedView()?.displayCrossLines ?? false) {
                toolbarItem?.image = NSImage(named: "MPRAxisHide")
            } else {
                toolbarItem?.image = NSImage(named: "MPRAxisShow")
            }

            toolbarItem?.target = self
            toolbarItem?.action = #selector(toogleAxisVisibility(_:))
        } else if itemIdent.rawValue == "MousePositionShowHide" {
            toolbarItem?.paletteLabel = NSLocalizedString("Mouse Position", comment: "")

            toolbarItem?.label = NSLocalizedString("Mouse Position", comment: "")
            if !self.displayMousePosition {
                toolbarItem?.image = NSImage(named: "MPRMousePositionHide")
            } else {
                toolbarItem?.image = NSImage(named: "MPRMousePositionShow")
            }

            toolbarItem?.target = self
            toolbarItem?.action = #selector(toogleMousePositionVisibility(_:))
        } else if itemIdent.rawValue == "syncZoomLevel" {
            viewItem("Sync Zoom", tbSyncZoomLevel)
        } else if itemIdent.rawValue == MPRController.syncItemIdentifier {
            // As the 2D viewer's Sync item, whose state it shares.
            toolbarItem?.label = NSLocalizedString("Sync", comment: "")
            toolbarItem?.paletteLabel = NSLocalizedString("Sync", comment: "")
            toolbarItem?.toolTip = NSLocalizedString("Syncronize slice position", comment: "")
            toolbarItem?.image = NSImage.toolbarImageNamed(self.isSyncOn ? "SyncLock.pdf" : "Sync.pdf")
            toolbarItem?.target = self
            toolbarItem?.action = #selector(toggleSync(_:))
        } else if itemIdent.rawValue == MPRController.seriesPopupItemIdentifier {
            // As the 2D viewer's Series Selection item.
            toolbarItem?.label = NSLocalizedString("Series", comment: "")
            toolbarItem?.paletteLabel = NSLocalizedString("Series Selection", comment: "")
            toolbarItem?.toolTip = NSLocalizedString("Series Selection", comment: "")
            let view = self.makeSeriesPopupView()
            toolbarItem?.view = view
            let size = ToolbarPolicy.designedSize(of: view)
            ToolbarPolicy.constrainView(of: toolbarItem, minimum: size, maximum: size)
        } else {
            toolbarItem = nil
        }

        for (_, plugin) in (PluginManager.plugins() as NSDictionary?) ?? NSDictionary() {
            if (plugin as AnyObject).responds(to: #selector(HorosPluginFilterMessages.toolbarItem(forItemIdentifier:forViewer:))) {
                let item = (plugin as AnyObject).toolbarItem?(forItemIdentifier: itemIdent.rawValue, forViewer: self) ?? nil

                if let item = item {
                    toolbarItem = item
                }
            }
        }

        // Plugins supply their own items, so prepare after they had their turn.
        if toolbarItem != nil {
            ToolbarPolicy.prepare(toolbarItem)
        }

        return toolbarItem
    }

    public dynamic func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return [NSToolbarItem.Identifier("tbTools"), NSToolbarItem.Identifier("tbWLWW"), NSToolbarItem.Identifier("tbThickSlab"), NSToolbarItem.Identifier("tbMovie"), NSToolbarItem.Identifier("tbShading"), .flexibleSpace, NSToolbarItem.Identifier("ViewsPosition"), NSToolbarItem.Identifier("Reset.pdf"), NSToolbarItem.Identifier("Export.icns"), NSToolbarItem.Identifier("BestRendering.pdf"), NSToolbarItem.Identifier("QTExport.pdf"), NSToolbarItem.Identifier("AxisShowHide"), NSToolbarItem.Identifier("MousePositionShowHide"), NSToolbarItem.Identifier("syncZoomLevel")]
    }

    public dynamic func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let array = NSMutableArray(array: [NSToolbarItem.Identifier.flexibleSpace.rawValue,
                                           ToolbarPolicy.spaceItemIdentifier,
                                           "tbTools", "tbWLWW", "tbLOD", "tbThickSlab", "tbBlending", "tbShading", "tbMovie", "Reset.pdf", "Export.icns", "BestRendering.pdf", "QTExport.pdf", "AxisColors", "AxisShowHide", "MousePositionShowHide", "syncZoomLevel", "ViewsPosition",
                                           MPRController.seriesPopupItemIdentifier, MPRController.syncItemIdentifier])
        for (_, plugin) in (PluginManager.plugins() as NSDictionary?) ?? NSDictionary() {
            if (plugin as AnyObject).responds(to: #selector(HorosPluginFilterMessages.toolbarAllowedIdentifiers(forViewer:))) {
                array.addObjects(from: ((plugin as AnyObject).toolbarAllowedIdentifiers?(forViewer: self) ?? nil) ?? [])
            }
        }

        return array.compactMap { ($0 as? String).map { NSToolbarItem.Identifier($0) } }
    }

    /// The 4D Player is on the bar of a series of several phases only.
    private func showPlayerItem(_ item: NSToolbarItem?) {
        item?.isHidden = !getMovieDataAvailable()
    }

    @objc(updateToolbarItems)
    public dynamic func updateToolbarItems() {
        let toolbarItems = toolbar?.items ?? []
        for item in toolbarItems {
            if item.itemIdentifier.rawValue == "AxisShowHide" {
                if !(self.selectedView()?.displayCrossLines ?? false) {
                    item.image = NSImage(named: "MPRAxisHide")
                } else {
                    item.image = NSImage(named: "MPRAxisShow")
                }
            } else if item.itemIdentifier.rawValue == "MousePositionShowHide" {
                if !self.displayMousePosition {
                    item.image = NSImage(named: "MPRMousePositionHide")
                } else {
                    item.image = NSImage(named: "MPRMousePositionShow")
                }
            } else if item.itemIdentifier.rawValue == MPRController.syncItemIdentifier {
                item.image = NSImage.toolbarImageNamed(self.isSyncOn ? "SyncLock.pdf" : "Sync.pdf")
                ToolbarImage.normalize(for: item)
            }
        }
    }

    // MARK: - Axis / Mouse Position : Show / Hide

    @objc(toogleAxisVisibility:)
    public dynamic func toogleAxisVisibility(_ sender: Any!) {
        if (NSApplication.shared.currentEvent?.modifierFlags ?? []).contains(.shift) {
            if mprView1 !== self.selectedView() { mprView1?.displayCrossLines = !(mprView1?.displayCrossLines ?? false) }
            if mprView2 !== self.selectedView() { mprView2?.displayCrossLines = !(mprView2?.displayCrossLines ?? false) }
            if mprView3 !== self.selectedView() { mprView3?.displayCrossLines = !(mprView3?.displayCrossLines ?? false) }
        } else {
            self.selectedView()?.displayCrossLines = !(self.selectedView()?.displayCrossLines ?? false)
        }

        mprView1?.needsDisplay = true
        mprView2?.needsDisplay = true
        mprView3?.needsDisplay = true

        self.updateToolbarItems()
    }

    @objc(toogleMousePositionVisibility:)
    private dynamic func toogleMousePositionVisibility(_ sender: Any!) {
        self.displayMousePosition = !self.displayMousePosition

        if self.displayMousePosition && !(self.selectedView()?.displayCrossLines ?? false) {
            self.selectedView()?.displayCrossLines = true
        }

        mprView1?.needsDisplay = true
        mprView2?.needsDisplay = true
        mprView3?.needsDisplay = true

        self.updateToolbarItems()
    }

    // MARK: - Blending

    @objc(changeWLWW:)
    private dynamic func changeWLWW(_ note: Notification!) {
        let otherPix = note?.object as? DCMPix

        if (fusedViewer2D?.pixList() as NSArray?)?.contains(otherPix as Any) ?? false {
            var iwl: Float, iww: Float

            iww = fusedViewer2D?.imageView()?.curWW ?? 0
            iwl = fusedViewer2D?.imageView()?.curWL ?? 0

            if iww != (blendedMprView1?.curWW ?? 0) || iwl != (blendedMprView1?.curWL ?? 0) {
                if _clippingRangeMode == 0 {
                    blendedMprView1?.setWLWW(128, 256)
                    blendedMprView2?.setWLWW(128, 256)
                    blendedMprView3?.setWLWW(128, 256)

                    mprView1?.vrView?.setBlendingWLWW(iwl, iww)

                    mprView1?.restoreCamera()
                    mprView1?.camera?.forceUpdate = true
                    mprView1?.updateViewMPR()

                    mprView2?.restoreCamera()
                    mprView2?.camera?.forceUpdate = true
                    mprView2?.updateViewMPR()

                    mprView3?.restoreCamera()
                    mprView3?.camera?.forceUpdate = true
                    mprView3?.updateViewMPR()
                } else {
                    blendedMprView1?.setWLWW(iwl, iww)
                    blendedMprView2?.setWLWW(iwl, iww)
                    blendedMprView3?.setWLWW(iwl, iww)
                }

                mprView1?.updateImage()
                mprView2?.updateImage()
                mprView3?.updateImage()
            }
        }
    }

    /// -setBlendingPercentage:
    private func setBlendingPercentageValue(_ f: Float) {
        var f = f
        _blendingPercentage = f

        f -= 50.0
        f /= 50.0
        f *= 256.0

        mprView1?.setBlendingFactor(f)
        mprView2?.setBlendingFactor(f)
        mprView3?.setBlendingFactor(f)
    }

    // MARK: - 4D Data

    @objc(getMovieDataAvailable)
    public dynamic func getMovieDataAvailable() -> Bool {
        if self.maxMovieIndex > 0 { return true }
        else { return false }
    }

    /// The volume arrives as an NSData, so that the buffer the viewer holds is
    /// the one kept and handed on, never a copy.
    @objc(addMoviePixList::)
    public dynamic func addMoviePixList(_ pix: NSMutableArray!, _ vData: NSData!) {
        let next = Int(_maxMovieIndex) + 1
        if FourDSeriesGuard.canStoreTime(at: next, capacity: Int(MAX4D)) == false {
            HorosAlertPanel.run(title: NSLocalizedString("MPR", comment: ""),
                                message: FourDSeriesGuard.capacityReason(at: next, capacity: Int(MAX4D)) ?? "(null)",
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
            return
        }
        let slices = FourDSeriesGuard.reasonForInconsistentSlices(pix, atTime: next)
        if let slices = slices {
            HorosAlertPanel.run(title: NSLocalizedString("MPR", comment: ""), message: slices,
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
            return
        }
        let reference = FourDSeriesGuard.geometry(fromPixList: pixListStorage[0].object, volume: volumeDataStorage[0].object)
        let candidate = FourDSeriesGuard.geometry(fromPixList: pix, volume: vData)
        let reason = FourDSeriesGuard.reconstructionRefusal(comparing: candidate, to: reference, at: next)
        if let reason = reason {
            HorosAlertPanel.run(title: NSLocalizedString("MPR", comment: ""), message: reason,
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
            return
        }
        self.maxMovieIndex += 1

        pixListStorage[Int(_maxMovieIndex)].object = pix
        volumeDataStorage[Int(_maxMovieIndex)].object = vData

        self.movieRate = 20
        moviePosSlider?.numberOfTickMarks = Int(_maxMovieIndex + 1)

        hiddenVRController?.addMoviePixList(pix, vData)

        if _clippingRangeMode == 1 || _clippingRangeMode == 3 || _clippingRangeMode == 2 {
            mprView1?.vrView?.prepareFullDepthCapture()
        } else {
            mprView1?.vrView?.restoreFullDepthCapture()
        }

        self.willChangeValue(forKey: "movieDataAvailable")
        self.didChangeValue(forKey: "movieDataAvailable")
        showPlayerItem(toolbar?.items.first { $0.itemIdentifier.rawValue == "tbMovie" })
    }

    /// -setCurMovieIndex:
    private func setCurMovieIndexValue(_ m: Int32) {
        var m = m
        let previousMovieIndex = _curMovieIndex
        let count = Int(_maxMovieIndex) + 1
        m = Int32(truncatingIfNeeded: FourDSeriesGuard.wrappedIndex(Int(m), count: count))
        if pixListStorage[Int(m)].object == nil || pixListStorage[Int(m)].object?.count == 0 {
            return
        }
        _curMovieIndex = m

        let first = pixListStorage[Int(_curMovieIndex)].object?.object(at: 0) as? DCMPix
        mprView1?.pix?.takeAnnotations(from: first, placed: false)
        mprView2?.pix?.takeAnnotations(from: first, placed: false)
        mprView3?.pix?.takeAnnotations(from: first, placed: false)
        for plane in [mprView1, mprView2, mprView3] { plane?.pix?.takeValueUnit(from: first) }
        mprView1?.pix?.annotationsDBFields = first?.annotationsDBFields
        mprView2?.pix?.annotationsDBFields = first?.annotationsDBFields
        mprView3?.pix?.annotationsDBFields = first?.annotationsDBFields

        mprView1?.camera?.movieIndexIn4D = Int(m)
        mprView2?.camera?.movieIndexIn4D = Int(m)
        mprView3?.camera?.movieIndexIn4D = Int(m)

        fusedViewer2D?.setMovieIndex(Int16(truncatingIfNeeded: _curMovieIndex))

        hiddenVRController?.setMovieFrame(Int(m))

        if _clippingRangeMode == 1 || _clippingRangeMode == 3 || _clippingRangeMode == 2 {
            mprView1?.vrView?.prepareFullDepthCapture()
        } else {
            mprView1?.vrView?.restoreFullDepthCapture()
        }

        // Before the window is shown there is no plane to draw again: its
        // opening makes them, of this phase, which the 2D viewer shows.
        if isInitializing { return }

        self.updateViewsAccordingToFrame(nil)

        if ROITemporalStatistics.cachedValuesRemainValid(previousTimeIndex: Int(previousMovieIndex),
                                                         currentTimeIndex: Int(m),
                                                         geometryUnchanged: true) == false {
            let views: [MPRDCMView?] = [mprView1, mprView2, mprView3]
            for v in 0 ..< 3 {
                for case let r as ROI in views[v]?.curRoiList ?? NSMutableArray() {
                    r.recompute()
                }
            }
        }

        self.setTool(toolsMatrix)

        mprView1?.mouseMoved(with: NSApplication.shared.currentEvent)
        mprView2?.mouseMoved(with: NSApplication.shared.currentEvent)
        mprView3?.mouseMoved(with: NSApplication.shared.currentEvent)

        viewer2D?.setMovieIndex(Int16(truncatingIfNeeded: m))
    }

    @objc(performMovieAnimation:)
    private dynamic func performMovieAnimation(_ sender: Any!) {
        guard let timer = sender as? Timer, timer === movieTimer, timer.isValid else { return }
        lastMovieTime = ProcessInfo.processInfo.systemUptime
        let val = Int16(truncatingIfNeeded: FourDSeriesGuard.nextIndex(Int(self.curMovieIndex), count: Int(self.maxMovieIndex) + 1))

        self.curMovieIndex = Int32(val)
    }

    @objc(playStopButtonString)
    private dynamic func playStopButtonString() -> String {
        if movieTimer != nil {
            return NSLocalizedString("Stop", comment: "")
        } else {
            return NSLocalizedString("Play", comment: "")
        }
    }

    @IBAction @objc(moviePlayStop:)
    public dynamic func moviePlayStop(_ sender: Any!) {
        if let timer = movieTimer {
            timer.invalidate()
            movieTimer = nil
        } else {
            movieTimer = CinePlayback.playbackTimer(rate: self.movieRate, target: self,
                                                     selector: #selector(performMovieAnimation(_:)))
            lastMovieTime = ProcessInfo.processInfo.systemUptime
        }

        self.willChangeValue(forKey: "playStopButtonString")
        self.didChangeValue(forKey: "playStopButtonString")
    }
}

// MARK: - Sync

extension MPRController {
    /// The identifier of the 2D viewer's and the orthogonal MPR's item.
    static let syncItemIdentifier = "Sync"

    /// The synchronization of the 2D viewers, which the item turns on and off
    /// as their own Sync item does: the series of other studies
    /// (SYNCSERIES) or the slice position (the synchronization mode).
    fileprivate var isSyncOn: Bool {
        if ViewerController.horos_syncButtonBehaviorIsBetweenStudies() {
            return ViewerController.horos_SYNCSERIES() && viewer2D?.imageView()?.syncSeriesIndex != -1
        }
        return DCMView.syncro() != Int16(syncroOFF)
    }

    @objc(toggleSync:)
    fileprivate dynamic func toggleSync(_ sender: Any?) {
        // The 2D Sync item's action, so every viewer shares the state.
        viewer2D?.syncSeries(self)
        self.syncStateChanged(nil)
        if self.isSyncOn {
            lastSyncCenter = nil
            self.publishSyncPosition()
        }
    }

    @objc(syncStateChanged:)
    fileprivate dynamic func syncStateChanged(_ note: Notification?) {
        if self.horos_windowWillClose { return }
        self.updateToolbarItems()
        if !self.isSyncOn {
            lastSyncCenter = nil
            PatientCrosshairController.shared.clear(owner: self)
        }
    }

    /// The plane of the resliced image of a view, in patient coordinates.
    private func plane(of pix: DCMPix?) -> MPRPositionSync.Plane? {
        guard let pix else { return nil }
        var o = [Float](repeating: 0, count: 9)
        pix.orientation(&o)
        return MPRPositionSync.Plane(origin: SIMD3(Double(pix.originX), Double(pix.originY), Double(pix.originZ)),
                                     normal: SIMD3(Double(o[6]), Double(o[7]), Double(o[8])))
    }

    /// The centre of the cross: where the planes of the three views meet.
    func crossCenter() -> SIMD3<Double>? {
        let planes = [mprView1, mprView2, mprView3].compactMap { self.plane(of: $0?.pix) }
        return MPRPositionSync.intersection(planes)
    }

    /// The key MPR cross sends each 2D viewer to its nearest slice via the shared patient crosshair.
    func publishSyncPosition() {
        guard self.isSyncOn, !followingSync, !isInitializing, !self.horos_windowWillClose,
              self.window?.isKeyWindow ?? false, let viewer = viewer2D,
              let center = self.crossCenter() else { return }
        if let last = lastSyncCenter, simd_distance(last, center) < 0.01 { return }
        lastSyncCenter = center
        let point = [Float(center.x), Float(center.y), Float(center.z)]
        PatientCrosshairController.shared.publish(point, viewer: viewer, owner: self)
    }

    /// Shift all cameras equally to preserve plane orientation. VR units are patient mm times the view factor.
    func moveCross(to target: SIMD3<Double>, halfSlice: Double, publish: Bool = false) {
        guard let center = self.crossCenter(),
              MPRPositionSync.shouldFollow(from: center, to: target, halfSlice: halfSlice),
              let factor = hiddenVRView?.factor(), factor > 0 else { return }
        let shift = (target - center) * Double(factor)
        let views = [mprView1, mprView2, mprView3].compactMap { $0 }

        followingSync = true
        defer { followingSync = false }

        for view in views {
            guard let camera = view.camera, let position = camera.position, let focal = camera.focalPoint else { continue }
            camera.position = Point3D.point(withX: Float(Double(position.x) + shift.x),
                                            y: Float(Double(position.y) + shift.y),
                                            z: Float(Double(position.z) + shift.z))
            camera.focalPoint = Point3D.point(withX: Float(Double(focal.x) + shift.x),
                                              y: Float(Double(focal.y) + shift.y),
                                              z: Float(Double(focal.z) + shift.z))
            camera.forceUpdate = true
        }
        for view in views {
            view.restoreCamera()
            view.updateViewMPR(false)
        }
        lastSyncCenter = publish ? nil : self.crossCenter()
        // A crosshair this MPR published earlier no longer marks its cross.
        PatientCrosshairController.shared.clear(owner: self)
    }

    /// Use the same world as 2D reference lines and crosshairs, including registered viewers.
    private func sharesWorld(with viewer: ViewerController, pix: DCMPix) -> Bool {
        guard let own = viewer2D else { return false }
        if viewer === own || viewer.registeredViewer() === own || own.registeredViewer() === viewer { return true }
        let frame = own.imageView()?.curDCM?.frameofReferenceUID
        return ViewerReferenceLines.sameThreeDWorld(
            destinationFrame: frame,
            sourceFrame: pix.frameofReferenceUID,
            destinationStudy: own.currentSeries()?.study?.studyInstanceUID,
            sourceStudy: viewer.currentSeries()?.study?.studyInstanceUID,
            useFrameOfReference: self.preferenceStore[ViewerPreferences.useFrameofReferenceUID])
    }

    /// A slice change in the key 2D viewer brings the cross onto that slice.
    @objc(sliceChangedIn2DViewer:)
    fileprivate dynamic func sliceChangedIn2DViewer(_ note: Notification?) {
        guard self.isSyncOn, !followingSync, !isInitializing, !self.horos_windowWillClose,
              let view = note?.object as? DCMView, view.is2DViewer(), view.isKeyView,
              let viewer = view.windowController() as? ViewerController, !viewer.windowWillClose(),
              view.window?.isKeyWindow ?? false,
              let pix = view.curDCM, let plane = self.plane(of: pix),
              self.sharesWorld(with: viewer, pix: pix),
              let center = self.crossCenter() else { return }
        let halfSlice = max(abs(pix.sliceInterval), abs(pix.sliceThickness)) / 2.0
        self.moveCross(to: MPRPositionSync.projection(of: center, onto: plane), halfSlice: halfSlice)
    }

    /// The crosshair of a 2D or orthogonal MPR viewer brings the cross there.
    @objc(patientCrosshairChanged:)
    fileprivate dynamic func patientCrosshairChanged(_ note: Notification?) {
        let crosshair = PatientCrosshairController.shared
        guard self.isSyncOn, !followingSync, !isInitializing, !self.horos_windowWillClose,
              crosshair.sourceOwner !== self,
              ((note?.userInfo?["move"] as? NSNumber)?.boolValue ?? false),
              let viewer = viewer2D, let point = crosshair.point(forViewer: viewer) else { return }
        self.moveCross(to: SIMD3(point.x, point.y, point.z), halfSlice: 0)
    }

    /// Only follow a mask in the synchronised source viewer and phase.
    func followMaskLocation(_ patient: SIMD3<Double>) {
        guard isSyncOn, !followingSync, !isInitializing, !horos_windowWillClose else { return }
        moveCross(to: patient, halfSlice: 0)
    }
}

// MARK: - Series selection

extension MPRController: NSMenuDelegate {
    /// The identifier of the 2D viewer's item, so the palettes name it alike.
    static let seriesPopupItemIdentifier = "SeriesPopup"

    /// The view of the 2D viewer's SeriesSelection item: a pop-up that shows
    /// the thumbnail of the series in the MPR and lists the others.
    fileprivate func makeSeriesPopupView() -> NSView {
        if let view = seriesPopupView { return view }

        let view = NSView(frame: NSRect(x: 0, y: 0, width: 74, height: 49))
        let popup = NSPopUpButton(frame: NSRect(x: 4, y: 2, width: 62, height: 44), pullsDown: false)
        popup.bezelStyle = .regularSquare
        popup.imagePosition = .imageOnly
        popup.imageScaling = .scaleProportionallyDown
        popup.autoenablesItems = false
        popup.autoresizingMask = [.width, .height]
        popup.menu?.delegate = self
        view.addSubview(popup)

        seriesPopupView = view
        seriesPopup = popup
        self.rebuildSeriesMenu()
        return view
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === seriesPopup?.menu {
            self.rebuildSeriesMenu()
        }
    }

    /// The series the MPR shows: one per time point of a 4D MPR.
    private func displayedSeries() -> [DicomSeries] {
        if let heldSourceSeries { return heldSourceSeries }
        guard let viewer = viewer2D else { return [] }
        var result = [DicomSeries]()
        for index in 0..<max(Int(viewer.maxMovieIndex()), 1) {
            if let series = (viewer.fileList(index)?.firstObject as? DicomImage)?.series,
               !result.contains(series) {
                result.append(series)
            }
        }
        return result
    }

    /// The local studies of the patient, newest first, found as the 2D viewer's
    /// Series Selection finds them.
    private func patientStudies(of study: DicomStudy) -> [DicomStudy] {
        guard let database = browserWindowGraph?.database else { return [study] }
        let predicate = PatientStudyOrder.Patient(identifier: study.patientUID, name: study.name).studiesPredicate
        var studies = (database.objects(forEntity: database.studyEntity(), predicate: predicate) as? [DicomStudy]) ?? []
        if !studies.contains(study) { studies.append(study) }
        return studies.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    private func acceptsForMPR(_ series: DicomSeries) -> Bool {
        let images = (series.images as NSSet?)?.allObjects.compactMap { $0 as? DicomImage } ?? []
        return MPRSeriesSelection.accepts(images.map {
            MPRSeriesSelection.Slice(width: $0.storedWidth?.intValue,
                                     height: $0.storedHeight?.intValue,
                                     sliceLocation: $0.sliceLocation?.doubleValue)
        })
    }

    private func seriesThumbnail(_ series: DicomSeries) -> NSImage? {
        guard let data = series.thumbnail, let image = NSImage(data: data) else { return nil }
        return ToolbarImage.fitting(image, size: 35)
    }

    /// One header per study, with its series the MPR can open under it; the
    /// series in the MPR is checked and selected, so the pop-up shows it.
    fileprivate func rebuildSeriesMenu() {
        guard let popup = seriesPopup, let menu = popup.menu else { return }
        menu.removeAllItems()

        let displayed = self.displayedSeries()
        var selected: NSMenuItem?

        if let study = displayed.first?.study {
            for curStudy in self.patientStudies(of: study) {
                let series = ((curStudy.imageSeriesContainingPixels(true) as? [Any]) ?? [])
                    .compactMap { $0 as? DicomSeries }
                    .filter { displayed.contains($0) || self.acceptsForMPR($0) }
                if series.isEmpty { continue }

                if menu.numberOfItems > 0 { menu.addItem(.separator()) }

                var components = [String]()
                if let date = curStudy.date { components.append(UserDefaults.dateTimeFormatter().string(from: date)) }
                if let name = curStudy.studyName, !name.isEmpty { components.append(name) }
                if let modality = curStudy.modality, !modality.isEmpty { components.append(modality) }
                let header = NSMenuItem(title: components.joined(separator: " / "), action: nil, keyEquivalent: "")
                header.attributedTitle = NSAttributedString(string: header.title,
                                                            attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
                header.isEnabled = false
                menu.addItem(header)

                for curSeries in series {
                    let count = (curSeries.images as NSSet?)?.count ?? 0
                    let title = String(format: "%@ / %@ %@", curSeries.name ?? "",
                                       NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal),
                                       count == 1 ? "image" : "images")
                    let item = NSMenuItem(title: title, action: #selector(seriesPopupSelect(_:)), keyEquivalent: "")
                    item.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 14)])
                    item.target = self
                    item.representedObject = curSeries
                    item.image = self.seriesThumbnail(curSeries)
                    if displayed.contains(curSeries) {
                        item.state = .on
                        if selected == nil { selected = item }
                    }
                    menu.addItem(item)
                }
            }
        }

        if selected == nil { // Not in the database the browser shows: the MPR's own series only.
            let item = NSMenuItem(title: displayed.first?.name ?? NSLocalizedString("Unnamed", comment: ""), action: nil, keyEquivalent: "")
            item.image = displayed.first.flatMap { self.seriesThumbnail($0) }
            item.state = .on
            menu.insertItem(item, at: 0)
            selected = item
        }
        popup.select(selected)
    }

    /// Another series replaces this MPR in the same frame. The MPR is not
    /// rebuilt in place: its initializer ties the hidden VRController, the
    /// fusion views, the undo queues and the observers to the volume of the 2D
    /// viewer. The 2D viewer that shows the series (one already open, or a new
    /// one) opens its MPR through -mprViewer:, with every check and message of
    /// the 2D, in this window's frame; this window closes once the new one is
    /// up. Fusion, planes and ROIs of the former series are not carried over.
    @objc(seriesPopupSelect:)
    fileprivate dynamic func seriesPopupSelect(_ sender: Any?) {
        guard let series = (sender as? NSMenuItem)?.representedObject as? DicomSeries,
              !self.displayedSeries().contains(series) else {
            self.rebuildSeriesMenu()
            return
        }

        if self.horos_FullScreenOn {
            self.offFullScreen()
        }

        var source = ((ViewerController.getDisplayed2DViewers() as? [Any]) ?? [])
            .compactMap { $0 as? ViewerController }
            .first { !$0.windowWillClose() && $0.maxMovieIndex() == 1 && $0.currentSeries() == series }
        if source == nil {
            source = browserWindowGraph?.browser.loadSeries(series, nil, true, keyImagesOnly: false)
        }
        guard let source else {
            self.rebuildSeriesMenu()
            return
        }

        source.mprViewer(self)

        guard let replacement = PreferencesSource.process.processGraph.windowArranger.findViewer(nibName: "MPR", pixList: source.pixList(0)) as? MPRController,
              replacement !== self else {
            // The 2D viewer refused the series and said why; this MPR stays.
            self.rebuildSeriesMenu()
            return
        }
        self.window?.close()
    }
}

/// The VRView of a VRController, typed by the messages the MPR sends it:
/// VRView adopts HorosMPRVRViewMessages in VRView+CAPI.m, so a VRView that
/// did not would stop here rather than ignore every message.
private func messagesView(_ view: Any?) -> (NSView & HorosMPRVRViewMessages)? {
    view.map { $0 as! NSView & HorosMPRVRViewMessages }
}

/// A float converted to int as the arm64 code of the former C did (fcvtzs):
/// toward zero, saturated, NaN to 0; a Swift conversion traps instead.
func mprInt32(_ x: Double) -> Int32 {
    if x.isNaN { return 0 }
    if x >= 2147483647.0 { return Int32.max }
    if x <= -2147483648.0 { return Int32.min }
    return Int32(x)
}
