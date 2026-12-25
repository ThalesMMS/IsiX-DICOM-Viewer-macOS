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
import CryptoKit
import MLX
import Metal
import TotalSegmentatorCore
import TotalSegmentatorPluginEngine
import TotalSegmentatorMLXPipeline

enum LungPipeline {
    enum Failure: Error { case missingModels, noLungs, invalidOutput }
    enum CropModel: Int {
        case robust = 297
        case reference = 298
    }
    static let labels = [1: "lung", 2: "lung_nodules"]
    // The outer grid and the trained network grid differ. The unusual CT
    // statistics are the values declared in this specific checkpoint.
    static func preprocessing() throws -> PreprocessingPlan {
        let json = """
        {
          "spacing":[1.25,0.7421877384185791,0.7421877384185791],
          "transpose_forward":[0,1,2],"patch_size":[128,192,192],
          "normalizations":[{"scheme":"CTNormalization","use_mask":false,"mean":-199105.703125,
                             "std":13220217.0,"lower":-1024,"upper":100}],
          "data_resampling":{"order":3,"order_z":0,"separate_z":"auto","anisotropy_threshold":3},
          "logits_resampling":{"order":1,"order_z":0,"separate_z":"auto","anisotropy_threshold":3},
          "mirror_axes":[],"step_fraction":0.5,"gaussian":true
        }
        """
        return try JSONDecoder().decode(PreprocessingPlan.self, from: Data(json.utf8))
    }

