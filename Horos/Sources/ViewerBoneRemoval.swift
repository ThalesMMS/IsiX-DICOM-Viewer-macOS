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
import IsiXSegmentation

/// A click identifies a voxel on the displayed plane (or the contributing
/// plane of a projection). The filter runs on a copy of the active phase.
@MainActor final class ViewerBoneRemoval: NSStackView {
    private static let tag = Int(ToolMode.tBonesRemoval.rawValue)
    private weak var viewer: ViewerController?
    private let movie: Int
    private let images: [DCMPix]
    private let message = NSTextField(labelWithString: "")
    private let stop = NSButton(title: NSLocalizedString("Cancel", comment: ""), target: nil, action: nil)
    private var task: Task<Void, Never>?

    private static func available(in viewer: ViewerController) -> Bool {
        guard viewer.modality() == "CT", let image = viewer.imageView()?.curDCM, !image.isRGB else { return false }
        return image.stack <= 1 || [ThickSlabReduction.maximum, ThickSlabReduction.minimum].contains(Int(image.stackMode))
    }

    static func updateButton(in viewer: ViewerController) {
        guard let cell = viewer.horos_toolsMatrix?.cell(withTag: tag) else { return }
        let left = viewer.horos_buttonToolMatrix?.selectedTag() == ViewerToolbarItemFactory.leftButtonTag
        let enabled = available(in: viewer)
        cell.isEnabled = left && enabled
        if !enabled, let view = viewer.imageView(), view.currentTool == .tBonesRemoval {
            view.currentTool = .tWL
            if left { viewer.horos_toolsMatrix?.selectCell(withTag: Int(ToolMode.tWL.rawValue)) }
        }
    }

    @discardableResult
    static func select(in viewer: ViewerController) -> Bool {
        guard available(in: viewer), let view = viewer.imageView() else { return false }
        viewer.horos_buttonToolMatrix?.selectCell(withTag: ViewerToolbarItemFactory.leftButtonTag)
        viewer.setButtonTool(viewer.horos_buttonToolMatrix)
        viewer.horos_toolsMatrix?.selectCell(withTag: tag)
        view.currentTool = .tBonesRemoval
        return true
    }

    static func begin(in view: DCMView, event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, view.horos_currentTool == .tBonesRemoval,
              view.getTool(event) == .tBonesRemoval, view.is2DViewer(),
              let viewer = view.windowController() as? ViewerController else { return false }
        view.horos_currentMouseEventTool = .tBonesRemoval
        view.window?.makeFirstResponder(view)
        guard event.clickCount == 1, let content = view.window?.contentView, available(in: viewer) else { return true }
        // The bone goes on from a slice to those beside it in the patient.
        viewer.putSlicesInSpatialOrder()
        guard let image = view.curDCM, let images = viewer.pixList() as? [DCMPix],
              images.indices.contains(view.curImage), images[view.curImage] === image else { return true }
        let point = view.convert(fromNSView2GL: view.convert(event.locationInWindow, from: nil))
        guard point.x >= 0, point.x < CGFloat(image.pwidth), point.y >= 0, point.y < CGFloat(image.pheight) else { return true }
        let x = Int(point.x), y = Int(point.y)
        let span = ThickSlabSpan(images: Int(image.stack), at: view.curImage, of: images.count, towardsStart: image.stackDirection != 0)
        let voxel = ThickSlabReduction.sourceVoxel(in: span.ordered, mode: Int(image.stackMode)) { i in
            let slice = images[i]
            guard slice.pwidth == image.pwidth, slice.pheight == image.pheight,
                  !slice.isRGB, let pixels = slice.fImage else { return nil }
            return pixels[y * image.pwidth + x]
        }
        if let running = active(in: content) {
            guard running.task == nil else { return true }
            running.dismiss()
        }
        ViewerStructureTrace.cancel(in: view.window)
        let work = ViewerBoneRemoval(viewer: viewer, images: images)
        work.show(in: content)
        guard let voxel, CTBoneRemoval.threshold.contains(voxel.value) else {
            work.hint(NSLocalizedString("Click on a bone to remove it", comment: ""))
            return true
        }
        work.start(seed: SIMD3(x, y, voxel.slice))
        return true
    }

