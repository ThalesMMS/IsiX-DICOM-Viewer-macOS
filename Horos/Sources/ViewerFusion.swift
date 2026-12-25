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
import Accelerate
import IsiXImaging
import IsiXPreferences

// The fusion of a 2D viewer with another, which the "blending" block of the
// former viewer did: the PET-CT fusion of the Fusion command, the fusion
// itself (-ActivateBlending:), the sheet a viewer dropped on another opens
// and what it chooses (fusion, subtraction, multiplication, division, RGB
// composition, registration, resampling, ROI copy, a fusion plug-in), the
// Fusion slider and mode, and the "Re-sync origin" of a fused series. The
// blend of the view itself is IsiXImaging's FusionBlend, which DCMView keeps;
// the origin arithmetic is FusionOriginAlignment. ViewerController keeps the
// former selectors, which come here.
//
// blendingController is assigned without retain, as before (the assign store
// of the accessor); blendedWindow is released and cleared through the retain
// setter. A message to nil answered nil, 0 or NO: the optional chains below
// answer the same. An @try is HorosObjCException.caught, and the
// code of its @finally runs after it. Messages the former code sent to an
// `id` sender (tag, selectedSegment, floatValue) are sent as Objective-C sent
// them (objcSend…). The C conversions from float to long saturate and take NaN
// to 0, as on arm64 (cLong).

/// `static int noActivateBlendingReentry` of -ActivateBlending:, shared by
/// all viewers.
@MainActor fileprivate var noActivateBlendingReentry: Int32 = 0

/// `[a isEqualToString: b]`, NO when either is nil.
fileprivate func objcIsEqualToString(_ a: String?, _ b: String?) -> Bool {
    guard let a, let b else { return false }
    return (a as NSString).isEqual(to: b)
}

/// The implementation of `selectorName` for `target`, as objc_msgSend finds it:
/// a target that does not implement the method raises when it is called
/// (through the forwarding machinery).
fileprivate func objcImplementation(_ target: AnyObject, _ selectorName: String) -> (IMP, Selector)? {
    let selector = NSSelectorFromString(selectorName)
    guard let targetClass: AnyClass = object_getClass(target),
          let implementation = class_getMethodImplementation(targetClass, selector) else { return nil }
    return (implementation, selector)
}

/// `[target selector]` of a method returning `long`/`NSInteger`; 0 for nil.
fileprivate func objcSendInteger(_ target: Any?, _ selectorName: String) -> Int {
    guard let target, let (implementation, selector) = objcImplementation(target as AnyObject, selectorName) else { return 0 }
    typealias Send = @convention(c) (AnyObject, Selector) -> Int
    return unsafeBitCast(implementation, to: Send.self)(target as AnyObject, selector)
}

/// `[target selector]` of a method returning `float`; 0 for nil.
fileprivate func objcSendFloat(_ target: Any?, _ selectorName: String) -> Float {
    guard let target, let (implementation, selector) = objcImplementation(target as AnyObject, selectorName) else { return 0 }
    typealias Send = @convention(c) (AnyObject, Selector) -> Float
    return unsafeBitCast(implementation, to: Send.self)(target as AnyObject, selector)
}

/// How the planes of the images two viewers show lie to each other.
@MainActor fileprivate func fusionPlanes(_ a: ViewerController, _ b: ViewerController, tolerance: Float) -> FusionPlanes {
    var orientA = [Float](repeating: 0, count: 9), orientB = [Float](repeating: 0, count: 9)
    a.imageView()?.curDCM?.orientation(&orientA)
    b.imageView()?.curDCM?.orientation(&orientB)
    return FusionPlanes.relation(orientA, orientB, tolerance: tolerance)
}

/// `[NSString stringWithFormat:@"%0.0f%%", (float) (value + 256.) / 5.12]`.
fileprivate func blendingPercentageString(_ value: Float) -> String {
    return String(format: "%0.0f%%", Double(Float(Double(value) + 256.0)) / 5.12)
}

/// The fusion of one 2D viewer, made for one call.
@MainActor final class ViewerFusion {
    /// Held strongly for the length of a call: forming an unowned or weak
    /// reference to an object being deallocated traps, and the viewer's
    /// teardown ends its fusion through here.
    let viewer: ViewerController
    private let preferences: any PreferenceStore
    private let registry: ViewerRegistry
    private let sync: ViewerSyncState
    /// The user asks for the fusion being made, and is told each time what it
    /// goes by; the application makes again one it undid for its own work.
    private var isRequested = false

    init(viewer: ViewerController, processGraph: ProcessGraph, preferences: any PreferenceStore) {
        self.viewer = viewer
        self.preferences = preferences
        registry = processGraph.viewerRegistry
        sync = processGraph.viewerSync
    }

    /// The tag of the sheet's Division button, the blending type it ends the
    /// sheet with: the types up to 12 were taken before it.
    static let divisionBlendingType: Int32 = 13

    /// The commands of the fusion plug-ins' menu, in the order they are shown:
    /// its first item is the heading, and a plug-in with several commands has
    /// them in a submenu.
    static func fusionCommands(in menu: NSMenu?) -> [NSMenuItem] {
        (menu?.items.dropFirst() ?? []).flatMap { $0.submenu?.items ?? [$0] }.filter { !$0.isSeparatorItem }
    }

    /// Makes the commands of the menu end the sheet, each with its own code:
    /// the tag is the place of the command in `fusionCommands`, counted from 1,
    /// negative because the positive codes are the blending types. The heading
    /// ends it with 0, which does nothing.
    static func prepareFusionCommands(in menu: NSMenu?, target: AnyObject, action: Selector) {
        let heading = menu?.items.first
        for (tag, item) in ((heading.map { [$0] } ?? []) + fusionCommands(in: menu)).enumerated() {
            item.tag = -tag
            item.target = target
            item.action = action
        }
    }

