//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation
import Testing
@testable import IsiXImaging

@Suite struct SettingsPropagationTests {

    static let axial: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    static let coronal: [Float] = [1, 0, 0, 0, 0, -1, 0, 1, 0]

    static let everything = SettingsPropagation.Preferences(
        propagates: true, copiesWindowLevel: true, copiesZoom: true, copiesPan: true, copiesRotation: true,
        alwaysPropagatesZoom: false, parallelPlaneTolerance: 0.01)

    static func viewer(level: Float = 40, width: Float = 400, scale: Float = 2, origin: CGPoint = CGPoint(x: 10, y: 10),
                       rotation: Float = 90, pixelSpacing: Double = 0.5, rect: CGRect? = CGRect(x: 0, y: 0, width: 100, height: 100),
                       modality: String? = "CT", isRGB: Bool = false, suv: Bool = false, subtraction: Bool = false,
                       colourTable: String? = "No CLUT", orientation: [Float] = axial, keeps: Bool = false,
                       study: String? = "1.2", movieIndex: Int = 0, maxMovieIndex: Int = 0,
                       hasView: Bool = true, lock: CGPoint? = nil, zoomPan: CGPoint = .zero,
                       lockZoomPan: CGPoint = .zero, mr: SettingsPropagation.MRSignal? = nil, isMask: Bool = false,
                       otherValues: Bool = false, patient: SeriesLoadRules.Patient? = nil) -> SettingsPropagation.Viewer {
        SettingsPropagation.Viewer(
            windowLevel: hasView ? WindowLevelState(level: level, width: width) : nil,
            viewport: hasView ? ViewportState(scale: scale, origin: origin, rotation: rotation) : nil,
            pixelSpacing: pixelSpacing, image: rect.map { SettingsPropagation.Image(rect: $0, hasOrigin: true) },
            isRGB: isRGB, suvConverted: suv, modality: modality, subtraction: subtraction, colourTable: colourTable,
            orientation: orientation, keepsSettingsInSeries: keeps, studyInstanceUID: study,
            movieIndex: movieIndex, maxMovieIndex: maxMovieIndex, seriesLockPan: lock, zoomPanOffset: zoomPan,
            lockZoomPanOffset: lockZoomPan, mrSignal: mr, isMask: isMask, hasOtherValues: otherValues,
            patient: patient)
    }

    /// Every setting but the zoom, which each viewer keeps.
    static let zoomKept: SettingsPropagation.Preferences = {
        var preferences = everything
        preferences.copiesZoom = false
        return preferences
    }()

    static func plan(_ source: SettingsPropagation.Viewer, _ target: SettingsPropagation.Viewer,
                     preferences: SettingsPropagation.Preferences = everything, registered: Bool = false,
                     navigator: Bool = false, delta: CGPoint? = CGPoint(x: 1, y: 2)) -> PropagationPlan {
        SettingsPropagation(source: source, target: target, registered: registered, navigatorShown: navigator,
                            originDelta: delta, preferences: preferences).plan()
    }

