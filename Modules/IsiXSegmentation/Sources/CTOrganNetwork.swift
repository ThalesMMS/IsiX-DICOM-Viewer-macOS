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
import MetalPerformanceShadersGraph

/// Run one cube at a time. The device, graph and intermediate tensors
/// never cross an actor boundary or remain allocated after a tracing session.
actor CTOrganNetwork {
    static let shared = CTOrganNetwork()
    static let side = 128

    static var supported: Bool {
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        return device.supportsFamily(.apple7) && device.recommendedMaxWorkingSetSize >= 3_000_000_000
    }

    func labels(_ voxels: [Float], model: CTOrganModel) throws -> [UInt8] {
        try Task.checkCancellation()
        return try autoreleasepool {
            guard Self.supported, let device = MTLCreateSystemDefaultDevice(),
                  let queue = device.makeCommandQueue(), voxels.count == Self.side * Self.side * Self.side
            else { throw CTOrganModel.Failure.unavailable }
            let net = try Network(weights: model.weights)
            // Both networks are fully convolutional. The cube must be a
            // multiple of every downsampling stride (32 or 16).
            let n = NSNumber(value: Self.side)
            let shape: [NSNumber] = [1, n, n, n, 1]
            let input = net.graph.placeholder(shape: shape, dataType: .float32, name: nil)
            let output = try net.classify(input, levels: model.scope.levels)
            let data = voxels.withUnsafeBytes { Data($0) }
            let feed = MPSGraphTensorData(device: MPSGraphDevice(mtlDevice: device), data: data, shape: shape, dataType: .float32)
            try Task.checkCancellation()
            let result = net.graph.run(with: queue, feeds: [input: feed], targetTensors: [output], targetOperations: nil)
            try Task.checkCancellation()
            guard let mask = result[output], mask.shape.map(\.intValue).reduce(1, *) == voxels.count
            else { throw CTOrganModel.Failure.unavailable }
            var labels = [UInt8](repeating: 0, count: voxels.count)
            labels.withUnsafeMutableBytes { mask.mpsndarray().readBytes($0.baseAddress!, strideBytes: nil) }
            return labels
        }
    }
}

private struct Network {
    let graph = MPSGraph()
    private let weights: Data
    private let offset: Int
    private let index: [String: Tensor]

    private struct Tensor: Decodable {
        let shape: [Int]
        let dtype: String
        let data_offsets: [Int]
    }

    // The model initializer has already checked the exact SHA-256 digest.
    init(weights: Data) throws {
        self.weights = weights
        offset = 8 + weights.withUnsafeBytes { Int($0.loadUnaligned(as: UInt64.self).littleEndian) }
        index = try JSONDecoder().decode([String: Tensor].self, from: weights[8..<offset])
    }

    private func parameter(_ key: String) throws -> MPSGraphTensor {
        guard let item = index[key], item.dtype == "F16", item.data_offsets.count == 2
        else { throw CTOrganModel.Failure.invalidModel }
        let bytes = weights.subdata(in: offset + item.data_offsets[0] ..< offset + item.data_offsets[1])
        return graph.constant(bytes, shape: item.shape.map(NSNumber.init(value:)), dataType: .float16)
    }

    private func convolution(_ input: MPSGraphTensor, _ key: String, stride: Int, pad: Int) throws -> MPSGraphTensor {
        guard let descriptor = MPSGraphConvolution3DOpDescriptor(
            strideInX: stride, strideInY: stride, strideInZ: stride,
            dilationRateInX: 1, dilationRateInY: 1, dilationRateInZ: 1, groups: 1,
            paddingLeft: pad, paddingRight: pad, paddingTop: pad, paddingBottom: pad,
            paddingFront: pad, paddingBack: pad, paddingStyle: .explicit, dataLayout: .NDHWC, weightsLayout: .DHWIO)
        else { throw CTOrganModel.Failure.unavailable }
        let kernel = graph.transpose(try parameter(key + ".weight"), permutation: [1, 2, 3, 4, 0], name: nil)
        let value = graph.convolution3D(input, weights: kernel, descriptor: descriptor, name: nil)
        return graph.addition(value, try parameter(key + ".bias"), name: nil)
    }

