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

// DCMView, the image view of the 2D viewer and the base of the MPR, CPR and
// endoscopy views, is a Swift class under its Objective-C name. This file
// holds its state, its properties and its life cycle; each responsibility is
// an extension in its own file:
//
//   DCMView+ImageList.swift        the series and the image shown
//   DCMView+SeriesSettings.swift   window, zoom and pan carried to the series
//   DCMView+Viewer.swift           the window controller, the tiles, the menus
//   DCMViewSettings.swift          preferences and state shared by every view
//   DCMView+Drawing.swift, +Capture, +Geometry, +WindowLevel(+Coordinates),
//   +Mouse, +MouseDragging, +MouseTracking, +Keyboard, +Scrolling, +Tools,
//   +LengthClick, +ROIEditing, +DragAndDrop, +HotKeys, +Loupe
//
// The arithmetic that needs neither the view nor AppKit is in IsiXImaging.
// DCMView+CAPI.m keeps what Swift cannot declare: the C globals and functions
// the class exported, the pasteboard type names, the float[2][3] methods and
// -draggingSourceOperationMaskForLocal:.
//
// The state is stored under the names the extensions and the subclasses use,
// horos_ and the former ivar's name: a write of one is a write of the value,
// without the side effects of the property's setter (-setScaleValue:,
// -setRotation:, -setCurrentTool: and the others). The properties of the former
// header are declared over that state, with the same selectors, KVC keys and
// setters, and stay overridable and observable (dynamic).
//
// Every instance variable the former Horos and OsiriX plugin SDK declared for
// this class is a stored field of it, with the type that header gave it: a
// plugin built for that SDK reads and writes self->ivar at the offset the
// application exports under the SDK's name, in a subclass or in a category.
// Such a field is therefore stored in the class, never private, has no
// observer, and is neither a Swift value type nor an optional scalar; the
// type of each C array is in LegacyPluginIvarStorage.h. A plugin's write is a
// write of the memory alone: no setter, no key-value observation, and no
// publication to the snapshot other threads read, which next changes when
// the view itself writes. The fields the application has no state for (the
// OpenGL drawing, the magnifier's textures) are kept at zero and never read.

@objc(DCMView)
public class DCMView: NSView {

    // MARK: - The series and the image shown

    @objc final var horos_dcmPixList: NSMutableArray!
    @objc final var horos_dcmFilesList: NSArray!
    @objc final var horos_dcmRoiList: NSMutableArray!, horos_curRoiList: NSMutableArray!
    /// The DCMPix of the image shown. Read without the main actor's check, as
    /// the Objective-C property was read: it is read at every drawing, event and
    /// ROI computation, from the ROI and plugin threads too.
    /// It is kept twice, the same image in both: the SDK of Horos named the
    /// variable _curDCM and the older one of OsiriX curDCM, and a plugin built
    /// with either reads its own. The view reads the first.
    nonisolated(unsafe) final var horos_curDCMStorage: DCMPix!, horos_curDCMOfOlderSDK: DCMPix!
    @objc public internal(set) nonisolated dynamic var curDCM: DCMPix! {
        get { return self.horos_curDCMStorage }
        set { (self.horos_curDCMStorage, self.horos_curDCMOfOlderSDK) = (newValue, newValue) }
    }
    /// The image shown and the image a drag through the stack started from,
    /// the short the SDK declared: a stack shows 32,767 images at most. The
    /// view writes the first through stackNavigation, which keeps it in range.
    final var horos_curImage: Int16 = 0, horos_startImage: Int16 = 0
    /// The slab scroll's remainder, the time of its last event and whether the
    /// rest of its gesture is dropped.
    final var slabScrollRemainder: Double = 0, slabScrollTimestamp: TimeInterval = 0, consumeSlabScrollTail = false
    /// Those five fields as the navigation of IsiXImaging, whose rules move
    /// through the stack: read from the fields and written back to them.
    final var stackNavigation: StackNavigation {
        get {
            var navigation = StackNavigation(current: Int(self.horos_curImage), start: Int(self.horos_startImage))
            (navigation.slabRemainder, navigation.slabTimestamp, navigation.consumesSlabTail) = (self.slabScrollRemainder, self.slabScrollTimestamp, self.consumeSlabScrollTail)
            return navigation
        }
        set {
            (self.horos_curImage, self.horos_startImage) = (Int16(clamping: newValue.current), Int16(clamping: newValue.start))
            (self.slabScrollRemainder, self.slabScrollTimestamp, self.consumeSlabScrollTail) = (newValue.slabRemainder, newValue.slabTimestamp, newValue.consumesSlabTail)
        }
    }
    @objc final var horos_listType: CChar = 0
    @objc final var horos_volumicData: Int32 = 0
    @objc final var horos_volumicSeries = true
    @objc final var horos_flippedData = false
    @objc final var horos_noScale = false
    @objc final var horos_stringID: NSString!
    @objc final var horos_matrix: NSMatrix!
    @objc final var horos_cleanedOutDcmPixArray: NSArray!
    /// The planes a synchronization message searches, which name the list they
    /// were read from: another list in horos_cleanedOutDcmPixArray, a plugin's
    /// included, is read again.
    final var horos_syncPlanes: SyncPlanes?
    /// The last reason logged for a viewer showing no reference lines.
    final var horos_loggedReferenceLineReason: String?
    /// The patient's age, and at acquisition when different, of the image shown,
    /// stored as the NSString the SDK declared.
    final var horos_yearOld: NSString?
    @objc public internal(set) final var yearOld: String? {
        get { return self.horos_yearOld as String? }
        set { self.horos_yearOld = newValue as NSString? }
    }

    // MARK: - Window level

