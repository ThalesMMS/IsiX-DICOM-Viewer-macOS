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
import Testing
import IsiXImaging

/// What a Grayscale Softcopy Presentation State puts over the images.
struct PresentationStateOverlayTests {

    let a = CGPoint(x: 10, y: 20), b = CGPoint(x: 13, y: 24)

    @Test func eachGraphicTypeBecomesItsShape() {
        #expect(PresentationStateOverlay.shape(kind: "text", text: "Hello", points: [a]) == .text(name: "Hello", anchor: a))
        #expect(PresentationStateOverlay.shape(kind: "TEXT", text: "", points: []) == .text(name: "GSPS", anchor: nil))
        #expect(PresentationStateOverlay.shape(kind: "TEXT", text: nil, points: [a]) == .text(name: "GSPS", anchor: a))
        #expect(PresentationStateOverlay.shape(kind: "POINT", text: nil, points: [a, b]) == .point(a))
        #expect(PresentationStateOverlay.shape(kind: "POLYLINE", text: nil, points: [a, b]) == .polyline([a, b]))
        #expect(PresentationStateOverlay.shape(kind: "INTERPOLATED", text: nil, points: [a, b]) == nil)
        #expect(PresentationStateOverlay.shape(kind: "POINT", text: nil, points: []) == nil)
    }

