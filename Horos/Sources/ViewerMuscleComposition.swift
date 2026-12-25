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
import UniformTypeIdentifiers
import IsiXSegmentation
import IsiXPluginKit

extension ViewerMasksPanel {
    func addMuscleActions(to menu: NSMenu, layer: MaskLayer, group: [MaskLayer]) {
        guard let viewer, let masks = ViewerMaskLayers.existing(for: viewer),
              masks.navigationImages(layer: layer)?.images.first?.modalityString == "CT" else { return }
        for profile in [MuscleProfile.head, .abdomen] {
            let study = MaskRegions.Study.muscles(profile)
            guard study.supports(layer) else { continue }
            let title = profile == .head ? NSLocalizedString("Head muscle volumes…", comment: "Masks")
                : NSLocalizedString("Abdominal muscles and L3…", comment: "Masks")
            let item = menu.addItem(withTitle: title, action: #selector(openMuscleReview(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = (study, group.map(\.id))
        }
    }

    @objc private func openMuscleReview(_ item: NSMenuItem) {
        guard let viewer, let store = ViewerMaskLayers.existing(for: viewer),
              let (study, ids) = item.representedObject as? (MaskRegions.Study, [UUID]),
              let first = ids.first, first == selectedLayer?.id else { return }
        let layers = ids.compactMap(store.hostLayer)
        guard layers.count == ids.count else { return }
        RegionReviewWindow.open(panel: self, study: study, layers: layers)
    }
}

/// The slider always addresses the native frame of the selected layer.
/// Editing works on a private slice until the user creates a reviewed layer.
@MainActor
final class MuscleSliceReview: NSObject {
    private weak var panel: ViewerMasksPanel?
    private let layers: [MaskLayer]
    private var base: MaskLayer { layers[0] }
    private let profile: MuscleProfile
    private let slider = NSSlider()
    private let indicator = NSTextField(labelWithString: "")
    private let tool = NSPopUpButton()
    private let confirm = NSButton()
    private let undo = NSButton()
    private let apply = NSButton()
    private let save = NSButton()
    let picture = AnatomyPreview()
    let actions = NSStackView()
    let choices = NSStackView()
    var refresh: (() -> Void)?
    var validatedStore: (() -> ViewerMaskLayers?)?
    private var request: Task<Void, Never>?
    private var history = PlaneEditHistory()
    /// The slice as corrected, nil while it is that of the layer.
    private var current: Data? { history.current }
    private var slot: Int?
    private var generation = 0
    private var slice: Int { slider.integerValue }
    private(set) var result: L3Composition?
    private(set) var status = ""
    var pending: Bool { current != nil }