    private init(viewer: ViewerController, images: [DCMPix]) {
        self.viewer = viewer
        self.images = images
        movie = Int(viewer.horos_curMovieIndex)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    private func show(in content: NSView) {
        appearance = NSAppearance(named: .darkAqua)
        orientation = .horizontal
        alignment = .centerY
        edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        layer?.cornerRadius = 8
        message.textColor = .white
        message.stringValue = NSLocalizedString("Applying Bone Removal...", comment: "")
        stop.target = self
        stop.action = #selector(dismiss)
        stop.keyEquivalent = "\u{1b}"
        addArrangedSubview(message)
        addArrangedSubview(stop)
        translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(self)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: content.centerXAnchor),
            topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 10)
        ])
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted(_:)), name: NSWindow.willCloseNotification, object: content.window)
        center.addObserver(self, selector: #selector(interrupted(_:)), name: .OsirixViewerWillChange, object: viewer)
        center.addObserver(self, selector: #selector(interrupted(_:)), name: .OsirixUpdateVolumeData, object: viewer?.pixList())
    }

    @objc private func interrupted(_ note: Notification) { dismiss() }

    private static func active(in content: NSView) -> ViewerBoneRemoval? {
        content.subviews.first { $0 is ViewerBoneRemoval } as? ViewerBoneRemoval
    }

    @discardableResult
    static func cancel(in window: NSWindow?) -> Bool {
        guard let content = window?.contentView, let work = active(in: content) else { return false }
        work.dismiss()
        return true
    }

    @objc private func dismiss() {
        task?.cancel()
        task = nil
        NotificationCenter.default.removeObserver(self)
        removeFromSuperview()
    }

    private func hint(_ text: String) {
        task = nil
        message.stringValue = text
        stop.isHidden = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.dismiss()
        }
    }

    private func start(seed: SIMD3<Int>) {
        let geometry = Self.geometry(of: images[0], count: images.count)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await self.copyPixels(geometry)
                try Task.checkCancellation()
                self.task = Task.detached(priority: .userInitiated) { [weak self] in
                    do {
                        let slices = try snapshot.withUnsafeBufferPointer { try Self.grow($0, geometry: geometry, seed: seed) }
                        try Task.checkCancellation()
                        await self?.finish(slices, geometry: geometry)
                    } catch {
                        if !Task.isCancelled { await self?.failed() }
                    }
                }
            } catch {
                if !Task.isCancelled { self.failed() }
            }
        }
    }

    /// Never send mutable viewer buffers to the worker. Yield between batches
    /// so a close, revert or cancellation can interrupt a large copy.
    private func copyPixels(_ geometry: VolumeImportGeometry) async throws -> [Float] {
        let width = geometry.width, height = geometry.height
        guard width > 0, height > 0, width <= 65535, height <= 65535,
              images.count <= Int.max / MemoryLayout<Float>.stride / width / height else { throw CTBoneRemoval.Failure.invalidPlane }
        var snapshot: [Float] = []
        snapshot.reserveCapacity(width * height * images.count)
        var reference = [Double](repeating: 0, count: 9)
        images[0].orientationDouble(&reference)
        for (i, image) in images.enumerated() {
            if i.isMultiple(of: 16) { await Task.yield() }
            try Task.checkCancellation()
            var directions = [Double](repeating: 0, count: 9)
            image.orientationDouble(&directions)
            guard let viewer, Int(viewer.horos_curMovieIndex) == movie,
                  image.pwidth == width, image.pheight == height, !image.isRGB,
                  zip(reference, directions).allSatisfy({ abs($0 - $1) < 0.0001 }),
                  abs(image.pixelSpacingX - images[0].pixelSpacingX) < 0.0001,
                  abs(image.pixelSpacingY - images[0].pixelSpacingY) < 0.0001,
                  let values = image.fImage else { throw CTBoneRemoval.Failure.invalidPlane }
            snapshot.append(contentsOf: UnsafeBufferPointer(start: values, count: width * height))
        }
        return snapshot
    }

    /// The volume of `count` images of the size and place of `image`, the first one.
    static func geometry(of image: DCMPix, count: Int) -> VolumeImportGeometry {
        VolumeImportGeometry.of(width: image.pwidth, height: image.pheight, sliceCount: count,
            originX: image.originX, originY: image.originY, originZ: image.originZ,
            pixelSpacingX: image.pixelSpacingX, pixelSpacingY: image.pixelSpacingY,
            sliceInterval: abs(image.sliceInterval), slice: -1, halve: false)
    }

    /// The pixels to remove from each slice of `voxels`: those connected to
    /// the seed by values of `threshold`, with their margins. The volume
    /// rendering window uses it too, with the range its user chose. Nothing is
    /// staged in the user-editable ROI lists of a viewer.
    nonisolated static func grow(_ voxels: UnsafeBufferPointer<Float>, geometry g: VolumeImportGeometry, seed: SIMD3<Int>,
                                 threshold: ClosedRange<Float> = CTBoneRemoval.threshold) throws -> [CTBoneRemoval.Slice] {
        let size = g.width * g.height
        guard let base = voxels.baseAddress, voxels.count == size * g.depth else { throw CTBoneRemoval.Failure.invalidPlane }
        let volume = try IsiXITKVolume(voxels: UnsafeMutablePointer(mutating: base), width: g.width, height: g.height,
                                      depth: g.depth, origin: g.origin, spacing: g.spacing, owner: nil)
        var parameters = IsiXITKRegionGrowingParameters()
        parameters.filter = .connectedThreshold
        parameters.lower = threshold.lowerBound
        parameters.upper = threshold.upperBound
        let mask = try IsiXITKRegionGrowing.grow(volume, seedX: seed.x, y: seed.y, z: seed.z, parameters: parameters)
        defer { withExtendedLifetime(mask) {} }
        guard mask.width == g.width, mask.height == g.height, mask.depth == g.depth else { throw CTBoneRemoval.Failure.filter }
        return try (0..<g.depth).compactMap { z in
            try Task.checkCancellation()
            return try CTBoneRemoval.slice(index: z, width: g.width, height: g.height,
                pixels: UnsafeBufferPointer(start: base + z * size, count: size),
                connected: UnsafeBufferPointer(start: mask.bytes + z * size, count: size))
        }
    }

    private func failed() {
        guard window != nil, !Task.isCancelled else { return }
        hint(NSLocalizedString("Check the series geometry and selection.", comment: ""))
    }

    private func finish(_ slices: [CTBoneRemoval.Slice], geometry: VolumeImportGeometry) {
        guard !Task.isCancelled, let viewer, let window, viewer.window === window, task != nil,
              movie == Int(viewer.horos_curMovieIndex), let current = viewer.pixList() as? [DCMPix],
              images.elementsEqual(current, by: { $0 === $1 }) else { dismiss(); return }
        guard !slices.isEmpty else { failed(); return }
        let edit = ViewerBoneEdit(viewer: viewer, movie: movie, geometry: geometry, slices: slices)
        dismiss()
        if edit.apply(in: viewer, undo: false) { ViewerUndoQueue.recordPixels(edit, in: viewer) }
    }
}

