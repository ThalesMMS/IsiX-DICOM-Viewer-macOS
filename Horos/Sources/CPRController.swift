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
import IsiXImaging
import IsiXPreferences
import IsiXSegmentation
import IsiXVolumeRendering
import UniformTypeIdentifiers

/// The former static NSString *MPRPlaneObservationContext: the KVO context of
/// the "plane" observations, which only its address identified.
private let MPRPlaneObservationContext = IdentityToken()

// The file-level static of the former CPRController.m.
private let deg2rad: Float = Float(Double.pi / 180.0)

/// assert() of the Objective-C: checked in Debug only.
@inline(__always)
private func debugAssert(_ condition: @autoclosure () -> Bool) {
    #if DEBUG
    precondition(condition())
    #endif
}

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

/// [NSDictionary dictionaryWithObjectsAndKeys: f, @"file", nil]: empty for a
/// nil file, as the nil ended the list.
private func fileDictionary(_ f: String?) -> NSDictionary {
    if let f = f {
        return NSDictionary(object: f, forKey: "file" as NSString)
    }
    return NSDictionary()
}

/// [NSValue valueWithPointer: object], the identity of a delegate sender.
private func valueWithPointer(_ object: Any?) -> NSValue {
    if let object = object as AnyObject? {
        return NSValue(pointer: UnsafeRawPointer(Unmanaged.passUnretained(object).toOpaque()))
    }
    return NSValue(pointer: nil)
}

/// [object curvedPath], sent to an id (a CPR view of any kind).
private func curvedPathOf(_ object: Any?) -> CPRCurvedPath? {
    return (object as AnyObject?)?.perform(NSSelectorFromString("curvedPath"))?.takeUnretainedValue() as? CPRCurvedPath
}

/// [object setCurvedPath: path], sent to an id.
private func setCurvedPathOf(_ object: Any?, _ path: CPRCurvedPath?) {
    _ = (object as AnyObject?)?.perform(NSSelectorFromString("setCurvedPath:"), with: path)
}

/// [object displayInfo], sent to an id.
private func displayInfoOf(_ object: Any?) -> CPRDisplayInfo? {
    return (object as AnyObject?)?.perform(NSSelectorFromString("displayInfo"))?.takeUnretainedValue() as? CPRDisplayInfo
}

/// [object nsimage: NO], sent to an id: nil for nil, and an object that does
/// not respond raises as the message did.
private func nsimageOf(_ object: Any?) -> NSImage? {
    guard let object = object as? NSObject else { return nil }
    typealias NSImageIMP = @convention(c) (AnyObject, Selector, ObjCBool) -> Unmanaged<NSImage>?
    let selector = NSSelectorFromString("nsimage:")
    let imp = unsafeBitCast(object.method(for: selector), to: NSImageIMP.self)
    return imp(object, selector, false)?.takeUnretainedValue()
}

/// NSFilenamesPboardType, which Swift marks unavailable: the same type name.
private let filenamesPboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

/// The Curved MPR window: three CPRMPRDCMView planes resliced by a hidden
/// VRController, the curved reformation (CPRView) and three transverse views.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/CPRController.h> are those of the former class, the File's Owner of
/// CPR.xib. Its superclass, Window3DController, stays in Objective-C; the ivars
/// it reads of it go through Window3DController+SwiftIvars.h. The messages to
/// the hidden VRView go through HorosMPRVRViewMessages, which VRView adopts in
/// VRView+CAPI.m.
@objc(CPRController)
public final class CPRController: Window3DController, @MainActor CPRViewDelegate, NSToolbarDelegate, NSSplitViewDelegate {
    /// The preferences the window reads and writes: those of the process graph.
    let preferenceStore: any PreferenceStore = PreferencesSource.process.preferences

    // MARK: - Outlets

    // To avoid the Cocoa bindings memory leak bug...
    @IBOutlet private var ob: NSObjectController?

    // To be able to use Cocoa bindings with toolbar...
    @IBOutlet private var tbLOD: NSView?
    @IBOutlet private var tbThickSlab: NSView?
    @IBOutlet var thickSlabSlider: HorosMPRThickSlabSlider?
    @IBOutlet private var tbWLWW: NSView?
    @IBOutlet private(set) var tbTools: NSView?
    @IBOutlet private var tbMovie: NSView?
    @IBOutlet private var tbBlending: NSView?
    @IBOutlet private var tbSyncZoomLevel: NSView?
    @IBOutlet private var tbHighResolution: NSView?
    @IBOutlet private var tbInterpolationMode: NSView?

    @IBOutlet private var tbPathAssistant: NSView?
    @IBOutlet private var testView: NSView?

    @IBOutlet private(set) var toolsMatrix: NSMatrix?
    @IBOutlet private(set) var popupRoi: NSPopUpButton?

    @objc public private(set) dynamic var mprView1: CPRMPRDCMView!
    @objc public private(set) dynamic var mprView2: CPRMPRDCMView!
    @objc public private(set) dynamic var mprView3: CPRMPRDCMView!
    @objc public private(set) dynamic var cprView: CPRView!
    @objc public private(set) dynamic var topTransverseView: CPRTransverseView!
    @objc public private(set) dynamic var middleTransverseView: CPRTransverseView!
    @objc public private(set) dynamic var bottomTransverseView: CPRTransverseView!
    @objc public private(set) dynamic var horizontalSplit1: NSSplitView!
    @objc public private(set) dynamic var horizontalSplit2: NSSplitView!
    @objc public private(set) dynamic var verticalSplit: NSSplitView!
    @IBOutlet private var tbStraightenedCPRAngle: NSView?
    @IBOutlet private var tbCPRType: NSView?
    @IBOutlet private var tbViewsPosition: NSView?
    @IBOutlet private var tbCPRPathMode: NSView?

    @IBOutlet private var pathSimplificationSlider: NSSlider?

    @IBOutlet private var moviePosSlider: NSSlider?

    // Export Dcm & Quicktime
    @IBOutlet private var dcmWindow: NSWindow?
    @IBOutlet private var quicktimeWindow: NSWindow?
    @IBOutlet private var dcmSeriesView: NSView?

    @IBOutlet private var tbAxisColors: NSView?

    // MARK: - The former instance variables

    // Declared only by older copies of the headers of the former Horos and
    // OsiriX plugin SDK, and kept at the offsets the application exports for
    // them. Those headers gave the curved MPR window the shading of the 3D MPR
    // (its toolbar view, its panel, the list of its presets, its switch, its
    // text and whether it can be edited) and a number for the DICOM export;
    // the window has no shading, CPR.xib has none of the five objects, and the
    // export keeps no such number. They stay nil, NO and 0 unless a plugin
    // writes them, and the outlets are never released.
    unowned(unsafe) var tbShading: NSView?, shadingPanel: NSPanel?, shadingsPresetsController: ShadingArrayController?
    unowned(unsafe) var shadingCheck: NSButton?, shadingValues: NSTextField?
    var shadingEditable = false
    var dcmmN: Int32 = 0

    private(set) var toolbar: NSToolbar?

    private var _straightenedCPRAngle: Double = 0 // this is in degrees, the CPRView uses radians
    private var _cprType: CPRType = 0
    private var _viewsPosition: ViewsPosition = 0

    private(set) var cprVolumeData: CPRVolumeData?
    private(set) var _curvedPath: CPRCurvedPath?

    /// The Stenosis tool of the toolbar (StenosisTool), made with the toolbar.
    @objc public private(set) var stenosisTool: StenosisTool?
    @objc public private(set) lazy var pathLibrary = CurvedPathLibrary(controller: self)
    private(set) var _displayInfo: CPRDisplayInfo?
    private var baseNormal = N3Vector() // this value will depend on which view gets clicked first, it will be used as the basis for deciding what normal to use for what angle
    private var _curvedPathColor: NSColor?
    private(set) var _curvedPathCreationMode = false

    // Path Assistant and CurvedPath simplification
    private lazy var vesselTrace = CurvedMPRVesselTrace()
    /// Vessel Analysis: when the path assistant runs on its own; nil in the Curved MPR as it always opened.
    private var vesselAnalysis: VesselAnalysisTrigger?
    /// The path file of the series, taken as the window opens. A change of database lets go of the
    /// browser's before it closes the viewers: asked for at the close, there was no file to write to.
    private var seriesPathFile: String?
    private var centerline: NSMutableArray?
    private var nodeRemovalCost: NSMutableArray?
    private var delHistory: NSMutableArray?
    private var delNodes: NSMutableArray?

    // Blending
    private var blendedMprView1: DCMView?
    private var blendedMprView2: DCMView?
    private var blendedMprView3: DCMView?
    private var _blendingPercentage: Float = 0
    private var _blendingMode: Int32 = 0
    private var _blendingModeAvailable = false
    private var startingOpacityMenu: String?
    /// The window last given to the curved view and the sections: in volume rendering each image they make takes it from here.
    private var reformationWindow: (level: Float, width: Float)?
    /// The opacity table of the curved view and of the sections, nil for the linear one and in volume rendering.
    /// Each image they make is another, which takes it from here; the planes keep theirs.
    private(set) var reformationOpacityTable: Data? {
        didSet {
            cprView?.showOpacityTable(reformationOpacityTable)
            for section in [topTransverseView, middleTransverseView, bottomTransverseView] { section?.curDCM?.transferFunction = reformationOpacityTable }
        }
    }

    private var undoQueue: NSMutableArray?
    private var redoQueue: NSMutableArray?
    let roiDeletions = ReconstructionROIDeletions()
    private var pressInPlane: (cameras: Any?, pathEntry: AnyObject?)? // A press in a plane under way: see planePressBegan().
    private weak var queueTopAtPress: AnyObject? // The last undo entry as the press began: another one at its end is something new to undo.
    private var wheelRun: (plane: CPRMPRDCMView, entry: AnyObject?)? // The run of wheel steps under way and its undo entry: see planeWheelStep(in:).
    var pathSteps = UndoStepRun<CurvedPathAdjustment>() // The scroll or the drag of the slider that is changing the path.

    /// viewer2D and fusedViewer2D: assigned, not retained; each viewer clears its field as it is released (UnretainedViewers).
    private unowned(unsafe) var viewer2D: ViewerController? = nil
    private unowned(unsafe) var fusedViewer2D: ViewerController? = nil
    /// hiddenVRController: made and retained by the initializer, a reference
    /// its own -windowWillClose: balances, released by -windowWillClose:.
    private(set) unowned(unsafe) var hiddenVRController: VRController? = nil
    /// The planes are to be made again from changed voxels (volumeValuesChanged).
    final var planesAwaited = false
    /// hiddenVRView: assigned, the view of hiddenVRController.
    private unowned(unsafe) var hiddenVRView: (NSView & HorosMPRVRViewMessages)? = nil

    private var HR_PixList: NSMutableArray?
    private var HR_FileList: NSMutableArray?
    private var HR_Data: NSData?

    /// filesList, pixList and volumeData: assigned, not retained; the viewer
    /// that opened the CPR owns them.
    var filesListStorage = [Unretained<NSMutableArray>](repeating: Unretained(object: nil), count: Int(MAX4D))
    nonisolated(unsafe) var pixListStorage = IsiXViewerPixListStorage()
    unowned(unsafe) var _originalPix: DCMPix? = nil
    var volumeDataStorage = [Unretained<NSData>](repeating: Unretained(object: nil), count: Int(MAX4D))
    private var avoidReentry = false
    private var _highResolutionMode = false

    // 4D Data support
    private var lastMovieTime: TimeInterval = 0
    private var movieTimer: Timer?
    nonisolated(unsafe) private var _curMovieIndex: Int32 = 0
    private var _maxMovieIndex: Int32 = 0
    private var _movieRate: Float = 0

    private var _mousePosition: Point3D?
    private var _mouseViewID: Int32 = 0

    private var _displayMousePosition = false

    /// curExportView: assigned, one of the three views.
    private unowned(unsafe) var curExportView: CPRMPRDCMView? = nil
    private(set) var quicktimeExportMode = false
    private(set) var qtFileArray: NSMutableArray?

    private var _exportSeriesName: String?
    private var _exportImageFormat: CPRExportImageFormat = 0
    private var _exportSequenceType: CPRExportSequenceType = 0
    private var _exportSeriesType: CPRExportSeriesType = 0
    private var _exportRotationSpan: CPRExportRotationSpan = 0
    private var _exportReverseSliceOrder = false
    private var _exportNumberOfRotationFrames: Int = 0
    private var _exportSlabThickness: CGFloat = 0
    private var _exportSliceIntervalSameAsVolumeSliceInterval = false
    private var _exportSliceInterval: CGFloat = 0
    private var _exportTransverseSliceInterval: CGFloat = 0

    // Clipping Range
    private var _clippingRangeThickness: Float = 0
    private var _clippingRangeMode: Int32 = 0

    private var _wlwwMenuItems: NSArray?

    private var _LOD: Float = 0
    private(set) var _lowLOD = false

    private var _colorAxis1: NSColor?, _colorAxis2: NSColor?, _colorAxis3: NSColor?

    private var _delegateCurveViewDebuggingStorage: NSMutableArray?
    private var _delegateDisplayInfoDebuggingStorage: NSMutableArray?

    /// The selectedInterpolationMode ivar, which the @synchronized accessors
    /// read and write.
    private var selectedInterpolationModeIvar: CPRInterpolationMode = 0

    private var isInitializing = false

    private var _renderLifecycle: CPRRenderLifecycle?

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

    /// The ends of the slab in millimeters, the slider's ruler: the exact thin one and the thick one.
    /// dcmIntervalMin is the thin end with the slack of an interval field (ThickSlabSliderHost).
    var thickSlabThinEnd = 1.0 { didSet { refreshThickSlabSliderPosition() } }
    @objc public dynamic var dcmIntervalMin: Float = 0 { didSet { refreshThickSlabSliderPosition() } }
    @objc public dynamic var dcmIntervalMax: Float = 0 { didSet { refreshThickSlabSliderPosition() } }
    private lazy var slabScaleObserver = ThickSlabSliderScaleObserver(host: self)

    @objc public dynamic var blendingPercentage: Float {
        get { return _blendingPercentage }
        set { self.setBlendingPercentageValue(newValue) }
    }

    @objc public dynamic var clippingRangeMode: Int32 {
        get { return _clippingRangeMode }
        set { self.setClippingRangeModeValue(newValue) }
    }

    @objc public dynamic var mouseViewID: Int32 {
        get { return _mouseViewID }
        set { _mouseViewID = newValue }
    }

    @objc public dynamic var curMovieIndex: Int32 {
        get { return _curMovieIndex }
        set { self.setCurMovieIndexValue(newValue); titleFollows(time: Int(_curMovieIndex)) }
    }

    @objc public dynamic var maxMovieIndex: Int32 {
        get { return _maxMovieIndex }
        set { _maxMovieIndex = newValue }
    }

    /// -setBlendingMode:
    @objc public dynamic var blendingMode: Int32 {
        get { return _blendingMode }
        set {
            let m = newValue
            _blendingMode = m

            mprView1?.blendingMode = Int(m)
            mprView2?.blendingMode = Int(m)
            mprView3?.blendingMode = Int(m)
        }
    }

    /// -setMousePosition:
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

    @objc public dynamic var originalPix: DCMPix! {
        return _originalPix
    }

