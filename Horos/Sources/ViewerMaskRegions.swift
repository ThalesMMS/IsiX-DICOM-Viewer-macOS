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
import IsiXSegmentation
import UniformTypeIdentifiers

extension ViewerMasksPanel {
    func addRegionActions(to menu: NSMenu, layer: MaskLayer) {
        guard let viewer, let masks = ViewerMaskLayers.existing(for: viewer) else { return }
        let linked = masks.hostLayers.filter { other in
            layer.id != other.id && layer.segmentationInstanceUID != nil &&
                other.segmentationInstanceUID == layer.segmentationInstanceUID && other.key == layer.key
        }
        let group = [layer] + linked
        addMuscleActions(to: menu, layer: layer, group: group)
        if MaskRegions.Study.lung.supports(layer), masks.navigationImages(layer: layer)?.images.first?.modalityString == "CT" {
            let option = menu.addItem(withTitle: NSLocalizedString("Lung volumes and density…", comment: "Masks"),
                                      action: #selector(reviewRegions(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = RegionSelection(study: .lung, ids: group.map(\.id))
        }
        let study = MaskRegions.Study.liver
        guard study.supports(layer) else { return }
        var contexts: [MaskLayer?] = [nil]
        if !group.contains(where: { $0.labels.contains { study.slot($0) == 0 } }) {
            contexts += masks.hostLayers.filter { other in
                other.key == layer.key && other.placement == layer.placement &&
                    other.labels.contains { study.slot($0) == 0 } && !study.supports(other)
            }.map(Optional.some)
        }
        for context in contexts {
            let primary = NSLocalizedString("Liver segments…", comment: "Masks")
            let title = context.map { primary + " · " + $0.name } ?? primary
            let option = menu.addItem(withTitle: title, action: #selector(reviewRegions(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = RegionSelection(study: study, ids: (group + [context].compactMap { $0 }).map(\.id))
        }
    }

    @objc private func reviewRegions(_ item: NSMenuItem) {
        guard let viewer, let masks = ViewerMaskLayers.existing(for: viewer),
              let choice = item.representedObject as? RegionSelection, choice.ids.first == selectedLayer?.id else { return }
        let layers = choice.ids.compactMap { masks.hostLayer($0) }
        guard layers.count == choice.ids.count else { return }
        RegionReviewWindow.open(panel: self, study: choice.study, layers: layers)
    }
}

private struct RegionSelection {
    let study: MaskRegions.Study
    let ids: [UUID]
}

private struct RegionSurface: Sendable {
    let slot: Int
    let vertices: Data
    let triangles: Data
    let smooth: Data

    init(slot: Int, mesh: ROISurfaceMesh) {
        self.slot = slot
        // A single display-only relaxation. Apply the same operator to the
        // original vertices each time the option is toggled.
        let original = mesh.vertices
        var sum = [SIMD3<Double>](repeating: .zero, count: original.count)
        var count = [Int](repeating: 0, count: original.count)
        var indices = [UInt64]()
        for (a, b, c) in mesh.faces {
            for (v, other) in [(a,b), (b,c), (c,a)] {
                sum[v] += original[other]
                count[v] += 1
                indices.append(UInt64(v))
            }
        }
        triangles = indices.withUnsafeBytes { Data($0) }
        vertices = original.flatMap { [$0.x, $0.y, $0.z] }.withUnsafeBytes { Data($0) }
        smooth = original.indices.flatMap { i -> [Double] in
            let v = original[i] * 0.75 + sum[i] * (0.25 / Double(max(1, count[i])))
            return [v.x, v.y, v.z]
        }.withUnsafeBytes { Data($0) }
    }

    static func build(_ model: MaskRegions, layers: [MaskLayer]) throws -> [RegionSurface] {
        guard let first = layers.first, let grid = first.grid, let placement = first.placement else {
            throw MaskRegions.Failure.incompatible
        }
        let origins = grid.origins.map { [$0.x, $0.y, $0.z] }
        let geometry = DicomSEGGeometry(rows: grid.rows, columns: grid.columns, frames: grid.slices,
            spacingRow: grid.rowSpacing, spacingCol: grid.columnSpacing, sliceThickness: placement.sliceThickness ?? 1,
            origin: origins[0], orientation: placement.orientation, frameOfReferenceUID: first.key.frameOfReferenceUID,
            frameOrigins: origins)
        var surfaces = [RegionSurface]()
        for slot in model.measures.keys.sorted() where slot > 0 && (model.measures[slot]?.voxels ?? 0) > 0 {
            let members = model.sources.filter { $0.slot == slot }
            // A side inferred from its lobes has no separate surface.
            guard !members.isEmpty else { continue }
            var frames = [Data]()
            for z in 0..<grid.slices {
                try Task.checkCancellation()
                var frame = Data(count: grid.columns * grid.rows)
                for member in members {
                    guard let layer = layers.first(where: { $0.id == member.layer }) else { continue }
                    let wide = layer.volume.bytesPerLabel == 2
                    frame.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
                        layer.volume.plane(z).withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                            for i in 0..<dest.count {
                                let v = wide ? Int(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)) : Int(raw[i])
                                if v == member.label.value { dest[i] = 1 }
                            }
                        }
                    }
                }
                frames.append(frame)
            }
            let segment = DicomSEGSegment(number: UInt16(slot), label: "", trackingUID: "", color: (1, 1, 1),
                visible: true, kind: .binary, algorithm: "MANUAL", provenance: "", referencedSOPInstanceUIDs: [],
                frames: frames, maximumFractionalValue: 1)
            surfaces.append(RegionSurface(slot: slot, mesh: HorosSEGSurface.extract(segment: segment, geometry: geometry)))
        }
        return surfaces
    }
}

