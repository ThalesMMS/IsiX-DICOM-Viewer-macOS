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
import IsiXImaging
import ObjectiveC

/// The registration of a 2D viewer with others: the series registered with
/// it, the point ROIs of a point-based registration, the resampling of another
/// viewer's series onto this one (same study: by orientation alone; otherwise
/// by three or more pairs of named points, Horn's method), and the
/// longitudinal registration and guided ROI copy on the viewer's own fusion
/// route.
///
/// The orientation transform, the points' coordinates and how the points pair
/// up are IsiXImaging's PointRegistration; its PointSetRegistration solves
/// the rigid transform and ITKTransform resamples. The viewer that owns a fused series
/// (the product of the Fusion dialog, `blendingController`) can copy that
/// series' ROIs onto its own slices by patient position: identity when both
/// share a Frame of Reference, otherwise a rigid transform solved from named
/// 2D point ROIs on both viewers. Every step goes through
/// LongitudinalRegistration.swift; ROI objects, undo and notifications stay
/// the viewer's.
///
/// Fusion plug-ins (`PluginFilter` subclasses of type `fusionFilter`, reached
/// from the same dialog through `-[PluginFilter filterImage:]` with
/// `viewerController` and its `blendingController`) can call the same
/// methods by the viewer's Objective-C selectors, which hand over to a
/// session; no plug-in binary is bundled or required.
@MainActor struct ViewerRegistrationSession {

    /// The viewer, which makes a session for each call.
    unowned let viewer: ViewerController
    /// Where the explicit comparisons of two patients are kept.
    let preferences: UserDefaults

    /// The session of another viewer, with the same preferences.
    private func of(_ other: ViewerController) -> ViewerRegistrationSession {
        ViewerRegistrationSession(viewer: other, preferences: preferences)
    }

    // MARK: - Point-based registration

    /// The point ROIs of every slice of the current movie frame, each given its
    /// slice.
    func pointROIs() -> [ROI] {
        var points: [ROI] = []
        let allROIs = viewer.roiList() as? [Any] ?? []
        let pixList = viewer.pixList() as? [Any] ?? []
        for (s, slice) in allROIs.enumerated() {
            guard let rois = slice as? [Any] else { continue }
            for case let roi as ROI in rois {
                roi.pix = s < pixList.count ? pixList[s] as? DCMPix : nil
                if roi.type == .t2DPoint {
                    points.append(roi)
                }
            }
        }
        return points
    }