    /// LOD, under the name Swift gave the former property.
    @objc(LOD) public dynamic var lod: Float {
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

    @objc public dynamic var displayMousePosition: Bool {
        get { return _displayMousePosition }
        set { _displayMousePosition = newValue }
    }

    @objc public dynamic var blendingModeAvailable: Bool {
        get { return _blendingModeAvailable }
        set { _blendingModeAvailable = newValue }
    }

    /// -setColorAxis1:
    @objc public dynamic var colorAxis1: NSColor! {
        get { return _colorAxis1 }
        set {
            _colorAxis1 = ReconstructionAxisColour.chosen(newValue, over: _colorAxis1, axis: 1, in: self.preferenceStore)
            mprView1?.needsDisplay = true
            mprView2?.needsDisplay = true
            mprView3?.needsDisplay = true
            cprView?.orangePlaneColor = _colorAxis1
        }
    }

    /// -setColorAxis2:
    @objc public dynamic var colorAxis2: NSColor! {
        get { return _colorAxis2 }
        set {
            _colorAxis2 = ReconstructionAxisColour.chosen(newValue, over: _colorAxis2, axis: 2, in: self.preferenceStore)
            mprView1?.needsDisplay = true
            mprView2?.needsDisplay = true
            mprView3?.needsDisplay = true
            cprView?.purplePlaneColor = _colorAxis2
        }
    }

    /// -setColorAxis3:
    @objc public dynamic var colorAxis3: NSColor! {
        get { return _colorAxis3 }
        set {
            _colorAxis3 = ReconstructionAxisColour.chosen(newValue, over: _colorAxis3, axis: 3, in: self.preferenceStore)
            mprView1?.needsDisplay = true
            mprView2?.needsDisplay = true
            mprView3?.needsDisplay = true
            cprView?.bluePlaneColor = _colorAxis3
        }
    }

    /// Read-only in <Horos/CPRController.h>, read-write (copy) in the class:
    /// the setter is -setCurvedPath:.
    @objc public private(set) dynamic var curvedPath: CPRCurvedPath! {
        get { return _curvedPath }
        set { self.setCurvedPathValue(newValue) }
    }

    /// Read-only in <Horos/CPRController.h>, read-write (copy) in the class.
    /// The former property was atomic; it is read and written on the main thread.
    @objc public private(set) dynamic var displayInfo: CPRDisplayInfo! {
        get { return _displayInfo }
        set { _displayInfo = newValue?.copy() as? CPRDisplayInfo }
    }

    /// -setCurvedPathCreationMode:
    @objc public dynamic var curvedPathCreationMode: Bool {
        get { return _curvedPathCreationMode }
        set { self.setCurvedPathCreationModeValue(newValue) }
    }

    /// -setHighResolutionMode:
    @objc public dynamic var highResolutionMode: Bool {
        get { return _highResolutionMode }
        set { self.setHighResolutionModeValue(newValue) }
    }

    /// The former property was atomic; it is read and written on the main thread.
    @objc public dynamic var curvedPathColor: NSColor! {
        get { return _curvedPathColor }
        set { _curvedPathColor = newValue }
    }

    /// -setStraightenedCPRAngle:
    @objc public dynamic var straightenedCPRAngle: Double {
        get { return _straightenedCPRAngle }
        set { self.setStraightenedCPRAngleValue(newValue) }
    }

    /// -setCprType:
    @objc public dynamic var cprType: CPRType {
        get { return _cprType }
        set { self.setCprTypeValue(newValue) }
    }

    /// -setViewsPosition: and -viewsPosition
    @objc public dynamic var viewsPosition: ViewsPosition {
        get { return _viewsPosition }
        set { self.setViewsPositionValue(newValue) }
    }

    // The render lifecycle belongs to this window, not to the process: a second
    // Curved MPR window must not gate this one's drawRect, and closing either must
    // not leave the other refusing to paint.
    @objc public dynamic var renderLifecycle: CPRRenderLifecycle! {
        if _renderLifecycle == nil {
            _renderLifecycle = CPRRenderLifecycle()
        }

        return _renderLifecycle
    }

    // export related properties

    @objc public dynamic var exportSeriesName: String! {
        get { return _exportSeriesName }
        set { _exportSeriesName = newValue }
    }

    /// -setExportImageFormat:
    @objc public dynamic var exportImageFormat: CPRExportImageFormat {
        get { return _exportImageFormat }
        set { self.setExportImageFormatValue(newValue) }
    }

    /// -setExportSequenceType:
    @objc public dynamic var exportSequenceType: CPRExportSequenceType {
        get { return _exportSequenceType }
        set { self.setExportSequenceTypeValue(newValue) }
    }

    /// -setExportSeriesType:
    @objc public dynamic var exportSeriesType: CPRExportSeriesType {
        get { return _exportSeriesType }
        set { self.setExportSeriesTypeValue(newValue) }
    }

    @objc public dynamic var exportRotationSpan: CPRExportRotationSpan {
        get { return _exportRotationSpan }
        set { _exportRotationSpan = newValue }
    }

    @objc public dynamic var exportReverseSliceOrder: Bool {
        get { return _exportReverseSliceOrder }
        set { _exportReverseSliceOrder = newValue }
    }

    /// -setExportNumberOfRotationFrames:
    @objc public dynamic var exportNumberOfRotationFrames: Int {
        get { return _exportNumberOfRotationFrames }
        set { self.setExportNumberOfRotationFramesValue(newValue) }
    }

    /// -setExportSlabThickness:
    @objc public dynamic var exportSlabThickness: CGFloat {
        get { return _exportSlabThickness }
        set { self.setExportSlabThicknessValue(newValue) }
    }

    /// -setExportSliceIntervalSameAsVolumeSliceInterval:
    @objc public dynamic var exportSliceIntervalSameAsVolumeSliceInterval: Bool {
        get { return _exportSliceIntervalSameAsVolumeSliceInterval }
        set { self.setExportSliceIntervalSameAsVolumeSliceIntervalValue(newValue) }
    }

    /// -setExportSliceInterval:
    @objc public dynamic var exportSliceInterval: CGFloat {
        get { return _exportSliceInterval }
        set { self.setExportSliceIntervalValue(newValue) }
    }

    /// -setExportTransverseSliceInterval:
    @objc public dynamic var exportTransverseSliceInterval: CGFloat {
        get { return _exportTransverseSliceInterval }
        set { self.setExportTransverseSliceIntervalValue(newValue) }
    }

    // MARK: - The pixel list

    /// The list of the current time, the very array the viewer that opened
    /// the CPR keeps: -[AppController FindRelatedViewers:] compares it by
    /// identity. An NSMutableArray, which Swift does not bridge, so the object
    /// itself is returned. Read on any thread, as the former ivar was.
    public override nonisolated func pixList() -> NSMutableArray! {
        return pixListStorage[Int(_curMovieIndex)].object
    }

    // MARK: -

    @objc(angleBetweenVector:andPlane:)
    public static func angleBetweenVector(_ a: UnsafeMutablePointer<Float>!, andPlane orientation: UnsafeMutablePointer<Float>!) -> Double {
        var sc = [Double](repeating: 0, count: 2)

//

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
        emptyPix?.displayInverted = oP?.displayInverted ?? false
        emptyPix?.srcFile = oP?.srcFile
        emptyPix?.takeAnnotations(from: oP, placed: false)
        emptyPix?.takeValueUnit(from: oP)
        ReconstructionWindowLevel.giveDefaultWindow(of: pixListStorage[Int(_curMovieIndex)].object?.firstObject as? DCMPix ?? oP, to: emptyPix)

        return emptyPix
    }

    private func selectReformationVolume(_ volume: CPRVolumeData) {
        vesselTrace.cancel()
        cprVolumeData = volume
        cprView?.volumeData = volume
        topTransverseView?.volumeData = volume
        middleTransverseView?.volumeData = volume
        bottomTransverseView?.volumeData = volume
        stenosisTool?.volumeDidChange()
    }

    /// The curved view, the three sections and the Stenosis tool on the volume of the time shown, with the voxels it has
    /// now. A resampled volume is of one time point as it was: during playback, and after an edit, the window uses native
    /// resolution instead of resampling on every tick.
    final func reformVolumeShown() {
        (HR_PixList, HR_FileList, HR_Data) = (nil, nil, nil)
        for plane in [mprView1, mprView2, mprView3] { plane?.pix?.takeValueUnit(from: pixListStorage[Int(_curMovieIndex)].object?.firstObject as? DCMPix) }
        if _highResolutionMode { return highResolutionMode = false }
        selectReformationVolume(CPRVolumeData(withPixList: pixListStorage[Int(_curMovieIndex)].object, volume: volumeDataStorage[Int(_curMovieIndex)].object))
    }

    /// -setHighResolutionMode: gives the views another volume, for which each asks a new image: no edit of the path or of its angle.
    private func setHighResolutionModeValue(_ newValue: Bool) {
        _highResolutionMode = newValue
        let phase = Int(_curMovieIndex)

        if _highResolutionMode {
            if HR_PixList == nil {
                HR_PixList = NSMutableArray()
                HR_FileList = NSMutableArray()
                HR_Data = nil

                let firstObject = pixListStorage[phase].object?.firstObject as? DCMPix
                let originalSliceInterval = firstObject?.sliceInterval ?? 0

                let factor = Float(1.0 / 1.5)

                let www = WaitRendering(NSLocalizedString("Computing High Resolution data...", comment: ""))
                www?.start()

                let files = phase == 0 ? filesListStorage[0].object : viewer2D?.horos_fileList(at: phase)
                let succeed = ViewerController.resampleData(fromPixArray: pixListStorage[phase].object as? [Any], fileArray: files as? [Any], inPixArray: HR_PixList, fileArray: HR_FileList, data: &HR_Data, withXFactor: factor, yFactor: factor, zFactor: factor)

                www?.end()
                www?.close()

                if succeed == false {
                    HorosAlertPanel.run(title: NSLocalizedString("Not enough memory", comment: ""),
                                        message: NSLocalizedString("Cannot compute the high resolution data.\r\rClose other studies or open a smaller series. Nothing was reduced silently.", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)

                    HR_PixList = nil

                    HR_FileList = nil

                    HR_Data = nil

                    self.perform(#selector(setter: highResolutionMode), with: nil, afterDelay: 0.1)
                } else {
                    // The step of the new positions: the count is rounded, and the new slices span all of the former ones.
                    let slices = (HR_PixList as? [DCMPix]) ?? []
                    let interval = originalSliceInterval * Double(pixListStorage[phase].object?.count ?? 0) / Double(max(slices.count, 1))
                    for p in slices { p.sliceInterval = interval }

                    // [HR_Data retain]: the Swift property holds it.
                }
            }

            if let HR_PixList, let HR_Data {
                selectReformationVolume(CPRVolumeData(withPixList: HR_PixList, volume: HR_Data))
            }
        } else {
            selectReformationVolume(CPRVolumeData(withPixList: pixListStorage[phase].object, volume: volumeDataStorage[phase].object))
        }
    }

    /// The window controller of CPR.xib. The initializer runs inside
    /// HorosObjCException.perform, as it ran inside @try; after an exception it
    /// logs, undoes what the initializer did and returns nil, and the failable
    /// initializer releases the controller. For RGB images it returns nil
    /// before the nib loads and the controller goes with the autorelease pool,
    /// as the former [self autorelease] had it.
    @objc(initWithDCMPixList:filesList:volumeData:viewerController:fusedViewerController:)
    public convenience init?(dcmPixList pix: NSMutableArray!, filesList files: NSMutableArray!, volumeData volume: NSData!,
                             viewerController viewer: ViewerController!, fusedViewerController fusedViewer: ViewerController!) {
        // The former initializer set isInitializing, selectedInterpolationMode
        // and viewer2D before [super initWithWindowNibName:], which does not
        // load the nib; they are set just after it here.
        let preferences = PreferencesSource.process.preferences
        if preferences[ViewerPreferences.annotations] == annotNone {
            preferences.set(Int(annotGraphics), for: ViewerPreferences.annotations)
        }

        self.init(windowNibName: "CPR")

        self.isInitializing = true

        self.selectedInterpolationModeIvar = CPRInterpolationMode(CPRInterpolationModeNearestNeighbor.rawValue)

        self.viewer2D = viewer
        UnretainedViewers.note(self, keeps: viewer) { $0.viewer2D = nil; $0.forgetViewerSeries() }
        self.keptViewerGraph = viewer?.sessionGraph

        var supported = true
        do {
            try HorosObjCException.perform {
                supported = self.initialize(pix: pix, files: files, volume: volume, viewer: viewer, fusedViewer: fusedViewer)
            }
        } catch {
            let exception = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException
            NSLog("CPR Init failed: %@", exception ?? (error as NSError))
            self.abandonInitialization()
            return nil
        }

        if supported == false {
            // [self autorelease]; return nil; the release of the failable
            // initializer and this autorelease balance the retain.
            _ = Unmanaged.passRetained(self).autorelease()
            return nil
        }
    }

    /// A failure of the initializer: what it did that would keep the
    /// controller alive is undone, as -windowWillClose: undoes it for an open
    /// CPR, so that the release of the failable initializer deallocates it.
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

    /// The body of the former initializer after [super initWithWindowNibName:@"CPR"].
    /// Returns false where the former one returned nil for RGB images.
    private func initialize(pix: NSMutableArray!, files: NSMutableArray!, volume: NSData!,
                            viewer: ViewerController!, fusedViewer: ViewerController!) -> Bool {
        _originalPix = pix?.lastObject as? DCMPix

        if _originalPix?.isRGB ?? false {
            HorosAlertPanel.runCritical(title: NSLocalizedString("RGB", comment: ""),
                                        message: NSLocalizedString("RGB images are not supported.", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)

            return false
        }

        self.window?.windowController = self
        self.window?.toolbar?.delegate = self
        // The viewer adds its own title after this one; CPR.xib's "MPR" was
        // that of the MPR window.
        self.window?.title = NSLocalizedString("Curved MPR", comment: "")

        pixListStorage[0].object = pix
        filesListStorage[0].object = files
        volumeDataStorage[0].object = volume

        fusedViewer2D = fusedViewer
        UnretainedViewers.note(self, keeps: fusedViewer) { $0.fusedViewer2D = nil }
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

        // The Path Assistant reads the volume when it runs (CurvedMPRVesselTrace): no
        // distance map of the former assistant, about 120 MB, from the window's opening.
        centerline = NSMutableArray()
        nodeRemovalCost = NSMutableArray()
        delHistory = NSMutableArray()
        delNodes = NSMutableArray()
        _curvedPath = CPRCurvedPath()
        _displayInfo = CPRDisplayInfo()

        PreferencesSource.process.preferences.register(defaults: ReconstructionPreferences.curvedPathColourDefaults())
        self.curvedPathCreationMode = true
        cprVolumeData = CPRVolumeData(withPixList: pix, volume: volume)
        cprView?.volumeData = cprVolumeData
        mprView1?.delegate = self
        mprView2?.delegate = self
        mprView3?.delegate = self
        cprView?.delegate = self
        initialCluster = middleTransverseView?.superview as? CPRClusterView
        mprView1?.curvedPath = _curvedPath
        mprView2?.curvedPath = _curvedPath
        mprView3?.curvedPath = _curvedPath
        cprView?.curvedPath = _curvedPath
        mprView1?.displayInfo = _displayInfo
        mprView2?.displayInfo = _displayInfo
        mprView3?.displayInfo = _displayInfo
        cprView?.displayInfo = _displayInfo
        for (section, type) in [(topTransverseView, CPRTransverseViewLeftSectionType), (middleTransverseView, CPRTransverseViewCenterSectionType),
                                (bottomTransverseView, CPRTransverseViewRightSectionType)] {
            section?.displayInfo = _displayInfo
            section?.delegate = self
            section?.curvedPath = _curvedPath
            section?.sectionType = Int(type.rawValue)
            section?.sectionWidth = cprView?.generatedHeight ?? 0
            section?.volumeData = cprView?.volumeData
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

//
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
        //[[hiddenVRController window] orderOut: self];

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

        // The views a path will fill start with the same window as the planes.
        cprView?.setWLWW(viewer?.imageView()?.curWL ?? 0, viewer?.imageView()?.curWW ?? 0)
        topTransverseView?.setWLWW(viewer?.imageView()?.curWL ?? 0, viewer?.imageView()?.curWW ?? 0)
        middleTransverseView?.setWLWW(viewer?.imageView()?.curWL ?? 0, viewer?.imageView()?.curWW ?? 0)
        bottomTransverseView?.setWLWW(viewer?.imageView()?.curWL ?? 0, viewer?.imageView()?.curWW ?? 0)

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
        nc.addObserver(self, selector: #selector(volumeValuesChanged(_:)), name: NSNotification.Name.OsirixUpdateVolumeData, object: nil)

        nc.addObserver(self, selector: #selector(updateCurvedPathCost), name: NSNotification.Name.OsirixUpdateCurvedPathCost, object: nil)
        nc.addObserver(self, selector: #selector(resetSlider), name: NSNotification.Name.OsirixDeletedCurvedPath, object: nil)


        self.exportSeriesName = "CPR"
        self.exportSequenceType = CPRExportSequenceType(CPRCurrentOnlyExportSequenceType.rawValue)
        self.exportSeriesType = CPRExportSeriesType(CPRRotationExportSeriesType.rawValue)
        self.exportRotationSpan = CPRExportRotationSpan(CPR180ExportRotationSpan.rawValue)
        self.exportReverseSliceOrder = false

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

        cprView?.orangePlaneColor = self.colorAxis1
        cprView?.purplePlaneColor = self.colorAxis2
        cprView?.bluePlaneColor = self.colorAxis3

        mprView1?.addObserver(self, forKeyPath: "plane", options: [], context: MPRPlaneObservationContext.pointer)
        mprView2?.addObserver(self, forKeyPath: "plane", options: [], context: MPRPlaneObservationContext.pointer)
        mprView3?.addObserver(self, forKeyPath: "plane", options: [], context: MPRPlaneObservationContext.pointer)
        observesPlanes = true

        NSColorPanel.shared.showsAlpha = true

        undoQueue = NSMutableArray(capacity: 0)
        redoQueue = NSMutableArray(capacity: 0)

        self.selectCurvedPathDrawingTool()

        self.cprType = self.preferenceStore[ReconstructionPreferences.savedCPRType]

        self.window?.registerForDraggedTypes([filenamesPboardType])

        self.setupToolbar()

        return true
    }

    @objc(delayedFullLODRendering:)
    public dynamic func delayedFullLODRendering(_ sender: Any!) {
        wheelRun = nil // The run of wheel steps ends at a redraw in full detail.
        if self.horos_windowWillClose { return }

        // Each interaction turns its coarser resolution on itself: what follows
        // this one (a thicker slab, another projection) is reconstructed in full.
        _lowLOD = false

        if (hiddenVRView?.lowResLODFactor ?? 0) > 1 || sender != nil {
            self.updateViewsAccordingToFrame(sender)
        }
    }

    /// see setFrame in CPRMPRDCMView.swift
    @objc(updateViewsAccordingToFrame:)
    public dynamic func updateViewsAccordingToFrame(_ sender: Any!) {
        if self.horos_windowWillClose { return }

        let view = self.window?.firstResponder

        mprView1?.camera?.forceUpdate = true
        mprView2?.camera?.forceUpdate = true
        mprView3?.camera?.forceUpdate = true

        if let sender = sender {
            if self.window?.firstResponder !== (sender as AnyObject) {
                self.window?.makeFirstResponder(sender as? NSResponder)
            }
            (sender as AnyObject).restoreCamera?()
            (sender as AnyObject).updateViewMPR?()
        } else {
            let selectedView = self.selectedView()
            if self.window?.firstResponder !== selectedView {
                self.window?.makeFirstResponder(selectedView)
            }
            selectedView?.restoreCamera()
            selectedView?.updateViewMPR()
        }

        if let view = view {
            if self.window?.firstResponder !== view {
                self.window?.makeFirstResponder(view)
            }
        }

        mprView1?.needsDisplay = true
        mprView2?.needsDisplay = true
        mprView3?.needsDisplay = true
    }

    public override dynamic func showWindow(_ sender: Any?) {
        self.renderLifecycle?.reset()
        _ = self.renderLifecycle?.beginOpening(resampled: HR_PixList != nil)
        mprView1?.dontUseAutoLOD = true
        mprView2?.dontUseAutoLOD = true
        mprView3?.dontUseAutoLOD = true
        mprView1?.LOD = 40
        mprView2?.LOD = 40
        mprView3?.LOD = 40

        // The zooms of the planes go together while they are laid out anew.
        MPRController.planesLayoutZoomSync.whileWorking {
            // Default Init
            self.clippingRangeMode = 1 // MIP

            self.openSlab(of: pixListStorage[0].object as? [DCMPix] ?? [])
            _ = slabScaleObserver // The slider follows its curve from now on.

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
                camera.parallelScale = Float(Double(camera.parallelScale) / 1.5)
            }
            mprView3?.restoreCamera()
            mprView3?.updateViewMPR(onLoading: isInitializing)

            super.showWindow(sender)
            _ = self.renderLifecycle?.markOpen()

            self.setTool(toolsMatrix)
            self.selectCurvedPathDrawingTool()
        }

        mprView1?.dontUseAutoLOD = false
        mprView2?.dontUseAutoLOD = false
        mprView3?.dontUseAutoLOD = false

        self.lod = 1

        self.viewsPosition = ViewsPosition(NormalPosition.rawValue)

        // While isInitializing still says that this is the opening.
        if isInitializing { seriesPathFile = savedCurvedPathFile() }
        self.restoreCurvedPath(savedIn: seriesPathFile)

        // Enable VTK Render

        self.isInitializing = false

        hiddenVRController?.window?.orderOut(self)
    }

    /// The path the window opens with, and that Reset brings back: none, or those saved as the window last closed.
    /// The opening is no edit and leaves nothing to undo. Each later call (the launcher shows a new window three
    /// times; Reset) puts the file's paths in place of the window's, one undo away, after a question when it lacks
    /// one of their names (`CurvedPathLibrary`); without a file they stay. The slab is the window's, which an undo leaves.
    private func restoreCurvedPath(savedIn file: String?) {
        guard isInitializing else {
            _ = pathLibrary.replacePaths(withFile: file)
            return
        }
        let undoBefore = undoQueue?.copy() as? [Any] ?? []
        self.cprViewWillEditCurvedPath(mprView1)
        if let path = mprView1?.curvedPath {
            path.rebuildingPathOnce {
                while path.nodes.count > 0 { path.removeNode(at: 0) }
            }
        }
        self.cprViewDidUpdateCurvedPath(mprView1)
        self.cprViewDidEditCurvedPath(mprView1)
        if let file {
            self.loadBezierPathFromFile(file)
        }
        undoQueue?.setArray(undoBefore)
    }

    /// [[[viewer2D fileList: 0] objectAtIndex:0] valueForKey:@"uniqueFilename"],
    /// as a "%@" argument: nil prints "(null)".
    private func uniqueFilenameOfFirstFile() -> CVarArg {
        let value = (viewer2D?.fileList(0)?.object(at: 0) as AnyObject?)?.value(forKey: "uniqueFilename")
        guard let object = value as AnyObject? else { return "(null)" as NSString }
        return object as! NSObject
    }

    /// The file of the curved path kept for the series, "CPR-" and the unique
    /// file name of its first image, in the 3D states folder of the database
    /// the browser shows, which is made if missing; nil without a database.
    private func savedCurvedPathFile() -> String? {
        guard let directory = browserWindowGraph?.database?.statesDirPath() else { return nil }
        if !FileManager.default.fileExists(atPath: directory) {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: nil)
        }
        return (directory as NSString).appendingPathComponent(String(format: "CPR-%@", self.uniqueFilenameOfFirstFile()))
    }

    @objc public dynamic var selectedInterpolationMode: CPRInterpolationMode {
        get {
            objc_sync_enter(self)
            defer { objc_sync_exit(self) }
            return self.selectedInterpolationModeIvar
        }
        set {
            let value = newValue
            objc_sync_enter(self)
            defer { objc_sync_exit(self) }
            if self.selectedInterpolationMode != value {
                self.selectedInterpolationModeIvar = value
                self.preferenceStore.set(self.selectedInterpolationMode, for: ReconstructionPreferences.cprInterpolationMode)
                for section in [self.topTransverseView, self.middleTransverseView, self.bottomTransverseView] { section?._setNeedsNewRequest() }
                self.cprView?._setNeedsNewRequest()
            }
        }
    }

    @objc(interpolationMode)
    public dynamic func interpolationMode() -> NSNumber! {
        return NSNumber(value: self.selectedInterpolationMode)
    }

    @objc(setInterpolationMode:)
    public dynamic func setInterpolationMode(_ value: NSNumber!) {
        self.selectedInterpolationMode = value?.intValue ?? 0
    }

    public override dynamic func awakeFromNib() {
        MainActor.assumeIsolated {
            if self.preferenceStore[ReconstructionPreferences.cprInterpolationMode.reading(as: PropertyListValue?.self)] != nil {
                self.willChangeValue(forKey: "interpolationMode")
                self.selectedInterpolationModeIvar = self.preferenceStore[ReconstructionPreferences.cprInterpolationMode]
                if self.selectedInterpolationModeIvar != CPRInterpolationMode(CPRInterpolationModeNearestNeighbor.rawValue) &&
                    self.selectedInterpolationModeIvar != CPRInterpolationMode(CPRInterpolationModeCubic.rawValue) {
                    self.selectedInterpolationModeIvar = CPRInterpolationMode(CPRInterpolationModeCubic.rawValue)
                }
                self.didChangeValue(forKey: "interpolationMode")
            } else {
                self.selectedInterpolationModeIvar = CPRInterpolationMode(CPRInterpolationModeCubic.rawValue)
                self.preferenceStore.set(self.selectedInterpolationMode, for: ReconstructionPreferences.cprInterpolationMode)
            }

            let s = viewer2D?.get3DViewerScreen(viewer2D)

            horizontalSplit1?.delegate = self
            horizontalSplit2?.delegate = self
            verticalSplit?.delegate = self

            if (s?.frame.size.height ?? 0) > (s?.frame.size.width ?? 0) {
                horizontalSplit1?.isVertical = false
                horizontalSplit2?.isVertical = false
                verticalSplit?.isVertical = true
            }

            _ = zoomSync // It observes the Sync Zoom setting from now on.
        }
    }

    @objc(splitViewWillResizeSubviews:)
    public dynamic func splitViewWillResizeSubviews(_ notification: Notification) {
        // The whole window redraws while the split view resizes its panes.
        self.window?.contentView?.needsDisplay = true
    }

    /// Sync Zoom turned on brings the planes to one zoom.
    private(set) lazy var zoomSync = MPRZoomSynchronizer(window: self)
    /// Whether one of the views fills the window.
    let paneZoom = ReconstructionPaneZoom()

    /// Set once the initializer has added the "plane" observers that deinit
    /// removes: an initializer that fails before leaves none to remove.
    private var observesPlanes = false

    private weak var initialCluster: CPRClusterView?

    isolated deinit {
//    [shadingsPresetsController removeObserver:self forKeyPath:@"selectedObjects" context:CPRController.class];

        _renderLifecycle = nil

        cprVolumeData?.invalidateData()

        if observesPlanes {
            mprView1?.removeObserver(self, forKeyPath: "plane")
            mprView2?.removeObserver(self, forKeyPath: "plane")
            mprView3?.removeObserver(self, forKeyPath: "plane")
        }

        // The retained ivars (cprVolumeData, mousePosition, wlwwMenuItems,
        // toolbar, the axis colours, the undo queues, movieTimer, the blended
        // views, curvedPath, curvedPathColor, displayInfo, startingOpacityMenu,
        // exportSeriesName, the delegate debugging arrays, the path assistant and
        // its arrays, the high resolution data) are released with the Swift
        // properties.

        mprView1?.delegate = nil
        mprView2?.delegate = nil
        mprView3?.delegate = nil
        cprView?.delegate = nil
        initialCluster?.detachAbandonedPanorama(cprView)
        for section in [topTransverseView, middleTransverseView, bottomTransverseView] { section?.delegate = nil }

        _delegateCurveViewDebuggingStorage = nil
        _delegateDisplayInfoDebuggingStorage = nil

        NSLog("dealloc CPRController")
    }

    @objc(is2DViewer)
    private dynamic func is2DViewer() -> Bool {
        return false
    }

    @objc(CloseViewerNotification:)
    private dynamic func CloseViewerNotification(_ note: Notification!) {
        if PreviousSeriesHold.window(self, keepsSeriesReleasedBy: note) { return }
        if (note?.object as AnyObject?) === viewer2D || (note?.object as AnyObject?) === fusedViewer2D {
            self.offFullScreen()
            self.window?.close()
        }
    }

    @objc(selectCurvedPathDrawingTool)
    public dynamic func selectCurvedPathDrawingTool() {
        toolsMatrix?.selectCell(withTag: Int(ToolMode.tCurvedROI.rawValue))
        self.setToolIndex(.tCurvedROI)
    }

    @objc(setToolIndex:)
    public dynamic func setToolIndex(_ toolIndex: ToolMode) {
        mprView1?.currentTool = toolIndex
        mprView2?.currentTool = toolIndex
        mprView3?.currentTool = toolIndex
        cprView?.setCurrentTool(toolIndex)
        for section in [topTransverseView, middleTransverseView, bottomTransverseView] { section?.currentTool = toolIndex }

        mprView1?.vrView?.setCurrentTool(toolIndex)
        mprView2?.vrView?.setCurrentTool(toolIndex)
        mprView3?.vrView?.setCurrentTool(toolIndex)
    }

    @IBAction @objc(setTool:)
    public dynamic func setTool(_ sender: Any!) {
        var toolIndex: Int32 = 0

        if let matrix = sender as? NSMatrix {
            toolIndex = Int32(truncatingIfNeeded: matrix.selectedCell()?.tag ?? 0)
        } else if (sender as AnyObject?)?.responds(to: #selector(getter: NSView.tag)) ?? false {
            toolIndex = Int32(truncatingIfNeeded: ((sender as AnyObject?)?.value(forKey: "tag") as AnyObject?)?.intValue ?? 0)
        }

        let tool = ToolMode(rawValue: Int16(truncatingIfNeeded: toolIndex))!
        self.setToolIndex(tool)
        self.setROIToolTag(tool)
    }

    /// The former `float[2][3]` result, as the six floats it holds.
    private func computeCrossReferenceLinesBetween(_ mp1: CPRMPRDCMView?, and mp2: CPRMPRDCMView?, result s: inout [Float]) {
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

    @objc(propagateOriginRotationAndZoomToTransverseViews:)
    public dynamic func propagateOriginRotationAndZoom(toTransverseViews sender: CPRTransverseView!) {
        topTransverseView?.origin = sender?.origin ?? NSZeroPoint
        middleTransverseView?.origin = sender?.origin ?? NSZeroPoint
        bottomTransverseView?.origin = sender?.origin ?? NSZeroPoint

        topTransverseView?.scaleValue = sender?.scaleValue ?? 0
        middleTransverseView?.scaleValue = sender?.scaleValue ?? 0
        bottomTransverseView?.scaleValue = sender?.scaleValue ?? 0

        topTransverseView?.rotation = sender?.rotation ?? 0
        middleTransverseView?.rotation = sender?.rotation ?? 0
        bottomTransverseView?.rotation = sender?.rotation ?? 0
    }

    @objc(propagateWLWW:)
    public dynamic func propagateWLWW(_ sender: DCMView!) {
        // A view without an image has no window to give. The curved and the
        // transverse views are empty until a path exists, and a drag of the
        // window tool over one of them asked the three planes for a window of
        // zero width, which is a request for an automatic one.
        guard sender?.curDCM != nil else { return }
        // In volume rendering the planes are finished pictures, and their cameras hold the volume's window.
        if _clippingRangeMode != 0 {
            ReconstructionWindowLevel.show(level: sender?.curWL ?? 0, width: sender?.curWW ?? 0, in: [mprView1, mprView2, mprView3])
        }
        // There a curved view or a section made again, which asks for the first plane's window, keeps its own.
        let kept = _clippingRangeMode == 0 && sender is CPRMPRDCMView ? reformationWindow : nil
        windowReformations(level: kept?.level ?? sender?.curWL ?? 0, width: kept?.width ?? sender?.curWW ?? 0)
    }

    /// Shows the curved view and its sections at a level and a width; 0 and 0 ask each for an automatic window.
    private func windowReformations(level: Float, width: Float) {
        reformationWindow = (level, width)
        cprView?.setWLWW(level, width)
        for section in [topTransverseView, middleTransverseView, bottomTransverseView] { section?.setWLWW(level, width) }
    }

    @objc(computeCrossReferenceLines:)
    public dynamic func computeCrossReferenceLines(_ sender: CPRMPRDCMView!) {
        defer { IsiXPluginHost.shared.mpr.changed(self) }
        var a = [Float](repeating: 0, count: 6), b = [Float](repeating: 0, count: 6)
        if sender != nil {
            if MPRController.planesLayoutZoomSync.value(in: self.preferenceStore) {
                MPRZoomSynchronizer.carryZoom(of: self.selectedView(), to: [mprView1, mprView2, mprView3])
            }
        }

        // Center other views on the sender view
        if let sender = sender, sender.isKeyView == true && avoidReentry == false {
            avoidReentry = true

            var x: Float, y: Float, z: Float
            let cam = sender.camera
            var position = cam?.position
//		Point3D *viewUp = cam.viewUp;
            let halfthickness = Float((sender.vrView?.clippingRangeThickness ?? 0) / 2.0)
            var cos = [Float](repeating: 0, count: 9)
            sender.pix?.orientation(&cos)

            // Correct slice position according to slice center (VR: position is the beginning of the slice)
            position = Point3D.point(withX: (position?.x ?? 0) + halfthickness * cos[6], y: (position?.y ?? 0) + halfthickness * cos[7], z: (position?.z ?? 0) + halfthickness * cos[8])

            if sender !== mprView1 { mprView1?.camera?.position = position }
            if sender !== mprView2 { mprView2?.camera?.position = position }
            if sender !== mprView3 { mprView3?.camera?.position = position }

            /// camera.position moved back by half the slab along `vector`.
            func correctedPosition(_ view: CPRMPRDCMView?, _ vector: XYZ) {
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
                mprView2?.angleMPR = Float(o.withUnsafeMutableBufferPointer { CPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) } - 180.0)

                mprView3?.pix?.orientation(&orientation)
                mprView3?.angleMPR = Float(o.withUnsafeMutableBufferPointer { CPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) } - 180.0)
            }

            if sender === mprView2 {
                var o = [Float](repeating: 0, count: 9), orientation = [Float](repeating: 0, count: 9)
                sender.pix?.orientation(&o)

                mprView1?.pix?.orientation(&orientation)
                mprView1?.angleMPR = Float(o.withUnsafeMutableBufferPointer { CPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) } + 90.0)

                mprView3?.pix?.orientation(&orientation)
                mprView3?.angleMPR = Float(o.withUnsafeMutableBufferPointer { CPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) } + 90.0)
            }

            if sender === mprView3 {
                var o = [Float](repeating: 0, count: 9), orientation = [Float](repeating: 0, count: 9)
                sender.pix?.orientation(&o)

                mprView1?.pix?.orientation(&orientation)
                mprView1?.angleMPR = Float(o.withUnsafeMutableBufferPointer { CPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) })

                mprView2?.pix?.orientation(&orientation)
                mprView2?.angleMPR = Float(o.withUnsafeMutableBufferPointer { CPRController.angleBetweenVector($0.baseAddress! + 6, andPlane: &orientation) } - 90.0)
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
    }

    public override dynamic func keyDown(with theEvent: NSEvent) {
        if ((theEvent.characters as NSString?)?.length ?? 0) == 0 { return }

        let c = (theEvent.characters! as NSString).character(at: 0)

        if c == 32 { // ' '
            self.toogleAxisVisibility(self)
        } else if c == 27 { // 27 : escape
            if cprView?.cancelStraightenedGeneration() ?? false {
                return
            }
            if self.horos_FullScreenOn {
                self.fullScreenMenu(self)
            } else {
                super.keyDown(with: theEvent)
            }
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
        var tag: Int32

        if let sender = sender {
            if let matrix = sender as? NSMatrix {
                let theCell = matrix.selectedCell() as? NSButtonCell
                tag = Int32(truncatingIfNeeded: theCell?.tag ?? 0)
            } else {
                tag = Int32(truncatingIfNeeded: (sender.value(forKey: "tag") as AnyObject?)?.intValue ?? 0)
            }
        } else {
            tag = Int32(truncatingIfNeeded: (((note?.userInfo as NSDictionary?)?.value(forKey: "toolIndex")) as AnyObject?)?.intValue ?? 0)
        }

        if tag >= 0 && !ToolModeCapability.needs2DViewer(toolMode: Int(tag)) {
            toolsMatrix?.selectCell(withTag: Int(tag))
            let tool = ToolMode(rawValue: Int16(truncatingIfNeeded: tag))!
            self.setToolIndex(tool)
            self.setROIToolTag(tool)
        }
    }

    /// The Path Assistant through the nodes of the path (2 to 5), off the main
    /// thread (CurvedMPRVesselTrace), in the curved views' volume: the high
    /// resolution one in that mode, the selected time point in 4D. Its path replaces
    /// the one traced once no edit of it is open, unless that one was edited
    /// meanwhile; a segment it could not trace keeps the user's node.
    private func assistedCurvedPath(_ note: Notification!) {
        let userNodes = (_curvedPath?.nodes as? [NSValue] ?? []).map { $0.n3VectorValue() }
        let data = _highResolutionMode && HR_PixList != nil ? HR_Data : volumeDataStorage[Int(_curMovieIndex)].object
        guard userNodes.count > 1, let cprVolumeData, let data, let volume = CurvedMPRVesselTrace.volume(of: data, shapedAs: cprVolumeData) else {
            NSLog("Not enough points to launch assistant")
            return
        }
        let tracedPath = _curvedPath?.copy() as? CPRCurvedPath
        let delivery = CurvedMPRVesselTrace.Delivery(isCurrent: { [weak self] in CPRController.sameNodes(self?._curvedPath?.nodes, tracedPath?.nodes) },
                                                     isEditing: { [weak self] in (self?.delegateCurveViewDebugging().count ?? 0) > 0 },
                                                     givenUp: { [weak self] in self?.traceIfVesselAnalysisAsks() })
        vesselTrace.start(nodes: userNodes, in: volume, patientToVolume: cprVolumeData.volumeTransform, window: self.window, delivery: delivery) { [weak self] outcome in
            guard let self else { return }
            // The simplification slider is enabled by the last segment's centerline, as before.
            self.centerline?.setArray(outcome.lastSegment.map { OSIVoxel(x: $0.x, y: $0.y, z: $0.z, value: nil) })
            self.installTracedPath(CurvedMPRPathAssistant.assembledPath(segments: outcome.segments, userNodes: userNodes))
            self.updateCurvedPathCost()
            self.pathSimplificationSlider?.doubleValue = self.pathSimplificationSlider?.maxValue ?? 0
            self.showCurvedPathInViews()
            self.stenosisTool?.curvedPathDidChange()
        }
    }

    /// The path the Path Assistant traced, one Cmd-Z away from the one it replaces, whose sections it keeps.
    /// A trace that found no vessel gives the user's nodes back: nothing to undo.
    private func installTracedPath(_ nodes: [N3Vector]) {
        let path = CPRCurvedPath()
        path.addPatientNodes(nodes)
        if let replaced = _curvedPath {
            (path.transverseSectionPosition, path.transverseSectionSpacing) = (replaced.transverseSectionPosition, replaced.transverseSectionSpacing)
        }
        if !CPRController.sameNodes(path.nodes, _curvedPath?.nodes) { self.add(toUndoQueue: "curvedPath") }
        self.curvedPath = path
    }

    // MARK: - ROI

    @IBAction @objc(roiGetInfo:)
    public dynamic func roiGetInfo(_ sender: Any!) {
        var s = self.selectedViewOnlyMPRView(false) as AnyObject?

        if let cprView = s as? CPRView {
            s = cprView.reformationView() as AnyObject?
        }

        do {
            try HorosObjCException.perform {
                for case let r as ROI in (s as? DCMView)?.curRoiList ?? NSMutableArray() {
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
                            let roiWin: ROIWindow = ROIWindow(roi: r, self.viewer2D)
                            // [[ROIWindow alloc] initWithROI:...] was not released: the
                            // window controller keeps that reference until it closes.
                            _ = Unmanaged.passRetained(roiWin)
                            roiWin.showWindow(self)
                        }
                        break
                    }
                }
            }
        } catch {
            if let exception = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException {
                ("-[CPRController roiGetInfo:]" as StaticString).withUTF8Buffer { buffer in
                    buffer.withMemoryRebound(to: CChar.self) { _N2LogExceptionImpl(exception, true, $0.baseAddress) }
                }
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
                let cell = toolsMatrix?.cell(atRow: 0, column: 7) as? NSButtonCell
                cell?.tag = Int(roitype.rawValue)
                cell?.image = im

                toolsMatrix?.selectCell(atRow: 0, column: 7)
            }
        }
    }

    @IBAction @objc(roiDeleteAll:)
    private dynamic func roiDeleteAll(_ sender: Any!) {
        var s = self.selectedViewOnlyMPRView(false) as AnyObject?

        if let cprView = s as? CPRView {
            s = cprView.reformationView() as AnyObject?
        }

        guard let view = s as? DCMView else { return }

        view.stopROIEditingForce(true)

        roiDeletions.recording(on: view, in: self) {
            // The points marked are those of the phase the planes show, which need not be the 2D viewer's.
            ReconstructionPlaneROIs.deleteUnlocked(in: view) { point in viewer2D.map { MPRSourcePoint.remove(point, from: $0, phase: Int(_curMovieIndex)) } }
            // Those of the view's other planes, or of the other sections of the path, do not come back either.
            (view as? any ReconstructionROIPlane)?.planeROIs.removeUnlocked()
        }

        self.showSeriesPoints()
    }

    func showSeriesPoints() {
        for plane in [mprView1, mprView2, mprView3] { plane?.detect2DPointInThisSlice() }
    }

    // MARK: - Undo

    @objc(prepareObjectForUndo:)
    public dynamic func prepareObject(forUndo string: String!) -> Any! {
        // A deletion of ROIs makes its own entry (ReconstructionROIDeletion); no other edit of them has one.
        let planes = [mprView1, mprView2, mprView3].compactMap { $0 }
        if string == "mprCamera" && planes.count == 3 && planes.allSatisfy({ $0.camera != nil }) {
            let cameras = planes.compactMap { $0.camera?.copy() }, angleMPRs = planes.map { NSNumber(value: $0.angleMPR) }
            // With the thickness of the slab, at the start of which the cameras are.
            return NSDictionary(objects: [string as Any, cameras, angleMPRs, NSNumber(value: ReconstructionSlab.inCameraUnits(_clippingRangeThickness, self.preferenceStore))],
                                forKeys: ["type" as NSString, "cameras" as NSString, "angleMPRs" as NSString, "slab" as NSString])
        } else if string == "curvedPath" {
            // With the window's other paths and their names: undone after another path was chosen, it goes back under its own.
            return NSDictionary(objects: [string as Any, _curvedPath?.copy() ?? NSNull(), pathLibrary.paths], forKeys: ["type" as NSString, "curvedPath" as NSString, "paths" as NSString])
        }

        return nil
    }

    @objc(executeUndo:)
    private dynamic func executeUndo(_ u: NSMutableArray!) {
        if (u?.count ?? 0) > 0 {
            let last = u.lastObject as? [String: Any]
            if (last?["type"] as? String) == "mprCamera" {
                let cameras = last?["cameras"] as? [Camera], angleMPRs = last?["angleMPRs"] as? [NSNumber]
                let slab = ReconstructionSlab.inCameraUnits(_clippingRangeThickness, self.preferenceStore), slabThen = (last?["slab"] as? NSNumber)?.doubleValue ?? slab
                for (index, plane) in [mprView1, mprView2, mprView3].enumerated() {
                    plane?.camera = cameras?[index]
                    // The thickness on screen stays too, about the middle of the slab of that time.
                    ReconstructionSlab.keepMiddle(of: plane?.camera, from: slabThen, to: slab)
                    plane?.camera?.movieIndexIn4D = Int(_curMovieIndex) // The phase on screen stays, whatever the entry's.
                    plane?.angleMPR = angleMPRs?[index].floatValue ?? 0
                }
                // The window stays too: the one the projections show, and so does their export, or the volume's.
                ReconstructionWindowLevel.giveToCameras(of: [mprView1, mprView2, mprView3], inVolumeRendering: _clippingRangeMode == 0)

                self.updateViewsAccordingToFrame(nil)
            } else if (last?["type"] as? String) == "curvedPath" {
                if let paths = last?["paths"] as? CurvedPathSet { pathLibrary.bringBack(paths) }
                self.curvedPath = (last?["curvedPath"] as? CPRCurvedPath)?.copy() as? CPRCurvedPath
                self.showChangedCurvedPath()
            }

            u.removeLastObject()
        }
    }

    @IBAction public override dynamic func redo(_ sender: Any!) {
        self.apply(lastEntryOf: redoQueue, keepingWhatItReplacesIn: undoQueue)
    }

    @IBAction public override dynamic func undo(_ sender: Any!) {
        self.apply(lastEntryOf: undoQueue, keepingWhatItReplacesIn: redoQueue)
    }

    /// What -undo: and -redo: do: the last entry of `queue` is applied, and the
    /// state it replaces goes on `other`; an empty queue beeps.
    private func apply(lastEntryOf queue: NSMutableArray?, keepingWhatItReplacesIn other: NSMutableArray?) {
        self.planePressEnded() // A press whose release never came (an image drag) goes on the queue first.
        while let deletion = queue?.lastObject as? ReconstructionROIDeletion {
            queue?.removeLastObject()
            if queue === undoQueue ? deletion.undo(in: self) : deletion.redo(in: self) { other?.add(deletion); return }
        }
        guard (queue?.count ?? 0) > 0 else { return NSSound.beep() }
        if let replaced = self.prepareObject(forUndo: (queue?.lastObject as? [String: Any])?["type"] as? String) { other?.add(replaced) }
        self.executeUndo(queue)
    }

    /// OSIWindowController's -removeLastItemFromUndoQueue, which only its .m
    /// declares: a method with its selector overrides it.
    @objc(removeLastItemFromUndoQueue)
    private dynamic func removeLastItemFromUndoQueue() {
        if (undoQueue?.count ?? 0) > 0 {
            undoQueue?.removeLastObject()
        }
    }

    public override dynamic func add(toUndoQueue string: String!) {
        // A wheel step during a press in a plane is the press's, whose entry has the cameras as it began.
        if string == "mprCamera" && pressInPlane != nil { return }
        self.pushUndoEntry(self.prepareObject(forUndo: string))
    }

    /// An entry on the undo queue, which keeps the last UndoQueueSize (none at 0).
    func pushUndoEntry(_ entry: Any?) {
        let size = self.preferenceStore[ReconstructionPreferences.undoQueueSize]
        if size <= 0 { return }
        if let entry { undoQueue?.add(entry) }
        // Something new to undo: what was undone before it is no longer what a redo would bring back. A press settles it at its end.
        if entry != nil && pressInPlane == nil { redoQueue?.removeAllObjects() }
        if (undoQueue?.count ?? 0) > size { undoQueue?.removeObject(at: 0) }
    }

    /// The path before an edit goes on the undo queue; the entry, or nil for a step of a scroll or of a drag that has one already.
    private func keepPathForUndo() -> AnyObject? {
        if pathSteps.goesOn(after: undoQueue?.lastObject as AnyObject?) { return nil }
        let entry = self.prepareObject(forUndo: "curvedPath") as AnyObject?
        self.pushUndoEntry(entry)
        pathSteps.began(with: undoQueue?.lastObject as AnyObject?)
        return entry
    }

    /// A plane's mouse down: the cameras as it began are the press's undo entry, which its mouse up puts
    /// on the queue only if the press moved them as the planes show (rotated, moved or zoomed a plane,
    /// scrolled it, windowed it in VR) and left no edit of the path to undo: a click that adds, inserts or
    /// moves a node of the curved path has the path's entry alone, though it moves the cross to the node;
    /// a click on a node that leaves it where it was, or a node the plane refuses, leaves the path as it
    /// was, and its entry goes. A press whose release never came ends at the next one or at Cmd-Z, and
    /// the wheel steps until then are its own.
    func planePressBegan() {
        self.planePressEnded()
        self.planeWheelSettle()
        pathSteps.end()
        pressInPlane = (self.prepareObject(forUndo: "mprCamera"), nil)
        queueTopAtPress = undoQueue?.lastObject as AnyObject?
    }

    /// A wheel step in a plane. A run of steps in one plane lasts until its redraw in full detail, 0.2 s after the last step, with
    /// nothing else put on the queue meanwhile, and leaves one entry, the cameras as its first step found them: an entry per event
    /// filled the queue with the depths a trackpad's scroll went through.
    func planeWheelStep(in plane: CPRMPRDCMView) {
        if pressInPlane != nil { return self.add(toUndoQueue: "mprCamera") } // The press's own.
        if let run = wheelRun, run.plane === plane, undoQueue?.lastObject as AnyObject? === run.entry { return }
        self.planeWheelSettle()
        self.add(toUndoQueue: "mprCamera")
        wheelRun = (plane, undoQueue?.lastObject as AnyObject?)
    }

    /// The redraw in full detail a run of wheel steps waits for, now. It is the one that centres the other planes on the plane
    /// scrolled: a press that came before it took their older cross and put the plane back where the run began.
    func planeWheelSettle() {
        guard let plane = wheelRun?.plane else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(delayedFullLODRendering(_:)), object: plane)
        self.delayedFullLODRendering(plane)
    }

    /// A plane's mouse up: the press's path entry goes if the path is as it was, and its cameras go on the queue if it moved them and edited no path.
    func planePressEnded() {
        guard let press = pressInPlane else { return }
        pressInPlane = nil
        defer { if undoQueue?.lastObject as AnyObject? !== queueTopAtPress { redoQueue?.removeAllObjects() } }
        if let pathEntry = press.pathEntry {
            let before = (pathEntry as? [String: Any])?["curvedPath"] as? CPRCurvedPath
            guard undoQueue?.lastObject as AnyObject? === pathEntry, let before, CPRController.sameNodes(before.nodes, _curvedPath?.nodes),
                  _curvedPath?.hasSameTransverseSections(as: before) == true else { return }
            undoQueue?.removeLastObject()
        }
        if self.camerasDiffer(press.cameras, self.prepareObject(forUndo: "mprCamera")) { self.pushUndoEntry(press.cameras) }
    }

    /// Whether two entries of the cameras show the three planes differently: a camera's place or slab moved by more than half a
    /// screen point (parallelScale / height world units, in the plane that shows them largest), a zoom that moved its plane's corners
    /// as much, its aim or a plane's lines turned by more than 0.05°, an angle read 360° away being the same, and in VR the window: the
    /// MIP, MinIP and Mean planes show their own. A still click at the cross's centre moves it a fraction of a point.
    private func camerasDiffer(_ entry: Any?, _ otherEntry: Any?) -> Bool {
        let entries = [entry, otherEntry].map { $0 as? [String: Any] }, planes = [mprView1, mprView2, mprView3], windowShown = _clippingRangeMode == 0 // VR
        let cameras = entries.map { $0?["cameras"] as? [Camera] ?? [] }, angles = entries.map { ($0?["angleMPRs"] as? [NSNumber] ?? []).map(\.floatValue) }
        let halfPoint = zip(cameras[0] + cameras[1], planes + planes).map { $0.parallelScale / Float($1?.bounds.height ?? 0) }.filter(\.isFinite).min() ?? 0
        func point(_ p: Point3D?) -> SIMD3<Float> { SIMD3(p?.x ?? 0, p?.y ?? 0, p?.z ?? 0) }
        func length(_ v: SIMD3<Float>) -> Float { (v * v).sum().squareRoot() }
        func turned(_ a: Float, _ b: Float) -> Bool { abs((a - b).remainder(dividingBy: 360)) > 0.05 }
        guard cameras[0].count == cameras[1].count, angles[0].count == angles[1].count else { return true }
        return zip(angles[0], angles[1]).contains { turned($0, $1) } || zip(zip(cameras[0], cameras[1]), planes).contains { pair, plane in
            let (c, d) = pair, cornerMove = abs(c.parallelScale - d.parallelScale) / d.parallelScale * Float(hypot(plane?.bounds.width ?? 0, plane?.bounds.height ?? 0)) / 2
            let moves: [Float] = [length(point(c.position) - point(d.position)), length(point(c.focalPoint) - point(d.focalPoint)),
                                  abs(c.clippingRangeNear - d.clippingRangeNear), abs(c.clippingRangeFar - d.clippingRangeFar)]
            let aims = [(point(c.focalPoint) - point(c.position), point(d.focalPoint) - point(d.position)), (point(c.viewUp), point(d.viewUp))]
            return moves.contains { $0 > halfPoint } || cornerMove > 0.5
                || aims.contains { length($0 / length($0) - $1 / length($1)) > 0.05 * .pi / 180 } || turned(c.viewAngle, d.viewAngle) || turned(c.eyeAngle, d.eyeAngle)
                || windowShown && zip([c.wl, c.ww], [d.wl, d.ww]).contains { abs($0 - $1) > 1e-4 * max(1, abs($0), abs($1)) }
        }
    }

    // MARK: - LOD

    @objc(bestRendering:)
    private dynamic func bestRendering(_ sender: Any!) {
        let savedLOD = _LOD

        self.lod = 1.0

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
        // Presets VIEWER Menu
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

    /// The presets changed or a window announced its window level: the menu is
    /// built again, under the name this window keeps. The name notified is
    /// that of whichever window announced, so it is not read.
    @objc(UpdateWLWWMenu:)
    public dynamic func UpdateWLWWMenu(_ note: Notification!) {
        self.wlwwPopup()?.menu?.removeAllItems()

        self.createWLWWMenuItems()

        for case let item as NSMenuItem in (self.wlwwMenuItems ?? NSArray()) {
            self.wlwwPopup()?.menu?.addItem(item)
        }

        self.wlwwPopup()?.setTitle(curWLWWMenu ?? "")
    }

    /// The name of the window level of this window's views: a view of the
    /// window tells it when a press or a preset's hot key ends in it.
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

        if curWLWWMenu as NSString? !== menuString as NSString? {
            curWLWWMenu = menuString
        }
    }

    /// The window of a name of the WL/WW menu, chosen there or by its hot key in a plane. The curved view and the
    /// sections show values in volume rendering too, and take it as their own.
    func applyWindow(named name: String!) {
        let first = pixListStorage[Int(_curMovieIndex)].object?.firstObject as? DCMPix
        let window = ReconstructionWindowLevel.window(named: name, of: first, in: self.preferenceStore)
        ReconstructionWindowLevel.apply(window, inVolumeRendering: _clippingRangeMode == 0, to: [mprView1, mprView2, mprView3])
        windowReformations(level: window.level, width: window.width)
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
            cprView?.setCLUT(nil, nil, nil)
            topTransverseView?.setCLUT(nil, nil, nil)
            middleTransverseView?.setCLUT(nil, nil, nil)
            bottomTransverseView?.setCLUT(nil, nil, nil)
            redrawEveryView()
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
                cprView?.setCLUT(nil, nil, nil)
                topTransverseView?.setCLUT(nil, nil, nil)
                middleTransverseView?.setCLUT(nil, nil, nil)
                bottomTransverseView?.setCLUT(nil, nil, nil)
                redrawEveryView()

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

                    cprView?.setCLUT(&red, &green, &blue)
                    topTransverseView?.setCLUT(&red, &green, &blue)
                    middleTransverseView?.setCLUT(&red, &green, &blue)
                    bottomTransverseView?.setCLUT(&red, &green, &blue)

                    redrawEveryView()

                    if str as NSString !== curCLUTMenu as NSString? {
                        curCLUTMenu = str
                    }
                }

                NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateCLUTMenu, object: curCLUTMenu, userInfo: nil)

                self.clutPopup()?.menu?.item(at: 0)?.title = curCLUTMenu ?? ""
            }
        }
    }

    /// The seven views with the colours or the table they were just given, over the image and the ROIs they have.
    private func redrawEveryView() {
        ReconstructionRedraw.redraw([mprView1, mprView2, mprView3])
        cprView?.redraw()
        ReconstructionRedraw.redraw([topTransverseView, middleTransverseView, bottomTransverseView])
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
        reformationOpacityTable = nil // The volume has it.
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
            //[thickSlab setOpacity:[NSArray array]];

            if curOpacityMenu as NSString? !== str as NSString? {
                curOpacityMenu = str
            }

            //lastMenuNotification = nil;
            NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateOpacityMenu, object: curOpacityMenu, userInfo: nil)

            self.opacityPopup()?.menu?.item(at: 0)?.title = str ?? ""

            mprView1?.pix?.transferFunction = nil
            mprView2?.pix?.transferFunction = nil
            mprView3?.pix?.transferFunction = nil

            reformationOpacityTable = nil
            redrawEveryView()
        } else {
            if let aOpacity = ReconstructionPreferences.preset(str, of: ImagePresetPreferences.opacityTables, in: self.preferenceStore) {
                //[thickSlab setOpacity:array];
                if curOpacityMenu as NSString? !== str as NSString? {
                    curOpacityMenu = str
                }

                //lastMenuNotification = nil;
                NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateOpacityMenu, object: curOpacityMenu, userInfo: nil)

                self.opacityPopup()?.menu?.item(at: 0)?.title = str ?? ""

                let table = OpacityTransferView.tableWith4096Entries(ReconstructionPreferences.pointTexts(aOpacity) as NSArray)

                mprView1?.pix?.transferFunction = table as Data
                mprView2?.pix?.transferFunction = table as Data
                mprView3?.pix?.transferFunction = table as Data

                reformationOpacityTable = table as Data
            }

            redrawEveryView()
        }
    }

    // MARK: - GUI ObjectController - Cocoa Bindings

    /// Also the getter of the clippingRangeThicknessInMm key CPR.xib binds.
    @objc(getClippingRangeThicknessInMm)
    public dynamic func getClippingRangeThicknessInMm() -> Float {
        return Float(mprView1?.vrView?.getClippingRangeThicknessInMm() ?? 0)
    }

    /// The setter of the clippingRangeThicknessInMm key CPR.xib binds.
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

        _curvedPath?.thickness = curvedPathSlabThickness()

        cprView?.orangeSlabThickness = _curvedPath?.thickness ?? 0
        cprView?.purpleSlabThickness = _curvedPath?.thickness ?? 0
        cprView?.blueSlabThickness = _curvedPath?.thickness ?? 0
        self.showCurvedPathInViews()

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
            windowReformations(level: 128, width: 256)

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
        cprView?.clippingRangeMode = CPRViewClippingRangeMode(_clippingRangeMode)
    }

    // MARK: - Export

    // KVC methods for export

    @objc public dynamic var exportSequenceNumberOfFrames: Int {
        var slabWidth: CGFloat
        var sliceInterval: CGFloat
        if self.exportSequenceType == CPRExportSequenceType(CPRCurrentOnlyExportSequenceType.rawValue) {
            // export current only, or 4D
            return 1
        } else if self.exportSequenceType == CPRExportSequenceType(CPRSeriesExportSequenceType.rawValue) {
            // export a series
            if self.exportSeriesType == CPRExportSeriesType(CPRRotationExportSeriesType.rawValue) {
                // a rotation
                return 1 > self.exportNumberOfRotationFrames ? 1 : self.exportNumberOfRotationFrames
            } else if self.exportSeriesType == CPRExportSeriesType(CPRSlabExportSeriesType.rawValue) {
//            if (self.exportSlabThinknessSameAsSlabThickness) {
//                slabWidth = [self getClippingRangeThicknessInMm];
//            } else {
                slabWidth = _exportSlabThickness
//            }

                if self.exportSliceIntervalSameAsVolumeSliceInterval {
                    sliceInterval = abs(cprView?.volumeData?.minPixelSpacing ?? 0)
                } else {
                    sliceInterval = abs(_exportSliceInterval)
                }

                // The frames are the planes the generator makes at that interval.
                return CurvedSlabSampling.planes(width: Double(slabWidth), step: Double(sliceInterval))
            } else if self.exportSeriesType == CPRExportSeriesType(CPRTransverseViewsExportSeriesType.rawValue) {
                let flattenedPath = _curvedPath?.bezierPath?.mutableCopy() as? N3MutableBezierPath
                flattenedPath?.subdivide(N3BezierDefaultSubdivideSegmentLength)
                flattenedPath?.flatten(N3BezierDefaultFlatness)

                let curveLength = Float(flattenedPath?.length() ?? 0)
                var requestCount = mprInt32(Double(CGFloat(curveLength) / self.exportTransverseSliceInterval))
                requestCount &+= 1

                return Int(requestCount)
            }
        }

        debugAssert(false)

        return 0
    }

    /// -setExportSequenceType:
    private func setExportSequenceTypeValue(_ newExportSequenceType: CPRExportSequenceType) {
        debugAssert(newExportSequenceType == CPRExportSequenceType(CPRCurrentOnlyExportSequenceType.rawValue) || newExportSequenceType == CPRExportSequenceType(CPRSeriesExportSequenceType.rawValue))
        if _exportSequenceType != newExportSequenceType {
            self.willChangeValue(forKey: "exportSequenceNumberOfFrames")
            _exportSequenceType = newExportSequenceType
            self.didChangeValue(forKey: "exportSequenceNumberOfFrames")

            cprView?.needsDisplay = true
        }
    }

    /// -setExportNumberOfRotationFrames:
    private func setExportNumberOfRotationFramesValue(_ newExportNumberOfRotationFrames: Int) {
        if _exportNumberOfRotationFrames != newExportNumberOfRotationFrames {
            self.willChangeValue(forKey: "exportSequenceNumberOfFrames")
            _exportNumberOfRotationFrames = newExportNumberOfRotationFrames
            self.didChangeValue(forKey: "exportSequenceNumberOfFrames")
        }
    }

    /// -setExportSeriesType:
    private func setExportSeriesTypeValue(_ newExportSeriesType: CPRExportSeriesType) {
        debugAssert(newExportSeriesType == CPRExportSeriesType(CPRRotationExportSeriesType.rawValue) || newExportSeriesType == CPRExportSeriesType(CPRSlabExportSeriesType.rawValue) || newExportSeriesType == CPRExportSeriesType(CPRTransverseViewsExportSeriesType.rawValue))
        if _exportSeriesType != newExportSeriesType {
            self.willChangeValue(forKey: "exportSequenceNumberOfFrames")
            _exportSeriesType = newExportSeriesType

            if _exportSeriesType == CPRExportSeriesType(CPRSlabExportSeriesType.rawValue) {
                self.exportImageFormat = CPRExportImageFormat(CPR16BitExportImageFormat.rawValue)
            }

            if _exportSeriesType == CPRExportSeriesType(CPRTransverseViewsExportSeriesType.rawValue) {
                self.exportImageFormat = CPRExportImageFormat(CPR16BitExportImageFormat.rawValue)
            }

            if _exportSeriesType != CPRExportSeriesType(CPRSlabExportSeriesType.rawValue) {
                self.exportSlabThickness = 0
            }

            self.didChangeValue(forKey: "exportSequenceNumberOfFrames")

            cprView?.needsDisplay = true
        }
    }

    /// -setExportSlabThickness:
    private func setExportSlabThicknessValue(_ newExportSlabThickness: CGFloat) {
        if _exportSlabThickness != newExportSlabThickness {
            self.willChangeValue(forKey: "exportSequenceNumberOfFrames")
            _exportSlabThickness = newExportSlabThickness
            self.didChangeValue(forKey: "exportSequenceNumberOfFrames")
        }

        mprView1?.needsDisplay = true
        mprView2?.needsDisplay = true
        mprView3?.needsDisplay = true
    }

    /// -setExportSliceInterval:
    private func setExportSliceIntervalValue(_ newExportSliceInterval: CGFloat) {
        var isSame: Bool

        isSame = self.exportSliceIntervalSameAsVolumeSliceInterval
        if _exportSliceInterval != newExportSliceInterval {
            if !isSame {
                self.willChangeValue(forKey: "exportSequenceNumberOfFrames")
            }
            _exportSliceInterval = abs(newExportSliceInterval)
            if !isSame {
                self.didChangeValue(forKey: "exportSequenceNumberOfFrames")
            }

            self.exportSeriesType = CPRExportSeriesType(CPRSlabExportSeriesType.rawValue)
        }
    }

    /// -setExportTransverseSliceInterval:
    private func setExportTransverseSliceIntervalValue(_ newExportSliceInterval: CGFloat) {
        if _exportTransverseSliceInterval != newExportSliceInterval {
            self.willChangeValue(forKey: "exportSequenceNumberOfFrames")

            _exportTransverseSliceInterval = newExportSliceInterval

            cprView?.needsDisplay = true

            self.didChangeValue(forKey: "exportSequenceNumberOfFrames")
        }
    }