    /// The view's copy of the window of the image shown; the image keeps its
    /// own and is drawn with it. The view writes them through windowLevelState,
    /// which publishes; a plugin's write of a field is published with the next.
    final var horos_curWW: Float = 0, horos_curWL: Float = 0, curWLWWSUVFactor: Float = 0, curWLWWSUVConverted = false
    final var windowLevelState: WindowLevelState {
        get { return WindowLevelState(level: self.horos_curWL, width: self.horos_curWW, suvConverted: self.curWLWWSUVConverted, suvFactor: self.curWLWWSUVFactor) }
        set {
            (self.horos_curWL, self.horos_curWW, self.curWLWWSUVConverted, self.curWLWWSUVFactor) = (newValue.level, newValue.width, newValue.suvConverted, newValue.suvFactor)
            self.publishedPresentation.publish(windowLevel: newValue)
        }
    }
    /// Where a window level drag started, for the image and for the fused one
    /// (bd), as the drags of IsiXImaging over those fields.
    final var startWW: Float = 0, startWL: Float = 0, startMin: Float = 0, startMax: Float = 0
    final var bdstartWW: Float = 0, bdstartWL: Float = 0, bdstartMin: Float = 0, bdstartMax: Float = 0
    final var windowLevelDrag: WindowLevelDrag {
        get { return WindowLevelDrag(variant: .image, level: self.startWL, width: self.startWW, minimum: self.startMin, maximum: self.startMax) }
        set { (self.startWL, self.startWW, self.startMin, self.startMax) = (newValue.level, newValue.width, newValue.minimum, newValue.maximum) }
    }
    final var fusedWindowLevelDrag: WindowLevelDrag {
        get { return WindowLevelDrag(variant: .fused, level: self.bdstartWL, width: self.bdstartWW, minimum: self.bdstartMin, maximum: self.bdstartMax) }
        set { (self.bdstartWL, self.bdstartWW, self.bdstartMin, self.bdstartMax) = (newValue.level, newValue.width, newValue.minimum, newValue.maximum) }
    }
    /// Set while the view takes the window another view posted, so that the
    /// views showing the same pixels do not answer one another.
    final var avoidChangeWLWWRecursive = false
    @objc final var horos_COPYSETTINGSINSERIES = true

    // MARK: - Colour tables

    /// Whether the image is drawn through the colour tables (IsiXImaging).
    /// The tables are inside the view, as the SDK declared them, at addresses
    /// that never change while it lives: -getCLUT::: hands them to plugins.
    /// opaqueTable is written here alone, as the SDK's class wrote it.
    final var horos_colorTransfer = false
    final var colourTableState: ColourTableState {
        get { return ColourTableState(colorTransfer: self.horos_colorTransfer) }
        set { self.horos_colorTransfer = newValue.colorTransfer }
    }
    /// The colour image's bytes of the former OpenGL texture load, freed when
    /// the tables go back to grey levels.
    final var horos_colorBuf: UnsafeMutablePointer<UInt8>?
    final var alphaTable = IsiXDCMViewOpaqueTable(), opaqueTable = IsiXDCMViewOpaqueTable()
    final var redTable = IsiXDCMViewIdentityTable(), greenTable = IsiXDCMViewIdentityTable(), blueTable = IsiXDCMViewIdentityTable()
    final var horos_alphaTable: UnsafeMutablePointer<UInt8>! { return self.arrayInside(DCMViewArrayOffsets.alphaTable) }
    final var horos_redTable: UnsafeMutablePointer<UInt8>! { return self.arrayInside(DCMViewArrayOffsets.redTable) }
    final var horos_greenTable: UnsafeMutablePointer<UInt8>! { return self.arrayInside(DCMViewArrayOffsets.greenTable) }
    final var horos_blueTable: UnsafeMutablePointer<UInt8>! { return self.arrayInside(DCMViewArrayOffsets.blueTable) }
    /// The address of a C array of the former SDK kept inside the view, good
    /// while the view lives, which a pointer to the field would not be.
    final func arrayInside<Element>(_ offset: Int) -> UnsafeMutablePointer<Element> {
        return (Unmanaged.passUnretained(self).toOpaque() + offset).assumingMemoryBound(to: Element.self)
    }
    final var colourTables: ColourTableState.Tables {
        return ColourTableState.Tables(red: self.horos_redTable, green: self.horos_greenTable, blue: self.horos_blueTable)
    }
    @objc final var horos_redFactor: Float = 1, horos_greenFactor: Float = 1, horos_blueFactor: Float = 1

    // MARK: - Fusion

    /// The fused view.
    final var horos_blending: DCMView!
    /// The factor, the drag's start and the mode of the blend, and the three
    /// as the blend of IsiXImaging.
    final var horos_blendingFactor: Float = 0.5, horos_blendingFactorStart: Float = 0, horos_blendingMode: Int = 0
    final var fusionBlend: FusionBlend {
        get { return FusionBlend(mode: self.horos_blendingMode, factor: self.horos_blendingFactor, factorAtDragStart: self.horos_blendingFactorStart) }
        set { (self.horos_blendingMode, self.horos_blendingFactor, self.horos_blendingFactorStart) = (newValue.mode, newValue.factor, newValue.factorAtDragStart) }
    }

    // MARK: - Zoom, pan, rotation and flips

