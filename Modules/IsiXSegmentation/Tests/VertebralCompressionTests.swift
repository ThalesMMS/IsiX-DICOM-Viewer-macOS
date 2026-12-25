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
import IsiXSegmentation

@Suite struct VertebralCompressionTests {
    enum Shape { case normal, mildWedge, anterior, middle, broken, partial }

    /// Three bodies with an independent analytic height at each column.
    func exam(_ shape: Shape, reversed: Bool = false, angle: Double = 0,
                      wrongOrder: Bool = false) throws -> AnatomyMaskReview {
        let w = 64, h = 48, slices = 60
        var mask = Data(count: w * h * slices), levels = mask
        for k in 0..<slices {
            let z = reversed ? slices - 1 - k : k
            let slot = z / 20
            let start = slot * 20 + 4
            for y in 12..<37 {
                var height = 12
                if slot == 1 {
                    if shape == .mildWedge, y < 21 { height = 11 }
                    if shape == .anterior, y < 21 { height = 5 }
                    if shape == .middle, (20...28).contains(y) { height = 6 }
                    if shape == .broken, (20...28).contains(y), z == start + 5 { continue }
                }
                guard (start..<(start + height)).contains(z) else { continue }
                let xmin = slot == 1 && shape == .partial ? 0 : 10
                for x in xmin..<54 {
                    let i = (k * h + y) * w + x
                    mask[i] = 1
                    levels[i] = UInt8(wrongOrder ? 3 - slot : 1 + slot)
                }
            }
        }
        let key = MaskVolumeKey(studyInstanceUID: "1.1", seriesInstanceUID: "2.25.12", frameOfReferenceUID: "1.3", phase: 1)
        let placement = MaskPlacement(orientation: [cos(angle), sin(angle), 0, -sin(angle), cos(angle), 0],
                                      origins: (0..<slices).map { SIMD3(0,0,Double($0) * (reversed ? -2 : 2)) },
                                      columnSpacing: 0.8, rowSpacing: 1)
        func layer(_ data: Data, _ names: [String]) throws -> MaskLayer {
            let volume = try MaskLabelVolume(columns: w, rows: h, slices: slices, storage: .uint8(data))
            return try MaskLayer(name: "Synthetic", key: key, volume: volume,
                labels: names.enumerated().map { MaskLabel(value: $0.offset + 1, name: $0.element,
                                                            red: 1, green: 0, blue: 0) },
                placement: placement)
        }
        let bodies = try layer(mask, ["Vertebral body"])
        let map = try layer(levels, ["L1 vertebra", "T12 vertebra", "T11 vertebra"])
        return try AnatomyMaskReview(source: bodies, label: bodies.labels[0], context: map)
    }

    @Test func anteriorAndMiddleLossStayAtTheSameLevel() throws {
        for reversed in [true, false] {
            for angle in [0.0, 0.48] {
                for shape in [Shape.normal, .mildWedge, .anterior, .middle] {
                    let study = try exam(shape, reversed: reversed, angle: angle)
                    let piece = try #require(study.pieces.first { $0.level == "T12" })
                    let result = VertebralCompression.assess(piece, among: study.pieces) { _ in 150 }
                    #expect(result == (shape == .anterior || shape == .middle ? .candidate : .noCandidate))
                    let measured = try #require(piece.vertebra).heights
                    #expect(abs(measured.x - (shape == .anterior ? 10 : (shape == .mildWedge ? 22 : 24))) <= 0.5)
                    #expect(abs(measured.y - (shape == .middle ? 12 : 24)) <= 0.5)
                    #expect(abs(measured.z - 24) <= 0.5)
                }
            }
        }
    }

    @Test func missingEvidenceAndConfoundersCauseAbstention() throws {
        var study = try exam(.middle)
        func result(_ sample: Float?) -> VertebralCompression.Outcome {
            VertebralCompression.assess(study.pieces[1], among: study.pieces) { _ in sample }
        }
        #expect(result(nil) == .missingCT)
        #expect(result(.nan) == .missingCT)
        #expect(result(2500) == .metal)
        #expect(VertebralCompression.assess(study.pieces[1], among: [study.pieces[1]]) { _ in 150 } == .context)
        let id = study.pieces[1].id
        for limit in [AnatomyMaskReview.Limitation.endplates, .previousDeformity, .numbering, .implant] {
            try study.revise(id, .limitation(limit))
            #expect(result(150) == (limit == .implant ? .metal : (limit == .numbering ? .numbering : .unstable)))
        }
        study = try exam(.middle, wrongOrder: true)
        #expect(result(150) == .numbering)
        study = try exam(.broken)
        #expect(result(150) == .unstable)
        study = try exam(.partial)
        #expect(result(150) == .incomplete)
    }
}