//- (void)setExportSlabThinknessSameAsSlabThickness:(BOOL)newExportSlabThinknessSameAsSlabThickness
//{
//    ... (disabled, as before)
//}

    /// -setExportSliceIntervalSameAsVolumeSliceInterval:
    private func setExportSliceIntervalSameAsVolumeSliceIntervalValue(_ newExportSliceIntervalSameAsVolumeSliceInterval: Bool) {
        if _exportSliceIntervalSameAsVolumeSliceInterval != newExportSliceIntervalSameAsVolumeSliceInterval {
            self.willChangeValue(forKey: "exportSequenceNumberOfFrames")
            _exportSliceIntervalSameAsVolumeSliceInterval = newExportSliceIntervalSameAsVolumeSliceInterval
            if _exportSliceIntervalSameAsVolumeSliceInterval {
                self.exportSliceInterval = abs(cprView?.volumeData?.minPixelSpacing ?? 0)
            }

            self.exportSeriesType = CPRExportSeriesType(CPRSlabExportSeriesType.rawValue)

            self.didChangeValue(forKey: "exportSequenceNumberOfFrames")
        }
    }

//- (void) setDcmBatchReverse: (BOOL) v ... - (NSString*) getDcmToString
//    (disabled, as before)

    @objc(selectedView)
    public dynamic func selectedView() -> CPRMPRDCMView! {
        return self.selectedViewOnlyMPRView(true) as? CPRMPRDCMView
    }

    @objc(selectedViewOnlyMPRView:)
    public dynamic func selectedViewOnlyMPRView(_ onlyMPRView: Bool) -> Any! {
        var v: AnyObject? = nil

        if self.window?.firstResponder === mprView1 {
            v = mprView1
        }
        if self.window?.firstResponder === mprView2 {
            v = mprView2
        }
        if self.window?.firstResponder === mprView3 {
            v = mprView3
        }
        if onlyMPRView == false && self.window?.firstResponder === cprView {
            v = cprView
        }
        if onlyMPRView == false && self.window?.firstResponder === topTransverseView {
            v = topTransverseView
        }
        if onlyMPRView == false && self.window?.firstResponder === middleTransverseView {
            v = middleTransverseView
        }
        if onlyMPRView == false && self.window?.firstResponder === bottomTransverseView {
            v = bottomTransverseView
        }

        if onlyMPRView {
            if v == nil {
                v = mprView3
            }
        } else {
            if v == nil {
                v = cprView
            }
        }

        return v
    }

    @objc(isPlaneMeasurable)
    private dynamic func isPlaneMeasurable() -> Bool {
        if _cprType == CPRType(CPRStretchedType.rawValue) {
            return true
        }

        if _cprType == CPRType(CPRStraightenedType.rawValue) {
            return cprView?.curvedPath?.isPlaneMeasurable() ?? false
        }

        return false
    }

    private func captureCPR(_ exporter: DICOMExport?, size: Int32, includeTransverse: Bool) -> String? {
        CPRCapture(reformation: cprView?.reformationView() as? DCMView,
                   sections: [topTransverseView, middleTransverseView, bottomTransverseView])
            .write(through: exporter, size: size, includeTransverse: includeTransverse,
                   exportsGeometry: !includeTransverse && isPlaneMeasurable())
    }

    @IBAction @objc(endDCMExportSettings:)
    public dynamic func endDCMExportSettings(_ sender: Any!) {
        var exportWidth: UInt
        var exportHeight: UInt
        var windowWidth: Float = 0
        var windowLevel: Float = 0
        var orientation = [Float](repeating: 0, count: 6)
        var origin = [Float](repeating: 0, count: 3)
        var requestStraightened: CPRStraightenedGeneratorRequest? = nil
        var requestStretched: CPRStretchedGeneratorRequest? = nil
        var curvedVolumeData: CPRVolumeData? = nil
        var imageRep: CPRUnsignedInt16ImageRep?
        var dataPtr: UnsafeMutablePointer<UInt8>?
        var dicomExport: DICOMExport?
        var angle: CGFloat = 0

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

        cprView?.getWLWW(&windowLevel, &windowWidth)
        let firstPix = pixListStorage[Int(_curMovieIndex)].object?.firstObject as? DCMPix
        let exportCT = firstPix?.modalityString == "CT" && firstPix?.calculatedUnit == nil // the ratios of a normalized CT have fractions
        /// [imageRep unsignedInt16Data], as the unsigned char pointer it was cast to.
        func bytes(_ imageRep: CPRUnsignedInt16ImageRep?) -> UnsafeMutablePointer<UInt8>? {
            return imageRep?.unsignedInt16Data().map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: UInt8.self) }
        }

        /// The slab and the projection the curved view shows, for the 16-bit image that
        /// stands for it: without them the export was the curve's one plane at any thickness.
        func setShownSlab(straightened: CPRStraightenedGeneratorRequest? = nil, stretched: CPRStretchedGeneratorRequest? = nil) {
            for request in [straightened, stretched] as [CPRGeneratorRequest?] {
                request?.interpolationMode = self.selectedInterpolationMode
                request?.slabWidth = self._curvedPath?.thickness ?? 0
                request?.slabSampleDistance = 0
            }
            straightened?.projectionMode = CPRProjectionMode(self._clippingRangeMode)
            stretched?.projectionMode = CPRProjectionMode(self._clippingRangeMode)
        }

        /// The projection of a stretched request, as the former code set it.
        func setStretchedProjection(_ request: CPRStretchedGeneratorRequest?, angle: CGFloat) {
            let curveDirection = N3VectorSubtract(self._curvedPath?.bezierPath?.vectorAtEnd() ?? N3Vector(), self._curvedPath?.bezierPath?.vectorAtStart() ?? N3Vector())
            let baseNormalVector = N3VectorNormalize(N3VectorCrossProduct(self._curvedPath?.baseDirection ?? N3Vector(), curveDirection))

            request?.projectionNormal = N3VectorApplyTransform(baseNormalVector, N3AffineTransformMakeRotationAroundVector(angle, curveDirection))
            request?.midHeightPoint = N3VectorLerp(self._curvedPath?.bezierPath?.topBoundingPlane(forNormal: request?.projectionNormal ?? N3Vector()).point ?? N3Vector(),
                                                   self._curvedPath?.bezierPath?.bottomBoundingPlane(forNormal: request?.projectionNormal ?? N3Vector()).point ?? N3Vector(), 0.5)
        }

        if tag != 0 {
            var producedFiles: [String] = []

            /// Hands the export a 16-bit slice of the volume generated last; false, once said, without one.
            func readSlice(_ slice: UInt) -> Bool {
                imageRep = curvedVolumeData?.unsignedInt16ImageRepForSlice(at: slice, exportCT: exportCT)
                dataPtr = bytes(imageRep)
                guard dataPtr != nil else {
                    ViewSecondaryCapture.reportFailure()
                    return false
                }
                dicomExport?.setPixelData(dataPtr, samplesPerPixel: 1, bitsPerSample: 16, width: Int(bitPattern: exportWidth), height: Int(bitPattern: exportHeight))
                dicomExport?.setOffset(mprInt32(Double(imageRep?.offset ?? 0)))
                dicomExport?.setSlope(Float(imageRep?.slope ?? 1))
                dicomExport?.setSigned(false)
                dicomExport?.valuesAreSUV = firstPix?.valuesAreSUV ?? false; dicomExport?.setUnit(of: [firstPix])
                dicomExport?.setDefaultWindow(width: windowWidth, level: windowLevel)
                return true
            }

            /// Writes the slice handed to the export; false, once said, when it was not written.
            func writeSlice() -> Bool {
                guard let f = dicomExport?.writeDCMFile(nil) else {
                    ViewSecondaryCapture.reportFailure()
                    return false
                }
                producedFiles.append(f)
                return true
            }

            /// Writes a slice of the curved view, turned and spaced as the view is.
            func writeCurvedSlice(_ slice: UInt) -> Bool {
                guard readSlice(slice) else { return false }
                if self.viewsPosition == ViewsPosition(VerticalPosition.rawValue) { dicomExport?.rotateRawDataBy90degrees = true }
                if self.isPlaneMeasurable() { dicomExport?.setPixelSpacing(Float(imageRep?.pixelSpacingX ?? 0), Float(imageRep?.pixelSpacingY ?? 0)) }
                return writeSlice()
            }

            dicomExport = DICOMExport()

            dicomExport?.setSeriesDescription(self.exportSeriesName)
            dicomExport?.setSeriesNumber(9983)

            if self.exportImageFormat == CPRExportImageFormat(CPR8BitRGBExportImageFormat.rawValue) {
                dicomExport?.setModalityAsSource(false)
            } else {
                dicomExport?.setModalityAsSource(true)
            }

            dicomExport?.setSourceFile((pixListStorage[Int(_curMovieIndex)].object?.lastObject as? DCMPix)?.srcFile)

            if self.viewsPosition == ViewsPosition(VerticalPosition.rawValue) {
                exportWidth = cUInt(Double(NSHeight(cprView?.bounds ?? NSZeroRect)))
                exportHeight = cUInt(Double(NSWidth(cprView?.bounds ?? NSZeroRect)))
            } else {
                exportWidth = cUInt(Double(NSWidth(cprView?.bounds ?? NSZeroRect)))
                exportHeight = cUInt(Double(NSHeight(cprView?.bounds ?? NSZeroRect)))
            }

            if self.exportSeriesType == CPRExportSeriesType(CPRTransverseViewsExportSeriesType.rawValue) && self.exportSequenceType != CPRExportSequenceType(CPRCurrentOnlyExportSequenceType.rawValue) {
                exportWidth = cUInt(Double(NSWidth(middleTransverseView?.bounds ?? NSZeroRect)))
                exportHeight = cUInt(Double(NSHeight(middleTransverseView?.bounds ?? NSZeroRect)))
            }

            var resizeImage: Int32 = 0

            let copyDisplayCrossLines = cprView?.displayCrossLines ?? false
            let copyDisplayTransverseLines = cprView?.displayTransverseLines ?? false
            let copyDisplayMousePosition = self.displayMousePosition

            cprView?.displayInfo = CPRDisplayInfo()
            cprView?.displayCrossLines = false
            self.displayMousePosition = false

            let includeTransverse = self.preferenceStore[ReconstructionPreferences.cprExportIncludesAllViews]
            if !includeTransverse {
                cprView?.displayTransverseLines = false
            }

            if self.exportImageFormat == CPRExportImageFormat(CPR16BitExportImageFormat.rawValue) {
                switch self.preferenceStore[ReconstructionPreferences.exportMatrixFor3D] {
                case 1:
                    exportHeight = 512
                    exportWidth = exportHeight
                    resizeImage = 512
                case 2:
                    exportHeight = 768
                    exportWidth = exportHeight
                    resizeImage = 768
                default:
                    break
                }
            }

            dicomExport?.rotateRawDataBy90degrees = false

            // CURRENT image only
            if self.exportSequenceType == CPRExportSequenceType(CPRCurrentOnlyExportSequenceType.rawValue) {
                if self.exportImageFormat == CPRExportImageFormat(CPR16BitExportImageFormat.rawValue) {
                    if _cprType == CPRType(CPRStraightenedType.rawValue) {
                        requestStraightened = CPRStraightenedGeneratorRequest()
                        requestStraightened?.pixelsWide = exportWidth
                        requestStraightened?.pixelsHigh = exportHeight
                        requestStraightened?.bezierPath = _curvedPath?.bezierPath
                        requestStraightened?.initialNormal = _curvedPath?.initialNormal ?? N3Vector()
                        setShownSlab(straightened: requestStraightened)

                        curvedVolumeData = CPRGenerator.synchronousRequestVolume(requestStraightened, volumeData: cprView?.volumeData)
                    } else {
                        requestStretched = CPRStretchedGeneratorRequest()
                        requestStretched?.pixelsWide = exportWidth
                        requestStretched?.pixelsHigh = exportHeight
                        requestStretched?.bezierPath = _curvedPath?.bezierPath
                        setShownSlab(stretched: requestStretched)

                        setStretchedProjection(requestStretched, angle: _curvedPath?.angle ?? 0)

                        curvedVolumeData = CPRGenerator.synchronousRequestVolume(requestStretched, volumeData: cprView?.volumeData)
                    }

                    if curvedVolumeData != nil {
                        _ = writeCurvedSlice(0)
                    }
                } else { // CPR8BitRGBExportImageFormat
                    if let path = captureCPR(dicomExport, size: resizeImage, includeTransverse: includeTransverse) {
                        producedFiles.append(path)
                    }
                }
            } else if self.exportSequenceType == CPRExportSequenceType(CPRSeriesExportSequenceType.rawValue) { // A 3D rotation or batch sequence
                dicomExport = DICOMExport()
                dicomExport?.setSeriesDescription(self.exportSeriesName)
                dicomExport?.setSeriesNumber(8930 + Window3DController.horos_calendarMinuteOfHourPlusSecondOfMinute())
                dicomExport?.setSourceFile((pixListStorage[Int(_curMovieIndex)].object?.lastObject as? DCMPix)?.srcFile)

                if self.exportImageFormat == CPRExportImageFormat(CPR8BitRGBExportImageFormat.rawValue) {
                    dicomExport?.setModalityAsSource(false)
                } else {
                    dicomExport?.setModalityAsSource(true)
                }

                if self.exportSeriesType == CPRExportSeriesType(CPRRotationExportSeriesType.rawValue) { // 3D rotation
                    let start = NSDate.timeIntervalSinceReferenceDate

                    if _cprType == CPRType(CPRStraightenedType.rawValue) {
                        requestStraightened = CPRStraightenedGeneratorRequest()
                        requestStraightened?.pixelsWide = exportWidth
                        requestStraightened?.pixelsHigh = exportHeight
                        requestStraightened?.bezierPath = _curvedPath?.bezierPath
                        requestStraightened?.initialNormal = _curvedPath?.initialNormal ?? N3Vector()
                        setShownSlab(straightened: requestStraightened)
                    } else {
                        requestStretched = CPRStretchedGeneratorRequest()
                        requestStretched?.pixelsWide = exportWidth
                        requestStretched?.pixelsHigh = exportHeight
                        requestStretched?.bezierPath = _curvedPath?.bezierPath
                        setShownSlab(stretched: requestStretched)

                        setStretchedProjection(requestStretched, angle: _curvedPath?.angle ?? 0)
                    }

                    let initialAngle = _curvedPath?.angle ?? 0
                    // Only the capture views need to rotate. Neither the editable
                    // path nor its undo queue participates in this presentation.
                    let rotationPath = self.exportImageFormat == CPRExportImageFormat(CPR8BitRGBExportImageFormat.rawValue)
                        ? _curvedPath?.copy() as? CPRCurvedPath : nil
                    func present(_ path: CPRCurvedPath?) {
                        cprView?.curvedPath = path
                        for section in [topTransverseView, middleTransverseView, bottomTransverseView] {
                            section?.curvedPath = path
                        }
                        cprView?.waitUntilPixUpdate()
                    }
                    let putROIsBack = rotationPath == nil ? [] : [topTransverseView, middleTransverseView, bottomTransverseView].compactMap { $0?.lendROICopies() }
                    defer {
                        if rotationPath != nil { present(_curvedPath) }
                        for putBack in putROIsBack { putBack() }
                    }

                    let progress = Wait(string: NSLocalizedString("Creating series", comment: ""))
                    progress?.showWindow(self)
                    progress?.setCancel(true)
                    progress?.progress()?.maxValue = Double(self.exportSequenceNumberOfFrames)

                    var i: Int32 = 0
                    while Int(i) < self.exportSequenceNumberOfFrames {
                        var stop = false

                        autoreleasepool {
                            do {
                                try HorosObjCException.perform {
                                    if self.exportRotationSpan == CPRExportRotationSpan(CPR180ExportRotationSpan.rawValue) {
                                        angle = (CGFloat(i) / CGFloat(self.exportSequenceNumberOfFrames)) * CGFloat.pi
                                    } else {
                                        angle = (CGFloat(i) / CGFloat(self.exportSequenceNumberOfFrames)) * 2.0 * CGFloat.pi
                                    }

                                    if self.exportImageFormat == CPRExportImageFormat(CPR16BitExportImageFormat.rawValue) {
                                        if self._cprType == CPRType(CPRStraightenedType.rawValue) {
                                            requestStraightened?.initialNormal = N3VectorApplyTransform(self._curvedPath?.initialNormal ?? N3Vector(), N3AffineTransformMakeRotationAroundVector(angle, self._curvedPath?.bezierPath?.tangentAtStart() ?? N3Vector()))

                                            curvedVolumeData = CPRGenerator.synchronousRequestVolume(requestStraightened, volumeData: self.cprView?.volumeData)
                                        } else {
                                            setStretchedProjection(requestStretched, angle: initialAngle + angle)

                                            curvedVolumeData = CPRGenerator.synchronousRequestVolume(requestStretched, volumeData: self.cprView?.volumeData)
                                        }

                                        if curvedVolumeData != nil {
                                            if !writeCurvedSlice(0) { stop = true }
                                        }
                                    } else { // CPR8BitRGBExportImageFormat
                                        guard let rotationPath else {
                                            ViewSecondaryCapture.reportFailure()
                                            stop = true
                                            return
                                        }
                                        rotationPath.angle = initialAngle + angle
                                        present(rotationPath)

                                        guard let path = self.captureCPR(dicomExport, size: resizeImage, includeTransverse: includeTransverse) else {
                                            stop = true
                                            return
                                        }
                                        producedFiles.append(path)
                                    }
                                }
                            } catch {
                                NSLog("%@", exceptionArg(error))
                            }
                        }
                        if stop {
                            break
                        }

                        progress?.increment(by: 1)
                        if progress?.aborted() ?? false {
                            break
                        }
                        i += 1
                    }

                    progress?.close()
                    // [progress autorelease]: Swift releases it.

                    NSLog("Export Rotation: %f", Double(Float(NSDate.timeIntervalSinceReferenceDate - start)))
                } else if self.exportSeriesType == CPRExportSeriesType(CPRSlabExportSeriesType.rawValue) {
                    let progress = Wait(string: NSLocalizedString("Creating series", comment: ""))
                    progress?.showWindow(self)
                    progress?.setCancel(true)
                    progress?.progress()?.maxValue = Double(self.exportSequenceNumberOfFrames)

                    if _cprType == CPRType(CPRStraightenedType.rawValue) {
                        requestStraightened = CPRStraightenedGeneratorRequest()
                        requestStraightened?.interpolationMode = self.selectedInterpolationMode
                        requestStraightened?.pixelsWide = exportWidth
                        requestStraightened?.pixelsHigh = exportHeight
                        if self.exportSequenceNumberOfFrames > 1 {
                            //					if (self.exportSlabThinknessSameAsSlabThickness)
                            //						requestStraightened.slabWidth = [self getClippingRangeThicknessInMm];
                            //					else
                            requestStraightened?.slabWidth = _exportSlabThickness

                            if self.exportSliceIntervalSameAsVolumeSliceInterval {
                                requestStraightened?.slabSampleDistance = cprView?.volumeData?.minPixelSpacing ?? 0
                            } else {
                                requestStraightened?.slabSampleDistance = self.exportSliceInterval
                            }
                        }
                        requestStraightened?.bezierPath = _curvedPath?.bezierPath
                        requestStraightened?.initialNormal = _curvedPath?.initialNormal ?? N3Vector()
                        curvedVolumeData = CPRGenerator.synchronousRequestVolume(requestStraightened, volumeData: cprView?.volumeData)
                    } else {
                        requestStretched = CPRStretchedGeneratorRequest()
                        requestStretched?.interpolationMode = self.selectedInterpolationMode
                        requestStretched?.pixelsWide = exportWidth
                        requestStretched?.pixelsHigh = exportHeight
                        if self.exportSequenceNumberOfFrames > 1 {
                            //					if (self.exportSlabThinknessSameAsSlabThickness)
                            //						requestStretched.slabWidth = [self getClippingRangeThicknessInMm];
                            //					else
                            requestStretched?.slabWidth = _exportSlabThickness

                            if self.exportSliceIntervalSameAsVolumeSliceInterval {
                                requestStretched?.slabSampleDistance = cprView?.volumeData?.minPixelSpacing ?? 0
                            } else {
                                requestStretched?.slabSampleDistance = self.exportSliceInterval
                            }
                        }
                        requestStretched?.bezierPath = _curvedPath?.bezierPath

                        setStretchedProjection(requestStretched, angle: _curvedPath?.angle ?? 0)

                        curvedVolumeData = CPRGenerator.synchronousRequestVolume(requestStretched, volumeData: cprView?.volumeData)
                    }

                    if curvedVolumeData != nil {
                        var i: Int32 = 0
                        while Int(i) < self.exportSequenceNumberOfFrames {
                            var stop = false

                            autoreleasepool {
                                //						if (self.exportImageFormat == CPR16BitExportImageFormat)
                                do {
                                    try HorosObjCException.perform {
                                        let z = self.exportReverseSliceOrder ? self.exportSequenceNumberOfFrames - Int(i) - 1 : Int(i)
                                        if !writeCurvedSlice(UInt(z)) { stop = true }
                                    }
                                } catch {
                                    NSLog("%@", exceptionArg(error))
                                }
                            }
                            if stop {
                                break
                            }

                            progress?.increment(by: 1)
                            if progress?.aborted() ?? false {
                                break
                            }
                            i += 1
                        }
                    }
                    progress?.close()
                    // [progress autorelease]: Swift releases it.
                } else if self.exportSeriesType == CPRExportSeriesType(CPRTransverseViewsExportSeriesType.rawValue) {
                    let progress = Wait(string: NSLocalizedString("Creating series", comment: ""))
                    progress?.showWindow(self)
                    progress?.setCancel(true)
                    progress?.progress()?.maxValue = Double(self.exportSequenceNumberOfFrames)

                    let requests = _curvedPath?.transverseSliceRequests(forSpacing: self.exportTransverseSliceInterval, outputWidth: exportWidth, outputHeight: exportHeight,
                                                                        mmWide: CGFloat(Double(middleTransverseView?.curDCM?.pwidth ?? 0) * (middleTransverseView?.curDCM?.pixelSpacingX ?? 0)))

                    for case let r as CPRObliqueSliceGeneratorRequest in requests ?? NSArray() {
                        var stop = false

                        autoreleasepool {
                            do {
                                try HorosObjCException.perform {
                                    r.interpolationMode = self.selectedInterpolationMode
                                    curvedVolumeData = CPRGenerator.synchronousRequestVolume(r, volumeData: self.cprView?.volumeData)
                                    if curvedVolumeData != nil {
                                        guard readSlice(0) else {
                                            stop = true
                                            return
                                        }
                                        dicomExport?.setPixelSpacing(Float(imageRep?.pixelSpacingX ?? 0), Float(imageRep?.pixelSpacingY ?? 0))

                                        imageRep?.getOrientation(&orientation)
                                        origin[0] = Float(imageRep?.originX ?? 0)
                                        origin[1] = Float(imageRep?.originY ?? 0)
                                        origin[2] = Float(imageRep?.originZ ?? 0)

                                        dicomExport?.setOrientation(&orientation)
                                        dicomExport?.setPosition(&origin)
                                        dicomExport?.writeNextAsPlaneOfItsOwn() // a section across the path, not the source slice
                                        if !writeSlice() { stop = true }
                                    }
                                }
                            } catch {
                                NSLog("%@", exceptionArg(error))
                            }
                        }
                        if stop {
                            break
                        }

                        progress?.increment(by: 1)
                        if progress?.aborted() ?? false {
                            break
                        }
                    }
                    progress?.close()
                    // [progress autorelease]: Swift releases it.
                }
            }

            if !quicktimeExportMode && !producedFiles.isEmpty {
                GeneratedSeriesImport.process.add(producedFiles)
            }

            cprView?.displayCrossLines = copyDisplayCrossLines
            cprView?.displayInfo = _displayInfo
            self.displayMousePosition = copyDisplayMousePosition
            cprView?.displayTransverseLines = copyDisplayTransverseLines
        }
