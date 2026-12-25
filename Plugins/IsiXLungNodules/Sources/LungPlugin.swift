//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXPluginKit
import TotalSegmentatorCore
import TotalSegmentatorPluginEngine

/// Optional Apple silicon development plugin. The host also supports
/// reviewing compatible imported masks without the inference plugin.
public final class LungPlugin: IsiXPlugin {
    private var running = false
    private var active = false

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        active = true
        try context.register(IsiXCommand(id: "lungNodules", title: "Lung nodule candidates (research)…",
                                         placement: .roiTools, requirement: .viewer)) { [weak self, weak context] invocation in
            guard let self, let viewer = invocation.viewer, let context else { return }
            try self.start(in: viewer, context: context)
        }
    }

    public func deactivate() { active = false }

    private func start(in viewer: IsiXViewer, context: IsiXPluginContext) throws {
        guard !running else { throw SegmentationFailure.alreadyRunning }
        let snapshot = try viewer.series()
        guard snapshot.modality == "CT", snapshot.sliceCount >= 2,
              let uid = snapshot.seriesInstanceUID, !uid.isEmpty,
              let study = snapshot.studyInstanceUID, !study.isEmpty else {
            throw IsiXPluginError.hostFailure("Choose a CT volume with a regular grid.")
        }
        let phase = snapshot.currentPhase
        let geometry = try (0..<snapshot.sliceCount).map { try viewer.geometry(slice: $0, phase: phase) }
        let grid = try makeGrid(geometry)
        let location = ModelLibrary.defaultRoot().appendingPathComponent("Lung913")
        guard FileManager.default.fileExists(atPath: location.appendingPathComponent("manifest.json").path) else {
            throw IsiXPluginError.hostFailure("Install the verified MLX 913 weights and the Fast CT model before running.")
        }
        let alert = NSAlert()
        alert.messageText = "Experimental lung nodule segmentation"
        alert.informativeText = "Research only. Verify chest coverage and CT phase. The two local models run in sequence. Original masks are preserved. This output has no diagnostic score."
        alert.addButton(withTitle: "Cancel")
        let reference = ModelLibrary.defaultRoot().appendingPathComponent("Lung298")
        let hasReference = FileManager.default.fileExists(atPath: reference.appendingPathComponent("mlx-manifest.json").path)
        alert.addButton(withTitle: hasReference ? "Run with 3 mm crop (297)" : "Run locally")
        if hasReference { alert.addButton(withTitle: "Run with 6 mm crop (298)") }
        let crop: LungPipeline.CropModel
        switch alert.runModal() {
        case .alertSecondButtonReturn: crop = .robust
        case .alertThirdButtonReturn where hasReference:
            do { try LungPipeline.validateReferenceCrop(in: reference) }
            catch { throw IsiXPluginError.hostFailure("Check the full-precision 298 model and manifest.") }
            crop = .reference
        default: return
        }
        try MetalRuntime.prepare(library: context.bundle.url(forResource: "mlx", withExtension: "metallib"))
        running = true
        do {
            try context.startTask(named: "Lung nodule candidates") { progress in
                do {
                    let volume = try await viewer.volume(phase: phase, progress: progress)
                    guard volume.geometries == geometry, volume.attributes.allSatisfy({ $0.seriesInstanceUID == uid }),
                          volume.voxels.allSatisfy(\.isFinite) else { throw IsiXPluginError.hostFailure("CT input changed.") }
                    let result = try await LungPipeline.detect(volume.voxels, grid: grid, folder: location,
                                                               cropModel: crop) {
                        progress.report($0, message: "Local CT segmentation")
                    }
                    try Task.checkCancellation()
                    guard result.dimensions.xyz == grid.dimensionsXYZ else { throw LungPipeline.Failure.invalidOutput }
                    let values: [UInt8]
                    switch result.storage {
                    case .uint8(let bytes): values = bytes
                    case .uint16(let words):
                        guard words.allSatisfy({ $0 <= 2 }) else { throw LungPipeline.Failure.invalidOutput }
                        values = words.map(UInt8.init)
                    }
                    let labels = try IsiXLabelVolume(columns: volume.columns, rows: volume.rows, slices: volume.slices,
                                                     storage: .uint8(Data(values)))
                    let draft = IsiXMaskLayerDraft(name: "Lung nodules · MLX 913 · crop \(crop.rawValue) · 0.2.0 · research",
                                                  labels: [.init(value: 1, name: "lung", color: .init(red: 0.3, green: 0.6, blue: 1), isVisible: false),
                                                           .init(value: 2, name: "lung_nodules", color: .init(red: 1, green: 0.75, blue: 0))],
                                                  volume: labels, phase: phase)
                    try await MainActor.run {
                        let current = try viewer.series()
                        guard self.active, current.studyInstanceUID == study, current.seriesInstanceUID == uid,
                              current.currentPhase == phase, current.sliceCount == geometry.count,
                              try geometry.indices.allSatisfy({ try viewer.geometry(slice: $0, phase: phase) == geometry[$0] })
                        else { throw IsiXPluginError.hostFailure("The source series or phase changed.") }
                        try Task.checkCancellation()
                        _ = try viewer.addMaskLayer(draft)
                        self.running = false
                        let message = values.contains(2) ?
                            "Open Masks and use Review lung nodule candidates on the new layer." :
                            "The model produced no nodule components. This does not exclude disease."
                        progress.report(1, message: message)
                    }
                } catch {
                    await MainActor.run { self.running = false }
                    if Task.isCancelled { throw CancellationError() }
                    switch error {
                    case LungPipeline.Failure.noLungs: throw IsiXPluginError.hostFailure("Cannot define a lung crop.")
                    case LungPipeline.Failure.missingModels: throw IsiXPluginError.hostFailure("Missing verified CT models.")
                    case LungNetwork.Failure.memory: throw IsiXPluginError.hostFailure("Insufficient memory for this volume.")
                    // The application, or a check above, says what is wrong with the series.
                    case let refusal as IsiXPluginError: throw refusal
                    default: throw IsiXPluginError.hostFailure("Segmentation failed. Check model integrity and source geometry.")
                    }
                }
            }
        } catch {
            running = false
            throw error
        }
    }

    private func makeGrid(_ geometries: [IsiXImageGeometry]) throws -> VolumeGrid {
        func point(_ p: IsiXVector3) -> SIMD3<Double> { SIMD3(p.x,p.y,p.z) }
        guard let first = geometries.first, geometries.allSatisfy({ $0.columns == first.columns && $0.rows == first.rows })
        else { throw IsiXPluginError.dimensionMismatch }
        return try VolumeGrid(columns: first.columns, rows: first.rows, slices: geometries.map {
            SliceGeometry(position: point($0.imagePosition), rowDirection: point($0.rowDirection),
                          columnDirection: point($0.columnDirection), columnSpacing: $0.columnSpacing, rowSpacing: $0.rowSpacing)
        })
    }
}
