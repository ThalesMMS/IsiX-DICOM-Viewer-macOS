//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

#if arch(arm64)
import Foundation
import Metal
import TotalSegmentatorCore
import TotalSegmentatorPluginEngine

/// Local choices are intentionally narrower than the catalog. A listed task
/// may have no supported precision, or no openly licensed weights.
enum SeriesPlan {
    /// An inference belongs to the volume it read. A different displayed slice
    /// is harmless, and so is another order of the same slices: the viewer
    /// turns a stack over, or sorts it, when it opens a reconstruction or a
    /// thick slab. A different series, phase or frame geometry is not.
    struct Source<Frame: Sendable & Hashable>: Sendable {
        let studyUID: String?
        let seriesUID: String?
        let modality: String?
        let phase: Int
        /// Where each slice lies, in the order of the volume.
        let frames: [Frame]

        /// The slice of the volume that each slice of the series is now, or
        /// nil when it is not the same series, phase or set of slices.
        func order(studyUID: String?, seriesUID: String?, modality: String?, phase: Int, count: Int,
                   frameAt: (Int) throws -> Frame) rethrows -> [Int]? {
            guard self.studyUID == studyUID, self.seriesUID == seriesUID, self.modality == modality,
                  self.phase == phase, frames.count == count else { return nil }
            return order(of: try (0..<count).map(frameAt))
        }

        /// The slice of the volume that lies where each of `current` does. Nil
        /// when they are not the same slices, or when two in another order lie
        /// in one place and cannot be told apart.
        func order(of current: [Frame]) -> [Int]? {
            if current == frames { return Array(frames.indices) }
            guard current.count == frames.count else { return nil }
            var places: [Frame: Int] = [:]
            for (index, frame) in frames.enumerated() {
                guard places.updateValue(index, forKey: frame) == nil else { return nil }
            }
            var order: [Int] = []
            for frame in current {
                guard let index = places.removeValue(forKey: frame) else { return nil }
                order.append(index)
            }
            return order
        }
    }

    /// The slices of `voxels`, stored one after the other, in `order`: the
    /// slice `order[i]` at place `i`.
    static func reordered(_ voxels: Data, slices order: [Int]) -> Data {
        guard !order.isEmpty, order != Array(order.indices) else { return voxels }
        let length = voxels.count / order.count
        var result = Data(capacity: voxels.count)
        for slice in order {
            let start = voxels.startIndex + slice * length
            result.append(voxels[start..<start + length])
        }
        return result
    }

    /// The two-stage CT presets must keep their own localizer. A missing
    /// auxiliary model never authorizes a run on the entire field of view.
    private static let localizers = ["ventricle_parts": 297, "head_muscles": 297, "abdominal_muscles": 300]

    static func permitted(task: String, modality: String, profile: SegmentationProfile,
                          library: ModelLibrary) -> Bool {
        guard let record = library.catalog.record(task), record.license == .open,
              record.availability.status == .supported, record.modality.rawValue == modality,
              profile == .standard || task == "total" else { return false }
        if let crop = localizers[task] {
            guard record.crop?.model.dataset == crop, record.crop?.labels.isEmpty == false else { return false }
        }
        return true
    }

    static func choices(modality: String, library: ModelLibrary, installed: [Int: URL]) throws -> [TaskPlan] {
        let tasks: [String]
        switch modality {
        case "CT": tasks = ["total", "ventricle_parts", "head_muscles", "abdominal_muscles",
                            "liver_segments", "liver_lesions", "vertebrae_body", "vertebrae_pp_refined"]
        case "MR": tasks = ["total_mr"]
        default: return []
        }
        var choices: [TaskPlan] = []
        for task in tasks {
            let profiles: [SegmentationProfile] = task == "total" ? [.standard, .fast] : [.standard]
            for profile in profiles {
                guard permitted(task: task, modality: modality, profile: profile, library: library) else { continue }
                let plan = try library.plan(task: task, profile: profile, installed: installed)
                guard !plan.datasets.isEmpty,
                      plan.datasets.allSatisfy({ dataset in
                          library.bundles.bundles.contains { $0.dataset == dataset && $0.license == .open }
                      }), plan.downloads.allSatisfy({ $0.license == .open }) else { continue }
                choices.append(plan)
            }
        }
        return choices
    }

    /// Keep the exact choice from the sheet, including its ordered model
    /// list. The store checks every installed file against the pinned hashes.
    static func checkedModels(for plan: TaskPlan, installed: [Int: URL]) throws -> [Int: URL] {
        for dataset in plan.datasets where installed[dataset] == nil {
            throw SegmentationFailure.notHosted(dataset: dataset)
        }
        return installed.filter { plan.datasets.contains($0.key) }
    }

    static func storageBytes(of plan: TaskPlan, library: ModelLibrary) -> Int64? {
        guard plan.isAvailable else { return nil }
        var bytes = plan.downloadBytes
        for (id, folder) in plan.installed {
            guard let bundle = library.bundles.bundles.first(where: {
                $0.dataset == id && folder.lastPathComponent == "\(id)-\($0.identity)"
            }) else { return nil }
            bytes += bundle.bytes
        }
        return bytes
    }

    static func matches(_ volume: LabelVolume, grid: VolumeGrid, task: String, library: ModelLibrary) -> Bool {
        guard [volume.dimensions.width, volume.dimensions.height, volume.dimensions.depth] == grid.dimensionsXYZ,
              let names = library.catalog.record(task)?.labels, names == volume.labels else { return false }
        for row in 0..<4 {
            for column in 0..<4 where !(abs(volume.affine[row, column] - grid.affine[row, column]) < 0.0001) {
                return false
            }
        }
        return true
    }

    /// Before a download, reject even the lower bound if it cannot fit.
    /// The full model-dependent estimate requires installed manifests.
    static func checkFootprint(grid: VolumeGrid, workingSet: UInt64, allocated: UInt64) throws {
        var minimum = MemoryLayout<Float>.stride + MemoryLayout<UInt8>.stride
        for extent in [grid.columns, grid.rows, grid.slices] {
            let (result, overflow) = minimum.multipliedReportingOverflow(by: extent)
            if overflow { throw VolumeGridError.invalidSpacing }
            minimum = result
        }
        let available = Int(clamping: workingSet > allocated ? workingSet - allocated : 0)
        if workingSet > 0, minimum > available {
            throw SegmentationFailure.insufficientMemory(requiredBytes: minimum, availableBytes: available)
        }
    }
}
#endif