//		[self setLOD: savedLOD];

//		[[NSUserDefaults standardUserDefaults] setInteger: dcmMode forKey: @"lastMPRdcmExportMode"];

//		mprView1.camera = c1;
//		mprView2.camera = c2;
//		mprView3.camera = c3;

//		[self updateViewsAccordingToFrame: nil];

        qtFileArray = nil
        quicktimeExportMode = false
        self.exportSlabThickness = 0
        self.exportTransverseSliceInterval = 0
    }

    @objc(imageForFrame:maxFrame:)
    private dynamic func image(forFrame cur: NSNumber!, maxFrame max: NSNumber!) -> NSImage! {
        return qtFileArray?.object(at: Int(cur?.int32Value ?? 0)) as? NSImage
    }

    @objc(exportDICOMFile:)
    private dynamic func exportDICOMFile(_ sender: Any!) {
        guard reconstructionSource?.allowsVolumeOperation() != false else { return }
        if quicktimeWindow?.isVisible ?? false {
            return
        }
        if dcmWindow?.isVisible ?? false {
            return
        }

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

        self.exportSlabThickness = CGFloat(abs(self.getClippingRangeThicknessInMm()))
        self.exportSliceInterval = abs(cprView?.volumeData?.minPixelSpacing ?? 0)
        self.exportTransverseSliceInterval = abs(_curvedPath?.transverseSectionSpacing ?? 0)
        self.exportNumberOfRotationFrames = 50

        if _clippingRangeThickness <= 3 {
            self.exportSliceIntervalSameAsVolumeSliceInterval = false
        } else {
//		self.exportSlabThinknessSameAsSlabThickness = YES;
            self.exportSliceIntervalSameAsVolumeSliceInterval = true
        }

        self.exportImageFormat = CPRExportImageFormat(CPR8BitRGBExportImageFormat.rawValue)

        if quicktimeExportMode {
            if self.exportSequenceType == CPRExportSequenceType(CPRCurrentOnlyExportSequenceType.rawValue) { // Current Image is not supported for Quicktime Export
                self.exportSequenceType = CPRExportSequenceType(CPRSeriesExportSequenceType.rawValue)
            }
        }

        if self.getMovieDataAvailable() == false && self.exportSequenceType == CPRExportSequenceType(CPRSeriesExportSequenceType.rawValue) {
            self.exportSequenceType = CPRExportSequenceType(CPRCurrentOnlyExportSequenceType.rawValue)
        }
    }

