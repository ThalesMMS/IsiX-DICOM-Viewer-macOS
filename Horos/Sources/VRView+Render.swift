/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit
import IsiXVolumeRendering
import QuartzCore
import IsiXPreferences

// The frames of VRView and how they reach the screen: the frame's cycle
// (-drawRect:, its render and the first frame's completion), the renders
// without a frame (-render, -renderBlendedVolume), the Metal layer the picture
// is presented in and the size VTK's window is told, the 2D layer over it,
// stereo, the low-resolution frame, the view's frame and the Metal hook of the
// VTK adapter. A Swift extension of the class, with the same selectors.
//
// The @try of -horosRenderFrame is HorosObjCException, with the same failed
// frame.

extension VRView {

    // MARK: - The hidden view

    /// The view of a 3D MPR or of a curved MPR, whose window is never shown:
    /// it holds the camera and the volume, and the planes are made by Metal or
    /// read from the ray caster after -render. It draws no frame of its own
    /// accord. A change of the time shown, of the level of detail or of the
    /// mode asked for one, which prepared and cast the whole volume on the CPU
    /// for nobody to see. What reads the volume or a picture of it asks for it
    /// (-render, -renderBlendedVolume, -horosEnsureData8), and the ray caster
    /// takes the time shown then, once.
    @nonobjc final var horosIsHiddenRenderer: Bool { horos_controller?.style() == "noNib" }

    /// The frame of a hidden view, for a reader of the frame itself, as a
    /// capture in 8 bits. -render leaves the renderer without drawing.
    @nonobjc func drawHiddenFrame() {
        horos_vtk.setRendererDraws(true)
        draw(bounds)
    }

    // MARK: - Renders

    @objc(render)
    func render() {
        // This renders without going through drawRect:, which is the only place
        // that used to start the interactor. Ask for the window first, and stop if
        // there is none: the alternative is a context that belongs to nothing.
        if !prepareRenderWindow() {
            return
        }

        horos_vtk.castVolumeImageFused(false)
        horos_volumeAwaitsCast = false
    }

    @objc(renderBlendedVolume)
    func renderBlendedVolume() {
        if !prepareRenderWindow() {
            return
        }

        horos_vtk.castVolumeImageFused(true)
        horos_fusedAwaitsCast = false
    }

    @objc(displayVTKError)
    func displayVTKError() {
        if !horos_alertDisplayed {
            horos_alertDisplayed = true

            NSLog("C++ Exception during drawRect... not enough memory?")

            HorosAlertPanel.run(title: NSLocalizedString("Not enough memory", comment: ""),
                                message: NSLocalizedString("Cannot use the 3D engine.\r\rClose other studies or open a smaller series. Nothing was reduced silently.", comment: ""),
                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)

            window?.performClose(self)
        }
    }

    // MARK: - The frame

