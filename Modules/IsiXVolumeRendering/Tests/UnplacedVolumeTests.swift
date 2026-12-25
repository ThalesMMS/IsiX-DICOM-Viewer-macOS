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
@testable import IsiXVolumeRendering

@Suite struct UnplacedVolumeTests {
    /// The six planes of a box, inside out or not.
    private func box(_ low: [Double], _ high: [Double], sign: Double = 1) -> (origins: [Double], normals: [Double]) {
        var origins: [Double] = [], normals: [Double] = []
        for axis in 0..<3 {
            for (side, value) in [(-1.0, low[axis]), (1.0, high[axis])] {
                var origin = (0..<3).map { (low[$0] + high[$0]) / 2 }, normal = [0.0, 0, 0]
                origin[axis] = value
                normal[axis] = side * sign
                origins += origin
                normals += normal
            }
        }
        return (origins, normals)
    }

    private func isCrop(_ planes: (origins: [Double], normals: [Double])) -> Bool {
        UnplacedVolume.isCrop(origins: planes.origins, normals: planes.normals)
    }

    @Test func theBoxOfAVolumeWithoutBoundsIsRecognized() {
        #expect(isCrop(box([-1, -1, -1], [1, 1, 1])))
        #expect(isCrop(box([1, 1, 1], [-1, -1, -1])))
        #expect(isCrop(box([-1, -1, -1], [1, 1, 1], sign: -1)))
    }

    @Test func aCropMadeByHandIsNot() {
        // As small as the other, elsewhere; one face moved; a thin slab through the origin.
        #expect(!isCrop(box([99, 199, 299], [101, 201, 301])))
        #expect(!isCrop(box([-1, -1, -1], [1, 1, 1.01])))
        #expect(!isCrop(box([-0.9, -0.9, -0.9], [0.9, 0.9, 0.9])))
        #expect(!isCrop(box([-100, -100, -1], [100, 100, 1])))
        #expect(!isCrop(([], [])))
        // The same face twice, and planes that are none.
        var planes = box([-1, -1, -1], [1, 1, 1])
        planes.origins.replaceSubrange(3..<6, with: planes.origins[0..<3])
        #expect(!isCrop(planes))
        #expect(!isCrop((Array(repeating: 0, count: 18), Array(repeating: 0, count: 18))))
    }

    @Test func aCameraLeftOnTheOriginIsRecognized() {
        let away = [107.5, 207.5, 307.5]
        #expect(UnplacedVolume.isCamera(position: [2.0 / 3, 0, 0], focalPoint: [0, 0, 0], parallelScale: 1, centers: [away, away]))
        #expect(UnplacedVolume.isCamera(position: [0, 3, 4], focalPoint: [0, 0, 0], parallelScale: 0.2, centers: [away, away]))
        #expect(!UnplacedVolume.isCamera(position: [0, 3, 4], focalPoint: [0, 0, 0.01], parallelScale: 1, centers: [away, away]))
        #expect(!UnplacedVolume.isCamera(position: [108, 207.5, 307.5], focalPoint: away, parallelScale: 1, centers: [away, away]))
        #expect(UnplacedVolume.isCamera(position: [1, 0, 0], focalPoint: [0, 0, 0], parallelScale: 1, centers: [[0, 0, 0], [0, 0, 0]]))
        #expect(!UnplacedVolume.isCamera(position: [1, 0, 0], focalPoint: [0, 0, 0], parallelScale: 0.5, centers: [[0, 0, 0], [0, 0, 0]]))
        #expect(!UnplacedVolume.isCamera(position: [90, 0, 0], focalPoint: [0, 0, 0], parallelScale: 1, centers: [[0, 0, 0], [0, 0, 0]]))
        // The volume alone, or with the series fused over it, is centred on the origin.
        #expect(!UnplacedVolume.isCamera(position: [90, 0, 0], focalPoint: [0, 0, 0], parallelScale: 40, centers: [away, [0, 0, 0]]))
        #expect(!UnplacedVolume.isCamera(position: [90, 0, 0], focalPoint: [0, 0, 0], parallelScale: 40, centers: [[0, 0, 0], away]))
    }
}