    /// The scale, pan, rotation and flips, and their values when a drag began.
    /// The view reads the fields and writes them through viewport, which
    /// publishes; a plugin's write of a field is published with the next. The
    /// properties' setters (scaleValue, origin, rotation, the flips) apply the
    /// rules and save the presentation, which a write of a field does not.
    final var horos_scaleValue: Float = 0, horos_startScaleValue: Float = 0, horos_rotation: Float = 0, horos_rotationStart: Float = 0
    final var horos_origin = NSPoint.zero, horos_originStart = NSPoint.zero, horos_xFlipped = false, horos_yFlipped = false
    /// Those eight fields as the viewport of IsiXImaging.
    final var viewport: ViewportState {
        get {
            var viewport = ViewportState(scale: self.horos_scaleValue, origin: self.horos_origin, rotation: self.horos_rotation,
                                         xFlipped: self.horos_xFlipped, yFlipped: self.horos_yFlipped)
            (viewport.scaleAtDragStart, viewport.originAtDragStart, viewport.rotationAtDragStart) = (self.horos_startScaleValue, self.horos_originStart, self.horos_rotationStart)
            return viewport
        }
        set { newValue.apply(to: self) }
    }
    /// The viewport and the window as the main actor last wrote them, behind a
    /// lock: what the viewer's accessors answer plugins and other threads.
    nonisolated final let publishedPresentation = ViewPresentationSnapshot()
    @objc final var horos_resizeTotal: Double = 0
    @objc final var horos_scaleToFitNoReentry = false
    @objc final var horos_previousViewSize = NSSize.zero
    @objc final var horos_previousScalingFactor: Float = 0
    @objc final var horos_zoomIsSoftwareInterpolated = false, horos_firstTimeDisplay = false

    // MARK: - Reference lines, synchronization and the 3D point

    /// float[2][3] and float[3] inside the view, as the SDK declared them,
    /// each reached through a pointer to its first element. The SDK's
    /// mprVector and mprPoint are kept at zero.
    final var sliceFromTo = IsiXDCMViewLineEnds(), sliceFromToS = IsiXDCMViewLineEnds()
    final var sliceFromToE = IsiXDCMViewLineEnds(), sliceFromTo2 = IsiXDCMViewLineEnds()
    final var sliceVector = IsiXDCMViewTriple(), slicePoint3D = IsiXDCMViewTriple()
    final var mprVector = IsiXDCMViewTriple(), mprPoint = IsiXDCMViewTriple()
    @objc final var horos_sliceFromTo: UnsafeMutablePointer<Float>! { return self.arrayInside(DCMViewArrayOffsets.sliceFromTo) }
    @objc final var horos_sliceFromToS: UnsafeMutablePointer<Float>! { return self.arrayInside(DCMViewArrayOffsets.sliceFromToS) }
    @objc final var horos_sliceFromToE: UnsafeMutablePointer<Float>! { return self.arrayInside(DCMViewArrayOffsets.sliceFromToE) }
    @objc final var horos_sliceFromTo2: UnsafeMutablePointer<Float>! { return self.arrayInside(DCMViewArrayOffsets.sliceFromTo2) }
    @objc final var horos_sliceFromToThickness: Float = 0
    @objc final var horos_sliceVector: UnsafeMutablePointer<Float>! { return self.arrayInside(DCMViewArrayOffsets.sliceVector) }
    @objc final var horos_slicePoint3D: UnsafeMutablePointer<Float>! { return self.arrayInside(DCMViewArrayOffsets.slicePoint3D) }
    @objc final var horos_syncRelativeDiff: Float = 0
    @objc final var horos_syncSeriesIndex: Int = -1
    @objc final var horos_syncOnLocationImpossible = false
    @objc final var horos_avoidRecursiveSync: Int32 = 0
    @objc final var horos_thickSlabMode: Int16 = 0, horos_thickSlabStacks: Int16 = 0
    @objc final var horos_display2DPoint = NSPoint.zero
    @objc final var horos_display2DPointIndex: Int32 = 0
    @objc final var horos_studyColorR: Float = 0, horos_studyColorG: Float = 0, horos_studyColorB: Float = 0
    @objc final var horos_studyDateIndex: UInt = 0

    // MARK: - Tools and the mouse

    @objc final var horos_currentTool: ToolMode = .tWL, horos_currentToolRight: ToolMode = .tZoom, horos_currentMouseEventTool: ToolMode = .tWL
    @objc final var horos_cursor: NSCursor!
    @objc final var horos_cursorSet = false
    @objc final var horos_mouseDragging = false
    @objc final var horos_scrollMode: Int = 0
    @objc final var horos_start = NSPoint.zero
    @objc final var horos_previous = NSPoint.zero
    @objc final var horos_crossMove: Int16 = -1
    @objc final var horos_mesureA = NSPoint.zero, horos_mesureB = NSPoint.zero
    @objc final var horos_roiRect = NSRect.zero
    @objc final var horos_mouseXPos: Float = 0, horos_mouseYPos: Float = 0
    @objc final var horos_pixelMouseValue: Float = 0
    @objc final var horos_pixelMouseValueR: Int = 0, horos_pixelMouseValueG: Int = 0, horos_pixelMouseValueB: Int = 0
    @objc final var horos_blendingMouseXPos: Float = 0, horos_blendingMouseYPos: Float = 0
    @objc final var horos_blendingPixelMouseValue: Float = 0
    @objc final var horos_blendingPixelMouseValueR: Int = 0, horos_blendingPixelMouseValueG: Int = 0, horos_blendingPixelMouseValueB: Int = 0
    @objc final var horos_avoidMouseMovedRecursive = false
    @objc final var horos_contextualMenuInWindowPosX: Float = 0, horos_contextualMenuInWindowPosY: Float = 0
    @objc final var horos__mouseDownTimer: Timer!
    @objc final var horos__dragInProgress = false
    @objc final var horos_isKeyView = false
    @objc final var horos__hasChanged = false

    // MARK: - ROIs