    public override func draw(_ aRect: NSRect) {
        // The window can keep the view, and have it displayed, after its
        // controller closed and was released.
        guard horosCanDrawFrame else { return }

        if VRView.horos_drawLock == nil { VRView.horos_drawLock = NSRecursiveLock() }

        minimumStep = 0

        // The frame's cycle: the first frame's preparation, the render's
        // outcome and the completion. An exception of the render fails the
        // frame in horosRenderFrame.
        let frame = VRFrameCycle.begin(firstFrame: self.horos_firstTime)
        self.horos_firstTime = false

        if frame.render(succeeded: self.horosRenderFrame(), errorShown: self.horos_alertDisplayed) {
            self.perform(#selector(self.displayVTKError), with: nil, afterDelay: 0.1)
        }

        frame.finish()

        self.horos_hasChanged = true
    }

    /// The frame's drawing: the line measurements projected on the volume, the
    /// orientation text and VTK's render, stereo included. NO when VTK threw
    /// during the render, which the VTK adapter catches.
    func horosRenderFrame() -> Bool {
        // An Objective-C exception on the way fails the frame too, as the C++
        // catch-all that wrapped it did.
        var rendered = true
        if HorosObjCException.caught({
            self.updateLineMeasurementProjections()
            self.computeOrientationText()
            self.updateTiltMark()

            if self.prepareRenderWindow() {
                rendered = (try? self.horos_vtk.renderWindow()) != nil
            }
        }) != nil {
            return false
        }
        return rendered
    }

    func displayLowRes() {
        let vtk = horos_vtk
        vtk.setVolumeMinimumImageSampleDistance(horos_LOD * lowResLODFactor)
        vtk.setBlendingMinimumImageSampleDistance(horos_LOD * lowResLODFactor)

        if needsDisplay {
            display()
        }

        vtk.setVolumeMinimumImageSampleDistance(horos_LOD)
        vtk.setBlendingMinimumImageSampleDistance(horos_LOD)
    }

    @objc(imageSampleDistance)
    func imageSampleDistance() -> Float {
        let vtk = horos_vtk
        if vtk.hasVolumeMapper {
            return Float(vtk.rayCastImageInfoFused(false).sampleDistance)
        } else {
            return 0
        }
    }

    @objc(blendingImageSampleDistance)
    func blendingImageSampleDistance() -> Float {
        let vtk = horos_vtk
        if vtk.hasBlendingMapper {
            return Float(vtk.rayCastImageInfoFused(true).sampleDistance)
        } else {
            return 0
        }
    }

    // MARK: - Presentation without OpenGL

    @objc(renderer)
    public override func renderer() -> UnsafeMutableRawPointer? {
        prepareHiddenVolumeForHandle()
        return horos_vtk.rendererHandle
    }

    @objc(renderWindow)
    public override func renderWindow() -> UnsafeMutableRawPointer? {
        prepareHiddenVolumeForHandle()
        return horos_vtk.renderWindowHandle
    }

    @objc(getVTKRenderWindow)
    func getVTKRenderWindow() -> UnsafeMutableRawPointer? { renderWindow() }

    public override var wantsUpdateLayer: Bool { true }

    public override var isOpaque: Bool { true }

    /// A hidden view draws only its first frame, which makes the renderer's
    /// light and ends the opening of the view.
    public override func updateLayer() {
        guard !horosIsHiddenRenderer || horos_firstTime else { return }
        draw(bounds)
    }

    // The frame is drawn by Metal into a layer of its own, the first of the view's
    // layer: the overlay's text and graphics are above it.
    func horosPictureLayer() -> CAMetalLayer? {
        guard let host = layer else { return nil }
        var picture = (horos_horosPresenter as? VRPresenter)?.layer
        if picture == nil {
            let created = CAMetalLayer()
            created.device = PlanarHostRenderer.device
            // Shown with the transaction that shows the overlay, so the two never
            // show different frames.
            created.presentsWithTransaction = true
            created.isOpaque = true
            created.anchorPoint = .zero
            created.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
            guard let presenter = VRPresenter(layer: created) else { return nil }
            presenter.beginningFrame = { [weak self] in self?.volumeQuality.begin() }
            presenter.presentationHandler = { [weak self] in
                guard let self, self.horosCanDrawFrame, self.horos_controller?.volumeView === self,
                      self.horos_controller?.style() != "noNib" else { return nil }
                return self.volumeQuality.submission(in: self)
            }
            horos_horosPresenter = presenter
            // HorosVRPresenter draws for the adapter (VTKAdapterDrawing.h).
            horos_vtk.setPresenter(presenter as AnyObject as? IsiXVTKFramePresenter)
            picture = created
        }
        guard let picture else { return nil }
        if picture.superlayer !== host || host.sublayers?.first !== picture {
            picture.removeFromSuperlayer()
            host.insertSublayer(picture, at: 0)
        }
        return picture
    }

    // VTK's window measured the view in pixels whenever it was asked; this one
    // is told, whenever the view's size or scale changes, and before a render.
    @objc(prepareRenderWindow) @discardableResult
    func prepareRenderWindow() -> Bool {
        // The view's frame is set by NSView's initializer, before the adapter exists.
        guard let vtk = horos_vtkIfAny else { return false }
        let scale: CGFloat = hostBackingScale > 0 ? hostBackingScale
            : (window?.backingScaleFactor ?? 0) > 0 ? window!.backingScaleFactor : 1
        var size = window != nil ? convertToBacking(bounds.size) : bounds.size
        let stereo = horos_horosStereo as? StereoPresentation
        // The two eyes side by side render at half the width each.
        if let stereo { size = stereo.renderSize(forBacking: size) }
        let width = max(1, Int32(truncatingIfNeeded: lround(Double(size.width))))
        let height = max(1, Int32(truncatingIfNeeded: lround(Double(size.height))))
        // For text actors, the DPI as vtkCocoaGLView set it.
        vtk.setWindowWidth(width, height: height, dpi: lround(72.0 * Double(scale)))
        guard let window else { return false }

        if let picture = horosPictureLayer() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.contentsScale = scale
            picture.frame = bounds
            // OpenGL put its bytes on the screen untouched, which is what a layer in
            // the screen's own colour space does.
            if let space = window.colorSpace?.cgColorSpace, picture.colorspace !== space {
                picture.colorspace = space
            }
            CATransaction.commit()
            let drawable = CGSize(width: CGFloat(width), height: CGFloat(height))
            if !picture.drawableSize.equalTo(drawable) {
                picture.drawableSize = drawable
            }
            stereo?.layout(picture: picture, bounds: bounds, scale: scale, renderSize: drawable)
        }
        return true
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let previous = frame.size, resized = newSize != previous
        super.setFrameSize(newSize)
        _ = prepareRenderWindow()
        // The layers stretch the last frame, text included, over the new size
        // until another is drawn. While the size is being dragged that would cast
        // the volume at every step: the frame comes with the end of the drag.
        if resized && !inLiveResize { needsDisplay = true }
        if resized && horosCanDrawFrame { updateViewSizeText(from: previous) }
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        needsDisplay = true
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        _ = prepareRenderWindow()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        _ = prepareRenderWindow()
        needsDisplay = true
    }

