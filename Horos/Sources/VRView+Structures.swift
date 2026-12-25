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
import IsiXVolumeRendering
import simd

/// One 3D window's presentation. Label identities, never names or palette
/// indices alone, keep corrections attached to the right series and phase.
@MainActor final class VRStructureDisplay {
    private var styles: [UUID: [Int: VolumeStructureStyle]] = [:]
    private var styleRevision = UUID()
    private(set) var selection: VolumeVisibility?
    private(set) var labelSelection: Data?
    private var selectionKey: Key?
    private var bodyRevision = 0

    private struct Filter: Equatable {
        let voxels: String
        let hidden: Set<Int>
        let isolated: Set<Int>?
    }

    private struct Key: Equatable {
        let image: ObjectIdentifier
        let size: SIMD3<Int>
        let placement: [Float]
        let layers: [Filter]
        let bodyRevision: Int
    }

    func bodyChanged() { bodyRevision &+= 1 }

    func style(layer: UUID, label: Int) -> VolumeStructureStyle {
        styles[layer]?[label] ?? VolumeStructureStyle()
    }

    func setStyle(_ style: VolumeStructureStyle, layer: UUID, label: Int) {
        styles[layer, default: [:]][label] = style == VolumeStructureStyle() ? nil : style
        if styles[layer]?.isEmpty == true { styles[layer] = nil }
        styleRevision = UUID()
    }

    private func styled(_ input: VolumeMaskLayer, id: UUID) -> VolumeMaskLayer {
        guard let corrections = styles[id] else { return input }
        var palette = input.palette
        for (label, style) in corrections { style.apply(to: &palette, label: label) }
        return (try? VolumeMaskLayer(labels: input.labels, bytesPerLabel: input.bytesPerLabel,
                                     width: input.width, height: input.height, depth: input.depth,
                                     voxelToWorld: input.voxelToWorld, palette: palette, voxelKey: input.voxelKey,
                                     paletteKey: input.paletteKey + "/" + styleRevision.uuidString)) ?? input
    }

    func prepare(_ inputs: [VolumeMaskLayer], store: ViewerMaskLayers?, in view: VRView) -> [VolumeMaskLayer] {
        let body = view.measurementBody
        guard !inputs.isEmpty || body != nil else {
            selectionKey = nil; labelSelection = nil; selection = nil
            return []
        }
        guard let controller = view.controller(), let images = controller.horosVolumePixList(),
              let first = images.firstObject as? DCMPix,
              let transform = view.mprVoxelToWorldTransform() as? [NSNumber], transform.count == 16 else {
            selectionKey = nil; labelSelection = nil; selection = nil
            return []
        }
        let columns = transform.map(\.floatValue)
        let image = simd_float4x4(columns: (SIMD4(columns[0..<4]), SIMD4(columns[4..<8]),
                                           SIMD4(columns[8..<12]), SIMD4(columns[12..<16])))
        let size = SIMD3(first.pwidth, first.pheight, images.count)
        var filters: [Filter] = []
        var accepted: [VolumeMaskLayer] = []
        var orders: [VolumeStructureSelection.Order] = []
        let source = first.imageObj()?.series
        let host = store?.hostLayers ?? []
        for input in inputs {
            guard let layer = host.first(where: { $0.voxelKey == input.voxelKey }),
                  // The window may show a phase the 2D viewer does not, of another series.
                  source == nil || source?.seriesDICOMUID == layer.key.seriesInstanceUID,
                  size == SIMD3(input.width, input.height, input.depth),
                  let order = VolumeStructureSelection.order(size: size, image: image, mask: input.voxelToWorld) else { continue }
            let hidden = Set(layer.labels.lazy.filter { !$0.isVisible }.map(\.value))
            let solo = store?.volumeIsolation == layer.id ? Set(layer.labels.lazy.filter(\.isVisible).map(\.value)) : nil
            filters.append(Filter(voxels: input.voxelKey, hidden: hidden, isolated: solo))
            accepted.append(styled(input, id: layer.id))
            orders.append(order)
        }
        let key = Key(image: ObjectIdentifier(first), size: size, placement: columns, layers: filters, bodyRevision: bodyRevision)
        if selectionKey != key {
            var result = VolumeStructureSelection(size: size)
            for (index, layer) in accepted.enumerated() {
                let filter = filters[index]
                result.intersect(labels: layer.labels, bytesPerLabel: layer.bytesPerLabel, order: orders[index],
                                 hidden: filter.hidden, isolated: filter.isolated)
            }
            labelSelection = result.bytes
            selection = result.includingBody(body).map(VolumeVisibility.init)
            selectionKey = key
        }
        return accepted
    }
}

