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
@testable import IsiXSegmentation

@Suite struct MaskSegmentationExchangeTests {
    private static let axial = [1.0, 0, 0, 0, 1, 0]

    @Test func colourTravelsThroughCIELabAndBack() throws {
        for (red, green, blue) in [(1.0, 0.0, 0.0), (0.0, 1.0, 0.0), (0.0, 0.0, 1.0), (0.5, 0.25, 0.75),
                                   (1.0, 1.0, 1.0), (0.0, 0.0, 0.0), (0.2, 0.8, 0.4)] {
            let lab = MaskCIELab.dicomValue(red: red, green: green, blue: blue)
            let back = try #require(MaskCIELab.rgb(dicomValue: lab))
            #expect(abs(back.red - red) < 1e-3 && abs(back.green - green) < 1e-3 && abs(back.blue - blue) < 1e-3,
                    "\(red), \(green), \(blue) came back as \(back)")
        }
        // White is L* 100 with a* and b* at their middle; black is all zero lightness.
        #expect(MaskCIELab.dicomValue(red: 1, green: 1, blue: 1) == [65535, 32896, 32896])
        #expect(MaskCIELab.dicomValue(red: 0, green: 0, blue: 0)[0] == 0)
        #expect(MaskCIELab.rgb(dicomValue: [1, 2]) == nil)
    }

    @Test func labelsBecomeSegmentsNumberedByValueWithTissueWhenUncoded() {
        let liver = MaskCodedConcept(value: "10200004", scheme: "SCT", meaning: "Liver")
        let labels = [MaskLabel(value: 7, name: "liver", red: 1, green: 0, blue: 0, type: liver),
                      MaskLabel(value: 2, name: "lesion", red: 0, green: 1, blue: 0)]
        let segments = MaskSegmentPlan.segments(of: labels)
        #expect(segments.map(\.number) == [2, 7])
        #expect(segments[0].category == MaskSegmentCodes.tissue && segments[0].type == MaskSegmentCodes.tissue)
        #expect(segments[1].type == liver && segments[1].category == MaskSegmentCodes.tissue)
        // Read back, the uncoded label stays uncoded and the coded one keeps its type.
        let read = segments.map { MaskSegmentDescription(number: $0.number, name: $0.label.name, cielab: $0.cielab,
                                                          category: $0.category, type: $0.type).label }
        #expect(read[0].category == nil && read[0].type == nil && read[0].name == "lesion")
        #expect(read[1].type == liver && abs(read[1].red - 1) < 1e-3)
    }

    @Test func unlabelledVoxelsAreWrittenAsBackground() throws {
        let volume = try MaskLabelVolume(columns: 2, rows: 2, slices: 2, storage: .uint8(Data([0, 1, 2, 3, 3, 2, 1, 9])))
        let labels = [MaskLabel(value: 1, name: "a", red: 1, green: 0, blue: 0),
                      MaskLabel(value: 3, name: "b", red: 0, green: 0, blue: 1)]
        #expect(MaskSegmentPlan.planes(of: volume, labels: labels) == [.uint8([0, 1, 0, 3]), .uint8([3, 0, 1, 0])])
        let wide = try MaskLabelVolume(columns: 2, rows: 1, slices: 1,
                                       storage: .uint16([UInt16(300), 4].withUnsafeBytes { Data($0) }))
        #expect(MaskSegmentPlan.planes(of: wide, labels: [MaskLabel(value: 300, name: "c", red: 0, green: 1, blue: 0)])
                == [.uint16([300, 0])])
    }

    @Test func framesMatchByReferenceThenByPosition() {
        let slices = (0..<4).map { MaskSourceSlice(sopInstanceUID: "1.2.\($0)", frameNumber: nil,
                                                   origin: SIMD3(0, 0, Double($0) * 2.5), orientation: Self.axial) }
        let matcher = MaskSliceMatcher(slices: slices)
        #expect(matcher.slice(of: MaskFramePlace(references: [.init(sopInstanceUID: "1.2.3")], origin: nil, orientation: nil)) == 3)
        // An unknown image falls back to the position, which rounding moves a little.
        #expect(matcher.slice(of: MaskFramePlace(references: [.init(sopInstanceUID: "9.9")],
                                                 origin: SIMD3(0.01, 0, 5.02), orientation: Self.axial)) == 2)
        // Between two slices, in another orientation, or without a position: none.
        #expect(matcher.slice(of: MaskFramePlace(references: [], origin: SIMD3(0, 0, 1.25), orientation: Self.axial)) == nil)
        #expect(matcher.slice(of: MaskFramePlace(references: [], origin: SIMD3(0, 0, 5), orientation: [1, 0, 0, 0, 0, -1])) == nil)
        #expect(matcher.slice(of: MaskFramePlace(references: [], origin: nil, orientation: nil)) == nil)
    }

    @Test func framesOfOneMultiFrameImageMatchByFrameNumber() {
        let slices = (0..<3).map { MaskSourceSlice(sopInstanceUID: "1.5", frameNumber: $0 + 1,
                                                   origin: SIMD3(0, 0, Double($0)), orientation: Self.axial) }
        let matcher = MaskSliceMatcher(slices: slices)
        #expect(matcher.slice(of: MaskFramePlace(references: [.init(sopInstanceUID: "1.5", frameNumbers: [2])],
                                                 origin: nil, orientation: nil)) == 1)
        // The whole image named: its frames are told apart by position.
        #expect(matcher.slice(of: MaskFramePlace(references: [.init(sopInstanceUID: "1.5")],
                                                 origin: SIMD3(0, 0, 2), orientation: nil)) == 2)
    }

    @Test func overlappingSegmentsGoToFurtherLayersUpToTheLimit() throws {
        var layering = MaskSegmentLayering(columns: 2, rows: 2, slices: 1, largestNumber: 6, maximumLayers: 2)
        var placed = [layering.place(segment: 1, frames: [(0, [1, 1, 0, 0])]),
                      layering.place(segment: 2, frames: [(0, [0, 0, 1, 0])]),
                      layering.place(segment: 3, frames: [(0, [0, 1, 1, 0])])]
        #expect(placed == [0, 0, 1])
        #expect(!layering.overlapped)
        // A third layer is not allowed: the last one takes the segment over what it holds.
        placed.append(layering.place(segment: 4, frames: [(0, [1, 1, 1, 1])]))
        #expect(placed.last == 1)
        #expect(layering.overlapped)
        let volumes = try layering.volumes()
        #expect(volumes.map(\.values) == [[1, 2], [3, 4]])
        #expect(volumes[0].volume.storage.data == Data([1, 1, 2, 0]))
        #expect(volumes[1].volume.storage.data == Data([4, 4, 4, 4]))
    }

    @Test func fractionalValuesCountFromHalfTheirMaximum() throws {
        #expect(MaskSegmentLayering.fractionalThreshold(maximum: 255) == 128)
        #expect(MaskSegmentLayering.fractionalThreshold(maximum: 1) == 1)
        #expect(MaskSegmentLayering.fractionalThreshold(maximum: 100) == 50)
        var layering = MaskSegmentLayering(columns: 4, rows: 1, slices: 1, largestNumber: 300)
        layering.place(segment: 300, frames: [(0, [0, 127, 128, 255])], threshold: 128)
        let volume = try #require(try layering.volumes().first?.volume)
        #expect(volume.bytesPerLabel == 2)
        #expect(volume.storage.data == [UInt16(0), 0, 300, 300].withUnsafeBytes { Data($0) })
    }

    @Test func labelMapPlanesLandOnTheirSlicesWithoutTheBackground() throws {
        var assembly = MaskLabelMapAssembly(columns: 2, rows: 1, slices: 3, largestNumber: 5)
        let placed = [assembly.place(.uint8([5, 1]), slice: 2, background: 1),
                      assembly.place(.uint16([3, 0]), slice: 0, background: 1),
                      assembly.place(.uint8([1, 2, 3]), slice: 1, background: nil)]
        #expect(placed == [true, true, false])
        #expect(try assembly.volume().storage.data == Data([3, 0, 0, 0, 5, 0]))
    }
}
