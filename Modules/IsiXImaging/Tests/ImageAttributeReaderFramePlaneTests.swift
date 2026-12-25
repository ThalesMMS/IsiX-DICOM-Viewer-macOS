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

/// Where an enhanced object states the plane of its frames: once in the shared
/// groups, or frame by frame, in the patient or in an ultrasound volume.
extension ImageAttributeReaderTests {
    private func item(_ sequence: String, _ attribute: String, _ values: [String]) -> [String: [FakeDataset]] {
        [sequence: [FakeDataset([attribute: values])]]
    }

    /// The geometry of each frame of an object with the shared groups `shared`
    /// and an item of `frames` for each frame.
    private func planes(shared: [String: [FakeDataset]], frames: [[String: [FakeDataset]]]) throws -> [ImagePlaneGeometry] {
        let measures = ["PixelMeasuresSequence": [FakeDataset(["PixelSpacing": ["1", "1"], "SliceThickness": "2"])]]
        let object = FakeDataset(["Rows": "8", "Columns": "8"], sequences: [
            "SharedFunctionalGroupsSequence": [FakeDataset(sequences: shared.merging(measures) { $1 })],
            "Per-frameFunctionalGroupsSequence": frames.map { FakeDataset(sequences: $0) },
        ])
        return try frames.indices.map { frame in
            var context = ImageAttributeReadingContext()
            context.numberOfFrames = frames.count
            context.frame = frame
            return try read(object, context: context).attributes.geometry
        }
    }

    @Test(arguments: [1, 3])
    func aPositionInTheSharedGroupsIsThatOfEveryFrame(count: Int) throws {
        let shared = item("PlanePositionSequence", "ImagePositionPatient", ["-120", "-90", "55"])
            .merging(item("PlaneOrientationSequence", "ImageOrientationPatient", ["1", "0", "0", "0", "1", "0"])) { $1 }
        for plane in try planes(shared: shared, frames: Array(repeating: [:], count: count)) {
            #expect([plane.originX, plane.originY, plane.originZ] == [-120, -90, 55])
            #expect(plane.isOriginDefined && plane.sliceLocation == 55)
        }
    }

    @Test func aFramesOwnPositionWinsOverTheSharedOne() throws {
        let shared = item("PlanePositionSequence", "ImagePositionPatient", ["-120", "-90", "55"])
            .merging(item("PlaneOrientationSequence", "ImageOrientationPatient", ["1", "0", "0", "0", "1", "0"])) { $1 }
        let own = item("PlanePositionSequence", "ImagePositionPatient", ["-100", "-80", "60"])
        let read = try planes(shared: shared, frames: [own, [:]])
        #expect(read.map(\.originX) == [-100, -120] && read.map(\.originY) == [-80, -90])
        #expect(read.map(\.sliceLocation) == [60, 55])
    }

    @Test func anUltrasoundVolumeStatesTheOrientationOfItsFrames() throws {
        let axial = item("PlaneOrientationVolumeSequence", "ImageOrientationVolume", ["1", "0", "0", "0", "1", "0"])
        let positions = ["0", "1.5", "3"].map { item("PlanePositionVolumeSequence", "ImagePositionVolume", ["0", "0", $0]) }
        for stack in [try planes(shared: axial, frames: positions),
                       try planes(shared: [:], frames: positions.map { $0.merging(axial) { $1 } })] {
            #expect(stack.allSatisfy { $0.orientation == [1, 0, 0, 0, 1, 0, 0, 0, 1] })
            #expect(stack.map(\.sliceLocation) == [0, 1.5, 3])
        }
        // The first frame turned: its own orientation, over the shared one.
        let turned = item("PlaneOrientationVolumeSequence", "ImageOrientationVolume", ["1", "0", "0", "0", "0", "-1"])
        #expect(try planes(shared: axial, frames: [positions[1].merging(turned) { $1 }])[0].orientation == [1, 0, 0, 0, 0, -1, 0, 1, 0])
    }

    /// A sequence with no item states nothing, and does not stop the reading.
    @Test func anEmptyPlaneSequenceIsPassedOver() throws {
        let plane = try planes(shared: ["PlanePositionSequence": [], "PlaneOrientationVolumeSequence": []],
                               frames: [["PlaneOrientationVolumeSequence": []]])[0]
        #expect(!plane.isOriginDefined && plane.sliceThickness == 2)
    }
}