    // MARK: - Fusion

    func blendWindows(_ sender: Any!) {
        let viewersCT = registry.displayedViewers
        let viewersPET = registry.displayedViewers
        var fused = false

        if sender != nil && viewer.horos_blending != nil {
            activateBlending(nil)
            return
        }

        if sender != nil {
            // The secondary viewer does not own the link. Find its existing owner
            // before trying to create a new pair or reporting incompatibility.
            for owner in viewersCT {
                if owner.blending() === viewer {
                    owner.fusion.activateBlending(nil)
                    return
                }
            }
        }

        for vCT in viewersCT {
            if objcIsEqualToString(vCT.modality(), "CT") {
                for vPET in viewersPET {
                    if sender != nil && vCT !== viewer && vPET !== viewer { continue }
                    if vPET !== vCT {
                        if (objcIsEqualToString(vPET.modality(), "PT") || objcIsEqualToString(vPET.modality(), "NM")) && objcIsEqualToString(vPET.studyInstanceUID(), vCT.studyInstanceUID()) {
                            let a = vCT

                            if a.blending() == nil {
                                let b = vPET
                                // Two series whose positions are of different patient spaces are
                                // fused when the user asks for it, which says so, and not by themselves.
                                if sender == nil && !shareSpace(a, b) { continue }
                                // So is a series in colour, as a flattened fusion: a picture
                                // that has the PET in it, which was drawn on it again.
                                if sender == nil && (isPicture(a) || isPicture(b)) { continue }

                                // Series turned within the plane are fused when the
                                // user asks for it, which warns and offers to reorient
                                // them, and not of the application's own accord.
                                let planes = fusionPlanes(a, b, tolerance: preferences[ViewerPreferences.parallelPlaneTolerance])
                                if planes == .aligned || (planes == .turnedInPlane && sender != nil) {
                                    if a.isGantryTitled() == false && b.isGantryTitled() == false {
                                        a.imageView()?.sendSyncMessage(0)
                                        if sender != nil { a.fusion.requestBlending(b) } else { a.fusion.activateBlending(b) }

                                        fused = true
                                        if sender != nil { return }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        if fused == false && sender != nil {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("PET-CT Fusion", comment: ""),
                                            message: NSLocalizedString("This function requires two parallel series: a PT/NM series and a CT series in the same study.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    /// Whether the viewer shows colours, which are no values of a modality.
    private func isPicture(_ viewer: ViewerController) -> Bool {
        viewer.imageView()?.curDCM?.isRGB == true
    }

    /// Whether a position is one point of the patient in the two viewers: one
    /// study and frame of reference, or registered.
    private func shareSpace(_ a: ViewerController, _ b: ViewerController) -> Bool {
        a.registeredViewer() === b || b.registeredViewer() === a ||
            ViewerReferenceLines.sameThreeDWorld(destinationFrame: a.imageView()?.curDCM?.frameofReferenceUID,
                                                 sourceFrame: b.imageView()?.curDCM?.frameofReferenceUID,
                                                 destinationStudy: a.studyInstanceUID(), sourceStudy: b.studyInstanceUID(),
                                                 useFrameOfReference: preferences[ViewerPreferences.useFrameofReferenceUID])
    }

    func activateBlending(_ bC: ViewerController!) {
        if noActivateBlendingReentry > 0 {
            return
        }

        noActivateBlendingReentry += 1

        activateBlendingInside(bC)

        // @finally
        noActivateBlendingReentry -= 1
    }

    /// The fusion the user asks for, by the command or by the sheet.
    func requestBlending(_ bC: ViewerController!) {
        isRequested = true
        activateBlending(bC)
        isRequested = false
    }

    /// The body of -ActivateBlending:, under its reentry guard. The guard
    /// turns away a -ActivateBlending: that the body causes indirectly (an
    /// alert's event loop, a notification); the body's own calls, which undo
    /// this viewer's previous fusion and the other viewer's fusion with this
    /// one, come here directly: through the guard they did nothing, and two
    /// viewers could be fused with each other.
    private func activateBlendingInside(_ bC: ViewerController!) {
        if let e = HorosObjCException.caught({
            if bC === viewer { return }
            if viewer.horos_blending === bC { return }

            // The questions come first: until the user agrees, neither this
            // viewer nor the fusion it already has is changed.
            var fused = bC, acceptedSpaces: [String?]?
            if let bC {
                if let reason = viewer.fourDFusionRefusalReason(forOverlay: bC) {
                    _ = HorosAlertPanel.run(title: NSLocalizedString("PET-CT Fusion", comment: ""), message: reason,
                                            defaultButton: nil, alternateButton: nil, otherButton: nil)
                    return
                }
                if needsAgreement(with: bC) {
                    let spaces: [String?] = [viewer, bC].flatMap { [$0.studyInstanceUID(), $0.imageView()?.curDCM?.frameofReferenceUID] }
                    guard agrees(toFuse: bC, in: spaces) else { return }
                    acceptedSpaces = spaces
                }
                guard let agreed = seriesToFuse(bC) else { return }
                fused = agreed
            }

            if viewer.horos_blending != nil && fused != nil {
                activateBlendingInside(nil)
            }

            viewer.horos_imageView?.sendSyncMessage(0)

            // blendingController = bC; (not retained)
            viewer.horos_assignBlendingController(fused)
            if let fused { sync.setFusionAccepted(of: fused, over: viewer, in: acceptedSpaces) }

            if viewer.horos_blending != nil {
                NSLog("Blending Activated!")

                if viewer.horos_blending?.blending() === viewer {	// NO cross blending !
                    viewer.horos_blending?.fusion.activateBlendingInside(nil)
                }

                if objcIsEqualToString(viewer.studyInstanceUID(), viewer.horos_blending?.studyInstanceUID()) {
                    // By default, re-activate 'propagate settings'

                    TemporaryPreferenceHolds.standard.choose(true, for: ViewerPreferences.copySettings)
                }

                viewer.horos_imageView?.blending = viewer.horos_blending?.imageView()
                if let view = viewer.horos_imageView { ViewerFusedPair.settleFlips(of: view) }
                ViewerFusedPair.frame(with: viewer, fresh: isRequested, starts: isRequested)
                viewer.horos_blendingSlider?.isEnabled = true
                viewer.horos_blendingPercentage?.isEnabled = true
                viewer.horos_blendingPercentage?.stringValue = blendingPercentageString(viewer.horos_blendingSlider?.floatValue ?? 0)

                if objcIsEqualToString(viewer.horos_blending?.curCLUTMenu(), NSLocalizedString("No CLUT", comment: "")) && ((viewer.horos_blending?.pixList()?.object(at: 0) as? DCMPix)?.isRGB ?? false) == false {
                    if objcIsEqualToString(viewer.modality(), "PT") || (preferences[ViewerPreferences.petCLUTForNM] == true && objcIsEqualToString(viewer.modality(), "NM")) {
                        if objcIsEqualToString(preferences[ViewerPreferences.petCLUTMode], "B/W Inverse") {
                            viewer.applyCLUTString("B/W Inverse")
                        } else {
                            viewer.applyCLUTString(preferences[ViewerPreferences.petDefaultCLUT])
                        }
                    }
                }

                viewer.horos_imageView?.setBlendingFactor(viewer.horos_blendingSlider?.floatValue ?? 0)

                viewer.horos_blendingPopupMenu?.selectItem(withTag: preferences[ViewerPreferences.defaultPETFusion])
                viewer.horos_imageView?.blendingMode = preferences[ViewerPreferences.defaultPETFusion]
                viewer.horos_seriesView?.setBlendingMode(Int32(truncatingIfNeeded: preferences[ViewerPreferences.defaultPETFusion]))

                viewer.horos_seriesView?.activateBlending(viewer.horos_blending, blendingFactor: viewer.horos_blendingSlider?.floatValue ?? 0)

                // [backCurCLUTMenu release]; backCurCLUTMenu = 0L;
                viewer.horos_backCurCLUTMenu = nil

                if viewer.horos_blending != nil && objcIsEqualToString(preferences[ViewerPreferences.petCLUTMode], "B/W Inverse") {
                    // backCurCLUTMenu = [curCLUTMenu copy];
                    viewer.horos_backCurCLUTMenu = viewer.horos_curCLUTMenu
                    // [curCLUTMenu release]; curCLUTMenu = [[… stringForKey: @"PET Blending CLUT"] copy];
                    viewer.horos_curCLUTMenu = preferences[ViewerPreferences.petBlendingCLUT]
                }
            } else {
                // [backCurCLUTMenu release]; backCurCLUTMenu = 0L;
                viewer.horos_backCurCLUTMenu = nil

                // [curCLUTMenu release]; curCLUTMenu = [NSLocalizedString(@"No CLUT", nil) retain];
                viewer.horos_curCLUTMenu = NSLocalizedString("No CLUT", comment: "")

                viewer.horos_imageView?.blending = nil
                viewer.horos_blendingSlider?.isEnabled = false
                // The Fusion item keeps showing the percentage the slider holds,
                // dimmed like the slider, instead of a bare "-".
                viewer.horos_blendingPercentage?.isEnabled = false
                viewer.horos_blendingPercentage?.stringValue = blendingPercentageString(viewer.horos_blendingSlider?.floatValue ?? 0)
                viewer.horos_seriesView?.activateBlending(nil, blendingFactor: viewer.horos_blendingSlider?.floatValue ?? 0)
                viewer.horos_imageView?.display()
            }

            viewer.buildMatrixPreview(false)

            viewer.horos_imageView?.sendSyncMessage(0)

            viewer.applyCLUTString(viewer.horos_curCLUTMenu)
            viewer.refreshMenus()
        }) {
            _N2LogExceptionImpl(e, false, "-[ViewerController ActivateBlending:]")
        }
    }

    /// Whether the user has to agree to fuse `other` over this series: it is
    /// of another study or frame of reference, and neither registered with this
    /// one nor locked to it by hand, so one position can be two places of the patient.
    private func needsAgreement(with other: ViewerController) -> Bool {
        !shareSpace(viewer, other) && [viewer, other].contains { ($0.imageView()?.syncSeriesIndex ?? -1) == -1 }
    }

    private func agrees(toFuse other: ViewerController, in spaces: [String?]) -> Bool {
        if !isRequested && sync.isFusionAccepted(of: other, over: viewer, in: spaces) { return true }
        return HorosAlertPanel.runCritical(title: NSLocalizedString("Fusion", comment: ""),
                                           message: NSLocalizedString("These two series are of different studies or frames of reference, so the same position can be another place of the patient in each. If you continue, the fused series follows this one by position and can be out of place. You can instead perform a 'Point-based registration' to have correct alignment/orientation.", comment: "Before the fusion of two series that share no frame of reference"),
                                           defaultButton: NSLocalizedString("Continue", comment: ""),
                                           alternateButton: NSLocalizedString("Cancel", comment: ""),
                                           otherButton: nil) == HorosAlertPanel.defaultResponse
    }

    /// The series to fuse over this viewer's when `other` is asked for: itself
    /// when its planes are this viewer's, or when the user goes on although
    /// they are not; the viewer it was resampled into; nil when the user
    /// cancels or the resampling could not be done, which it has explained.
    private func seriesToFuse(_ other: ViewerController) -> ViewerController? {
        let planes = fusionPlanes(viewer, other, tolerance: preferences[ViewerPreferences.parallelPlaneTolerance])
        guard planes != .aligned else {
            viewer.displayWarningIfGantryTitled()
            other.displayWarningIfGantryTitled()
            return other
        }

        let turned = planes == .turnedInPlane
        if objcIsEqualToString(viewer.studyInstanceUID(), other.studyInstanceUID()) {
            let result = HorosAlertPanel.runCritical(title: NSLocalizedString("2D Planes", comment: ""),
                                                     message: turned
                                                        ? NSLocalizedString("These two series are turned against each other within the plane. If you continue, the fused image will be out of place, more so away from the center. You can instead 'Reorient' the series to have the same origin/orientation.", comment: "")
                                                        : NSLocalizedString("These 2D planes are not parallel. If you continue the result will be distorted. You can instead 'Reorient' the series to have the same origin/orientation.", comment: ""),
                                                     defaultButton: NSLocalizedString("Reorient & Fusion", comment: ""),
                                                     alternateButton: NSLocalizedString("Cancel", comment: ""),
                                                     otherButton: NSLocalizedString("Fusion", comment: ""))
            switch result {
            case HorosAlertPanel.defaultResponse: return viewer.resampleSeries(other, rescale: false)
            case HorosAlertPanel.otherResponse: return other
            default: return nil
            }
        }

        // From different studies.
        let result = HorosAlertPanel.runCritical(title: NSLocalizedString("2D Planes", comment: ""),
                                                 message: turned
                                                    ? NSLocalizedString("These two series are turned against each other within the plane. If you continue, the fused image will be out of place, more so away from the center. You can instead perform a 'Point-based registration' to have correct alignment/orientation.", comment: "")
                                                    : NSLocalizedString("These 2D planes are not parallel. If you continue the result will be distorted. You can instead perform a 'Point-based registration' to have correct alignment/orientation.", comment: ""),
                                                 defaultButton: NSLocalizedString("Continue", comment: ""),
                                                 alternateButton: NSLocalizedString("Cancel", comment: ""),
                                                 otherButton: nil)
        return result == HorosAlertPanel.defaultResponse ? other : nil
    }

    func endBlendingType(_ sender: Any!) {
        var blendingType = Int32(truncatingIfNeeded: objcSendInteger(sender, "tag"))

        if (sender as? NSObject)?.isKind(of: NSSegmentedControl.self) ?? false {	//Add RGB
            blendingType = Int32(truncatingIfNeeded: Int(blendingType) &+ objcSendInteger(sender, "selectedSegment"))
        }

        viewer.horos_blendingTypeWindow?.orderOutAndEndSheet(returnCode: NSApplication.ModalResponse(rawValue: Int(blendingType)))
    }

    func blendingSheetDidEnd(_ sheet: NSWindow!, returnCode: Int32, contextInfo: UnsafeMutableRawPointer!) {
        if returnCode < 0 {
            viewer.clear8bitRepresentations()

            let commands = ViewerFusion.fusionCommands(in: PluginManager.fusionPluginsMenu())
            let index = Int(returnCode.magnitude) - 1
            if commands.indices.contains(index) {
                let command = commands[index]
                if command.title == "Subtraction Angio-CT" {
                    blend(withViewer: viewer.horos_blendedWindow, blendingType: 9) // LL filter
                } else if let plugin = command.representedObject as? Bundle {
                    // By its plug-in: two of them may have a command of one title.
                    viewer.executeFilter(from: plugin, title: command.title)
                } else {
                    viewer.executeFilter(from: command.title)
                }
            }
        } else if returnCode > 0 {
            viewer.clear8bitRepresentations()
            blend(withViewer: viewer.horos_blendedWindow, blendingType: returnCode)
        }

        // [blendedWindow release]; blendedWindow = nil;
        viewer.horos_blendedWindow = nil
    }

    /// Subtracts, multiplies or divides the series by `bc`'s
    /// (ViewerSeriesArithmetic). Control combines the images in the order of
    /// the two series, wherever they lie. False when nothing was done.
    @discardableResult
    private func combineImages(with bc: ViewerController?, title: String, modifiers: NSEvent.ModifierFlags, showsFullRange: Bool = false,
                               _ operation: (DCMPix, DCMPix) -> Void) -> Bool {
        ViewerSeriesArithmetic(viewer: viewer, preferences: preferences, title: title)
            .combine(with: bc, byIndex: modifiers.contains(.control), showsFullRange: showsFullRange, operation)
    }

    func blend(withViewer bc: ViewerController!, blendingType: Int32) {
        // _blendingType = blendingType;
        viewer.horos_blendingType = blendingType

        // Read before anything is asked: the answer is an event of its own.
        let modifiers = NSApplication.shared.currentEvent?.modifierFlags ?? []
        var i = 0
        switch blendingType {
        case -1:	// PLUG-INS METHOD
            //[self executeFilter:sender];
            break

        case 1:		// Image fusion
            requestBlending(bc)

        case 2:
            // Image subtraction
            combineImages(with: bc, title: NSLocalizedString("Subtraction", comment: ""), modifiers: modifiers) { image, other in
                image.imageArithmeticSubtraction(other, absolute: modifiers.contains(.option))
            }

        case 3:		// Image multiplication
            combineImages(with: bc, title: NSLocalizedString("Multiplication", comment: ""), modifiers: modifiers) { image, other in
                image.imageArithmeticMultiplication(other)
            }

        case ViewerFusion.divisionBlendingType:		// Image division, the ratio map
            // A ratio has none of the values the window of either series was
            // set for: the full range of the ratio shows it.
            combineImages(with: bc, title: NSLocalizedString("Division", comment: ""), modifiers: modifiers, showsFullRange: true) { image, other in
                image.divide(by: other)
            }

        case 4,		// RGB Composition
             5,
             6:
            guard let bc, let times = ViewerSeriesArithmetic(viewer: viewer, preferences: preferences, title: NSLocalizedString("Fusion", comment: "")).times(with: bc) else { break }
            // The window on the screen, read before anything is converted: the
            // image shown has the window of a colour image once it is one.
            var level: Float = 0, width: Float = 0
            viewer.horos_imageView?.getWLWW(&level, &width)
            var madeColour = false
            for time in times {
                let images = viewer.horos_pixList(at: time.own), sources = bc.horos_pixList(at: time.other)
                i = 0
                while i < (images?.count ?? 0) {   // Convert all images to RGB images if necessary
                    let dstPix = images?.object(at: i) as? DCMPix
                    let wasGrey = dstPix?.isRGB == false
                    if wasGrey { dstPix?.convertToRGB(mode: 0, level: level, window: width) }
                    madeColour = madeColour || wasGrey

                    // The other series may have fewer images: the images past its
                    // end are converted and left as they are (-objectAtIndex: raised).
                    let srcPix = i < (sources?.count ?? 0) ? sources?.object(at: i) as? DCMPix : nil

                    if srcPix == nil {
                        // Nothing to compose with.
                    } else if srcPix?.pwidth != dstPix?.pwidth || srcPix?.pheight != dstPix?.pheight {
                        // The composition walks this image's buffer with the other
                        // image's size: a larger image wrote past its end. As the
                        // fusion sheet offers it only for images of one size, an
                        // image of another size is converted and left as it is.
                    } else if srcPix?.isRGB ?? false {   // Only works if srcImage is BW
                        let srcPtr = srcPix?.fImage.map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: UInt8.self) }
                        let dstPtr = dstPix?.fImage.map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: UInt8.self) }

                        var size = (srcPix?.pheight ?? 0) &* (srcPix?.pwidth ?? 0) &* 4
                        var temp: Int

                        while size > 0 {
                            size -= 1
                            temp = Int(dstPtr![size])
                            temp += Int(srcPtr![size])
                            if temp > 255 { temp = 255 }
                            dstPtr![size] = UInt8(truncatingIfNeeded: temp)
                        }
                    } else {	// BW SOURCE
                        // Convert srcImage to 8 bits

                        var srcf = vImage_Buffer(), dst8 = vImage_Buffer()

                        srcf.height = vImagePixelCount(UInt(bitPattern: srcPix?.pheight ?? 0))
                        srcf.width = vImagePixelCount(UInt(bitPattern: srcPix?.pwidth ?? 0))
                        srcf.rowBytes = (srcPix?.pwidth ?? 0) &* MemoryLayout<Float>.size
                        srcf.data = srcPix?.fImage.map { UnsafeMutableRawPointer($0) }

                        dst8.height = vImagePixelCount(UInt(bitPattern: srcPix?.pheight ?? 0))
                        dst8.width = vImagePixelCount(UInt(bitPattern: srcPix?.pwidth ?? 0))
                        dst8.rowBytes = srcPix?.pwidth ?? 0
                        // Freed after the composition below (it leaked one per image).
                        dst8.data = malloc(Int(bitPattern: UInt(bitPattern: (srcPix?.pheight ?? 0) &* (srcPix?.pwidth ?? 0))))
                        defer { free(dst8.data) }


                        let srcLevel = srcPix?.wl ?? 0, halfWidth = (srcPix?.ww ?? 0) / 2
                        vImageConvert_PlanarFtoPlanar8(&srcf, &dst8, srcLevel + halfWidth, srcLevel - halfWidth, 0)	// FLOAT TO 8 bit
                        // A MONOCHROME1 image goes in as its viewer shows it.
                        if srcPix?.displayInverted ?? false, let shades = dst8.data {
                            WindowRendering.invert(shades.assumingMemoryBound(to: UInt8.self), count: Int(dst8.width * dst8.height))
                        }

                        let srcPtr = dst8.data.map { $0.assumingMemoryBound(to: UInt8.self) }
                        let dstPtr = dstPix?.fImage.map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: UInt8.self) }
                        var size = (srcPix?.pheight ?? 0) &* (srcPix?.pwidth ?? 0)

                        switch blendingType {
                        case 4:
                            while size > 0 {
                                size -= 1
                                dstPtr![size &* 4 &+ 1] = srcPtr![size]
                            }

                        case 5:
                            while size > 0 {
                                size -= 1
                                dstPtr![size &* 4 &+ 2] = srcPtr![size]
                            }

                        case 6:
                            while size > 0 {
                                size -= 1
                                dstPtr![size &* 4 &+ 3] = srcPtr![size]
                            }

                        default:
                            break
                        }
                    }

                    // An image just made colour shows its samples as they are.
                    dstPix?.changeWLWW(wasGrey ? 127 : level, wasGrey ? 256 : width)
                    viewer.horos_imageView?.loadTextures()
                    viewer.horos_imageView?.needsDisplay = true
                    i += 1
                }
            }
            // The window the views carry to the next image they show is no longer that of the grey series.
            if madeColour {
                for case let view as DCMView in viewer.horos_seriesView?.imageViews() ?? [] {
                    view.windowLevelState.level = 127
                    view.windowLevelState.width = 256
                }
            }

        case 7:		// 2D Registration
            viewer.computeRegistration(withMovingViewer: bc)

        case 11:
            _ = viewer.resampleSeries(bc, rescale: true)

        case 12:
            _ = viewer.resampleSeries(bc, rescale: false)

        case 8:		// 3D Registration

            break

            //		#ifndef OSIRIX_LIGHT
            //		case 9: // LL
            //		{
            //			[self checkEverythingLoaded];
            //			[bc checkEverythingLoaded];
            //			if([LLScoutViewer verifyRequiredConditions:[self pixList] :[bc pixList]])
            //			{
            //				LLScoutViewer *llScoutViewer;
            //				llScoutViewer = [[LLScoutViewer alloc] initWithPixList: pixList[0] :fileList[0] :volumeData[0] :viewer :bc];
            //				[llScoutViewer showWindow:viewer];
            //			}
            //		}
            //		break;
            //		#endif

        case 10:	// Copy ROIs
            // Two series that can be related in the patient (the same frame of reference, or a
            // registration) are copied by position: each ROI goes to the image where it lies, and a
            // brush is resampled onto this series' pixels and slices (GuidedROICopy). Series that
            // cannot be related are paired image by image, below, once the user agrees to it.
            guard let source = bc, viewer.registration.allowsCopy(from: source) else { break }
            let outcome = viewer.registration.guidedCopyPlan(from: source, offsetMM: nil)
            if let plan = outcome.plan {
                let added = viewer.horosApplyGuidedCopyPlan(plan, from: bc)
                let missing = ViewerRegistrationSession.notCreated(added, of: plan)
                if added == 0 || !plan.refused.isEmpty || missing != nil {
                    let alert = NSAlert()
                    alert.messageText = NSLocalizedString("Copy ROIs between series...", comment: "")
                    alert.informativeText = plan.placements.isEmpty ? NSLocalizedString("No ROIs in this series!", comment: "") : [missing, plan.summary].compactMap { $0 }.joined(separator: "\n\n")
                    alert.runModal()
                }
                break
            }
            guard viewer.registration.allowsCopyByImageOrder(refusal: outcome.refusal) else { break }
            // One step of its own, so that Undo takes back these copies and nothing before them.
            viewer.add(toUndoQueue: "roi")

            let splash = WaitRendering(NSLocalizedString("Copy ROIs between series...", comment: ""))
            splash?.showWindow(viewer)

            let curIndex = Int32(viewer.horos_imageView?.curImage ?? 0)
            let bcCurIndex = Int32(bc?.imageView()?.curImage ?? 0)

            let count = Swift.min(viewer.pixList()?.count ?? 0, bc?.pixList()?.count ?? 0)
            var x: Int32 = 0
            while Int(x) < count {
                viewer.horos_imageView?.setIndex(Int(truncatingIfNeeded: x))
                viewer.horos_imageView?.sendSyncMessage(0)
                viewer.adjustSlider()

                bc?.imageView()?.setIndex(Int(truncatingIfNeeded: x))
                bc?.imageView()?.sendSyncMessage(0)
                bc?.adjustSlider()

                let bcRoiList = bc?.roiList()?.object(at: Int(bc?.imageView()?.curImage ?? 0)) as? [ROI] ?? []

                i = 0
                while i < bcRoiList.count {
                    // [[curROI copy] autorelease]
                    guard let curROI = bcRoiList[i].copy() as? ROI else { i += 1; continue }

                    curROI.setOriginAndSpacing(Float(viewer.horos_imageView?.curDCM?.pixelSpacingX ?? 0), Float(viewer.horos_imageView?.curDCM?.pixelSpacingY ?? 0), DCMPix.originCorrected(accordingToOrientation: viewer.horos_imageView?.curDCM))
                    viewer.horos_imageView?.roiSet(curROI)

                    (viewer.horos_roiList(at: Int(viewer.horos_curMovieIndex))?.object(at: Int(viewer.horos_imageView?.curImage ?? 0)) as? NSMutableArray)?.add(curROI)
                    i += 1
                }
                x += 1
            }

            viewer.horos_imageView?.setIndex(Int(truncatingIfNeeded: curIndex))
            viewer.horos_imageView?.sendSyncMessage(0)
            viewer.adjustSlider()

            bc?.imageView()?.setIndex(Int(truncatingIfNeeded: bcCurIndex))
            bc?.imageView()?.sendSyncMessage(0)
            bc?.adjustSlider()

            splash?.close()
            // [splash autorelease]: alive until the pool drains, as before.
            if let splash { _ = Unmanaged.passUnretained(splash).retain().autorelease() }

        default:
            NSLog("Ignoring request for unsupported blendingType: %d", blendingType)
        }
    }

    func blendingSlider(_ sender: Any!) {
        viewer.horos_imageView?.setBlendingFactor(objcSendFloat(sender, "floatValue"))

        viewer.horos_blendingPercentage?.stringValue = blendingPercentageString(objcSendFloat(sender, "floatValue"))

        viewer.horos_seriesView?.setBlendingFactor(objcSendFloat(sender, "floatValue"))
    }

    func blendingMode(_ sender: Any!) {
        viewer.horos_imageView?.blendingMode = objcSendInteger(sender, "tag")
        viewer.horos_seriesView?.setBlendingMode(Int32(truncatingIfNeeded: objcSendInteger(sender, "tag")))
    }

    // MARK: - The tile of the fused series

    /// This viewer shows its series in another of its image views: the viewers
    /// it is fused over draw that one. They kept the view of the moment of the
    /// fusion, and in a tiled window only the current view follows the
    /// synchronization: the one left behind shows the image of its place in the
    /// tiling, some slices away. Called at every zoom, pan and image change:
    /// while the view is the same, nothing is done.
    func imageViewDidChange() {
        guard let fused = viewer.horos_imageView else { return }
        for owner in registry.aliveViewers where owner !== viewer && owner._blendingController.holds(viewer) {
            owner.fusion.drawFusedSeries(in: fused)
        }
        // A tile can have flips of its own, when the settings are each image's.
        ViewerFusedPair.settleFlips(of: fused)
    }

    /// The views of this viewer draw the fused series as `fused` shows it,
    /// with the factor and the mode they have: the fused view keeps the
    /// opacity table the two make, and a new one has not got it.
    private func drawFusedSeries(in fused: DCMView) {
        guard let current = viewer.horos_imageView, let series = viewer.horos_seriesView else { return }
        var changed = false
        for case let view as DCMView in series.imageViews() ?? [] where view.blending !== fused {
            view.blending = fused
            changed = true
        }
        guard changed else { return }
        series.setBlendingMode(Int32(truncatingIfNeeded: current.blendingMode))
        series.setBlendingFactor(current.blendingFactor)
        // The new one can show another place.
        ViewerFusedPair.checkLayers(of: viewer)
    }

    // MARK: - A viewer that goes

    /// `leaving` closed its window or is being freed: none of the viewers
    /// `alive` keeps it as its fused series or as its registered one. A
    /// viewer keeps both without retaining them, and reading the fused one
    /// retains it: left pointing at a freed viewer, the field stops the
    /// application at its next reading, which the freeing of its own viewer
    /// does. The close notification is not enough: a viewer whose window
    /// closed observes nothing any more and lives on until the run loop
    /// releases it, after the viewers closed after it, and the body of
    /// -ActivateBlending: turns a call away while another one runs.
    static func forget(_ leaving: ViewerController, among alive: [ViewerController]) {
        for other in alive where other !== leaving {
            if other._blendingController.holds(leaving) {
                // A viewer on screen ends its fusion as it does when told of the close.
                if !other.horos_windowWillClose { other.activateBlending(nil) }
                if other._blendingController.holds(leaving) { other.fusion.dropFusedViewer() }
            }
            if other._registeredViewer.holds(leaving) { other.horos_assignRegisteredViewer(nil) }
        }
    }

    /// `reference` shows another series, of `newFrame` in place of
    /// `previousFrame`: none of the viewers `alive` stays registered on it
    /// when their positions no longer correspond. Kept, the relation would
    /// have them scroll together, draw each other's lines and mark each
    /// other's points whatever their studies and frames of reference.
    static func seriesChanged(in reference: ViewerController, from previousFrame: String?, to newFrame: String?, sameSeries: Bool,
                              among alive: [ViewerController]) {
        guard !ViewerReferenceLines.keepsRegistration(previousFrame: previousFrame, newFrame: newFrame, sameSeries: sameSeries) else { return }
        for other in alive where other !== reference && other._registeredViewer.holds(reference) {
            other.horos_assignRegisteredViewer(nil)
        }
    }

    /// The viewer forgets its fused series and its views stop drawing it,
    /// without the menus, the colour table and the series list an ended
    /// fusion refreshes: for a viewer whose window closed.
    private func dropFusedViewer() {
        viewer.horos_assignBlendingController(nil)
        viewer.horos_imageView?.blending = nil
        viewer.horos_blendingSlider?.isEnabled = false
        viewer.horos_blendingPercentage?.isEnabled = false
        viewer.horos_seriesView?.activateBlending(nil, blendingFactor: viewer.horos_blendingSlider?.floatValue ?? 0)
    }

    /// The viewer, which is being freed, ends its fusion. The fused viewer
    /// is read only when it is among the viewers alive: a field written from
    /// outside the fusion, by a plugin through the exported instance
    /// variable, is not known to point at one.
    func endFusionOfFreedViewer() {
        if !registry.isAlive(address: viewer._blendingController.address) {
            viewer.horos_assignBlendingController(nil)
        }
        activateBlending(nil)
    }

    // MARK: - A viewer dropped on this one

    /// Opens the sheet that asks what to do with `vc`, dropped on this viewer:
    /// fuse, subtract, multiply, divide, compose, register, resample, copy ROIs, or
    /// run a fusion plug-in. What does not apply to the two series is greyed.
    func completeDragOperation(_ vc: ViewerController!) {
        viewer.horosLoadViewerPanels()

        // First reset all controls.
        for view in viewer.horos_blendingTypeWindow?.contentView?.subviews ?? [] {
            if let control = view as? NSControl {
                control.isEnabled = true
            }
        }

        let sameStudy = viewerSameString(viewer.studyInstanceUID(), vc?.studyInstanceUID())

        // Subtraction, multiplication and division combine images of one
        // matrix. Within a study they resample a series of another matrix onto
        // this one's first. The Division button has no outlet of its own: it is
        // found by its tag.
        if (vc?.imageView()?.curDCM?.pwidth ?? 0) != (viewer.horos_imageView?.curDCM?.pwidth ?? 0) ||
           (vc?.imageView()?.curDCM?.pheight ?? 0) != (viewer.horos_imageView?.curDCM?.pheight ?? 0) {
            if sameStudy == false {
                viewer.blendingTypeMultiply?.isEnabled = false
                viewer.blendingTypeSubtract?.isEnabled = false
                (viewer.horos_blendingTypeWindow?.contentView?.viewWithTag(Int(ViewerFusion.divisionBlendingType)) as? NSControl)?.isEnabled = false
            }
            viewer.blendingTypeRGB?.isEnabled = false
        }

        if (vc?.pixList()?.object(at: 0) as? DCMPix)?.isRGB == true {
            viewer.blendingTypeRGB?.isEnabled = false
        }

        if sameStudy == false {
            viewer.blendingResample?.isEnabled = false
        }

        // Registration, Resample and Reorient interpolate between values, and
        // subtraction, multiplication and division combine them: the pixels of
        // a colour image are none. Three of the buttons have no outlet: all are
        // found by their tags, the blending types.
        if ViewerRegistrationSession.isColour(viewer) || ViewerRegistrationSession.isColour(vc) {
            for blendingType in [2, 3, Int(ViewerFusion.divisionBlendingType), 7, 11, 12] {
                (viewer.horos_blendingTypeWindow?.contentView?.viewWithTag(blendingType) as? NSControl)?.isEnabled = false
            }
        }

        // Prepare the menu of the fusion plug-ins.
        let fusionPlugins = PluginManager.fusionPluginsMenu()
        ViewerFusion.prepareFusionCommands(in: fusionPlugins, target: viewer, action: #selector(ViewerController.endBlendingType(_:)))
        viewer.blendingPlugins?.menu = fusionPlugins

        viewer.horos_blendedWindow = vc

        // What type of blending?
        if let sheet = viewer.horos_blendingTypeWindow {
            let viewer = viewer
            viewer.window?.beginSheet(sheet) { returnCode in
                viewer.blendingSheetDidEnd(viewer.horos_blendingTypeWindow, returnCode: Int32(truncatingIfNeeded: returnCode.rawValue), contextInfo: nil)
            }
        }

        sync.draggedViewer = nil
    }

    // MARK: - Re-sync origin

    /// "Re-sync origin" of a fusion whose settings are not propagated: every
    /// slice gets the spacing and origin that put it where the fused series is
    /// shown, then the views are synchronized by location.
    func reSyncOrigin() {
        guard let blending = viewer.horos_blending else {
            HorosAlertPanel.run(title: NSLocalizedString("Error", comment: ""),
                                message: NSLocalizedString("Only useful if image fusion is activated.", comment: ""),
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
            return
        }
        guard let imageView = viewer.horos_imageView,
              !preferences[ViewerPreferences.copySettings] || imageView.syncro() != Int16(syncroLOC) else {
            HorosAlertPanel.run(title: NSLocalizedString("Error", comment: ""),
                                message: NSLocalizedString("Only useful if propagate settings is OFF.", comment: ""),
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
            return
        }
        let fusedView = blending.imageView()
        let fusedSlice = fusedView?.curDCM
        let zShift = Float((fusedSlice?.sliceLocation ?? 0) - (imageView.curDCM?.sliceLocation ?? 0))

        for movie in 0..<viewer.horos_movieCount {
            for pic in viewer.horos_pixArray(movie) {
                var vectors = [Float](repeating: 0, count: 9)
                pic.orientation(&vectors)

                // The viewer's current image is one of these slices: its
                // spacing is read again for each, as it changes on the way.
                let current = imageView.curDCM
                pic.pixelSpacingX = FusionOriginAlignment.pixelSpacing(current: current?.pixelSpacingX ?? 0, fusedView: fusedView?.pixelSpacingX ?? 0,
                                                                       fusedScale: fusedView?.scaleValue ?? 0, scale: imageView.scaleValue)
                pic.pixelSpacingY = FusionOriginAlignment.pixelSpacing(current: imageView.curDCM?.pixelSpacingY ?? 0, fusedView: fusedView?.pixelSpacingY ?? 0,
                                                                       fusedScale: fusedView?.scaleValue ?? 0, scale: imageView.scaleValue)

                let fused = FusionOriginAlignment.View(
                    origin: (fusedSlice?.originX ?? 0, fusedSlice?.originY ?? 0, fusedSlice?.originZ ?? 0),
                    width: Int(fusedSlice?.pwidth ?? 0), height: Int(fusedSlice?.pheight ?? 0),
                    pixelSpacingX: fusedSlice?.pixelSpacingX ?? 0, pixelSpacingY: fusedSlice?.pixelSpacingY ?? 0,
                    viewOrigin: fusedView?.origin ?? .zero, scale: fusedView?.scaleValue ?? 0,
                    viewPixelSpacingX: fusedView?.pixelSpacingX ?? 0, viewPixelSpacingY: fusedView?.pixelSpacingY ?? 0)
                let own = FusionOriginAlignment.View(
                    origin: (pic.originX, pic.originY, pic.originZ), width: Int(pic.pwidth), height: Int(pic.pheight),
                    pixelSpacingX: pic.pixelSpacingX, pixelSpacingY: pic.pixelSpacingY,
                    viewOrigin: imageView.origin, scale: imageView.scaleValue,
                    viewPixelSpacingX: imageView.pixelSpacingX, viewPixelSpacingY: imageView.pixelSpacingY)
                let o = FusionOriginAlignment.origin((pic.originX, pic.originY, pic.originZ), vectors: vectors,
                                                     width: Int(pic.pwidth), height: Int(pic.pheight),
                                                     spacingX: pic.pixelSpacingX, spacingY: pic.pixelSpacingY,
                                                     fused: fused, view: own, zShift: zShift)
                var origin = [o.0, o.1, o.2]
                pic.setOrigin(&origin)
                pic.computeSliceLocation()
            }
        }

        TemporaryPreferenceHolds.standard.choose(true, for: ViewerPreferences.copySettings)
        imageView.setSyncro(Int16(syncroLOC))
        imageView.sendSyncMessage(0)
        // The positions of the images say now what the shift did.
        ViewerFusedPair.frame(with: viewer, fresh: false, takesShown: true)
        viewer.settingsPropagator.propagateSettings()
    }
}