    @objc final var horos_curROI: ROI!
    /// The contour just drawn, which -joinFinishedContourToAdjacentObject joins
    /// to the ROI of a neighbouring image when the mouse is released.
    @objc final var horos_contourAwaitingJoin: ROI!
    @objc final var horos_drawingROI = false
    @objc final var horos_mouseDraggedForROIUndo = false
    @objc final var horos_ROISelectorStartPoint = NSPoint.zero, horos_ROISelectorEndPoint = NSPoint.zero
    @objc final var horos_ROISelectorSelectedROIList: NSMutableArray!
    @objc final var horos_selectorROIEdition = false
    @objc final var horos_repulsorRadius: Int32 = 0
    @objc final var horos_repulsorPosition = NSPoint.zero
    @objc final var horos_repulsorColorTimer: Timer!
    @objc final var horos_repulsorAlpha: Float = 0, horos_repulsorAlphaSign: Float = 0
    @objc final var horos_repulsorROIEdition = false

    // MARK: - Two-click Length

    @objc final var horos_lengthClickEvent: NSEvent!
    @objc final var horos_replayingLengthDrag = false
    @objc final var horos_lengthFirstEndpoint: NSDictionary!
    @objc final var horos_lengthPendingMarker: ROI!

    // MARK: - Drawing, text and the magnifier

    @objc final var horos_drawingFrameRect = NSRect.zero, horos_screenCaptureRect = NSRect.zero
    @objc final var horos_exceptionDisplayed = false
    @objc final var horos_annotationType: Int32 = 0
    @objc final var horos_suppress_labels = false
    @objc final var horos_showDescriptionInLarge = false
    /// The boxes of the study's date and of the series description in large
    /// text, under the selectors they answer. The SDK's studyDateBox and
    /// showDescriptionInLargeText were OpenGL texts, a class that is gone:
    /// those two fields are kept apart, at nil.
    @objc(horos_studyDateBox) final var studyDateAnnotationBox: AnnotationBox!
    @objc(horos_showDescriptionInLargeText) final var largeDescriptionBox: AnnotationBox!
    @objc final var horos_recordAnnotationRects = false
    /// The orientation letters and the notices drawn in the frame being drawn, which the side lines keep away from.
    final var frameOrientationCommands: [AnnotationOverlayLayout.Command] = []
    @objc final var horos_rectArray: NSMutableArray!
    @objc final var horos_stringSize = NSSize.zero
    @objc final var horos_labelFont: NSFont!, horos_fontGL: NSFont!
    @objc final var horos_fontColor: NSColor!
    @objc final var horos_resampledBaseAddrSize: Int32 = 0
    @objc final var horos_lensActive = false
    @objc final var horos_lensSize: Int32 = 0
    @objc final var horos_lensSizeFactor: Float = 0
    @objc final var horos_LENSRATIO: Float = 0
    @objc final var horos_lensZoomFactor: Float = 0
    @objc final var horos_cursorhidden = false

    // MARK: - Tiles

    @objc final var horos_imageRows: Int = 0, horos_imageColumns: Int = 0
    /// The SDK's _tag. Key-value coding of that name answers the tag property.
    final var _tag: Int = 0

    // MARK: - The view's own

    final var cursorTracking: NSTrackingArea?
    nonisolated(unsafe) final var is2DViewerCached = false, is2DViewerValue = false

    // MARK: - Fields of the former plugin SDK without state in this view

    // Kept at zero and never read: the OpenGL textures, fonts and capabilities,
    // the magnifier's textures, and what the SDK declared and never wrote. What
    // the SDK's class freed or released when it went, a plugin's included,
    // goes with the view here too.
    final var blendingColorBuf: UnsafeMutablePointer<UInt8>?
    final var bdcurWW: Float = 0, bdcurWL: Float = 0, fontRasterY: Float = 0
    final var scaleStart = NSSize.zero, scaleInit = NSSize.zero
    final var count: Int = 0
    final var fontListGL: UInt32 = 0, labelFontListGL: UInt32 = 0
    final var fontListGLSize = IsiXDCMViewGlyphWidths(), labelFontListGLSize = IsiXDCMViewGlyphWidths()
    final var textureX: Int = 0, blendingTextureX: Int = 0, textureY: Int = 0, blendingTextureY: Int = 0
    final var pTextureName: UnsafeMutablePointer<UInt32>?, blendingTextureName: UnsafeMutablePointer<UInt32>?
    final var textureWidth: Int = 0, blendingTextureWidth: Int = 0, textureHeight: Int = 0, blendingTextureHeight: Int = 0
    final var f_ext_texture_rectangle = false, f_arb_texture_rectangle = false, f_ext_client_storage = false
    final var f_ext_packed_pixel = false, f_ext_texture_edge_clamp = false, f_gl_texture_edge_clamp = false
    final var edgeClampParam: UInt = 0
    final var maxTextureSize: Int = 0, maxNOPTDTextureSize: Int = 0, TEXTRECTMODE: Int = 0
    final var stringTextureCache: NSMutableDictionary?
    unowned(unsafe) final var _rightMouseDownTimer: Timer?
    final var destinationImage: NSImage?, loupeImage: NSImage?, loupeMaskImage: NSImage?
    final var needToLoadTexture = false, updateNotificationRunning = false, TextureComputed32bitPipeline = false
    final var resampledBaseAddr: UnsafeMutablePointer<CChar>?, blendingResampledBaseAddr: UnsafeMutablePointer<CChar>?
    final var blendingResampledBaseAddrSize: Int32 = 0
    final var lensTexture: UnsafeMutablePointer<CChar>?
    final var loupeTextureID: UInt32 = 0, loupeTextureWidth: UInt32 = 0, loupeTextureHeight: UInt32 = 0
    final var loupeTextureBuffer: UnsafeMutablePointer<UInt8>?
    final var loupeMaskTextureID: UInt32 = 0, loupeMaskTextureWidth: UInt32 = 0, loupeMaskTextureHeight: UInt32 = 0
    final var loupeMaskTextureBuffer: UnsafeMutablePointer<UInt8>?
    final var studyDateBox: AnyObject?, showDescriptionInLargeText: AnyObject?