    // Mouse moves reach the view whether or not it has the focus, as with
    // vtkCocoaGLView's tracking area.
    public override func updateTrackingAreas() {
        for area in trackingAreas where (area.owner as AnyObject?) === self && area.options.contains(.mouseMoved) {
            removeTrackingArea(area)
        }
        let moves = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                   owner: self, userInfo: nil)
        addTrackingArea(moves)
        super.updateTrackingAreas()
    }

    // MARK: - The view's frame

    @objc(setFrame:rescaleLine:)
    func setFrame(_ r: NSRect, rescaleLine rescale: Bool) {
        if horos_controller?.style() != "noNib" {
            adaptLine2D(toResize: r, before: frame, cameraZoom: 1.0)
        }

        super.frame = r
    }

    public override var frame: NSRect {
        get { super.frame }
        set { setFrame(newValue, rescaleLine: false) }
    }

    @objc(ViewFrameDidChangeNotification:)
    func viewFrameDidChangeNotification(_ note: Notification) {
        horos_vtk.placeWindowText(belowTop: 15)
    }

    // NSView's -print:.
    public override func printView(_ sender: Any?) {
        bestRenderingMode = true

        _ = horos_controller?.perform(NSSelectorFromString("print:"), with: sender)
    }

    @objc(drawImage:inBounds:)
    func drawImage(_ image: NSImage?, inBounds rect: NSRect) {
        var rect = rect
        // We synchronise to make sure we're not drawing in two threads
        // simultaneously.

        NSColor.black.set()
        rect.fill()

        if let image {
            let imageBounds = NSRect(origin: .zero, size: image.size)
            let scaledHeight = Float(rect.width * imageBounds.height)
            let scaledWidth = Float(rect.height * imageBounds.width)

            if scaledHeight < scaledWidth {
                // rect is wider than image: fit height
                let horizMargin = Float(rect.width - CGFloat(scaledWidth) / imageBounds.height)
                rect.origin.x += CGFloat(horizMargin) / 2.0
                rect.size.width -= CGFloat(horizMargin)
            } else {
                // rect is taller than image: fit width
                let vertMargin = Float(rect.height - CGFloat(scaledHeight) / imageBounds.width)
                rect.origin.y += CGFloat(vertMargin) / 2.0
                rect.size.height -= CGFloat(vertMargin)
            }

            image.draw(in: rect, from: imageBounds, operation: .sourceOver, fraction: 1.0)
        }
    }

    @objc(squareView:)
    func squareView(_ sender: Any?) {
        let viewSize = processGraph.preferences[VolumeRenderingPreferences.vrDefaultViewSize]
        if viewSize == 1 { return }

        var selfFrame = window?.contentView?.frame ?? .zero

        selfFrame.size.height -= 30

        var newFrame = selfFrame
        let beforeFrame = selfFrame

        var border = CConversion.int(Double(selfFrame.size.height - 1))

        if CGFloat(border) > selfFrame.size.width { border = CConversion.int(Double(selfFrame.size.width)) }

        if viewSize == 2 { border = 512 }
        if viewSize == 3 { border = 768 }

        newFrame.size.width = CGFloat(border)
        newFrame.size.height = CGFloat(border)

        newFrame.origin.x = CGFloat(CConversion.int((Double(beforeFrame.size.width) - Double(border)) / 2))
        newFrame.origin.y = CGFloat(CConversion.int(10 + (Double(beforeFrame.size.height) - Double(border)) / 2))

        frame = newFrame

        window?.display()
    }

    // MARK: - Stereo

    @objc(horosSetStereoMode:)
    func horosSetStereoMode(_ requested: Int) {
        var stereo = horos_horosStereo as? StereoPresentation
        if stereo == nil {
            let created = StereoPresentation(view: self)
            horos_horosStereo = created
            // Not retained by the block: the view turns it off before it goes.
            created.turnOff = { [unowned(unsafe) self] in self.horosSetStereoMode(StereoMode.off.rawValue) }
            stereo = created
        }
        let mode = stereo!.switchTo(StereoMode(rawValue: requested) ?? .off)
        horos_vtk.setStereoMode(mode.rawValue, eyePresenter: stereo!.eyePresenter.map { $0 as AnyObject as? IsiXVTKFramePresenter } ?? nil)
        _ = prepareRenderWindow()
        needsDisplay = true
    }

    /// The window of the view closes: the two screens that show its content go
    /// with it, and with them what kept this view alive.
    func horosLeaveScreensAsWindowCloses() {
        guard horosStereoMode() == StereoMode.twoScreens.rawValue else { return }
        (horos_horosStereo as? StereoPresentation)?.windowCloses = true
        horosSetStereoMode(StereoMode.off.rawValue)
    }

    @objc(horosStereoMode)
    func horosStereoMode() -> Int {
        return (horos_horosStereo as? StereoPresentation)?.mode.rawValue ?? StereoMode.off.rawValue
    }

    // The Stereo menu: its items' tags are the modes; the toolbar button, which
    // is not a menu item, switches red/blue on and off.
    @objc(SwitchStereoMode:)
    func switchStereoMode(_ sender: Any?) {
        var mode = horosStereoMode() == StereoMode.off.rawValue ? StereoMode.redBlue.rawValue : StereoMode.off.rawValue
        let item = sender as? NSMenuItem
        if let item {
            mode = item.tag
        }
        horosSetStereoMode(mode)
        if let item {
            for other in item.menu?.items ?? [] where other.tag >= StereoMode.off.rawValue && other.tag <= StereoMode.oneScreen.rawValue {
                other.state = other.tag == horosStereoMode() ? .on : .off
            }
        }
    }

    // The eyes change sides: VTK's eye angle changes sign.
    @objc(invertedSides:)
    func invertedSides(_ sender: Any?) {
        let vtk = horos_vtk
        let inverted = vtk.cameraEyeAngle >= 0
        vtk.cameraEyeAngle = (inverted ? -1 : 1) * abs(vtk.cameraEyeAngle)
        if let sender = sender as? NSObject, sender.responds(to: #selector(setter: NSButton.state)) {
            sender.setValue(NSNumber(value: (inverted ? NSControl.StateValue.on : .off).rawValue), forKey: "state")
        }
        needsDisplay = true
    }

    @objc(horosSetStereoScreenHeight:distance:eyeSeparation:)
    func horosSetStereoScreenHeight(_ height: Double, distance: Double, eyeSeparation separation: Double) {
        let vtk = horos_vtk
        let sign: Double = vtk.cameraEyeAngle < 0 ? -1 : 1
        vtk.cameraViewAngle = StereoPresentation.viewAngle(screenHeight: height, distance: distance)
        vtk.cameraEyeAngle = sign * StereoPresentation.eyeAngle(separation: separation, distance: distance)
        needsDisplay = true
    }

    // MARK: - 2D layer

    // The 2D layer without VTK drawing it: the text actors, the 2D actors and
    // the orientation cube stay VTK objects that hold what to show, and the
    // overlay draws them over the volume (SceneOverlay.swift). The VTK adapter hides
    // them from VTK's render and hands them back after it.

    @objc(horosObserveOverlay)
    func horosObserveOverlay() {
        // Not retained by the block: the view forgets the observer before it goes.
        do {
            try horos_vtk.observeOverlay(handler: { [unowned(unsafe) self] _ in self.horosDrawOverlay() })
        } catch {
            NSLog("---- VRView: the 2D layer is not drawn: %@", error as NSError)
        }
    }

    @objc(horosForgetOverlay)
    func horosForgetOverlay() {
        horos_vtk.forgetOverlay()
    }

    /// Draws the view's visible 2D actors and the orientation cube in the overlay.
    @objc(horosDrawOverlay)
    func horosDrawOverlay() {
        // In stereo, the cube and the orientation letters go away, as they did
        // from the original stereo mode.
        let stereo = horosStereoMode() != 0
        HorosSceneOverlay.draw(horos_vtk.overlayFrameHidingOrientationLetters(stereo, cube: horos_orientationCubeShown && !stereo,
                                                                         picked: horos_display3DPoints ? horos_picked3DPoint : nil),
                          on: self)
    }

    // MARK: - The VTK adapter's Metal hook

    // The adapter has checked that the mapper is the view's, or the fused
    // series', and that the renderer is the view's.
    func horosRenderMetalImageFused(_ fused: Bool) -> Bool {
        volumeQuality.includesVolume = true
        // The MPR's hidden view is on the CPU engine; it asks for Metal plane by
        // plane, in volume rendering mode.
        let mprPlane = horos_controller?.style() == "noNib"
        // The mapper and volume being rendered: the snapshots read the view's own.
        if !(mprPlane ? !horosMPRVolumeMetal() : engine != 2), let scene = horos_vtk.renderingScene(),
           horosRenderMetalImage(in: scene, fused: fused, mprPlane: mprPlane) {
            return true
        }
        // VTK's CPU mapper draws this frame, and it reads the 16-bit copy.
        horosEnsureData8()
        return false
    }
}

