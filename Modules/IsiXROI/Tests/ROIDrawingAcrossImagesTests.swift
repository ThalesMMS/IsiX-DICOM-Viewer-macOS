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
@testable import IsiXROI

struct ROIDrawingAcrossImagesTests {

    @Test func changingSpacingKeepsPatientPosition() {
        let old = CGSize(width: 1, height: 2)
        let new = CGSize(width: 0.5, height: 0.5)
        for centres in [true, false] {
            let shift = ROIPlanarGeometry.translation(from: CGPoint(x: 2, y: 3), spacing: old,
                                                       to: CGPoint(x: 1, y: 4), newSpacing: new, centres: centres)
            let mapped = CGPoint(x: (10.5 + shift.x) * 2, y: (20.5 + shift.y) * 4)
            #expect(mapped == (centres ? CGPoint(x: 22.5, y: 78.5) : CGPoint(x: 23, y: 80)))
        }
    }

    @Test func aFusedSeriesMovedByHandIsMeasuredWhereItIsDrawn() {
        let ct = CGSize(width: 1, height: 1), pet = CGSize(width: 4, height: 4), origin = CGPoint(x: -250, y: -240)
        for centres in [true, false] {
            // The pixel (3, 5) of the PET, moved by hand, is drawn on the corner of the CT.
            let shown = ROIPlanarGeometry.origin(ofImageShowing: CGPoint(x: 3, y: 5), atTheCornerOf: origin, spacing: ct, newSpacing: pet, centres: centres)
            let shift = ROIPlanarGeometry.translation(from: origin, spacing: ct, to: shown, newSpacing: pet, centres: centres)
            for point in [CGPoint.zero, CGPoint(x: 40, y: 12)] {
                #expect(CGPoint(x: (point.x + shift.x) / 4, y: (point.y + shift.y) / 4) == CGPoint(x: 3 + point.x / 4, y: 5 + point.y / 4))
            }
        }
    }

    private let axial: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    private let coronal: [Double] = [1, 0, 0, 0, 0, -1, 0, 1, 0]

    private func grid(width: Int = 512, height: Int = 512, spacing: Double = 0.7,
                      originX: Double = -180, originY: Double = -200, orientation: [Double]? = nil) -> ROIEditingSession.ImageGrid {
        .init(width: width, height: height, spacingX: spacing, spacingY: spacing,
              originX: originX, originY: originY, orientation: orientation ?? axial)
    }

    private func drawn(_ type: Int, mode: Int = ROISelection.drawing, aliased: Bool = false, betweenSlices: Bool = false) -> ROIEditingSession.DrawnROI {
        .init(mode: mode, type: type, aliased: aliased, betweenSlices: betweenSlices)
    }

    @Test func aPolygonOrAnAngleBeingDrawnGoesWithTheImage() {
        for type in [10, 11, 12, 26, 27] {
            #expect(ROIEditingSession.carriesDrawnROI(drawn(type), from: grid(), to: grid(), sameSeries: true))
        }
    }

    @Test func onlyAROIStillBeingDrawnGoes() {
        for mode in [ROISelection.sleep, ROISelection.selected, ROISelection.selectedModify] {
            #expect(!ROIEditingSession.carriesDrawnROI(drawn(10, mode: mode), from: grid(), to: grid(), sameSeries: true))
        }
    }

    @Test func theROIsDrawnWhileDraggingStay() {
        // Length, rectangle, oval, pencil, 2D point.
        for type in [5, 6, 9, 15, 19] {
            #expect(!ROIEditingSession.carriesDrawnROI(drawn(type), from: grid(), to: grid(), sameSeries: true))
        }
    }

    @Test func anAliasOrALengthThroughTheVolumeIsLeftToItsOwnRules() {
        #expect(!ROIEditingSession.carriesDrawnROI(drawn(10, aliased: true), from: grid(), to: grid(), sameSeries: true))
        #expect(!ROIEditingSession.carriesDrawnROI(drawn(10, betweenSlices: true), from: grid(), to: grid(), sameSeries: true))
    }

    @Test func anotherSeriesFinishesTheROI() {
        #expect(!ROIEditingSession.carriesDrawnROI(drawn(10), from: grid(), to: grid(), sameSeries: false))
    }

    @Test func pixelsThatMeanAnotherPlaceFinishTheROI() {
        let here = grid()
        for there in [grid(width: 256), grid(height: 400), grid(spacing: 0.8), grid(originX: -179), grid(originY: -150),
                      grid(orientation: coronal), grid(orientation: [1, 0, 0])] {
            #expect(!ROIEditingSession.carriesDrawnROI(drawn(10), from: here, to: there, sameSeries: true))
        }
    }

    @Test func aPolygonOrAnAngleBeingDrawnStaysDrawnWhenItsImageIsShownAgain() {
        // The wheel event that begins a trackpad gesture turns no image.
        for type in [10, 11, 12, 26, 27] {
            #expect(ROIEditingSession.keepsDrawnROI(drawn(type)))
        }
    }

    @Test func showingTheImageAgainStillStopsEveryOtherEdition() {
        for mode in [ROISelection.sleep, ROISelection.selected, ROISelection.selectedModify] {
            #expect(!ROIEditingSession.keepsDrawnROI(drawn(10, mode: mode)))
        }
        for type in [5, 6, 9, 15, 19] {
            #expect(!ROIEditingSession.keepsDrawnROI(drawn(type)))
        }
        #expect(!ROIEditingSession.keepsDrawnROI(drawn(10, aliased: true)))
        #expect(!ROIEditingSession.keepsDrawnROI(drawn(10, betweenSlices: true)))
    }

    @Test func theRoundingOfTheFilesIsTheSamePlace() {
        #expect(ROIEditingSession.carriesDrawnROI(drawn(10), from: grid(), to: grid(spacing: 0.7 + 1e-8, originX: -180.0004),
                                                  sameSeries: true))
        // A plane turned less than about 8° is parallel, as the contour join takes it.
        let tilted: [Double] = [1, 0, 0, 0, 0.995, -0.0998, 0, 0.0998, 0.995]
        #expect(ROIEditingSession.carriesDrawnROI(drawn(10), from: grid(), to: grid(orientation: tilted), sameSeries: true))
    }
}