    // Declared only by the older SDK of OsiriX, with whose headers some plugins
    // were built: the offset of the origin, the lens's size, the second OpenGL
    // context, the iChat theatre, the reference lines of the former MPR and
    // the view's own copies of the hot keys, the locale and the dates. Kept at
    // zero and never read, as the ones above.
    final var originOffset = NSPoint.zero, cross = NSPoint.zero
    final var LENSSIZE: Int32 = 0
    final var _alternateContext: AnyObject?
    final var iChatWidth: Float = 0, iChatHeight: Float = 0, angle: Float = 0, slab: Float = 0
    final var iChatCursorHotSpot = NSPoint.zero, iChatCursorImageSize = NSSize.zero
    final var iChatCursorTextureBuffer: UnsafeMutablePointer<UInt8>?
    final var iChatCursorTextureName: UInt32 = 0
    final var slicePoint = IsiXDCMViewTriple(), slicePointO = IsiXDCMViewTriple(), slicePointI = IsiXDCMViewTriple()
    final var sliceVector2 = IsiXDCMViewTriple(), slicePoint2 = IsiXDCMViewTriple()
    final var slicePointO2 = IsiXDCMViewTriple(), slicePointI2 = IsiXDCMViewTriple()
    final var QuartzExtreme = false, dontEnterReshape = false, iChatDrawing = false
    final var crossPrev = NSPoint.zero, originOffsetStart = NSPoint.zero, iChatStringSize = NSSize.zero
    final var switchAngle: Float = 0, iChatFontListGL: UInt32 = 0, iChatFontListGLSize = IsiXDCMViewGlyphWidths()
    final var resampledTempAddr: UnsafeMutablePointer<CChar>?
    final var _hotKeyDictionary: AnyObject?, localeDictionnary: AnyObject?, iChatFontGL: AnyObject?, iChatStringTextureCache: AnyObject?
    final var mouseModifiers: AnyObject?, myImage: AnyObject?, shortDateString: AnyObject?, shortDateTimeString: AnyObject?, warningNotice: AnyObject?

    // MARK: - Properties

    @objc public dynamic var drawingFrameRect: NSRect {
        get { return self.horos_drawingFrameRect }
        set { self.horos_drawingFrameRect = newValue }
    }

    @objc public dynamic var rectArray: NSMutableArray! { return self.horos_rectArray }

    @objc public dynamic var curRoiList: NSMutableArray! { return self.horos_curRoiList }

    @objc public dynamic var dcmPixList: NSMutableArray! { return self.horos_dcmPixList }

    @objc public dynamic var dcmRoiList: NSMutableArray! { return self.horos_dcmRoiList }

    @objc public dynamic var dcmFilesList: NSArray! { return self.horos_dcmFilesList }

    @objc(COPYSETTINGSINSERIES) public dynamic var copysettingsinseries: Bool {
        get { return self.horos_COPYSETTINGSINSERIES }
        set { self.applyCopySettingsInSeries(newValue) }
    }

    @objc public dynamic var flippedData: Bool {
        get { return self.horos_flippedData }
        set { self.horos_flippedData = newValue }
    }

    @objc public dynamic var showDescriptionInLarge: Bool {
        get { return self.horos_showDescriptionInLarge }
        set { self.horos_showDescriptionInLarge = newValue }
    }

    @objc public dynamic var whiteBackground = false

    @objc public dynamic var syncSeriesIndex: Int {
        get { return self.horos_syncSeriesIndex }
        set { self.horos_syncSeriesIndex = newValue }
    }

    @objc public dynamic var syncRelativeDiff: Float {
        get { return self.horos_syncRelativeDiff }
        set { self.horos_syncRelativeDiff = newValue }
    }

    @objc public dynamic var studyColorR: Float {
        get { return self.horos_studyColorR }
        set { self.horos_studyColorR = newValue }
    }

    @objc public dynamic var studyColorG: Float {
        get { return self.horos_studyColorG }
        set { self.horos_studyColorG = newValue }
    }

    @objc public dynamic var studyColorB: Float {
        get { return self.horos_studyColorB }
        set { self.horos_studyColorB = newValue }
    }

    @objc public dynamic var blendingMode: Int {
        get { return self.horos_blendingMode }
        set { self.horosSetBlendingMode(newValue) }
    }

    /// Setting another study date index drops the box drawn for the former one.
    @objc public dynamic var studyDateIndex: UInt {
        get { return self.horos_studyDateIndex }
        set {
            (self.studyDateAnnotationBox, self.studyDateBox) = (nil, nil)
            self.horos_studyDateIndex = newValue
        }
    }

    /// The fused view; Swift names it as its setter, -setBlending:.
    @objc public dynamic var blending: DCMView! {
        @objc(blendingView) get { return self.horos_blending }
        @objc(setBlending:) set { self.horos_blending = newValue }
    }

    @objc public dynamic var blendingFactor: Float { return self.horos_blendingFactor }

    @objc public dynamic var xFlipped: Bool {
        get { return self.horos_xFlipped }
        set { self.horosSetXFlipped(newValue) }
    }

    @objc public dynamic var yFlipped: Bool {
        get { return self.horos_yFlipped }
        set { self.horosSetYFlipped(newValue) }
    }

    @objc public dynamic var stringID: String! {
        get { return self.horos_stringID as String? }
        set { self.horos_stringID = newValue as NSString? }
    }

    @objc public dynamic var currentTool: ToolMode {
        get { return self.horos_currentTool }
        set { self.horosSetCurrentTool(newValue) }
    }

    @objc public dynamic var currentToolRight: ToolMode {
        get { return self.horos_currentToolRight }
        @objc(setRightTool:) set { self.horosSetRightTool(newValue) }
    }

    /// The middle button's tool, the DEFAULTMIDDLETOOL preference shared by every view.
    @objc public dynamic var currentToolMiddle: ToolMode {
        get { return self.horosCurrentToolMiddle() }
        @objc(setMiddleTool:) set { self.horosSetMiddleTool(newValue) }
    }

