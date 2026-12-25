//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
@testable import IsiXImaging

/// A CT of 100 slices every 2 mm, and the PET over it, every 5 mm from 20 mm to 115 mm.
@Suite struct FusedPairSyncTests {
    typealias Mode = SliceSynchronizer.Mode
    static let modes = [Mode.off, Mode.absolute, Mode.relative, Mode.location, Mode.ratio]
    static let axial = SIMD3<Float>(0, 0, 1)
    static let ct: [Float] = Array(stride(from: 0, to: 200, by: 2))
    static let pet: [Float] = Array(stride(from: 20, to: 120, by: 5))

    struct Shown: Equatable {
        let index: Int, drawn: Bool
        init(_ index: Int, _ drawn: Bool) { (self.index, self.drawn) = (index, drawn) }
    }

    /// The slice `receiver`, a series that shows `current`, goes to when the
    /// other one scrolled from its image `from` to `to`, and whether the layer is drawn then.
    private static func follow(_ mode: Int16, _ receiver: FusedPairSync.Receiver?, front: Bool, moved: Bool = true, manual: Bool = false,
                               from: Int, to: Int, current: Int) -> Shown {
        let source = receiver == .base ? pet : ct, own = receiver == .base ? ct : pet
        var index = current
        let point = SIMD3<Float>(0, 0, source[to])
        switch FusedPairSync.mode(mode, placedByPosition: receiver != nil && !manual) {
        case Mode.absolute: index = min(to, own.count - 1)
        case Mode.ratio: index = to * own.count / source.count
        case Mode.relative: index = max(0, min(own.count - 1, current + to - from))
        case Mode.location:
            let found = SliceSynchronizer(parallelPlaneTolerance: 0.01, syncPlaneTolerance: 0.1)
                .nearestPlane(to: point, among: own.map { .init(normal: axial, origin: [0, 0, $0], matchesType: false) }, parallelTo: axial,
                              current: current, currentNormal: axial)
            if let nearest = found.index, SliceSynchronizer.accepts(distance: found.distance, sliceThickness: 5) { index = nearest }
        default: break
        }
        let shown = FusedPairSync.movesReceiver(receiver, senderInFront: front, receiverInFront: !front, senderPlays: false, senderMoved: moved) ? index : current
        let distance = FusedPairSync.distance(from: point.z, toSlabFrom: own[shown], to: own[shown])
        return Shown(shown, FusedPairSync.drawsLayer(distance: distance, sliceInterval: SliceSynchronizer.sliceInterval(positions: pet, sliceThickness: 5)))
    }

    @Test func theFusedSeriesFollowsInEveryModeInFrontOrBehind() {
        for mode in Self.modes {
            for front in [true, false] {
                // From 40 mm to 100 mm: from slice 4 of the PET to slice 16.
                let overlay = Self.follow(mode, .overlay, front: front, from: 20, to: 50, current: 4)
                #expect(overlay.index == 16 && overlay.drawn, "mode \(mode), front \(front)")
                // The other way: the PET is scrolled, in front or by the wheel from behind.
                let base = Self.follow(mode, .base, front: front, from: 4, to: 16, current: 20)
                #expect(base.index == 50 && base.drawn, "mode \(mode), front \(front)")
            }
        }
    }

    @Test func theLayerIsHiddenWhereTheFusedSeriesIsNot() {
        for mode in Self.modes {
            for front in [true, false] {
                // 160 mm, and 8 mm: the PET keeps the slice it shows. Back at 100 mm, it is found again.
                #expect(Self.follow(mode, .overlay, front: front, from: 57, to: 80, current: 19) == Shown(19, false))
                #expect(Self.follow(mode, .overlay, front: front, from: 10, to: 4, current: 0) == Shown(0, false))
                #expect(Self.follow(mode, .overlay, front: front, from: 80, to: 50, current: 19) == Shown(16, true))
                // Within two intervals of its last slice.
                #expect(Self.follow(mode, .overlay, front: front, from: 57, to: 62, current: 19) == Shown(19, true))
            }
        }
    }

    @Test func theLayerIsDrawnWithinTheSlabOfTheFusedSeries() {
        func drawn(_ place: Float, _ near: Float, _ far: Float) -> Bool {
            FusedPairSync.drawsLayer(distance: FusedPairSync.distance(from: place, toSlabFrom: near, to: far), sliceInterval: 5)
        }
        // The PET on its first slice, 20 mm, with a slab of 11 images: the CT goes to the middle of it, 45 mm.
        #expect(!drawn(45, 20, 20))
        #expect(drawn(45, 20, 70) && drawn(45, 70, 20))
        // Two intervals past either end, and more.
        #expect(drawn(10, 20, 70) && drawn(80, 70, 20))
        #expect(!drawn(9, 20, 70) && !drawn(81, 70, 20))
        #expect(FusedPairSync.distance(from: 14, toSlabFrom: 20, to: 20) == 6)
    }

