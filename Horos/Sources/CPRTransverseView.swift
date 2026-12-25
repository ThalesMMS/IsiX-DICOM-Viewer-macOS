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
import simd

// The OpenGL enumerants ROICanvasGL.h names, which Swift cannot import: that
// header imports Horos-Swift.h.
private let GL_POINTS: UInt32 = 0x0000
private let GL_LINE_LOOP: UInt32 = 0x0002
private let GL_POINT_SMOOTH: UInt32 = 0x0B10
private let GL_BLEND: UInt32 = 0x0BE2
private let GL_ONE: UInt32 = 1
private let GL_ONE_MINUS_SRC_ALPHA: UInt32 = 0x0303

// The static inline functions of ROICanvasGL.h, with the same parameter types.
private func roiBlendFunc(_ source: UInt32, _ destination: UInt32) { ROICanvas.current?.blend(source: source, destination: destination) }
private func roiEnable(_ cap: UInt32) { ROICanvas.current?.enable(cap) }
private func roiPointSize(_ s: Float) { ROICanvas.current?.pointSize(CGFloat(s)) }
private func roiLineWidth(_ w: Float) { ROICanvas.current?.lineWidth(CGFloat(w)) }
private func roiColor4d(_ r: Double, _ g: Double, _ b: Double, _ a: Double) {
    ROICanvas.current?.color(r: CGFloat(r), g: CGFloat(g), b: CGFloat(b), a: CGFloat(a))
}
private func roiBegin(_ mode: UInt32) { ROICanvas.current?.begin(mode) }
private func roiEnd() { ROICanvas.current?.end() }
private func roiVertex2f(_ x: Float, _ y: Float) { ROICanvas.current?.vertex(x: CGFloat(x), y: CGFloat(y)) }
private func roiLoadIdentity() { ROICanvas.current?.loadIdentity() }
private func roiScalef(_ x: Float, _ y: Float, _ z: Float) { ROICanvas.current?.scale(x: Double(x), y: Double(y), z: Double(z)) }
private func roiTranslatef(_ x: Float, _ y: Float, _ z: Float) { ROICanvas.current?.translate(x: Double(x), y: Double(y), z: Double(z)) }

/// The MIN and MAX macros of Foundation, which differ from Swift's min and max
/// when an operand is NaN.
private func cMin(_ a: CGFloat, _ b: CGFloat) -> CGFloat { return a < b ? a : b }
private func cMax(_ a: CGFloat, _ b: CGFloat) -> CGFloat { return a < b ? b : a }

/// -[DCMPix setArrayPix::] with the array itself. DCMPix keeps the array it is
/// given without retaining it; bridged to [Any], Swift would hand it a copy
/// that is released right after the call.
private func dcmPixSetArrayPix(_ pix: AnyObject, _ array: NSArray, _ i: Int) {
    typealias Imp = @convention(c) (AnyObject, Selector, NSArray?, Int) -> Void
    let selector = #selector(DCMPix.setArray(_:_:))
    let imp = unsafeBitCast(pix.method(for: selector), to: Imp.self)
    imp(pix, selector, array, i)
}

/// One of the three transverse sections (A, B, C) of the Curved MPR: a DCMView
/// showing the oblique slice across the curved path at its section's position.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/CPRTransverseView.h> are those of the former class, a custom view of
/// CPR.xib. Its superclass, DCMView, is Swift too; the state it reads of it is DCMView's
/// stored properties.
@objc(CPRTransverseView)
public final class CPRTransverseView: DCMView {
    // MARK: - The former instance variables

    /// _delegate: assigned, not retained.
    private unowned(unsafe) var _delegate: CPRViewDelegate? = nil

    private(set) var _curvedPath: CPRCurvedPath? = nil
    private var _displayInfo: CPRDisplayInfo? = nil
    private var _sectionType: Int = 0
    private var _sectionWidth: CGFloat = 0

    private var _volumeData: CPRVolumeData? = nil
    private var _generatedVolumeData: CPRVolumeData? = nil

    private var _lastRequest: CPRObliqueSliceGeneratorRequest? = nil
    private var _processingRequest = false
    private var _needsNewRequest = false

    private var _displayCrossLines = false
    private var _reformationDisplayStyle: Int = 0

    private var _renderingScale: CGFloat = 0

    private(set) var previousScale: Float = 0

    private var stanStringAttrib: NSMutableDictionary? = nil

    /// An instance variable that only older copies of the headers of the
    /// former Horos and OsiriX plugin SDK declare, kept at the offset the
    /// application exports for it: the generator of the sections. The view
    /// asks CPRGenerator for each section synchronously and keeps no
    /// generator, so this stays nil unless a plugin stores one, which the
    /// view then releases with itself.
    var _generator: CPRGenerator? = nil

    /// The ROIs of the sections of the path that are not on screen.
    let planeROIs = ReconstructionPlaneROIs()

    /// The section on screen.
    private var shownSection: Section?

    // The former -dealloc only released _volumeData, _generatedVolumeData,
    // _curvedPath, _displayInfo, _lastRequest and stanStringAttrib: Swift
    // releases these properties.

    // MARK: - Properties

    @objc public dynamic var delegate: CPRViewDelegate? {
        get { return _delegate }
        set { _delegate = newValue }
    }