    @objc public dynamic var curImage: Int { return Int(self.horos_curImage) }

    @objc public dynamic var theMatrix: NSMatrix! {
        get { return self.horos_matrix }
        set { self.horos_matrix = newValue }
    }

    @objc public dynamic var suppressLabels: Bool { return self.horos_suppress_labels }

    @objc public dynamic var scaleValue: Float {
        get { return self.horos_scaleValue }
        set { self.horosSetScaleValue(newValue) }
    }

    @objc public dynamic var rotation: Float {
        get { return self.horos_rotation }
        set { self.horosSetRotation(newValue) }
    }

    @objc public dynamic var origin: NSPoint {
        get { return self.horos_origin }
        set { self.horosSetOrigin(newValue) }
    }

    @objc public dynamic var dcmExportPlugin: DCMExportPlugin!

    @objc public dynamic var mouseXPos: Float { return self.horos_mouseXPos }

    @objc public dynamic var mouseYPos: Float { return self.horos_mouseYPos }

    @objc public dynamic var contextualMenuInWindowPosX: Float { return self.horos_contextualMenuInWindowPosX }

    @objc public dynamic var contextualMenuInWindowPosY: Float { return self.horos_contextualMenuInWindowPosY }

    @objc public dynamic var fontGL: NSFont! { return self.horos_fontGL }

    public override dynamic var tag: Int {
        get { return self._tag }
        set { self._tag = newValue }
    }

    @objc public dynamic var curWW: Float { return self.horos_curWW }

    @objc public dynamic var curWL: Float { return self.horos_curWL }

    @objc public dynamic var rows: Int {
        get { return self.horos_imageRows }
        set { self.horos_imageRows = newValue }
    }

    @objc public dynamic var columns: Int {
        get { return self.horos_imageColumns }
        set { self.horos_imageColumns = newValue }
    }

    @objc public dynamic var cursor: NSCursor! { return self.horos_cursor }

    /// Set by the palette to switch between the brush and the eraser.
    @objc public dynamic var eraserFlag = false

    @objc public dynamic var drawing = false

    @objc public dynamic var volumicSeries: Bool {
        get { return self.horos_volumicSeries }
        set { self.horos_volumicSeries = newValue }
    }

    @objc public dynamic var timeIntervalForDrag: TimeInterval = 0

    @objc public dynamic var isKeyView: Bool { return self.horos_isKeyView }

    @objc public dynamic var mouseDragging: Bool { return self.horos_mouseDragging }

    @objc public dynamic var annotationType: Int32 {
        get { return self.horos_annotationType }
        set { self.horos_annotationType = newValue }
    }

    @objc public dynamic var referenceLineAbsenceReason: String?

    @objc public dynamic var zoomIsSoftwareInterpolated: Bool { return self.horos_zoomIsSoftwareInterpolated }

    // MARK: - Life cycle

    /// A view of one tile; -initWithFrame:imageRows:imageColumns: gives a mosaic.
    public override init(frame frameRect: NSRect) {
        DCMViewSettings.prepare()
        self.horos_previousViewSize = frameRect.size
        super.init(frame: frameRect)
        self.setUp(frame: frameRect, imageRows: 1, imageColumns: 1)
    }

    @objc(initWithFrame:imageRows:imageColumns:)
    public dynamic init(frame frameRect: NSRect, imageRows rows: Int32, imageColumns columns: Int32) {
        self.horos_previousViewSize = frameRect.size
        super.init(frame: frameRect)
        self.setUp(frame: frameRect, imageRows: Int(rows), imageColumns: Int(columns))
    }