//- (void) exportQuicktime:(id) sender ... - (void) displayFromToSlices
//    (disabled, as before)

    /// -setExportImageFormat:
    private func setExportImageFormatValue(_ f: Int) {
        _exportImageFormat = f

        if _exportImageFormat == CPRExportImageFormat(CPR16BitExportImageFormat.rawValue) {
            self.preferenceStore.set(false, for: ReconstructionPreferences.cprExportIncludesAllViews)
        }

        if _exportImageFormat == CPRExportImageFormat(CPR8BitRGBExportImageFormat.rawValue) {
            if self.exportSeriesType == CPRExportSeriesType(CPRSlabExportSeriesType.rawValue) {
                self.exportSeriesType = CPRExportSeriesType(CPRRotationExportSeriesType.rawValue)
            }

            if self.exportSeriesType == CPRExportSeriesType(CPRTransverseViewsExportSeriesType.rawValue) {
                self.exportSeriesType = CPRExportSeriesType(CPRRotationExportSeriesType.rawValue)
            }

            self.preferenceStore.set(0, for: ReconstructionPreferences.exportMatrixFor3D)
        }
    }

//- (void) setDcmSeriesMode: (int) f ... - (void) setDcmSameIntervalAndThickness: (BOOL) f
//    (disabled, as before)

    // The image exports all take the view the user selected, the curved and
    // transverse views too, as the JPEG export did; e-mail, Photos and
    // TIFF took only the MPR views, and the third one without a selection.
    @objc(sendMail:)
    private dynamic func sendMail(_ sender: Any!) {
        let im = nsimageOf(self.selectedViewOnlyMPRView(false))

        self.sendMailImage(im)
    }

    @objc(exportJPEG:)
    private dynamic func exportJPEG(_ sender: Any!) {
        let panel = NSSavePanel()

        panel.canSelectHiddenExtension = true
        panel.allowedContentTypes = [UTType(filenameExtension: "jpg")!]
        panel.nameFieldStringValue = NSLocalizedString("Curved MPR Image", comment: "")
        if !["jpg", "jpeg"].contains((panel.nameFieldStringValue as NSString).pathExtension.lowercased()) {
            panel.nameFieldStringValue += ".jpg"
        }

        panel.begin { result in
            if result != .OK {
                return
            }

            guard let url = panel.url else { return }
            PictureFileExport.save(nsimageOf(self.selectedViewOnlyMPRView(false)), as: .jpeg, to: url,
                                   opensFile: self.preferenceStore[ReconstructionPreferences.opensViewer])
        }
    }

    @objc(export2iPhoto:)
    private dynamic func export2iPhoto(_ sender: Any!) {
        let representations = nsimageOf(self.selectedViewOnlyMPRView(false))?.representations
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
            PictureFileExport.save(nsimageOf(self.selectedViewOnlyMPRView(false)), as: .tiff, to: url,
                                   opensFile: self.preferenceStore[ReconstructionPreferences.opensViewer])
        }
    }