    /// Copied when set; a path whose sections differ asks for a new slice.
    /// The view holds a copy, so the identity test always passed and every
    /// path asked for one; the sections are compared instead.
    @objc public dynamic var curvedPath: CPRCurvedPath! {
        get { return _curvedPath }
        set {
            let curvedPath = newValue
            if curvedPath !== _curvedPath {
                if (curvedPath?.thickness ?? 0) != (_curvedPath?.thickness ?? 0) {
                    self.needsDisplay = true
                }

                let sameSections: Bool
                if let curvedPath = curvedPath, let current = _curvedPath {
                    sameSections = curvedPath.hasSameTransverseSections(as: current)
                } else {
                    sameSections = curvedPath == nil && _curvedPath == nil
                }

                _curvedPath = curvedPath?.copy() as? CPRCurvedPath
                if sameSections == false {
                    self._setNeedsNewRequest()
                }
            }
        }
    }

    /// Copied when set, as the header declares it; the setter
    /// retained, and the three transverse views shared the controller's.
    @objc public dynamic var displayInfo: CPRDisplayInfo! {
        get { return _displayInfo }
        set {
            let displayInfo = newValue
            if displayInfo !== _displayInfo {
                if (displayInfo?.mouseTransverseSection ?? 0) != (_displayInfo?.mouseTransverseSection ?? 0) ||
                    (displayInfo?.mouseTransverseSectionDistance ?? 0) != (_displayInfo?.mouseTransverseSectionDistance ?? 0) {
                    self.needsDisplay = true
                }
                _displayInfo = displayInfo?.copy() as? CPRDisplayInfo
            }
        }
    }

    @objc public dynamic var sectionType: Int {
        get { return _sectionType }
        set {
            if _sectionType != newValue {
                _sectionType = newValue
                self._setNeedsNewRequest()
            }
        }
    }

    /// The width to be displayed in mm.
    @objc public dynamic var sectionWidth: CGFloat {
        get { return _sectionWidth }
        set {
            if _sectionWidth != newValue {
                _sectionWidth = newValue
                self._setNeedsNewRequest()
            }
        }
    }

    @objc public dynamic var volumeData: CPRVolumeData! {
        get { return _volumeData }
        set {
            if newValue !== _volumeData {
                _volumeData = newValue
                lastRequest = nil
                self._setNeedsNewRequest()
            }
        }
    }

    @objc public dynamic var renderingScale: CGFloat {
        get { return _renderingScale }
        set {
            if _renderingScale != newValue {
                //		_sectionWidth = _sectionWidth; / (renderingScale/_renderingScale);

                _renderingScale = newValue

                self._setNeedsNewRequest()
            }
        }
    }

    @objc public dynamic var displayCrossLines: Bool {
        get { return _displayCrossLines }
        set {
            _displayCrossLines = newValue
            self.cprController?.updateToolbarItems()
        }
    }

    @objc public dynamic var reformationDisplayStyle: Int {
        get { return _reformationDisplayStyle }
        set {
            if newValue != _reformationDisplayStyle {
                _reformationDisplayStyle = newValue
                self.needsDisplay = true
            }
        }
    }

    // The properties of the former class extension.

    private var lastRequest: CPRObliqueSliceGeneratorRequest? {
        get { return _lastRequest }
        set { _lastRequest = newValue }
    }

    @objc(generatedVolumeData) private dynamic var generatedVolumeData: CPRVolumeData? {
        get { return _generatedVolumeData }
        set { _generatedVolumeData = newValue }
    }

    /// [self windowController], the CPRController of the view's window; nil
    /// messages as a message to nil did.
    private var cprController: CPRController? {
        return self.windowController() as? CPRController
    }

    // MARK: - Initializers

