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
import MLX
import TotalSegmentatorCore
import TotalSegmentatorPluginEngine

@main enum WindowTests {
    static func main() throws {
        let args = CommandLine.arguments
        let bin = URL(fileURLWithPath: args[0]).deletingLastPathComponent()
        try MetalRuntime.prepare(library: bin.appendingPathComponent("mlx.metallib"))
        let folder = URL(fileURLWithPath: args[1])
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let manifest = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        let altered = String(decoding: manifest, as: UTF8.self)
            .replacingOccurrences(of: "ResidualEncoderUNet", with: "PlainConvUNet")
        let target = temp.appendingPathComponent("manifest.json")
        try Data(altered.utf8).write(to: target)
        do { _ = try LungNetwork(folder: temp); exit(1) } catch LungNetwork.Failure.invalidBundle {}
        try manifest.write(to: target)
        try Data([1, 2, 3]).write(to: temp.appendingPathComponent("lung913.safetensors"))
        do { _ = try LungNetwork(folder: temp); exit(1) } catch LungNetwork.Failure.invalidBundle {}
        print("Rejected wrong architecture and truncated model")
        let net = try LungNetwork(folder: folder)
        let plan = try LungPipeline.preprocessing()
        try plan.validate()
        let dir = URL(fileURLWithPath: args[2])
        let data = try Data(contentsOf: dir.appendingPathComponent("input.f32"))
        let values = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let dims = try VolumeDimensions([80,32,32])
        let image = try FloatVolume(dimensions: dims, affine: .identity, samples: values)
        let token = CancellationToken()
        var reports = [Double]()
        let scores = try LungPipeline.infer(image, patchDHW: [32,32,64], network: net, token: token) { reports.append($0) }
        guard reports == [0.5,1], scores.count == dims.count * 3 else { throw LungNetwork.Failure.invalidShape }
        let golden = try Data(contentsOf: dir.appendingPathComponent("logits.f32"))
        let reference = golden.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard reference.count == scores.count else { throw LungNetwork.Failure.invalidShape }
        let error = zip(reference,scores).map { abs($0-$1) }.max()!
        func argmax(_ values: [Float], _ i: Int) -> Int {
            let best = values[i+1] > values[i] ? 1 : 0
            return values[i+2] > values[i+best] ? 2 : best
        }
        let matched = stride(from: 0, to: scores.count, by: 3).filter { argmax(scores,$0) == argmax(reference,$0) }
        let agreement = Double(matched.count) / Double(dims.count)
        print("Two overlapping windows", error, agreement)
        guard error <= 0.02, agreement >= 0.999 else { exit(1) }
        token.cancel()
        do {
            _ = try LungPipeline.infer(image, patchDHW: [32,32,64], network: net, token: token) { _ in }
            exit(1)
        } catch TSError.cancelled {}
        print("Cancellation passed")

        // Exercise the full series geometry separately from the CNN.
        let affine = try Affine([-1,0,0,17, 0,-1,0,9, 0,0,-2,4, 0,0,0,1])
        let source = try ScalarVolumeView(dimensions: dims, affine: affine) { _,_,_ in -500 }
        let crop = try CompactCrop(lower: [2,3,4], upper: [75,30,31])
        let prepared = try CompactPreprocessing.prepare(source.cropped(crop), plan: plan, outerSpacing: [1.5,1.5,1.5])
        var constant = [Float](repeating: 0, count: prepared.image.dimensions.count * 3)
        for i in stride(from: 2, to: constant.count, by: 3) { constant[i] = 1 }
        let restored = try CompactLabelRestoration.restore(scores: constant, channels: 3, prepared: prepared,
                                                            labels: LungPipeline.labels, roundsToFloat16: false)
        let labels = try restored.uncropped(crop, into: dims, affine: affine)
        for i in 0..<dims.count {
            let inside = (2..<75).contains(i%80) && (3..<30).contains((i/80)%32) && (4..<31).contains(i/(80*32))
            if labels.label(at: i) != (inside ? 2 : 0) { exit(1) }
        }
        print("Restored all", dims.count, "voxels on inverted grid")
    }
}
