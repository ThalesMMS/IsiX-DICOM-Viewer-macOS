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
import IsiXImaging
import IsiXPluginKit
import IsiXVolumeRendering
import ObjectiveC
import simd

extension VRView {
    private static let measurementKey = IdentityToken()

    private var measurementPanel: VolumeMeasurementPanel? {
        get { objc_getAssociatedObject(self, Self.measurementKey.key) as? VolumeMeasurementPanel }
        set { objc_setAssociatedObject(self, Self.measurementKey.key, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    var measurementBody: Data? { measurementPanel?.bodyForCurrentVolume }

    @objc func showVolumeMeasurement(_ sender: Any?) {
        if measurementPanel == nil { measurementPanel = VolumeMeasurementPanel(view: self) }
        measurementPanel?.show()
    }

    fileprivate func endVolumeMeasurement() {
        measurementPanel = nil
        if horosCanDrawFrame { measurementBodyChanged() }
    }
}

/// The current stack's samples and placement. A calculation runs against
/// its own immutable copy because the viewer can edit the float buffer.
@MainActor private final class VolumeMeasurementSource {
    let phase: Int
    let series: String
    let grid: VisibleVolume
    let samples: Data
    let delta, initial: Float
    let images: [DCMPix]
    private weak var volume: NSData?
    private weak var owner: ViewerController?

    init?(_ view: VRView) {
        guard view.horosCanDrawFrame, !view.isRGB(), view.renderingMode == 0,
              let controller = view.controller(), controller.horosViewerShowsSeries(),
              let viewer = controller.viewer(), !viewer.windowWillClose(),
              let uid = viewer.currentImage()?.series?.seriesDICOMUID, !uid.isEmpty,
              let data = controller.horosVolumeData() as? NSData,
              let stack = controller.horosVolumePixList() as? [DCMPix],
              stack.count > 1, let first = stack.first else { return nil }
        let phase = Int(controller.curMovieIndex())
        guard viewer.pixList(phase) === controller.curPixList(),
              stack.allSatisfy({ !$0.isRGB && !$0.notAbleToLoadImage && $0.missingPixelsReason == nil &&
                                $0.pwidth == first.pwidth && $0.pheight == first.pheight }) else { return nil }
        let hu = Self.isHounsfield(stack)
        guard let grid = VisibleVolume(columns: first.pwidth, rows: first.pheight, slices: stack.count,
                                       calibration: Self.calibration(stack), hounsfield: hu),
              data.length >= grid.count * MemoryLayout<Float>.stride else { return nil }
        self.grid = grid
        self.phase = phase
        self.images = stack
        series = uid
        owner = viewer
        volume = data
        let low = controller.minimumValue(), high = controller.maximumValue()
        initial = hu ? 200 : low * 0.5 + high * 0.5
        delta = hu ? 50 : max(0, high * 0.02 - low * 0.02)
        samples = Data(bytes: data.bytes, count: grid.count * MemoryLayout<Float>.stride)
    }

    private static func isHounsfield(_ stack: [DCMPix]) -> Bool {
        stack.allSatisfy {
            PixelValueUnit.isHounsfieldCT(rescaleType: $0.rescaleType, calculated: $0.calculatedUnit, modality: $0.modalityString) && $0.slope.isFinite && $0.slope != 0 && $0.offset.isFinite
        }
    }

    /// Without a regular stack, counts remain useful but spacing defaults,
    /// slice thickness and projected screen dimensions cannot establish mL.
    private static func calibration(_ stack: [DCMPix]) -> VisibleVolume.Calibration? {
        guard let first = stack.first, let last = stack.last, stack.count > 1,
              first.pixelSpacingX > 0, first.pixelSpacingY > 0 else { return nil }
        func position(_ image: DCMPix) -> SIMD3<Double> { [image.originX, image.originY, image.originZ] }
        func axes(_ image: DCMPix) -> [Double] {
            var values = [Double](repeating: 0, count: 9)
            image.orientationDouble(&values)
            return values
        }
        let directions = axes(first)
        let x = SIMD3<Double>(directions[0...2]), y = SIMD3<Double>(directions[3...5])
        guard abs(length(x) - 1) < 0.0001, abs(length(y) - 1) < 0.0001, abs(dot(x, y)) < 0.0001 else { return nil }
        let start = position(first)
        let step = (position(last) - start) / Double(stack.count - 1)
        let tolerance = min(0.05, length(step) * 0.02)
        for (i, image) in stack.enumerated() {
            guard image.isOriginDefined, image.frameofReferenceUID == first.frameofReferenceUID,
                  abs(image.pixelSpacingX - first.pixelSpacingX) < 0.0001,
                  abs(image.pixelSpacingY - first.pixelSpacingY) < 0.0001,
                  zip(directions, axes(image)).allSatisfy({ abs($0 - $1) < 0.0001 }),
                  distance(position(image), start + step * Double(i)) < tolerance else { return nil }
        }
        return .init(column: normalize(x) * first.pixelSpacingX, row: normalize(y) * first.pixelSpacingY, step: step,
                     origin: start, frameOfReference: first.frameofReferenceUID)
    }

    func belongs(to view: VRView) -> Bool {
        guard view.horosCanDrawFrame, let controller = view.controller(), Int(controller.curMovieIndex()) == phase,
              let volume, controller.horosVolumeData() === volume, let owner, controller.viewer() === owner,
              !owner.windowWillClose(), owner.currentImage()?.series?.seriesDICOMUID == series,
              let list = controller.curPixList(), owner.pixList(phase) === list,
              list.count == grid.slices, list.firstObject as? DCMPix === images.first,
              list.lastObject as? DCMPix === images.last else { return false }
        return true
    }

    // A manual correction can change the same images in place without
    // replacing the volume bytes. Never attach a selection to a new grid.
    var calibrationIsCurrent: Bool {
        Self.isHounsfield(images) == grid.hounsfield &&
            (grid.calibration == nil || Self.calibration(images) == grid.calibration)
    }

    func viewer(for view: VRView) -> ViewerController? {
        guard belongs(to: view), let current = owner?.pixList(phase) as? [DCMPix],
              current.elementsEqual(images, by: { $0 === $1 }), calibrationIsCurrent,
              samples.withUnsafeBytes({ bytes in
                  guard let volume, volume.length >= bytes.count, let base = bytes.baseAddress else { return false }
                  return memcmp(base, volume.bytes, bytes.count) == 0
              }) else { return nil }
        return owner
    }

    func clippingPlanes(in view: VRView) throws -> [Float] {
        let scene = view.horosVTKScene(fused: false)
        var sampling = IsiXVTKVolumeSampling()
        try scene.readSampling(&sampling)
        var planes = try VRView.cuttingPlanes(scene, sampling: sampling, width: grid.columns,
                                              height: grid.rows, depth: grid.slices).get()
        if view.clipRangeActivated {
            guard let placement = view.mprVoxelToWorldTransform() as? [NSNumber] else {
                throw VisibleVolume.Failure.invalidInput
            }
            let camera = try view.horosVolumeCameraSnapshot()
            planes += try VisibleVolume.slabPlanes(camera: camera.camera, near: camera.near, far: camera.far,
                                                    voxelToWorld: placement.map(\.doubleValue))
        }
        return planes
    }
}

/// Controls for the existing VR window. The preview of the body is local
/// to this window. Only an explicit request adds a mask to the 2D viewer.
@MainActor private final class VolumeMeasurementPanel: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    private weak var view: VRView?
    private let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow],
                                backing: .buffered, defer: false)
    private let threshold = NSTextField()
    private let unit = NSTextField(labelWithString: "")
    private let value = NSTextField(labelWithString: "")
    private let sensitivity = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let table = NSButton(checkboxWithTitle: NSLocalizedString("Remove CT table and exterior", comment: ""),
                                 target: nil, action: nil)
    private let make = NSButton(title: NSLocalizedString("Create mask", comment: ""), target: nil, action: nil)
    private let undo = NSButton(title: NSLocalizedString("Undo mask", comment: ""), target: nil, action: nil)
    private var source: VolumeMeasurementSource?
    private var selection: VisibleVolume.Measurement?
    private var generated: [IsiXMaskLayerID] = []
    private var monitor: Timer?
    private var work: Task<Void, Never>?
    private var body: Data?
    private var revision = 0
    private var request: Request?