/// The table, export and displayed surfaces use the same snapshot. The
/// original labels and their source references stay in the Masks panel.
@MainActor
final class RegionReviewWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var current: RegionReviewWindow?
    private weak var host: ViewerMasksPanel?
    private weak var sourcePixels: AnyObject?
    private var pixelRevision = 0
    private let study: MaskRegions.Study
    private let layers: [MaskLayer]
    private var job: Task<Void, Never>?
    private var surfaces = [RegionSurface]()
    private var actors = [Int: IsiXVTKActor]()
    private var review: MaskRegions?
    private let table = NSTableView()
    private let visible = NSButton(checkboxWithTitle: NSLocalizedString("Visible", comment: ""), target: nil, action: nil)
    private let smooth = NSButton(checkboxWithTitle: NSLocalizedString("Smooth surface", comment: ""), target: nil, action: nil)
    private let opacity = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let preview = ROIVolumeView(frame: NSRect(x: 0, y: 0, width: 450, height: 400))
    private let message = NSTextView()
    private var controls = [NSButton]()
    private var rows = [[String]]()
    private var imported: LungDensityReport?
    private var muscle: MuscleSliceReview?
    private var title: String {
        if let profile = study.muscleProfile {
            return profile == .head ? NSLocalizedString("Head muscle volumes…", comment: "Masks")
                : NSLocalizedString("Abdominal muscles and L3…", comment: "Masks")
        }
        return study == .liver ? NSLocalizedString("Liver segments", comment: "Masks")
                        : NSLocalizedString("Lung volumes and density", comment: "Masks")
    }

    static func open(panel: ViewerMasksPanel, study: MaskRegions.Study, layers: [MaskLayer]) {
        current?.close()
        let made = RegionReviewWindow(panel: panel, study: study, layers: layers)
        current = made
        made.showWindow(nil)
        made.start()
    }

    private init(panel: ViewerMasksPanel, study: MaskRegions.Study, layers: [MaskLayer]) {
        host = panel
        self.study = study
        self.layers = layers
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: study.muscleProfile == nil ? 945 : 1150,
                                                height: study.muscleProfile == nil ? 555 : 650),
                             styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        super.init(window: window)
        if study != .liver, let pixels = panel.viewer?.pixList(layers[0].key.phase) {
            sourcePixels = pixels
            NotificationCenter.default.addObserver(self, selector: #selector(volumeChanged(_:)),
                                                   name: .OsirixUpdateVolumeData, object: pixels)
        }
        if let profile = study.muscleProfile {
            muscle = MuscleSliceReview(profile: profile, panel: panel, layers: layers)
            muscle?.validatedStore = { [weak self] in self?.masks }
            muscle?.refresh = { [weak self] in self?.refresh() }
        }
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = true
        window.delegate = self
        window.title = title + " · " + layers[0].name
        setup(window.contentView!)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    private var headers: [String] {
        [NSLocalizedString("Region", comment: ""), "mL", NSLocalizedString("Share of union (%)", comment: "Mask volumes")]
            + (study == .lung ? ["< −950 HU (%)"] : [])
            + (study == .muscles(.abdomen) ? ["L3 cm²", "L3 HU"] : [])
    }

    private func setup(_ content: NSView) {
        for (i, title) in headers.enumerated() {
            let column = NSTableColumn(identifier: .init(String(i)))
            column.title = title
            let sizes: [CGFloat] = muscle != nil ? [170, 70, 114, 75, 75] :
                (study == .lung ? [105, 73, 132, 121] : [170, 90, 160])
            column.width = sizes[i]
            table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        table.usesAlternatingRowBackgroundColors = true
        table.target = self
        table.doubleAction = #selector(locate)
        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        let body = NSStackView(views: [scroll, preview])
        body.alignment = .centerY
        if let muscle {
            body.insertArrangedSubview(muscle.picture, at: 1)
            muscle.picture.heightAnchor.constraint(equalTo: scroll.heightAnchor).isActive = true
            muscle.picture.widthAnchor.constraint(equalTo: preview.widthAnchor).isActive = true
        }
        visible.target = self
        visible.action = #selector(changePresentation)
        opacity.target = self
        opacity.action = #selector(changePresentation)
        opacity.isContinuous = false
        opacity.setAccessibilityLabel(NSLocalizedString("Surface opacity", comment: ""))
        smooth.target = self
        smooth.action = #selector(rebuild)
        let actions = NSStackView(views: [visible, opacity, smooth])
        for (label, action) in [(NSLocalizedString("Copy", comment: ""), #selector(copyValues)),
                                ("PNG…", #selector(savePNG)), ("PDF…", #selector(savePDF)),
                                ("DICOM SEG…", #selector(saveSEG))] {
            let button = NSButton(title: label, target: self, action: action)
            controls.append(button)
            actions.addArrangedSubview(button)
        }
        if study == .lung {
            let compare = NSButton(title: NSLocalizedString("Compare JSON…", comment: "Masks"),
                                   target: self, action: #selector(compareResults))
            controls.append(compare)
            actions.addArrangedSubview(compare)
        }
        let notes = NSScrollView()
        notes.hasVerticalScroller = true
        notes.drawsBackground = false
        message.isEditable = false
        message.drawsBackground = false
        message.font = .systemFont(ofSize: NSFont.systemFontSize)
        message.autoresizingMask = .width
        message.textContainer?.widthTracksTextView = true
        notes.documentView = message
        let stack = NSStackView(views: [body, actions, notes])
        if let muscle {
            stack.insertArrangedSubview(muscle.actions, at: 1)
            stack.insertArrangedSubview(muscle.choices, at: 2)
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        content.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            body.widthAnchor.constraint(equalTo: stack.widthAnchor),
            notes.widthAnchor.constraint(equalTo: stack.widthAnchor),
            notes.heightAnchor.constraint(equalToConstant: 90),
            scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: study == .muscles(.abdomen) ? 610 : 420),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 305),
            preview.widthAnchor.constraint(greaterThanOrEqualToConstant: muscle == nil ? 335 : 240),
            preview.heightAnchor.constraint(equalTo: scroll.heightAnchor),
            opacity.widthAnchor.constraint(equalToConstant: 95)
        ])
        message.string = NSLocalizedString("Analyzing mask…", comment: "")
        updateSelection()
    }

    private var masks: ViewerMaskLayers? {
        guard let viewer = host?.viewer, let masks = ViewerMaskLayers.existing(for: viewer),
              Int(viewer.curMovieIndex()) == layers[0].key.phase else { return nil }
        if study != .liver {
            guard let sourcePixels, viewer.pixList(layers[0].key.phase) === sourcePixels else { return nil }
        }
        for snapshot in layers {
            guard let layer = masks.hostLayer(snapshot.id), layer.voxelRevision == snapshot.voxelRevision,
                  layer.labels.map(study.slot) == snapshot.labels.map(study.slot) else { return nil }
        }
        return masks
    }

    private func start() {
        guard let masks, layers.allSatisfy({ masks.navigationImages(layer: $0) != nil }) else { message.string = unavailable; return }
        job = Task { [weak self] in
            guard let self else { return }
            let intensities = self.study == .lung ? await self.calibratedHU() : nil
            guard !Task.isCancelled, self.masks != nil else { return }
            self.measure(intensities)
        }
    }

    private func calibratedHU() async -> [Data]? {
        let layer = layers[0]
        let area = layer.volume.columns * layer.volume.rows
        guard area <= 134_217_728 / layer.volume.slices else { return nil }
        var planes = [Data]()
        var images = [DCMPix]()
        for z in 0..<layer.volume.slices {
            if z % 8 == 0 {
                await Task.yield()
                // The stack may have been turned, or replaced, meanwhile.
                images = masks?.navigationImages(layer: layer)?.images ?? []
            }
            guard !Task.isCancelled, images.indices.contains(z),
                  let samples = ViewerMaskLayers.samples(of: images[z], layer: layer, calibrated: true) else { return nil }
            planes.append(Data(buffer: samples.pixels))
        }
        return planes
    }

    private func measure(_ intensities: [Data]?) {
        let work = Task.detached(priority: .userInitiated) { [layers, study, surfaces] in
            let model = try MaskRegions(study, layers: layers, calibratedHU: intensities)
            // An intensity edit leaves the mesh and its presentation unchanged.
            return (model, try surfaces.isEmpty ? RegionSurface.build(model, layers: layers) : surfaces)
        }
        job = Task { [weak self] in
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled else { return }
            guard self.masks != nil else { self.close(); return }
            guard let (model, surfaces) = try? result.get() else {
                self.message.string = self.unavailable
                return
            }
            self.review = model
            if !self.surfaces.isEmpty { self.refresh(); return }
            self.muscle?.move(to: self.masks?.shownSlice(of: self.layers[0]) ?? 0)
            self.surfaces = surfaces
            self.refresh()
            self.rebuild()
            self.preview.surfaceScene.resetCamera()
            self.preview.needsDisplay = true
            if let slot = surfaces.first?.slot {
                self.table.selectRowIndexes(IndexSet(integer: slot - 1), byExtendingSelection: false)
            }
        }
    }

    static func sourceChanged() {
        guard let current else { return }
        guard current.masks != nil else { current.close(); return }
        current.refresh()
    }

    // Source pixels can change in place without changing the mask revision,
    // slice geometry or SOP identifier. Withdraw the old result before yielding.
    @objc nonisolated private func volumeChanged(_ note: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { pixelsChanged() }
        } else {
            DispatchQueue.main.async { [weak self] in self?.pixelsChanged() }
        }
    }

    private func pixelsChanged() {
        guard Self.current === self else { return }
        guard masks != nil else { close(); return }
        pixelRevision += 1
        if let muscle {
            muscle.pixelsChanged()
            return
        }
        job?.cancel()
        review = nil
        rows.removeAll()
        table.reloadData()
        updateSelection()
        message.string = NSLocalizedString("Analyzing mask…", comment: "")
        start()
    }

    private var unavailable: String {
        NSLocalizedString("Cannot measure this mask. Check the source grid and segmentation.", comment: "")
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: .OsirixUpdateVolumeData, object: nil)
        job?.cancel()
        muscle?.invalidate()
        for actor in actors.values { preview.surfaceScene.removeActor(actor) }
        actors.removeAll()
        Self.current = nil
    }

    private func members(_ slot: Int) -> [MaskRegions.Source] {
        review?.sources.filter { $0.slot == slot } ?? []
    }

    private var selection: Int? {
        let row = table.selectedRow
        guard study.parts.indices.contains(row), review?.measures[row + 1]?.voxels ?? 0 > 0 else { return nil }
        return row + 1
    }

    private func label(_ slot: Int) -> MaskLabel? {
        guard let source = members(slot).first else { return nil }
        return masks?.hostLayer(source.layer)?.labels.first { $0.value == source.label.value }
    }

    private func refresh() {
        guard let review else { return }
        if let profile = study.muscleProfile, let muscle {
            (rows, message.string) = muscle.table(review, profile: profile, format: number)
        } else {
            refreshOrgans(review)
        }
        table.reloadData()
        for (slot, actor) in actors {
            guard let label = label(slot) else { continue }
            actor.setColor(red: label.red, green: label.green, blue: label.blue)
            actor.opacity = label.opacity ?? 1
            actor.visible = label.isVisible
        }
        preview.needsDisplay = true
        updateSelection()
    }

    private func refreshOrgans(_ review: MaskRegions) {
        rows = study.parts.enumerated().map { i, name in
            let part = review.measures[i + 1]
            let share = review.union.volumeML > 0 ? part.map { 100 * $0.volumeML / review.union.volumeML } : nil
            if study == .lung {
                if i == 7 { return [name, number(review.union.volumeML), "—", number(review.union.lowAttenuationPercent)] }
                return [name, number(part?.volumeML), number(share), number(part?.lowAttenuationPercent)]
            }
            return [name, number(part?.volumeML), number(share)]
        }
        if study == .liver {
            rows += [
                [NSLocalizedString("Segment union", comment: ""), number(review.union.volumeML), "—"],
                [NSLocalizedString("Overlap", comment: ""), number(review.overlap.volumeML), "—"],
                [NSLocalizedString("Whole liver", comment: ""), number(review.measures[0]?.volumeML), "—"],
                [NSLocalizedString("Unassigned", comment: ""), number(review.unassigned?.volumeML), "—"],
                [NSLocalizedString("Outside liver", comment: ""), number(review.outside?.volumeML), "—"]
            ]
            message.string = NSLocalizedString("Mask volumes use physical voxel size. Shares include overlaps. — means unavailable. Double-click to locate.", comment: "Masks")
        } else {
            rows.append([NSLocalizedString("Overlap", comment: ""), number(review.overlap.volumeML), "—", "—"])
            var notes = [NSLocalizedString("L/R = left/right. U/M/L = upper/middle/lower. Volume uses physical voxel size. Density is the percentage of mask voxels below −950 HU.", comment: "Masks")]
            if (1...5).contains(where: { (review.measures[$0]?.voxels ?? 0) == 0 }) {
                notes.append(NSLocalizedString("Lobar masks are missing or incomplete. Totals cover available regions only.", comment: "Masks"))
            }
            if review.union.lowAttenuationPercent == nil {
                notes.append(NSLocalizedString("Density unavailable. Check the mask and calibrated HU values.", comment: "Masks"))
            }
            if let imported {
                notes.append(NSLocalizedString("External comparison. Series alignment is unverified.", comment: "Masks"))
                notes.append(imported.percentages.map { $0.region + " " + number($0.value) + "%" }.joined(separator: " · "))
                notes.append(contentsOf: imported.messages)
            }
            message.string = notes.joined(separator: "\n")
        }
    }

    private func number(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(0...4)))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard rows.indices.contains(row), let id = tableColumn?.identifier.rawValue, let i = Int(id) else { return nil }
        return rows[row][i]
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateSelection() }

    private func updateSelection() {
        let selected = selection.flatMap(label)
        visible.isEnabled = selected != nil
        opacity.isEnabled = selected != nil
        visible.state = selected?.isVisible == true ? .on : .off
        opacity.doubleValue = selected?.opacity ?? 1
        smooth.isEnabled = review != nil && !surfaces.isEmpty
        muscle?.select(slot: selected?.isVisible == true ? selection : nil)
        for button in controls { button.isEnabled = review != nil && muscle?.pending != true }
    }

    @objc private func locate() {
        guard muscle?.pending != true, let selection, let entry = members(selection).first,
              let layer = masks?.hostLayer(entry.layer) else { return }
        let work = Task.detached(priority: .userInitiated) {
            try MaskLabelNavigation(layer: layer).target(label: entry.label.value, layer: layer)
        }
        Task { [weak self] in
            guard let point = try? await work.value, let self, selection == self.selection, self.masks != nil else { return }
            if self.host?.locate(layer: layer, column: point.column, row: point.row, slice: point.slice) == true {
                self.muscle?.move(to: point.slice)
            }
        }
    }

    @objc private func changePresentation() {
        guard let masks, let selection else { return }
        let show = visible.state == .on, alpha = opacity.doubleValue
        do {
            for source in members(selection) {
                guard let layer = masks.hostLayer(source.layer),
                      var label = layer.labels.first(where: { $0.value == source.label.value }) else { return }
                label.isVisible = show
                label.opacity = alpha == 1 ? nil : alpha
                try masks.update(source.layer, labels: [label])
            }
        } catch { message.string = error.localizedDescription }
    }

    @objc private func rebuild() {
        guard masks != nil else { return }
        do {
            var replacements = [Int: IsiXVTKActor]()
            for surface in surfaces {
                let positions = smooth.state == .on ? surface.smooth : surface.vertices
                replacements[surface.slot] = try IsiXVTKActor.mesh(vertices: positions, triangles: surface.triangles)
            }
            for actor in actors.values { preview.surfaceScene.removeActor(actor) }
            actors = replacements
            for actor in actors.values { preview.surfaceScene.addActor(actor) }
            refresh()
        } catch { message.string = error.localizedDescription }
    }

    @objc private func saveSEG() {
        guard let host, let id = layers.first?.id, masks != nil else { return }
        host.saveRegionLayer(id)
    }

    private func textRows() -> [[String]] {
        let names = rows.enumerated().map { i, row -> [String] in
            guard let label = label(i + 1) else { return row + ["—"] }
            var output = row
            if i == table.selectedRow { output[0] = "▶ " + output[0] }
            return output + [label.isVisible ? number((label.opacity ?? 1) * 100) : "—"]
        }
        return [headers + [NSLocalizedString("Opacity", comment: "") + " (%)"]] + names
    }

    @objc private func copyValues() {
        guard review != nil, masks != nil, muscle?.pending != true else { return }
        var text = textRows().map { $0.joined(separator: "\t") }.joined(separator: "\n")
        if muscle != nil { text += "\n" + message.string }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func savePNG() { export(.png) }
    @objc private func savePDF() { export(.pdf) }

    @objc private func compareResults() {
        guard let window else { return }
        let open = NSOpenPanel()
        open.allowedContentTypes = [.json]
        open.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let url = open.url, let self, self.masks != nil else { return }
            do {
                guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 2_000_000 else {
                    throw CocoaError(.fileReadTooLarge)
                }
                self.imported = try LungDensityReport(Data(contentsOf: url))
                self.refresh()
            } catch { self.presentError(error) }
        }
    }

    private func export(_ type: UTType) {
        guard let window, review != nil, masks != nil, muscle?.pending != true else { return }
        let revision = pixelRevision
        let save = NSSavePanel()
        save.allowedContentTypes = [type]
        save.nameFieldStringValue = title
        save.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let self, let file = save.url, Self.current === self,
                  self.pixelRevision == revision, self.review != nil, self.masks != nil,
                  self.muscle?.pending != true else { return }
            do {
                let document = try self.document()
                let data: Data?
                if type == .pdf { data = document.dataWithPDF(inside: document.bounds) }
                else {
                    let rep = document.bitmapImageRepForCachingDisplay(in: document.bounds)
                    if let rep { document.cacheDisplay(in: document.bounds, to: rep) }
                    data = rep?.representation(using: .png, properties: [:])
                }
                guard let data, !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: file, options: .atomic)
            } catch { self.presentError(error) }
        }
    }

    private func document() throws -> NSView {
        preview.displayIfNeeded()
        let footer = RegionReportText.attributed(message.string, size: 14)
        let required = footer.boundingRect(with: NSSize(width: 1080, height: CGFloat.greatestFiniteMagnitude),
                                           options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        // Keep every acquisition warning. Reject an excessive page before allocating the bitmap.
        guard required.isFinite, required < 8192 else { throw CocoaError(.fileReadTooLarge) }
        let extra = max(0, Int(required.rounded(.up)) - 84)
        let taller = muscle == nil ? 0 : max(0, 34 * rows.count - 470)
        let report = NSView(frame: NSRect(x: 0, y: 0, width: 1120, height: 720 + extra + taller))
        let background = NSBox(frame: report.bounds)
        background.boxType = .custom
        background.fillColor = .white
        background.borderWidth = 0
        report.addSubview(background)
        func text(_ value: String, _ x: Int, _ y: Int, _ width: Int, height: Int = 28, size: CGFloat = 14) {
            let label = RegionReportText(frame: NSRect(x: x, y: y + extra, width: width, height: height))
            label.content = RegionReportText.attributed(value, size: size)
            report.addSubview(label)
        }
        text(title, 20, 666 + taller, 1050, height: 36, size: 22)
        let shift = muscle == nil ? 0 : 35
        let image = NSImageView(frame: NSRect(x: 610 + shift, y: 125 + extra + taller, width: 490 - shift, height: 525))
        image.imageScaling = .scaleProportionallyUpOrDown
        image.image = preview.nsimage(false)
        report.addSubview(image)
        if let muscle, muscle.result != nil, let slice = muscle.picture.snapshot {
            let plane = NSImageView(frame: NSRect(x: 645, y: 115 + extra, width: 455, height: taller))
            plane.imageScaling = .scaleProportionallyUpOrDown
            plane.image = slice
            report.addSubview(plane)
        }
        for (row, values) in textRows().enumerated() {
            let y = 610 + taller - 34 * row
            for (i, value) in values.enumerated() {
                let column = study == .muscles(.abdomen) ? [42, 237, 313, 417, 489, 561, 644] :
                    (study == .lung ? [42, 134, 220, 350, 485, 605] : [42, 202, 310, 480, 605])
                text(value, column[i], y, column[i + 1] - column[i],
                     height: 34, size: 13)
            }
            if row > 0, let label = label(row) {
                let box = NSBox(frame: NSRect(x: 18, y: y + extra + 14, width: 16, height: 16))
                box.boxType = .custom
                box.fillColor = NSColor(deviceRed: label.red, green: label.green, blue: label.blue, alpha: 1)
                report.addSubview(box)
            }
        }
        text(message.string, 18, 8 - extra, 1080, height: 92 + extra)
        return report
    }
}

/// Draw each label once, so selecting PDF text yields the same numbers as the table.
private final class RegionReportText: NSView {
    var content = NSAttributedString(string: "")

    static func attributed(_ value: String, size: CGFloat) -> NSAttributedString {
        NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: size),
                                                        .foregroundColor: NSColor.black])
    }

    override func draw(_ dirtyRect: NSRect) {
        content.draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}
