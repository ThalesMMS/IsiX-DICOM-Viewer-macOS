//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXVolumeRendering
import Testing

@Suite struct FlyThruPathTests {
    /// The sum of single precision intervals lost the last frame of 2352 of these counts.
    @Test func everyCountHasItsFramesFromTheFirstStepToTheLast() {
        var short = 0
        for count in 2 ... 5000 {
            let places = (0 ..< count).map { FlyThruPath.parameter($0, of: count) }
            let rising = zip(places, places.dropFirst()).allSatisfy { $0 < $1 }
            if places.first != 0 || places.last != 1 || !rising { Issue.record("\(count) frames") }

            let interval = Float(1.0 / Double(Float(count - 1)))
            var place: Float = 0, summed = 0
            while place <= 1 { place += interval; summed += 1 }
            if summed != count { short += 1 }
        }
        #expect(short == 2352)
        #expect(FlyThruPath.parameter(0, of: 1) == 0 && FlyThruPath.parameter(0, of: 0) == 0)
    }

    @Test func stepsKeepTheirPlacesOnThePath() {
        #expect(FlyThruPath.stepPositions(steps: 3, frames: 50) == [0, 25, 50])
        #expect(FlyThruPath.stepPositions(steps: 4, frames: 50) == [0, 16, 33, 50])
        #expect(FlyThruPath.stepPositions(steps: 6, frames: 100) == [0, 20, 40, 60, 80, 100])
        #expect(FlyThruPath.stepPositions(steps: 1, frames: 50) == [0])
        #expect(FlyThruPath.stepPositions(steps: 0, frames: 50) == [])
        for steps in 2 ... 80 {
            for frames in [2, 12, 60, 100, 5000] {
                let positions = FlyThruPath.stepPositions(steps: steps, frames: frames)
                #expect(positions.count == steps && positions.first == 0 && positions.last == frames)
            }
        }
    }

    @Test func framesAreCountedFromOneAndHeldToThePath() {
        #expect([0, 1, 2, 49, 50, 51].map { FlyThruPath.index(ofFrame: $0, count: 50) } == [0, 0, 1, 48, 49, 49])
        #expect(FlyThruPath.index(ofFrame: 0, count: 1) == 0)
        #expect(FlyThruPath.index(ofFrame: 1, count: 0) == nil && FlyThruPath.index(ofFrame: 0, count: 0) == nil)
    }
}
