//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// MLX runs only on Apple silicon: the x86_64 slice of the plug-in leaves this out (TotalSegmentatorPlugin).
#if arch(arm64)
import AppKit
import IsiXPluginKit
import Metal
import TotalSegmentatorCore
import TotalSegmentatorPluginEngine

/// From the command to the result: checks the series, offers the resolutions, downloads what is missing, reads
/// the volume, runs the models, lays the labels over the series and saves them as a segmentation series.
@MainActor
final class SegmentationController {
    private struct Request: Sendable {
        let source: SeriesPlan.Source<IsiXImageGeometry>
        let grid: VolumeGrid

        /// The slice of the source that each slice of the viewer is now.
        /// Refuses a viewer that shows other images than the source.
        @discardableResult
        @MainActor func order(in viewer: IsiXViewer) throws -> [Int] {
            try Task.checkCancellation()
            let live = try viewer.series()
            guard let order = try source.order(studyUID: live.studyInstanceUID, seriesUID: live.seriesInstanceUID,
                                               modality: live.modality, phase: live.currentPhase, count: live.sliceCount,
                                               frameAt: { Self.place(try viewer.geometry(slice: $0, phase: live.currentPhase)) })
            else { throw PluginFailure.seriesChanged }
            return order
        }

        /// Where an image lies. The interval to the next slice changes its
        /// sign with the order of the stack, and is measured again when the
        /// viewer sorts it, while no image moves.
        static func place(_ geometry: IsiXImageGeometry) -> IsiXImageGeometry {
            var place = geometry
            place.sliceInterval = 0
            return place
        }
    }

    private let context: IsiXPluginContext
    private let library: ModelLibrary
    /// True from the command until the run ends: one segmentation at a time.
    private var isBusy = false
    private var licenses: LicensesWindowController?

    init(context: IsiXPluginContext) throws {
        self.context = context
        library = try ModelLibrary()
    }

    // MARK: the command

    /// Refuses, with the reason, what cannot be segmented before anything is downloaded or read; then offers the
    /// resolutions.
    func segment(_ viewer: IsiXViewer) throws {
        guard !isBusy else { throw PluginFailure.busy }
        let series = try viewer.series()
        let modality = series.modality?.uppercased() ?? ""
        guard ["CT", "MR"].contains(modality) else { throw PluginFailure.notCT(series.modality) }
        guard series.seriesInstanceUID?.isEmpty == false else { throw PluginFailure.seriesChanged }
        let phase = series.currentPhase
        let geometries = try (0..<series.sliceCount).map { try viewer.geometry(slice: $0, phase: phase) }
        guard let first = geometries.first else { throw PluginFailure.noImages }
        guard geometries.allSatisfy({ $0.columns == first.columns && $0.rows == first.rows &&
            $0.imagePosition.x.isFinite && $0.imagePosition.y.isFinite && $0.imagePosition.z.isFinite })
        else { throw PluginFailure.grid(.mixedOrientations) }
        let grid: VolumeGrid
        do {
            grid = try VolumeGrid(columns: first.columns, rows: first.rows, slices: geometries.map(SliceGeometry.init))
        } catch let error as VolumeGridError {
            throw PluginFailure.grid(error)
        }
        do {
            try MetalRuntime.prepare(library: context.bundle.url(forResource: "mlx", withExtension: "metallib"))
            guard let device = MTLCreateSystemDefaultDevice() else { throw SegmentationFailure.noAppleSiliconGPU }
            try SeriesPlan.checkFootprint(grid: grid, workingSet: device.recommendedMaxWorkingSetSize,
                                          allocated: UInt64(device.currentAllocatedSize))
        } catch let failure as SegmentationFailure {
            throw PluginFailure.segmentation(failure)
        }
        isBusy = true
        let library = self.library
        let source = SeriesPlan.Source(studyUID: series.studyInstanceUID, seriesUID: series.seriesInstanceUID,
                                       modality: series.modality, phase: phase,
                                       frames: geometries.map(Request.place))
        let request = Request(source: source, grid: grid)
        Task { @MainActor in
            do {
                let installed = try await library.installedModels()
                let plans = try SeriesPlan.choices(modality: modality, library: library, installed: installed)
                guard !plans.isEmpty else { throw PluginFailure.segmentation(.notHosted(dataset: 0)) }
                try request.order(in: viewer)
                onMainRunLoop { self.offer(plans, viewer: viewer, request: request) }
            } catch {
                self.isBusy = false
                showMessage(L("TotalSegmentator"), PluginFailure.describe(any: error), style: .warning)
            }
        }
    }

