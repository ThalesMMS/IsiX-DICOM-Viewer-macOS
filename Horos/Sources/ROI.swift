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
import IsiXROI
import IsiXSegmentation

/// Region of Interest on a 2D image: a length (tMesure), a rectangle (tROI),
/// an oval, an open or closed polygon, an angle, a text, an arrow, a pencil
/// stroke, a 2D point, a brush (tPlain), a layer, an axis, a dynamic angle and
/// TAGT (two parallel lines and one perpendicular line).
///
/// The class keeps the Objective-C name, selectors and archived form it had:
/// ROI files, ROI SRs, the pasteboard and plugins hold ROIs by that name. Its
/// work is in extensions by responsibility: geometry and exported values
/// (ROI+Geometry), mouse interaction (ROI+Interaction), the brush mask
/// (ROI+Brush), the layer image (ROI+Layer), drawing (ROI+Drawing) and labels
/// (ROI+Label). The measurements, statistics, archive format, outline spline,
/// brush mask arithmetic and drag constraints are in the internal module
/// IsiXROI.
///
/// Instance variables became stored properties of the same names, so that
/// key-value coding reaches them as it did (DCMView sorts the labels by
/// `uniqueID`). The public properties keep their accessors, including those
/// that do more than set a value.
@objc(ROI)
public class ROI: NSObject, NSCoding {

    // MARK: Settings

    /// The ROI preferences, read once by +loadDefaultSettings and written back
    /// by +saveDefaultSettings: the thickness, opacity and colour a new ROI
    /// gets, set again from the last ROI changed "globally". The ROI code runs
    /// on any thread: it reads them from a snapshot, which the main thread
    /// replaces from the preferences.
    typealias Settings = ROISettings
    private static let settingsSnapshot = PreferenceSnapshot(Settings())
    static var settings: Settings {
        get { settingsSnapshot.value }
        set { settingsSnapshot.replace(newValue) }
    }
    /// The height of a label line, in points, set by the views from their label font.
    nonisolated(unsafe) static var fontHeight: Float = 0
    nonisolated(unsafe) static var defaultNameValue: String?
    /// The identifiers of ROIs, which order their labels.
    nonisolated(unsafe) static var nextUniqueID: Int32 = 0
    /// The next colour of the rotation, when the preferences ask for one.
    nonisolated(unsafe) static var colorRotationState = 0
    static let colorRotationTable: [RGBColor] = [
        RGBColor(red: 49087, green: 32639, blue: 65535),   // pastel purple bf7fff
        RGBColor(red: 0, green: 65535, blue: 0),           // default green
        RGBColor(red: 63993, green: 48830, blue: 0),       // topaz
        RGBColor(red: 60138, green: 28270, blue: 13621),   // carrot orange
        RGBColor(red: 0, green: 24672, blue: 36494),       // madonna blue
        RGBColor(red: 22102, green: 9509, blue: 22102),    // grape
        RGBColor(red: 32639, green: 65535, blue: 32639),   // pastel green 7fff7f
        RGBColor(red: 65535, green: 65534, blue: 32639),   // pastel yellow ffff7f
        RGBColor(red: 65535, green: 32639, blue: 32639),   // pastel orange ff7f7f
        RGBColor(red: 32639, green: 49087, blue: 65535),   // pastel blue 7fbfff
    ]
    /// `M_PI / 180.0f`, kept in a float.
    static let deg2rad = Float(Double.pi / 180.0)
    /// The points of an oval's outline.
    static let circleResolution = 200

    // MARK: Stored state (the former instance variables)

    // A plugin built for the former Horos or OsiriX SDK reads and writes the
    // instance variables that SDK's header declared directly, from a subclass
    // or from a category of ROI, at the offset the application exports for
    // each (_OBJC_IVAR_$_ROI.<name>, a linker alias of the field's offset).
    // Each is therefore a stored field of this class with the type the C
    // declaration had in memory - never private, lazy, weak, observed or
    // inside another value - and with the ownership that code gave it. A
    // field takes the SDK's name, or that name after an underscore where an
    // Objective-C property has it. A direct write by a plugin calls no setter
    // and posts no change.

    final var roiLock: NSRecursiveLock?
    /// The brush's mask and where it lies; the bytes are this ROI's. `mask`
    /// (ROI+Brush) is these seven as the module's value.
    final var _textureWidth: Int32 = 0, _textureHeight: Int32 = 0
    final var _textureBuffer: UnsafeMutablePointer<UInt8>?
    /// The mask's outline, drawn around a selected brush; derived from the mask.
    final var textureBufferSelected: UnsafeMutablePointer<UInt8>?
    /// The mask as it was last edited, once its image moved or changed its pixels (ROI+Brush).
    @nonobjc final var brushReference: ROIBrushReference?
    /// On a slice corrected for a gantry tilt, where the correction or the
    /// reading of the ROI put it, and where that is in the pixels of the file.
    @nonobjc final var tiltedPlace: (shown: ROIPixelPlace, file: ROIPixelPlace)?
    /// A mark of the DICOM presentation state applied to the images, part of
    /// the view: it is not saved with the ROIs of the user, and another state
    /// takes its place (ViewerPresentationState). A copy the user makes is a ROI.
    @nonobjc final var isPresentationAnnotation = false
    /// A marker that the layer's pixels in `mask.buffer` are current.
    @objc final var ctxArray: NSMutableArray? = NSMutableArray()
    @objc final var textArray: NSMutableArray? = NSMutableArray()
    final var _textureUpLeftCornerX: Int32 = 0, _textureUpLeftCornerY: Int32 = 0
    final var _textureDownRightCornerX: Int32 = 0, _textureDownRightCornerY: Int32 = 0
    final var textureFirstPoint: Int32 = 0

    // Optional as every object the SDK declared: a plugin may store nil.
    final var _points: NSMutableArray! = NSMutableArray()
    final var _zPositions: NSMutableArray! = NSMutableArray()
    final var _rect = NSRect.zero
    @objc final var _hasIsSpline = false
    @objc final var _isSpline = false

    final var _type: ToolMode = .tWL
    @objc final var mode = ROI_sleep
    @objc final var previousMode = ROI_sleep
    final var _needQuartz = false

    final var _thickness: Float = 0
    @objc final var fill = false
    final var _opacity: Float = 0
    final var color = RGBColor(red: 0, green: 0, blue: 0)

    @objc final var closed = false
    final var _clickInTextBox = false

    final var _name: NSString?
    final var _comments: NSString?

    final var _pixelSpacingX: Double = 0
    final var _pixelSpacingY: Double = 0
    final var _imageOrigin = NSPoint.zero

    // Tracking
    final var _mouseOverROI = false
    @objc final var PointUnderMouse: Int32 = -1
    @objc final var selectedModifyPoint = -1
    final var _clickPoint = NSPoint.zero
    @objc final var previousPoint = NSPoint.zero
    @objc final var originAnchor = NSPoint.zero

    final unowned(unsafe) var _curView: DCMView?
    /// The address of the view whose links (ROIViewLinks) list this ROI: the
    /// one the setter of curView stored last, until that view is released.
    final var linkedView: UnsafeRawPointer?
    /// What the ROI was drawn on last, which its label measured.
    @nonobjc final var drawnImage: ROIDrawnImage?
    final var _pix: DCMPix?

    final var rmean: Float = 0, rmax: Float = 0, rmin: Float = 0, rdev: Float = 0, rtotal: Float = 0, rskewness: Float = 0, rkurtosis: Float = 0
    final var Brmean: Float = 0, Brmax: Float = 0, Brmin: Float = 0, Brdev: Float = 0, Brtotal: Float = 0, Brskewness: Float = 0, Brkurtosis: Float = 0
    final var Brmedian: Double = 0

    final var _mousePosMeasure: Float = 0