//- (int)dcmBatchNumberOfFrames
//    (disabled, as before)

    // MARK: - Path Loading And Saving

    // Image files and PDFs from another application become new series of the
    // study, as in every window opened from a 2D viewer (ViewerFileDropTarget);
    // any other drop is answered here as before, for the file of a curved
    // path: the generic operation, when the source offers it.

    @objc(draggingEntered:)
    override dynamic func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        ViewerFileDropTarget.operation(for: sender, on: self) ?? (sender.draggingSourceOperationMask.contains(.generic) ? .generic : [])
    }

    @objc(draggingUpdated:)
    override dynamic func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        ViewerFileDropTarget.operation(for: sender, on: self) ?? (sender.draggingSourceOperationMask.contains(.generic) ? .generic : [])
    }

    @objc(prepareForDragOperation:)
    private dynamic func prepareForDragOperation(_ sender: NSDraggingInfo!) -> Bool {
        return true
    }

    @objc(performDragOperation:)
    override dynamic func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let taken = ViewerFileDropTarget.perform(sender, on: self) {
            return taken
        }
        let paste = sender.draggingPasteboard
        let types = [filenamesPboardType]
        let desiredType = paste.availableType(from: types)

        if desiredType == filenamesPboardType {
            let fileArray = paste.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? NSArray

            for case let file as String in fileArray ?? NSArray() {
                if (file as NSString).pathExtension == "curvedPath" {
                    pathLibrary.open(file)

                    return true
                }
            }
        }

        return false
    }

    @IBAction @objc(saveBezierPath:)
    public dynamic func saveBezierPath(_ sender: Any!) {
        let sPanel = NSSavePanel()
        sPanel.allowedContentTypes = [UTType(filenameExtension: "curvedPath")!]
        sPanel.nameFieldStringValue = ((viewer2D?.currentStudy()?.value(forKey: "name") as? NSString)?.appendingPathExtension("curvedPath")) ?? ""

        sPanel.begin { result in
            if result != .OK {
                return
            }

            if let file = sPanel.url?.path { self.pathLibrary.savePaths(to: file) }
        }
    }

    @IBAction @objc(loadBezierPath:)
    public dynamic func loadBezierPath(_ sender: Any!) {
        let oPanel = NSOpenPanel()
        oPanel.allowedContentTypes = [UTType(filenameExtension: "curvedPath")!, UTType(filenameExtension: "txt")!, UTType(filenameExtension: "xyz")!, UTType(filenameExtension: "csv")!]

        oPanel.begin { result in
            if result != .OK {
                return
            }

            if let file = oPanel.url?.path { self.pathLibrary.open(file) }
        }
    }

    /// The window's paths, the one shown as it is now (see `CurvedPathLibrary`).
    @objc(saveBezierPathToFile:)
    public dynamic func saveBezierPathToFile(_ path: String!) {
        pathLibrary.save(toFile: path)
    }

    /// The paths of a path file, or the points of a text file as one path.
    @objc(loadBezierPathFromFile:)
    public dynamic func loadBezierPathFromFile(_ path: String!) {
        if !pathLibrary.load(fromFile: path) { _ = self.importPatientSpaceCenterline(fromFile: path) }
    }

    /// Shows a path read from a file or chosen among the window's, with its slab.
    func showLoadedPath(_ newCurvedPath: CPRCurvedPath) {
        self.curvedPath = newCurvedPath
        self.showChangedCurvedPath()

        // The file's slab, within the slider's ends. A file of a version that kept no slab at 2 mm or less
        // has 0, which VRView takes for none and -setClippingRangeThickness: replaces with 0.5 of its own units.
        self.setClippingRangeThicknessInMm(slabWithinEnds(Double(newCurvedPath.thickness)))
    }

    /// Whether the window shows `path`: its nodes, its curve and its sections.
    func shows(_ path: CPRCurvedPath) -> Bool {
        CPRController.sameNodes(path.nodes, _curvedPath?.nodes) && _curvedPath?.hasSameTransverseSections(as: path) == true
    }

    /// Keep an existing drawing, including the first node of a path in
    /// progress. A reviewed centerline is a single undoable edit.
    func installReviewedCurve(_ path: CPRCurvedPath, source: ViewerController, phase: Int32) -> Bool {
        guard viewer2D === source, !isInVesselAnalysis, movieTimer == nil,
              window?.isVisible == true, phase >= 0, phase <= maxMovieIndex,
              delegateCurveViewDebugging().count == 0, curvedPath?.nodes.count == 0 else { return false }
        if curMovieIndex != phase { curMovieIndex = phase }
        guard curMovieIndex == phase, curvedPath?.nodes.count == 0 else { return false }
        add(toUndoQueue: "curvedPath")
        curvedPath = path
        curvedPathCreationMode = false
        showChangedCurvedPath()
        return true
    }

    @objc(importPatientSpaceCenterlineFromFile:)
    public dynamic func importPatientSpaceCenterline(fromFile path: String!) -> Bool {
        pathLibrary.importCenterline(fromFile: path) == nil
    }

    /// The points of a text as the path shown, with the window's slab, which stays.
    func showImportedCenterline(_ path: CPRCurvedPath) {
        self.add(toUndoQueue: "curvedPath")
        self.curvedPath = path
        self.curvedPathCreationMode = false
        self.showChangedCurvedPath()
    }

    // MARK: - NSWindow Notifications action

    public override dynamic func viewer() -> ViewerController! {
        return viewer2D
    }

    public override dynamic func windowWillClose(_ notification: Notification) {
        if (notification.object as AnyObject?) === self.window {
            // Save the paths for next time; one that Vessel Analysis took off the screen stays until another is marked.
            if let path = seriesPathFile {
                self.saveBezierPathToFile(path)
            }

            // *******

            stenosisTool?.setActive(false)
            vesselTrace.cancel()
            CurvedMPRMaskChoice.giveUp(in: self.window)
            cprView?.rotation = 0

            self.window?.acceptsMouseMovedEvents = false

            self.horos_windowWillClose = true
            _ = self.renderLifecycle?.beginClosing()

            self.preferenceStore.set(self.displayMousePosition, for: ReconstructionPreferences.mprDisplaysMousePosition)
            self.preferenceStore.set(self.cprType, for: ReconstructionPreferences.savedCPRType)

            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(updateViewsAccordingToFrame(_:)), object: nil)
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(delayedFullLODRendering(_:)), object: nil)
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(delayedFullLODRendering(_:)), object: mprView1)
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(delayedFullLODRendering(_:)), object: mprView2)
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(delayedFullLODRendering(_:)), object: mprView3)

            NotificationCenter.default.removeObserver(self)

            NotificationCenter.default.post(name: NSNotification.Name.OsirixWindow3dClose, object: self, userInfo: nil)

            initialCluster?.disconnectMovedViews(panorama: cprView, top: topTransverseView,
                                                 middle: middleTransverseView, bottom: bottomTransverseView)

            if let timer = movieTimer {
                timer.invalidate()
                movieTimer = nil
            }

            hiddenVRController?.close()
            if let controller = hiddenVRController {
                Unmanaged.passUnretained(controller).release()
            }
            hiddenVRController = nil
            hiddenVRView = nil
            // The window can outlive this controller and still draw its planes: they let go of both now.
            for view in [mprView1, mprView2, mprView3] { view?.detachFromWindowController() }
            for section in [topTransverseView, middleTransverseView, bottomTransverseView] { section?.planeROIs.removeAll() }
            // Once closed, the window no longer holds the viewer to its series, which it may free while this controller lives.
            forgetViewerSeries()

            ob?.content = nil // To allow the dealloc of CPRController ! otherwise memory leak
            _ = self.renderLifecycle?.markClosed()

            // [self autorelease]: the reference the code that made it kept.
            _ = Unmanaged.passUnretained(self).autorelease()
        }
    }

    // MARK: - Shadings

    // (-switchShading:, -applyShading:, -findShadingPreset: and
    // -editShadingValues: stay disabled, as before.)

    // MARK: - Toolbar

    /// The former #ifdef EXPORTTOOLBARITEM block, compiled out, is not translated.
    @objc(setupToolbar)
    public dynamic func setupToolbar() {
        // Its own identifier: the 3D MPR's, which it shared, made each window
        // save its items over the other's customization.
        toolbar = NSToolbar(identifier: "CPR Toolbar Identifier")

        toolbar?.allowsUserCustomization = true
        toolbar?.autosavesConfiguration = true

        toolbar?.delegate = self

        // The toolbar keeps a row of its own below the title, as the 3D MPR,
        // Volume Rendering and endoscopy toolbars do.
        self.window?.toolbarStyle = .expanded

        self.window?.toolbar = toolbar
        self.window?.showsToolbarButton = false
        self.window?.toolbar?.isVisible = true
        ToolbarPolicy.adopt(toolbar: toolbar, in: self.window)

        // A toolbar saved before an item existed gets it once; removed afterwards, it stays removed.
        CPRToolbarAdditions.insertOnce(into: toolbar, store: self.preferenceStore)
    }

    /// The volume the curved MPR samples, in patient space, for the Stenosis tool.
    @objc public var stenosisVolumeData: CPRVolumeData? { cprVolumeData }

    /// Moves the middle transverse section to a relative position of the
    /// path, in every view, as dragging its line in the stretched view does.
    @objc(stenosisMoveTransverseSectionTo:)
    public func stenosisMoveTransverseSection(to relativePosition: CGFloat) {
        guard let path = _curvedPath?.copy() as? CPRCurvedPath else { return }
        path.transverseSectionPosition = min(max(relativePosition, 0), 1)
        self.curvedPath = path
        self.showCurvedPathInViews()
    }

    @IBAction @objc(customizeViewerToolBar:)
    private dynamic func customizeViewerToolBar(_ sender: Any!) {
        toolbar?.runCustomizationPalette(sender)
    }

    public dynamic func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdent: NSToolbarItem.Identifier, willBeInsertedIntoToolbar willBeInserted: Bool) -> NSToolbarItem? {
        if let spaceItem = ToolbarPolicy.spaceItem(for: itemIdent.rawValue) {
            return spaceItem
        }

        let item = NSToolbarItem(itemIdentifier: itemIdent)
        var toolbarItem: NSToolbarItem? = item

        func viewItem(_ label: String, _ view: NSView?) {
            item.label = NSLocalizedString(label, comment: "")
            item.paletteLabel = item.label
            item.view = view
            ToolbarPolicy.constrainView(of: item, minimum: ToolbarPolicy.designedSize(of: view), maximum: .zero)
        }

        func actionItem(_ label: String, _ action: Selector) {
            item.label = NSLocalizedString(label, comment: "")
            item.paletteLabel = item.label
            item.image = NSImage(named: itemIdent.rawValue)
            item.target = self
            item.action = action
        }

        switch itemIdent.rawValue {
        case "tbLOD": viewItem("LOD", tbLOD)
        case "tbCPRType": viewItem("Reformation Type", tbCPRType)
        case "tbCPRPathMode": viewItem("Path Mode", tbCPRPathMode)
        case "tbViewsPosition": viewItem("Views", tbViewsPosition)
        case "tbStraightenedCPRAngle": viewItem("Curved MPR Angle", tbStraightenedCPRAngle)
        case "Reset.pdf":
            actionItem("Reset", #selector(showWindow(_:)))
        case "Export.icns":
            actionItem("DICOM", #selector(exportDICOMFile(_:)))
            item.toolTip = NSLocalizedString("Export this image in a DICOM file", comment: "")
        case "curvedPath.icns":
            actionItem("Curved Path", #selector(saveBezierPath(_:)))
            item.toolTip = NSLocalizedString("Export this curved path in a file", comment: "")
        case "tbThickSlab":
            viewItem("Thick Slab", tbThickSlab)
            let size = ToolbarPolicy.designedSize(of: tbThickSlab)
            ToolbarPolicy.constrainView(of: item, minimum: size, maximum: NSSize(width: 2 * size.width, height: size.height))
        case "tbWLWW": viewItem("WL & WW", tbWLWW)
        case "tbTools": viewItem("Tools", tbTools)
        case "tbMovie":
            viewItem("4D Player", tbMovie)
            let size = ToolbarPolicy.designedSize(of: tbMovie)
            ToolbarPolicy.constrainView(of: item, minimum: size, maximum: size)
        case "tbPathAssistant":
            viewItem("Path Assistant", tbPathAssistant)
            item.toolTip = Self.pathAssistantHelp
        case "tbStenosis":
            if stenosisTool == nil { stenosisTool = StenosisTool(controller: self) }
            viewItem("Stenosis", stenosisTool?.toolbarButton)
            item.toolTip = stenosisTool?.toolbarButton.toolTip
        case "tbHighRes": viewItem("Resolution", tbHighResolution)
        case "tbInterpolationMode": viewItem("Interpolation Mode", tbInterpolationMode)
        case "AxisColors": viewItem("Axis Colors", tbAxisColors)
        case "syncZoomLevel": viewItem("Sync Zoom", tbSyncZoomLevel)
        default:
            if !pathLibrary.configure(toolbarItem, as: itemIdent.rawValue) && !configureVisibilityButton(item) {
                toolbarItem = nil
            }
        }

        for (_, plugin) in (PluginManager.plugins() as NSDictionary?) ?? NSDictionary() {
            if (plugin as AnyObject).responds(to: #selector(HorosPluginFilterMessages.toolbarItem(forItemIdentifier:forViewer:))) {
                let item = (plugin as AnyObject).toolbarItem?(forItemIdentifier: itemIdent.rawValue, forViewer: self) ?? nil

                if let item = item {
                    toolbarItem = item
                }
            }
        }

        // Plugins supply their own items, so normalize after they had their turn.
        if toolbarItem != nil {
            ToolbarPolicy.prepare(toolbarItem)
        }

        return toolbarItem
    }

    public dynamic func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return [NSToolbarItem.Identifier("tbTools"), NSToolbarItem.Identifier("tbWLWW"), NSToolbarItem.Identifier("tbLOD"), NSToolbarItem.Identifier("tbStraightenedCPRAngle"), NSToolbarItem.Identifier("tbCPRType"), NSToolbarItem.Identifier("tbHighRes"), NSToolbarItem.Identifier("tbPathAssistant"), NSToolbarItem.Identifier("tbStenosis"), NSToolbarItem.Identifier(CurvedPathLibrary.pathsItem), NSToolbarItem.Identifier(CurvedPathLibrary.coronaryMIPItem), NSToolbarItem.Identifier("testDelNode"), NSToolbarItem.Identifier("tbCPRPathMode"), NSToolbarItem.Identifier("tbViewsPosition"), NSToolbarItem.Identifier("tbThickSlab"), .flexibleSpace, NSToolbarItem.Identifier("Reset.pdf"), NSToolbarItem.Identifier("Export.icns"), NSToolbarItem.Identifier("curvedPath.icns"), NSToolbarItem.Identifier("BestRendering.pdf"), NSToolbarItem.Identifier("AxisShowHide"), NSToolbarItem.Identifier("CPRAxisShowHide"), NSToolbarItem.Identifier("MousePositionShowHide"), NSToolbarItem.Identifier("syncZoomLevel")]
    }

    public dynamic func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let array = NSMutableArray(array: [NSToolbarItem.Identifier.flexibleSpace.rawValue,
                                           ToolbarPolicy.spaceItemIdentifier,
                                           "tbTools", "tbWLWW", "tbLOD", "tbStraightenedCPRAngle", "tbCPRType", "tbHighRes", "tbPathAssistant", "tbStenosis", CurvedPathLibrary.pathsItem, CurvedPathLibrary.coronaryMIPItem, "tbCPRPathMode", "tbViewsPosition", "tbThickSlab", "tbMovie", "Reset.pdf", "Export.icns", "curvedPath.icns", "BestRendering.pdf", "AxisColors", "AxisShowHide", "CPRAxisShowHide", "MousePositionShowHide", "syncZoomLevel", "tbInterpolationMode"])

        for (_, plugin) in (PluginManager.plugins() as NSDictionary?) ?? NSDictionary() {
            if (plugin as AnyObject).responds(to: #selector(HorosPluginFilterMessages.toolbarAllowedIdentifiers(forViewer:))) {
                array.addObjects(from: ((plugin as AnyObject).toolbarAllowedIdentifiers?(forViewer: self) ?? nil) ?? [])
            }
        }

        return array.compactMap { ($0 as? String).map { NSToolbarItem.Identifier($0) } }
    }

    // Window3DController (SwiftIvars) declares -validateMenuItem: too;
    // this is the same selector, overridden.
    public override dynamic func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if TextEditingMenuKeys.takeKey(of: item) { return false }
        let requiresPath = item.action == #selector(exportDICOMFile(_:)) || item.action == #selector(saveBezierPath(_:))
        return !requiresPath || (_curvedPath?.nodes.count ?? 0) >= 3
    }

    @objc(validateToolbarItem:)
    public dynamic func validateToolbarItem(_ toolbarItem: NSToolbarItem) -> Bool {
        switch toolbarItem.itemIdentifier.rawValue {
        case "tbStraightenedCPRAngle", "Export.icns", "curvedPath.icns":
            return (_curvedPath?.nodes.count ?? 0) >= 3
        default:
            return true
        }
    }

    @objc(updateToolbarItems)
    public dynamic func updateToolbarItems() {
        for item in toolbar?.items ?? [] { updateVisibilityImage(item) }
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
        // The time goes after the last one, within MAX4D: it went to
        // maxMovieIndex before the increment, over the first time, unbounded.
        let next = Int(_maxMovieIndex) + 1
        if FourDSeriesGuard.canStoreTime(at: next, capacity: Int(MAX4D)) == false {
            HorosAlertPanel.run(title: NSLocalizedString("Curved MPR", comment: ""),
                                message: FourDSeriesGuard.capacityReason(at: next, capacity: Int(MAX4D)) ?? "(null)",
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
    }

    /// -setCurMovieIndex:
    private func setCurMovieIndexValue(_ m: Int32) {
        guard m >= 0, m <= _maxMovieIndex, Int(m) < pixListStorage.count else { return }
        if _curMovieIndex != m {
            guard let pixels = pixListStorage[Int(m)].object, pixels.count > 0, volumeDataStorage[Int(m)].object != nil else { return }
            _curMovieIndex = m
            for plane in [mprView1, mprView2, mprView3] {
                ReconstructionWindowLevel.giveDefaultWindow(of: pixels.firstObject as? DCMPix, to: plane?.pix)
            }
            reformVolumeShown()
        }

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
        var val = Int16(truncatingIfNeeded: self.curMovieIndex)
        val &+= 1

        if val < 0 { val = 0 }
        if Int32(val) > self.maxMovieIndex { val = 0 }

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

    // MARK: - CPR

    /// -setCurvedPathCreationMode:
    private func setCurvedPathCreationModeValue(_ m: Bool) {
        _curvedPathCreationMode = m

        if _curvedPathCreationMode {
            _curvedPathColor = NSColor(deviceRed: 1.0,
                                       green: 0.1,
                                       blue: 0,
                                       alpha: 1)
            self.selectCurvedPathDrawingTool()
        } else {
            _curvedPathColor = NSColor(deviceRed: CGFloat(self.preferenceStore[ReconstructionPreferences.curvedPathColourRed]),
                                       green: CGFloat(self.preferenceStore[ReconstructionPreferences.curvedPathColourGreen]),
                                       blue: CGFloat(self.preferenceStore[ReconstructionPreferences.curvedPathColourBlue]),
                                       alpha: 1)
        }

        mprView1?.needsDisplay = true
        mprView2?.needsDisplay = true
        mprView3?.needsDisplay = true
    }

    /// -setCurvedPath:
    private func setCurvedPathValue(_ newCurvedPath: CPRCurvedPath?) {
        var previousAngle: CGFloat

        if newCurvedPath !== _curvedPath {
            previousAngle = _curvedPath?.angle ?? 0
            let previousNodes = _curvedPath?.nodes
            _curvedPath = newCurvedPath?.copy() as? CPRCurvedPath
            // Restoring a complete path in a new controller can go directly
            // through this setter, with no editing callbacks from a view.
            if curvedPathCreationMode, (previousNodes?.count ?? 0) == 0,
               (_curvedPath?.nodes.count ?? 0) >= 3, delegateCurveViewDebugging().count == 0 {
                curvedPathCreationMode = false
            }
            // The window's slab, whatever the path brings (none, from the Path
            // Assistant; that of its time, undone); a loaded file's is reapplied.
            _curvedPath?.thickness = curvedPathSlabThickness()
            self.restartSimplificationIfNodesChanged(since: previousNodes)

            if N3VectorEqualToVector(_curvedPath?.baseDirection ?? N3Vector(), N3VectorZero) {
                _curvedPath?.baseDirection = baseNormal
                _curvedPath?.angle = CGFloat(_straightenedCPRAngle * (Double.pi / 180.0))
            } else {
                if previousAngle != (_curvedPath?.angle ?? 0) {
                    self.willChangeValue(forKey: "straightenedCPRAngle")
                    _straightenedCPRAngle = Double(_curvedPath?.angle ?? 0) * (180.0 / Double.pi)
                    self.didChangeValue(forKey: "straightenedCPRAngle")
                }
            }

            self.willChangeValue(forKey: "onSliderEnabled")
            self.didChangeValue(forKey: "onSliderEnabled")

        }
    }

    /// -setStraightenedCPRAngle:
    private func setStraightenedCPRAngleValue(_ newAngle: Double) {
        if _straightenedCPRAngle != newAngle {
            pathSteps.beginStep(from: self, .angle)
            // The slider tracks its drag in a mode of its own: the default one comes back as the drag ends.
            if self.keepPathForUndo() != nil { RunLoop.main.perform(inModes: [.default]) { [weak self] in MainActor.assumeIsolated { self?.pathSteps.end() } } }
            pathSteps.endStep()
            _straightenedCPRAngle = newAngle

            _curvedPath?.angle = CGFloat(_straightenedCPRAngle * (Double.pi / 180.0))
            mprView1?.curvedPath = _curvedPath
            mprView2?.curvedPath = _curvedPath
            mprView3?.curvedPath = _curvedPath
            cprView?.curvedPath = _curvedPath
            topTransverseView?.curvedPath = _curvedPath
            middleTransverseView?.curvedPath = _curvedPath
            bottomTransverseView?.curvedPath = _curvedPath
        }
    }

    /// -setCprType:
    private func setCprTypeValue(_ newCprType: CPRType) {
        if newCprType != _cprType {
            _cprType = newCprType
            mprView1?.CPRType = _cprType
            mprView2?.CPRType = _cprType
            mprView3?.CPRType = _cprType
            cprView?.reformationType = CPRViewReformationType(_cprType)
            topTransverseView?.reformationDisplayStyle = _cprType
            middleTransverseView?.reformationDisplayStyle = _cprType
            bottomTransverseView?.reformationDisplayStyle = _cprType
        }
    }

    /// -setViewsPosition:
    private func setViewsPositionValue(_ newViewsPosition: ViewsPosition) {
        _viewsPosition = newViewsPosition
        paneLayoutReplaced()

        switch _viewsPosition {
        case ViewsPosition(NormalPosition.rawValue):
            verticalSplit?.setPosition(((verticalSplit?.minPossiblePositionOfDivider(at: 0) ?? 0) + (verticalSplit?.maxPossiblePositionOfDivider(at: 0) ?? 0)) / 2, ofDividerAt: 0)
            horizontalSplit2?.setPosition(((horizontalSplit2?.minPossiblePositionOfDivider(at: 0) ?? 0) + (horizontalSplit2?.maxPossiblePositionOfDivider(at: 0) ?? 0)) / 2, ofDividerAt: 0)
            cprView?.rotation = 0

        case ViewsPosition(VerticalPosition.rawValue):
            verticalSplit?.setPosition(((verticalSplit?.minPossiblePositionOfDivider(at: 0) ?? 0) + (verticalSplit?.maxPossiblePositionOfDivider(at: 0) ?? 0)) / 2, ofDividerAt: 0)
            horizontalSplit2?.setPosition(horizontalSplit2?.minPossiblePositionOfDivider(at: 0) ?? 0, ofDividerAt: 0)
            cprView?.rotation = 90

        case ViewsPosition(HorizontalPosition.rawValue):
            horizontalSplit2?.setPosition(((horizontalSplit2?.minPossiblePositionOfDivider(at: 0) ?? 0) + (horizontalSplit2?.maxPossiblePositionOfDivider(at: 0) ?? 0)) / 2, ofDividerAt: 0)
            verticalSplit?.setPosition(verticalSplit?.minPossiblePositionOfDivider(at: 0) ?? 0, ofDividerAt: 0)
            cprView?.rotation = 0

        default:
            break
        }

        renderPlanesAgain(onLoading: isInitializing)

    }

//- (void)setStraightenedCPRAngle:(double)newAngle (an older version)
//    (disabled, as before)

    /// dicomExport can be nil
    @objc(exportDCMImage16bitWithWidth:height:fullDepth:withDicomExport:)
    public dynamic func exportDCMImage16bit(withWidth width: UInt, height: UInt, fullDepth: Bool, withDicomExport dicomExport: DICOMExport!) -> NSDictionary! {
        var dicomExport = dicomExport
        var f: String? = nil
        var windowWidth: Float = 0
        var windowLevel: Float = 0
        let request: CPRStraightenedGeneratorRequest
        let curvedVolumeData: CPRVolumeData?
        let imageRep: CPRUnsignedInt16ImageRep?

        if dicomExport == nil {
            dicomExport = DICOMExport()
            dicomExport?.setSeriesNumber(5500)
        }

        request = CPRStraightenedGeneratorRequest()
        request.interpolationMode = selectedInterpolationMode
        request.pixelsWide = width
        request.pixelsHigh = height
        request.bezierPath = _curvedPath?.bezierPath
        request.initialNormal = _curvedPath?.initialNormal ?? N3Vector()

        curvedVolumeData = CPRGenerator.synchronousRequestVolume(request, volumeData: cprView?.volumeData)
        let firstPix = pixListStorage[Int(_curMovieIndex)].object?.firstObject as? DCMPix
        let exportCT = firstPix?.modalityString == "CT" && firstPix?.calculatedUnit == nil // the ratios of a normalized CT have fractions
        imageRep = curvedVolumeData?.unsignedInt16ImageRepForSlice(at: 0, exportCT: exportCT)
        let dataPtr = imageRep?.unsignedInt16Data().map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: UInt8.self) }

        if dataPtr != nil {
            dicomExport?.setModalityAsSource(true)

            dicomExport?.setSourceFile((pixListStorage[Int(_curMovieIndex)].object?.lastObject as? DCMPix)?.srcFile)
            dicomExport?.setSeriesDescription(self.exportSeriesName)

            dicomExport?.setPixelData(dataPtr, samplesPerPixel: 1, bitsPerSample: 16, width: Int(bitPattern: width), height: Int(bitPattern: height))

            dicomExport?.setOffset(mprInt32(Double(imageRep?.offset ?? 0)))
            dicomExport?.setSlope(Float(imageRep?.slope ?? 1))
            dicomExport?.setSigned(false)
            dicomExport?.valuesAreSUV = firstPix?.valuesAreSUV ?? false; dicomExport?.setUnit(of: [firstPix])
            cprView?.getWLWW(&windowLevel, &windowWidth)
            dicomExport?.setDefaultWindow(width: windowWidth, level: windowLevel)

            dicomExport?.setPixelSpacing(Float(imageRep?.pixelSpacingX ?? 0), Float(imageRep?.pixelSpacingY ?? 0))

            f = dicomExport?.writeDCMFile(nil)
            if f == nil {
                HorosAlertPanel.runCritical(title: NSLocalizedString("Error", comment: ""),
                                            message: NSLocalizedString("Error during the creation of the DICOM File!", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            }

        }

        return fileDictionary(f)
    }

    public override dynamic func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
//    if (context == CPRController.class && object == shadingsPresetsController && [keyPath isEqualToString:@"selectedObjects"]) {
//        [self applyShading:self];
//        return;
//    }

        guard context == MPRPlaneObservationContext.pointer else {
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
            return
        }
        guard keyPath == "plane" else { return }
        // The MPR views change their plane on the main thread.
        assumeMainActor(object) { object in
            if (object as AnyObject?) === mprView1 {
                if (mprView1?.frame.size.width ?? 0) > 10 && (mprView1?.frame.size.height ?? 0) > 10 {
                    cprView?.orangePlane = mprView1?.plane() ?? N3Plane()
                } else {
                    cprView?.orangePlane = N3PlaneInvalid
                }
            } else if (object as AnyObject?) === mprView2 {
                if (mprView2?.frame.size.width ?? 0) > 10 && (mprView2?.frame.size.height ?? 0) > 10 {
                    cprView?.purplePlane = mprView2?.plane() ?? N3Plane()
                } else {
                    cprView?.purplePlane = N3PlaneInvalid
                }
            } else if (object as AnyObject?) === mprView3 {
                if (mprView3?.frame.size.width ?? 0) > 10 && (mprView3?.frame.size.height ?? 0) > 10 {
                    cprView?.bluePlane = mprView3?.plane() ?? N3Plane()
                } else {
                    cprView?.bluePlane = N3PlaneInvalid
                }
            }
        }
    }

    @objc(costFunction:)
    public dynamic func costFunction(_ index: UInt) -> Float {
        var cost: Float
        debugAssert(index >= 0)
        debugAssert(index < UInt(_curvedPath?.nodes.count ?? 0))
//    NSUInteger n = [[curvedPath nodes] count];
        if index == 0 || index == UInt(_curvedPath?.nodes.count ?? 0) &- 1 {
            cost = Float.greatestFiniteMagnitude
        } else {
            let next = (_curvedPath?.nodes.object(at: Int(index + 1)) as? NSValue)?.n3VectorValue() ?? N3Vector()
            let cur = (_curvedPath?.nodes.object(at: Int(index)) as? NSValue)?.n3VectorValue() ?? N3Vector()
            let prev = (_curvedPath?.nodes.object(at: Int(index - 1)) as? NSValue)?.n3VectorValue() ?? N3Vector()
            let toNext = (cur.x - next.x) * (cur.x - next.x) + (cur.y - next.y) * (cur.y - next.y) + (cur.z - next.z) * (cur.z - next.z)
            let toPrev = (cur.x - prev.x) * (cur.x - prev.x) + (cur.y - prev.y) * (cur.y - prev.y) + (cur.z - prev.z) * (cur.z - prev.z)
            cost = Float(toNext + toPrev)
        }

        return cost
    }

    @objc(removeNode) @discardableResult
    public dynamic func removeNode() -> Bool {
        let removed = self.removeCheapestNode()
        if removed { self.showChangedCurvedPath() }
        return removed
    }

    /// -removeNode without the views: whether a node went. The slider
    /// removes nodes one at a time and shows the path once.
    private func removeCheapestNode() -> Bool {
        let delCount = UInt(nodeRemovalCost?.count ?? 0)

        if delCount > 3 { // prevents the removal of too many points: CPR view is shown with at least 3 points.
            // Find the index of the node that lowers the delation cost; none
            // when no cost is below MAXFLOAT (NaN costs), where the former
            // index was left uninitialized.
            var costs: [Float] = []
            for i in 0..<Int(delCount) {
                costs.append((nodeRemovalCost?.object(at: i) as? NSNumber)?.floatValue ?? 0)
            }
            guard let cheapest = CurvedMPRPathAssistant.cheapestRemovableNode(costs: costs) else {
                return false
            }
            let index = UInt(cheapest)

            // Remove the node
            let node = (_curvedPath?.nodes.object(at: Int(index)) as? NSValue)?.n3VectorValue() ?? N3Vector()
            self.curvedPath?.removeNode(at: Int(index))
            nodeRemovalCost?.removeObject(at: Int(index))
            delHistory?.add(NSNumber(value: index))
            addObject(delNodes, NSValue(n3Vector: node))

            // Update the cost list
            if index > 0 {
                nodeRemovalCost?.replaceObject(at: Int(index - 1), with: NSNumber(value: self.costFunction(index - 1)))
            }

            if index < delCount - 1 {
                nodeRemovalCost?.replaceObject(at: Int(index), with: NSNumber(value: self.costFunction(index)))
            }

            return true
        }
        return false
    }

    @objc(undoLastNodeRemoval) @discardableResult
    public dynamic func undoLastNodeRemoval() -> Bool {
        let restored = self.restoreLastRemovedNode()
        if restored { self.showChangedCurvedPath() }
        return restored
    }

    /// -undoLastNodeRemoval without the views: whether a node came back.
    private func restoreLastRemovedNode() -> Bool {
        if (delHistory?.count ?? 0) > 0 {
            let removedAt = (delHistory?.lastObject as? NSNumber)?.uintValue ?? 0
            delHistory?.removeLastObject()

            let nodeCount = UInt(_curvedPath?.nodes.count ?? 0)
            _curvedPath?.insertPatientNode((delNodes?.lastObject as? NSValue)?.n3VectorValue() ?? N3Vector(), at: removedAt)
            delNodes?.removeLastObject()
            // The cost goes in only with the node, and where the node went, so
            // that there is one cost per node: -insertPatientNode:atIndex:
            // refuses a non-finite node or one on the last node, and appends
            // the node past the end of a path edited since. A cost stored
            // without its node, or past the end of the costs, made the later
            // costs read past the end of the nodes.
            if UInt(_curvedPath?.nodes.count ?? 0) <= nodeCount {
                // The refused node leaves the history, but the older removals
                // were counted with it in the path: each one after it comes
                // back one place earlier, and the place it would have taken
                // moves with the ones before it. Otherwise they came back one
                // node too far, some past the last node.
                var refusedAt = removedAt
                var older = (delHistory?.count ?? 0) - 1
                while older >= 0 {
                    let at = (delHistory?.object(at: older) as? NSNumber)?.uintValue ?? 0
                    if refusedAt < at {
                        delHistory?.replaceObject(at: older, with: NSNumber(value: at - 1))
                    } else {
                        refusedAt += 1
                    }
                    older -= 1
                }
                return false
            }
            let index = min(removedAt, nodeCount)
            // Update the cost list
            // the index in delHistory and delationCost do not include first and last two indexes of centerline (can't remoce first and last points)
            nodeRemovalCost?.insert(NSNumber(value: self.costFunction(index)), at: Int(index))

            if index > 0 {
                nodeRemovalCost?.replaceObject(at: Int(index - 1), with: NSNumber(value: self.costFunction(index - 1)))
            }

            if index < UInt(nodeRemovalCost?.count ?? 0) &- 1 {
                nodeRemovalCost?.replaceObject(at: Int(index + 1), with: NSNumber(value: self.costFunction(index + 1)))
            }

            return true
        }
        return false
    }

    /// The curved path, as it is now, in the seven views, but `sender`, which has it.
    private func showCurvedPathInViews(except sender: AnyObject? = nil) {
        for plane in [mprView1, mprView2, mprView3] where plane !== sender { plane?.curvedPath = _curvedPath }
        if cprView !== sender { cprView?.curvedPath = _curvedPath }
        for section in [topTransverseView, middleTransverseView, bottomTransverseView] where section !== sender { section?.curvedPath = _curvedPath }
    }

    /// A path changed outside the views' own edits (an undo or a redo, a file
    /// loaded or imported, a node the simplification removed or brought
    /// back), shown in every view; the Stenosis tool measures it again.
    private func showChangedCurvedPath() {
        showCurvedPathInViews()
        stenosisTool?.curvedPathDidChange()
    }

    @objc(updateCurvedPathCost)
    public dynamic func updateCurvedPathCost() {
        nodeRemovalCost?.removeAllObjects()
        let pathSize = UInt(_curvedPath?.nodes.count ?? 0)
        var i: UInt = 0
        while i < pathSize {
            nodeRemovalCost?.add(NSNumber(value: self.costFunction(i)))
            i += 1
        }
    }

    /// After -setCurvedPath:, when the nodes are no longer `previousNodes`:
    /// the views' edits (a node added, inserted, deleted or moved), an undo,
    /// a path loaded or imported. The costs are those of the nodes as they
    /// are, and no removal is left to undo: the history counted the nodes
    /// the slider had left, and a node added since made the slider remove
    /// the wrong node and an undo insert a cost past the end. The
    /// slider's own steps edit the path in place and never come here; a
    /// change that leaves the nodes as they were (the transverse sections,
    /// the angle) keeps the history.
    private func restartSimplificationIfNodesChanged(since previousNodes: NSArray?) {
        if CPRController.sameNodes(_curvedPath?.nodes, previousNodes) {
            return
        }
        delHistory?.removeAllObjects()
        delNodes?.removeAllObjects()
        self.updateCurvedPathCost()
        pathSimplificationSlider?.doubleValue = pathSimplificationSlider?.maxValue ?? 0
    }

    /// Whether two paths' nodes are the same, a path without nodes as one
    /// with none.
    private static func sameNodes(_ nodes: NSArray?, _ otherNodes: NSArray?) -> Bool {
        return (nodes ?? NSArray()).isEqual(to: (otherNodes ?? NSArray()) as! [Any])
    }

    /// Before -setCurvedPath: with a view's path, when a view updates or ends
    /// an edit of the path: the Path Assistant's centerline goes,
    /// and the simplification slider is disabled, only when the view has
    /// edited the nodes (a node added, inserted, deleted or moved). Moving
    /// the transverse sections, their spacing or the angle keeps them: the
    /// centerline went at every update, and dragging the transverse section
    /// disabled the slider. Called before the setter, which tells the
    /// slider whether it is enabled.
    private func forgetCenterlineIfNodesChange(to newCurvedPath: CPRCurvedPath?) {
        if CPRController.sameNodes(newCurvedPath?.nodes, _curvedPath?.nodes) {
            return
        }
        centerline?.removeAllObjects()
    }

    @objc(resetSlider)
    public dynamic func resetSlider() {
        nodeRemovalCost?.removeAllObjects()
        delNodes?.removeAllObjects()
        delHistory?.removeAllObjects()
        pathSimplificationSlider?.doubleValue = pathSimplificationSlider?.maxValue ?? 0
    }

    // MARK: - CPRViewDelegate Methods

    private func delegateCurveViewDebugging() -> NSMutableArray {
        if _delegateCurveViewDebuggingStorage == nil {
            _delegateCurveViewDebuggingStorage = NSMutableArray()
        }
        return _delegateCurveViewDebuggingStorage!
    }

    private func delegateDisplayInfoDebugging() -> NSMutableArray {
        if _delegateDisplayInfoDebuggingStorage == nil {
            _delegateDisplayInfoDebuggingStorage = NSMutableArray()
        }
        return _delegateDisplayInfoDebuggingStorage!
    }

    @objc(CPRViewWillEditCurvedPath:)
    public dynamic func cprViewWillEditCurvedPath(_ CPRMPRDCMView: Any!) {
        debugAssert(self.delegateCurveViewDebugging().contains(valueWithPointer(CPRMPRDCMView)) == false)

        self.delegateCurveViewDebugging().add(valueWithPointer(CPRMPRDCMView))

        if let pathEntry = self.keepPathForUndo() { pressInPlane?.pathEntry = pathEntry } // A press in a plane that edits the path is undone by this entry.
        if (_curvedPath?.nodes.count ?? 0) == 0 {
            if mprView1 !== (CPRMPRDCMView as AnyObject?) {
                baseNormal = N3VectorMake(-1, 0, 0)
            }
            if mprView2 !== (CPRMPRDCMView as AnyObject?) {
                baseNormal = N3VectorMake(0, 0, -1)
            }
            if mprView3 !== (CPRMPRDCMView as AnyObject?) {
                baseNormal = N3VectorMake(0, 1, 0)
            }
        }
    }

    @objc(CPRViewDidUpdateCurvedPath:)
    public dynamic func cprViewDidUpdateCurvedPath(_ CPRMPRDCMView: Any!) {
        debugAssert(self.delegateCurveViewDebugging().contains(valueWithPointer(CPRMPRDCMView)) == true)

        // The slider goes to its maximum in -setCurvedPath: when the nodes change.
        self.forgetCenterlineIfNodesChange(to: curvedPathOf(CPRMPRDCMView))
        self.curvedPath = curvedPathOf(CPRMPRDCMView)

        // this is a bit of a hack, but the -[self setCurvedPath] will change the initial angle if it was N3VectortZero (and the slab to the window's)
        if N3VectorEqualToVector(curvedPathOf(CPRMPRDCMView)?.initialNormal ?? N3Vector(), N3VectorZero) || curvedPathOf(CPRMPRDCMView)?.thickness != _curvedPath?.thickness {
            setCurvedPathOf(CPRMPRDCMView, self.curvedPath)
        }

        self.showCurvedPathInViews(except: CPRMPRDCMView as AnyObject?)
    }

    @objc(CPRViewDidEditCurvedPath:)
    public dynamic func cprViewDidEditCurvedPath(_ CPRMPRDCMView: Any!) {
        // A client may publish changes to the controller's path without a
        // source view. There is no replacement path to read from a nil sender.
        if CPRMPRDCMView == nil {
            // A restored path arrives without a final mouse-up. Keep an
            // unfinished drawing or another view's active edit in progress.
            if curvedPathCreationMode, (_curvedPath?.nodes.count ?? 0) >= 3,
               delegateCurveViewDebugging().count == 0 {
                curvedPathCreationMode = false
            }
            showChangedCurvedPath()
            return
        }
        // Layout and spacing changes can finish without a mouse edit.
        // Removing just this sender also preserves edits in the other views.
        self.delegateCurveViewDebugging().remove(valueWithPointer(CPRMPRDCMView))

        // Some edits send no update before this one: the curve pushed in or
        // out in the stretched view, a node inserted in the MPR views.
        self.forgetCenterlineIfNodesChange(to: curvedPathOf(CPRMPRDCMView))
        self.curvedPath = curvedPathOf(CPRMPRDCMView)

        // this is a bit of a hack, but the -[self setCurvedPath] will change the initial angle if it was N3VectortZero (and the slab to the window's)
        if N3VectorEqualToVector(curvedPathOf(CPRMPRDCMView)?.initialNormal ?? N3Vector(), N3VectorZero) || curvedPathOf(CPRMPRDCMView)?.thickness != _curvedPath?.thickness {
            setCurvedPathOf(CPRMPRDCMView, self.curvedPath)
        }

        self.showCurvedPathInViews(except: CPRMPRDCMView as AnyObject?)

        stenosisTool?.curvedPathDidChange()
        self.traceIfVesselAnalysisAsks()
    }

    @objc(CPRViewWillEditDisplayInfo:)
    public dynamic func cprViewWillEditDisplayInfo(_ CPRMPRDCMView: Any!) {
        debugAssert(self.delegateDisplayInfoDebugging().contains(valueWithPointer(CPRMPRDCMView)) == false)
        self.delegateDisplayInfoDebugging().add(valueWithPointer(CPRMPRDCMView))
    }

    @objc(CPRViewDidEditDisplayInfo:)
    public dynamic func cprViewDidEditDisplayInfo(_ CPRMPRDCMView: Any!) {
        debugAssert(self.delegateDisplayInfoDebugging().contains(valueWithPointer(CPRMPRDCMView)) == true)
        self.delegateDisplayInfoDebugging().remove(valueWithPointer(CPRMPRDCMView))

        self.displayInfo = displayInfoOf(CPRMPRDCMView)

        let sender = CPRMPRDCMView as AnyObject?

        if mprView1 !== sender {
            mprView1?.displayInfo = _displayInfo
        }
        if mprView2 !== sender {
            mprView2?.displayInfo = _displayInfo
        }
        if mprView3 !== sender {
            mprView3?.displayInfo = _displayInfo
        }
        if topTransverseView !== sender {
            topTransverseView?.displayInfo = _displayInfo
        }
        if middleTransverseView !== sender {
            middleTransverseView?.displayInfo = _displayInfo
        }
        if bottomTransverseView !== sender {
            bottomTransverseView?.displayInfo = _displayInfo
        }
        if cprView !== sender {
            cprView?.displayInfo = _displayInfo
        }
    }

    @objc(CPRViewDidChangeGeneratedHeight:)
    public dynamic func cprViewDidChangeGeneratedHeight(_ CPRMPRDCMView: Any!) {
        for section in [topTransverseView, middleTransverseView, bottomTransverseView] { section?.sectionWidth = cprView?.generatedHeight ?? 0 }
    }

    @objc(CPRTransverseViewDidChangeRenderingScale:)
    public dynamic func cprTransverseViewDidChangeRenderingScale(_ CPRTransverseView: CPRTransverseView!) {
        topTransverseView?.renderingScale = CPRTransverseView?.renderingScale ?? 0
        middleTransverseView?.renderingScale = CPRTransverseView?.renderingScale ?? 0
        bottomTransverseView?.renderingScale = CPRTransverseView?.renderingScale ?? 0
    }

    @objc(CPRView:setCrossCenter:)
    public dynamic func cprView(_ CPRMPRDCMView: CPRMPRDCMView!, setCrossCenter crossCenter: N3Vector) {
        // Moving the cross leaves the plane at its lowest detail.
        defer { self.delayedFullLODRendering(CPRMPRDCMView) }
        // The key plane already synchronizes both other cameras when it pans.
        // Reprojecting the same point through those newly sampled images can
        // move this plane by half a pixel at every node. A point selected
        // off this plane (for example in the panorama) still needs depth.
        if let sender = CPRMPRDCMView, sender.isKeyView,
           sender === mprView1 || sender === mprView2 || sender === mprView3 {
            let transform = N3AffineTransformConcat(sender.viewToPixTransform(), sender.pixToDicomTransform())
            let local = N3VectorApplyTransform(crossCenter, N3AffineTransformInvert(transform))
            if local.x.isFinite, local.y.isFinite, abs(local.z) < 1e-6 {
                sender.setCrossCenter(NSPointFromN3Vector(local))
                return
            }
        }

        var viewCrossCenter: N3Vector

        viewCrossCenter = N3VectorApplyTransform(crossCenter, N3AffineTransformInvert(N3AffineTransformConcat(mprView1?.viewToPixTransform() ?? N3AffineTransform(), mprView1?.pixToDicomTransform() ?? N3AffineTransform())))
        mprView1?.setCrossCenter(NSPointFromN3Vector(viewCrossCenter))

        viewCrossCenter = N3VectorApplyTransform(crossCenter, N3AffineTransformInvert(N3AffineTransformConcat(mprView2?.viewToPixTransform() ?? N3AffineTransform(), mprView2?.pixToDicomTransform() ?? N3AffineTransform())))
        mprView2?.setCrossCenter(NSPointFromN3Vector(viewCrossCenter))

        viewCrossCenter = N3VectorApplyTransform(crossCenter, N3AffineTransformInvert(N3AffineTransformConcat(mprView3?.viewToPixTransform() ?? N3AffineTransform(), mprView3?.pixToDicomTransform() ?? N3AffineTransform())))
        mprView3?.setCrossCenter(NSPointFromN3Vector(viewCrossCenter))

//	if( [curvedPath.nodes count] > 1 && curvedPathCreationMode)
//	{
//		// Orient the planes to the last point
//		... (disabled, as before)
//	}
    }

    @IBAction @objc(runFlyAssistant:)
    public dynamic func runFlyAssistant(_ sender: Any!) {
        let count = _curvedPath?.nodes.count ?? 0
        if count == 1 || (count > 1 && NSEvent.modifierFlags.contains(.option)) {
            self.chooseMaskPath()
        } else if count > 1 && count <= 5 {
            self.assistedCurvedPath(nil)
        } else {
            HorosAlertPanel.run(title: NSLocalizedString("Path Assistant error", comment: ""),
                                message: Self.pathAssistantHelp,
                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }

        self.willChangeValue(forKey: "onSliderEnabled")
        self.didChangeValue(forKey: "onSliderEnabled")
    }

    private static var pathAssistantHelp: String {
        NSLocalizedString("Trace between 2–5 points, or mark one point inside a visible vessel mask to choose a branch. Option-click to reuse the first point.", comment: "Curved MPR")
    }

    /// Recheck the source at the time of selection as well as when the
    /// worker finishes. A retained label volume can outlive an edit, a
    /// change in series, the selected phase or the displayed reconstruction.
    private func maskGrid(_ layer: MaskLayer, in volume: CPRVolumeData) -> CurvedMPRVesselTrace.MaskGrid? {
        let phase = Int(_curMovieIndex)
        guard volume === cprVolumeData, !_highResolutionMode, let viewer2D,
              let store = ViewerMaskLayers.existing(for: viewer2D), !store.masksHidden,
              let current = store.hostLayer(layer.id), current.key == layer.key, current.key.phase == phase,
              !current.key.studyInstanceUID.isEmpty, !current.key.frameOfReferenceUID.isEmpty,
              current.voxelRevision == layer.voxelRevision, current.paletteRevision == layer.paletteRevision,
              current.isVisible, current.opacity > 0, current.viewerOpacity > 0,
              let affine = current.grid?.affine, let placement = current.placement,
              current.volume.columns == volume.pixelsWide, current.volume.rows == volume.pixelsHigh,
              current.volume.slices == volume.pixelsDeep, let pixels = pixListStorage[phase].object,
              let laid = store.navigationImages(layer: current)?.images, laid.count == pixels.count else { return nil }
        let turned = laid.first !== (pixels.firstObject as? DCMPix) // this window may have turned the stack since the mask was laid
        for (z, image) in laid.enumerated() {
            guard image === (pixels[turned ? laid.count - 1 - z : z] as? DCMPix), image.pixelSpacingX == placement.columnSpacing,
                  image.pixelSpacingY == placement.rowSpacing else { return nil }
        }
        return CurvedMPRVesselTrace.MaskGrid(dimensions: SIMD3(current.volume.columns, current.volume.rows, current.volume.slices),
                                            origins: placement.origins, column: affine.columnStep, row: affine.rowStep,
                                            transform: volume.volumeTransform, turned: turned)
    }

    private func maskPathRefused() {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Path Assistant error", comment: "")
        alert.informativeText = NSLocalizedString("No continuous branch could be verified. Check the mask, first point, phase and original resolution. The path was kept.", comment: "Curved MPR")
        alert.beginSheetModal(for: window)
    }

    private func chooseMaskPath() {
        guard !vesselTrace.isRunning, let window, window.attachedSheet == nil, let viewer2D,
              let store = ViewerMaskLayers.existing(for: viewer2D), let volume = cprVolumeData,
              let before = _curvedPath?.copy() as? CPRCurvedPath, let root = before.nodes.firstObject as? NSValue,
              delegateCurveViewDebugging().count == 0 else { return maskPathRefused() }
        var options = [(MaskLayer, MaskLabel, CurvedMPRVesselTrace.MaskGrid)]()
        for layer in store.hostLayers {
            guard let grid = maskGrid(layer, in: volume) else { continue }
            let seed = grid.voxel(root.n3VectorValue())
            let shape = SIMD3(layer.volume.columns, layer.volume.rows, layer.volume.slices)
            guard (0..<3).allSatisfy({ seed[$0] > -0.5 && seed[$0] < Double(shape[$0]) - 0.5 }) else { continue }
            let p = SIMD3<Int>(seed.rounded(.toNearestOrAwayFromZero))
            let i = p.x + shape.x * (p.y + shape.y * p.z)
            let value: Int = layer.volume.storage.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                layer.volume.bytesPerLabel == 1 ? Int(bytes[i]) : Int(bytes.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
            }
            guard let label = layer.labels.first(where: { $0.value == value && $0.isVisible && ($0.opacity ?? 1) > 0 }) else { continue }
            options.append((layer, label, grid))
        }
        guard !options.isEmpty else { return maskPathRefused() }
        let names = options.map { "\($0.0.name) · \($0.1.name)" }
        guard let choice = CurvedMPRMaskChoice(title: NSLocalizedString("Segment", comment: ""), items: names).runModal() else { return }
        let (layer, label, grid) = options[choice]
        let stillCurrent = { @MainActor [weak self] in
            guard let self else { return false }
            return self.maskGrid(layer, in: volume) != nil && Self.sameNodes(self._curvedPath?.nodes, before.nodes)
                && self.delegateCurveViewDebugging().count == 0
        }
        guard stillCurrent() else { return }
        let mask = layer.volume
        vesselTrace.startMask(labels: mask.storage.data, bytesPerLabel: mask.bytesPerLabel, value: label.value,
                              dimensions: SIMD3(mask.columns, mask.rows, mask.slices), spacing: grid.spacing,
                              start: grid.voxel(root.n3VectorValue()), window: window) { [weak self] result in
            guard let self, let window = self.window, stillCurrent() else { return }
            guard case .success(let branches) = result else { return self.maskPathRefused() }
            let items = branches.map { branch in
                let end = grid.patient(branch.nodes[branch.nodes.count - 1])
                return String.localizedStringWithFormat("%.1f mm   ·   LPS (%.1f, %.1f, %.1f) mm", branch.lengthMM,
                                                        Double(end.x), Double(end.y), Double(end.z))
            }
            let title = NSLocalizedString("Choose a branch by length and endpoint. Check the path on the source images.", comment: "Curved MPR")
            CurvedMPRMaskChoice(title: title, items: items).beginSheet(for: window) { [weak self] index in
                guard let self, let index, stillCurrent() else { return }
                self.showMaskBranch(branches[index].nodes, grid: grid)
            }
        }
    }

    /// The branch chosen as the path of the window, one Cmd-Z away from the one before.
    private func showMaskBranch(_ nodes: [SIMD3<Double>], grid: CurvedMPRVesselTrace.MaskGrid) {
        let path = CPRCurvedPath()
        path.holdsPathRebuild = true
        for (i, node) in nodes.enumerated() { path.insertPatientNode(grid.patient(node), at: UInt(i)) }
        path.holdsPathRebuild = false
        guard Self.followsMask(path, nodes: nodes, grid: grid) else { return self.maskPathRefused() }
        self.add(toUndoQueue: "curvedPath")
        self.forgetCenterlineIfNodesChange(to: path)
        self.curvedPath = path
        self.showChangedCurvedPath()
    }

    /// Each graph edge spans a filled box of adjacent voxels. Its cubic
    /// stays in that box if both control points and endpoints do.
    private static func followsMask(_ path: CPRCurvedPath, nodes: [SIMD3<Double>], grid: CurvedMPRVesselTrace.MaskGrid) -> Bool {
        guard nodes.count >= 3, let curve = path.bezierPath, curve.elementCount() == nodes.count else { return false }
        for i in 1..<nodes.count {
            var a = N3VectorZero, b = N3VectorZero, end = N3VectorZero
            let kind = curve.element(at: i, control1: &a, control2: &b, endpoint: &end)
            guard kind == Int(N3CurveToBezierPathElement.rawValue) || kind == Int(N3LineToBezierPathElement.rawValue) else { return false }
            for point in (kind == Int(N3CurveToBezierPathElement.rawValue) ? [a, b, end] : [end]) {
                let p = grid.voxel(point)
                for axis in 0..<3 {
                    let first = nodes[i - 1][axis], last = nodes[i][axis]
                    guard p[axis] > min(first, last) - 0.5 && p[axis] < max(first, last) + 0.5 else { return false }
                }
            }
        }
        return true
    }

    /// Vessel Analysis, the 2D viewer's 8th reconstruction, in a window that shows
    /// the path saved for the series or the window's: the Curved Path tool from two
    /// new points, the path shown kept and one Cmd-Z away, and the Path Assistant on the second.
    @objc(beginVesselAnalysis)
    public dynamic func beginVesselAnalysis() {
        vesselAnalysis = VesselAnalysisTrigger()
        if (_curvedPath?.nodes.count ?? 0) > 0, self.delegateCurveViewDebugging().count == 0, let plane = mprView1 {
            self.cprViewWillEditCurvedPath(plane)
            pathLibrary.beginPath()
            plane.curvedPath?.clearPath()
            self.cprViewDidUpdateCurvedPath(plane)
            self.cprViewDidEditCurvedPath(plane)
        }
        self.curvedPathCreationMode = true // With the Curved Path tool.
    }

    /// Back to the Curved MPR as it always opened (the 2D viewer's 3D Curved-MPR), the path kept.
    func endVesselAnalysis() { vesselAnalysis = nil }
    var isInVesselAnalysis: Bool { vesselAnalysis != nil }

    /// After an edit of the path: the Path Assistant's path held for the edit's end, or in Vessel
    /// Analysis a trace of the two points just marked; a trace under way that is given up for them traces them.
    private func traceIfVesselAnalysisAsks() {
        let nodes = (_curvedPath?.nodes as? [NSValue] ?? []).map { $0.n3VectorValue() }.map { SIMD3(Double($0.x), Double($0.y), Double($0.z)) }
        if !vesselTrace.editEnded(), !vesselTrace.isRunning, vesselAnalysis?.shouldTrace(nodes: nodes) == true { self.assistedCurvedPath(nil) }
    }

    @objc(onSliderEnabled)
    private dynamic func onSliderEnabled() -> Bool {
        if (centerline?.count ?? 0) > 0 && (_curvedPath?.nodes.count ?? 0) > 2 {
            return true
        } else {
            return false
        }
    }

    @IBAction @objc(onSliderMove:)
    public dynamic func onSliderMove(_ sender: Any!) {
        if (centerline?.count ?? 0) > 0 && (_curvedPath?.nodes.count ?? 0) > 2 {
            // Counted signed over the whole path, its nodes and those the slider
            // can bring back, and stopped when a step changes nothing: a node
            // that could not go or come back kept the loop running.
            let target = CurvedMPRPathAssistant.simplificationTarget(pathNodeCount: _curvedPath?.nodes.count ?? 0, removedNodeCount: delHistory?.count ?? 0,
                                                                     sliderPercent: pathSimplificationSlider?.floatValue ?? 0)
            // The steps change the nodes; the path is rebuilt and shown once,
            // at the end, as the last step left it, rather than at each node.
            // CPR.xib makes the slider send this on mouse up: sent at each
            // value it went through, it simplified and redrew the path each
            // time, and held the main thread for up to 70 s with 200 nodes.
            var changed = false
            let path = _curvedPath
            path?.holdsPathRebuild = true
            CurvedMPRPathAssistant.simplify(toward: target,
                                            nodeCount: { self._curvedPath?.nodes.count ?? 0 },
                                            removeNode: { if self.removeCheapestNode() { changed = true } },
                                            restoreNode: { if self.restoreLastRemovedNode() { changed = true } })
            path?.holdsPathRebuild = false
            if changed {
                self.showChangedCurvedPath()
            }
        }
        self.willChangeValue(forKey: "onSliderEnabled")
        self.didChangeValue(forKey: "onSliderEnabled")
    }

    @objc(CPRViewDidEditAssistedCurvedPath:)
    public dynamic func cprViewDidEditAssistedCurvedPath(_ CPRMPRDCMView: Any!) {
        debugAssert(self.delegateCurveViewDebugging().contains(valueWithPointer(CPRMPRDCMView)) == true)
        self.delegateCurveViewDebugging().remove(valueWithPointer(CPRMPRDCMView))

        // this is a bit of a hack, but the -[self setCurvedPath] will change the initial angle if it was N3VectortZero
        if N3VectorEqualToVector(curvedPathOf(CPRMPRDCMView)?.initialNormal ?? N3Vector(), N3VectorZero) {
            setCurvedPathOf(CPRMPRDCMView, self.curvedPath)
        }

        mprView1?.curvedPath = _curvedPath
        mprView2?.curvedPath = _curvedPath
        mprView3?.curvedPath = _curvedPath
        cprView?.curvedPath = _curvedPath
        topTransverseView?.curvedPath = _curvedPath
        middleTransverseView?.curvedPath = _curvedPath
        bottomTransverseView?.curvedPath = _curvedPath
    }
}

/// The VRView of a VRController, typed by the messages the CPR sends it:
/// VRView adopts HorosMPRVRViewMessages in VRView+CAPI.m, so a VRView that
/// did not would stop here rather than ignore every message.
private func messagesView(_ view: Any?) -> (NSView & HorosMPRVRViewMessages)? {
    guard let view = view else { return nil }
    return (view as! NSView & HorosMPRVRViewMessages)
}

/// A "%@" argument for the exception an @catch logged.
private func exceptionArg(_ error: Error) -> NSObject {
    return ((error as NSError).userInfo[HorosObjCExceptionKey] as? NSException) ?? (error as NSError)
}

/// A double converted to NSUInteger (fcvtzu): negative and NaN to 0, saturated.
private func cUInt(_ x: Double) -> UInt {
    if x.isNaN || x <= 0 { return 0 }
    if x >= 18446744073709551615.0 { return UInt.max }
    return UInt(x)
}
