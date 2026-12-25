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

/// Standalone focused exercise. No image files, automatic downloads or live database.
@main struct SeriesPlanTests {
    /// The labels of each slice follow the image they were computed from
    /// when the viewer turned the stack over or sorted it meanwhile.
    private static func checkRemapping() {
        let read = [40, 10, 30, 0, 20], columns = 3, rows = 2
        let source = SeriesPlan.Source(studyUID: nil, seriesUID: "1", modality: "CT", phase: 0, frames: read)
        func label(at place: Int, _ row: Int, _ column: Int) -> UInt16 {
            UInt16(1000 + 10 * place + columns * row + column)
        }
        func voxels(_ places: [Int]) -> [UInt16] {
            places.flatMap { place in (0..<rows).flatMap { row in (0..<columns).map { label(at: place, row, $0) } } }
        }
        let labels = voxels(read).withUnsafeBytes { Data($0) }
        for (name, now) in [("equal", read), ("reversed", read.reversed()), ("sorted", read.sorted())] {
            guard let order = source.order(of: now) else { preconditionFailure("The \(name) stack was refused") }
            precondition(order.map { read[$0] } == now)
            // A piece of a longer buffer, whose first index is not 0.
            let piece = (Data([9, 9, 9]) + labels).dropFirst(3)
            for data in [labels, piece] {
                let moved = SeriesPlan.reordered(data, slices: order)
                let values = (0..<moved.count / 2).map {
                    UInt16(moved[moved.startIndex + 2 * $0]) | UInt16(moved[moved.startIndex + 2 * $0 + 1]) << 8
                }
                precondition(values == voxels(now), "The labels of the \(name) stack are not on their images")
            }
        }
        // Two slices in one place cannot be told apart in another order.
        let repeated = SeriesPlan.Source(studyUID: nil, seriesUID: "1", modality: "CT", phase: 0, frames: [0, 10, 10, 20])
        precondition(repeated.order(of: [20, 10, 10, 0]) == nil)
        precondition(source.order(of: [40, 10, 30, 0, 0]) == nil && source.order(of: [0, 10, 20, 30, 41]) == nil)
        print("Followed a stack turned over or sorted, voxel by voxel. Rejected repeated places.")
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let library = try ModelLibrary(root: URL(fileURLWithPath: args.count > 1 ? args[1] : "/dev/null"))
        let ct = try SeriesPlan.choices(modality: "CT", library: library, installed: [:])
        precondition(ct.map(\.task) == ["total", "total", "ventricle_parts", "head_muscles", "abdominal_muscles",
                                       "liver_segments", "liver_lesions", "vertebrae_body", "vertebrae_pp_refined"])
        precondition(ct[0].profile == .standard && ct[1].profile == .fast && ct.allSatisfy(\.isAvailable))
        let mr = try SeriesPlan.choices(modality: "MR", library: library, installed: [:])
        precondition(mr.count == 1 && mr[0].task == "total_mr" && mr[0].profile == .standard)
        precondition(mr[0].datasets == [850, 851] && mr[0].needsDownload)
        for invalid in ["US", "DX", "", "PT"] {
            let plans = try SeriesPlan.choices(modality: invalid, library: library, installed: [:])
            precondition(plans.isEmpty)
        }
        let origin = SeriesPlan.Source(studyUID: "1.1", seriesUID: "1.1.1", modality: "CT", phase: 0, frames: [2, 4])
        func order(_ study: String = "1.1", _ series: String = "1.1.1", _ phase: Int = 0,
                   _ frames: [Int] = [2, 4]) -> [Int]? {
            origin.order(studyUID: study, seriesUID: series, modality: "CT", phase: phase,
                         count: frames.count, frameAt: { frames[$0] })
        }
        precondition(order() == [0, 1])
        precondition(order("2.1") == nil)
        precondition(order("1.1", "1.1.2") == nil)
        precondition(order("1.1", "1.1.1", 1) == nil)
        precondition(order("1.1", "1.1.1", 0, [2]) == nil)
        precondition(order("1.1", "1.1.1", 0, [2, 5]) == nil && order("1.1", "1.1.1", 0, [5, 2]) == nil)
        precondition(order("1.1", "1.1.1", 0, [4, 2]) == [1, 0])
        print("Rejected completed work after a study, series, phase, slice count or geometry change.")
        checkRemapping()
        let planes = (0..<24).map { index in
            SliceGeometry(position: SIMD3(-32,-32,48 - Double(index) * 2),
                          rowDirection: SIMD3(1,0,0), columnDirection: SIMD3(0,1,0),
                          columnSpacing: 1.5, rowSpacing: 1.5)
        }
        let grid = try VolumeGrid(columns: 48, rows: 48, slices: planes)
        precondition(grid.affine[2,2] == -2 && grid.affine[2,3] == 48)
        for task in ["brain_structures", "thigh_shoulder_muscles"] {
            precondition(!SeriesPlan.permitted(task: task, modality: "CT", profile: .standard, library: library))
        }
        let tasks = [("ventricle_parts", 297, 552, 12), ("head_muscles", 297, 777, 11),
                     ("abdominal_muscles", 300, 952, 22)]
        for (task, crop, model, count) in tasks {
            let plan = ct.first { $0.task == task }!
            precondition(plan.datasets == [crop, model] && plan.profile == .standard)
            precondition(plan.downloads.map(\.dataset) == plan.datasets)
            precondition(SeriesPlan.storageBytes(of: plan, library: library) == plan.downloadBytes)
            precondition(!SeriesPlan.permitted(task: task, modality: "CT", profile: .fast, library: library))
            precondition(!SeriesPlan.permitted(task: task, modality: "MR", profile: .standard, library: library))
            let single = [model: URL(fileURLWithPath: "/models/\(model)")]
            let missing = try library.plan(task: task, profile: .standard, installed: single)
            precondition(missing.downloads.map(\.dataset) == [crop])
            do {
                _ = try SeriesPlan.checkedModels(for: missing, installed: single)
                preconditionFailure("The missing localizer was ignored")
            } catch SegmentationFailure.notHosted(let id) { precondition(id == crop) }
            let structures = library.catalog.record(task)!.labels
            precondition(structures.count == count)
            var values = [UInt8](repeating: 0, count: grid.voxelCount)
            for value in structures.keys { values[value] = UInt8(value) }
            let volume = try LabelVolume(dimensions: VolumeDimensions(grid.dimensionsXYZ), affine: grid.affine,
                                         labels: structures, storage: .uint8(values))
            precondition(SeriesPlan.matches(volume, grid: grid, task: task, library: library))
            precondition(!SeriesPlan.matches(volume, grid: grid, task: "total", library: library))
            let shifted = try LabelVolume(dimensions: volume.dimensions, affine: .identity,
                                          labels: structures, storage: .uint8(values))
            precondition(!SeriesPlan.matches(shifted, grid: grid, task: task, library: library))
            let result = try LabelLayer(volume, task: task, catalog: library.catalog, terminology: library.terminology)
            precondition(result.labels.count == count)
            precondition(result.labels.allSatisfy {
                $0.structure == structures[$0.value] && !$0.type.value.isEmpty && !$0.category.value.isEmpty
            })
            if task == "ventricle_parts" {
                let crop = library.catalog.record(task)!.crop!
                precondition(crop.labels == ["brain"] && crop.marginMillimeters == [20, 20, 20])
                precondition(crop.differsFromUpstream && crop.upstreamModel.dataset == 298)
                let parts = ["frontal_horn", "occipital_horn", "body", "temporal_horn", "trigone"]
                let codes = ["30399003", "52943005", "34803007", "53118009", "217"]
                let names = ["left", "right"].flatMap { side in parts.map { "ventricle_\($0)_\(side)" } }
                    + ["third_ventricle", "fourth_ventricle"]
                precondition(result.labels.map(\.structure) == names)
                precondition(result.labels.map(\.type.value) == codes + codes + ["49841001", "35918002"])
                precondition(result.labels.allSatisfy {
                    $0.category.scheme == "SCT" && $0.category.value == "123037004"
                        && $0.type.scheme == ([5, 10].contains($0.value) ? "NEU" : "SCT")
                })
                print("Verified 12 ventricular terms with the CT brain crop and its 20 mm margin.")
            }
        }
        var missing = planes
        missing.remove(at: 9)
        do {
            _ = try VolumeGrid(columns: 48, rows: 48, slices: missing)
            preconditionFailure("Missing slice accepted")
        } catch VolumeGridError.unevenSlices { }
        do {
            try SeriesPlan.checkFootprint(grid: grid, workingSet: 400, allocated: 100)
            preconditionFailure("Insufficient memory accepted")
        } catch SegmentationFailure.insufficientMemory { }
        let names = library.catalog.record("total_mr")!.labels
        precondition(names.count == 50)
        let labels = try LabelVolume(dimensions: VolumeDimensions([2,2,2]), affine: .identity,
                                     labels: names, storage: .uint8([0,1,0,0,5,0,0,0]))
        let layer = try LabelLayer(labels, task: "total_mr", catalog: library.catalog, terminology: library.terminology)
        precondition(layer.labels.map(\.structure) == ["spleen","liver"])
        precondition(layer.labels.allSatisfy { !$0.name.isEmpty && !$0.type.value.isEmpty })
        print("Plans passed for CT and MR. Rejected missing plane, invalid modalities and memory. Geometry and MR labels passed.")
        if args.count == 4, args[3] == "--cancel-ct" {
            let download = ct.first { $0.task == "ventricle_parts" }!
            let cancelledInstall = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await library.download(download) { _, _ in
                    preconditionFailure("A cancelled installation transferred bytes")
                }
            }
            do {
                _ = try await cancelledInstall.value
                preconditionFailure("A cancelled installation completed")
            } catch is CancellationError { }
            try MetalRuntime.prepare(library: URL(fileURLWithPath: args[2]))
            let installed = try await library.installedModels()
            let choices = try SeriesPlan.choices(modality: "CT", library: library, installed: installed)
            let source = try SourceVolume.view([Float](repeating: 0, count: grid.voxelCount), on: grid)
            for (task, _, _, _) in tasks {
                let ready = choices.first { $0.task == task }!
                precondition(ready.isAvailable && !ready.needsDownload && ready.downloadBytes == 0)
                let models = try SeriesPlan.checkedModels(for: ready, installed: installed)
                let token = CancellationToken()
                do {
                    _ = try await SegmentationRun.run(ready, on: source, models: models, library: library,
                                                      cancellation: token) { _ in token.cancel() }
                    preconditionFailure("The cancelled preset returned a volume")
                } catch where SegmentationFailure.classify(error) == .cancelled { }
                print("Cancelled", task, "during preprocessing without committing a volume.")
            }
            return
        }
        guard args.count == 3 else { return }
        let installed = try await library.installedModels()
        let plan = try SeriesPlan.choices(modality: "MR", library: library, installed: installed)[0]
        precondition(plan.isAvailable && !plan.needsDownload)
        try MetalRuntime.prepare(library: URL(fileURLWithPath: args[2]))
        try SegmentationRun.checkMemory(for: plan, grid: grid, models: installed, library: library)
        var values = [Float](repeating: 0, count: 48 * 48 * 24)
        for z in 0..<24 {
            for y in 4..<44 {
                for x in 4..<44 where (x-24)*(x-24)+(y-24)*(y-24) <= 400 {
                    values[z*2304+y*48+x] = Float(100 + ((z + x + 2*y) % 20))
                }
            }
        }
        let source = try SourceVolume.view(values, on: grid)
        let cancelled = CancellationToken()
        cancelled.cancel()
        do {
            _ = try await SegmentationRun.run(plan, on: source, models: installed, library: library,
                                              cancellation: cancelled) { _ in }
            preconditionFailure("Cancelled request completed")
        } catch where SegmentationFailure.classify(error) == .cancelled { }
        let result = try await SegmentationRun.run(plan, on: source, models: installed, library: library,
                                                   cancellation: CancellationToken()) { _ in }
        let inferred = try LabelLayer(result, task: plan.task, catalog: library.catalog, terminology: library.terminology)
        precondition(inferred.columns == 48 && inferred.rows == 48 && inferred.slices == 24)
        precondition(inferred.labels.allSatisfy { names[$0.value] == $0.structure })
        print("Synthetic MRI ran locally with 850 and 851. Restored 48 × 48 × 24. Cancellation passed.")
    }
}
