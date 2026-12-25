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

/// A local axial reference case, contiguous little-endian Float32 in HU with
/// X fastest. Never emit filenames, metadata or source pixel values to logs.
@main enum DetectorValidation {
    static func main() async {
        do { try await run() }
        catch {
            print("Validation failed", type(of: error))
            exit(1)
        }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 8 || args.count == 10, let n = Int(args[3]), (2...2048).contains(n),
              let dx = Double(args[4]), let dy = Double(args[5]), let dz = Double(args[6]),
              [dx,dy,dz].allSatisfy({ $0 > 0 && $0.isFinite }),
              let mode = Int(args[7]), let crop = LungPipeline.CropModel(rawValue: mode) else {
            print("input.f32 output.u8 slices dx dy dz 297|298 [columns rows]")
            throw LungNetwork.Failure.invalidShape
        }
        let w = args.count == 8 ? 512 : Int(args[8]) ?? 0
        let h = args.count == 8 ? 512 : Int(args[9]) ?? 0
        guard (1...1024).contains(w), (1...1024).contains(h), w*h*n <= 250_000_000 else {
            throw LungNetwork.Failure.invalidShape
        }
        let destination = URL(fileURLWithPath: args[2])
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw LungNetwork.Failure.invalidBundle }
        let grid = try VolumeGrid(columns: w, rows: h, slices: (0..<n).map { i in
            SliceGeometry(position: SIMD3(0,0,Double(i)*dz), rowDirection: SIMD3(1,0,0),
                          columnDirection: SIMD3(0,1,0), columnSpacing: dx, rowSpacing: dy)
        })
        let data = try Data(contentsOf: URL(fileURLWithPath: args[1]), options: .mappedIfSafe)
        guard data.count == n*w*h*4 else { throw LungNetwork.Failure.invalidShape }
        let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard samples.allSatisfy(\.isFinite) else { throw LungNetwork.Failure.invalidShape }
        let dir = URL(fileURLWithPath: args[0]).deletingLastPathComponent()
        try MetalRuntime.prepare(library: dir.appendingPathComponent("mlx.metallib"))
        let start = ProcessInfo.processInfo.systemUptime
        let labels = try await LungPipeline.detect(samples, grid: grid,
            folder: ModelLibrary.defaultRoot().appendingPathComponent("Lung913"), cropModel: crop,
            region: { print("Crop", mode, $0.lower, $0.upper) },
            progress: { if $0 > 0.25 { NSLog("Detector %.4f", $0) } })
        let seconds = ProcessInfo.processInfo.systemUptime - start
        guard case let .uint8(bytes) = labels.storage, labels.dimensions.xyz == grid.dimensionsXYZ else {
            throw LungPipeline.Failure.invalidOutput
        }
        print("Time", seconds, "memory", Memory.peakMemory)
        try Data(bytes).write(to: destination, options: [.withoutOverwriting])
    }
}
