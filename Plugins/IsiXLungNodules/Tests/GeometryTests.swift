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
import TotalSegmentatorCore
import TotalSegmentatorPluginEngine

@main enum GeometryTests {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try LungPipeline.validateReferenceCrop(in: temporary)
            exit(1)
        } catch LungPipeline.Failure.missingModels {}
        try Data(#"{"dataset":298,"dtype":"float16"}"#.utf8)
            .write(to: temporary.appendingPathComponent("mlx-manifest.json"))
        do {
            try LungPipeline.validateReferenceCrop(in: temporary)
            exit(1)
        } catch LungNetwork.Failure.invalidBundle {}
        print("Missing crop and untrusted manifest refused")
        func floats(_ name: String) throws -> [Float] {
            try Data(contentsOf: folder.appendingPathComponent(name + ".f32")).withUnsafeBytes {
                Array($0.bindMemory(to: Float.self))
            }
        }
        let values = try floats("grid")
        let expected = try floats("prepared")
        let scores = try floats("scores")
        let labels = try Data(contentsOf: folder.appendingPathComponent("restored.u8"))
        let rows = 29, columns = 37, slices = 21, plane = rows * columns
        let plan = try LungPipeline.preprocessing()
        for reverse in [false, true] {
            let grid = try VolumeGrid(columns: columns, rows: rows, slices: (0..<slices).map { z in
                let position = Double(reverse ? slices - z - 1 : z) * 2.5
                return SliceGeometry(position: SIMD3(0,0,position), rowDirection: SIMD3(1,0,0),
                                     columnDirection: SIMD3(0,1,0), columnSpacing: 0.75, rowSpacing: 1.125)
            })
            func native(_ i: Int) -> Int {
                reverse ? (slices - 1 - i / plane)*plane + i % plane : i
            }
            let image = try SourceVolume.view(values.indices.map { values[native($0)] }, on: grid)
            let prepared = try CompactPreprocessing.prepare(image, plan: plan, outerSpacing: [1.5,1.5,1.5])
            guard prepared.image.samples.count == expected.count, scores.count == 3 * expected.count,
                  prepared.image.samples.allSatisfy(\.isFinite) else { throw LungNetwork.Failure.invalidShape }
            let error = zip(prepared.image.samples, expected).map { abs($0-$1) }.max()!
            let actual = try CompactLabelRestoration.restore(scores: scores, channels: 3, prepared: prepared,
                                                             labels: LungPipeline.labels, roundsToFloat16: false)
            let different = labels.indices.filter { actual.label(at: $0) != Int(labels[native($0)]) }
            print("Reversed", reverse, "max normalized error", error, "label mismatches", different.count)
            guard error <= 0.00000016, different.isEmpty else { exit(1) }
        }
    }
}