    /// The SDK's text texture of a text ROI, a class that drew with OpenGL:
    /// nothing of the application is behind it. The string is `textString`.
    final var stringTex: AnyObject?
    final var stanStringAttrib: NSMutableDictionary?
    final var stringTextureCache: NSCache<NSArray, AnnotationText>?

    final var _parentROI: ROI?

    /// Where the label is, in the view's backing pixels from its centre.
    @objc final var drawRect = NSRect.zero

    @objc final var offsetTextBox_x: Float = 0
    @objc final var offsetTextBox_y: Float = 0

    final var _textualBoxLine1: NSString?, _textualBoxLine2: NSString?, _textualBoxLine3: NSString?
    final var _textualBoxLine4: NSString?, _textualBoxLine5: NSString?, _textualBoxLine6: NSString?

    final var _displayCalciumScoring = false
    final var _calciumThreshold: Int32 = 0
    final var _sliceThickness: Double = 0
    final var _calciumCofactor: Int32 = 0

    final var _layerReferenceFilePath: NSString?
    final var _layerImage: NSImage?
    @objc final var layerImageJPEG: NSData?
    final var _layerPixelSpacingX: Float = 0, _layerPixelSpacingY: Float = 0
    final var _isLayerOpacityConstant = false
    final var _canColorizeLayer = false
    /// Its setter is -setCanResizeLayer:, which the viewer sends to a new layer.
    @objc final var canResizeLayer = false
    @objc final var layerColor: NSColor?

    /// Not archived: valid during the life of the ROI only.
    @objc final var uniqueID: NSNumber?
    final var _groupID: TimeInterval = 0
    /// What ties the label of a ratio to the two Lengths it divides: a Length
    /// a ratio uses has an identifier, and the label names its two. Archived,
    /// and kept by a copy, so that an undone ratio is a ratio again.
    final var ratioLink = ROIRatioLink.none

    final var _displayTextualData = false
    final var _displayCMOrPixels = false

    final var _locked = false
    final var _selectable = false
    final var _isAliased = false
    final var _originalIndexForAlias: Int32 = 0

    final var _hidden = false
    /// The SDK's three textures of a label's lines; as `stringTex`.
    final var stringTexA: AnyObject?, stringTexB: AnyObject?, stringTexC: AnyObject?
    final var _textNameOnly = false
    final var hasTextureLabelPoint = false
    final var textureLabelPointBuffer: UnsafeMutablePointer<UInt8>?
    final var textureLabelPointValue = NSPoint.zero

    // What only older copies of the SDK's header declare, exported as the
    // rest. None has state here, and each stays 0, NO or nil unless a plugin
    // writes it: the display lists of an OpenGL font and the textures of a
    // brush, with the flags, the sizes and the buffer of their upload, which
    // nothing draws with now (the buffer is freed with the ROI, as the mask
    // is; fontSize was the view's own table, and is not); the identifiers of
    // the structured report a ROI was archived in and of the image it
    // referred to, which the report and the image's own list keep now; and
    // the lines of the label as C text, which are the strings textualBoxLine1
    // to 6, written at every draw.
    final var fontListGL = 0
    final var fontSize: UnsafeMutablePointer<Int>?
    final var textureName: UInt32 = 0, textureName2: UInt32 = 0
    final var needsLoadTexture = false, needsLoadTexture2 = false
    final var oldTextureWidth: Int32 = 0, oldTextureHeight: Int32 = 0
    final var tempTextureBuffer: UnsafeMutablePointer<UInt8>?
    final var _roiSeriesInstanceUID: NSString?, _sopInstanceUID: NSString?
    final var _referencedSOPInstanceUID: NSString?, _referencedSOPClassUID: NSString?
    final var _frameNumber: Int32 = 0
    final var line1 = IsiXROILabelLineText(), line2 = IsiXROILabelLineText(), line3 = IsiXROILabelLineText()
    final var line4 = IsiXROILabelLineText(), line5 = IsiXROILabelLineText(), line6 = IsiXROILabelLineText()

    // What the application keeps beside the SDK's instance variables.

    /// A text ROI's string.
    final var textString: NSString?
    final var _median: Double = 0

    /// The layer image's ARGB pixels in `mask.buffer`.
    final var layerPixelsWidth: Int32 = 0, layerPixelsHeight: Int32 = 0, layerPixelsRowBytes: Int32 = 0
    /// The segments of the textual box lines written by setTextualBoxLine(_:segments:), by line number.
    final var textualBoxSegments: NSDictionary?
    /// What names this ROI across sessions, the same once the series is
    /// saved and opened again; nil until something asks for it, so that a
    /// ROI nobody asked about is archived as it always was. Archived in the
    /// place of the tie to a ratio, and read from the tie of a ROI that has
    /// one (ROIPersistentIdentifier); a copy of the ROI does not take it.
    final var persistentID: UUID?

    final var structureLink: ROIStructureLink?
    /// Supplied for the current planar draw only. Measurements are derived
    /// from the live masks, never restored from an earlier label.
    final var structureMeasurements: ROIGroupMeasurements?
    final var quantitativeResult: QuantitativeStatistics?
    final var fusedQuantitativeResult: QuantitativeStatistics?
    final var mskLink: MSKROILink?
    /// What ties the ROI to its copies in the series propagated with its own,
    /// or a copy to its ROI (ROISeriesPropagation). Archived; an undo or a redo
    /// keeps it, and a copy the user makes is another ROI, without it.
    @nonobjc final var seriesTie: ROISeriesTie?

    // MARK: Notifications