    /// As NSView: a view archived in a nib, which none of the viewers' nibs has
    /// (they name their views as custom views, made with -initWithFrame:).
    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// The former -initWithFrameInt: and the rest of -initWithFrame:imageRows:imageColumns:.
    private func setUp(frame frameRect: NSRect, imageRows rows: Int, imageColumns columns: Int) {
        if !PETBlendingTables.isComputed {
            DCMView.computePETBlendingCLUT()
        }

        self.horos_cursor = NSCursor.contrastCursor()

        let defaults = UserDefaults.standard
        self.horos_annotationType = Int32(truncatingIfNeeded: defaults.integer(forKey: "ANNOTATIONS"))
        defaults.addObserver(self, forKeyPath: "ANNOTATIONS", options: .new, context: nil)
        defaults.addObserver(self, forKeyPath: "LabelFONTNAME", options: .new, context: nil)
        defaults.addObserver(self, forKeyPath: "LabelFONTSIZE", options: .new, context: nil)

        // The picture is drawn by Metal into the view's layer, and its graphics
        // and text into the layers of the annotation overlay above it.
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .duringViewResize

        self.horos_drawingFrameRect = self.convertToBacking(self.frame) // retina

        let tracking = NSTrackingArea(rect: self.visibleRect,
                                      options: [.cursorUpdate, .inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                      owner: self, userInfo: nil)
        self.cursorTracking = tracking
        self.addTrackingArea(tracking)

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(DCMView.sync(_:)), name: .OsirixSync, object: nil)
        nc.addObserver(self, selector: #selector(DCMView.patientCrosshairChanged(_:)),
                       name: NSNotification.Name(PatientCrosshairController.changeNotification), object: nil)
        nc.addObserver(self, selector: #selector(DCMView.display3DPoint(_:)), name: .OsirixDisplay3dPoint, object: nil)
        nc.addObserver(self, selector: #selector(DCMView.roiChange(_:)), name: .OsirixROIChange, object: nil)
        nc.addObserver(self, selector: #selector(DCMView.roiRemoved(_:)), name: .OsirixRemoveROI, object: nil)
        nc.addObserver(self, selector: #selector(DCMView.roiSelected(_:)), name: .OsirixROISelected, object: nil)
        nc.addObserver(self, selector: #selector(DCMView.updateView(_:)), name: .OsirixUpdateView, object: nil)
        // No class implements -setFontColor:; the observer is registered as it was.
        nc.addObserver(self, selector: NSSelectorFromString("setFontColor:"), name: NSNotification.Name("DCMNewFontColor"), object: nil)
        nc.addObserver(self, selector: #selector(DCMView.changeGLFontNotification(_:)), name: .OsirixGLFontChange, object: nil)
        nc.addObserver(self, selector: #selector(DCMView.changeLabelGLFontNotification(_:)), name: .OsirixLabelGLFontChange, object: nil)
        nc.addObserver(self, selector: #selector(DCMView.screenParametersChanged(_:)),
                       name: NSApplication.didChangeScreenParametersNotification, object: nil)
        nc.addObserver(self, selector: #selector(DCMView.changeWLWW(_:)), name: .OsirixChangeWLWW, object: nil)
        nc.addObserver(self, selector: #selector(DCMView.dcmViewMouseMovedUpdated(_:)), name: NSNotification.Name("DCMViewMouseMovedUpdated"), object: nil)

        self.horos_currentTool = .tWL

        nc.addObserver(self, selector: #selector(DCMView.windowWillClose(_:)), name: NSWindow.willCloseNotification, object: nil)

        let coreGraphics = UserDefaults.standard.persistentDomain(forName: "com.apple.CoreGraphics")
        DCMViewSettings.invertColors = DCMViewSettings.boolValue(coreGraphics?["DisplayUseInvertedPolarity"])

        _ = AnnotationOverlay.overlay(for: self)

        // The former -initWithFrame:imageRows:imageColumns:.
        self.drawing = true
        self._tag = 0
        self.horos_imageRows = rows
        self.horos_imageColumns = columns
        self.horos_isKeyView = false
        self.timeIntervalForDrag = 1.0
        self.horos_annotationType = Int32(truncatingIfNeeded: defaults.integer(forKey: "ANNOTATIONS"))

        self.autoresizingMask = .minXMargin

        self.horos_noScale = false
        self.horos_flippedData = false

        self.horosLoadMagnifierFactors()

        nc.addObserver(self, selector: #selector(DCMView.updateCurrentImage(_:)), name: .OsirixDCMUpdateCurrentImage, object: nil)

        self.window?.makeFirstResponder(self)
    }

    isolated deinit {
        self.horosDiscardScrollPreview()
        self.cancelLengthPlacement()
        self.horosInvalidatePlanar()
        NSLog("DCMView released")

        // A view decoded from an archive registered no observer.
        inputLogException(HorosObjCException.caught {
            let defaults = UserDefaults.standard
            defaults.removeObserver(self, forKeyPath: "ANNOTATIONS")
            defaults.removeObserver(self, forKeyPath: "LabelFONTNAME")
            defaults.removeObserver(self, forKeyPath: "LabelFONTSIZE")
        }, "-[DCMView dealloc]")

        self.prepareToRelease()

        self.deleteMouseDownTimer()

        DCMView.horos_static_drawLock?.lock()
        DCMView.horos_static_drawLock?.unlock()

        // The ROIs' links to the view's drawing go with it.
        for case let r as ROI in (self.horos_curRoiList ?? NSMutableArray()) {
            r.prepareForRelease()
        }

        self.horos__mouseDownTimer?.invalidate()
        self.horos_repulsorColorTimer?.invalidate()

        self.deleteLens()
        self.horosHideCursor(forMagnifier: false)

        if let colorBuf = self.horos_colorBuf { free(colorBuf) }
        free(self.blendingColorBuf); free(self.resampledBaseAddr); free(self.blendingResampledBaseAddr)
        free(self.pTextureName); free(self.blendingTextureName); free(self.lensTexture); free(self.iChatCursorTextureBuffer); free(self.resampledTempAddr)
    }

    // MARK: - Key-value coding of the former instance variables

    /// The Objective-C class let key-value coding reach its instance variables
    /// by name, `key` or `_key`; the state they held is stored under horos_ and
    /// the same name. A key with neither is undefined, as before.
    public override func value(forUndefinedKey key: String) -> Any? {
        switch key {
        case "colorTransfer": return NSNumber(value: MainActor.assumeIsolated { self.colourTableState.colorTransfer })
        case "blendingFactorStart": return NSNumber(value: MainActor.assumeIsolated { self.fusionBlend.factorAtDragStart })
        // Tables and buffers held as pointers, which key-value coding cannot
        // carry: undefined, as they were.
        case "colorBuf", "alphaTable", "redTable", "greenTable", "blueTable": return super.value(forUndefinedKey: key)
        default: break
        }
        if let stored = self.formerInstanceVariableKey(key) {
            return self.value(forKey: stored)
        }
        return super.value(forUndefinedKey: key)
    }

    public override func setValue(_ value: Any?, forUndefinedKey key: String) {
        // The window's instance variables, which plugins used, set as they were: a number or a text read as a
        // float, nil refused, on the main actor as the property's setter was.
        if key == "curWL" || key == "curWW" {
            guard let value else { return self.setNilValueForKey(key) }
            let number = DCMViewSettings.floatValue(value)
            return MainActor.assumeIsolated { if key == "curWL" { self.windowLevelState.level = number } else { self.windowLevelState.width = number } }
        }
        // The colour and fusion state, set as the former instance variables were: a number, nil refused.
        switch key {
        case "colorTransfer", "blendingFactorStart":
            guard let value else { return self.setNilValueForKey(key) }
            let flag = DCMViewSettings.boolValue(value), number = DCMViewSettings.floatValue(value)
            return MainActor.assumeIsolated {
                if key == "colorTransfer" { self.colourTableState.colorTransfer = flag } else { self.fusionBlend.factorAtDragStart = number }
            }
        case "blendingView":
            let view = value as? DCMView
            return MainActor.assumeIsolated { self.horos_blending = view }
        // The image index, which plugins set: a number or a text, nil refused.
        case "curImage":
            guard let value else { return self.setNilValueForKey(key) }
            let index = (value as? NSNumber)?.intValue ?? (value as? NSString)?.integerValue ?? 0
            return MainActor.assumeIsolated { self.stackNavigation.current = index }
        default: break
        }
        // colorBuf, alphaTable and the colour tables are pointers: undefined, as they were.
        if let stored = self.formerInstanceVariableKey(key) {
            self.setValue(value, forKey: stored)
            return
        }
        super.setValue(value, forUndefinedKey: key)
    }

    nonisolated private final func formerInstanceVariableKey(_ key: String) -> String? {
        switch key {
        case "imageRows", "_imageRows": return "horos_imageRows"
        case "imageColumns", "_imageColumns": return "horos_imageColumns"
        case "_tag": return "tag"
        case "_curDCM": return "curDCM"
        case "redFactor": return "horos_redFactor"
        case "greenFactor": return "horos_greenFactor"
        case "blueFactor": return "horos_blueFactor"
        default: break
        }
        for candidate in ["horos_" + key, "horos__" + key] where self.responds(to: NSSelectorFromString(candidate)) {
            return candidate
        }
        return nil
    }

    // MARK: - The float[2][3] methods

    // DCMView+CAPI.m implements them for Objective-C, which Swift cannot see;
    // Swift calls their bodies with a pointer to the first element.

    @nonobjc final func drawCrossLines(_ sft: UnsafeMutablePointer<(Float, Float, Float)>, withShift shift: Double, showPoint: Bool = false) {
        self.drawCrossLines(sft, perpendicular: false, withShift: shift, half: false, showPoint: showPoint)
    }

    @nonobjc final func drawCrossLines(_ sft: UnsafeMutablePointer<(Float, Float, Float)>, perpendicular: Bool, withShift shift: Double,
                                       half: Bool, showPoint: Bool = false) {
        sft.withMemoryRebound(to: Float.self, capacity: 6) { first in
            self.horosDrawCrossLines(first, perpendicular: perpendicular, withShift: shift, half: half, showPoint: showPoint)
        }
    }

    @nonobjc final func computeSliceIntersection(_ oPix: DCMPix?, sliceFromTo sft: UnsafeMutablePointer<(Float, Float, Float)>,
                                                 vector vectorB: UnsafeMutablePointer<Float>, origin originB: UnsafeMutablePointer<Float>) {
        sft.withMemoryRebound(to: Float.self, capacity: 6) { first in
            self.horosComputeSliceIntersection(oPix, sliceFromTo: first, vector: vectorB, origin: originB)
        }
    }

    /// The view as the float[2][3] selectors of DCMView+CAPI.m, sent through
    /// the runtime, so that a subclass's override is the one called.
    final var arrayMessages: DCMViewArrayMessages {
        return unsafeBitCast(self, to: DCMViewArrayMessages.self)
    }

    // MARK: - Overridden setters of NSView

    /// -reshape of the former class: the view was scrolled, moved or resized.
    @objc(reshape)
    public dynamic func reshape() {
        self.horosReshape()
    }
}

private extension ViewportState {
    /// Mirror each write in the plugin fields, then publish it before telling
    /// observers of a displayed image about the new position or scale.
    @MainActor func apply(to view: DCMView) {
        let originChanged = view.horos_origin != origin
        let scaleChanged = view.horos_scaleValue != scale
        (view.horos_scaleValue, view.horos_origin, view.horos_rotation) = (scale, origin, rotation)
        (view.horos_xFlipped, view.horos_yFlipped) = (xFlipped, yFlipped)
        (view.horos_startScaleValue, view.horos_originStart, view.horos_rotationStart) = (scaleAtDragStart, originAtDragStart, rotationAtDragStart)
        view.publishedPresentation.publish(viewport: self)
        guard originChanged || scaleChanged, view.window != nil, view.horos_curImage >= 0, view.curDCM != nil else { return }
        if originChanged { NotificationCenter.default.post(name: Notification.Name(OsirixViewOriginChanged), object: view) }
        if scaleChanged { NotificationCenter.default.post(name: Notification.Name(OsirixViewScaleChanged), object: view) }
    }
}

/// Where the C arrays of the former plugin SDK are inside a DCMView. The
/// arrays are fields of the view, at the offsets the application exports to
/// plugins; the code that fills them and hands them out needs their address,
/// which is the view's plus the field's offset as the runtime has it.
enum DCMViewArrayOffsets {
    static let alphaTable = offset("alphaTable"), redTable = offset("redTable")
    static let greenTable = offset("greenTable"), blueTable = offset("blueTable")
    static let sliceFromTo = offset("sliceFromTo"), sliceFromToS = offset("sliceFromToS")
    static let sliceFromToE = offset("sliceFromToE"), sliceFromTo2 = offset("sliceFromTo2")
    static let sliceVector = offset("sliceVector"), slicePoint3D = offset("slicePoint3D")

    private static func offset(_ field: String) -> Int {
        guard let variable = class_getInstanceVariable(DCMView.self, field) else {
            preconditionFailure("DCMView keeps no field named \(field)")
        }
        return ivar_getOffset(variable)
    }
}

/// Selectors of DCMView+CAPI.m whose float[2][3] parameter Swift cannot
/// declare. C passes the array as the address of its first element, which is
/// what these declarations pass.
@objc protocol DCMViewArrayMessages {
    @objc(drawCrossLines:perpendicular:)
    func drawCrossLines(_ sft: UnsafeMutablePointer<Float>, perpendicular: Bool)
}
