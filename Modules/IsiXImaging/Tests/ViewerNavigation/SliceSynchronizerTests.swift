//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Testing
@testable import IsiXImaging

@Suite struct ViewerSyncMessageTests {

    /// The user info as the view posts it: the values, then the view and the two images.
    static func userInfo(_ message: ViewerSyncMessage, view: NSObject, image: NSObject?, farEnd: NSObject?) -> NSDictionary {
        let info = NSMutableDictionary()
        info.setObject(view, forKey: ViewerSyncMessage.Key.view as NSString)
        message.forEachEntry { info.setObject($1, forKey: $0 as NSString) }
        if let image { info.setObject(image, forKey: ViewerSyncMessage.Key.image as NSString) }
        if let farEnd { info.setObject(farEnd, forKey: ViewerSyncMessage.Key.farEndImage as NSString) }
        return info
    }

    @Test func thirteenKeysGoAndComeBack() {
        let message = ViewerSyncMessage(position: 7, direction: -2, location: -41.5, offset: 3.25, frameOfReferenceUID: "1.2.3",
                                        studyInstanceUID: "1.2.840", patientPoint: .init(x: 1, y: -2, z: 3.5),
                                        sharesPatientCrosshair: true)
        let view = NSObject(), image = NSObject(), farEnd = NSObject()
        let info = Self.userInfo(message, view: view, image: image, farEnd: farEnd)
        #expect(info.count == 13)
        #expect(Set(info.allKeys.compactMap { $0 as? String }) == Set(ViewerSyncMessage.Key.all))
        // The objects the former sender put there, compared as the plugins read them.
        #expect(info.object(forKey: "Pos") as? NSNumber == 7)
        #expect(info.object(forKey: "Direction") as? NSNumber == -2)
        #expect(info.object(forKey: "Location") as? NSNumber == NSNumber(value: Float(-41.5)))
        #expect(info.object(forKey: "offsetsync") as? NSNumber == NSNumber(value: Float(3.25)))
        #expect(info.object(forKey: "frameofReferenceUID") as? String == "1.2.3")
        #expect(info.object(forKey: "studyID") as? String == "1.2.840")
        #expect(info.object(forKey: "point3DZ") as? NSNumber == NSNumber(value: Float(3.5)))
        #expect((info.object(forKey: "HorosPatientCrosshair") as? NSNumber)?.boolValue == true)
        #expect(info.object(forKey: "view") as AnyObject === view)
        #expect(info.object(forKey: "DCMPix2") as AnyObject === farEnd)
        #expect(ViewerSyncMessage(entry: { info.object(forKey: $0) }) == message)
    }

    @Test func theScrollMessageHasNoPointAndNoFlag() {
        let message = ViewerSyncMessage(position: 0, direction: 1, location: 0, offset: 0, frameOfReferenceUID: nil, studyInstanceUID: nil)
        let info = Self.userInfo(message, view: NSObject(), image: nil, farEnd: nil)
        #expect(Set(info.allKeys.compactMap { $0 as? String }) == ["view", "Pos", "Direction", "Location", "offsetsync"])
        #expect(ViewerSyncMessage(entry: { info.object(forKey: $0) }) == message)
    }

    @Test func aMessageIsReadAsTheReceiverReadIt() {
        // Numbers read as -intValue and -floatValue; anything else as 0; an
        // offset of another class is still an offset; no point without its x.
        let read = ViewerSyncMessage(entry: { key in
            ["Pos": NSNumber(value: 3.9), "Location": "12", "offsetsync": NSNull(), "point3DY": NSNumber(value: 4)][key]
        })
        #expect(read.position == 3)
        #expect(read.location == 0)
        #expect(read.offset == 0)
        #expect(read.direction == nil)
        #expect(read.patientPoint == nil)
        #expect(!read.sharesPatientCrosshair)
        #expect(ViewerSyncMessage(entry: { _ in nil }).offset == nil)
    }

    @Test func positionCountsFromTheEndOfAReversedSeries() {
        #expect(ViewerSyncMessage.position(current: 3, count: 10, flippedData: false) == 3)
        #expect(ViewerSyncMessage.position(current: 3, count: 10, flippedData: true) == 6)
    }
}