    /// Resamples `movingViewer`'s series onto this one's, in a new viewer:
    /// only between volumes of the same study, whose origins are shared, so
    /// that the orientations alone give the transform.
    func resample(_ movingViewer: ViewerController?, rescale: Bool) -> ViewerController? {
        // Before the tilt is corrected: a refusal leaves both series as they are.
        guard !refusesColour(movingViewer, title: NSLocalizedString("Resampling Error", comment: "")) else { return nil }

        movingViewer?.displayWarningIfGantryTitled()
        viewer.displayWarningIfGantryTitled()

        let volumic = isVolumic(viewer), movingVolumic = movingViewer.map { isVolumic($0) } ?? false
        guard volumic && movingVolumic else {
            HorosAlertPanel.runCritical(title: NSLocalizedString("Resampling Error", comment: ""),
                                        message: NSLocalizedString("3D Resampling requires volumic data.", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return nil
        }

        guard let movingViewer, viewerIsEqualToString(viewer.studyInstanceUID(), movingViewer.studyInstanceUID()) else {
            HorosAlertPanel.runCritical(title: NSLocalizedString("Resampling Error", comment: ""),
                                        message: NSLocalizedString("Resampling is only available for series in the SAME study.", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return nil
        }

        // No translation: same origin, same study.
        var matrix = PointRegistration.orientationTransform(sensor: firstSliceOrientation(movingViewer),
                                                            model: firstSliceOrientation(viewer))

        let transform = ITKTransform(viewer: movingViewer)
        let newViewer = matrix.withUnsafeMutableBufferPointer { buffer in
            transform?.computeAffineTransform(withParameters: buffer.baseAddress, resampleOnViewer: viewer, rescale: rescale)
        }

        viewer.horos_imageView?.sendSyncMessage(0)
        viewer.adjustSlider()

        return newViewer
    }

    /// Point-based registration of `movingViewer`'s series onto this one: the
    /// point ROIs of the same name on both (at least three, as many on each,
    /// no name more than twice) give the rigid transform, and the moving series
    /// is resampled onto this one in a new viewer, which takes the place of the
    /// moving one: the fit is judged and shown before that.
    func register(moving movingViewer: ViewerController?) {
        guard !refusesColour(movingViewer, title: NSLocalizedString("Registration Error", comment: "")) else { return }

        let volumic = isVolumic(viewer), movingVolumic = movingViewer.map { isVolumic($0) } ?? false
        guard volumic && movingVolumic, let movingViewer else {
            HorosAlertPanel.runCritical(title: NSLocalizedString("Registration Error", comment: ""),
                                        message: NSLocalizedString("3D Resampling requires volumic data.", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }

        // The point ROIs of this viewer (fixed) and of the dragged one
        // (moving), ordered by name ("Point 1" < "Point 5" < "Point 21"), as
        // the viewers' -point2DList gives them.
        let byName: (ROI, ROI) -> Bool = { a, b in
            guard let first = a.name else { return false }
            return (first as NSString).compare(b.name ?? "", options: .numeric) == .orderedAscending
        }
        let models = Self.stablySorted(pointList(of: viewer), by: byName)
        let sensors = Self.stablySorted(pointList(of: movingViewer), by: byName)
        let pairing = PointRegistration.pair(model: models.map { $0.name }, sensor: sensors.map { $0.name })

        if pairing.sameNumberOfPoints && pairing.enoughPoints && pairing.namesMatch && !pairing.triplets {
            guard agreesToRegister(movingViewer) else { return }

            var modelPoints: [SIMD3<Double>] = [], sensorPoints: [SIMD3<Double>] = []
            let vectorSensor = firstSliceOrientation(movingViewer), vectorModel = firstSliceOrientation(viewer)

            for pair in pairing.pairs {
                let model = PointRegistration.rotated(Self.locationOfFirstPoint(models[pair.model]), vectorModel)
                let sensor = PointRegistration.rotated(Self.locationOfFirstPoint(sensors[pair.sensor]), vectorSensor)
                modelPoints.append(SIMD3(Double(model[0]), Double(model[1]), Double(model[2])))
                sensorPoints.append(SIMD3(Double(sensor[0]), Double(sensor[1]), Double(sensor[2])))
            }

            guard let solution = PointSetRegistration.rigid(model: modelPoints, sensor: sensorPoints) else {
                HorosAlertPanel.runCritical(title: NSLocalizedString("Point-Based Registration Error", comment: ""),
                                            message: NSLocalizedString("Check landmark positions, scale and reference frame.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                return
            }

            var matrix = PointSetRegistration.rotationAndTranslation(solution)
            let transform = ITKTransform(viewer: movingViewer)
            _ = matrix.withUnsafeMutableBufferPointer { buffer in
                transform?.computeAffineTransform(withParameters: buffer.baseAddress, resampleOnViewer: viewer)
            }

            viewer.horos_imageView?.sendSyncMessage(0)
            viewer.adjustSlider()
        }

        var errors: [String] = []
        if !pairing.sameNumberOfPoints {
            // The same number of points on both viewers.
            errors.append(NSLocalizedString("Needs same number of points on both viewers.", comment: ""))
        }
        if !pairing.enoughPoints {
            // At least 3 points on both viewers.
            errors.append(NSLocalizedString("Needs at least 3 points on both viewers.", comment: ""))
        }
        if !pairing.namesMatch {
            errors.append(NSLocalizedString("Points names must match 2 by 2.", comment: ""))
        }
        if pairing.triplets {
            errors.append(NSLocalizedString("Max. 2 points with the same name.", comment: ""))
        }
        if !errors.isEmpty {
            HorosAlertPanel.runCritical(title: NSLocalizedString("Point-Based Registration Error", comment: ""),
                                        message: errors.joined(separator: "\n"),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    /// Whether the series `other` shows has colour images. A pixel of theirs is
    /// the four bytes of a colour in the place of a value: the resampling, and
    /// any arithmetic, takes them for a number.
    static func isColour(_ other: ViewerController?) -> Bool {
        (other?.pixList() as? [Any] ?? []).contains { ($0 as? DCMPix)?.isRGB == true }
    }

    /// Refuses, and says so, to resample `movingViewer`'s series onto this one
    /// when either is in colour.
    private func refusesColour(_ movingViewer: ViewerController?, title: String) -> Bool {
        guard Self.isColour(viewer) || Self.isColour(movingViewer) else { return false }
        HorosAlertPanel.runCritical(title: title,
                                    message: NSLocalizedString("Color images cannot be resampled to another orientation.", comment: ""),
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        return true
    }

    /// The point ROIs a viewer gives through -point2DList, which a subclass or
    /// a plug-in may answer differently.
    private func pointList(of other: ViewerController) -> [ROI] {
        (other.point2DList() as? [Any] ?? []).compactMap { $0 as? ROI }
    }

    /// The order -[NSMutableArray sortUsingComparator:] gave: stable, so that
    /// points of the same name keep their order.
    private static func stablySorted(_ rois: [ROI], by ascending: (ROI, ROI) -> Bool) -> [ROI] {
        rois.enumerated().sorted { a, b in
            if ascending(a.element, b.element) { return true }
            if ascending(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Whether the series is a volume a 3D resampling can use: several
    /// regularly spaced slices, or a single one with a known orientation.
    private func isVolumic(_ other: ViewerController) -> Bool {
        let slices = other.pixList() as? [Any] ?? []
        if slices.count > 1 {
            // Both are asked, as before: -computeInterval keeps the interval it finds.
            let regular = other.isDataVolumicIn4D(true)
            let interval = other.computeInterval()
            return regular && interval != 0
        }
        var orientation = [Double](repeating: 0, count: 9)
        (slices.last as? DCMPix)?.orientationDouble(&orientation)
        return !(orientation[6] == 0 && orientation[7] == 0 && orientation[8] == 0)
    }

    /// The orientation (9 direction cosines) of the current movie frame's first slice.
    private func firstSliceOrientation(_ other: ViewerController) -> [Float] {
        var vectors = [Float](repeating: 0, count: 9)
        ((other.pixList() as? [Any])?.first as? DCMPix)?.orientation(&vectors)
        return vectors
    }

    /// The patient coordinates of the ROI's first point, at the pixel's centre.
    private static func locationOfFirstPoint(_ roi: ROI) -> [Float] {
        var location = [Float](repeating: 0, count: 3)
        let point = (roi.points as? [Any])?.first as? MyPoint
        roi.pix?.convertX(Float(point?.x ?? 0), pixY: Float(point?.y ?? 0), toDICOMCoords: &location, pixelCenter: true)
        return location
    }

    // MARK: - Series identity

    /// Series identity, shared with the registered comparison GIF.
    var seriesInstanceUID: String {
        let first = (viewer.pixList(0) as? [Any])?.first as? DCMPix
        return ViewerROIInterchange.seriesInstanceUID(of: first?.imageObj()?.series) ?? ""
    }

    /// The Frame of Reference of the first slice, or empty.
    var frameOfReferenceUID: String {
        let first = (viewer.pixList(0) as? [Any])?.first as? DCMPix
        return (first?.frameofReferenceUID as String?) ?? ""
    }

    /// Axis-aligned patient bounds of this viewer's volume, for the overlap
    /// check: the corners of its first and last slices. A single image is as
    /// thick as its slice: a box without thickness would overlap nothing.
    func volumeBounds() -> VolumeBounds? {
        guard let pixes = viewer.pixList(0) as? [Any], let first = pixes.first as? DCMPix,
              let last = pixes.last as? DCMPix else { return nil }
        var corners: [SIMD3<Float>] = []
        for pix in [first, last] {
            let width = Float(pix.pwidth), height = Float(pix.pheight)
            for (x, y) in [(Float(0), Float(0)), (width, 0), (0, height), (width, height)] {
                var d: [Float] = [0, 0, 0]
                pix.convertX(x, pixY: y, toDICOMCoords: &d, pixelCenter: false)
                corners.append(SIMD3(d[0], d[1], d[2]))
            }
        }
        if first === last {
            var orientation = [Float](repeating: 0, count: 9)
            first.orientation(&orientation)
            let half = SIMD3(orientation[6], orientation[7], orientation[8]) * Float(max(first.sliceThickness, 1) / 2)
            corners = corners.flatMap { [$0 - half, $0 + half] }
        }
        let box = FusionComparison.bounds(of: corners)
        return VolumeBounds(minimum: box.minimum, maximum: box.maximum)
    }

    // MARK: - Companions

    /// The key of the viewer's registration state, kept with the viewer.
    private static var companionsKey: UInt8 = 0

    /// The state kept with the viewer, nil once the viewer shows another
    /// series or Frame of Reference than the one it was made for.
    private var keptSession: RegistrationSession? {
        guard let kept = objc_getAssociatedObject(viewer, &Self.companionsKey) as? RegistrationSession,
              kept.isFor(seriesInstanceUID: seriesInstanceUID, frameOfReferenceUID: frameOfReferenceUID) else { return nil }
        return kept
    }

    /// What was decided here about the series `other` shows, in the Frame of
    /// Reference it shows it in.
    func registrationDecision(for other: ViewerController) -> CompanionOverlay? {
        guard let session = keptSession else { return nil }
        let companion = of(other)
        return session.decision(for: companion.seriesInstanceUID, frameOfReferenceUID: companion.frameOfReferenceUID)
    }

    func hasDecision(for other: ViewerController) -> Bool {
        registrationDecision(for: other) != nil
    }

    /// Registration state of this viewer: one companion per fused series with
    /// its own transform, blend (the Fusion panel's blend slider, normalised
    /// to 0...1) and verdict. Brought up to date with the fusion on each call.
    func companions() -> RegistrationSession {
        let session: RegistrationSession
        if let kept = keptSession {
            session = kept
        } else {
            session = RegistrationSession(baseSeriesInstanceUID: seriesInstanceUID,
                                          baseFrameOfReferenceUID: frameOfReferenceUID)
            objc_setAssociatedObject(viewer, &Self.companionsKey, session, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        guard let fused = viewer.blending() else {
            for overlay in session.companions { session.removeCompanion(overlay.seriesInstanceUID) }
            return session
        }
        // The fused series is the companion; its blend is the host's fusion
        // slider, whose value the image view keeps as its blending factor.
        let fusedSession = of(fused)
        let uid = fusedSession.seriesInstanceUID
        let slider = viewer.blendingSlider()
        let blend = FusionComparison.blend(value: Double(viewer.imageView()?.blendingFactor ?? 0),
                                           minimum: slider?.minValue ?? 0, maximum: slider?.maxValue ?? 0)
        session.addCompanion(seriesInstanceUID: uid, frameOfReferenceUID: fusedSession.frameOfReferenceUID, blend: blend)
        session.setBlend(uid, blend: blend)
        for overlay in session.companions where overlay.seriesInstanceUID != uid {
            session.removeCompanion(overlay.seriesInstanceUID)
        }
        return session
    }

    // MARK: - Landmarks

    var hasLandmarks: Bool { !pointList(of: viewer).isEmpty }

    /// The named 2D point ROIs of the current movie frame, in patient
    /// millimetres at their pixel's centre.
    private func landmarks() -> (names: [String], points: [[Double]]) {
        var names: [String] = [], points: [[Double]] = []
        for roi in pointList(of: viewer) {
            guard let pix = roi.pix, roi.type == .t2DPoint else { continue }
            var d: [Float] = [0, 0, 0]
            pix.convertX(Float(roi.rect.origin.x), pixY: Float(roi.rect.origin.y), toDICOMCoords: &d, pixelCenter: true)
            names.append(roi.name ?? "")
            points.append([Double(d[0]), Double(d[1]), Double(d[2])])
        }
        return (names, points)
    }

    /// Rigid transform from `moving`'s patient frame into this viewer's, from
    /// 2D point ROIs paired by name (at least three), with its quality: how
    /// well the points fit, and the error expected at the positions the
    /// transform is for, given in `moving`'s patient frame or in this one's.
    func landmarkRegistration(with moving: ViewerController, movingTargets: [SIMD3<Double>] = [],
                              fixedTargets: [SIMD3<Double>] = []) -> LandmarkRegistrationResult {
        let movingSession = of(moving)
        let fixed = landmarks(), other = movingSession.landmarks()
        return LandmarkRegistration.solve(fixedNames: fixed.names, fixedPoints: fixed.points,
                                          movingNames: other.names, movingPoints: other.points,
                                          movingBounds: movingSession.volumeBounds(), fixedBounds: volumeBounds(),
                                          movingTargets: movingTargets, fixedTargets: fixedTargets)
    }

    /// Whether to resample `moving`'s series by its points, which replaces it:
    /// a fit the guided copy would reject is refused with its numbers, and any
    /// other is shown, with the point that fits worst, for the user to go on
    /// or cancel.
    private func agreesToRegister(_ moving: ViewerController) -> Bool {
        let result = landmarkRegistration(with: moving)
        guard result.isUsable, let quality = result.quality else {
            HorosAlertPanel.runCritical(title: NSLocalizedString("Point-Based Registration Error", comment: ""),
                                        message: String(format: NSLocalizedString("The landmark registration was rejected: %@", comment: ""),
                                                        result.rejectionReason),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return false
        }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Register the series by these points?", comment: "Title of the question asked before a series is resampled by pairs of points")
        let numbers = String(format: NSLocalizedString("%ld points, RMS error %.2f mm, largest error %.2f mm at the point “%@”.", comment: "The fit of a point-based registration: number of points, residuals, name of the worst point"),
                             quality.landmarkCount, quality.rmsMM, quality.maxMM, quality.worstLandmark ?? "")
        alert.informativeText = ([numbers] + quality.reasons).joined(separator: "\n")
            + "\n\n" + NSLocalizedString("The dragged series is resampled onto this one, and the result takes its place.", comment: "What a point-based registration does")
        alert.addButton(withTitle: NSLocalizedString("Register", comment: "Button: align a series with another"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Identity for a shared Frame of Reference, else the landmark solution;
    /// nil with the reason when neither is available or the fit is rejected.
    /// The fit is judged at the source's ROIs, `rois` when the caller has them
    /// already. The companions record the outcome.
    func transform(from source: ViewerController?, rois: ROIInterchangeSeries? = nil) -> (transform: RegistrationTransform?, refusal: String?) {
        guard let source else {
            return (nil, NSLocalizedString("No fused series. Fuse a series onto this viewer first (Fusion dialog).", comment: ""))
        }
        let sourceSession = of(source)
        let base = frameOfReferenceUID, other = sourceSession.frameOfReferenceUID
        let session = companions()
        let uid = sourceSession.seriesInstanceUID
        if !base.isEmpty && base == other {
            session.reset(uid)
            return (RegistrationTransform.identity, nil)
        }
        let result = landmarkRegistration(with: source, movingTargets: GuidedROICopy.positions(of: rois ?? source.interchangeSeries(includingROIs: true)))
        let transform = session.transform(for: uid, result: result)
        if let refusal = result.refusal {
            return (nil, String(format: NSLocalizedString("The series have different frames of reference and the landmark registration was refused: %@", comment: ""), refusal))
        }
        guard let transform else {
            return (nil, String(format: NSLocalizedString("The landmark registration was rejected: %@", comment: ""),
                                result.rejectionReason))
        }
        return (transform, nil)
    }

    // MARK: - Patient comparison

    /// Non-nil when the two viewers show different patients (or the same ID
    /// under different names) and no explicit comparison of these two studies
    /// is stored: the two studies, one per line, for the confirmation.
    func patientComparisonPending(with other: ViewerController) -> String? {
        let a = viewer.currentStudy(), b = other.currentStudy()
        let idA = a?.patientID ?? "", idB = b?.patientID ?? "", nameA = a?.name ?? "", nameB = b?.name ?? ""
        let studyA = a?.studyInstanceUID ?? "", studyB = b?.studyInstanceUID ?? ""
        if !PatientComparisonSelection.requiresExplicitChoice(patientA: idA, nameA: nameA, patientB: idB, nameB: nameB) { return nil }
        if PatientComparisonSelection.find(in: preferences, studyA: studyA, patientA: idA,
                                           studyB: studyB, patientB: idB) != nil { return nil }
        return String(format: "%@ (%@) [%@]\n%@ (%@) [%@]", nameA, idA, studyA, nameB, idB, studyB)
    }

    /// Stores the explicit choice of these two studies as a comparison pair.
    func confirmPatientComparison(with other: ViewerController) {
        let a = viewer.currentStudy(), b = other.currentStudy()
        PatientComparisonSelection(firstPatientID: a?.patientID ?? "", firstStudyInstanceUID: a?.studyInstanceUID ?? "",
                                   secondPatientID: b?.patientID ?? "", secondStudyInstanceUID: b?.studyInstanceUID ?? "",
                                   confirmedAt: Date())?.store(in: preferences)
    }

    /// Asks for the explicit comparison of two patients before ROIs go from
    /// `source` to this viewer, and keeps the answer; true at once when it is
    /// not needed or was given before.
    func allowsCopy(from source: ViewerController) -> Bool {
        guard let pending = patientComparisonPending(with: source) else { return true }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Compare two different patients?", comment: "")
        alert.informativeText = String(format: NSLocalizedString("The other series belongs to another patient. Confirm the comparison of these two studies explicitly; they are never matched by name:\n%@", comment: "Question before ROIs are copied between two viewers whose patients differ; then the two studies, one per line"), pending)
        alert.addButton(withTitle: NSLocalizedString("Compare", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        if alert.runModal() != .alertFirstButtonReturn { return false }
        confirmPatientComparison(with: source)
        return true
    }

    /// Whether to pair two series by the order of their images, which says
    /// nothing of where they lie in the patient, after `refusal`, the reason
    /// they cannot be paired by position.
    func allowsCopyByImageOrder(refusal: String?) -> Bool {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Copy ROIs by image order?", comment: "Title of the question asked when two series cannot be related by patient position")
        alert.informativeText = String(format: NSLocalizedString("%@\n\nThe ROIs cannot be placed by patient position. By image order, those of image 1 go to image 1, those of image 2 to image 2, and so on: they can land at another level of the patient.", comment: "The reason the series cannot be related, then what copying by image order does"), refusal ?? "")
        alert.addButton(withTitle: NSLocalizedString("Copy by Image Order", comment: "Button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Guided copy

    /// Plans the copy of every ROI of `source` onto this viewer's slices, or
    /// nil with the reason the transform was refused.
    func guidedCopyPlan(from source: ViewerController?, offsetMM: [Double]?) -> (plan: GuidedCopyPlan?, refusal: String?) {
        let rois = source?.interchangeSeries(includingROIs: true)
        let outcome = transform(from: source, rois: rois)
        guard let transform = outcome.transform, let rois else { return (nil, outcome.refusal) }
        let plan = GuidedROICopy.plan(source: rois,
                                      target: viewer.interchangeSeries(includingROIs: false),
                                      transform: transform, offsetMM: offsetMM ?? [0, 0, 0])
        return (plan, nil)
    }

    /// What a Length's payload says of the image of `pixes` nearest the
    /// patient point `point`, the one its end is placed on.
    private static func nearestReference(to point: [Double], in pixes: [Any]) -> [AnyHashable: Any] {
        let numbers = point.map { NSNumber(value: $0) }
        var nearest: (pix: DCMPix, depth: Double)?
        for case let pix as DCMPix in pixes {
            var depth = 0.0
            _ = HorosVolumeLengthROI.projectPoint(numbers, pix: pix, depth: &depth)
            if depth.isFinite, abs(depth) < (nearest?.depth ?? .infinity) { nearest = (pix, abs(depth)) }
        }
        return HorosVolumeLengthROI.reference(for: nearest?.pix) ?? [:]
    }

    /// The ROIs of a slice the interchange export would write, in its order:
    /// record j of a plan's source slice is ROI j here.
    private func interchangeableROIs(movie: Int, slice: Int) -> [ROI] {
        guard movie >= 0, movie < Int(viewer.maxMovieIndex()), let pixes = viewer.pixList(movie) as? [Any],
              slice >= 0, slice < pixes.count, let pix = pixes[slice] as? DCMPix else { return [] }
        let slices = viewer.roiList(movie) as? [Any] ?? []
        let rois = slice < slices.count ? (slices[slice] as? [Any] ?? []) : []
        return rois.compactMap { $0 as? ROI }.filter { ViewerROIInterchange.takesRecord($0, image: slice) && viewer.interchangeROI(for: $0, pix: pix) != nil }
    }

    /// Creates the placed ROIs (new objects, with their provenance in the
    /// comments) under one undo entry; `place` puts each in the list of its
    /// movie frame and slice, false when that list is missing. Returns how
    /// many were added.
    func applyGuidedCopyPlan(_ plan: GuidedCopyPlan?, from source: ViewerController?,
                             place: (ROI, _ movie: Int, _ slice: Int) -> Bool) -> Int {
        guard let plan, let source, !plan.placed.isEmpty else { return 0 }
        let sourceSession = of(source)
        var batch = FollowUpJournal.CopyBatch(from:source,to:viewer)
        let previous = viewer.horos_undoQueue?.lastObject as? ViewerUndoState
        viewer.add(toUndoQueue: "roi")
        let snapshot = viewer.horos_undoQueue?.lastObject as? ViewerUndoState
        // Deselect as part of this same step. Another snapshot here would
        // separate the restored images from the derived link's inverse.
        ViewerROIEdits.selectAll(false,in:viewer,recordUndo:false)
        var added = 0
        for placement in plan.placed {
            let sources = sourceSession.interchangeableROIs(movie: placement.sourceTemporalIndex, slice: placement.sourceImageIndex)
            guard placement.sourceROIIndex >= 0, placement.sourceROIIndex < sources.count,
                  placement.targetTemporalIndex >= 0, placement.targetTemporalIndex < Int(viewer.maxMovieIndex()),
                  let targetPixes = viewer.pixList(placement.targetTemporalIndex) as? [Any],
                  placement.targetImageIndex >= 0, placement.targetImageIndex < targetPixes.count,
                  let sourcePixes = source.pixList(placement.sourceTemporalIndex) as? [Any],
                  placement.sourceImageIndex >= 0, placement.sourceImageIndex < sourcePixes.count,
                  let sourcePix = sourcePixes[placement.sourceImageIndex] as? DCMPix,
                  let targetPix = targetPixes[placement.targetImageIndex] as? DCMPix,
                  let record = source.interchangeROI(for: sources[placement.sourceROIIndex], pix: sourcePix) else { continue }
            if record.typeCode == Int(ToolMode.tPlain.rawValue) {
                // The mask as the plan resampled it for this image.
                guard let mask = placement.mask else { continue }
                record.brushOriginX = Int(llround(placement.rect.origin.x))
                record.brushOriginY = Int(llround(placement.rect.origin.y))
                record.brushWidth = Int(placement.rect.size.width)
                record.brushHeight = Int(placement.rect.size.height)
                record.brushMask = mask
            } else if record.hasRect {
                record.rect = placement.rect
            } else {
                record.points = placement.points.map { NSValue(point: NSPoint(x: $0[0], y: $0[1])) }
            }
            if let comments = record.comments, !comments.isEmpty {
                record.comments = comments + "\n" + placement.provenance
            } else {
                record.comments = placement.provenance
            }
            if record.volumeLength != nil || record.volumePath != nil {
                // A measurement in the patient is registered on its time
                // point, which shows it on every image, as a drawn one is.
                guard let series = targetPix.imageObj()?.series?.seriesDICOMUID, let frame = targetPix.frameofReferenceUID,
                      let payload = GuidedROICopy.copiedPayload(of: record, placement: placement, series: series, frameOfReference: frame,
                                                               references: placement.patientPoints.map { Self.nearestReference(to: $0, in: targetPixes) }) else { continue }
                if record.volumePath != nil { record.volumePath = payload } else { record.volumeLength = payload }
                guard let roi = viewer.roi(fromInterchangeROI: record, pix: targetPix) as? HorosVolumeLengthROI else { continue }
                viewer.add(roi, movieIndex: placement.targetTemporalIndex)
                added += 1
                continue
            }
            guard let roi = viewer.roi(fromInterchangeROI: record, pix: targetPix),
                  place(roi, placement.targetTemporalIndex, placement.targetImageIndex) else { continue }
            batch?.add(from:source,roi:sources[placement.sourceROIIndex],pix:sourcePix,
                       to:viewer,copy:roi,targetPix:targetPix,placement:placement,plan:plan)
            added += 1
        }
        if let batch, !batch.copies.isEmpty {
            batch.apply(undo:false)
            if snapshot !== previous { snapshot?.restoreAssociations = { batch.apply(undo:$0) } }
        }
        if let view = viewer.imageView() {
            view.setIndex(view.curImage)
            view.needsDisplay = true
        }
        return added
    }

    /// What to tell the user of a copy that created `added` ROIs, fewer than
    /// `plan` placed; nil when it created them all.
    static func notCreated(_ added: Int, of plan: GuidedCopyPlan) -> String? {
        let planned = plan.placed.count
        guard added < planned else { return nil }
        return String(format: NSLocalizedString("ROIs that could not be created on this series: %ld of %ld.", comment: "After ROIs are copied between series: how many are missing, of how many the preview placed"),
                      planned - added, planned)
    }

    // MARK: - Copy ROIs from Fused Series

    /// Adds "Copy ROIs from Fused Series..." to the ROI menu after the JSON
    /// export item; the item goes to the first responder, the front 2D viewer.
    static func installMenuItems() {
        ViewerController.installCTSyncMenu()
        let action = #selector(ViewerController.copyROIsFromFusedSeries(_:))
        guard let menu = NSApp.mainMenu, menu.horosItem(sending: action) == nil else { return }
        guard let anchor = menu.horosItem(sending: #selector(ViewerController.roiExportInterchange(_:))) else {
            NSLog("Registration: ROI export menu item not found; guided copy item not installed")
            return
        }
        let item = NSMenuItem(title: NSLocalizedString("Copy ROIs from Fused Series...", comment: ""),
                              action: action, keyEquivalent: "")
        item.target = nil // first responder: the front 2D viewer
        anchor.menu.insertItem(item, at: anchor.menu.index(of: anchor.item) + 1)
        anchor.menu.insertItem(withTitle: NSLocalizedString("CT lesion follow-up", comment: ""),
                               action: #selector(ViewerController.compareCTLesions(_:)),
                               keyEquivalent: "", at: anchor.menu.index(of: anchor.item) + 2)
    }

    /// An alert with this title and text, run modally.
    private func runAlert(_ informativeText: String) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Copy ROIs from Fused Series", comment: "")
        alert.informativeText = informativeText
        alert.runModal()
    }

    /// The offset typed in the three fields; nil, and said, when one is not a number.
    private func offset(_ texts: [String]) -> [Double]? {
        let typed = FusionComparison.offset(texts, locale: .current)
        if typed == nil {
            TypedNumber.refuse(texts.first { FusionComparison.offset([$0], locale: .current) == nil } ?? "")
        }
        return typed
    }

    /// The menu item's dialog: the confirmation of a comparison of two
    /// patients, the preview of the plan (quality, algorithm, placements,
    /// refusals), a manual offset in millimetres, then one undoable copy
    /// through the viewer's -horosApplyGuidedCopyPlan:fromViewer:.
    func copyROIsFromFusedSeries() {
        guard let source = viewer.blending() else {
            runAlert(NSLocalizedString("No fused series. Fuse a series onto this viewer first (Fusion dialog).", comment: ""))
            return
        }
        guard allowsCopy(from: source) else { return }
        var offsetMM: [Double] = [0, 0, 0]
        // What the fields show, as it was typed: the number a field would write
        // for an offset can be another, and the copy would not be the previewed one.
        var texts = ["0", "0", "0"]
        while true {
            let outcome = guidedCopyPlan(from: source, offsetMM: offsetMM)
            guard var plan = outcome.plan else {
                runAlert(outcome.refusal ?? "")
                return
            }
            let overlay = companions().companion(of(source).seriesInstanceUID)
            let quality = overlay?.quality?.summary
                ?? NSLocalizedString("Shared frame of reference: identity transform, no registration estimated.", comment: "")
            let alert = NSAlert()
            alert.messageText = String(format: NSLocalizedString("Copy %lu ROI(s) by patient position?", comment: ""), plan.placed.count)
            alert.informativeText = "\(quality)\n\(plan.transform.algorithmDescription) \(plan.transform.version)\n\n\(plan.summary)"
            let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 48))
            let label = NSTextField(frame: NSRect(x: 0, y: 26, width: 320, height: 18))
            label.stringValue = NSLocalizedString("Manual offset in target millimetres (x, y, z):", comment: "")
            label.isEditable = false
            label.isBordered = false
            label.drawsBackground = false
            accessory.addSubview(label)
            let fields = (0..<3).map { i -> NSTextField in
                let field = NSTextField(frame: NSRect(x: CGFloat(i * 108), y: 0, width: 100, height: 22))
                field.stringValue = texts[i]
                accessory.addSubview(field)
                return field
            }
            alert.accessoryView = accessory
            alert.addButton(withTitle: NSLocalizedString("Copy", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Preview with Offset", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
            let response = alert.runModal()
            guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else { return }
            texts = fields.map(\.stringValue)
            // Not a number: the dialog comes back with what was typed.
            guard let finalOffset = offset(texts) else { continue }
            if response == .alertSecondButtonReturn {
                offsetMM = finalOffset
                continue
            }
            if finalOffset != offsetMM {
                guard let replanned = guidedCopyPlan(from: source, offsetMM: finalOffset).plan else { return }
                plan = replanned
            }
            let added = viewer.horosApplyGuidedCopyPlan(plan, from: source)
            NSLog("Guided ROI copy: %ld ROI(s) added, %lu refused", added, plan.refused.count)
            if let missing = Self.notCreated(added, of: plan) { runAlert(missing) }
            return
        }
    }
}