    init(profile: MuscleProfile, panel: ViewerMasksPanel, layers: [MaskLayer]) {
        self.profile = profile
        self.panel = panel
        self.layers = layers
        super.init()
        indicator.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        slider.minValue = 0
        slider.maxValue = Double(base.volume.slices - 1)
        slider.integerValue = panel.viewer.flatMap { ViewerMaskLayers.existing(for: $0) }?.shownSlice(of: base) ?? 0
        slider.widthAnchor.constraint(equalToConstant: 195).isActive = true
        slider.setAccessibilityLabel(NSLocalizedString("Slice", comment: ""))
        slider.target = self
        slider.action = #selector(slid)
        slider.isContinuous = false
        tool.addItems(withTitles: [NSLocalizedString("Inspect", comment: "Masks"),
                                   NSLocalizedString("Brush +", comment: "Masks"), NSLocalizedString("Brush −", comment: "Masks")])
        func add(_ button: NSButton, _ text: String, _ action: Selector, to bar: NSStackView) {
            button.title = text
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            bar.addArrangedSubview(button)
        }
        actions.addArrangedSubview(slider)
        actions.addArrangedSubview(indicator)
        if profile == .abdomen {
            add(NSButton(), NSLocalizedString("Suggest L3", comment: "Masks"), #selector(suggest), to: actions)
            add(confirm, NSLocalizedString("Confirm L3", comment: "Masks"), #selector(analyze), to: actions)
            add(save, "L3 JSON…", #selector(saveContour), to: actions)
        }
        choices.addArrangedSubview(tool)
        add(undo, NSLocalizedString("Undo", comment: ""), #selector(revert), to: choices)
        add(apply, NSLocalizedString("Create reviewed layer", comment: "Masks"), #selector(saveRevision), to: choices)
        picture.edit = { [weak self] x,y in self?.edit(x,y) }
        NotificationCenter.default.addObserver(self, selector: #selector(numbersChanged), name: ShownSliceNumber.changed, object: nil)
        updateControls()
    }

    func invalidate() {
        request?.cancel()
        generation += 1
        result = nil
        save.isEnabled = false
        status = ""
    }

    func pixelsChanged() {
        // Keep private brush edits. Only the CT preview and confirmed
        // composition depend on intensities, not the mask volumes.
        if !pending {
            invalidate()
            if profile == .abdomen { status = NSLocalizedString("Confirm L3", comment: "Masks") }
        }
        paint()
        refresh?()
    }

    func select(slot: Int?) {
        if self.slot != slot {
            self.slot = slot
            paint()
        }
        updateControls()
    }

    private func updateControls() {
        indicator.stringValue = shownNumber + "/\(base.volume.slices)"
        confirm.isEnabled = !pending
        save.isEnabled = result != nil && !pending
        slider.isEnabled = !pending
        undo.isEnabled = pending
        apply.isEnabled = pending
        tool.isEnabled = layers.count == 1 && slot != nil
    }

    func move(to z: Int) {
        guard !pending, (0..<base.volume.slices).contains(z) else { return }
        if slice != z { invalidate() }
        slider.integerValue = z
        updateControls()
        paint()
        refresh?()
    }

    @objc private func slid() {
        invalidate()
        move(to: slice)
        _ = panel?.locate(layer: base, column: base.volume.columns/2, row: base.volume.rows/2, slice: slice)
    }

    @objc private func suggest() {
        guard !pending, let store = validatedStore?() else { return }
        invalidate()
        let source = store.hostLayers.filter {
            $0.key == base.key && $0.placement == base.placement && $0.labels.contains { SpineLevels.level($0) != nil }
        }
        let manual = NSLocalizedString("Select the L3 slice manually and confirm.", comment: "Masks")
        guard source.count == 1, let attached = source.first else {
            status = manual
            paint()
            refresh?()
            return
        }
        let token = generation
        let active = SpineLevelsWindow.activeLevels(for: attached)
        let worker = Task.detached(priority: .userInitiated) {
            try (active ?? SpineLevels(layer: attached)).suggestedL3
        }
        status = NSLocalizedString("Analyzing mask…", comment: "")
        paint()
        refresh?()
        request = Task { [weak self] in
            let answer = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard let self, token == generation, let store = validatedStore?() else { return }
            guard let now = store.hostLayer(attached.id), now.voxelRevision == attached.voxelRevision,
                  let z = try? answer.get() else { status = manual; refresh?(); return }
            move(to: z)
            status = NSLocalizedString("Confirm L3", comment: "Masks")
            _ = panel?.locate(layer: base, column: base.volume.columns/2, row: base.volume.rows/2, slice: z)
            refresh?()
        }
    }

    /// The slice under the slider by the image the layer was laid on: after a
    /// change of plane, the images shown all name the first of the series.
    private var reference: L3Composition.Reference? {
        guard let sources = base.sourceSlices else { return nil }
        return L3Composition.Reference(layer: base, slice: slice, source: sources[slice], confirmed: true)
    }

    @objc private func analyze() {
        guard !pending, profile == .abdomen else { return }
        invalidate()
        let fail = NSLocalizedString("L3 unavailable. Check coverage, calibration, metal and the muscle mask.", comment: "Masks")
        let count = base.volume.columns * base.volume.rows
        guard count <= 4_194_304,
              let (_, data) = validatedStore?()?.maskSamples(layer: base, slice: slice, calibrated: true),
              let plane = reference else {
            status = fail
            paint()
            refresh?()
            return
        }
        let input = Array(data)
        let token = generation
        let worker = Task.detached(priority: .userInitiated) { [layers] in
            try L3Composition(layers: layers, reference: plane, calibratedCT: input)
        }
        status = NSLocalizedString("Analyzing mask…", comment: "")
        paint()
        refresh?()
        request = Task { [weak self] in
            let answer = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard let self, token == generation, validatedStore?()?.navigationImages(layer: base) != nil,
                  reference == plane else { return }
            result = try? answer.get()
            if let result {
                status = report(result)
            } else { status = fail }
            paint()
            refresh?()
        }
    }

    /// The number the viewer writes on the image under the slider.
    private var shownNumber: String {
        ShownSliceNumber.text(panel?.viewer.flatMap { ViewerMaskLayers.existing(for: $0) }?.shownNumber(ofSlice: slice, of: base))
    }

    /// What was measured, and on which image.
    private func report(_ result: L3Composition) -> String {
        let plane = result.reference
        let text = result.method + " · " + NSLocalizedString("Slice", comment: "") + " " + shownNumber + " · " +
            NSLocalizedString("Phase", comment: "") + " \(plane.phase + 1) · SOP \(plane.sop) [\(plane.frame)]"
        return result.wallClosed ? text
            : text + "\n" + NSLocalizedString("Open body wall. Fat compartments unavailable.", comment: "Masks")
    }

    /// The viewer numbers its images from the other end. Its stack may still
    /// be changing as it says so.
    @objc private func numbersChanged() {
        Task { [weak self] in
            guard let self else { return }
            updateControls()
            if let result { status = report(result) }
            refresh?()
        }
    }

    private func edit(_ x: Int, _ y: Int) {
        guard let store = validatedStore?(), let slot, tool.isEnabled, tool.indexOfSelectedItem > 0,
              store.navigationImages(layer: base) != nil,
              let label = base.labels.first(where: { profile.slot($0) == slot }) else { return }
        let old = current ?? base.volume.plane(slice)
        guard let next = try? profile.correctedPlane(layer: base, slice: slice, plane: old, label: label.value,
                                                     x: x, y: y, adding: tool.indexOfSelectedItem == 1),
              history.record(next, from: old) else { NSSound.beep(); return }
        invalidate()
        status = NSLocalizedString("Create reviewed layer", comment: "Masks")
        updateControls()
        paint()
        refresh?()
    }

    @objc private func revert() {
        history.undo()
        if !pending { status = "" }
        updateControls()
        paint()
        refresh?()
    }

    @objc private func saveRevision() {
        guard let panel, let store = validatedStore?(), let current, layers.count == 1,
              let layer = store.hostLayer(base.id), store.navigationImages(layer: layer) != nil else { return }
        do {
            var copy = layer.volume
            try copy.replace(slices: slice..<(slice + 1), with: copy.bytesPerLabel == 1 ? .uint8(current) : .uint16(current))
            let volume = try IsiXLabelVolume(columns: copy.columns, rows: copy.rows, slices: copy.slices,
                storage: copy.bytesPerLabel == 1 ? .uint8(copy.storage.data) : .uint16(copy.storage.data))
            let name = NSLocalizedString("Reviewed", comment: "Masks") + " · " + layer.name
            let added = try store.add(.init(name: name, labels: layer.labels.map(ViewerMaskLayers.pluginLabel),
                                            volume: volume, phase: layer.key.phase), of: layer)
            guard let reviewed = store.hostLayer(added.id.rawValue) else { return }
            RegionReviewWindow.open(panel: panel, study: .muscles(profile), layers: [reviewed])
        } catch { status = error.localizedDescription; refresh?() }
    }

    @objc private func saveContour() {
        guard let window = picture.window, result != nil, !pending else { return }
        let token = generation
        let save = NSSavePanel()
        save.allowedContentTypes = [.json]
        save.nameFieldStringValue = "L3"
        save.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = save.url, let self, token == self.generation,
                  let result = self.result, !self.pending,
                  self.validatedStore?()?.navigationImages(layer: self.base) != nil,
                  self.reference == result.reference else { return }
            do { try JSONEncoder().encode(result).write(to: url, options: .atomic) }
            catch { NSApp.presentError(error) }
        }
    }

    private func paint() {
        guard let store = validatedStore?(), let grid = base.grid, grid.columns * grid.rows <= 4_194_304,
              let (_, pixels) = store.maskSamples(layer: base, slice: slice) else {
            picture.clear()
            return
        }
        let width = grid.columns
        var focus = [Bool](repeating: false, count: width * grid.rows)
        if let slot {
            for layer in layers {
                let labels = Set(layer.labels.filter { profile.slot($0) == slot }.map(\.value))
                guard !labels.isEmpty else { continue }
                let wide = layer.volume.bytesPerLabel == 2
                let native = current ?? layer.volume.plane(slice)
                native.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
                    for i in focus.indices {
                        let v = wide ? Int(p.loadUnaligned(fromByteOffset: i*2, as: UInt16.self)) : Int(p[i])
                        if labels.contains(v) { focus[i] = true }
                    }
                }
            }
        }
        let codes = result?.tissueCodesUInt8
        picture.paint(width: width, height: grid.rows, x0: 0, y0: 0, aspect: grid.columnSpacing / grid.rowSpacing) { x, y in
            let i = y * width + x
            let gray = pixels[i].isFinite ? UInt8(min(255, max(0, (pixels[i] + 180) * 0.57))) : 0
            if focus[i] { return (255,gray/2,gray/2) }
            switch codes?[i] {
            case 1: return (gray/2,gray/2,240)
            case 2: return (244,197,gray/2)
            case 3: return (gray/2,198,gray/2)
            default: return (gray,gray,gray)
            }
        }
    }
}

extension MuscleSliceReview {
    func table(_ review: MaskRegions, profile: MuscleProfile, format: (Double?) -> String) -> ([[String]], String) {
        var rows = [[String]]()
        func add(_ name: String, _ region: MaskRegions.Measure?, _ cut: L3Composition.Measurement?) {
            let volume = !pending && (region?.voxels ?? 0) > 0 ? region?.volumeML : nil
            let percent = review.union.volumeML > 0 ? volume.map { $0 * 100 / review.union.volumeML } : nil
            var row = [name, format(volume), format(percent)]
            if profile == .abdomen { row += [format(cut?.areaCM2), format(cut?.meanHU)] }
            rows.append(row)
        }
        for (i, key) in (profile.names + ["∪ R", "∪ L"]).enumerated() {
            let name = key.replacingOccurrences(of: "_right", with: " R")
                .replacingOccurrences(of: "_left", with: " L").replacingOccurrences(of: "_", with: " ")
            add(name, review.measures[i+1], result?.muscles[i+1])
        }
        add(NSLocalizedString("Segment union", comment: ""), review.union, result?.identifiedMuscles)
        if let result {
            func tissue(_ type: L3Composition.Tissue, _ name: String) {
                add(name, nil, result.tissues[Int(type.rawValue)])
            }
            tissue(.muscleRange, "[−29.5, 150.5) HU")
            if result.wallClosed {
                tissue(.subcutaneous, "🔵 " + NSLocalizedString("Subcutaneous fat", comment: "Masks"))
                tissue(.intermuscular, "🟡 " + NSLocalizedString("Intermuscular fat", comment: "Masks"))
                tissue(.visceral, "🟢 " + NSLocalizedString("Visceral fat", comment: "Masks"))
            } else {
                tissue(.undividedFat, "[−190, −29.5) HU")
            }
        }
        let missing = profile.names.indices.contains { review.measures[$0+1]?.voxels ?? 0 == 0 }
        let origins = layers.flatMap { layer in
            layer.labels.compactMap { label -> String? in
                guard profile.slot(label) != nil, let origin = layer.segmentAlgorithms[label.value] else { return nil }
                return [origin.name, origin.version].compactMap { $0 }.joined(separator: " ")
            }
        }
        var notes = [([profile.rawValue, "mL (3D/1)"] + Set(origins).sorted()).joined(separator: " · ")]
        if !status.isEmpty { notes.append(status) }
        if review.touchesBoundary || missing {
            notes.append(NSLocalizedString("Incomplete coverage. Volumes include only the available mask.", comment: "Masks"))
        }
        return (rows, notes.joined(separator: "\n"))
    }
}