    private func offer(_ plans: [TaskPlan], viewer: IsiXViewer, request: Request) {
        switch Chooser(plans: plans, library: library).run() {
        case .cancel:
            isBusy = false
        case .licenses:
            isBusy = false
            showLicenses()
        case .run(let plan):
            start(plan, viewer: viewer, request: request)
        }
    }

    // MARK: the run

    private struct Outcome: Sendable {
        var structures: Int
        var seconds: Double
        /// Why the segmentation series was not saved, when it was not.
        var saveFailure: String?
    }

    private func start(_ plan: TaskPlan, viewer: IsiXViewer, request: Request) {
        let library = self.library
        do {
            try context.startTask(named: L("TotalSegmentator")) { progress in
                let started = Date()
                let result: Result<Outcome, any Error>
                do {
                    result = .success(try await Self.run(plan, viewer: viewer, request: request,
                                                         library: library, progress: progress, started: started))
                } catch {
                    result = .failure(error)
                }
                await MainActor.run { self.finish(result) }
            }
        } catch {
            isBusy = false
            showMessage(L("TotalSegmentator"), PluginFailure.describe(any: error), style: .warning)
        }
    }

    private nonisolated static func run(_ plan: TaskPlan, viewer: IsiXViewer, request: Request,
                                        library: ModelLibrary, progress: IsiXTaskProgress,
                                        started: Date) async throws -> Outcome {
        guard plan.isAvailable else { throw SegmentationFailure.notHosted(dataset: plan.unavailable.first ?? 0) }
        let grid = request.grid, phase = request.source.phase
        try await request.order(in: viewer)
        if plan.needsDownload {
            progress.report(0, message: L("Downloading the models…"))
            _ = try await library.download(plan) { completed, total in
                progress.report(Double(completed) / Double(max(total, 1)),
                                message: L("Downloading the models: %@ of %@", size(completed), size(total)))
            }
        }
        try Task.checkCancellation()
        // The sheet can stay open while the models are moved or replaced.
        // Verify the localizer as well as the main model again before use.
        let models = try SeriesPlan.checkedModels(for: plan, installed: await library.installedModels())
        try Task.checkCancellation()
        // Before the volume is read: the run needs several times its size.
        try SegmentationRun.checkMemory(for: plan, grid: grid, models: models, library: library)

        progress.report(0, message: L("Reading the series…"))
        try await request.order(in: viewer)
        let (source, read) = try await readSource(viewer, request: request, progress: progress)

        let token = CancellationToken()
        let labels = try await withTaskCancellationHandler {
            try await SegmentationRun.run(plan, on: source, models: models, library: library, cancellation: token) {
                progress.report($0.fraction, message: message(for: $0))
            }
        } onCancel: {
            token.cancel()
        }
        try Task.checkCancellation()

        guard SeriesPlan.matches(labels, grid: read.grid, task: plan.task, library: library) else {
            throw PluginFailure.seriesChanged
        }
        let layer = try LabelLayer(labels, task: plan.task, catalog: library.catalog, terminology: library.terminology)
        guard !layer.labels.isEmpty else { throw PluginFailure.nothingFound }
        let draft = try draft(of: layer, phase: phase, plan: plan)
        let added = try await MainActor.run {
            // The viewer can have turned the stack over while the models ran:
            // each slice of labels goes to the image it was computed from.
            let order = try read.order(in: viewer)
            try Task.checkCancellation()
            return try viewer.addMaskLayer(try reordered(draft, slices: order))
        }
        let seconds = Date().timeIntervalSince(started)

        progress.report(0, message: L("Saving the segmentation series…"))
        let options = IsiXSegmentationOptions(encoding: .labelMap, seriesDescription: draft.name,
                                              algorithmName: plan.task == "total" ? "TotalSegmentator" : "TotalSegmentator " + plan.task,
                                              algorithmVersion: "\(library.upstreamVersion) MLX")
        do {
            _ = try await viewer.saveMaskLayer(added.id, as: options, progress: progress)
            return Outcome(structures: layer.labels.count, seconds: seconds, saveFailure: nil)
        } catch {
            if Task.isCancelled || error is CancellationError {
                try? await viewer.removeMaskLayer(added.id)
                throw CancellationError()
            }
            // The labels stay over the series: only the copy in the database is missing.
            return Outcome(structures: layer.labels.count, seconds: seconds, saveFailure: PluginFailure.describe(any: error))
        }
    }