/// The original values and the exact images they came from. The undo queue
/// owns no image, raw pointer or ITK buffer.
@MainActor private final class ViewerBoneEdit: ViewerPixelEdit {
    private let movie: Int
    private let geometry: VolumeImportGeometry
    private let slices: [CTBoneRemoval.Slice]
    private let identities: [ObjectIdentifier]

    init(viewer: ViewerController, movie: Int, geometry: VolumeImportGeometry, slices: [CTBoneRemoval.Slice]) {
        self.movie = movie
        self.geometry = geometry
        self.slices = slices
        identities = viewer.horos_pixArray(movie).map(ObjectIdentifier.init)
    }

    func apply(in viewer: ViewerController, undo: Bool) -> Bool {
        guard movie < Int(viewer.horos_maxMovieIndex) else { return false }
        let images = viewer.horos_pixArray(movie)
        guard images.count == geometry.depth, images.map(ObjectIdentifier.init) == identities else { return false }
        guard write(images, viewer: viewer, undo: undo) else { return false }
        for slice in slices {
            let image = images[slice.index]
            image.pixelsWereEdited()
            image.computePixMinPixMax()
            image.kill8bitsImage()
        }
        for image in images {
            image.minValueOfSeries = 0
            image.maxValueOfSeries = 0
        }
        postViewerNotification(.OsirixUpdateVolumeData, viewer.horos_pixList(at: movie))
        viewer.needsDisplayUpdate()
        return true
    }

    private func write(_ images: [DCMPix], viewer: ViewerController, undo: Bool) -> Bool {
        viewer.horos_roiLock?.lock()
        defer { viewer.horos_roiLock?.unlock() }
        let size = geometry.width * geometry.height
        var targets = [UnsafeMutableBufferPointer<Float>]()
        for slice in slices {
            let image = images[slice.index]
            guard !image.isRGB, image.pwidth == geometry.width, image.pheight == geometry.height,
                  let base = image.fImage else { return false }
            let buffer = UnsafeMutableBufferPointer(start: base, count: size)
            guard slice.matches(UnsafeBufferPointer(buffer), removed: undo) else { return false }
            targets.append(buffer)
        }
        for (slice, buffer) in zip(slices, targets) {
            slice.write(to: buffer, removing: !undo)
        }
        return true
    }
}