/// A sibling of the picture, outside the frame texture and annotation
/// overlay used for copying, printing and exporting the image.
@MainActor final class VolumeQualityIndicator {
    var includesVolume = false
    var quality = VolumeFrameQuality()
    private var display = VolumePresentation()
    private var badge: CATextLayer?

    func begin() {
        includesVolume = false
        quality = VolumeFrameQuality()
    }

    func submission(in view: VRView) -> @MainActor @Sendable () -> Void {
        if includesVolume {
            let requested = Double(view.lod())
            quality.include(imageDistance: Double(view.imageSampleDistance()), requested: requested)
            if view.horosHasBlendingVolume {
                let fused = view.horos_vtk.rayCastImageInfoFused(true)
                quality.include(imageDistance: fused.sampleDistance, requested: requested)
            }
        }
        let frame = display.submit(quality)
        return { [weak self, weak view] in
            guard let self, let view, self.display.present(frame) else { return }
            self.update(in: view, quality: frame.quality)
        }
    }

    private func update(in view: VRView, quality: VolumeFrameQuality) {
        guard let layer = view.layer else { return }
        var parts: [String] = []
        func add(_ label: String, _ factor: Double) {
            if factor > 1 {
                parts.append(factor >= 1.01 ? label + String(format: " ×%.3g", factor) : label)
            }
        }
        add(NSLocalizedString("Image preview", comment: ""), quality.imageFactor)
        add(NSLocalizedString("Coarse sampling", comment: ""), quality.stepFactor)
        if quality.refining { parts.append(NSLocalizedString("Refining", comment: "")) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard !parts.isEmpty else {
            badge?.removeFromSuperlayer()
            badge = nil
            return
        }
        let text = "  " + parts.joined(separator: " · ") + "  "
        let message = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                                                                    .foregroundColor: NSColor.white])
        let label = badge ?? CATextLayer()
        label.name = "VolumeFrameQuality"
        label.alignmentMode = .center
        label.truncationMode = .end
        label.contentsScale = layer.contentsScale
        label.string = message
        label.backgroundColor = NSColor.black.withAlphaComponent(0.68).cgColor
        label.cornerRadius = 4
        let width = min(ceil(message.size().width), layer.bounds.width)
        label.frame = CGRect(x: floor(layer.bounds.midX - width / 2),
                             y: layer.isGeometryFlipped ? 12 : layer.bounds.height - 29, width: width, height: 17)
        label.autoresizingMask = [.layerMinXMargin, .layerMaxXMargin, layer.isGeometryFlipped ? .layerMaxYMargin : .layerMinYMargin]
        if label.superlayer !== layer { layer.addSublayer(label) }
        badge = label
    }
}