/// A unit vector along `v`.
private func normalized(_ v: SIMD3<Float>) -> SIMD3<Float> {
    v / (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
}

@Suite struct SliceSynchronizerTests {

    static let synchronizer = SliceSynchronizer(parallelPlaneTolerance: 0.01, syncPlaneTolerance: 0.1)
    static let axial = SIMD3<Float>(0, 0, 1)

    static func plane(_ z: Float, normal: SIMD3<Float> = axial, matches: Bool = false) -> SliceSynchronizer.Plane {
        .init(normal: normal, origin: SIMD3(0, 0, z), matchesType: matches)
    }

    /// The plane search as DCMView+WindowLevel+Coordinates.swift wrote it,
    /// over the same planes, for the equivalence below.
    static func previousSearch(_ point: SIMD3<Float>, _ planes: [SliceSynchronizer.Plane], parallelTo: SIMD3<Float>?,
                               tolerance: Float, current: Int?, currentNormal: SIMD3<Float>) -> (Int32, Float) {
        var ii: Int32 = -1, distance: Float = 999999, vParallel = false, selectedIndex = -1
        var expectedIndex = Double.nan
        if let current {
            func along(_ p: SIMD3<Float>) -> Float { p.x * currentNormal.x + p.y * currentNormal.y + p.z * currentNormal.z }
            expectedIndex = SliceSynchronizer.expectedIndex(current: current, count: planes.count, target: along(point)) { along(planes[$0].origin) }
        }
        for (index, plane) in planes.enumerated() {
            let currParallel = parallelTo != nil && SliceSynchronizer.angle(parallelTo!, plane.normal) < tolerance
            var projection = SIMD3<Float>()
            let tempDistance = SliceSynchronizer.planeBase(point, plane.origin, plane.normal, &projection)
            let selectedMatchingType = selectedIndex >= 0 && planes[selectedIndex].matchesType
            if (!vParallel && currParallel) || (currParallel == vParallel &&
                SliceSynchronizer.candidateWins(distance: tempDistance, selectedDistance: distance, matchingType: plane.matchesType,
                                                selectedMatchingType: selectedMatchingType, index: index, selectedIndex: selectedIndex,
                                                expectedIndex: expectedIndex)) {
                vParallel = currParallel
                distance = tempDistance
                selectedIndex = index
                ii = Int32(index)
            }
        }
        return (ii, distance)
    }

    @Test func thePlaneSearchAnswersAsBefore() {
        var generator = SystemRandomNumberGenerator()
        let oblique = normalized(SIMD3<Float>(0.2, 0.1, 1))
        for _ in 0..<200 {
            let count = Int.random(in: 0...24, using: &generator)
            let planes = (0..<count).map { i in
                Self.plane(Float(i % 6) + Float.random(in: -0.004...0.004, using: &generator),
                           normal: Bool.random(using: &generator) ? Self.axial : oblique,
                           matches: Bool.random(using: &generator))
            }
            let point = SIMD3<Float>(Float.random(in: -5...5), Float.random(in: -5...5), Float.random(in: -1...7))
            let current = count > 0 && Bool.random(using: &generator) ? Int.random(in: 0..<count) : nil
            let direction: SIMD3<Float>? = Bool.random(using: &generator) ? Self.axial : nil
            let found = Self.synchronizer.nearestPlane(to: point, among: planes, parallelTo: direction, current: current, currentNormal: Self.axial)
            let before = Self.previousSearch(point, planes, parallelTo: direction, tolerance: 0.01, current: current, currentNormal: Self.axial)
            #expect(Int32(found.index ?? -1) == before.0)
            #expect(found.distance == before.1)
        }
    }

    @Test func aParallelPlaneComesFirstThenTheNearerOne() {
        let tilted = normalized(SIMD3<Float>(1, 0, 1))
        let planes = [Self.plane(2, normal: tilted), Self.plane(5), Self.plane(3)]
        let found = Self.synchronizer.nearestPlane(to: SIMD3(0, 0, 2), among: planes, parallelTo: Self.axial, current: nil, currentNormal: nil)
        #expect(found.index == 2)
        #expect(found.distance == 1)
        #expect(found.location == SIMD3(0, 0, 3))
        let none = Self.synchronizer.nearestPlane(to: .zero, among: [], parallelTo: nil, current: nil, currentNormal: nil)
        #expect(none.index == nil && none.distance == SliceSynchronizer.noDistance)
    }

    @Test func stackedPhasesKeepTheReceiverInItsPhase() {
        // Three phases of three positions: each current image stays in its phase.
        let planes = (0..<9).map { Self.plane(Float($0 % 3) + Float($0 / 3) * 0.001) }
        for current in 0..<9 {
            let found = Self.synchronizer.nearestPlane(to: SIMD3(0, 0, 2), among: planes, parallelTo: Self.axial,
                                                       current: current, currentNormal: Self.axial)
            #expect(found.index == current / 3 * 3 + 2)
        }
        // The preferred type before the phase.
        let typed = [Self.plane(1), Self.plane(1, matches: true)]
        #expect(Self.synchronizer.nearestPlane(to: SIMD3(0, 0, 1), among: typed, parallelTo: nil, current: 0, currentNormal: Self.axial).index == 1)
    }

    @Test func expectedIndexStaysInTheSubStack() {
        let locations: [Float] = [0, 1, 2, 0, 1, 2, 0, 1, 2]
        for current in 0..<9 {
            let expected = SliceSynchronizer.expectedIndex(current: current, count: 9, target: 2) { locations[$0] }
            #expect(Int(expected.rounded()) == current / 3 * 3 + 2)
        }
        #expect(SliceSynchronizer.expectedIndex(current: 9, count: 9, target: 2) { locations[$0] }.isNaN)
        #expect(SliceSynchronizer.expectedIndex(current: 0, count: 1, target: 2) { _ in 5 } == 0)
        #expect(SliceSynchronizer.candidateWins(distance: 0, selectedDistance: 0.005, matchingType: false, selectedMatchingType: false,
                                                index: 5, selectedIndex: 2, expectedIndex: 5))
        #expect(!SliceSynchronizer.candidateWins(distance: 0.5, selectedDistance: 0, matchingType: true, selectedMatchingType: false,
                                                 index: 5, selectedIndex: 2, expectedIndex: 5))
        #expect(!SliceSynchronizer.candidateWins(distance: 0, selectedDistance: 0, matchingType: false, selectedMatchingType: false,
                                                 index: 5, selectedIndex: 2, expectedIndex: .nan))
    }

    @Test func toleranceDecidesWhoFollowsByLocation() {
        let slightly = normalized(SIMD3<Float>(0.05, 0, 1)), half = normalized(SIMD3<Float>(0.7, 0, 1))
        #expect(Self.synchronizer.followsByLocation(receiverNormal: Self.axial, sourceNormal: slightly, manual: false))
        #expect(!Self.synchronizer.followsByLocation(receiverNormal: Self.axial, sourceNormal: half, manual: false))
        // By hand, up to about 45 degrees.
        #expect(Self.synchronizer.followsByLocation(receiverNormal: Self.axial, sourceNormal: half, manual: true))
        #expect(!Self.synchronizer.followsByLocation(receiverNormal: Self.axial, sourceNormal: SIMD3(1, 0, 0), manual: true))
        #expect(SliceSynchronizer.accepts(distance: 100, sliceThickness: 0))
        #expect(SliceSynchronizer.accepts(distance: 2, sliceThickness: 1))
        #expect(!SliceSynchronizer.accepts(distance: 2.5, sliceThickness: 1))
    }

    /// Two oblique series of one plane whose cosines differ by rounding: the
    /// cosine of their normals' angle is a little over 1.
    @Test func seriesOfOnePlaneWrittenWithOtherDecimalsFollow() {
        let (a, b) = ViewGeometryTests.samePlane
        #expect(a != b)
        for manual in [false, true] {
            #expect(Self.synchronizer.followsByLocation(receiverNormal: a, sourceNormal: b, manual: manual))
            #expect(Self.synchronizer.followsByLocation(receiverNormal: b, sourceNormal: a, manual: manual))
        }
        // The parallel plane is taken before the nearer, tilted one.
        let planes = [Self.plane(0, normal: Self.axial), .init(normal: b, origin: b * 3, matchesType: false)]
        #expect(Self.synchronizer.nearestPlane(to: .zero, among: planes, parallelTo: a, current: nil, currentNormal: nil).index == 1)
    }

    @Test func theLocationSearchFollowsTheSameRules() {
        let locations: [Float] = [0, 1, 2, 0, 1, 2]
        let found = SliceSynchronizer.nearestLocation(count: 6, current: 4, target: 1.002, correction: nil,
                                                      location: { locations[$0] }, matchesType: { _ in false })
        #expect(found.index == 4)
        #expect(abs(found.distance - 0.002) < 1e-6)
        // Both synchronised by hand: the difference of the offsets is taken off.
        let corrected = SliceSynchronizer.nearestLocation(count: 6, current: 0, target: 0, correction: 2,
                                                          location: { locations[$0] }, matchesType: { _ in false })
        #expect(corrected.index == 2 && corrected.distance == 0)
        #expect(SliceSynchronizer.nearestLocation(count: 0, current: 0, target: 0, correction: nil,
                                                  location: { _ in 0 }, matchesType: { _ in false }) == .init(index: -1, distance: -1))
        #expect(SliceSynchronizer.locationIsImpossible(distance: -2.5, sliceInterval: 1))
        #expect(!SliceSynchronizer.locationIsImpossible(distance: 2, sliceInterval: 1))
        #expect(SliceSynchronizer.clampedIndex(12, count: 10) == 9)
        #expect(SliceSynchronizer.clampedIndex(-1, count: 10) == 9)
        #expect(SliceSynchronizer.clampedIndex(-1, count: 0) == 0)
        #expect(SliceSynchronizer.clampedIndex(4, count: 10) == 4)
    }

    /// 24 slices every 4 mm along `normal`, each position `phases` times:
    /// slice after slice, or one whole volume after the other.
    private static func stack(along normal: SIMD3<Float>, phases: Int, interleaved: Bool, shift: Float = 0) -> [SliceSynchronizer.Plane] {
        (0..<24 * phases).map { image in
            let slice = interleaved ? image / phases : image % 24
            // Written with the decimals of a file.
            let origin = normal * (Float(slice) * 4 + shift)
            let written = SIMD3((origin.x * 1000).rounded(), (origin.y * 1000).rounded(), (origin.z * 1000).rounded()) / 1000
            return .init(normal: normal, origin: written, matchesType: false)
        }
    }

    @Test func aSeriesThatRepeatsItsPositionsKeepsItsInterval() {
        let oblique = SIMD3<Float>(0, sin(.pi / 12), cos(.pi / 12))
        for (normal, shift, phases, interleaved) in [Self.axial, oblique].flatMap({ n in [Float(0), 0.5].flatMap { s in
            [(n, s, 1, true), (n, s, 2, true), (n, s, 2, false), (n, s, 5, true)] } }) {
            let planes = Self.stack(along: normal, phases: phases, interleaved: interleaved)
            let positions = planes.map(\.origin.z)
            let interval = SliceSynchronizer.sliceInterval(positions: positions, sliceThickness: 3)
            #expect(abs(interval - 4 * normal.z) < 0.002)
            func hidden(at point: SIMD3<Float>) -> Bool {
                let found = Self.synchronizer.nearestPlane(to: point, among: planes, parallelTo: normal, current: 0, currentNormal: normal)
                return SliceSynchronizer.locationIsImpossible(distance: found.distance, sliceInterval: interval)
            }
            // Another field of view, on the same planes or between them.
            let base = Self.stack(along: normal, phases: 1, interleaved: true, shift: shift)
            #expect(!base.contains { hidden(at: $0.origin + SIMD3(37, 0, 0)) })
            // More than two intervals past either end.
            #expect(hidden(at: normal * (23 * 4 + 8.5)) && hidden(at: normal * -8.5))
            #expect(!hidden(at: normal * (23 * 4 + 7.5)))
        }
    }

    @Test func theIntervalOfASeriesWithOnePosition() {
        #expect(SliceSynchronizer.sliceInterval(positions: [12, 12.004, 12], sliceThickness: 5) == 5)
        #expect(SliceSynchronizer.sliceInterval(positions: [12], sliceThickness: 5) == 5)
        #expect(SliceSynchronizer.sliceInterval(positions: [], sliceThickness: 0) == 0)
        // Descending, and with a position that is not a number.
        #expect(SliceSynchronizer.sliceInterval(positions: [9, 6, .nan, 3, 0], sliceThickness: 5) == 3)
        // The same plane is never far from itself, whatever the interval.
        #expect(!SliceSynchronizer.locationIsImpossible(distance: 0.004, sliceInterval: 0))
        #expect(SliceSynchronizer.locationIsImpossible(distance: 0.5, sliceInterval: 0))
    }

    @Test func theCrosshairIsOnTheSliceItCuts() {
        func on(_ point: SIMD3<Float>) -> Bool {
            SliceSynchronizer.crosshairIsOnSlice(point, sliceInterval: -2, sliceThickness: 1, width: 64, height: 32,
                                                 pixelSpacingX: 0.5, pixelSpacingY: 0.5)
        }
        #expect(on(SIMD3(10, 10, 1)))
        #expect(!on(SIMD3(10, 10, 1.1)))
        #expect(!on(SIMD3(32, 10, 0)))
        #expect(!on(SIMD3(10, 16, 0)))
        #expect(!on(SIMD3(-0.1, 10, 0)))
        #expect(!on(SIMD3(.nan, 10, 0)))
    }

    @Test func referenceLinesGoAndComeBackAndCompare() {
        var values: [Float] = [1, 2, 3, 4, 5, 6]
        let line = values.withUnsafeBufferPointer { ReferenceLines.Line($0.baseAddress!) }
        #expect(line.isDrawn && line.z1 == 6)
        var lines = ReferenceLines(cut: line, seriesStart: line, seriesEnd: line, farEnd: line, thickness: 2, direction: SIMD3(0, 1, 0))
        #expect(lines.hasLine)
        let before = lines
        lines.invalidate()
        #expect(!lines.hasLine && !lines.cut.isDrawn && !lines.farEnd.isDrawn && lines.cut.y0 == 2)
        #expect(lines != before)
        values = [Float](repeating: 0, count: 6)
        values.withUnsafeMutableBufferPointer { lines.cut.write(to: $0.baseAddress!) }
        #expect(values[0] == .infinity && values[5] == 6)
        // An undefined value is a change, as the comparison of the floats said.
        var undefined = before
        undefined.thickness = .nan
        #expect(undefined != undefined)
    }

    @MainActor @Test func theSharedModeStartsByLocation() {
        #expect(SliceSyncSettings.mode == SliceSynchronizer.Mode.location)
        #expect(SliceSyncSettings.listensToMessages)
    }
}