    @Test func anOvalStoresTheCentreAndBothRadii() {
        #expect(PresentationStateOverlay.shape(kind: "CIRCLE", text: nil, points: [a, b])
                == .oval(CGRect(x: 10, y: 20, width: 5, height: 5)))
        let horizontal = [CGPoint(x: 30, y: 40), CGPoint(x: 50, y: 40), CGPoint(x: 40, y: 35), CGPoint(x: 40, y: 45)]
        #expect(PresentationStateOverlay.shape(kind: "ELLIPSE", text: nil, points: horizontal)
                == .oval(CGRect(x: 40, y: 40, width: 10, height: 5)))
        let vertical = horizontal.map { CGPoint(x: $0.y, y: $0.x) }
        #expect(PresentationStateOverlay.shape(kind: "ELLIPSE", text: nil, points: vertical)
                == .oval(CGRect(x: 40, y: 40, width: 5, height: 10)))
        #expect(PresentationStateOverlay.shape(kind: "CIRCLE", text: nil, points: [a]) == nil)
        #expect(PresentationStateOverlay.shape(kind: "ELLIPSE", text: nil, points: [a, b, a]) == nil)
        #expect(PresentationStateOverlay.shape(kind: "ELLIPSE", text: nil, points: [a, b, b, a]) == nil)
    }

    @Test func aTiltedEllipsePreservesTheAxisEndpointsAndArea() {
        let axes = [CGPoint(x: 34, y: 32), CGPoint(x: 46, y: 48), CGPoint(x: 36, y: 43), CGPoint(x: 44, y: 37)]
        guard case .closedContour(let contour) = PresentationStateOverlay.shape(kind: "ELLIPSE", text: nil, points: axes)
        else { Issue.record("A tilted ellipse needs a closed contour"); return }
        for endpoint in axes {
            #expect(contour.contains { abs($0.x - endpoint.x) < 0.0001 && abs($0.y - endpoint.y) < 0.0001 })
        }
        var twiceArea: CGFloat = 0
        for i in contour.indices {
            let p = contour[i], q = contour[(i + 1) % contour.count]
            twiceArea += p.x * q.y - p.y * q.x
        }
        #expect(abs(abs(twiceArea) / 2 - 50 * .pi) < 0.005)
    }

    /// The corners are those a presentation state writes for the area: its
    /// top left and bottom right as shown, in the pixels of the image.
    @Test(arguments: [
        (0, false, CGPoint(x: 20, y: 65), CGPoint(x: 10, y: 5), CGPoint(x: 210, y: 105)),
        (90, false, CGPoint(x: 130, y: 100), CGPoint(x: 10, y: 105), CGPoint(x: 210, y: 5)),
        (180, false, CGPoint(x: 200, y: 45), CGPoint(x: 210, y: 105), CGPoint(x: 10, y: 5)),
        (270, false, CGPoint(x: 90, y: 10), CGPoint(x: 210, y: 5), CGPoint(x: 10, y: 105)),
        (0, true, CGPoint(x: 200, y: 65), CGPoint(x: 210, y: 5), CGPoint(x: 10, y: 105)),
        (90, true, CGPoint(x: 130, y: 10), CGPoint(x: 10, y: 5), CGPoint(x: 210, y: 105)),
        (180, true, CGPoint(x: 20, y: 45), CGPoint(x: 10, y: 105), CGPoint(x: 210, y: 5)),
        (270, true, CGPoint(x: 90, y: 100), CGPoint(x: 210, y: 105), CGPoint(x: 10, y: 5)),
    ] as [(Int, Bool, CGPoint, CGPoint, CGPoint)])
    func aDisplayPositionIsAFractionOfTheAreaAsShown(rotation: Int, flipped: Bool, point: CGPoint, topLeft: CGPoint, bottomRight: CGPoint) {
        let area = CGRect(x: 10, y: 5, width: 200, height: 100)
        func pixel(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            PresentationStateOverlay.pixel(display: CGPoint(x: x, y: y), area: area, rotation: rotation, flipped: flipped)
        }
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 1e-9 }
        #expect(near(pixel(0.05, 0.6), point))
        #expect(near(pixel(0, 0), topLeft) && near(pixel(1, 1), bottomRight))
        #expect(near(pixel(0.5, 0.5), CGPoint(x: 110, y: 55)))
    }

    @Test func eachImageGetsTheNewestStateThatRefersToIt() {
        func choose(_ created: [String], _ references: [Set<Int>], images: Int = 3) -> (states: [Int?], passedOver: [Int]) {
            PresentationStateOverlay.newestStates(imageCount: images, created: created) { references[$0].contains($1) }
        }
        // One state for each image marked: none is left out.
        let apart = choose(["20260101", "20260102"], [[0], [2]])
        #expect(apart.states == [0, nil, 1] && apart.passedOver.isEmpty)
        // Two on the second image: the newer, wherever it is in the series; the older keeps the first.
        let shared = choose(["20260102120000", "20260101130000"], [[1, 2], [0, 1]])
        #expect(shared.states == [1, 0, 0] && shared.passedOver == [1])
        let three = choose(["20260101", "20260103", "20260102"], [[0], [0], [0]], images: 1)
        #expect(three.states == [1] && three.passedOver == [0, 2])
        // Of one time, or of none: the later in the series; one without a date goes before any.
        #expect(choose(["", ""], [[0], [0]], images: 1).states == [1])
        #expect(choose(["20260101", ""], [[0], [0]], images: 1).states == [0])
        #expect(choose([], []).states == [nil, nil, nil])
    }

    @Test func aStateIsNamedByItsLabelAndItsTime() {
        let stamp = PresentationStateOverlay.creationStamp(date: "2026.01.02", time: "12:30:05.250000")
        #expect(stamp == "20260102123005.250000")
        #expect(PresentationStateOverlay.creationStamp(date: "", time: "120000").isEmpty)
        #expect(PresentationStateOverlay.stateName(label: " MARKS ", sopInstanceUID: "1.2", created: stamp) == "MARKS (2026-01-02 12:30:05)")
        #expect(PresentationStateOverlay.stateName(label: "", sopInstanceUID: "1.2", created: "20260102") == "1.2 (2026-01-02)")
        #expect(PresentationStateOverlay.stateName(label: "MARKS", sopInstanceUID: "1.2", created: "") == "MARKS")
    }

    @Test func theSOPAndOneBasedFrameMustBothMatchInAnyViewerOrder() {
        for selected in [[1, 3], [2], [4], [1, 2, 3, 4]] {
            let presentations = selected.map { (sopInstanceUID: "1.2", frameNumber: $0) }
                + [(sopInstanceUID: "1.3", frameNumber: 2)]
            for order in [[0, 1, 2, 3], [3, 2, 1, 0]] {
                let applied = order.compactMap { index -> Int? in
                    guard let frame = PresentationStateOverlay.frameNumber(frameInFile: index),
                          let match = PresentationStateOverlay.presentationIndex(sopInstanceUID: "1.2", frames: [frame],
                                                                                 in: presentations) else { return nil }
                    return presentations[match].frameNumber
                }
                #expect(applied == order.map { $0 + 1 }.filter { selected.contains($0) })
            }
        }
        #expect(PresentationStateOverlay.frameNumber(frameInFile: -1) == nil)
        #expect(PresentationStateOverlay.frameNumber(frameInFile: Int.max) == nil)
    }

    @Test func onlyAMagnifiedAreaSetsTheScale() {
        #expect(PresentationStateOverlay.magnification(sizeMode: "MAGNIFY", magnification: 2) == 2)
        #expect(PresentationStateOverlay.magnification(sizeMode: "MAGNIFY", magnification: 0) == nil)
        #expect(PresentationStateOverlay.magnification(sizeMode: "SCALE TO FIT", magnification: 2) == nil)
        #expect(PresentationStateOverlay.fitsView(sizeMode: "SCALE TO FIT"))
        #expect(!PresentationStateOverlay.fitsView(sizeMode: "MAGNIFY") && !PresentationStateOverlay.fitsView(sizeMode: "TRUE SIZE"))
    }

    /// A displayed area that begins before the image and ends past it
    /// (PS 3.3 C.10.4), fitted to a view: its middle is the middle of the
    /// view, from which the view's coordinates are counted, and none of it is
    /// left out, however the image is turned or flipped.
    @Test func aDisplayedAreaOutsideTheImageIsFramedWhole() {
        let area = CGRect(x: -10, y: -1, width: 532, height: 258)
        let image = ViewTransform.ImageExtent(width: 512, height: 256, pixelRatio: 1)
        let size = CGSize(width: 800, height: 600), deg2rad = Double.pi / 180
        for rotation: Float in [0, 90, 180, 270] {
            for flips in [(false, false), (true, false), (false, true), (true, true)] {
                let scale = ViewTransform.fitScale(viewSize: size, width: area.width, height: area.height, pixelRatio: 1,
                                                   rotation: rotation, fallback: 1)
                let origin = ViewTransform.openingOrigin(content: area, width: 512, height: 256, scale: scale, pixelRatio: 1)
                var state = ViewportState()
                state.scale = scale
                state.rotation = rotation
                state.xFlipped = flips.0
                state.yFlipped = flips.1
                state.origin = CGPoint(x: CGFloat(origin.x), y: CGFloat(origin.y))
                func shown(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    ViewTransform.imageToView(CGPoint(x: x, y: y), viewport: state, drawingSize: size, image: image, deg2rad: deg2rad)
                }
                let middle = shown(area.midX, area.midY)
                #expect(abs(middle.x) < 0.01 && abs(middle.y) < 0.01, "rotation \(rotation), flips \(flips): \(middle)")
                let corners = [shown(area.minX, area.minY), shown(area.maxX, area.minY), shown(area.minX, area.maxY), shown(area.maxX, area.maxY)]
                #expect(corners.allSatisfy { abs($0.x) < 400.01 && abs($0.y) < 300.01 }, "rotation \(rotation): \(corners)")
                // As large as the view allows: the area touches two opposite edges of it.
                let xs = corners.map(\.x), ys = corners.map(\.y)
                let touches = (xs.min()! < -399.99 && xs.max()! > 399.99) || (ys.min()! < -299.99 && ys.max()! > 299.99)
                #expect(touches, "rotation \(rotation): \(corners)")
            }
        }
        // Held to the image, the origin moved and the size stayed: the middle of that rectangle is not the area's.
        let shifted = ViewTransform.openingOrigin(content: CGRect(x: 0, y: 0, width: 532, height: 258), width: 512, height: 256, scale: 1, pixelRatio: 1)
        let kept = ViewTransform.openingOrigin(content: area, width: 512, height: 256, scale: 1, pixelRatio: 1)
        #expect(kept.x - shifted.x == 10 && shifted.y - kept.y == 1)
    }

    @Test func theFramesOfAMissingReferenceAreListedOrAll() {
        #expect(PresentationStateOverlay.framesDescription([]) == "all")
        #expect(PresentationStateOverlay.framesDescription([1, 2]) == "1,2")
    }
}