    /// The views and windows that observe ROI notifications run on the main
    /// thread, and the Swift ones check it when the notification calls them. A
    /// ROI changed on another thread - read for the web portal, or for a
    /// database repair - tells them there, keeping the ROI until they have
    /// been told.
    final func postChange(_ userInfo: [AnyHashable: Any]? = nil) {
        if ROI.changesQuietly { return }
        var details = userInfo ?? [:]
        if details[OsirixROIChangeUserInfoChangeKey] == nil {
            details[OsirixROIChangeUserInfoChangeKey] = "modified"
        }
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .OsirixROIChange, object: self, userInfo: details)
        } else {
            // The block keeps the ROI and its user info, as the Objective-C block did.
            nonisolated(unsafe) let roi = self, info = details
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .OsirixROIChange, object: roi, userInfo: info)
            }
        }
    }

    /// A ROI being created or decoded is in no list yet, and one being
    /// deallocated is in none any more: off the main thread no view can be
    /// showing it, so only the main thread tells the observers.
    final func postOnMainThreadOnly(_ name: Notification.Name) {
        // Only creation and decoding use this path for changes. Ordinary edits
        // leave out the added detail, and removal keeps its own notification.
        let details = name == .OsirixROIChange ? [OsirixROIChangeUserInfoChangeKey: "modified",
                                                 OsirixROIChangeUserInfoModifiedKey: OsirixROIChangeUserInfoModifiedAddedValue] : nil
        if Thread.isMainThread {
            NotificationCenter.default.post(name: name, object: self, userInfo: details)
        }
    }

    private static let quietDecodingKey = "HorosROIQuietDecoding"

    /// Runs `body` with the ROIs it decodes on this thread silent: they do not
    /// post OsirixROIChange. For an archive read only to count its ROIs, as the
    /// import does with an SR: those ROIs belong to no viewer, and an observer
    /// that looks for one there (ROI-Enhancement's list, on a viewer being
    /// closed) crashed on it.
    static func decodingQuietly<T>(_ body: () -> T) -> T {
        var result: T?
        marking(quietDecodingKey) { result = body() }
        return result!
    }

    /// Runs `body` with `key` marked on this thread. An NSException that
    /// `body` raises unwinds past a defer, so it is caught to take the mark
    /// off the thread and raised again.
    private static func marking(_ key: String, _ body: () -> Void) {
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[key]
        dictionary[key] = true
        let raised = HorosObjCException.caught(body)
        dictionary[key] = previous
        if let raised { raised.raise() }
    }

    private static var decodesQuietly: Bool { Thread.current.threadDictionary[quietDecodingKey] != nil }

    private static let quietChangesKey = "HorosROIQuietChanges"

    /// Runs `body` with the ROIs it makes and changes on this thread silent:
    /// they do not post OsirixROIChange, neither when made nor when their
    /// name or mode is set. For ROIs made or changed many at a time, which
    /// the caller then announces once: thousands of ROIs told one by one to
    /// every observer of the application take most of the time of making
    /// them. A ROI that leaves still says so.
    static func changingQuietly<T>(_ body: () throws -> T) throws -> T {
        var result: Result<T, any Error>?
        marking(quietChangesKey) { result = Result { try body() } }
        return try result!.get()
    }

    private static var changesQuietly: Bool { Thread.current.threadDictionary[quietChangesKey] != nil }

    private static let announcedReleaseKey = "HorosROIAnnouncedRelease"

    /// Runs `body` with the ROIs deallocated in it on this thread silent:
    /// they do not post OsirixRemoveROI as they go. For ROIs taken out of
    /// their lists many at a time by a caller that has told the observers of
    /// each one's removal, with the ROI: the notice each would give again as
    /// it is deallocated doubles what every observer of the application
    /// hears. A ROI something else keeps past `body` says so when it goes.
    static func releasingAnnounced(_ body: () -> Void) {
        marking(announcedReleaseKey, body)
    }

    private static var releasesAnnounced: Bool { Thread.current.threadDictionary[announcedReleaseKey] != nil }

    /// Measurement scratch objects and queued undo copies have never been
    /// in a slice. An undo copy becomes visible when its state is restored.
    final var isUnlistedCopy = false

    // MARK: Class settings

    @objc(setFontHeight:)
    public final class func setFontHeight(_ f: Float) {
        fontHeight = f
    }

    @objc public final class func saveDefaultSettings() {
        let s = settings
        guard s.loaded else { return }
        s.write(to: PreferencesSource.process.preferences)
    }

    @objc public final class func loadDefaultSettings() {
        settings = Settings(preferences: PreferencesSource.process.preferences)
    }

    @discardableResult
    @objc public final class func splineForROI() -> Bool {
        return settings.spline
    }

    @objc(setDefaultName:)
    public final class func setDefaultName(_ n: String!) {
        defaultNameValue = n
    }

    @discardableResult
    @objc public final class func defaultName() -> String! {
        return defaultNameValue
    }

    @objc(setDefaultName:)
    public final func setDefaultName(_ n: String!) { ROI.setDefaultName(n) }

    @discardableResult
    @objc public final func defaultName() -> String! { return ROI.defaultNameValue }

    // MARK: Initialization

    /// -init of NSObject, which -copyWithZone: calls: every value zero.
    @objc public required override init() {
        super.init()
    }

    /// Creates a new ROI, with the pixel resolution of its image and the image's origin.
    @objc(initWithType:::)
    public convenience init!(type itype: ToolMode, _ ipixelSpacing: Float, _ iimageOrigin: NSPoint) {
        self.init(type: itype, ipixelSpacing, ipixelSpacing, iimageOrigin)
    }

    /// Creates a new ROI, with the pixel width and height of its image and the image's origin.
    @objc(initWithType::::)
    public dynamic init!(type itype: ToolMode, _ ipixelSpacingx: Float, _ ipixelSpacingy: Float, _ iimageOrigin: NSPoint) {
        super.init()
        let s = ROI.settings
        uniqueID = NSNumber(value: ROI.takeUniqueID())
        _groupID = 0.0
        PointUnderMouse = -1
        selectedModifyPoint = -1
        ctxArray = NSMutableArray(capacity: 10)
        textArray = NSMutableArray(capacity: 10)
        _opacity = 1.0
        _selectable = true
        _locked = false
        _type = itype
        mode = ROI_sleep
        _parentROI = nil
        previousPoint = NSPoint(x: -1000, y: -1000)

        if _type == .tText { _thickness = s.textThickness }
        else if _type == .tArrow { _thickness = s.arrowThickness }
        else if _type == .tPlain { _thickness = s.regionThickness }
        else { _thickness = s.thickness }

        _opacity = s.opacity

        if PreferencesSource.process.preferences[ViewerPreferences.roiColorRotation] {
            color = ROI.colorRotationTable[ROI.colorRotationState % 10]
            ROI.colorRotationState += 1
        } else {
            color = RGBColor(red: ROI.colorComponent(s.colorR), green: ROI.colorComponent(s.colorG), blue: ROI.colorComponent(s.colorB))
        }

        _mousePosMeasure = -1
        _pixelSpacingX = Double(ipixelSpacingx)
        _pixelSpacingY = Double(ipixelSpacingy)
        _imageOrigin = iimageOrigin
        _points = NSMutableArray()
        _zPositions = NSMutableArray()
        _comments = ROI.empty
        textString = nil
        resetStatistics()

        if _type == .tText {
            stanStringAttrib = ROI.labelAttributes(size: 12.0 + Double(_thickness) * 2)
            self.name = NSLocalizedString("Double-Click to edit", comment: "")   // Recompute the texture
            color = RGBColor(red: ROI.colorComponent(s.textColorR), green: ROI.colorComponent(s.textColorG), blue: ROI.colorComponent(s.textColorB))
        } else if _type == .tPlain {
            mask = ROIBrushMask()
            _textureWidth = 128
            _textureHeight = 128
            textureFirstPoint = 0
            _thickness = s.regionThickness
            color = RGBColor(red: ROI.colorComponent(s.regionColorR), green: ROI.colorComponent(s.regionColorG), blue: ROI.colorComponent(s.regionColorB))
            _opacity = s.regionOpacity
            self.name = NSLocalizedString("Region", comment: "")
        } else if _type == .tLayerROI {
            _layerReferenceFilePath = ROI.empty
            _layerImage = nil
            _layerPixelSpacingX = Float(1.0 / 72.0 * 25.4)   // 1/72 inch in millimetres
            _layerPixelSpacingY = _layerPixelSpacingX
            self.name = NSLocalizedString("Layer", comment: "")
            _textualBoxLine1 = ROI.empty
            _textualBoxLine2 = ROI.empty
            _textualBoxLine3 = ROI.empty
            _textualBoxLine4 = ROI.empty
            _textualBoxLine5 = ROI.empty
            _textualBoxLine6 = ROI.empty
            forgetLayerPixels()
        } else {
            self.name = NSLocalizedString("Unnamed", comment: "")
        }

        _displayTextualData = true

        if AnnotationLevel.revealROIs() {
            ROI.setViewDefaults()
        }
        if !ROI.changesQuietly { postOnMainThreadOnly(.OsirixROIChange) }
    }

    /// A brush ROI of the `tWidth` × `tHeight` bytes of `tBuff`, whose upper
    /// left corner is at (`posX`, `posY`) in the image.
    @objc(initWithTexture:textWidth:textHeight:textName:positionX:positionY:spacingX:spacingY:imageOrigin:)
    public dynamic init!(texture tBuff: UnsafeMutablePointer<UInt8>!, textWidth tWidth: Int32, textHeight tHeight: Int32, textName tName: String!,
                 positionX posX: Int32, positionY posY: Int32, spacingX ipixelSpacingx: Float, spacingY ipixelSpacingy: Float,
                 imageOrigin iimageOrigin: NSPoint) {
        super.init()
        if tWidth < 0 || tHeight < 0 { return nil }
        guard let copy = malloc(Int(tWidth) &* Int(tHeight))?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let s = ROI.settings

        // As the other ROIs are.
        uniqueID = NSNumber(value: ROI.takeUniqueID())
        _groupID = 0.0
        PointUnderMouse = -1
        selectedModifyPoint = -1
        ctxArray = NSMutableArray(capacity: 10)
        textArray = NSMutableArray(capacity: 10)
        _selectable = true
        _locked = false
        _type = .tPlain
        mode = ROI_sleep
        _parentROI = nil
        _thickness = 2.0
        _opacity = 0.5
        _mousePosMeasure = -1
        _pixelSpacingX = Double(ipixelSpacingx)
        _pixelSpacingY = Double(ipixelSpacingy)
        _imageOrigin = iimageOrigin
        _points = NSMutableArray()
        _zPositions = NSMutableArray()
        _comments = ROI.empty
        textString = nil
        resetStatistics()
        previousPoint = NSPoint(x: -1000, y: -1000)

        // A brush's own.
        textureFirstPoint = 1   // the texture has its first point
        mask.buffer = copy
        mask.upLeftX = posX
        mask.upLeftY = posY
        mask.downRightX = posX &+ tWidth &- 1
        mask.downRightY = posY &+ tHeight &- 1
        mask.width = tWidth
        mask.height = tHeight
        memcpy(copy, tBuff, Int(tHeight) &* Int(tWidth))
        _ = reduceTextureIfPossible()

        self.name = tName
        _displayTextualData = true

        _thickness = s.regionThickness
        color = RGBColor(red: ROI.colorComponent(s.regionColorR), green: ROI.colorComponent(s.regionColorG), blue: ROI.colorComponent(s.regionColorB))
        _opacity = s.regionOpacity

        if AnnotationLevel.revealROIs() {
            ROI.setViewDefaults()
        }
        if !ROI.changesQuietly { postOnMainThreadOnly(.OsirixROIChange) }
    }

    /// An archived ROI arrives from outside Horos - in an SR received by
    /// C-STORE, imported or read from media, in a .roi file, on the
    /// pasteboard. IsiXROI reads its values, in the order and of the classes
    /// encode(with:) writes them, and refuses the whole ROI when one is not;
    /// what is left here is what needs AppKit (the layer's colour and image)
    /// and the ROI's own fields.
    @objc(initWithCoder:)
    public required dynamic init?(coder: NSCoder) {
        super.init()
        uniqueID = NSNumber(value: ROI.takeUniqueID())
        _groupID = 0.0
        PointUnderMouse = -1
        selectedModifyPoint = -1
        _parentROI = nil

        var refusal = ROIArchiveRefusal.none
        let record = ROIArchiveCoder.read(from: coder, version: coder.version(forClassName: "ROI"),
                                          pointClass: MyPoint.self, colorClass: NSColor.self, refusal: &refusal)
        if refusal == .unsupportedTool { return nil }   // tBall and tOvalAngle, tools of a later format that the application does not have
        guard let record else {
            NSLog("Refused an archived ROI holding a value of another class or size than a ROI archives")
            return nil
        }

        _points = record.points ?? NSMutableArray()
        _rect = record.rect
        _type = ToolMode(rawValue: record.tool) ?? .tWL
        _needQuartz = record.needQuartz != 0
        _thickness = record.thickness
        fill = record.fill != 0
        _opacity = record.opacity
        color = RGBColor(red: ROI.colorComponent(record.colorRed), green: ROI.colorComponent(record.colorGreen),
                         blue: ROI.colorComponent(record.colorBlue))
        _name = record.name
        _comments = record.comments
        _pixelSpacingX = Double(record.pixelSpacingX)
        _pixelSpacingY = Double(record.pixelSpacingY)
        _imageOrigin = record.imageOrigin

        var valid = true
        if _type == .tPlain {
            mask.width = record.textureWidth
            mask.height = record.textureHeight
            mask.upLeftX = record.textureUpLeftCornerX
            mask.upLeftY = record.textureUpLeftCornerY
            mask.downRightX = record.textureDownRightCornerX
            mask.downRightY = record.textureDownRightCornerY
            let size = Int(mask.width) &* Int(mask.height)
            mask.buffer = malloc(Swift.max(size, 1))?.assumingMemoryBound(to: UInt8.self)
            if let buffer = mask.buffer {
                record.texture?.getBytes(buffer, length: size)
            } else {
                valid = false
            }
        }

        _zPositions = record.zPositions ?? NSMutableArray()
        offsetTextBox_x = record.offsetTextBoxX
        offsetTextBox_y = record.offsetTextBoxY
        _calciumThreshold = record.calciumThreshold
        _displayCalciumScoring = record.displayCalciumScoring
        _groupID = record.groupID
        if let tied = ROISeriesLink.read(record.link as String?) {
            seriesTie = ROISeriesTie(tied.link)
            record.link = tied.originalLink as NSString?
        }
        if let membership = MSKROILink.read(record.link as String?) {
            mskLink = membership.link
            record.link = membership.originalLink as NSString?
        }
        ratioLink = ROIRatioLink(archived: record.link as String?)
        persistentID = ROIPersistentIdentifier.identifier(archived: record.link as String?)

        if _type == .tLayerROI, let layer = record.layerImage {
            layerImageJPEG = layer
            _layerImage = NSImage(data: layer as Data)
            forgetLayerPixels()
        }
        _textualBoxLine1 = record.textualBoxLine1
        _textualBoxLine2 = record.textualBoxLine2
        _textualBoxLine3 = record.textualBoxLine3
        _textualBoxLine4 = record.textualBoxLine4
        _textualBoxLine5 = record.textualBoxLine5

        _isLayerOpacityConstant = record.isLayerOpacityConstant
        _canColorizeLayer = record.canColorizeLayer
        // Colorizing reads its RGB components, which a catalog or pattern colour does not have.
        if let archived = record.layerColor as? NSColor {
            layerColor = archived.usingColorSpace(.genericRGB)
            if layerColor == nil { valid = false }
        }
        _displayTextualData = record.displayTextualData
        if _type == .tPlain {
            if let link = ROIStructureLink.read(record.link as String?) {
                structureLink = link.structure
                persistentID = link.identifier
            } else if ratioLink == .none, record.link == nil || persistentID != nil,
                      abs(_opacity - 0.48) < 0.0001, let name = _name as String?,
                      let link = ROIStructureLink.legacy(name: name, opacity: _opacity,
                          format: NSLocalizedString("Structure %ld", comment: "Name of a new set of brush ROIs"),
                          anatomy: CTStructureTrace.Result.localizedAnatomy) {
                // Older automatic masks often already have an individual
                // plugin identifier. Keep it alongside the new group link.
                structureLink = link
                _displayTextualData = true
            }
        }
        canResizeLayer = record.canResizeLayer
        _selectable = record.selectable
        _locked = record.locked
        _isAliased = record.isAliased
        _isSpline = record.isSpline
        _hasIsSpline = record.hasIsSpline
        _textNameOnly = record.textNameOnly
        _hidden = record.hidden

        if !valid {
            NSLog("Refused an archived ROI holding a value of another class or size than a ROI archives")
            return nil
        }
        mode = ROI_sleep
        previousPoint = NSPoint(x: -1000, y: -1000)
        textString = nil
        resetStatistics()
        _mousePosMeasure = -1
        ctxArray = NSMutableArray(capacity: 10)
        textArray = NSMutableArray(capacity: 10)
        stanStringAttrib = ROI.labelAttributes(size: 12.0 + Double(_thickness) * 2)
        _ = reduceTextureIfPossible()

        if !ROI.decodesQuietly { postOnMainThreadOnly(.OsirixROIChange) }
    }

    @objc(encodeWithCoder:)
    public dynamic func encode(with coder: NSCoder) {
        ROI.setVersion(Int(ROIArchiveRecord.currentVersion))

        let record = ROIArchiveRecord()
        record.points = _points
        record.rect = _rect
        record.type = Float(_type.rawValue)
        record.needQuartz = _needQuartz ? 1 : 0
        record.thickness = _thickness
        record.fill = fill ? 1 : 0
        record.opacity = _opacity
        record.colorRed = Float(color.red)
        record.colorGreen = Float(color.green)
        record.colorBlue = Float(color.blue)
        record.name = _name
        record.comments = _comments
        record.pixelSpacingX = Float(_pixelSpacingX)
        record.pixelSpacingY = Float(_pixelSpacingY)
        record.imageOrigin = _imageOrigin
        if _type == .tPlain {
            record.textureWidth = mask.width
            record.textureHeight = mask.height
            record.textureUpLeftCornerX = mask.upLeftX
            record.textureUpLeftCornerY = mask.upLeftY
            record.textureDownRightCornerX = mask.downRightX
            record.textureDownRightCornerY = mask.downRightY
            record.texture = NSData(bytes: mask.buffer, length: Int(Int32(truncatingIfNeeded: Int(mask.width) &* Int(mask.height))))
        }
        record.zPositions = _zPositions
        record.offsetTextBoxX = offsetTextBox_x
        record.offsetTextBoxY = offsetTextBox_y
        record.calciumThreshold = _calciumThreshold
        record.displayCalciumScoring = _displayCalciumScoring
        record.groupID = _groupID
        record.link = ratioLink == .none ? nil : ratioLink.archived as NSString
        // A ROI without a tie writes its identifier, when it has one, where the tie goes.
        if ratioLink == .none, let persistentID {
            record.link = ROIPersistentIdentifier.archived(link: .none, identifier: persistentID) as NSString
        }
        if _type == .tPlain, let structureLink {
            record.link = structureLink.archived(identifier: persistentID) as NSString
        }
        if let mskLink {
            record.link = mskLink.archived(originalLink: record.link as String?) as NSString
        }
        if let link = seriesTie?.link {
            record.link = link.archived(originalLink: record.link as String?) as NSString
        }
        if _type == .tLayerROI {
            if layerImageJPEG == nil { generateEncodedLayerImage() }
            record.layerImage = layerImageJPEG
        }
        record.textualBoxLine1 = _textualBoxLine1
        record.textualBoxLine2 = _textualBoxLine2
        record.textualBoxLine3 = _textualBoxLine3
        record.textualBoxLine4 = _textualBoxLine4
        record.textualBoxLine5 = _textualBoxLine5
        record.isLayerOpacityConstant = _isLayerOpacityConstant
        record.canColorizeLayer = _canColorizeLayer
        record.layerColor = layerColor
        record.displayTextualData = _displayTextualData
        record.canResizeLayer = canResizeLayer
        record.selectable = _selectable
        record.locked = _locked
        record.isAliased = _isAliased
        record.isSpline = _isSpline
        record.hasIsSpline = _hasIsSpline
        record.textNameOnly = _textNameOnly
        record.hidden = _hidden
        record.emptyString = ROI.empty

        ROIArchiveCoder.write(record, to: coder)
    }

    /// The archive SDK callers and persisted SR comparisons use: a typedstream
    /// written by NSArchiver, which only Objective-C still reaches.
    @objc public final var data: Data! {
        let selector = NSSelectorFromString("archivedDataWithRootObject:")
        guard let writer = NSClassFromString("NSArchiver").map({ $0 as AnyObject }), writer.responds(to: selector) else {
            NSException(name: .internalInconsistencyException, reason: "The historical typedstream writer is unavailable.", userInfo: nil).raise()
            return nil
        }
        return writer.perform(selector, with: self)?.takeUnretainedValue() as? Data
    }

    /// The archive without what showing the ROI, or asking about it, writes in
    /// it: the lines of its label, measured again at each drawing in the
    /// language of the application, the spacing of the image it is drawn on,
    /// the frame of a text ROI, made of its text and the font of the moment,
    /// its persistent identifier and its tie to other series. Two states with the same content hold
    /// the same edits, whatever the windows that showed them.
    func editedContent() -> Data? {
        let lines = (_textualBoxLine1, _textualBoxLine2, _textualBoxLine3, _textualBoxLine4, _textualBoxLine5)
        let identifier = persistentID, tie = seriesTie, spacing = (_pixelSpacingX, _pixelSpacingY), rect = _rect
        defer {
            (_textualBoxLine1, _textualBoxLine2, _textualBoxLine3, _textualBoxLine4, _textualBoxLine5) = lines
            (_pixelSpacingX, _pixelSpacingY) = spacing
            _rect = rect
            persistentID = identifier
            seriesTie = tie
        }
        (_textualBoxLine1, _textualBoxLine2, _textualBoxLine3, _textualBoxLine4, _textualBoxLine5) = (nil, nil, nil, nil, nil)
        (_pixelSpacingX, _pixelSpacingY) = (0, 0)
        if _type == .tText { _rect.size = .zero }
        persistentID = nil
        seriesTie = nil
        return data
    }

    /// A copy of the ROI, as a new ROI: its own identifier and no group, its
    /// points and texture copied, asleep. Answers nil when its brush texture
    /// or layer image cannot be copied, as it always did: callers check.
    @objc(copyWithZone:)
    @discardableResult
    public dynamic func copyROI(with zone: NSZone?) -> ROI? {
        duplicate(reduceBrush: true)
    }

    /// A snapshot must preserve the exact mutable brush extent and bytes.
    /// Skip the bounds scan and potential second allocation of a normal
    /// brush copy. Subclasses keep their own copy implementation. Unlike a
    /// normal copy it is in the group of the ROI, which it stands for, hidden
    /// when the ROI is, and still a mark of a presentation state when the ROI
    /// is. It has the ROI's tie to its copies in other series.
    final func undoCopy() -> ROI? {
        let exact = Swift.type(of: self) == ROI.self && _type == .tPlain
        let snapshot = exact ? duplicate(reduceBrush: false) : copy() as? ROI
        snapshot?._groupID = _groupID
        snapshot?._hidden = _hidden
        snapshot?.isPresentationAnnotation = isPresentationAnnotation
        // One tie for both: it is the same ROI, propagated before or after.
        if seriesTie == nil { seriesTie = ROISeriesTie() }
        snapshot?.seriesTie = seriesTie
        return snapshot
    }

    private func duplicate(reduceBrush: Bool) -> ROI? {
        // A layer whose image cannot be decoded has no copy. The Objective-C
        // ROI found it out on a copy it then leaked; this one finds it out
        // before making the copy, which would otherwise be announced removed
        // when dropped, and skips the identifier the copy took.
        var layerJPEG: NSData?, layerImage: NSImage?
        if _type == .tLayerROI {
            layerJPEG = layerImageJPEG?.copy() as? NSData
            layerImage = layerJPEG.flatMap { NSImage(data: $0 as Data) }
            if layerImage == nil {
                _ = ROI.takeUniqueID()
                return nil
            }
        }

        let c = Swift.type(of: self).init()
        c.uniqueID = NSNumber(value: ROI.takeUniqueID())
        c._groupID = 0.0
        c.PointUnderMouse = -1
        c.selectedModifyPoint = -1
        c._parentROI = nil

        let a = NSMutableArray()
        for case let p as MyPoint in _points { a.add(p.copy(with: nil)) }
        c._points = a

        c._rect = _rect
        c._type = _type
        c._needQuartz = _needQuartz
        c._thickness = _thickness
        c.fill = fill
        c._opacity = _opacity
        c.color = color
        c._name = _name?.copy() as? NSString
        c._comments = _comments?.copy() as? NSString
        c._pixelSpacingX = _pixelSpacingX
        c._imageOrigin = _imageOrigin
        c._pixelSpacingY = _pixelSpacingY

        if c._type == .tPlain {
            c.mask.width = mask.width
            c.mask.height = mask.height
            c.mask.upLeftX = mask.upLeftX
            c.mask.upLeftY = mask.upLeftY
            c.mask.downRightX = mask.downRightX
            c.mask.downRightY = mask.downRightY
            let size = Int(Int32(truncatingIfNeeded: Int(mask.width) &* Int(mask.height)))
            // Zeroed: a brush ROI that has no texture yet gives none to copy,
            // and the copy would keep whatever the memory held.
            c.mask.buffer = calloc(1, size)?.assumingMemoryBound(to: UInt8.self)
            guard let buffer = c.mask.buffer else { return nil }
            if let source = mask.buffer { memcpy(buffer, source, size) }
        }

        let z = NSMutableArray()
        for case let p as NSNumber in _zPositions { z.add(p.copy()) }
        c._zPositions = z

        c.offsetTextBox_x = offsetTextBox_x
        c.offsetTextBox_y = offsetTextBox_y
        c._calciumThreshold = _calciumThreshold
        c._displayCalciumScoring = _displayCalciumScoring
        c._groupID = _groupID
        c.ratioLink = ratioLink
        c.mskLink = mskLink
        c.structureLink = structureLink
        if c._type == .tLayerROI {
            c.layerImageJPEG = layerJPEG
            c._layerImage = layerImage
            forgetLayerPixels()
        }
        c._textualBoxLine1 = _textualBoxLine1?.copy() as? NSString
        c._textualBoxLine2 = _textualBoxLine2?.copy() as? NSString
        c._textualBoxLine3 = _textualBoxLine3?.copy() as? NSString
        c._textualBoxLine4 = _textualBoxLine4?.copy() as? NSString
        c._textualBoxLine5 = _textualBoxLine5?.copy() as? NSString
        c.textualBoxSegments = textualBoxSegments?.copy() as? NSDictionary

        c._isLayerOpacityConstant = _isLayerOpacityConstant
        c._canColorizeLayer = _canColorizeLayer
        c.layerColor = layerColor?.copy() as? NSColor
        c._displayTextualData = _displayTextualData
        c.canResizeLayer = canResizeLayer
        c._selectable = _selectable
        c._locked = _locked
        c._isAliased = _isAliased
        c._originalIndexForAlias = _originalIndexForAlias
        c.mode = ROI_sleep
        c.previousPoint = NSPoint(x: -1000, y: -1000)
        c.textString = nil
        c.resetStatistics()
        c._mousePosMeasure = -1
        c.ctxArray = NSMutableArray(capacity: 10)
        c.textArray = NSMutableArray(capacity: 10)
        c.stanStringAttrib = ROI.labelAttributes(size: 12.0 + Double(c._thickness) * 2)
        if reduceBrush { _ = c.reduceTextureIfPossible() }
        c._hasIsSpline = _hasIsSpline
        c._isSpline = _isSpline
        c._textNameOnly = _textNameOnly
        return c
    }

    @objc public final func prepareForRelease() {
        stringTextureCache = nil
        forgetLayerPixels()
        ctxArray = nil
        if (textArray?.count ?? 0) > 0 { NSLog("** not all texture were deleted...") }
        textArray = nil
    }

    deinit {
        _parentROI = nil
        // The notification center may keep the ROI in an autorelease pool: it
        // is drained before the ROI is gone. Nothing is said of a ROI whose
        // removal was told as it left its list (releasingAnnounced).
        if !isUnlistedCopy && !ROI.releasesAnnounced {
            autoreleasepool {
                postOnMainThreadOnly(.OsirixRemoveROI)
            }
        }
        prepareForRelease()
        free(_textureBuffer)
        // The temporary texture of older headers is never written here, so it
        // is not freed here: what it holds was put there by a plugin.
        textureBufferHasChanged()
    }

    // MARK: Helpers

    /// The NSString the archive and the label lines share for "", as the
    /// Objective-C shared its one literal: the archive writes it once.
    nonisolated(unsafe) static let empty: NSString = ""

    static func takeUniqueID() -> Int32 {
        let id = nextUniqueID
        nextUniqueID &+= 1
        return id
    }

    /// `(unsigned short) value`, as a colour component was set from a float.
    static func colorComponent(_ value: Float) -> UInt16 {
        UInt16(truncatingIfNeeded: ROIBrushMask.int32(Double(value)))
    }

    static func colorComponent(_ value: Double) -> UInt16 {
        UInt16(truncatingIfNeeded: ROIBrushMask.int32(value))
    }

    /// The attributes of a text ROI's string: white Helvetica of `size` points.
    static func labelAttributes(size: Double) -> NSMutableDictionary {
        let attributes = NSMutableDictionary()
        if let font = NSFont(name: "Helvetica", size: CGFloat(size)) {
            attributes[NSAttributedString.Key.font] = font
        }
        attributes[NSAttributedString.Key.foregroundColor] = NSColor.white
        return attributes
    }

    final func resetStatistics() {
        quantitativeResult = nil
        fusedQuantitativeResult = nil
        rmean = -1; rmax = -1; rmin = -1; rdev = -1; rtotal = -1
        Brmean = -1; Brmax = -1; Brmin = -1; Brdev = -1; Brtotal = -1
    }

    /// The statistics are computed again when next shown.
    final func forgetStatistics() {
        quantitativeResult = nil
        fusedQuantitativeResult = nil
        rtotal = -1
        Brtotal = -1
    }

    // MARK: Properties

    @objc public dynamic var imageOrigin: NSPoint {
        get { _imageOrigin }
        set { _imageOrigin = newValue }
    }
    @objc public final var textureWidth: Int32 { _textureWidth }
    @objc public final var textureHeight: Int32 { _textureHeight }
    @objc public final var textureDownRightCornerX: Int32 { _textureDownRightCornerX }
    @objc public final var textureDownRightCornerY: Int32 { _textureDownRightCornerY }
    @objc public final var textureUpLeftCornerX: Int32 { _textureUpLeftCornerX }
    @objc public final var textureUpLeftCornerY: Int32 { _textureUpLeftCornerY }
    @objc public final var textureBuffer: UnsafeMutablePointer<UInt8>! { _textureBuffer }

    @objc public dynamic var opacity: Float {
        get { _opacity }
        set { setOpacity(newValue, globally: true) }
    }

    @objc public dynamic var originalIndexForAlias: Int32 {
        get { _originalIndexForAlias }
        set { _originalIndexForAlias = newValue }
    }

    @objc public dynamic var hidden: Bool {
        get { _hidden }
        set {
            let changed = _hidden != newValue
            _hidden = newValue
            view?.setNeedsDisplay(true)
            guard changed, !ROI.changesQuietly else { return }
            // A visibility observer may write back to this ROI. Allow changes
            // to other ROIs without recursively announcing this one.
            let key = "HorosROIVisibility-\(ObjectIdentifier(self))"
            guard Thread.current.threadDictionary[key] == nil else { return }
            ROI.marking(key) { postChange([OsirixROIChangeUserInfoChangeKey: OsirixROIChangeUserInfoHiddenValue]) }
        }
    }

    /// A hidden ROI is locked. The mark a reconstructed plane draws of a point
    /// of the series is as locked as that point is now: the lock changes without
    /// a notice, and a mark deleted takes the point with it.
    @objc public dynamic var locked: Bool {
        get {
            let point = _parentROI ?? self
            return _hidden || point._hidden || point._locked
        }
        set { (_parentROI ?? self)._locked = newValue }
    }

    /// A hidden ROI cannot be selected.
    @objc public dynamic var selectable: Bool {
        get { _hidden ? false : _selectable }
        set { _selectable = newValue }
    }

    /// The label says only the name, without statistics; a brush's label then
    /// hangs from inside its largest piece. Archived.
    @objc public dynamic var textNameOnly: Bool {
        get { _textNameOnly }
        set { _textNameOnly = newValue }
    }

    @objc public dynamic var isAliased: Bool {
        get { _isAliased }
        set { _isAliased = newValue }
    }

    @objc public dynamic var displayCMOrPixels: Bool {
        get { _displayCMOrPixels }
        set { _displayCMOrPixels = newValue }
    }

    @objc public dynamic var mouseOverROI: Bool {
        get { _mouseOverROI }
        set { _mouseOverROI = newValue }
    }

    // The name and the comments: Swift reads them as String; Objective-C and
    // key-value coding, by the names they always had, get and set the very
    // strings the ROI keeps, as the Objective-C class did, without a
    // conversion at each call (observers read the name at every change).
    public final var name: String! {
        get { _name as String? }
        set { nameString = newValue as NSString? }
    }

    @objc(name)
    public dynamic var nameString: NSString! {
        get { _name }
        set { setNameValue(newValue) }
    }

    public final var comments: String! {
        get { _comments as String? }
        set { commentsString = newValue as NSString? }
    }

    @objc(comments)
    public dynamic var commentsString: NSString! {
        get { _comments }
        set { _comments = newValue }
    }

    @objc public dynamic var type: ToolMode {
        get { _type }
        set { _type = newValue }
    }

    @objc(ROImode)
    public dynamic var roImode: Int {
        get { mode }
        @objc(setROIMode:) set { setROIModeValue(newValue) }
    }

    /// The points of the ROI; computed for a rectangle, an oval, a 2D point
    /// and a brush. Setting them copies them in, except for those.
    @objc public dynamic var points: NSMutableArray! {
        get { pointsValue() }
        set { setPointsValue(newValue) }
    }

    @objc public final var zPositions: NSMutableArray! { _zPositions }

    @objc public dynamic var clickInTextBox: Bool {
        get { _clickInTextBox }
        set { _clickInTextBox = newValue }
    }

    /// A rectangle's or an oval's frame (its centre and half sides for an
    /// oval), a 2D point's position, a text's frame.
    @objc public dynamic var rect: NSRect {
        get { _rect }
        @objc(setROIRect:) set { _rect = newValue }
    }

    /// The image of the ROI. Without one, the view's current image is answered,
    /// and it is kept, with a warning, when the ROI is in the list of that
    /// image: a ROI of another slice, measured before its slice is shown, would
    /// be tied for good to the image on screen, and give its values.
    @objc public dynamic var pix: DCMPix! {
        get {
            if let pix = _pix { return pix }
            guard let view, let image = view.curDCM else { return nil }
            if let list = view.curRoiList, list.indexOfObjectIdentical(to: self) != NSNotFound {
                NSLog("----- warning pix == [curView curDCM]")
                _pix = image
            }
            return image
        }
        set { _pix = newValue }
    }

    /// The view of the ROI. Not retained: nil once that view is released.
    /// Every frame sets it for each ROI it draws, mostly to the same view.
    @objc public final var curView: DCMView! {
        get { _curView }
        set {
            let address = newValue.map { UnsafeRawPointer(Unmanaged.passUnretained($0).toOpaque()) }
            if address != linkedView { linkedView = newValue.map { ROIViewLinks.add(self, to: $0) } }
            _curView = newValue
        }
    }

    @objc public dynamic var mousePosMeasure: Float {
        get { _mousePosMeasure }
        set { _mousePosMeasure = newValue }
    }

    @objc public dynamic var rgbcolor: RGBColor {
        get { color }
        @objc(setColor:) set { setColor(newValue, globally: true) }
    }

    @objc public dynamic var thickness: Float {
        get { _thickness }
        set { setThickness(newValue, globally: true) }
    }

    @objc(parentROI)
    public dynamic var parent: ROI! {
        get { _parentROI }
        @objc(setParentROI:) set { _parentROI = newValue }
    }

    @objc public dynamic var sliceThickness: Double {
        get { _sliceThickness }
        set { _sliceThickness = newValue }
    }

    @objc public dynamic var pixelSpacingX: Double {
        get { _pixelSpacingX }
        set { _pixelSpacingX = newValue }
    }

    @objc public dynamic var pixelSpacingY: Double {
        get { _pixelSpacingY }
        set { _pixelSpacingY = newValue }
    }

    @objc public dynamic var min: Float {
        get { rmin }
        set { rmin = newValue }
    }

    @objc public dynamic var max: Float {
        get { rmax }
        set { rmax = newValue }
    }

    @objc public dynamic var mean: Float {
        get { rmean }
        set { rmean = newValue }
    }

    /// The median, as the application reads and sets it. Objective-C and the
    /// plugins go through -median and -setMedian:, below.
    public final var median: Double {
        get { _median }
        set { _median = newValue }
    }

    /// The median as it was measured, for the Objective-C of the application
    /// and of its tests: -median answers the plugins of two SDKs, and the
    /// double it answers is the median within one part in a million.
    @objc public final var measuredMedian: Double { _median }

    /// The median for a plugin, which the former SDK declares a double and
    /// later headers of the SDK a float: answered so that both readings find
    /// it, the float exactly and the double within one part in a million,
    /// and taken from whichever of the two a caller passes (RealOfBothWidths).
    @objc(median) public dynamic func medianOfBothWidths() -> Double { RealOfBothWidths.answered(_median) }
    @objc(setMedian:) public dynamic func setMedianOfEitherWidth(_ value: Double) { _median = RealOfBothWidths.taken(value) }

    /// The colour with the opacity, calibrated.
    @objc(NSColor)
    public final var nsColor: NSColor! {
        get {
            NSColor(calibratedRed: CGFloat(Double(color.red) / 65535.0), green: CGFloat(Double(color.green) / 65535.0),
                    blue: CGFloat(Double(color.blue) / 65535.0), alpha: CGFloat(_opacity))
        }
        @objc(setNSColor:) set { setNSColor(newValue, globally: true) }
    }

    /// Whether the outline is smoothed: the ROI's own choice once made, the preference otherwise.
    @objc public dynamic var isSpline: Bool {
        get { _hasIsSpline ? _isSpline : ROI.splineForROI() }
        set {
            _isSpline = newValue
            _hasIsSpline = true
        }
    }

    @objc public dynamic var displayCalciumScoring: Bool {
        get { _displayCalciumScoring }
        set { _displayCalciumScoring = newValue }
    }

    @objc public dynamic var calciumThreshold: Int32 {
        get { _calciumThreshold }
        set { _calciumThreshold = newValue }
    }

    @objc public dynamic var layerReferenceFilePath: String! {
        get { _layerReferenceFilePath as String? }
        set { _layerReferenceFilePath = newValue.map { $0 as NSString } }
    }

    @objc public dynamic var layerImage: NSImage! {
        get { _layerImage }
        set { setLayerImageValue(newValue) }
    }

    @objc public dynamic var layerPixelSpacingX: Float {
        get { _layerPixelSpacingX }
        set { _layerPixelSpacingX = newValue }
    }

    @objc public dynamic var layerPixelSpacingY: Float {
        get { _layerPixelSpacingY }
        set { _layerPixelSpacingY = newValue }
    }

    @objc public dynamic var textualBoxLine1: String! {
        get { _textualBoxLine1 as String? }
        set { _textualBoxLine1 = newValue.map { $0 as NSString } }
    }

    @objc public dynamic var textualBoxLine2: String! {
        get { _textualBoxLine2 as String? }
        set { _textualBoxLine2 = newValue.map { $0 as NSString } }
    }

    @objc public dynamic var textualBoxLine3: String! {
        get { _textualBoxLine3 as String? }
        set { _textualBoxLine3 = newValue.map { $0 as NSString } }
    }

    @objc public dynamic var textualBoxLine4: String! {
        get { _textualBoxLine4 as String? }
        set { _textualBoxLine4 = newValue.map { $0 as NSString } }
    }

    @objc public dynamic var textualBoxLine5: String! {
        get { _textualBoxLine5 as String? }
        set { _textualBoxLine5 = newValue.map { $0 as NSString } }
    }

    @objc public dynamic var textualBoxLine6: String! {
        get { _textualBoxLine6 as String? }
        set { _textualBoxLine6 = newValue.map { $0 as NSString } }
    }

    @objc public dynamic var groupID: TimeInterval {
        get { _groupID }
        set { _groupID = newValue }
    }

    @objc public dynamic var isLayerOpacityConstant: Bool {
        get { _isLayerOpacityConstant }
        set {
            _isLayerOpacityConstant = newValue
            forgetLayerPixels()
        }
    }

    @objc public dynamic var canColorizeLayer: Bool {
        get { _canColorizeLayer }
        set {
            _canColorizeLayer = newValue
            forgetLayerPixels()
        }
    }

    @objc public dynamic var displayTextualData: Bool {
        get { _displayTextualData }
        set { _displayTextualData = newValue }
    }

    @objc public final var clickPoint: NSPoint { _clickPoint }

    // MARK: Setters that do more

    @objc(setOpacity:globally:)
    public final func setOpacity(_ newOpacity: Float, globally g: Bool) {
        _opacity = newOpacity
        if _type == .tPlain {
            if g { ROI.settings.regionOpacity = _opacity }
        } else if _type == .tLayerROI {
            forgetLayerPixels()
        } else if g {
            ROI.settings.opacity = _opacity
        }
    }

    /// A name of more than 256 characters is cut, except a text ROI's; a text
    /// ROI's string and frame follow its name and comments.
    final func setNameValue(_ value: NSString?) {
        var a: NSString = value ?? ROI.empty
        if _name !== a && !(_name?.isEqual(to: a as String) ?? false) {
            if _type != .tText && a.length > 256 {
                a = a.substring(to: 256) as NSString
            }
            _name = a.copy() as? NSString
            postChange()
        }
        if _type == .tText {
            var finalString: NSString
            if let comments = _comments, comments.length > 0 {
                finalString = (_name ?? ROI.empty).appendingFormat("\r%@", comments)
            } else {
                finalString = _name ?? ROI.empty
            }
            if finalString.length > 4096 { finalString = finalString.substring(to: 4096) as NSString }
            textString = finalString.copy() as? NSString
            _rect.size = textFrameSize()
            if _pixelSpacingX != 0 && _pixelSpacingY != 0 {
                _rect.size.height *= CGFloat(_pixelSpacingX / _pixelSpacingY)
            }
        }
    }

    /// A hidden ROI sleeps. Changing the mode tells the observers.
    final func setROIModeValue(_ newMode: Int) {
        var m = newMode
        if _hidden { m = ROI_sleep }
        if mode != m {
            if NSEvent.pressedMouseButtons != 0 && (mode == ROI_drawing || mode == ROI_selectedModify) {
                NSLog("---- change ROI mode during modification?")
            }
            mode = m
            postChange([OsirixROIChangeUserInfoChangeKey: OsirixROIChangeUserInfoROIModeValue])
        }
    }

    @objc(setColor:globally:)
    public final func setColor(_ a: RGBColor, globally g: Bool) {
        color = a
        if _type == .tText {
            if g {
                ROI.settings.textColorR = Float(color.red)
                ROI.settings.textColorG = Float(color.green)
                ROI.settings.textColorB = Float(color.blue)
            }
        } else if _type == .tPlain {
            if g {
                ROI.settings.regionColorR = Float(color.red)
                ROI.settings.regionColorG = Float(color.green)
                ROI.settings.regionColorB = Float(color.blue)
            }
        } else if _type == .tLayerROI {
            guard _canColorizeLayer else { return }
            layerColor = NSColor(calibratedRed: CGFloat(Double(color.red) / 65535.0), green: CGFloat(Double(color.green) / 65535.0),
                                 blue: CGFloat(Double(color.blue) / 65535.0), alpha: 1.0)
            forgetLayerPixels()
        } else if g {
            ROI.settings.colorR = Float(color.red)
            ROI.settings.colorG = Float(color.green)
            ROI.settings.colorB = Float(color.blue)
        }
    }

    /// Between 1 and 20, rounded. A text's font follows its thickness.
    @objc(setThickness:globally:)
    public final func setThickness(_ a: Float, globally g: Bool) {
        var v = a.rounded()   // roundf: fewer distinct point sizes and line widths
        if v < 1 { v = 1 }
        if v > 20 { v = 20 }
        _thickness = v

        if _type == .tPlain {
            if g { ROI.settings.regionThickness = _thickness }
        } else if _type == .tArrow {
            if g { ROI.settings.arrowThickness = _thickness }
        } else if _type == .tText || _type == .tTAGT {
            if g { ROI.settings.textThickness = _thickness }
            stanStringAttrib = ROI.labelAttributes(size: 12.0 + Double(_thickness) * 2)
            self.name = self.name
        } else {
            if g { ROI.settings.thickness = _thickness }
        }
    }

    @objc(setNSColor:globally:)
    public final func setNSColor(_ nsColor: NSColor!, globally g: Bool) {
        // Normalize the input before reading RGB components or changing either property.
        guard let rgb = nsColor?.usingColorSpace(.genericRGB) else { return }   // Pattern colors and nil have no representable ROI color.
        var r: CGFloat = 0, green: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        rgb.getRed(&r, green: &green, blue: &b, alpha: &a)
        guard r.isFinite, green.isFinite, b.isFinite, a.isFinite else { return }
        let rgbColor = RGBColor(red: ROI.colorComponent(Double(Swift.min(1.0, Swift.max(0.0, r)) * 65535.0)),
                                green: ROI.colorComponent(Double(Swift.min(1.0, Swift.max(0.0, green)) * 65535.0)),
                                blue: ROI.colorComponent(Double(Swift.min(1.0, Swift.max(0.0, b)) * 65535.0)))
        setOpacity(Float(Swift.min(1.0, Swift.max(0.0, a))), globally: g)
        setColor(rgbColor, globally: g)
    }

    @discardableResult
    @objc public final func isValidForVolume() -> Bool {
        return _type == .tCPolygon || _type == .tOPolygon || _type == .tPlain || _type == .tPencil || _type == .tOval
    }

    /// Prints the brush's bytes.
    @objc public final func displayTexture() {
        print("-*- DISPLAY ROI TEXTURE -*-")
        for j in 0..<Int(mask.height) {
            var line = ""
            for i in 0..<Int(mask.width) { line += "\(mask.buffer![i + j * Int(mask.width)]) " }
            print(line)
        }
    }

    /// The label pictures are made again, in the label font.
    @objc public final func updateLabelFont() {
        stringTextureCache?.removeAllObjects()
        view?.setNeedsDisplay(true)
    }

    @available(*, deprecated, message: "use curView")
    @objc(setRoiView:)
    public final func setRoiView(_ v: DCMView!) {
        self.curView = v
    }

    /// Always NO.
    @discardableResult
    @objc public final func needQuartz() -> Bool {
        return false
    }

    public override var description: String {
        var mean: Float = 0, min: Float = 0, max: Float = 0, total: Float = 0, dev: Float = 0
        _pix?.computeROI(self, &mean, &total, &dev, &min, &max)
        // One point says nothing of the scale of the image, which decides then.
        let decimals = _type == .t2DPoint ? _pix?.valueDecimals : MeasuredValueFormat.decimals(minimum: Double(min), maximum: Double(max))
        let median = self.median.isFinite ? String(format: MeasuredValueFormat.format("%.3f", decimals: decimals), self.median) : NSLocalizedString("N/A", comment: "")
        let unit = _pix?.valueUnit() ?? ""
        return String(format: MeasuredValueFormat.format("%@\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%@\t%@", decimals: decimals), (_name ?? "(null)") as NSString, Double(mean), Double(min), Double(max),
                      Double(total), Double(dev), median as NSString, unit as NSString)
    }
}