    static func detect(_ samples: [Float], grid: VolumeGrid, folder: URL,
                       cropModel: CropModel = .robust,
                       region: @Sendable (CompactCrop) -> Void = { _ in },
                       progress: @escaping @Sendable (Double) -> Void) async throws -> LabelVolume {
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path)
        else { throw Failure.missingModels }
        let source = try SourceVolume.view(samples, on: grid)
        let token = CancellationToken()
        return try await withTaskCancellationHandler {
            let mask: LabelVolume
            switch cropModel {
            case .robust:
                let library = try ModelLibrary()
                let models = try await library.installedModels()
                let plan = try library.plan(task: "total", profile: .fast, installed: models)
                guard plan.datasets == [297], let fast = models[297] else { throw Failure.missingModels }
                try SegmentationRun.checkMemory(for: plan, grid: grid, models: [297:fast], library: library)
                mask = try await SegmentationRun.run(plan, on: source, models: [297:fast], library: library,
                                                     cancellation: token) { progress(0.25 * $0.fraction) }
            case .reference:
                let directory = ModelLibrary.defaultRoot().appendingPathComponent("Lung298")
                try validateReferenceCrop(in: directory)
                mask = try await MLXVolumePipeline.shared.run(source: source, bundleURL: directory,
                    cancellation: token, progress: { done, total in
                        if total > 0 { progress(0.25 * Double(done) / Double(total)) }
                    })
            }
            let lungLabels = Set(mask.labels.compactMap { $0.value.hasPrefix("lung_") && $0.value.contains("_lobe_") ? $0.key : nil })
            guard lungLabels.count == 5 else { throw Failure.invalidOutput }
            guard let crop = try CompactCrop.around(mask, labels: lungLabels, marginMillimeters: [20,20,20],
                                                    cancellation: token) else { throw Failure.noLungs }
            try Task.checkCancellation()
            region(crop)
            let result = try run(source, crop: crop, folder: folder, token: token) { progress(0.25 + 0.75 * $0) }
            return result
        } onCancel: { token.cancel() }
    }

    /// The public half-precision crop variant diverges on whole-body grids.
    /// Only accept the exact full-precision export with the native 0.8 step.
    /// The engine checks all model files against this manifest before inference.
    static func validateReferenceCrop(in directory: URL) throws {
        let file = directory.appendingPathComponent("mlx-manifest.json")
        guard FileManager.default.fileExists(atPath: file.path) else { throw Failure.missingModels }
        let hash = SHA256.hash(data: try Data(contentsOf: file))
        guard hash.map({ String(format: "%02x", $0) }).joined()
                == "0612b3d9755ba146a25c4fef447fe555fd4ba905bebda06f619227040963c943" else {
            throw LungNetwork.Failure.invalidBundle
        }
    }

    /// Compute scores on the trained grid. Only after blending all windows
    /// interpolate logits, choose labels and invert the spatial transforms.
    static func run(_ source: ScalarVolumeView, crop: CompactCrop, folder: URL,
                    token: CancellationToken, progress: (Double) -> Void) throws -> LabelVolume {
        let plan = try preprocessing()
        let physical = zip(crop.dimensions.xyz, source.affine.spacing).map { Double($0) * $1 }
        let estimated = physical.reduce(1, *) / plan.spacing.reduce(1, *)
        guard estimated.isFinite, estimated > 0, estimated < 125_000_000,
              let device = MTLCreateSystemDefaultDevice(),
              let usage = MLXProcessMemory.current(),
              Double(device.recommendedMaxWorkingSetSize) - Double(usage.footprintBytes) > 8_000_000_000 + 32 * estimated else {
            throw LungNetwork.Failure.memory
        }
        // The Fast session has released its own allocator policy. Bound
        // cached Metal buffers while processing the larger residual blocks.
        let priorCacheLimit = Memory.cacheLimit
        Memory.cacheLimit = min(priorCacheLimit, 100_000_000)
        defer {
            Memory.clearCache()
            Memory.cacheLimit = priorCacheLimit
        }
        let prepared = try CompactPreprocessing.prepare(source.cropped(crop), plan: plan, outerSpacing: [1.5,1.5,1.5],
                                                        cancellation: token)
        let net = try LungNetwork(folder: folder)
        let scores = try infer(prepared.image, patchDHW: plan.patch_size, network: net, token: token, progress: progress)
        let labelsOnCrop: LabelVolume
        if prepared.scoreResampling != nil {
            labelsOnCrop = try CompactLabelRestoration.restore(scores: scores, channels: 3, prepared: prepared,
                                                              labels: labels, roundsToFloat16: false, cancellation: token)
        } else {
            var values = [UInt8]()
            for i in stride(from: 0, to: scores.count, by: 3) {
                let c = scores[i+1] > scores[i] ? 1 : 0
                values.append(scores[i+2] > scores[i+c] ? 2 : UInt8(c))
            }
            labelsOnCrop = try CompactLabelRestoration.restore(channels: values, prepared: prepared,
                                                               labels: labels, cancellation: token)
        }
        try token.check()
        return try labelsOnCrop.uncropped(crop, into: source.dimensions, affine: source.affine)
    }

    static func infer(_ image: FloatVolume, patchDHW: [Int], network: LungNetwork, token: CancellationToken,
                      progress: (Double) -> Void) throws -> [Float] {
        let shape = image.dimensions
        let windows = try CompactWindowGeometry(input: shape, patchDHW: patchDHW, stepFraction: 0.5)
        let patch = windows.patch
        let weights = CompactSlidingWindow.gaussian(patch)
        // At patch corners the Gaussian can be a half-precision subnormal.
        // Keep weighted sums in Float32 to avoid quantizing the logits
        // before dividing by those small weights.
        var weighted = [Float](repeating: 0, count: shape.count * 3)
        var totals = [Float](repeating: 0, count: shape.count)
        var finished = 0
        for z in windows.startsDHW[0] { for y in windows.startsDHW[1] { for x in windows.startsDHW[2] {
            try token.check()
            let dx = x - windows.beforeXYZ[0], dy = y - windows.beforeXYZ[1], dz = z - windows.beforeXYZ[2]
            let columns = max(0, -dx)..<min(patch.width, shape.width-dx)
            let rows = max(0, -dy)..<min(patch.height, shape.height-dy)
            let planes = max(0, -dz)..<min(patch.depth, shape.depth-dz)
            var input = [Float](repeating: 0, count: patch.count)
            for k in planes { for j in rows {
                let from = shape.index(x: columns.lowerBound+dx, y: j+dy, z: k+dz)
                let to = patch.index(x: columns.lowerBound, y: j, z: k)
                input.replaceSubrange(to..<(to+columns.count), with: image.samples[from..<(from+columns.count)])
            } }
            let output = try network.forward(MLXArray(input, [1] + patch.dhw + [1])).asArray(Float.self)
            guard output.count == patch.count * 3 else { throw Failure.invalidOutput }
            for k in planes {
                try token.check()
                for j in rows {
                    var from = patch.index(x: columns.lowerBound, y: j, z: k)
                    var to = shape.index(x: columns.lowerBound+dx, y: j+dy, z: k+dz)
                    for _ in columns {
                        totals[to] += weights[from]
                        for c in 0..<3 { weighted[to*3+c] += output[from*3+c] * weights[from] }
                        from += 1
                        to += 1
                    }
                }
            }
            finished += 1
            progress(Double(finished)/Double(windows.patchCount))
        } } }
        for i in totals.indices {
            if i & 65535 == 0 { try token.check() }
            guard totals[i].isFinite, totals[i] > 0 else { throw Failure.invalidOutput }
            for c in 0..<3 {
                weighted[3*i+c] /= totals[i]
                guard weighted[3*i+c].isFinite else { throw Failure.invalidOutput }
            }
        }
        return weighted
    }
}