extension VRView {
    /// Same membership as the render, without the separately measured table.
    var measurementLabels: Data? {
        guard horosCanDrawFrame, renderingMode == 0 else { return nil }
        _ = horosVolumeMaskLayers()
        return structures.labelSelection
    }

    /// The mask layers the 2D viewer shows at the phase of this window that its
    /// volume does not take, for lying elsewhere: neither drawn nor cut out of
    /// a measurement, which the Masks panel says.
    var structuresLeftOut: [MaskLayer] {
        guard horosCanDrawFrame, renderingMode == 0, let controller = controller(), let viewer = controller.viewer(),
              let store = ViewerMaskLayers.existing(for: viewer), let drawn = horosVolumeMaskLayers() else { return [] }
        return store.visibleLayers(phase: Int(controller.curMovieIndex())).filter { layer in
            !drawn.contains { $0.voxelKey == layer.voxelKey }
        }
    }

    func measurementBodyChanged() {
        structures.bodyChanged()
        cinematic?.invalidate()
        needsDisplay = true
    }

    @objc func showVolumeStructures(_ sender: Any?) {
        guard horosCanDrawFrame, let viewer = controller()?.viewer() else { return }
        ViewerMasksPanel.show(for: viewer, volume: self)
    }

    func selectStructure(with event: NSEvent) {
        guard event.type == .leftMouseUp, event.clickCount == 1, !horos_resizeFrame,
              horos_currentTool == .t3DRotate, renderingMode == 0,
              !horosHasBlendingVolume, horosStereoMode() == StereoMode.off.rawValue,
              !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control),
              bounds.width > 0, bounds.height > 0, let controller = controller(),
              controller.volumeView === self, controller.styleName != "noNib",
              let viewer = controller.viewer(), let store = ViewerMaskLayers.existing(for: viewer) else { return }
        let end = VRInteractionGeometry.backingPoint(event.locationInWindow, in: self)
        guard hypot(end.x - horos_mouseLocStart.x, end.y - horos_mouseLocStart.y) <= 3 else { return }
        let local = convert(event.locationInWindow, from: nil)
        let y = (local.y - bounds.minY) / bounds.height
        let point = SIMD2<Double>((local.x - bounds.minX) / bounds.width, isFlipped ? y : 1 - y)
        guard let hit = controller.horosVolumeMetalRenderer?.structureHit(at: point),
              horosVolumeMaskLayers()?.contains(where: { $0.voxelKey == hit.voxelKey }) == true,
              let layer = store.hostLayers.first(where: { $0.voxelKey == hit.voxelKey }),
              var label = layer.labels.first(where: { $0.value == hit.label }), label.isVisible else { return }
        do {
            if event.modifierFlags.contains(.option) {
                label.isVisible = false
                try store.update(layer.id, labels: [label])
            } else if event.modifierFlags.contains(.shift) {
                try store.isolateInVolume(layer: layer.id, labels: [label.value])
            }
            ViewerMasksPanel.show(for: viewer, volume: self, layerID: layer.id, label: label.value)
        } catch {
            NSApp.presentError(error)
        }
    }
}
