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

@main enum Equivalence {
    static func main() throws {
        let args = CommandLine.arguments
        GPU.metallib = URL(fileURLWithPath: args[0]).deletingLastPathComponent().appendingPathComponent("mlx.metallib")
        Memory.cacheLimit = min(Memory.cacheLimit, 100_000_000)
        let full = args.contains("--full")
        let network = try LungNetwork(folder: URL(fileURLWithPath: args[1]))
        func reference(_ name: String, _ shape: [Int]) throws -> MLXArray {
            let file = URL(fileURLWithPath: args[2]).appendingPathComponent(name+".f32")
            let data = try Data(contentsOf: file)
            guard data.count == shape.reduce(1,*) * 4 else { throw LungNetwork.Failure.invalidShape }
            return MLXArray(data, shape, type: Float.self)
        }
        let x = try reference("input", full ? [1,128,192,192,1] : [1,64,64,64,1])
        var ok = true
        _ = try network.forward(x) { name, output in
            if full && name != "logits" { return }
            let expected = try reference(name,output.shape)
            let e = abs(output - expected).max().item(Float.self)
            print(name, e)
            if !e.isFinite || e > 0.02 { ok = false }
            if name == "logits" {
                let agreement = (output.argMax(axis: 4) .== expected.argMax(axis: 4)).asType(.float32).mean().item(Float.self)
                print("agreement", agreement)
                if agreement < 0.999 { ok = false }
            }
        }
        if !ok { exit(1) }
    }
}