/// The series of two studies locked as the user aligned them, in the plane he
/// aligned them in.
@Suite struct SeriesLockTests {
    private static let axial = SIMD3<Float>(0, 0, 1), coronal = SIMD3<Float>(0, 1, 0), sagittal = SIMD3<Float>(1, 0, 0)

    /// The slice of 100, 2.4 mm apart, that the prior shows when the current
    /// exam shows the coronal slice 50; nil when it does not move.
    private static func priorSlice(current: SeriesLock, prior: SeriesLock, plane: SIMD3<Float>) -> Int? {
        guard let from = current.place(inPlaneOf: plane), let to = prior.place(inPlaneOf: plane) else { return nil }
        return SliceSynchronizer.nearestLocation(count: 100, current: 0, target: 50 * 2.4, correction: to.offset - from.offset,
                                                 location: { Float($0) * 2.4 }, matchesType: { _ in false }).index
    }

    private static func lock(_ offsets: [(SIMD3<Float>, Float)]) -> SeriesLock {
        var lock = SeriesLock()
        for (normal, offset) in offsets { lock.keep(.init(normal: normal, offset: offset, pan: CGPoint(x: CGFloat(offset), y: 1))) }
        return lock
    }

    @Test func anAxialOffsetHoldsBetweenAxialSeriesOnly() {
        // The table heights of the two exams differ by this much.
        for (difference, wrong) in [(Float(20), 58), (40, 67), (60, 75), (650, 99)] {
            let current = Self.lock([(Self.axial, 0)]), prior = Self.lock([(Self.axial, difference)])
            // Taken along y, as the lock was before: another level.
            #expect(SliceSynchronizer.nearestLocation(count: 100, current: 0, target: 120, correction: prior.places[0].offset,
                                                      location: { Float($0) * 2.4 }, matchesType: { _ in false }).index == wrong)
            #expect(Self.priorSlice(current: current, prior: prior, plane: Self.axial) == wrong)
            #expect(Self.priorSlice(current: current, prior: prior, plane: Self.coronal) == nil)
            #expect(Self.priorSlice(current: current, prior: prior, plane: Self.sagittal) == nil)
        }
    }

    @Test func eachPlaneKeepsItsOwnAlignment() {
        var current = Self.lock([(Self.axial, 0)]), prior = Self.lock([(Self.axial, 60)])
        // Aligned again on the coronal series.
        current.keep(.init(normal: Self.coronal, offset: 0, pan: .zero))
        prior.keep(.init(normal: Self.coronal, offset: 4.8, pan: .zero))
        #expect(Self.priorSlice(current: current, prior: prior, plane: Self.coronal) == 52)
        // Back on the axial ones, the first alignment, pan included.
        #expect(prior.place(inPlaneOf: Self.axial) == .init(normal: Self.axial, offset: 60, pan: CGPoint(x: 60, y: 1)))
        // Locked again in a plane, its former place goes; the others stay.
        prior.keep(.init(normal: Self.coronal, offset: 9.6, pan: .zero))
        #expect(prior.places.count == 2)
        #expect(prior.place(inPlaneOf: Self.coronal)?.offset == 9.6)
        prior.forget(planeOf: Self.coronal)
        #expect(prior.place(inPlaneOf: Self.coronal) == nil && prior.place(inPlaneOf: Self.axial)?.offset == 60)
    }

    /// Two coronal series of 40 slices, 5 mm apart, locked with the prior exam
    /// three slices further on. The current one opens on its first slice, goes
    /// level with the prior, and both then hear where the other stands.
    @Test func openingASeriesLeavesTheLockedOneWhereItIs() {
        func location(_ index: Int) -> Float { Float(index) * 5 }
        let current = Self.lock([(Self.coronal, 0)]), prior = Self.lock([(Self.coronal, 15)])
        let correction = prior.places[0].offset - current.places[0].offset
        func level(from shown: Int, correction: Float) -> Int {
            SliceSynchronizer.nearestLocation(count: 40, current: 0, target: location(shown), correction: correction,
                                              location: location, matchesType: { _ in false }).index
        }
        func follows(prior priorSlice: Int, current currentSlice: Int) -> Int {
            SliceSynchronizer.showsNearest(to: location(priorSlice) - correction, shown: location(currentSlice), count: 40, location: location)
                ? priorSlice : level(from: currentSlice, correction: correction)
        }
        for (shown, opens) in [(25, 22), (3, 0), (1, 0), (0, 0), (39, 36)] {
            #expect(level(from: shown, correction: -correction) == opens)
            #expect(follows(prior: shown, current: opens) == shown, "the prior exam stays")
        }
        // The first slice against the point of the lock past the end: followed as it was, the prior jumped.
        #expect(level(from: 0, correction: correction) == 3)
        // Another slice of the current exam takes the prior along.
        #expect(follows(prior: 0, current: 4) == 7)
        #expect(follows(prior: 25, current: 0) == 3)
        // Slices of another thickness: the nearest one there is.
        #expect(SliceSynchronizer.showsNearest(to: 52, shown: 50, count: 40, location: location))
        #expect(!SliceSynchronizer.showsNearest(to: 53, shown: 50, count: 40, location: location))
        #expect(!SliceSynchronizer.showsNearest(to: .nan, shown: 50, count: 40, location: location))
    }

    @Test func aPairInTwoPlanesHasNoOffset() {
        let current = Self.lock([(Self.coronal, 0)]), prior = Self.lock([(Self.axial, 20)])
        for plane in [Self.axial, Self.coronal] { #expect(Self.priorSlice(current: current, prior: prior, plane: plane) == nil) }
        #expect(!SliceSynchronizer(parallelPlaneTolerance: 0.1, syncPlaneTolerance: 0.1)
            .followsByLocation(receiverNormal: Self.axial, sourceNormal: Self.coronal, manual: true))
    }

    @Test func aTiltAndAFlipStayInThePlane() {
        let lock = Self.lock([(Self.axial, 20)])
        #expect(lock.place(inPlaneOf: SIMD3(0, sin(0.35), cos(0.35)))?.offset == 20)     // a gantry tilt of 20 degrees
        #expect(lock.place(inPlaneOf: -Self.axial)?.offset == 20)
        #expect(lock.place(inPlaneOf: SIMD3(0, sin(0.8), cos(0.8))) == nil)
        // The nearer of two planes under the angle.
        let oblique = SIMD3<Float>(0, sin(1.0), cos(1.0))
        let two = Self.lock([(Self.axial, 20), (oblique, 30)])
        #expect(two.place(inPlaneOf: SIMD3(0, sin(0.7), cos(0.7)))?.offset == 30)
        // Radiographs state no plane: they are locked with each other.
        let flat = Self.lock([(.zero, 0)])
        #expect(flat.place(inPlaneOf: .zero) != nil && flat.place(inPlaneOf: Self.axial) == nil)
    }
}