    private func block(_ input: MPSGraphTensor, _ key: String, stride: Int) throws -> MPSGraphTensor {
        try Task.checkCancellation()
        let value = try convolution(input, key + ".conv", stride: stride, pad: 1)
        // Accumulate over spatial axes in float32, keeping channels separate.
        let x = graph.cast(value, to: .float32, name: nil)
        let axes: [NSNumber] = [1, 2, 3]
        let mean = graph.mean(of: x, axes: axes, name: nil)
        let variance = graph.variance(of: x, mean: mean, axes: axes, name: nil)
        let scale = graph.cast(try parameter(key + ".norm.weight"), to: .float32, name: nil)
        let shift = graph.cast(try parameter(key + ".norm.bias"), to: .float32, name: nil)
        let norm = graph.normalize(x, mean: mean, variance: variance, gamma: scale, beta: shift,
                                       epsilon: 1e-5, name: nil)
        return graph.cast(graph.leakyReLU(with: norm, alpha: 0.01, name: nil), to: .float16, name: nil)
    }

    /// With kernel equal to stride, each position independently projects
    /// to eight output voxels. Interleave their offsets with the spatial axes.
    private func upsample(_ input: MPSGraphTensor, stage: Int) throws -> MPSGraphTensor {
        let key = "decoder.transpconvs.\(stage)"
        let weight = try parameter(key + ".weight")
        guard let channels = weight.shape?.first?.intValue, let depth = weight.shape?.last?.intValue
        else { throw CTOrganModel.Failure.invalidModel }
        guard let side = input.shape?[1].intValue, side > 0 else { throw CTOrganModel.Failure.invalidModel }
        func shape(_ values: Int...) -> [NSNumber] { values.map(NSNumber.init(value:)) }
        let w = graph.transpose(weight, permutation: [4, 1, 2, 3, 0], name: nil)
        let matrix = graph.reshape(w, shape: shape(depth, channels * 8), name: nil)
        let rows = graph.reshape(input, shape: shape(-1, depth), name: nil)
        let product = graph.matrixMultiplication(primary: rows, secondary: matrix, name: nil)
        let offsets = graph.reshape(product, shape: shape(side, side, side, 2, 2, 2, channels), name: nil)
        let spatial = graph.transpose(offsets, permutation: [0, 3, 1, 4, 2, 5, 6], name: nil)
        let result = graph.reshape(spatial, shape: shape(1, side * 2, side * 2, side * 2, channels), name: nil)
        return graph.addition(result, try parameter(key + ".bias"), name: nil)
    }

    func classify(_ input: MPSGraphTensor, levels: Int) throws -> MPSGraphTensor {
        var x = graph.cast(input, to: .float16, name: nil)
        var skips = [MPSGraphTensor]()
        for i in 0...levels {
            let name = "encoder.stages.\(i).0.convs."
            x = try block(x, name + "0", stride: i == 0 ? 1 : 2)
            x = try block(x, name + "1", stride: 1)
            if i < levels { skips.append(x) }
        }
        for i in 0..<levels {
            let name = "decoder.stages.\(i).convs."
            x = try graph.concatTensors([upsample(x, stage: i), skips[levels - 1 - i]], dimension: 4, name: nil)
            x = try block(x, name + "0", stride: 1)
            x = try block(x, name + "1", stride: 1)
        }
        let logits = try convolution(x, "decoder.seg_layers.\(levels - 1)", stride: 1, pad: 0)
        let labels = graph.reductionArgMaximum(with: logits, axis: 4, name: nil)
        return graph.cast(labels, to: .uInt8, name: nil)
    }
}
