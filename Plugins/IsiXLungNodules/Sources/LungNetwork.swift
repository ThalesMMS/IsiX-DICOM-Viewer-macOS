//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation
import MLX

/// The fixed CT plan uses post-addition activation and average-pooling
/// shortcuts. The last downsampling block keeps 320 channels and has no
/// projection. A plain convolutional encoder is not interchangeable.
final class LungNetwork {
    private struct Manifest: Decodable {
        let architecture: String
        let dataset, count: Int
        let source, sha256: String
    }
    enum Failure: Error { case invalidBundle, invalidShape, memory }
    private static let blocks = [1,3,4,6,6,6]
    private static let channels = [32,64,128,256,320,320]
    private static let pinned = "2fe2d6b28ed3d754d5969b16f1e9b6677b0ccaeaf45ba92d1353269fffe1a27f"
    private let tensors: [String: MLXArray]

    init(folder: URL) throws {
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        let file = folder.appendingPathComponent("lung913.safetensors")
        guard manifest.architecture == "dynamic_network_architectures.architectures.unet.ResidualEncoderUNet",
              manifest.dataset == 913, manifest.sha256 == Self.pinned, manifest.count == 256,
              manifest.source == "8ff2651b4c0b48914b890f115cac94e7dad29c164b4eaa475ef68c11fd2680d4"
        else { throw Failure.invalidBundle }
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == Self.pinned else {
            throw Failure.invalidBundle
        }
        tensors = try loadArrays(url: file, stream: .cpu)
        let expected = Self.expected()
        guard tensors.count == expected.count, tensors.allSatisfy({ $1.dtype == .float32 && $1.shape == expected[$0] })
        else { throw Failure.invalidBundle }
    }

    private static func expected() -> [String: [Int]] {
        var result = [String: [Int]]()
        func conv(_ prefix: String, _ input: Int, _ output: Int, projection: Bool = false) {
            let k = projection ? 1 : 3
            result[prefix + ".conv.weight"] = [output,k,k,k,input]
            if !projection { result[prefix + ".conv.bias"] = [output] }
            result[prefix + ".norm.weight"] = [output]
            result[prefix + ".norm.bias"] = [output]
        }
        conv("encoder.stem.convs.0", 1, 32)
        for s in channels.indices {
            let c = channels[s]
            for b in 0..<blocks[s] {
                let input = s > 0 && b == 0 ? channels[s-1] : c
                let prefix = "encoder.stages.\(s).blocks.\(b)"
                conv(prefix + ".conv1", input, c)
                conv(prefix + ".conv2", c, c)
                if input != c { conv(prefix + ".skip.1", input, c, projection: true) }
            }
        }
        for s in 0..<5 {
            let c = channels[4-s]
            result["decoder.transpconvs.\(s).weight"] = [c,2,2,2,channels[5-s]]
            result["decoder.transpconvs.\(s).bias"] = [c]
            conv("decoder.stages.\(s).convs.0", c*2, c)
        }
        result["decoder.seg_layers.4.weight"] = [3,1,1,1,32]
        result["decoder.seg_layers.4.bias"] = [3]
        return result
    }

    private func activation(_ x: MLXArray) -> MLXArray {
        maximum(x, x * Float(0.01))
    }

    private func convolution(_ x: MLXArray, _ name: String, down: Bool = false, activate: Bool = true) -> MLXArray {
        let kernel = tensors[name + ".conv.weight"]!
        let output = conv3d(x, kernel, stride: down ? 2 : 1, padding: kernel.dim(1) == 1 ? 0 : 1)
        let biased = tensors[name + ".conv.bias"].map { output + $0 } ?? output
        let centered = biased - biased.mean(axes: [1,2,3], keepDims: true)
        let variance = (centered * centered).mean(axes: [1,2,3], keepDims: true)
        let normalized = centered * (variance + Float(1e-5)).rsqrt() * tensors[name + ".norm.weight"]! + tensors[name + ".norm.bias"]!
        let result = activate ? activation(normalized) : normalized
        eval(result)
        return result
    }

    private func pool(_ x: MLXArray) -> MLXArray {
        let d = x.dim(1)/2, h = x.dim(2)/2, w = x.dim(3)/2, c = x.dim(4)
        return x.reshaped([1,d,2,h,2,w,2,c]).mean(axes: [2,4,6])
    }

    private func up(_ x: MLXArray, _ s: Int) -> MLXArray {
        let name = "decoder.transpconvs.\(s)"
        let kernel = tensors[name + ".weight"]!
        let c = kernel.dim(0), d = x.dim(1), h = x.dim(2), w = x.dim(3)
        let matrix = kernel.transposed(4,1,2,3,0).reshaped([x.dim(4),8*c])
        let values = matmul(x.reshaped([-1,x.dim(4)]), matrix)
        return values.reshaped([1,d,h,w,2,2,2,c]).transposed(0,1,4,2,5,3,6,7)
            .reshaped([1,2*d,2*h,2*w,c]) + tensors[name + ".bias"]!
    }

    func forward(_ input: MLXArray, capture: (String, MLXArray) throws -> Void = { _,_ in }) throws -> MLXArray {
        guard input.shape.count == 5, input.dim(0) == 1, input.dim(4) == 1,
              input.shape[1...3].allSatisfy({ $0 > 0 && $0 % 32 == 0 }) else { throw Failure.invalidShape }
        return try withError {
            var x = convolution(input, "encoder.stem.convs.0")
            var skips = [MLXArray]()
            for s in Self.blocks.indices {
                for b in 0..<Self.blocks[s] {
                    try Task.checkCancellation()
                    let prefix = "encoder.stages.\(s).blocks.\(b)"
                    let down = b == 0 && s > 0
                    var shortcut = down ? pool(x) : x
                    if shortcut.dim(4) != Self.channels[s] {
                        shortcut = convolution(shortcut, prefix + ".skip.1", activate: false)
                    }
                    let first = convolution(x, prefix + ".conv1", down: down)
                    x = activation(convolution(first, prefix + ".conv2", activate: false) + shortcut)
                    eval(x)
                }
                try capture("stage\(s)", x)
                if s < 5 { skips.append(x) }
            }
            for s in 0..<5 {
                try Task.checkCancellation()
                x = convolution(concatenated([up(x,s),skips.removeLast()], axis: 4), "decoder.stages.\(s).convs.0")
            }
            x = conv3d(x, tensors["decoder.seg_layers.4.weight"]!) + tensors["decoder.seg_layers.4.bias"]!
            eval(x)
            try capture("logits", x)
            return x
        }
    }
}