    private struct Request: Equatable, Sendable {
        let threshold: Float
        let planes: [Float]
        let labels: Data?
        let removeTable: Bool
    }

    var bodyForCurrentVolume: Data? {
        guard let body, let view, view.renderingMode == 0, source?.belongs(to: view) == true else { return nil }
        return body
    }

    init(view: VRView) {
        self.view = view
        super.init()
        panel.title = NSLocalizedString("Volume within crop", comment: "")
        panel.identifier = .init("VRVolumeMeasurement")
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        let label = NSLocalizedString("Threshold", comment: "")
        threshold.setAccessibilityLabel(label)
        threshold.identifier = .init("VRThreshold")
        threshold.delegate = self
        threshold.widthAnchor.constraint(equalToConstant: 100).isActive = true
        value.identifier = .init("VRMeasuredVolume")
        value.font = .monospacedDigitSystemFont(ofSize: 17, weight: .medium)
        sensitivity.identifier = .init("VRSensitivity")
        sensitivity.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        table.target = self
        table.action = #selector(toggleBody)
        make.target = self
        make.action = #selector(addLayer)
        undo.target = self
        undo.action = #selector(undoLayer)
        make.isEnabled = false
        undo.isEnabled = false
        let hint = NSTextField(wrappingLabelWithString: NSLocalizedString(
            "Counts voxel centres inside the crop and cutting planes. Review the selection before creating a mask.", comment: ""))
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [
            NSStackView(views: [NSTextField(labelWithString: label), threshold, unit]), table,
            value, sensitivity, hint, message, NSStackView(views: [make, undo])
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = .init(top: 16, left: 16, bottom: 16, right: 16)
        hint.widthAnchor.constraint(equalToConstant: 370).isActive = true
        message.widthAnchor.constraint(equalToConstant: 370).isActive = true
        stack.setFrameSize(stack.fittingSize)
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize)
        panel.center()
    }

