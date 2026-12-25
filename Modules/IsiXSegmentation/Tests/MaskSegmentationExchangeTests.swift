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

    /// What names a saved layer is what the reader makes of its file.
    @Test func aSavedLayerIsKnownByWhatItsFileGivesBack() throws {
        let values: [UInt16] = [0, 1, 2, 3, 3, 9, 1, 0]
        func made(_ value: Int, _ name: String = "a") -> MaskLabel { MaskLabel(value: value, name: name, red: 1, green: 0, blue: 0) }
        let narrow = MaskLabelVolume.Storage.uint8(Data(values.map { UInt8($0) }))
        let wide = MaskLabelVolume.Storage.uint16(values.withUnsafeBytes { Data($0) })
        for (storage, labels, bytes) in [(narrow, [made(1), made(3)], 1), (wide, [made(1), made(3)], 1),
                                         (wide, [made(1), made(300)], 2), (narrow, [made(1), made(2), made(3), made(9)], 1)] {
            let volume = try MaskLabelVolume(columns: 2, rows: 2, slices: 2, storage: storage)
            var file = MaskLabelMapAssembly(columns: 2, rows: 2, slices: 2, largestNumber: labels.map(\.value).max() ?? 0)
            for (slice, plane) in MaskSegmentPlan.planes(of: volume, labels: labels).enumerated() {
                try file.place(plane, slice: slice, background: 0)
            }
            let read = try file.volume()
            #expect(read.bytesPerLabel == bytes)
            for slice in 0..<2 { #expect(MaskSegmentPlan.readBack(slice: slice, of: volume, labels: labels) == read.plane(slice)) }
        }
        let complete = try MaskLabelVolume(columns: 2, rows: 2, slices: 2, storage: narrow)
        #expect(MaskSegmentPlan.readBack(slice: 1, of: complete, labels: [made(1), made(2), made(3), made(9)]) == complete.plane(1))
        #expect(MaskSegmentPlan.readBackName(of: made(4, " Liver lesion ")) == "Liver lesion")
        #expect(MaskSegmentPlan.readBackName(of: made(4, "")) == "Segment 4")
        #expect(MaskSegmentPlan.readBackName(of: made(4, String(repeating: "x", count: 70))).count == 64)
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

    @Test func referencesCannotOverrideGeometryOrSelectAnotherPhase() {
        let source = MaskSourceSlice(sopInstanceUID: "2.25.123", frameNumber: 1, origin: .zero, orientation: Self.axial,
                                     pixelSpacing: SIMD2(0.5, 1), frameOfReferenceUID: "2.25.12")
        let matcher = MaskSliceMatcher(slices: [source], allowsUnknownInstances: false)
        let first = MaskFramePlace.Reference(sopInstanceUID: "2.25.123", frameNumbers: [1])
        let second = MaskFramePlace.Reference(sopInstanceUID: "2.25.123", frameNumbers: [2])
        let whole = MaskFramePlace.Reference(sopInstanceUID: "2.25.123")
        let other = MaskFramePlace.Reference(sopInstanceUID: "2.25.124")
        func place(_ refs: [MaskFramePlace.Reference], origin: SIMD3<Double> = .zero, axes: [Double] = Self.axial,
                   spacing: SIMD2<Double> = SIMD2(0.5, 1), uid: String = "2.25.12") -> MaskFramePlace {
            MaskFramePlace(references: refs, origin: origin, orientation: axes, pixelSpacing: spacing, frameOfReferenceUID: uid)
        }
        #expect(matcher.slice(of: place([first, first, whole], origin: SIMD3(0, 0, 0.01))) == 0)
        #expect(matcher.slice(of: place([])) == 0)
        #expect(matcher.slice(of: place([second])) == nil)
        #expect(matcher.slice(of: place([whole, second])) == nil)
        #expect(matcher.slice(of: place([other])) == nil)
        #expect(matcher.slice(of: place([first], origin: SIMD3(0, 0, 100))) == nil)
        #expect(matcher.slice(of: place([first], axes: [-1, 0, 0, 0, -1, 0])) == nil)
        #expect(matcher.slice(of: place([first], spacing: SIMD2(1, 0.5))) == nil)
        #expect(matcher.slice(of: place([first], uid: "2.25.13")) == nil)
        let duplicate = MaskSliceMatcher(slices: [source, source])
        #expect(duplicate.slice(of: place([])) == nil)
        #expect(duplicate.slice(of: place([first])) == nil)
    }

    /// Slices 2.5 mm apart; `images` names each, `1.2.<slice>` by default.
    private static func stack(_ count: Int = 6, frame: String = "1.9", images: ((Int) -> (String, Int?))? = nil) -> [MaskSourceSlice] {
        (0..<count).map { index in
            let image = images?(index) ?? ("1.2.\(index)", nil)
            return MaskSourceSlice(sopInstanceUID: image.0, frameNumber: image.1, origin: SIMD3(0, 0, Double(index) * 2.5),
                                   orientation: axial, pixelSpacing: SIMD2(1, 1), frameOfReferenceUID: frame)
        }
    }

    /// The frames of an object written over `slices`, as a reader sees them.
    private static func frames(_ slices: [MaskSourceSlice], moved: Double = 0, axes: [Double] = axial, step: Double = 1,
                               frame: String = "1.9") -> [MaskFramePlace] {
        slices.map { slice in
            let references = slice.sopInstanceUID.map {
                [MaskFramePlace.Reference(sopInstanceUID: $0, frameNumbers: slice.frameNumber.map { [$0] } ?? [])]
            } ?? []
            return MaskFramePlace(references: references, origin: slice.origin + SIMD3(0, 0, moved), orientation: axes,
                                  pixelSpacing: SIMD2(step, step), frameOfReferenceUID: frame)
        }
    }

    @Test func aLayerKeepsTheImagesItWasLaidOn() throws {
        let origins = Self.stack().map(\.origin)
        func layer(_ images: [MaskSliceImage?]) throws -> MaskLayer {
            try MaskLayer(name: "liver",
                          key: MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "1.2", frameOfReferenceUID: "1.9", phase: 0),
                          volume: MaskLabelVolume(columns: 2, rows: 2, slices: 6, storage: .uint8(Data(count: 24))), labels: [],
                          placement: MaskPlacement(orientation: Self.axial, origins: origins), sliceImages: images)
        }
        let own = try layer((0..<6).map { MaskSliceImage(sopInstanceUID: "1.2.\($0)", frameNumber: nil) })
        let sources = try #require(own.sourceSlices)
        #expect(sources.map(\.sopInstanceUID) == (0..<6).map { "1.2.\($0)" } && sources.map(\.origin) == origins)
        // The series was turned end for end or resliced after the layer was
        // laid: its frames still find the images of the series read again.
        for shown in [Self.stack(), Self.stack().reversed()] {
            let expected = origins.map { origin in shown.firstIndex { $0.origin == origin } }
            #expect(MaskSliceMatcher(slices: shown).slices(of: Self.frames(sources)) == expected)
        }
        let multiframe = try layer((0..<6).map { MaskSliceImage(sopInstanceUID: "1.5", frameNumber: $0 + 1) })
        #expect(multiframe.sourceSlices?.map(\.frameNumber) == [1, 2, 3, 4, 5, 6])
        // Copies of one image, an image unknown or missing: positions only.
        let first = MaskSliceImage(sopInstanceUID: "1.2.0", frameNumber: nil)
        #expect(MaskSliceImage(sopInstanceUID: "", frameNumber: nil) == nil)
        for images in [Array(repeating: first, count: 6), [first, nil, nil, nil, nil, nil], [first], []] {
            let laid = try layer(images)
            #expect(laid.sliceImages == nil && laid.sourceSlices?.allSatisfy { $0.sopInstanceUID == nil && $0.frameNumber == nil } == true)
            #expect(laid.sourceSlices?.map(\.origin) == origins)
        }
    }

    @Test func framesThatAllNameOneImageLieWhereTheirPositionsSay() {
        // Written after a change of plane and back: every frame names the first image.
        let written = Self.frames(Self.stack { _ in ("1.2.0", nil) })
        let native = MaskSliceMatcher(slices: Self.stack())
        #expect(written.map(native.slice(of:)) == [0, nil, nil, nil, nil, nil])
        #expect(native.slices(of: written) == [0, 1, 2, 3, 4, 5])
        #expect(MaskSliceMatcher(slices: Self.stack(), allowsUnknownInstances: false).slices(of: written) == [0, 1, 2, 3, 4, 5])
        let frames = MaskSliceMatcher(slices: Self.stack { ("1.5", $0 + 1) })
        #expect(frames.slices(of: Self.frames(Self.stack { _ in ("1.5", 1) })) == [0, 1, 2, 3, 4, 5])

        // The position still has to be one of the series, in its orientation,
        // spacing, frame of reference and phase.
        let one = Self.stack { _ in ("1.2.0", nil) }
        #expect(native.slices(of: Self.frames(one, moved: 1.25)).allSatisfy { $0 == nil })
        #expect(native.slices(of: Self.frames(one, axes: [0, 1, 0, 0, 0, 1])).allSatisfy { $0 == nil })
        #expect(native.slices(of: Self.frames(one, step: 0.5)).allSatisfy { $0 == nil })
        #expect(native.slices(of: Self.frames(one, frame: "1.8")).allSatisfy { $0 == nil })
        let otherPhase = MaskSliceMatcher(slices: Self.stack { ("1.3.\($0)", nil) }, allowsUnknownInstances: false)
        #expect(otherPhase.slices(of: written).allSatisfy { $0 == nil })
        // One frame wrong among frames that name their images stays refused.
        var mixed = Self.frames(Self.stack())
        mixed[3] = written[3]
        #expect(native.slices(of: mixed) == [0, 1, 2, nil, 4, 5])
    }

    @Test func aReslicedStackTakesFramesByPosition() {
        // Every slice shown keeps the record of the first image.
        let written = Self.frames(Self.stack())
        #expect(MaskSliceMatcher(slices: Self.stack { _ in ("1.2.0", nil) }).slices(of: written) == [0, 1, 2, 3, 4, 5])
        // A phase of a time series, whose frames name its first image or none of it.
        let shown = MaskSliceMatcher(slices: Self.stack { _ in ("1.5", 1) }, allowsUnknownInstances: false)
        #expect(shown.slices(of: Self.frames(Self.stack { ("1.5", $0 + 1) })) == [0, 1, 2, 3, 4, 5])
        #expect(shown.slices(of: Self.frames(Self.stack { ("1.5", $0 + 7) })).allSatisfy { $0 == nil })
    }

    @Test func overlappingSegmentsGoToFurtherLayersUpToTheLimit() throws {
        var layering = MaskSegmentLayering(columns: 2, rows: 2, slices: 1, largestNumber: 6, maximumLayers: 2)
        var placed = [try layering.place(segment: 1, frames: [(0, [1, 1, 0, 0])]),
                      try layering.place(segment: 2, frames: [(0, [0, 0, 1, 0])]),
                      try layering.place(segment: 3, frames: [(0, [0, 1, 1, 0])])]
        #expect(placed == [0, 0, 1])
        #expect(!layering.overlapped)
        // A third layer is not allowed: the last one takes the segment over what it holds.
        placed.append(try layering.place(segment: 4, frames: [(0, [1, 1, 1, 1])]))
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
        try layering.place(segment: 300, frames: [(0, [0, 127, 128, 255])], threshold: 128)
        let volume = try #require(try layering.volumes().first?.volume)
        #expect(volume.bytesPerLabel == 2)
        #expect(volume.storage.data == [UInt16(0), 0, 300, 300].withUnsafeBytes { Data($0) })
    }

    @Test func labelMapPlanesLandOnTheirSlicesWithoutTheBackground() throws {
        var assembly = MaskLabelMapAssembly(columns: 2, rows: 1, slices: 3, largestNumber: 5)
        let placed = [try assembly.place(.uint8([5, 1]), slice: 2, background: 1),
                      try assembly.place(.uint16([3, 0]), slice: 0, background: 1),
                      try assembly.place(.uint8([1, 2, 3]), slice: 1, background: nil)]
        #expect(placed == [true, true, false])
        #expect(try assembly.volume().storage.data == Data([3, 0, 0, 0, 5, 0]))
    }

    @Test func aNumberTooLargeForTheLabelsIsRefusedNotTakenForAnother() throws {
        // 300 in eight bits would be 44, another segment, or a crash.
        var narrow = MaskSegmentLayering(columns: 2, rows: 1, slices: 1, largestNumber: 5)
        #expect(throws: MaskLayerError.self) { try narrow.place(segment: 300, frames: [(0, [1, 0])]) }
        #expect(try narrow.volumes().isEmpty)
        var wide = MaskSegmentLayering(columns: 2, rows: 1, slices: 1, largestNumber: 300)
        #expect(throws: MaskLayerError.self) { try wide.place(segment: 65_536, frames: [(0, [1, 0])]) }
        var map = MaskLabelMapAssembly(columns: 4, rows: 1, slices: 1, largestNumber: 44)
        #expect(throws: MaskLayerError.self) { try map.place(.uint16([300, 44, 7, 256]), slice: 0, background: nil) }
        // The background is no label, whatever its number.
        #expect(try map.place(.uint16([300, 44, 7, 300]), slice: 0, background: 300))
        #expect(try map.volume().storage.data == Data([0, 44, 7, 0]))
    }
}