    @Test func everythingGoesBetweenParallelImagesOfOneStudy() {
        let plan = Self.plan(Self.viewer(), Self.viewer(level: 50, width: 300, scale: 1, origin: .zero, rotation: 0, pixelSpacing: 1))
        #expect(plan == PropagationPlan(window: WindowLevelState(level: 40, width: 400), scale: 4,
                                        origin: CGPoint(x: 12, y: 6), rotation: 90))
    }

    /// Two oblique series of one plane whose cosines differ by rounding: the
    /// cosine of their normals' angle is a little over 1.
    @Test func zoomPanAndRotationGoBetweenSeriesOfOnePlaneWrittenWithOtherDecimals() {
        let (a, b) = ViewGeometryTests.samePlane
        func oriented(_ cosines: [Float], _ n: SIMD3<Float>) -> [Float] { cosines + [n.x, n.y, n.z] }
        let one = oriented([1, 0, 0, 0, 0.916715, 0.399541], a)
        let other = oriented([0.961624, 0.251519, 0.109622, -0.27437, 0.881536, 0.384208], b)
        for (source, target) in [(one, other), (other, one)] {
            let plan = Self.plan(Self.viewer(orientation: source),
                                 Self.viewer(scale: 1, origin: .zero, rotation: 0, pixelSpacing: 1, orientation: target))
            #expect(plan == PropagationPlan(scale: 4, origin: CGPoint(x: 12, y: 6), rotation: 90))
        }
    }

    @Test func theSameWindowIsNotSetAgain() {
        #expect(Self.plan(Self.viewer(), Self.viewer()).window == nil)
    }

    @Test func windowLevelGoesBetweenImagesOfOneKind() {
        func rule(_ a: String?, _ b: String?, rgb: Bool = false, suv: Bool = false, subtraction: Bool = false) -> Bool {
            SettingsPropagation(source: Self.viewer(modality: a), target: Self.viewer(modality: b, isRGB: rgb, suv: suv, subtraction: subtraction),
                                registered: false, navigatorShown: false, originDelta: nil, preferences: Self.everything).windowLevelPropagates
        }
        #expect(rule("CT", "CT"))
        #expect(!rule("CT", "MR"))
        #expect(!rule("CT", "CT", rgb: true))
        #expect(!rule("CT", "CT", subtraction: true))
        #expect(!rule("CR", "CR"))
        #expect(!rule("NM", "NM"))
        #expect(rule("PT", "PT"))
        #expect(!rule("PT", "PT", suv: true))
        #expect(!rule(nil, nil))
        // Another kind of image keeps its window; another colour table too.
        #expect(Self.plan(Self.viewer(), Self.viewer(level: 1, modality: "MR")).window == nil)
        #expect(Self.plan(Self.viewer(), Self.viewer(level: 1, colourTable: "PET")).window == nil)
        #expect(Self.plan(Self.viewer(colourTable: nil), Self.viewer(level: 1, colourTable: nil)).window == nil)
    }

    @Test func theWindowOfAMaskAndThatOfItsSeriesStayApart() {
        let series = Self.viewer(), mask = Self.viewer(level: 0.5, width: 1, isMask: true)
        let given = Self.plan(mask, series), taken = Self.plan(series, mask)
        #expect(given.window == nil && taken.window == nil)
        #expect(given.scale == 2 && taken.scale == 2)
        #expect(Self.plan(Self.viewer(level: 0.4, width: 2, isMask: true), mask).window == WindowLevelState(level: 0.4, width: 2))
    }

    /// A normalized series, a map: its window is for its own values. The zoom,
    /// the pan and the rotation go on.
    @Test func theWindowOfOtherValuesStaysWithThem() {
        let series = Self.viewer(), map = Self.viewer(level: 1, width: 2, scale: 1, origin: .zero, rotation: 0, otherValues: true)
        for (source, target) in [(map, series), (series, map), (map, Self.viewer(otherValues: true))] {
            #expect(Self.plan(source, target).window == nil)
        }
        let given = Self.plan(map, series), expected = Self.plan(Self.viewer(level: 1, width: 2, scale: 1, origin: .zero, rotation: 0), series)
        #expect(expected.window != nil && given.scale != nil && given.origin != nil)
        #expect(given.scale == expected.scale && given.origin == expected.origin && given.rotation == expected.rotation)
        // Two masks have the same 0 and 1.
        #expect(Self.plan(Self.viewer(level: 0.4, width: 2, isMask: true, otherValues: true),
                          Self.viewer(level: 0.5, width: 1, isMask: true, otherValues: true)).window != nil)
    }

    /// Every way a window goes (a study opened, a drag, another image or series)
    /// asks this rule: the chest of one patient in its lung window took the
    /// head of another out of its brain window, and stored that with it.
    @Test func theWindowStaysWithItsPatientUnlessTheSeriesAreLocked() {
        let one = SeriesLoadRules.Patient(uid: "ONE-1-19500101", id: "1"), two = SeriesLoadRules.Patient(uid: "TWO-2-19600101", id: "2")
        func taken(_ patient: SeriesLoadRules.Patient?, _ other: SeriesLoadRules.Patient?, study: String = "1.3",
                   lock: CGPoint? = nil, otherLock: CGPoint? = nil) -> [WindowLevelState?] {
            let head = Self.viewer(level: 40, width: 400, lock: lock, patient: patient)
            let chest = Self.viewer(level: -600, width: 1500, study: study, lock: otherLock, patient: other)
            return [Self.plan(head, chest).window, Self.plan(chest, head).window]
        }
        let both = [WindowLevelState(level: 40, width: 400), WindowLevelState(level: -600, width: 1500)]
        #expect(taken(one, two) == [nil, nil])
        // One patient: the same study, another one, and the name written otherwise under one Patient ID.
        #expect(taken(one, one, study: "1.2") == both)
        #expect(taken(one, one) == both)
        #expect(taken(one, SeriesLoadRules.Patient(uid: "ONE^A-1-19500101", id: "1")) == both)
        #expect(taken(one, two, study: "1.2") == both)
        // Two patients whose series the user locked, both of them.
        #expect(taken(one, two, lock: .zero, otherLock: .zero) == both)
        #expect(taken(one, two, lock: .zero) == [nil, nil])
        #expect(taken(one, two, otherLock: .zero) == [nil, nil])
        // A patient that is not known is not told from another.
        #expect(taken(one, nil) == both)
        #expect(taken(one, SeriesLoadRules.Patient(uid: nil, id: nil)) == both)
        // The zoom and the rotation go on between patients as before.
        let rest = Self.plan(Self.viewer(patient: one), Self.viewer(level: 1, scale: 1, origin: .zero, rotation: 0, study: "1.3", patient: two))
        #expect(rest == PropagationPlan(scale: 2, rotation: 90))
    }

    @Test func theWindowGoesBetweenMRImagesOfComparableSignalOnly() {
        func signal(_ tr: String? = "550", _ te: String? = "9.1", _ type: String? = "ORIGINAL\\PRIMARY\\M\\ND") -> SettingsPropagation.MRSignal {
            SettingsPropagation.MRSignal(repetitionTime: tr, echoTime: te, imageType: type)
        }
        func taken(_ a: SettingsPropagation.MRSignal?, _ b: SettingsPropagation.MRSignal?, study: String? = "1.2") -> [WindowLevelState?] {
            let one = Self.viewer(level: 100, width: 200, modality: "MR", mr: a)
            let other = Self.viewer(level: 1500, width: 3000, modality: "MR", study: study, mr: b)
            return [Self.plan(one, other).window, Self.plan(other, one).window]
        }
        let both = [WindowLevelState(level: 100, width: 200), WindowLevelState(level: 1500, width: 3000)]
        // Before and after the contrast agent: one protocol run twice.
        #expect(taken(signal(), signal()) == both)
        #expect(taken(signal(), signal("552.5", " 9.10 ", "original\\PRIMARY\\M\\ND\\")) == both)
        // Another weighting.
        #expect(taken(signal(), signal("550", "102")) == [nil, nil])
        #expect(taken(signal(), signal("4000", "9.1")) == [nil, nil])
        // A diffusion image and its ADC repeat the times.
        #expect(taken(signal("6800", "79", "ORIGINAL\\PRIMARY\\DIFFUSION\\NONE\\ND"),
                      signal("6800", "79", "DERIVED\\PRIMARY\\DIFFUSION\\ADC\\ND")) == [nil, nil])
        // Another study, and images that do not say.
        #expect(taken(signal(), signal(), study: "1.3") == [nil, nil])
        #expect(taken(signal(), nil) == [nil, nil])
        #expect(taken(nil, nil) == [nil, nil])
        for lacking in [signal(nil), signal("550", nil), signal("550", "9.1", nil), signal("0"), signal("550", "9.1", " ")] {
            #expect(taken(lacking, lacking) == [nil, nil])
        }
        // The zoom, the pan and the rotation go on as before.
        let rest = Self.plan(Self.viewer(modality: "MR", mr: signal()), Self.viewer(level: 1, scale: 1, origin: .zero, rotation: 0, modality: "MR"))
        #expect(rest == PropagationPlan(scale: 2, origin: CGPoint(x: 12, y: 6), rotation: 90))
    }

    @Test func zoomAndPan() {
        #expect(SettingsPropagation.scale(0, pixelSpacing: 1, otherPixelSpacing: 2) == nil)
        #expect(SettingsPropagation.scale(2, pixelSpacing: 0.5, otherPixelSpacing: 1) == 4)
        #expect(SettingsPropagation.scale(2, pixelSpacing: 0, otherPixelSpacing: 1) == 2)
        #expect(SettingsPropagation.pan(CGPoint(x: 10, y: 10), delta: CGPoint(x: 1, y: 2), scale: 2) == CGPoint(x: 12, y: 6))
        // A view without a scale hands on no zoom.
        #expect(Self.plan(Self.viewer(scale: 0), Self.viewer(scale: 3)).scale == nil)
    }

    /// The views' scales and pans are in pixels of their screens: a Retina one has two in a point.
    @Test func theZoomAndThePanAreAsLargeInPointsOnAScreenOfAnotherDensity() throws {
        func on(_ backingScale: Double, _ viewer: SettingsPropagation.Viewer) -> SettingsPropagation.Viewer {
            var viewer = viewer
            viewer.backingScale = backingScale
            return viewer
        }
        // An image of 512 pixels fitted to 850 points of a Retina screen fills as much of an ordinary one, and back.
        let retina = on(2, Self.viewer(scale: 1700.0 / 512, origin: CGPoint(x: 60, y: -20)))
        let ordinary = on(1, Self.viewer(scale: 850.0 / 512, origin: CGPoint(x: 30, y: -10)))
        for (source, target) in [(retina, ordinary), (ordinary, retina)] {
            let plan = Self.plan(source, target, delta: .zero)
            #expect(plan.scale == target.viewport?.scale && plan.origin == target.viewport?.origin)
            // Another pixel spacing, and images apart: the same point of the patient, by the plan between two like screens.
            let coarse = on(target.backingScale, Self.viewer(scale: 1, origin: .zero, pixelSpacing: 1.25))
            let moved = Self.plan(source, coarse)
            let alike = Self.plan(source, on(source.backingScale, coarse))
            let ratio = target.backingScale / source.backingScale
            let scale = try #require(alike.scale), other = try #require(alike.origin)
            #expect(moved.scale == Float(ratio) * scale)
            #expect(moved.origin == CGPoint(x: other.x * ratio, y: other.y * ratio))
            // Between two like screens, of whatever density, the plan is the former one.
            let former = SettingsPropagation(source: source, target: on(source.backingScale, coarse), registered: false, navigatorShown: false,
                                             originDelta: CGPoint(x: 1, y: 2), preferences: Self.everything)
            #expect(alike == Self.formerPlan(former))
        }
        // Series of two studies locked where the user aligned them: panned 20 points, the other goes 20 points along.
        let locked = on(2, Self.viewer(scale: 4, origin: CGPoint(x: 40, y: 0), lock: .zero))
        let follower = on(1, Self.viewer(scale: 1, origin: .zero, study: "1.3", lock: .zero))
        let follow = Self.plan(locked, follower)
        #expect(follow.scale == 2 && follow.origin == CGPoint(x: 20, y: 0))
        // Each keeping its zoom, the pan goes at the other's.
        #expect(Self.plan(locked, follower, preferences: Self.zoomKept).origin == CGPoint(x: 10, y: 0))
        // A density that is not known counts as the same.
        #expect(Self.plan(on(0, retina), ordinary, delta: .zero).scale == retina.viewport?.scale)
    }

    @Test func theSmallestScaleFitsEveryContent() {
        // Two breasts, 170 and 215 mm high, at 0.07 mm in windows of one size:
        // each fitted to its own content, the smaller one looked 26 % larger.
        let fits: [(scale: Float, pixelSpacing: Double)] = [(0.418, 0.07), (0.331, 0.07), (0.9, 0.14)]
        let scales = SettingsPropagation.openingScales(fits) ?? []
        #expect(scales == [0.331, 0.331, 0.662])
        for (scale, fit) in zip(scales, fits) { #expect(scale <= fit.scale) }
        // The zoom that goes on between them at the first drag changes nothing.
        #expect(SettingsPropagation.scale(scales[1], pixelSpacing: 0.07, otherPixelSpacing: 0.14) == scales[2])
        #expect(SettingsPropagation.openingScales([(0.4, 0.07), (0.3, 0)]) == nil, "no pixel spacing")
        #expect(SettingsPropagation.openingScales([(0.4, 0.07), (0, 0.07)]) == nil)
    }

    @Test func windowsOfOneStudyAndModalityOpenAtOneScale() {
        func shares(_ target: SettingsPropagation.Viewer, _ change: (inout SettingsPropagation.Preferences) -> Void = { _ in }) -> Bool {
            var preferences = Self.everything
            change(&preferences)
            return SettingsPropagation(source: Self.viewer(modality: "MG"), target: target, registered: false, navigatorShown: false,
                                       originDelta: nil, preferences: preferences).sharesOpeningScale
        }
        let other = Self.viewer(scale: 3, modality: "MG")
        #expect(shares(other))
        #expect(!shares(other) { $0.propagates = false })
        #expect(!shares(other) { $0.copiesZoom = false })
        #expect(!shares(Self.viewer(modality: "MG", study: "1.3")))
        #expect(!shares(Self.viewer(modality: "CR")))
        #expect(!shares(Self.viewer(pixelSpacing: 0, modality: "MG")))
        #expect(!shares(Self.viewer(modality: "MG", orientation: Self.coronal)))
        #expect(shares(Self.viewer(modality: "MG", orientation: Self.coronal)) { $0.alwaysPropagatesZoom = true })
        // Images without an orientation go as parallel, as in the zoom that goes on.
        let flat = [Float](repeating: 0, count: 9)
        #expect(SettingsPropagation(source: Self.viewer(modality: "MG", orientation: flat), target: Self.viewer(modality: "MG", orientation: flat),
                                    registered: false, navigatorShown: false, originDelta: nil, preferences: Self.everything).sharesOpeningScale)
    }

    @Test func eachSettingFollowsItsPreference() {
        var preferences = Self.everything
        preferences.copiesWindowLevel = false
        preferences.copiesZoom = false
        preferences.copiesPan = false
        preferences.copiesRotation = false
        #expect(Self.plan(Self.viewer(), Self.viewer(level: 1, scale: 1, rotation: 0), preferences: preferences) == PropagationPlan())
        preferences = Self.everything
        preferences.propagates = false
        #expect(Self.plan(Self.viewer(movieIndex: 2, maxMovieIndex: 4), Self.viewer(level: 1, maxMovieIndex: 4), preferences: preferences)
                == PropagationPlan(movieIndex: 2))
    }

    @Test func zoomPanAndRotationNeedParallelPlanes() {
        let plan = Self.plan(Self.viewer(), Self.viewer(level: 1, scale: 1, rotation: 0, orientation: Self.coronal))
        #expect(plan == PropagationPlan(window: WindowLevelState(level: 40, width: 400)))
        // Unless the zoom always goes on.
        var preferences = Self.everything
        preferences.alwaysPropagatesZoom = true
        let zoom = Self.plan(Self.viewer(), Self.viewer(scale: 1, pixelSpacing: 1, orientation: Self.coronal), preferences: preferences)
        #expect(zoom == PropagationPlan(scale: 4))
        // A viewer without slices has a null normal: it is never parallel to one with slices, always to another without.
        #expect(Self.plan(Self.viewer(), Self.viewer(rotation: 0, orientation: [])).rotation == nil)
        #expect(Self.plan(Self.viewer(orientation: Array(repeating: 0, count: 9)), Self.viewer(rotation: 0, orientation: [])).rotation == 90)
    }

    @Test func aFusedSeriesIsFramedAsTheImageUnderItWhateverThePreferences() throws {
        // A CT of 500 mm in 512 pixels and a PET of 4.07 mm, each fitted to its own content on opening.
        let ct = Self.viewer(scale: 1.7843, origin: CGPoint(x: 0, y: 45), rotation: 0, pixelSpacing: 500.0 / 512)
        let pet = Self.viewer(scale: 6.0062, origin: CGPoint(x: 0, y: 36), rotation: 15, pixelSpacing: 4.07, modality: "PT")
        func pair(_ preferences: SettingsPropagation.Preferences, orientation: [Float] = Self.axial) -> SettingsPropagation {
            var pet = pet
            pet.orientation = orientation
            return SettingsPropagation(source: ct, target: pet, registered: false, navigatorShown: false,
                                       originDelta: CGPoint(x: 10, y: 20), preferences: preferences)
        }
        func framing(_ preferences: SettingsPropagation.Preferences, orientation: [Float] = Self.axial) -> ViewportState? {
            pair(preferences, orientation: orientation).fusedFraming()
        }
        var nothing = Self.everything
        nothing.propagates = false
        for preferences in [Self.everything, Self.zoomKept, nothing] {
            let framed = try #require(framing(preferences))
            #expect(abs(framed.scale - 7.4362) < 0.001 && framed.rotation == 0)
            #expect(abs(framed.origin.x - 17.843) < 0.001 && abs(framed.origin.y - (45 - 35.686)) < 0.001)
        }
        // With the zoom, the pan and the rotation going on it is what a zoom gives, and the click that follows moves nothing.
        let plan = Self.plan(ct, pet, delta: CGPoint(x: 10, y: 20)), framed = try #require(framing(Self.everything))
        #expect(plan.scale == framed.scale && plan.origin == framed.origin && plan.rotation == framed.rotation)
        // Shifted by hand, in pixels of its image: as far at any zoom, and the other way round from the PET to the CT.
        let shift = CGPoint(x: 3, y: -2), shifted = try #require(pair(nothing).fusedFraming(shift: shift))
        #expect(abs(shifted.origin.x - framed.origin.x - 3 * CGFloat(framed.scale)) < 0.001 && abs(shifted.origin.y - framed.origin.y + 2 * CGFloat(framed.scale)) < 0.001)
        var back = pair(nothing)
        back.target.viewport = shifted
        let read = try #require(back.fusedShift)
        #expect(abs(read.x - 3) < 0.001 && abs(read.y + 2) < 0.001)
        (back.source, back.target, back.originDelta) = (back.target, back.source, CGPoint(x: -10 * (500.0 / 512) / 4.07, y: -20 * (500.0 / 512) / 4.07))
        let under = try #require(back.fusedFraming(shift: shift, sourceIsFused: true))
        #expect(abs(under.scale - 1.7843) < 0.001 && abs(under.origin.x) < 0.001 && abs(under.origin.y - 45) < 0.001)
        // A pan of the PET goes on to the CT by default, and shifts it when the pan is kept to each viewer.
        #expect(pair(Self.everything).fusedPanGoesOn && !pair(nothing).fusedPanGoesOn && pair(nothing).isPlaced)
        // Planes that cross have no scale in common.
        #expect(framing(Self.everything, orientation: Self.coronal) == nil)
        // Without a spacing the size is given by hand while the zoom is kept; the zoom that goes on gives one of its own.
        var uncalibrated = pet
        uncalibrated.pixelSpacing = 0
        func byHand(_ preferences: SettingsPropagation.Preferences) -> ViewportState? {
            SettingsPropagation(source: ct, target: uncalibrated, registered: false, navigatorShown: false, originDelta: .zero,
                                preferences: preferences).fusedFraming(shift: CGPoint(x: 1, y: 0))
        }
        #expect(byHand(nothing)?.scale == 6.0062 && byHand(Self.zoomKept)?.scale == 6.0062 && byHand(Self.everything)?.scale == ct.viewport?.scale)
        #expect(byHand(nothing)?.origin == CGPoint(x: CGFloat(Float(6.0062)), y: 45))
    }

    @Test func twoStudiesFusedStartOnOnePlaceOfThePatient() throws {
        // Each fitted to its own content, which sets the two windows 50 mm apart.
        let ct = Self.viewer(scale: 2, origin: CGPoint(x: 30, y: 45), rotation: 0, pixelSpacing: 1)
        let pet = Self.viewer(scale: 6, origin: CGPoint(x: -70, y: 36), rotation: 0, pixelSpacing: 4, modality: "PT", study: "1.3")
        func pair(_ ct: SettingsPropagation.Viewer, _ pet: SettingsPropagation.Viewer, registered: Bool = false,
                  preferences: SettingsPropagation.Preferences = Self.everything) -> SettingsPropagation {
            SettingsPropagation(source: ct, target: pet, registered: registered, navigatorShown: false, originDelta: CGPoint(x: 10, y: 20), preferences: preferences)
        }
        // The pan of the CT moved by the way between the two centres, 10 and 20 of its pixels.
        for preferences in [Self.everything, Self.zoomKept] {
            let framed = try #require(pair(ct, pet, preferences: preferences).fusedFraming())
            #expect(framed.scale == 8 && framed.origin == CGPoint(x: 50, y: 5))
        }
        // The pan does not go on between the two, so the one made in the PET is a shift; what they were apart is one too.
        #expect(!pair(ct, pet).fusedPanGoesOn && !pair(ct, pet).isPlaced)
        let apart = try #require(pair(ct, pet).fusedShift), kept = try #require(pair(ct, pet).fusedFraming(shift: apart))
        #expect(abs(kept.origin.x + 70 * 8 / 6) < 0.001 && abs(kept.origin.y - 48) < 0.001)
        // Nothing in common to go by: centre on centre.
        var nowhere = pet
        nowhere.image?.hasOrigin = false
        #expect(pair(ct, nowhere).fusedFraming()?.origin == CGPoint(x: 30, y: 45))
        nowhere = pet
        nowhere.image?.rect.origin.x = 5000
        #expect(pair(ct, nowhere).fusedFraming()?.origin == CGPoint(x: 30, y: 45))
        nowhere = pet
        nowhere.pixelSpacing = 0
        let unmeasured = try #require(pair(ct, nowhere, preferences: Self.zoomKept).fusedFraming())
        #expect(unmeasured.scale == 6 && unmeasured.origin == CGPoint(x: 30, y: 45))
        // Registered or locked by hand, by that.
        #expect(pair(ct, pet, registered: true).fusedPanGoesOn)
        var locked = (ct, pet)
        locked.0.seriesLockPan = CGPoint(x: 1, y: 2); locked.1.seriesLockPan = CGPoint(x: 3, y: 4)
        #expect(pair(locked.0, locked.1).fusedPanGoesOn)
        #expect(pair(locked.0, locked.1).fusedFraming()?.origin == pair(locked.0, locked.1).plan().origin)
        // The lock taken off: they stay as it had them, after any pan of the two.
        #expect(pair(ct, pet).fusedShiftOfLock == nil && pair(locked.0, locked.1, registered: true).fusedShiftOfLock == nil)
        let ofLock = try #require(pair(locked.0, locked.1).fusedShiftOfLock), place = try #require(pair(locked.0, locked.1).fusedFraming())
        let unlocked = try #require(pair(ct, pet).fusedFraming(shift: ofLock))
        #expect(abs(unlocked.origin.x - place.origin.x) < 0.001 && abs(unlocked.origin.y - place.origin.y) < 0.001)
    }

    @Test func theShiftOfAFusionIsAWayInThePatient() {
        let axial = [SIMD3<Float>(1, 0, 0), SIMD3<Float>(1, 0, 0)], kept = SettingsPropagation.FusedShift(CGPoint(x: 6, y: -4), pixelSpacing: 4, rows: axial)
        #expect(kept.shift(pixelSpacing: 4, rows: axial) == CGPoint(x: 6, y: -4))
        // Another reconstruction of the series, of 2 mm: twice the pixels.
        #expect(kept.shift(pixelSpacing: 2, rows: axial) == CGPoint(x: 12, y: -8))
        // Mirrored or turned, or of no known size, it is another way.
        #expect(kept.shift(pixelSpacing: 4, rows: [axial[0], SIMD3(-1, 0, 0)]) == nil && kept.shift(pixelSpacing: 4, rows: [SIMD3(0, 1, 0), axial[1]]) == nil)
        #expect(kept.shift(pixelSpacing: 0, rows: axial) == nil)
    }

    @Test func modalitiesWithTheirOwnWindowKeepZoomPanAndRotation() {
        let both = Self.plan(Self.viewer(keeps: true), Self.viewer(level: 1, scale: 1, rotation: 0, keeps: true))
        #expect(both == PropagationPlan(window: WindowLevelState(level: 40, width: 400)))
        // Only when both keep them.
        #expect(Self.plan(Self.viewer(keeps: true), Self.viewer(scale: 1, rotation: 0)).rotation == 90)
    }

    @Test func panOnlyWithinAStudyOrARegisteredPairOverOverlappingImages() {
        let other = Self.viewer(origin: .zero, study: "1.3")
        #expect(Self.plan(Self.viewer(), other).origin == nil)
        #expect(Self.plan(Self.viewer(), other, registered: true).origin == CGPoint(x: 12, y: 6))
        #expect(Self.plan(Self.viewer(study: nil), Self.viewer(origin: .zero, study: nil)).origin == nil)
        // The left and right limbs of one study.
        #expect(Self.plan(Self.viewer(), Self.viewer(origin: .zero, rect: CGRect(x: 200, y: 0, width: 50, height: 50))).origin == nil)
        #expect(Self.plan(Self.viewer(), Self.viewer(origin: .zero, rect: nil)).origin == nil)
        #expect(Self.plan(Self.viewer(), Self.viewer(origin: .zero), delta: nil).origin == nil)
        var withoutOrigin = Self.viewer(origin: .zero)
        withoutOrigin.image?.hasOrigin = false
        #expect(Self.plan(Self.viewer(), withoutOrigin).origin == nil)
        // The rotation does not need the images to overlap.
        #expect(Self.plan(Self.viewer(), Self.viewer(rotation: 0, study: "1.3")).rotation == 90)
    }

    @Test func lockedSeriesOfDifferentStudiesFollowFromTheirAlignment() {
        // Locked at pans of 5 and 1 image pixels: the other keeps its pan while this one has not moved.
        let source = Self.viewer(scale: 2, origin: CGPoint(x: 10, y: 10), pixelSpacing: 0.5, lock: CGPoint(x: 5, y: 5))
        let target = Self.viewer(scale: 2, origin: CGPoint(x: 2, y: -2), pixelSpacing: 0.5, study: "1.3", lock: CGPoint(x: 1, y: -1))
        #expect(Self.plan(source, target).origin == CGPoint(x: 2, y: -2))
        // Panned 20 points further: the other follows, keeping the difference.
        let moved = Self.viewer(scale: 2, origin: CGPoint(x: 30, y: 10), pixelSpacing: 0.5, lock: CGPoint(x: 5, y: 5))
        #expect(Self.plan(moved, target).origin == CGPoint(x: 22, y: -2))
        // Zoomed to 4 around the periphery: the difference is scaled as well.
        let zoomed = Self.viewer(scale: 4, origin: CGPoint(x: 60, y: 20), pixelSpacing: 0.5, lock: CGPoint(x: 5, y: 5))
        let plan = Self.plan(zoomed, target)
        #expect(plan.scale == 4)
        #expect(plan.origin == CGPoint(x: 44, y: -4))
    }

    @Test func lockedSeriesFollowInMillimetres() {
        // 10 pixels at 1 mm are 20 pixels at 0.5 mm, at the scale that keeps 2 points per millimetre.
        let source = Self.viewer(scale: 2, origin: CGPoint(x: 20, y: 0), pixelSpacing: 1, lock: .zero)
        let target = Self.viewer(scale: 1, origin: .zero, pixelSpacing: 0.5, study: "1.3", lock: .zero)
        let plan = Self.plan(source, target)
        #expect(plan.scale == 1)
        #expect(plan.origin == CGPoint(x: 20, y: 0))
        // Spacing unknown on one side: the same number of pixels.
        let unknown = Self.viewer(scale: 2, origin: .zero, pixelSpacing: 0, study: "1.3", lock: .zero)
        #expect(Self.plan(source, unknown).origin == CGPoint(x: 20, y: 0))
    }

    @Test func aLockThatOnlyOneSideHasOrThePreferenceKeepsThePan() {
        let source = Self.viewer(lock: .zero)
        #expect(Self.plan(source, Self.viewer(origin: .zero, study: "1.3")).origin == nil)
        #expect(Self.plan(Self.viewer(), Self.viewer(origin: .zero, study: "1.3", lock: .zero)).origin == nil)
        var preferences = Self.everything
        preferences.copiesPan = false
        #expect(Self.plan(source, Self.viewer(origin: .zero, study: "1.3", lock: .zero), preferences: preferences).origin == nil)
        // Planes that are not parallel, or a view without a scale.
        #expect(Self.plan(source, Self.viewer(origin: .zero, orientation: Self.coronal, study: "1.3", lock: .zero)).origin == nil)
        #expect(Self.plan(Self.viewer(scale: 0, lock: .zero), Self.viewer(origin: .zero, study: "1.3", lock: .zero)).origin == nil)
    }

    @Test func aLockChangesNothingWithinAStudy() {
        let plan = Self.plan(Self.viewer(lock: CGPoint(x: 9, y: 9)), Self.viewer(origin: .zero, lock: .zero))
        #expect(plan.origin == CGPoint(x: 12, y: 6))
    }

    @Test func theImagePanDoesNotChangeWithTheZoom() {
        #expect(SettingsPropagation.imagePan(CGPoint(x: 10, y: -4), scale: 2) == CGPoint(x: 5, y: -2))
        #expect(SettingsPropagation.imagePan(CGPoint(x: 10, y: -4), scale: 0) == .zero)
    }

    @Test func theFourDFrameGoesBetweenSeriesOfOneLength() {
        #expect(Self.plan(Self.viewer(movieIndex: 3, maxMovieIndex: 9), Self.viewer(maxMovieIndex: 9)).movieIndex == 3)
        #expect(Self.plan(Self.viewer(movieIndex: 3, maxMovieIndex: 9), Self.viewer(maxMovieIndex: 8)).movieIndex == nil)
        #expect(Self.plan(Self.viewer(movieIndex: 3, maxMovieIndex: 9), Self.viewer(maxMovieIndex: 9), navigator: true).movieIndex == nil)
        #expect(Self.plan(Self.viewer(movieIndex: 3, maxMovieIndex: 9), Self.viewer(movieIndex: 3, maxMovieIndex: 9)).movieIndex == nil)
    }

    @Test func viewersWithoutAViewTakeOnlyTheFrame() {
        let plan = Self.plan(Self.viewer(movieIndex: 1, maxMovieIndex: 2, hasView: false), Self.viewer(level: 1, maxMovieIndex: 2))
        #expect(plan == PropagationPlan(movieIndex: 1))
        #expect(Self.plan(Self.viewer(), Self.viewer(hasView: false)) == PropagationPlan())
    }

    // MARK: - The zoom kept to each viewer

    /// The rules as they were before the zoom kept to each viewer had a pan of
    /// its own, word for word: what the zoom going on must still give.
    static func formerPlan(_ rule: SettingsPropagation) -> PropagationPlan {
        let source = rule.source, target = rule.target, preferences = rule.preferences
        var plan = PropagationPlan()
        if source.movieIndex != target.movieIndex && source.maxMovieIndex == target.maxMovieIndex && !rule.navigatorShown {
            plan.movieIndex = source.movieIndex
        }
        guard preferences.propagates else { return plan }
        if ViewerSynchronization.same(target.colourTable, source.colourTable) {
            if preferences.copiesWindowLevel && rule.windowLevelPropagates,
               let window = source.windowLevel, let other = target.windowLevel,
               window.level != other.level || window.width != other.width {
                plan.window = WindowLevelState(level: window.level, width: window.width)
            }
        }
        let parallel = rule.normalsAngle < preferences.parallelPlaneTolerance
        let keepsSettings = target.keepsSettingsInSeries && source.keepsSettingsInSeries
        if parallel || preferences.alwaysPropagatesZoom {
            if preferences.copiesZoom && !keepsSettings, let viewport = source.viewport, target.viewport != nil {
                plan.scale = SettingsPropagation.scale(viewport.scale, pixelSpacing: source.pixelSpacing, otherPixelSpacing: target.pixelSpacing)
            }
        }
        if parallel && !keepsSettings, let viewport = source.viewport, let targetViewport = target.viewport {
            let sameStudy = ViewerSynchronization.same(source.studyInstanceUID, target.studyInstanceUID)
            if preferences.copiesPan && (sameStudy || rule.registered) {
                if let otherImage = target.image, let image = source.image, otherImage.rect.intersects(image.rect),
                   otherImage.hasOrigin && image.hasOrigin, let originDelta = rule.originDelta {
                    plan.origin = SettingsPropagation.pan(viewport.origin, delta: originDelta, scale: viewport.scale)
                }
            } else if preferences.copiesPan, let lock = source.seriesLockPan, let targetLock = target.seriesLockPan {
                plan.origin = SettingsPropagation.pan(viewport.origin, scale: viewport.scale, pixelSpacing: source.pixelSpacing, lock: lock,
                                                      otherScale: plan.scale ?? targetViewport.scale, otherPixelSpacing: target.pixelSpacing,
                                                      otherLock: targetLock)
            }
            if preferences.copiesRotation {
                plan.rotation = viewport.rotation
            }
        }
        return plan
    }

    @Test func withTheZoomGoingOnThePlanIsTheFormerOne() {
        let views: [(scale: Float, origin: CGPoint)] = [(2, CGPoint(x: 10, y: 10)), (3.5, CGPoint(x: -37.25, y: 12.5)), (0, CGPoint(x: 4, y: 4)),
                                                        (1.75, CGPoint(x: 3.5, y: -2.25))]
        let spacings: [(Double, Double)] = [(0.5, 0.5), (0.7, 0.9), (0, 1), (1, 0.5)]
        // The offsets each side's zooms kept, and those it had at the lock.
        let offsets: [(CGPoint, CGPoint, CGPoint, CGPoint)] = [
            (.zero, .zero, .zero, .zero),
            (CGPoint(x: -10, y: 5), CGPoint(x: 3, y: -7.5), CGPoint(x: -4, y: 2.5), CGPoint(x: 6, y: 1))]
        let locks: [(CGPoint?, CGPoint?)] = [(nil, nil), (CGPoint(x: 5, y: -3), CGPoint(x: 1, y: 2)), (CGPoint(x: 5, y: -3), nil)]
        let rects: [CGRect?] = [CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 200, y: 0, width: 50, height: 50), nil]
        var compared = 0
        var differing: [String] = []
        for always in [false, true] {
            for copiesPan in [true, false] {
                var preferences = Self.everything
                preferences.alwaysPropagatesZoom = always
                preferences.copiesPan = copiesPan
                for study in ["1.2", "1.3"] {
                    for registered in [false, true] {
                        for (lock, targetLock) in locks {
                            for source in views {
                                for target in views.reversed() {
                                    for (spacing, targetSpacing) in spacings {
                                        for (offset, targetOffset, lockOffset, targetLockOffset) in offsets {
                                            for orientation in [Self.axial, Self.coronal] {
                                                for rect in rects {
                                                    for delta in [CGPoint(x: 1, y: 2), CGPoint(x: -2.5, y: 1.25), nil] {
                                                        let rule = SettingsPropagation(
                                                            source: Self.viewer(scale: source.scale, origin: source.origin, pixelSpacing: spacing,
                                                                                lock: lock, zoomPan: offset, lockZoomPan: lockOffset),
                                                            target: Self.viewer(level: 1, scale: target.scale, origin: target.origin, rotation: 0,
                                                                                pixelSpacing: targetSpacing, rect: rect, orientation: orientation,
                                                                                study: study, lock: targetLock, zoomPan: targetOffset,
                                                                                lockZoomPan: targetLockOffset),
                                                            registered: registered, navigatorShown: false, originDelta: delta, preferences: preferences)
                                                        if rule.plan() != Self.formerPlan(rule) { differing.append("\(rule)") }
                                                        compared += 1
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(compared > 10_000)
        #expect(differing.isEmpty, "\(differing.count) plans differ, the first: \(differing.first ?? "")")
    }

    @Test func withTheZoomKeptThePanGoesInMillimetresAtTheOthersScale() {
        // The source centres the point 5 of its pixels (0.5 mm) from its image's centre; the
        // other's image is 1 and 2 of these pixels away. The other keeps its scale of 1 and its
        // pixels of 1 mm: it centres the same point of the patient.
        let source = Self.viewer(scale: 2, origin: CGPoint(x: 10, y: 10), pixelSpacing: 0.5)
        let plan = Self.plan(source, Self.viewer(scale: 1, origin: .zero, pixelSpacing: 1), preferences: Self.zoomKept)
        #expect(plan.scale == nil)
        #expect(plan.origin == CGPoint(x: 3, y: 1.5))
        // The former pan was the source's, at the source's scale: 12 and 6 points.
        #expect(Self.formerPlan(SettingsPropagation(source: source, target: Self.viewer(scale: 1, origin: .zero, pixelSpacing: 1),
                                                    registered: false, navigatorShown: false, originDelta: CGPoint(x: 1, y: 2),
                                                    preferences: Self.zoomKept)).origin == CGPoint(x: 12, y: 6))
        // At the scale the zoom would have given (4 points per millimetre on both), the pan is the one it gives.
        let sameZoom = Self.viewer(scale: 4, origin: .zero, pixelSpacing: 1)
        #expect(Self.plan(source, sameZoom, preferences: Self.zoomKept).origin == Self.plan(source, sameZoom).origin)
        // A registered pair of different studies, too.
        #expect(Self.plan(source, Self.viewer(scale: 1, origin: .zero, pixelSpacing: 1, study: "1.3"), preferences: Self.zoomKept,
                          registered: true).origin == CGPoint(x: 3, y: 1.5))
    }

    @Test func aZoomSeenMovesTheOffsetAndAPanDoesNot() {
        let start = SettingsPropagation.ZoomPan(scale: 1, origin: .zero)
        // Zoomed to 2 on a point 20 points right and 10 down of the centre: the image pan moved by -10 and 5.
        let zoomed = start.seen(scale: 2, origin: CGPoint(x: -20, y: 10), keepsZoomMoves: true)
        #expect(zoomed == SettingsPropagation.ZoomPan(scale: 2, origin: CGPoint(x: -20, y: 10), offset: CGPoint(x: -10, y: 5)))
        // Zoomed on the centre of the view: the image pan does not move.
        #expect(zoomed.seen(scale: 4, origin: CGPoint(x: -40, y: 20), keepsZoomMoves: true).offset == CGPoint(x: -10, y: 5))
        // Panned at the same scale: the user's pan, which goes on.
        #expect(zoomed.seen(scale: 2, origin: CGPoint(x: -14, y: 6), keepsZoomMoves: true).offset == CGPoint(x: -10, y: 5))
        // With the zoom going on, a zoom moves the other viewers with it: nothing is kept apart.
        #expect(start.seen(scale: 2, origin: CGPoint(x: -20, y: 10), keepsZoomMoves: false)
                == SettingsPropagation.ZoomPan(scale: 2, origin: CGPoint(x: -20, y: 10)))
        // A view without a scale has no pan to compare.
        #expect(SettingsPropagation.ZoomPan(scale: 0, origin: .zero).seen(scale: 2, origin: CGPoint(x: 8, y: 8), keepsZoomMoves: true).offset == .zero)
        #expect(start.seen(scale: 0, origin: CGPoint(x: 8, y: 8), keepsZoomMoves: true).offset == .zero)
        // Locked, the view notes its offset then, and keeps it through the zooms that follow.
        let locked = zoomed.locked
        #expect(locked.lockOffset == CGPoint(x: -10, y: 5))
        #expect(locked.seen(scale: 4, origin: CGPoint(x: -20, y: 20), keepsZoomMoves: true)
                == SettingsPropagation.ZoomPan(scale: 4, origin: CGPoint(x: -20, y: 20), offset: CGPoint(x: -5, y: 5), lockOffset: CGPoint(x: -10, y: 5)))
    }

    @Test func aZoomInOneViewerOfAStudyMovesNeitherViewerInEitherDirection() {
        // A (0.5 mm pixels) and B (1 mm pixels) of one study, centred, at their own zooms.
        var a = SettingsPropagation.ZoomPan(scale: 1, origin: .zero)
        let b = Self.viewer(scale: 1.5, origin: .zero, pixelSpacing: 1)
        func viewerA(_ origin: CGPoint) -> SettingsPropagation.Viewer {
            Self.viewer(scale: a.scale, origin: origin, pixelSpacing: 0.5, zoomPan: a.offset)
        }
        func plan(_ source: SettingsPropagation.Viewer, _ target: SettingsPropagation.Viewer, delta: CGPoint = .zero) -> PropagationPlan {
            Self.plan(source, target, preferences: Self.zoomKept, delta: delta)
        }
        // A is zoomed to 2 on a point off its centre: B stays where it is.
        a = a.seen(scale: 2, origin: CGPoint(x: -20, y: 10), keepsZoomMoves: true)
        #expect(plan(viewerA(a.origin), b).origin == .zero)
        // Without the pan of A's zoom set apart, B followed the point A centres.
        #expect(plan(Self.viewer(scale: 2, origin: a.origin, pixelSpacing: 0.5), b).origin == CGPoint(x: -7.5, y: 3.75))
        // Then B hands its settings on (clicked, scrolled, resized): A stays zoomed where it is.
        #expect(plan(b, viewerA(a.origin)).origin == a.origin)
        // B panned 2 and -4 of its pixels (millimetres): A follows by as many millimetres, 4 and -8 of its pixels.
        let panned = Self.viewer(scale: 1.5, origin: CGPoint(x: 3, y: -6), pixelSpacing: 1)
        #expect(plan(panned, viewerA(a.origin)).origin == CGPoint(x: -12, y: -6))
        // A panned 6 and -4 points at its zoom (1.5 and -1 mm): B follows by as many millimetres.
        a = a.seen(scale: 2, origin: CGPoint(x: -14, y: 6), keepsZoomMoves: true)
        #expect(a.offset == CGPoint(x: -10, y: 5))
        #expect(plan(viewerA(a.origin), b).origin == CGPoint(x: 2.25, y: -1.5))
    }

    @Test func aZoomOffTheCentreRoundTripsBetweenImagesApart() {
        // B's image is 2 and 4 of A's pixels (1 and 2 mm) from A's; each has zoomed on its own.
        let a = Self.viewer(scale: 3, origin: CGPoint(x: -27, y: 15), pixelSpacing: 0.5, zoomPan: CGPoint(x: -6, y: 2))
        let b = Self.viewer(scale: 1.25, origin: CGPoint(x: 5, y: -2.5), pixelSpacing: 1, zoomPan: CGPoint(x: 1, y: 3))
        let toB = Self.plan(a, b, preferences: Self.zoomKept, delta: CGPoint(x: 2, y: 4))
        let movedB = Self.viewer(scale: 1.25, origin: toB.origin ?? .zero, pixelSpacing: 1, zoomPan: CGPoint(x: 1, y: 3))
        // What B takes, handed back, leaves A where it is.
        #expect(Self.plan(movedB, a, preferences: Self.zoomKept, delta: CGPoint(x: -1, y: -2)).origin == CGPoint(x: -27, y: 15))
        // And B again takes what it has.
        #expect(Self.plan(a, movedB, preferences: Self.zoomKept, delta: CGPoint(x: 2, y: 4)).origin == movedB.viewport?.origin)
    }

    @Test func aZoomInOneOfTheLockedSeriesMovesNeitherInEitherDirection() {
        // Locked at pans of 5 (0.5 mm pixels) and 1 (1 mm pixels); A then zoomed from 2 to 4 off its centre.
        var a = SettingsPropagation.ZoomPan(scale: 2, origin: CGPoint(x: 10, y: 10))
        a = a.seen(scale: 4, origin: CGPoint(x: 12, y: 16), keepsZoomMoves: true)
        #expect(a.offset == CGPoint(x: -2, y: -1))
        let lockA = CGPoint(x: 5, y: 5), lockB = CGPoint(x: 1, y: -1)
        let viewerA = Self.viewer(scale: 4, origin: a.origin, pixelSpacing: 0.5, lock: lockA, zoomPan: a.offset)
        let b = Self.viewer(scale: 1, origin: CGPoint(x: 1, y: -1), pixelSpacing: 1, study: "1.3", lock: lockB)
        #expect(Self.plan(viewerA, b, preferences: Self.zoomKept).origin == CGPoint(x: 1, y: -1))
        // Without the pan of A's zoom set apart, B followed the point A centres.
        #expect(Self.plan(Self.viewer(scale: 4, origin: a.origin, pixelSpacing: 0.5, lock: lockA), b, preferences: Self.zoomKept).origin
                == CGPoint(x: 0, y: -1.5))
        // B hands its settings on: A stays where its zoom put it.
        #expect(Self.plan(b, viewerA, preferences: Self.zoomKept).origin == CGPoint(x: 12, y: 16))
        // B panned 2 of its pixels (2 mm): A follows by 2 mm, 4 of its pixels at its zoom of 4.
        let panned = Self.viewer(scale: 1, origin: CGPoint(x: 3, y: -1), pixelSpacing: 1, study: "1.3", lock: lockB)
        #expect(Self.plan(panned, viewerA, preferences: Self.zoomKept).origin == CGPoint(x: 28, y: 16))
    }

    @Test func aLockTakenAfterAKeptZoomIsThePanTheZoomGoingOnReads() {
        // A (0.5 mm pixels) zoomed from 2 to 4 on a point 20 and 10 points off its centre, then the
        // series were locked: A's lock is its pan then, -5 and 2.5 of its pixels, and so is its offset.
        var a = SettingsPropagation.ZoomPan(scale: 2, origin: .zero)
        a = a.seen(scale: 4, origin: CGPoint(x: -20, y: 10), keepsZoomMoves: true).locked
        let lockA = SettingsPropagation.imagePan(a.origin, scale: a.scale)
        #expect(lockA == CGPoint(x: -5, y: 2.5))
        #expect(a.offset == lockA && a.lockOffset == lockA)
        let c = Self.viewer(scale: 1, origin: CGPoint(x: 4, y: -2), pixelSpacing: 1, study: "1.3", lock: CGPoint(x: 4, y: -2))
        func viewerA() -> SettingsPropagation.Viewer {
            Self.viewer(scale: a.scale, origin: a.origin, pixelSpacing: 0.5, lock: lockA, zoomPan: a.offset, lockZoomPan: a.lockOffset)
        }
        // The zoom kept: C stays where it was locked.
        #expect(Self.plan(viewerA(), c, preferences: Self.zoomKept).origin == CGPoint(x: 4, y: -2))
        // The zoom going on, A not moved since the lock: the plan is the former one over the pans
        // at the lock, and C keeps its locked framing at A's scale of 8 points per millimetre.
        let zoomOn = SettingsPropagation(source: viewerA(), target: c, registered: false, navigatorShown: false,
                                         originDelta: CGPoint(x: 1, y: 2), preferences: Self.everything)
        #expect(zoomOn.plan() == Self.formerPlan(zoomOn))
        #expect(zoomOn.plan().origin == CGPoint(x: 32, y: -16))
        // A zoomed again, from 4 to 8 on another point: C still stays, and the zoom going on reads the lock as it was.
        a = a.seen(scale: 8, origin: CGPoint(x: -30, y: 24), keepsZoomMoves: true)
        #expect(a.offset == CGPoint(x: -3.75, y: 3) && a.lockOffset == lockA)
        #expect(Self.plan(viewerA(), c, preferences: Self.zoomKept).origin == CGPoint(x: 4, y: -2))
        let again = SettingsPropagation(source: viewerA(), target: c, registered: false, navigatorShown: false,
                                        originDelta: CGPoint(x: 1, y: 2), preferences: Self.everything)
        #expect(again.plan() == Self.formerPlan(again))
    }
}