    func show() {
        guard let view, let parent = view.window else { return }
        if monitor == nil {
            NotificationCenter.default.addObserver(self, selector: #selector(parentClosed),
                                                   name: NSWindow.willCloseNotification, object: parent)
            NotificationCenter.default.addObserver(self, selector: #selector(sourceChanged(_:)),
                                                   name: .OsirixUpdateVolumeData, object: nil)
            parent.addChildWindow(panel, ordered: .above)
            monitor = Timer.scheduledTimer(timeInterval: 0.35, target: self, selector: #selector(refresh),
                                           userInfo: nil, repeats: true)
            loadSource()
        }
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func parentClosed() { panel.close() }

    @objc private func sourceChanged(_ note: Notification) {
        guard let view, view.horosCanDrawFrame, let list = view.controller()?.curPixList(),
              (note.object as AnyObject?) === list else { return }
        discardSource()
    }

    private func discardSource() {
        invalidate()
        source = nil
        clearBody()
        table.isEnabled = false
        threshold.isEnabled = false
        undo.isEnabled = false
        message.stringValue = NSLocalizedString("Volume changed. Reopen the measurement.", comment: "")
        fit()
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        monitor?.invalidate()
        monitor = nil
        invalidate()
        source = nil
        panel.parent?.removeChildWindow(panel)
        view?.endVolumeMeasurement()
    }

    private func fit() {
        if let stack = panel.contentView { panel.setContentSize(stack.fittingSize) }
    }

    private func loadSource() {
        guard let view else { return }
        source = VolumeMeasurementSource(view)
        guard let source else {
            table.isEnabled = false
            threshold.isEnabled = false
            message.stringValue = NSLocalizedString("Open a grayscale volume with its original viewer.", comment: "")
            fit()
            return
        }
        table.isEnabled = source.grid.hounsfield && source.grid.calibration != nil
        unit.stringValue = source.grid.hounsfield ? "HU" : NSLocalizedString("Signal", comment: "")
        threshold.stringValue = format(source.initial)
        refresh()
    }

    private func clearBody() {
        table.state = .off
        if body != nil {
            body = nil
            view?.measurementBodyChanged()
        }
    }

    @objc private func toggleBody() {
        if table.state == .off { clearBody() }
        refresh()
    }

    func controlTextDidChange(_ notification: Notification) { refresh() }

    private func format(_ value: Float) -> String {
        VisibleVolume.thresholdText(value, locale: .current)
    }

    private func readRequest() -> Request? {
        guard let view, let source, source.belongs(to: view), view.renderingMode == 0,
              let planes = try? source.clippingPlanes(in: view),
              let threshold = VisibleVolume.threshold(threshold.stringValue, locale: .current) else { return nil }
        return Request(threshold: threshold, planes: planes, labels: view.measurementLabels, removeTable: table.state == .on)
    }

    private func invalidate() {
        revision &+= 1
        work?.cancel()
        work = nil
        request = nil
        selection = nil
        make.isEnabled = false
        value.stringValue = ""
        sensitivity.stringValue = ""
    }

    @objc private func refresh() {
        guard let source else { return }
        guard let view, source.belongs(to: view), view.renderingMode == 0 else {
            panel.close()
            return
        }
        guard source.calibrationIsCurrent else {
            discardSource()
            return
        }
        guard let next = readRequest() else {
            invalidate()
            message.stringValue = NSLocalizedString("Check the threshold and crop.", comment: "")
            fit()
            return
        }
        guard request != next else { return }
        invalidate()
        request = next
        message.stringValue = NSLocalizedString("Measuring…", comment: "")
        fit()
        let grid = source.grid, samples = source.samples, delta = source.delta, previous = body
        let ticket = revision
        work = Task { [weak self] in
            let task = Task.detached(priority: .userInitiated) {
                let body = next.removeTable ? try (previous ?? grid.bodySelection(samples: samples)) : nil
                let result = try grid.measure(samples: samples, threshold: next.threshold, delta: delta,
                                              clippingPlanes: next.planes, labels: next.labels, body: body)
                return (body, result)
            }
            let outcome = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
            guard let self, !Task.isCancelled, ticket == self.revision else { return }
            self.work = nil
            guard self.readRequest() == next else {
                self.request = nil
                self.refresh()
                return
            }
            switch outcome {
            case .success(let (body, result)):
                if body != nil && self.body == nil {
                    self.body = body
                    self.view?.measurementBodyChanged()
                }
                self.present(result, request: next)
            case .failure:
                // Keep the failed request selected. Unchecking the table
                // must start a fresh count, even at the same threshold.
                self.message.stringValue = NSLocalizedString("Cannot measure this selection. Check the volume and table setting.", comment: "")
                self.fit()
            }
        }
    }

    private func present(_ result: VisibleVolume.Measurement, request: Request) {
        guard let source else { return }
        selection = result
        make.isEnabled = result.count > 0 && source.grid.calibration != nil
        func describe(_ count: Int) -> String {
            guard let scale = source.grid.calibration else { return String(count) }
            return (Double(count) * scale.millilitres).formatted(.number.precision(.fractionLength(3))) + " mL"
        }
        value.stringValue = String(format: NSLocalizedString("%ld voxels", comment: ""), result.count)
        if result.millilitres != nil { value.stringValue += " · " + describe(result.count) }
        sensitivity.stringValue = format(request.threshold - source.delta) + " → " + describe(result.atLowerThreshold)
            + "     " + format(request.threshold + source.delta) + " → " + describe(result.atHigherThreshold)
        message.stringValue = source.grid.calibration == nil
            ? NSLocalizedString("Unreliable spacing. Only voxel counts are available.", comment: "")
            : ""
        fit()
    }

    @objc private func addLayer() {
        guard let view, let source, let result = selection, result.count > 0, source.grid.calibration != nil,
              let request, readRequest() == request else {
            refresh()
            return
        }
        guard let viewer = source.viewer(for: view) else {
            discardSource()
            return
        }
        let grid = source.grid
        do {
            let volume = try IsiXLabelVolume(columns: grid.columns, rows: grid.rows, slices: grid.slices,
                                             storage: .uint8(result.mask))
            let name = panel.title + " ≥ " + format(request.threshold) + " " + unit.stringValue
            let label = IsiXMaskLabel(value: 1, name: name, color: .init(red: 0.1, green: 0.85, blue: 0.7))
            let draft = IsiXMaskLayerDraft(name: name, labels: [label], volume: volume, phase: source.phase)
            let layer = try ViewerMaskLayers.of(viewer).add(draft)
            generated.append(layer.id)
            undo.isEnabled = true
            message.stringValue = NSLocalizedString("Mask added to the source viewer.", comment: "")
        } catch {
            message.stringValue = error.localizedDescription
        }
        fit()
    }

    @objc private func undoLayer() {
        guard let view, let source, let viewer = source.viewer(for: view) else {
            discardSource()
            return
        }
        guard let layers = ViewerMaskLayers.existing(for: viewer) else { return }
        while let id = generated.popLast() {
            if layers.hostLayer(id.rawValue) != nil {
                do {
                    try layers.remove(id)
                    message.stringValue = ""
                } catch {
                    generated.append(id)
                    message.stringValue = error.localizedDescription
                }
                break
            }
        }
        undo.isEnabled = !generated.isEmpty
        fit()
    }
}