    @Test func aPairFollowsWhenItsPositionsCorrespondOrTheUserSaidSo() {
        typealias Pair = (world: Bool, registered: Bool, locked: Bool, accepted: Bool, follows: Bool)
        let pairs: [Pair] = [(true, false, false, false, true),   // one study and frame of reference
                             (false, false, false, false, false), // another frame of reference, or another study
                             (false, true, false, false, true), (false, false, true, false, true), (false, false, false, true, true)]
        for pair in pairs {
            #expect(FusedPairSync.follows(sameWorld: pair.world, registered: pair.registered, lockedByHand: pair.locked,
                                          acceptedByPosition: pair.accepted) == pair.follows)
        }
    }

    @Test func theImageUnderAFusedSeriesBehindStaysUnlessThatOneIsScrolled() {
        #expect(Self.follow(Mode.location, .base, front: false, moved: false, from: 16, to: 16, current: 20) == Shown(20, false))
        #expect(Self.follow(Mode.location, .base, front: false, moved: false, from: 16, to: 16, current: 49) == Shown(49, true))
        #expect(Self.follow(Mode.location, .overlay, front: false, moved: false, from: 50, to: 50, current: 4) == Shown(16, true))
    }

    @Test func seriesThatAreNotFusedGoByTheMenu() {
        let expected: [Int16: Int] = [Mode.off: 4, Mode.absolute: 19, Mode.relative: 19, Mode.location: 16, Mode.ratio: 10]
        for mode in Self.modes {
            #expect(FusedPairSync.mode(mode, placedByPosition: false) == mode)
            #expect(Self.follow(mode, nil, front: true, from: 20, to: 50, current: 4).index == expected[mode])
            #expect(Self.follow(mode, nil, front: false, from: 20, to: 50, current: 4).index == 4)
        }
        // One that plays moves the others from behind.
        #expect(FusedPairSync.movesReceiver(nil, senderInFront: false, receiverInFront: true, senderPlays: true, senderMoved: false))
    }
}

/// Two CT of one grid under one PET, and a third window that is fused with
/// neither, in the order the windows hear a message: DCMView.sync and
/// ViewerFusedPair with the rules of FusedPairSync, places in mm.
@Suite struct OneSeriesFusedOverTwoTests {
    enum Window: CaseIterable { case first, second, pet, other }
    static let bases = [Window.first, .second]
    static let petSlices = FusedPairSyncTests.pet

    struct Screen {
        var place: [Window: Float]
        var drawn: Set<Window> = []
        /// The windows that are not fused go to the place of the sender (the menu by position), or stay (Off).
        var menuMoves = false

        mutating func check(_ base: Window) {
            let shown = place[.pet]!, distance = FusedPairSync.distance(from: place[base]!, toSlabFrom: shown, to: shown)
            if FusedPairSync.drawsLayer(distance: distance, sliceInterval: 5) { drawn.insert(base) } else { drawn.remove(base) }
        }

        mutating func pet(hears base: Window) {
            let nearest = petSlices.min { abs($0 - place[base]!) < abs($1 - place[base]!) }!
            if abs(nearest - place[base]!) <= 5, FusedPairSync.movesReceiver(.overlay, senderInFront: true, receiverInFront: false,
                                                                          senderPlays: false, senderMoved: true) { place[.pet] = nearest }
            for base in bases { check(base) }
        }

        mutating func scroll(_ sender: Window, to target: Float, heardBy order: [Window]) {
            place[sender] = target
            let fused = bases.contains(sender)
            for window in order where window != sender {
                let before = place[window]!
                if window == .pet {
                    if fused { pet(hears: sender); continue }
                    if menuMoves { place[.pet] = petSlices.min { abs($0 - target) < abs($1 - target) }! }
                    if FusedPairSync.returnsToBase(moved: place[.pet] != before, bases: bases.count) {
                        pet(hears: bases.first { drawn.contains($0) } ?? .first)
                    }
                } else {
                    if menuMoves { place[window] = target }
                    guard bases.contains(window) else { continue }
                    if FusedPairSync.takesOverlayAlong(baseMoved: place[window] != before, senderPlacesOverlay: fused) {
                        pet(hears: window)
                    } else if fused { check(window) }
                }
            }
        }
    }

    static let orders: [[Window]] = [[.first, .second, .pet, .other], [.first, .pet, .second, .other], [.pet, .first, .second, .other],
                                     [.pet, .second, .first, .other], [.second, .pet, .first, .other], [.second, .first, .pet, .other]]

    @Test(arguments: orders) func theSeriesStaysWithTheOneScrolled(order: [Window]) {
        var screen = Screen(place: [.first: 100, .second: 60, .pet: 60, .other: 0])
        for base in Self.bases { screen.check(base) }
        // Each in turn, both within the reach of the PET.
        for (base, target) in [(Window.first, Float(90)), (.second, 40), (.first, 70), (.first, 110), (.second, 50)] {
            screen.scroll(base, to: target, heardBy: order)
            #expect(screen.place[.pet] == target && screen.drawn == [base], "\(base) at \(target)")
        }
        // Past the end of the PET: no layer, and the other one does not take the PET.
        screen.scroll(.first, to: 110, heardBy: order)
        screen.scroll(.first, to: 160, heardBy: order)
        #expect(screen.place[.pet] == 110 && screen.drawn.isEmpty)
    }

    @Test(arguments: orders) func aWindowThatIsNotFusedLeavesTheSeriesWhereItWas(order: [Window]) {
        for (base, target) in [(Window.first, Float(90)), (.second, 40)] {
            var screen = Screen(place: [.first: 100, .second: 60, .pet: 60, .other: 0])
            screen.scroll(base, to: target, heardBy: order)
            screen.scroll(.other, to: 75, heardBy: order)
            #expect(screen.place[.pet] == target && screen.drawn == [base])
        }
    }

    @Test(arguments: orders) func theSeriesGoesAlongWithTheImagesTheMenuMoves(order: [Window]) {
        for sender in [Window.first, .second, .other] {
            var screen = Screen(place: [.first: 100, .second: 60, .pet: 60, .other: 0], menuMoves: true)
            screen.scroll(sender, to: 80, heardBy: order)
            #expect(screen.place[.pet] == 80 && screen.drawn == [.first, .second], "\(sender)")
        }
    }
}