    /// The viewer's volume of `phase`, checked against the slices the series had when the command was chosen,
    /// and the request for the volume as it was read: the labels come in the order of its slices.
    private nonisolated static func readSource(_ viewer: IsiXViewer, request: Request,
                                               progress: IsiXTaskProgress) async throws -> (ScalarVolumeView, Request) {
        let volume = try await viewer.volume(phase: request.source.phase, progress: progress)
        let places = volume.geometries.map(Request.place), asked = request.source
        guard volume.columns == request.grid.columns, volume.rows == request.grid.rows,
              asked.order(of: places) != nil else {
            throw PluginFailure.seriesChanged
        }
        let grid: VolumeGrid
        do {
            grid = try VolumeGrid(columns: volume.columns, rows: volume.rows,
                                  slices: volume.geometries.map(SliceGeometry.init))
        } catch let error as VolumeGridError {
            throw PluginFailure.grid(error)
        }
        let source = SeriesPlan.Source(studyUID: asked.studyUID, seriesUID: asked.seriesUID, modality: asked.modality,
                                       phase: asked.phase, frames: places)
        return (try SourceVolume.view(volume.voxels, on: grid), Request(source: source, grid: grid))
    }

    /// `draft` with its slices in `order`.
    private nonisolated static func reordered(_ draft: IsiXMaskLayerDraft, slices order: [Int]) throws -> IsiXMaskLayerDraft {
        let volume = draft.volume
        let labels = SeriesPlan.reordered(volume.storage.data, slices: order)
        let storage: IsiXLabelVolume.Storage = volume.storage.bytesPerLabel == 1 ? .uint8(labels) : .uint16(labels)
        var moved = draft
        moved.volume = try IsiXLabelVolume(columns: volume.columns, rows: volume.rows, slices: volume.slices, storage: storage)
        return moved
    }

    private nonisolated static func draft(of layer: LabelLayer, phase: Int,
                                          plan: TaskPlan) throws -> IsiXMaskLayerDraft {
        let storage: IsiXLabelVolume.Storage = layer.bytesPerLabel == 1 ? .uint8(layer.data) : .uint16(layer.data)
        let volume = try IsiXLabelVolume(columns: layer.columns, rows: layer.rows, slices: layer.slices, storage: storage)
        let labels = layer.labels.map { label in
            IsiXMaskLabel(value: label.value, name: ["total","total_mr"].contains(plan.task) ? label.name : label.structure,
                          color: IsiXROIColor(red: label.red, green: label.green, blue: label.blue),
                          group: label.group,
                          category: IsiXCodedConcept(value: label.category.value, scheme: label.category.scheme,
                                                     meaning: label.category.meaning),
                          type: IsiXCodedConcept(value: label.type.value, scheme: label.type.scheme,
                                                 meaning: label.type.meaning))
        }
        let base = plan.profile == .fast ? L("TotalSegmentator, fast (experimental)") : L("TotalSegmentator (experimental)")
        let name = plan.task == "total" ? base : plan.task + " · " + base
        return IsiXMaskLayerDraft(name: name, labels: labels, volume: volume, phase: phase, opacity: 0.5)
    }

    private nonisolated static func message(for progress: RunProgress) -> String {
        let model = progress.model + 1, count = progress.modelCount
        switch progress.stage {
        case .preparing:
            return L("Model %d of %d: preparing the volume", model, count)
        case .loadingWeights:
            return L("Model %d of %d: loading the weights", model, count)
        case let .segmenting(completed, total) where total > 0:
            return L("Model %d of %d: segmenting, block %d of %d", model, count, completed, total)
        case .segmenting:
            return L("Model %d of %d: segmenting", model, count)
        case .restoring:
            return L("Model %d of %d: restoring the labels to the series", model, count)
        }
    }

    private func finish(_ result: Result<Outcome, any Error>) {
        isBusy = false
        switch result {
        case .success(let outcome):
            let duration = Duration.seconds(outcome.seconds).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
            if let failure = outcome.saveFailure {
                showMessage(L("TotalSegmentator"),
                            L("%d structures segmented in %@ and laid over the series, but the segmentation series could not be saved: %@",
                              outcome.structures, duration, failure), style: .warning)
            } else {
                showMessage(L("TotalSegmentator"),
                            L("%d structures segmented in %@. They are laid over the series and saved as a segmentation series of the study. The result is experimental: check it before you use it.",
                              outcome.structures, duration))
            }
        case .failure(let error):
            if SegmentationFailure.classify(error) == .cancelled { return }
            showMessage(L("TotalSegmentator"), PluginFailure.describe(any: error), style: .warning)
        }
    }

    // MARK: licences and models

    func showLicenses() {
        if licenses == nil {
            licenses = LicensesWindowController(bundle: context.bundle, library: library) { [weak self] in self?.isBusy ?? false }
        }
        licenses?.present()
    }
}

#endif