    /// The view is a custom view of CPR.xib, made with -initWithFrame:.
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        _renderingScale = 1
        _displayCrossLines = true
    }

    /// Passes through: the former class did not override it, and DCMView's
    /// -initWithFrame: sends it to self.
    public override init(frame frameRect: NSRect, imageRows rows: Int32, imageColumns columns: Int32) {
        super.init(frame: frameRect, imageRows: rows, imageColumns: columns)
    }

    /// Passes through: the former class did not override it.
    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    // MARK: - Drawing

    public override func draw(_ r: NSRect) {
        let name = String(format: "transverse-%ld", self.sectionType)
        let lifecycle = self.cprController?.renderLifecycle
        let decision = lifecycle?.beginDraw(named: name)
        if lifecycle != nil, let decision = decision, decision.accepted == false {
            NSLog("CPR draw skipped: %@", decision.diagnosis)

            // Returning paints nothing, and nothing marks this view again: the
            // panel would stay blank. Only the nested pass is unwanted, so ask
            // for another one once the stack has unwound.
            if decision.phase == "reentrant" {
                DispatchQueue.main.async { self.needsDisplay = true }
            }
            return
        }
        _processingRequest = true
        var raised: NSException? = nil
        do {
            try HorosObjCException.perform {
                self._sendNewRequestIfNeeded()

                // The flag suppresses setNeedsDisplay: while the request is built.
                // Clear it before super draws, or a repaint asked for during the draw
                // is dropped for good - nothing marks the view a second time.
                self._processingRequest = false
                super.draw(r)
            }
        } catch {
            raised = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException
        }
        _processingRequest = false
        self.cprController?.stenosisTool?.viewDidDraw(self)
        lifecycle?.endDraw(named: name)
        raised?.raise()
    }

    public override var needsDisplay: Bool {
        get { return super.needsDisplay }
        set {
            if CPRRenderLifecycle.shouldDisplaySynchronously(whileDrawing: _processingRequest) {
                super.needsDisplay = newValue
            }
        }
    }

    // MARK: - Events

    private func applyNewScaleValue() {
        if self.scaleValue != previousScale {
            self.renderingScale /= CGFloat(previousScale / self.scaleValue)

            _delegate?.cprTransverseViewDidChangeRenderingScale?(self)

            self._setNeedsNewRequest()
        }
    }

    public override func magnify(with anEvent: NSEvent) {
        previousScale = self.scaleValue

        super.magnify(with: anEvent)
        self.cprController?.propagateOriginRotationAndZoom(toTransverseViews: self)

        self.applyNewScaleValue()
    }

    public override func rotate(with anEvent: NSEvent) {
        super.rotate(with: anEvent)
        self.cprController?.propagateOriginRotationAndZoom(toTransverseViews: self)
    }

    /// The zoom drag of the image view, about the middle of the section
    /// whatever the Viewers settings say of the point clicked: the sections
    /// share one origin, which a zoom about a click would move in all of them.
    /// The setting is not asked, where it once was turned off in the
    /// preferences and put back at every event of the drag.
    public override func mouseDraggedZoom(_ event: NSEvent!) {
        let current = self.currentPoint(inView: event)

        self.scaleValue = self.viewport.zoomDragScale(delta: PreciseMouse.appliedDelta(Double(current.y - self.horos_start.y), for: .zoom),
                                                      imageWidth: self.curDCM?.pwidth ?? 0)

        let origin = self.viewport.zoomDragOrigin(click: nil, drawingSize: self.horos_drawingFrameRect.size, deg2rad: DCMView.horos_static_deg2rad)
        self.setOriginX(origin.x, y: origin.y)

        self.cprController?.propagateOriginRotationAndZoom(toTransverseViews: self)
    }

    public override func rightMouseDown(with event: NSEvent) {
        previousScale = self.scaleValue
        super.rightMouseDown(with: event)
    }

    public override func mouseDown(with event: NSEvent) {
        self.cprController?.pathSteps.end()
        previousScale = self.scaleValue

        var clickCount: Int32 = 1

        if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .leftMouseUp || event.type == .rightMouseUp {
            clickCount = Int32(truncatingIfNeeded: ViewROIEditing.clickCount(event.clickCount))
        }

        if clickCount == 2 {
            var tempPt = self.convert(event.locationInWindow, from: nil)
            tempPt = self.convert(fromNSView2GL: tempPt)

            let tool = self.getTool(event)

            if self.roiTool(tool) && self.click(inROI: tempPt) != nil {
                self.cprController?.roiGetInfo(self)
            } else {
                self.cprController?.togglePaneZoom(ofPlane: nil)
            }
        } else {
            super.mouseDown(with: event)
        }
    }

    public override func rightMouseUp(with event: NSEvent) {
        super.rightMouseUp(with: event)
        self.applyNewScaleValue()
    }

    public override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        self.applyNewScaleValue()
    }

    @objc(pixelsPerMm) public dynamic func pixelsPerMm() -> Float {
        guard _sectionWidth > 0, _renderingScale > 0 else { return 0 }
        let scale = Float(CGFloat(self.curDCM?.pwidth ?? 0) / (_sectionWidth / _renderingScale))
        return scale.isFinite ? scale : 0
    }

    public override func mouseMoved(with theEvent: NSEvent) {
        let view = theEvent.window?.contentView?.hitTest(theEvent.locationInWindow)
        var viewPoint: NSPoint
        var pixVector: N3Vector
        var line: N3Line
        var newMouseTransverseSectionType: Int
        var newMouseTransverseSectionDistance: CGFloat
        var pixelsPerMm: CGFloat

        if view === self {
            viewPoint = self.convert(theEvent.locationInWindow, from: nil)

            if NSPointInRect(viewPoint, self.bounds) && (self.curDCM?.pwidth ?? 0) > 0 {
                pixVector = N3VectorApplyTransform(N3VectorMakeFromNSPoint(viewPoint), self.viewToPixTransform())
                pixelsPerMm = CGFloat(self.pixelsPerMm())

                line = N3LineMake(N3VectorMake(CGFloat(self.curDCM?.pwidth ?? 0) / 2.0, 0, 0), N3VectorMake(0, 1, 0))
                line = N3LineApplyTransform(line, N3AffineTransformInvert(self.viewToPixTransform()))

                if pixelsPerMm > 0 && N3VectorDistanceToLine(N3VectorMakeFromNSPoint(viewPoint), line) < 20.0 {
                    newMouseTransverseSectionType = _sectionType
                    newMouseTransverseSectionDistance = (pixVector.y - CGFloat(self.curDCM?.pheight ?? 0) / 2.0) / pixelsPerMm
                } else {
                    newMouseTransverseSectionType = Int(CPRTransverseViewNoneSectionType.rawValue)
                    newMouseTransverseSectionDistance = 0
                }

                if (_displayInfo?.mouseTransverseSection ?? 0) != newMouseTransverseSectionType ||
                    (_displayInfo?.mouseTransverseSectionDistance ?? 0) != newMouseTransverseSectionDistance {
                    _delegate?.cprViewWillEditDisplayInfo?(self)
                    _displayInfo?.mouseTransverseSection = newMouseTransverseSectionType
                    _displayInfo?.mouseTransverseSectionDistance = newMouseTransverseSectionDistance
                    _delegate?.cprViewDidEditDisplayInfo?(self)
                }
            }

            super.mouseMoved(with: theEvent)
        } else {
            view?.mouseMoved(with: theEvent)
        }
    }

    public override func mouseExited(with theEvent: NSEvent) {
        _delegate?.cprViewWillEditDisplayInfo?(self)
        _displayInfo?.mouseTransverseSection = Int(CPRTransverseViewNoneSectionType.rawValue)
        _displayInfo?.mouseTransverseSectionDistance = 0
        _delegate?.cprViewDidEditDisplayInfo?(self)
        self.needsDisplay = true

        super.mouseExited(with: theEvent)
    }

    public override func mouseDraggedTranslate(_ event: NSEvent!) {
        super.mouseDraggedTranslate(event)
        self.cprController?.propagateOriginRotationAndZoom(toTransverseViews: self)
    }

    public override func mouseDraggedRotate(_ event: NSEvent!) {
        super.mouseDraggedRotate(event)
        self.cprController?.propagateOriginRotationAndZoom(toTransverseViews: self)
    }

    public override func mouseDraggedWindowLevel(_ event: NSEvent!) {
        super.mouseDraggedWindowLevel(event)
        self.cprController?.propagateWLWW(self)
    }

    public override var frame: NSRect {
        get { return super.frame }
        set {
            var needsUpdate: Bool

            needsUpdate = false
            if NSEqualRects(newValue, self.frame) == false {
                needsUpdate = true
            }

            super.frame = newValue

            if needsUpdate {
                self._setNeedsNewRequest()
            }
        }
    }

    public override func scrollWheel(with theEvent: NSEvent) {
        // A step that leaves the path as it is, at an end of it too, is no edit.
        guard let path = _curvedPath else { return }

        if theEvent.modifierFlags.contains(.command) {
            let spacing = cMin(cMax(path.transverseSectionSpacing + theEvent.deltaY * 0.4, 0.0), 300)
            if spacing != path.transverseSectionSpacing {
                self._wheelStep(.sectionSpacing, theEvent) { path.transverseSectionSpacing = spacing }
            }
        } else {
            let position = cMin(cMax(path.transverseSectionPosition + theEvent.deltaY * 0.002, 0.0), 1.0)
            if position != path.transverseSectionPosition {
                self._wheelStep(.sectionPosition, theEvent) { path.transverseSectionPosition = position }
            }
        }
    }

    /// A wheel step that changes the path. Those of one scroll are one edit to undo.
    private func _wheelStep(_ adjustment: CurvedPathAdjustment, _ event: NSEvent, _ change: () -> Void) {
        let controller = self.cprController
        controller?.pathSteps.beginStep(from: self, adjustment, at: event.timestamp)
        _delegate?.cprViewWillEditCurvedPath?(self)
        change()
        _delegate?.cprViewDidEditCurvedPath?(self)
        controller?.pathSteps.endStep()
        self._setNeedsNewRequest()
    }

    public override func drawFrame(_ aRect: NSRect) {
        let clutBars = Int(CLUTBARS), annotations = Int(self.horos_annotationType)

        CLUTBARS = Int32(barHide)

        if self.horos_annotationType > Int32(annotGraphics) {
            self.horos_annotationType = Int32(annotGraphics)
        }

        let rArray: NSMutableArray? = self.curRoiList

        // [rArray retain], balanced by the autorelease below.
        if let rArray = rArray { _ = Unmanaged.passUnretained(rArray).retain() }

        let origin = DCMPix.originCorrected(accordingToOrientation: self.curDCM) // as a paste takes it
        var i = 0
        while i < (rArray?.count ?? 0) {
            let r = rArray!.object(at: i) as! ROI

            r.displayCMOrPixels = true // We don't want the value in pixels
            r.imageOrigin = origin

            if r.type == .t3Dpoint || r.type == .t2DPoint {
                NotificationCenter.default.post(name: NSNotification.Name.OsirixRemoveROI, object: r, userInfo: nil)
                rArray!.removeObject(at: i)
                i -= 1
            }
            i += 1
        }

        if let rArray = rArray { _ = Unmanaged.passUnretained(rArray).autorelease() }

        super.drawFrame(aRect)

        CLUTBARS = Int32(truncatingIfNeeded: clutBars)
        self.horos_annotationType = Int32(truncatingIfNeeded: annotations)
    }

    public override func subDraw(_ rect: NSRect) {
        var cursorVector: N3Vector
        var pixToSubDrawRectTransform: N3AffineTransform
        var pixelsPerMm: CGFloat

        pixelsPerMm = CGFloat(self.pixelsPerMm())
        pixToSubDrawRectTransform = self.pixToSubDrawRectTransform()

        // Dont display cross lines on transverse views, to keep coherence with streched mode
        //	if( displayCrossLines && _reformationDisplayStyle == CPRTransverseViewStraightenedReformationDisplayStyle)
        //	{
        //		roiColor4d(1.0, 1.0, 0.0, 1.0);
        //		lineStart = N3VectorApplyTransform(N3VectorMake((CGFloat)self.curDCM.pwidth/2.0, 0, 0), pixToSubDrawRectTransform);
        //		lineEnd = N3VectorApplyTransform(N3VectorMake((CGFloat)self.curDCM.pwidth/2.0, self.curDCM.pheight, 0), pixToSubDrawRectTransform);
        //		roiLineWidth(1.0 * self.window.backingScaleFactor);
        //		roiBegin(GL_LINE_STRIP);
        //		roiVertex2f(lineStart.x, lineStart.y);
        //		roiVertex2f(lineEnd.x, lineEnd.y);
        //		roiEnd();
        //
        //		if (_curvedPath.thickness > 2.0)
        //		{
        //			roiLineWidth(1.0 * self.window.backingScaleFactor);
        //			roiBegin(GL_LINES);
        //			lineStart = N3VectorApplyTransform(N3VectorMake(((CGFloat)self.curDCM.pwidth+_curvedPath.thickness*pixelsPerMm)/2.0, 0, 0), pixToSubDrawRectTransform);
        //			lineEnd = N3VectorApplyTransform(N3VectorMake(((CGFloat)self.curDCM.pwidth+_curvedPath.thickness*pixelsPerMm)/2.0, self.curDCM.pheight, 0), pixToSubDrawRectTransform);
        //			roiVertex2f(lineStart.x, lineStart.y);
        //			roiVertex2f(lineEnd.x, lineEnd.y);
        //			lineStart = N3VectorApplyTransform(N3VectorMake(((CGFloat)self.curDCM.pwidth-_curvedPath.thickness*pixelsPerMm)/2.0, 0, 0), pixToSubDrawRectTransform);
        //			lineEnd = N3VectorApplyTransform(N3VectorMake(((CGFloat)self.curDCM.pwidth-_curvedPath.thickness*pixelsPerMm)/2.0, self.curDCM.pheight, 0), pixToSubDrawRectTransform);
        //			roiVertex2f(lineStart.x, lineStart.y);
        //			roiVertex2f(lineEnd.x, lineEnd.y);
        //			roiEnd();
        //		}
        //	}

        if (self.cprController?.displayMousePosition ?? false) == true && (_displayInfo?.mouseTransverseSection ?? 0) == _sectionType {
            cursorVector = N3VectorMake(CGFloat(self.curDCM?.pwidth ?? 0) / 2.0, (CGFloat(self.curDCM?.pheight ?? 0) / 2.0) + ((_displayInfo?.mouseTransverseSectionDistance ?? 0) * pixelsPerMm), 0)
            cursorVector = N3VectorApplyTransform(cursorVector, pixToSubDrawRectTransform)

            roiColor4d(1.0, 1.0, 0.0, 1.0)
            roiEnable(GL_POINT_SMOOTH)
            roiPointSize(Float(8 * (self.window?.backingScaleFactor ?? 0)))
            roiBegin(GL_POINTS)
            roiVertex2f(Float(cursorVector.x), Float(cursorVector.y))
            roiEnd()
        }

        let drawingFrameRect = self.drawingFrameRect

        // Red Square
        if self.window?.firstResponder === self && self.stringID == nil {
            roiLoadIdentity() // reset model view matrix to identity (eliminates rotation basically)
            roiScalef(Float(2.0 / (self.xFlipped ? -(drawingFrameRect.size.width) : drawingFrameRect.size.width)), Float(-2.0 / (self.yFlipped ? -(drawingFrameRect.size.height) : drawingFrameRect.size.height)), 1.0) // scale to port per pixel scale

            roiColor4d(1.0, 0, 0.0, 1.0)

            let heighthalf = Float(drawingFrameRect.size.height / 2)
            let widthhalf = Float(drawingFrameRect.size.width / 2)

            roiLineWidth(Float(8.0 * (self.window?.backingScaleFactor ?? 0)))
            roiBegin(GL_LINE_LOOP)
            roiVertex2f(-widthhalf, -heighthalf)
            roiVertex2f(-widthhalf, heighthalf)
            roiVertex2f(widthhalf, heighthalf)
            roiVertex2f(widthhalf, -heighthalf)
            roiEnd()
        }

        if stanStringAttrib == nil {
            stanStringAttrib = NSMutableDictionary()
            // Sent as messages, so that a nil font raises as -setObject:forKey: did.
            _ = stanStringAttrib?.perform(#selector(NSMutableDictionary.setObject(_:forKey:)), with: NSFont(name: "Helvetica", size: 14.0), with: NSAttributedString.Key.font.rawValue)
            _ = stanStringAttrib?.perform(#selector(NSMutableDictionary.setObject(_:forKey:)), with: NSColor.white, with: NSAttributedString.Key.foregroundColor.rawValue)
        }

        var textValue: String? = nil
        switch _sectionType {
        case Int(CPRTransverseViewCenterSectionType.rawValue): textValue = "B"
        case Int(CPRTransverseViewLeftSectionType.rawValue): textValue = "A"
        case Int(CPRTransverseViewRightSectionType.rawValue): textValue = "C"
        default: break
        }
        let label: AnnotationText? = textValue != nil ? self.horosLabelText(textValue, font: stanStringAttrib?.object(forKey: NSAttributedString.Key.font.rawValue) as? NSFont) : nil

        roiLoadIdentity() // reset model view matrix to identity (eliminates rotation basically)
        roiScalef(Float(2.0 / (self.xFlipped ? -(drawingFrameRect.size.width) : drawingFrameRect.size.width)), Float(-2.0 / (self.yFlipped ? -(drawingFrameRect.size.height) : drawingFrameRect.size.height)), 1.0) // scale to port per pixel scale

        roiEnable(GL_BLEND)
        roiBlendFunc(GL_ONE, GL_ONE_MINUS_SRC_ALPHA)

        let anchor = NSMakePoint(drawingFrameRect.size.width / -2.0, drawingFrameRect.size.height / -2.0)

        self.horosDrawLabel(label, at: anchor, textColor: NSColor(deviceRed: 1, green: 1, blue: 0, alpha: 1),
                            shadowColor: NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 1))

        if self.annotationType != Int32(annotNone) {
            roiLoadIdentity() // reset model view matrix to identity (eliminates rotation basically)
            roiScalef(Float(2.0 / drawingFrameRect.size.width), Float(-2.0 / drawingFrameRect.size.height), 1.0) // scale to port per pixel scale
            roiTranslatef(Float(-(drawingFrameRect.size.width) / 2.0), Float(-(drawingFrameRect.size.height) / 2.0), 0.0) // translate center to upper left

            self.drawOrientation(drawingFrameRect)
        }
    }

    // MARK: - Slice generation

    /// In case we want to go back to using an async-generator for some reason,
    /// we will keep this function around like this.
    @objc(generator:didGenerateVolume:request:)
    private dynamic func generator(_ generator: CPRGenerator?, didGenerateVolume volume: CPRVolumeData?, request: CPRGeneratorRequest?) {
        if self.windowController() == nil {
            return
        }

        var inlineBuffer = CPRVolumeDataInlineBuffer()
        var newPix: DCMPix?

        // make sure this is around long enough so that it doesn't disapear under the old DCMPix
        if let generatedVolumeData = self.generatedVolumeData { _ = Unmanaged.passRetained(generatedVolumeData).autorelease() }
        self.generatedVolumeData = volume

        let pixArray = NSMutableArray()

        var i: Int32 = 0
        while UInt(i) < (self.generatedVolumeData?.pixelsDeep ?? 0) {
            // A plane whose buffer cannot be had is left out: an empty
            // DCMPix took its place, and a buffer never acquired was released.
            guard self.generatedVolumeData?.aquireInlineBuffer(&inlineBuffer) ?? false else {
                NSLog("CPRTransverseView: no data for plane %d of the generated volume", i)
                i += 1
                continue
            }
            let pixelsWide = self.generatedVolumeData?.pixelsWide ?? 0
            let pixelsHigh = self.generatedVolumeData?.pixelsHigh ?? 0
            let pixelSpacingX = self.generatedVolumeData?.pixelSpacingX ?? 0
            let pixelSpacingY = self.generatedVolumeData?.pixelSpacingY ?? 0
            let floatBytes = CPRVolumeDataFloatBytes(&inlineBuffer).map { UnsafeMutablePointer(mutating: $0) + Int(bitPattern: UInt(i) &* pixelsWide &* pixelsHigh) }
            newPix = DCMPix(data: floatBytes, 32,
                            Int(bitPattern: pixelsWide), Int(bitPattern: pixelsHigh), Float(pixelSpacingX), Float(pixelSpacingY),
                            Float(-pixelSpacingX * CGFloat(pixelsWide) / 2.0),
                            Float(-pixelSpacingY * CGFloat(pixelsHigh) / 2.0),
                            0,
                            false)

            self.generatedVolumeData?.releaseInlineBuffer(&inlineBuffer)
            newPix?.displayInverted = self.cprController?.originalPix?.displayInverted ?? false
            newPix?.transferFunction = self.cprController?.reformationOpacityTable
            newPix?.takeValueUnit(from: self.cprController?.originalPix)

            var orientation = [Float](repeating: 0, count: 6)
            self.generatedVolumeData?.getOrientation(&orientation)
            newPix?.setOrientation(&orientation)

            // Sent as a message, so that a nil pix raises as -addObject: did.
            _ = pixArray.perform(#selector(NSMutableArray.add(_:)), with: newPix)
            i += 1
        }

        if pixArray.count != 0 {
            var j: Int32 = 0
            while UInt(j) < UInt(pixArray.count) {
                dcmPixSetArrayPix(pixArray.object(at: Int(j)) as AnyObject, pixArray, Int(j))
                j += 1
            }

            let previous = shownSection, staying = self.takeROIs(to: Section(volume, cutting: _volumeData))
            self.setPixels(pixArray, files: nil, rois: nil, firstImage: 0, level: CChar(UInt8(ascii: "i")), reset: true)
            self.setScaleValueCentered(1)

            self.cprController?.propagateWLWW(self.cprController?.mprView1)

            self.showROIs(staying, from: previous)
        }
        self.needsDisplay = true
    }

    // MARK: - The ROIs of the sections

    /// A section of the path in the patient, and where the pixels of its
    /// picture are on it. The picture says only which way the section looks:
    /// its origin is counted from the middle, the same all along the path.
    private struct Section {
        let plane: PlaneInPatient
        let grid: PlanePixelGrid

        init?(_ picture: CPRVolumeData?, cutting source: CPRVolumeData?) {
            guard let picture else { return nil }
            let toPatient = N3AffineTransformInvert(picture.volumeTransform)
            func patient(_ x: CGFloat, _ y: CGFloat) -> SIMD3<Double> {
                let point = N3VectorApplyTransform(N3VectorMake(x, y, 0), toPatient)
                return SIMD3(Double(point.x), Double(point.y), Double(point.z))
            }
            let corner = patient(0, 0), row = patient(1, 0) - corner, column = patient(0, 1) - corner, normal = simd_cross(row, column)
            let thickness = PlaneInPatient.sectionThickness(smallestSpacing: Double(source?.minPixelSpacing ?? 0))
            guard let plane = PlaneInPatient(cosines: [row, column, normal].flatMap { [$0.x, $0.y, $0.z] }, imageOrigin: [corner.x, corner.y, corner.z],
                                             slabThickness: thickness)?.section(about: patient(CGFloat(picture.pixelsWide) / 2, CGFloat(picture.pixelsHigh) / 2)),
                  let grid = PlanePixelGrid(origin: plane.inPlane(corner), spacing: SIMD2(Double(picture.pixelSpacingX), Double(picture.pixelSpacingY)))
            else { return nil }
            (self.plane, self.grid) = (plane, grid)
        }
    }

    /// What the path is drawn in: the volume of the window and its time.
    private var planeVolume: ReconstructionPlaneROIs.Volume {
        return ReconstructionPlaneROIs.Volume(of: self.cprController?.originalPix, time: Int(self.cprController?.curMovieIndex ?? 0))
    }

    /// The view goes to `section`, or to none, and its picture is not shown
    /// yet: the ROIs drawn on a section that this one does not show leave the
    /// screen and wait for theirs. The answer is those that stay, for the list
    /// of the new picture.
    private func takeROIs(to section: Section?) -> [ROI] {
        if let origin = shownSection?.grid.origin { self.countROIs(from: NSPoint(x: origin.x, y: origin.y)) }
        planeROIs.keep(from: self, movedFrom: shownSection?.plane, to: section?.plane, volume: planeVolume)
        shownSection = section
        return (self.curRoiList ?? []).compactMap { $0 as? ROI }
    }

    /// The new picture is shown: the ROIs that stay go with the section, moved,
    /// scaled or turned with it, and those that waited for it come back.
    private func showROIs(_ staying: [ROI], from previous: Section?) {
        guard let pix = self.curDCM else { return }
        self.curRoiList?.addObjects(from: staying)
        for roi in staying {
            roi.roImode = Int(ROI_sleep)
            roi.pix = pix
            roi.curView = self
        }
        planeROIs.follow(in: self, pix: pix, from: previous?.plane, to: shownSection?.plane, grid: shownSection?.grid)
        planeROIs.restore(to: self, pix: pix, shown: shownSection?.plane, volume: planeVolume, grid: shownSection?.grid)
        self.countROIs(from: DCMPix.originCorrected(accordingToOrientation: pix))
        for roi in staying { roi.recompute() }
    }

    /// The ROIs on screen have the origin a paste compares, which is not one
    /// of the patient; between two sections they need the one they have there.
    private func countROIs(from origin: NSPoint) {
        for case let roi as ROI in self.curRoiList ?? [] {
            roi.moveImageOrigin(by: NSPoint(x: origin.x - roi.imageOrigin.x, y: origin.y - roi.imageOrigin.y))
        }
    }

    // A deletion undone brings back the ROIs of the section (ReconstructionROIPlane).

    var shownPlane: PlaneInPatient? { shownSection?.plane }

    func leftScreen(_ roi: ROI) {
        guard let origin = shownSection?.grid.origin else { return }
        roi.moveImageOrigin(by: NSPoint(x: origin.x - roi.imageOrigin.x, y: origin.y - roi.imageOrigin.y))
    }

    func showKeptROIs(of volume: ReconstructionPlaneROIs.Volume) {
        self._sendNewRequestIfNeeded()
        guard let pix = self.curDCM, let section = shownSection else { return }
        self.countROIs(from: NSPoint(x: section.grid.origin.x, y: section.grid.origin.y))
        planeROIs.restore(to: self, pix: pix, shown: section.plane, volume: volume, grid: section.grid)
        self.countROIs(from: DCMPix.originCorrected(accordingToOrientation: pix))
    }

    /// Puts copies in the place of the ROIs on screen, until the function
    /// returned is called: a rotation exported turns the section under them,
    /// and an oval turned is a polygon. Called with the path as it was.
    func lendROICopies() -> () -> Void {
        self._sendNewRequestIfNeeded()
        let lent = (self.curRoiList ?? []).compactMap { $0 as? ROI }, copies = lent.compactMap { $0.copy() as? ROI }
        for copy in copies {
            copy.isUnlistedCopy = true
            copy.pix = self.curDCM
            copy.curView = self
        }
        if !lent.isEmpty { self.curRoiList?.setArray(copies) }
        return { [self] in
            self._sendNewRequestIfNeeded()
            for copy in copies { self.curRoiList?.removeObject(identicalTo: copy) }
            for roi in lent { roi.pix = self.curDCM }
            self.curRoiList?.addObjects(from: lent)
        }
    }

    /// The origin of a section's picture, counted from its middle, in its own plane.
    private static func fromMiddle(_ pix: DCMPix?) -> NSPoint { NSPoint(x: pix?.originX ?? 0, y: pix?.originY ?? 0) }

    // MARK: - Clipboard

    /// On the clipboard beside the ROIs copied from a section: the origin of
    /// its picture, counted from the middle.
    private static let sectionOriginType = NSPasteboard.PasteboardType("IsiXSectionROIOrigin")

    public override func copy(_ sender: Any!) {
        super.copy(sender)
        let pb = NSPasteboard.general
        guard pb.types?.contains(roiObjectType) == true, let section = self.curDCM else { return }
        let origin = Self.fromMiddle(section)
        pb.addTypes([Self.sectionOriginType], owner: nil)
        pb.setPropertyList([Double(origin.x), Double(origin.y)], forType: Self.sectionOriginType)
    }

    /// A ROI copied from a section goes as far from the middle of this one, in
    /// mm: the middle is the vessel. The origins projected on the rows and
    /// columns, which a paste compares, are of the same plane only on the
    /// section copied from, and only until it turns.
    func willPlacePastedROI(_ roi: ROI) {
        guard let section = self.curDCM,
              let copied = NSPasteboard.general.propertyList(forType: Self.sectionOriginType) as? [Double], copied.count == 2 else { return }
        let here = Self.fromMiddle(section), projected = DCMPix.originCorrected(accordingToOrientation: section)
        roi.imageOrigin = NSPoint(x: projected.x + (copied[0] - here.x), y: projected.y + (copied[1] - here.y))
    }

    /// Since we don't generate these asynchronously anymore, should we really
    /// have all this _sendNewRequest business?
    private func _sendNewRequest() {
        var request: CPRObliqueSliceGeneratorRequest
        var subdividedAndFlattenedBezierPath: N3MutableBezierPath?
        var vector: N3Vector
        var normal: N3Vector
        var tangent: N3Vector
        var cross: N3Vector
        if (_curvedPath?.bezierPath?.elementCount() ?? 0) >= 3 {
            // The path can arrive before its generated height sets sectionWidth.
            // Keep the request pending until both the section and the view are sized.
            let size = self.convertToBacking(self.bounds.size)
            let width = size.width * 1.4, height = size.height * 1.4
            guard _sectionWidth > 0, _renderingScale > 0,
                  let columns = Int(exactly: width.rounded(.towardZero)),
                  let rows = Int(exactly: height.rounded(.towardZero)) else { return }
            let bytes = VolumeAllocation.byteCount(width: columns, height: rows, slices: 1, bytesPerVoxel: 4)
            guard PlanarPresentation.accepts(width: columns, height: rows, planeBytes: bytes) else { return }
            let mmPerPixel = (_sectionWidth / _renderingScale) / width
            guard (0.00001...1000).contains(mmPerPixel) else { return }

            subdividedAndFlattenedBezierPath = _curvedPath?.bezierPath?.mutableCopy() as? N3MutableBezierPath
            subdividedAndFlattenedBezierPath?.subdivide(N3BezierDefaultSubdivideSegmentLength)
            subdividedAndFlattenedBezierPath?.flatten(N3BezierDefaultFlatness)
            vector = subdividedAndFlattenedBezierPath?.vector(atRelativePosition: self._relativeSegmentPosition()) ?? N3Vector()
            tangent = subdividedAndFlattenedBezierPath?.tangent(atRelativePosition: self._relativeSegmentPosition()) ?? N3Vector()
            normal = subdividedAndFlattenedBezierPath?.normal(atRelativePosition: self._relativeSegmentPosition(), initialNormal: _curvedPath?.initialNormal ?? N3Vector()) ?? N3Vector()
            subdividedAndFlattenedBezierPath = nil

            cross = N3VectorNormalize(N3VectorCrossProduct(tangent, normal))

            request = CPRObliqueSliceGeneratorRequest(center: vector, pixelsWide: UInt(columns), pixelsHigh: UInt(rows),
                                                      xBasis: N3VectorScalarMultiply(cross, mmPerPixel),
                                                      yBasis: N3VectorScalarMultiply(normal, mmPerPixel))

            request.interpolationMode = self.cprController?.selectedInterpolationMode ?? 0

            if (_lastRequest?.isEqual(request) ?? false) == false {
                var curvedVolume: CPRVolumeData?
                curvedVolume = CPRGenerator.synchronousRequestVolume(request, volumeData: _volumeData)
                self.generator(nil, didGenerateVolume: curvedVolume, request: request)
                self.lastRequest = request
            }
        } else {
            self.lastRequest = nil // The same path asks again when it comes back.
            _ = self.takeROIs(to: nil)
            self.setPixels(nil, files: nil, rois: nil, firstImage: 0, level: CChar(UInt8(ascii: "i")), reset: true)
        }

        _needsNewRequest = false
    }

    private func _relativeSegmentPosition() -> CGFloat {
        switch _sectionType {
        case Int(CPRTransverseViewLeftSectionType.rawValue):
            return _curvedPath?.leftTransverseSectionPosition ?? 0
        case Int(CPRTransverseViewCenterSectionType.rawValue):
            return _curvedPath?.transverseSectionPosition ?? 0
        case Int(CPRTransverseViewRightSectionType.rawValue):
            return _curvedPath?.rightTransverseSectionPosition ?? 0
        default:
            assert(false)
        }
        return 0
    }

    @objc(_setNeedsNewRequest) public dynamic func _setNeedsNewRequest() {
        _needsNewRequest = true
        self.needsDisplay = true

        //	if (_needsNewRequest == NO) {
        //		[self performSelector:@selector(_sendNewRequestIfNeeded) withObject:nil afterDelay:0 inModes:[NSArray arrayWithObject:NSRunLoopCommonModes]];
        //	}
        //    _needsNewRequest = YES;
    }

    @objc(_sendNewRequestIfNeeded) private dynamic func _sendNewRequestIfNeeded() {
        if _needsNewRequest {
            self._sendNewRequest()
        }
    }
}

extension CPRTransverseView: PastedROIPlacement, ReconstructionROIPlane {}

// MARK: - Stenosis tool

extension CPRTransverseView {
    /// Where a point of patient space falls in this view, through the section
    /// it shows: the generated volume maps patient space to its pixels. Nil
    /// before a section is shown.
    @objc(stenosisViewPointForPatientVector:)
    public func stenosisViewPoint(forPatientVector vector: N3Vector) -> NSValue? {
        guard let volume = self.generatedVolumeData, self.curDCM != nil else { return nil }
        let pix = N3VectorApplyTransform(vector, volume.volumeTransform)
        let view = N3VectorApplyTransform(N3VectorMake(pix.x, pix.y, 0), N3AffineTransformInvert(self.viewToPixTransform()))
        return NSValue(point: NSPointFromN3Vector(view))
    }
}
