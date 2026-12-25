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
import IsiXROI
import IsiXSegmentation
import simd

/// The main menu and the viewer palette select the same drawing tool.
@MainActor enum ViewerStructureCommand {
    private static var brushTitle: String { NSLocalizedString("Auto Segment Brush", comment: "2D viewer tool") }

    static var brushIcon: NSImage? {
        NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: brushTitle)
    }

    static func canUseBrush(in viewer: ViewerController) -> Bool {
        guard viewer.modality() == "CT", (viewer.pixList()?.count ?? 0) > 1,
              let image = viewer.imageView()?.curDCM, !image.isRGB, image.isOriginDefined,
              CTStructureTrace.supported else { return false }
        var orientation = [Double](repeating: 0, count: 9)
        image.orientationDouble(&orientation)
        return abs(orientation[0]) > 0.999 && abs(orientation[4]) > 0.999 && abs(orientation[8]) > 0.999
    }

    private static func brushItem(target: ViewerController?) -> NSMenuItem {
        let item = NSMenuItem(title: brushTitle, action: #selector(ViewerController.setROITool(_:)), keyEquivalent: "")
        item.tag = Int(ToolMode.tStructureBrush.rawValue)
        item.target = target
        item.image = brushIcon
        item.toolTip = NSLocalizedString("Click or drag inside a structure on an axial CT. Release to segment it in 3D.", comment: "")
        return item
    }

    static func installBrush(in viewer: ViewerController) {
        guard let menu = viewer.horos_popupRoi?.menu, let brush = menu.item(withTag: Int(ToolMode.tPlain.rawValue)),
              menu.item(withTag: Int(ToolMode.tStructureBrush.rawValue)) == nil else { return }
        menu.insertItem(brushItem(target: viewer), at: menu.index(of: brush) + 1)
    }

    static func installMenuItem() {
        var owner: NSMenu?
        guard ViewerROIInterchange.findItem(NSApp.mainMenu, #selector(ViewerController.roiGetManager(_:)), &owner) != nil,
              let owner, !owner.items.contains(where: {
                  $0.action == #selector(ViewerController.setROITool(_:)) && $0.tag == Int(ToolMode.tStructureBrush.rawValue)
              }) else { return }
        owner.insertItem(brushItem(target: nil), at: 0)
        owner.insertItem(.separator(), at: 1)
    }
}

/// The viewer stays interactive throughout inference. Its temporary status
/// strip owns the task until cancellation, failure or a single undoable edit.
@MainActor final class ViewerStructureTrace: NSStackView {

    private weak var viewer: ViewerController?
    private let stroke: StructureBrushStroke
    private let images: [DCMPix]
    private let movie: Int
    private let seed: Int
    private let message = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let download = NSButton(title: "", target: nil, action: nil)
    private let stop = NSButton(title: NSLocalizedString("Cancel", comment: ""), target: nil, action: nil)
    private var pendingDownload: CTOrganModel.Scope?
    private var task: Task<Void, Never>?

    static func segment(_ stroke: StructureBrushStroke, in viewer: ViewerController) {
        // The model is given the slices beside the one traced on.
        viewer.putSlicesInSpatialOrder()
        guard let content = viewer.window?.contentView,
              let trace = ViewerStructureTrace(viewer: viewer, stroke: stroke) else { return }
        cancel(in: viewer.window)
        trace.start(in: content)
    }

    private init?(viewer: ViewerController, stroke: StructureBrushStroke) {
        let index = ViewerShownROIs(viewer).index
        guard let images = viewer.pixList() as? [DCMPix], images.indices.contains(index) else { return nil }
        self.viewer = viewer
        self.stroke = stroke
        self.images = images
        seed = index
        movie = Int(viewer.horos_curMovieIndex)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    private func start(in content: NSView) {
        orientation = .horizontal
        alignment = .centerY
        edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.83).cgColor
        layer?.cornerRadius = 8
        appearance = NSAppearance(named: .darkAqua)
        message.textColor = .white
        message.maximumNumberOfLines = 3
        message.preferredMaxLayoutWidth = 360
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        download.target = self
        download.action = #selector(installModel)
        stop.target = self
        stop.action = #selector(dismiss)
        stop.keyEquivalent = "\u{1b}"
        for view in [progress, message, download, stop] { addArrangedSubview(view) }
        translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(self)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: content.centerXAnchor),
            topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 10),
            widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -12)
        ])
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sourceClosed(_:)), name: NSWindow.willCloseNotification, object: content.window)
        center.addObserver(self, selector: #selector(sourceClosed(_:)), name: .OsirixViewerWillChange, object: viewer)
        calculate(install: nil)
    }

    @objc private func sourceClosed(_ notification: Notification) { dismiss() }

    @discardableResult
    static func cancel(in window: NSWindow?) -> Bool {
        guard let content = window?.contentView else { return false }
        if ViewerStructureBrush.cancel(in: content) { return true }
        for case let trace as ViewerStructureTrace in content.subviews {
            trace.dismiss()
            return true
        }
        return false
    }

    @objc private func dismiss() {
        task?.cancel()
        task = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: .OsirixViewerWillChange, object: nil)
        removeFromSuperview()
    }

    @objc private func installModel() {
        guard let pendingDownload else { return }
        calculate(install: pendingDownload)
    }

    private func checkSeries(at index: Int) throws {
        try Task.checkCancellation()
        guard let viewer, let window, viewer.window === window, Int(viewer.horos_curMovieIndex) == movie,
              let current = viewer.pixList(), current.count == images.count,
              current.object(at: index) as? DCMPix === images[index] else { throw CancellationError() }
    }

    private func load(_ scope: CTOrganModel.Scope, install: CTOrganModel.Scope?) async throws -> CTOrganModel {
        try Task.checkCancellation()
        let model: CTOrganModel
        do {
            if install == scope {
                message.stringValue = NSLocalizedString("Downloading and verifying the model…", comment: "")
                model = try await CTOrganModel.download(scope)
            } else {
                model = try await CTOrganModel.installed(scope)
            }
        } catch {
            try Task.checkCancellation()
            pendingDownload = scope
            download.title = scope == .extended
                ? NSLocalizedString("Download additional model (33 MB)", comment: "")
                : NSLocalizedString("Download model (62 MB)", comment: "")
            throw error
        }
        try Task.checkCancellation()
        message.stringValue = NSLocalizedString("Detecting the structure on this Mac…", comment: "")
        return model
    }

    private func calculate(install: CTOrganModel.Scope?) {
        pendingDownload = nil
        download.isHidden = true
        progress.startAnimation(nil)
        message.stringValue = NSLocalizedString("Detecting the structure on this Mac…", comment: "")
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try checkSeries(at: seed)
                let stack = try CTStack(images, seed: seed, stroke: stroke)
                let result = try await stack.trace.automatic(load: { scope in
                    try await self.load(scope, install: install)
                }, read: { index, window in
                    try await self.pixels(index, window: window, stack: stack)
                })
                try checkSeries(at: seed)
                guard let viewer else { throw CancellationError() }
                try apply(result, to: viewer)
                dismiss()
            } catch is CancellationError {
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                do {
                    try checkSeries(at: seed)
                } catch {
                    dismiss()
                    return
                }
                progress.stopAnimation(nil)
                let failure = error as? CTOrganModel.Failure
                if let pendingDownload, pendingDownload != install, failure == .missing || failure == .damaged {
                    download.isHidden = false
                    message.stringValue = failure == .damaged
                        ? NSLocalizedString("The installed model is damaged. Download it again to replace it. Images stay on this Mac.",
                                            comment: "Structure brush: a file of the downloaded model is missing or altered")
                        : pendingDownload == .extended
                        ? NSLocalizedString("The wider field also covers bones, vessels and muscles. Images stay on this Mac.", comment: "")
                        : NSLocalizedString("Download once to detect organs locally. Images stay on this Mac.", comment: "")
                    return
                }
                stop.isHidden = true
                switch error {
                case CTOrganModel.Failure.unavailable, CTOrganModel.Failure.invalidImage:
                    message.stringValue = NSLocalizedString("Check the series geometry and selection.", comment: "")
                case CTOrganModel.Failure.ambiguous, CTOrganModel.Failure.truncated:
                    message.stringValue = NSLocalizedString("Structure not isolated. Try another slice.", comment: "")
                default:
                    message.stringValue = NSLocalizedString("Could not load or verify the model. Check the installation and connection.", comment: "")
                }
                try? await Task.sleep(for: .seconds(3))
                dismiss()
            }
        }
    }

    private struct CTStack: Sendable {
        let trace: CTStructureTrace
        let orientation: [Double]
        let origin: SIMD3<Double>
        let delta: SIMD3<Double>

        @MainActor init(_ images: [DCMPix], seed: Int, stroke: StructureBrushStroke) throws {
            let reference = images[seed]
            var o = [Double](repeating: 0, count: 9)
            reference.orientationDouble(&o)
            guard CTStructureTrace.supported, let first = images.first, let last = images.last,
                  images.count > 1, first.isOriginDefined, last.isOriginDefined, reference.isOriginDefined,
                  abs(o[0]) > 0.999, abs(o[4]) > 0.999, abs(o[8]) > 0.999
            else { throw CTOrganModel.Failure.unavailable }
            let normal = SIMD3(o[6], o[7], o[8])
            let extent = SIMD3(last.originX - first.originX, last.originY - first.originY, last.originZ - first.originZ)
            let increment = simd_dot(extent, normal) / Double(images.count - 1)
            let spacing = SIMD3(o[0] > 0 ? -reference.pixelSpacingX : reference.pixelSpacingX,
                                o[4] > 0 ? -reference.pixelSpacingY : reference.pixelSpacingY,
                                o[8] > 0 ? increment : -increment)
            guard let trace = CTStructureTrace(stroke: stroke, seed: seed,
                dimensions: SIMD3(reference.pwidth, reference.pheight, images.count), spacingRAS: spacing)
            else { throw CTOrganModel.Failure.unavailable }
            self.trace = trace
            orientation = o
            origin = SIMD3(reference.originX, reference.originY, reference.originZ)
            delta = normal * increment
        }
    }

    private func pixels(_ index: Int, window: CGRect, stack: CTStack) throws -> [Float] {
        try checkSeries(at: index)
        let image = images[index], reference = images[seed]
        guard image.pwidth == reference.pwidth, image.pheight == reference.pheight,
              !image.isRGB, let buffer = image.fImage else { throw CTOrganModel.Failure.invalidImage }
        var o = [Double](repeating: 0, count: 9)
        image.orientationDouble(&o)
        let expected = stack.origin + stack.delta * Double(index - seed)
        let actual = SIMD3(image.originX, image.originY, image.originZ)
        guard image.isOriginDefined, simd_distance(expected, actual) < 0.1,
              abs(image.pixelSpacingX - reference.pixelSpacingX) < 0.0001,
              abs(image.pixelSpacingY - reference.pixelSpacingY) < 0.0001,
              zip(o, stack.orientation).allSatisfy({ abs($0 - $1) < 0.0001 })
        else { throw CTOrganModel.Failure.invalidImage }
        let width = Int(window.width), height = Int(window.height), stride = image.pwidth
        var values = [Float]()
        values.reserveCapacity(width * height)
        for y in Int(window.minY)..<Int(window.maxY) {
            let row = buffer + y * stride + Int(window.minX)
            values.append(contentsOf: UnsafeBufferPointer(start: row, count: width))
        }
        return values
    }

    private func validateGeometry(_ planes: [CTStructureTrace.Plane]) throws {
        let reference = images[seed], sx = reference.pixelSpacingX, sy = reference.pixelSpacingY
        guard sx.isFinite, sy.isFinite, sx > 0, sy > 0 else { throw CTOrganModel.Failure.invalidImage }
        if planes.count == 1 { return }
        var orientation = [Double](repeating: 0, count: 9)
        reference.orientationDouble(&orientation)
        let axis = SIMD3(orientation[6], orientation[7], orientation[8])
        guard abs(simd_length(axis) - 1) < 0.001 else { throw CTOrganModel.Failure.invalidImage }
        let normal = simd_normalize(axis)
        var positions = [Double]()
        var slices = [ROIVolumeSlice]()
        for plane in planes {
            let p = images[plane.index]
            var o = [Double](repeating: 0, count: 9)
            p.orientationDouble(&o)
            let delta = SIMD3(p.originX - reference.originX, p.originY - reference.originY, p.originZ - reference.originZ)
            let distance = simd_dot(delta, normal)
            guard p.isOriginDefined, abs(p.pixelSpacingX - sx) < 0.0001, abs(p.pixelSpacingY - sy) < 0.0001,
                  zip(o, orientation).allSatisfy({ abs($0 - $1) < 0.0001 }),
                  simd_length(delta - normal * distance) < 0.1 else { throw CTOrganModel.Failure.invalidImage }
            positions.append(distance)
            slices.append(ROIVolumeSlice(areaCm2: Double(plane.count) * sx * sy / 100,
                originX: p.originX, originY: p.originY, originZ: p.originZ,
                normalX: normal.x, normalY: normal.y, normalZ: normal.z, componentCount: 1,
                maskPixelCount: plane.count, pixelAreaMm2: sx * sy, spacingBetweenSlicesMm: 0))
        }
        let depth = positions[positions.count - 1] - positions[0]
        guard zip(positions, positions.dropFirst()).allSatisfy({ ($1 - $0) * depth > 0 }),
              let result = ROIVolumeGeometry.volume(from: slices, seriesOrigins: nil, interpolateMissing: false, meshPointCount: 0),
              result.occupiedPlaneCount == planes.count else { throw CTOrganModel.Failure.invalidImage }
    }

    // Repeating a gesture can return the same volume. Compare the cropped
    // textures on every slice before creating another group or undo entry.
    private func alreadyDisplayed(_ brushes: [(slice: Int, roi: ROI)], label: String, in slices: ViewerROISlices) -> Bool {
        for candidate in slices.rois(at: seed) where candidate.type == .tPlain && !candidate.hidden {
            guard let name = candidate.name, name.hasSuffix(" · " + label) else { continue }
            let matches = brushes.allSatisfy { slice, brush in
                guard let existing = slices.rois(at: slice).first(where: { $0.name == name }),
                      existing.type == .tPlain, !existing.hidden,
                      existing.textureUpLeftCornerX == brush.textureUpLeftCornerX,
                      existing.textureUpLeftCornerY == brush.textureUpLeftCornerY,
                      existing.textureWidth == brush.textureWidth, existing.textureHeight == brush.textureHeight,
                      let current = existing.textureBuffer, let incoming = brush.textureBuffer else { return false }
                return memcmp(current, incoming, Int(brush.textureWidth) * Int(brush.textureHeight)) == 0
            }
            if matches && slices.all.joined().count(where: { $0.name == name }) == brushes.count { return true }
        }
        return false
    }

    private func apply(_ result: CTStructureTrace.Result, to viewer: ViewerController) throws {
        guard let label = result.localizedName else { throw CTOrganModel.Failure.ambiguous }
        let planes = result.planes, window = result.window
        guard !planes.isEmpty, let view = viewer.imageView(), let current = viewer.pixList() as? [DCMPix],
              current.elementsEqual(images, by: { $0 === $1 }),
              let lists = ViewerROISlices(viewer, movie: movie) else { throw CancellationError() }
        try validateGeometry(planes)
        let names = Set((viewer.roiNames() as? [String]) ?? [])
        let format = NSLocalizedString("Structure %ld", comment: "Name of a new set of brush ROIs")
        var number = 1
        while names.contains(where: { candidate in
            let prefix = String(format: format, number)
            return candidate == prefix || candidate.hasPrefix(prefix + " · ")
        }) { number += 1 }
        let name = String(format: format, number) + " · " + label
        let structure = ROIStructureLink()
        let color = NSColor(calibratedHue: (0.52 + CGFloat(number - 1) * 0.382).truncatingRemainder(dividingBy: 1),
                            saturation: 0.78, brightness: 1, alpha: 0.48)
        let ready = try ROI.changingQuietly {
            try planes.map { plane in
                let image = images[plane.index]
                var mask = plane.mask
                guard let list = lists.list(at: plane.index),
                      let brush = mask.withUnsafeMutableBufferPointer({ buffer in
                          ROI(texture: buffer.baseAddress, textWidth: Int32(window.width), textHeight: Int32(window.height),
                              textName: name, positionX: Int32(window.minX), positionY: Int32(window.minY),
                              spacingX: Float(image.pixelSpacingX), spacingY: Float(image.pixelSpacingY),
                              imageOrigin: DCMPix.originCorrected(accordingToOrientation: image))
                      }) else { throw CTOrganModel.Failure.invalidImage }
                brush.pix = image
                brush.sliceThickness = image.sliceThickness
                brush.structureLink = structure
                brush.displayTextualData = true
                brush.setNSColor(color, globally: false)
                return (list, brush)
            }
        }
        let brushes = zip(planes, ready).map { (slice: $0.index, roi: $1.1) }
        if alreadyDisplayed(brushes, label: label, in: lists) { return }
        viewer.add(toUndoQueue: "roi")
        for (list, brush) in ready {
            view.roiSet(brush)
            list.add(brush)
        }
        for (plane, item) in zip(planes, ready) {
            ROIEventEmitter.added(item.1, to: view, slice: Int32(plane.index))
            ROIEventEmitter.changed(item.1)
        }
        viewer.needsDisplayUpdate()
    }
}
