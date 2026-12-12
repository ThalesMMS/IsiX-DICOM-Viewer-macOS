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
@_spi(IsiXHost) import IsiXPluginKit
import simd

extension IsiXPluginHost {
    func mprWindows() -> [any IsiXMPRBackend] {
        NSApp.orderedWindows.compactMap { window in
            guard window.isVisible else { return nil }
            return mpr.backend(window.windowController)
        }
    }
}

@MainActor final class PluginMPRWindows {
    private var windows = [ObjectIdentifier: PluginMPRWindow]()
    private var interested: Bool { IsiXPluginHost.shared.runtimes.contains(where: \.usesMPR) }

    func backend(_ controller: NSWindowController?) -> PluginMPRWindow? {
        guard let controller, controller is MPRController || controller is OrthogonalMPRViewer || controller is CPRController,
              controller.isWindowLoaded, controller.window?.isVisible == true else { return nil }
        let key = ObjectIdentifier(controller)
        if let window = windows[key], window.controller === controller { return window }
        let window = PluginMPRWindow(controller)
        windows[key] = window
        return window
    }

    func opened(_ controller: NSWindowController?) {
        guard interested, let window = backend(controller), !window.announced else { return }
        window.announced = true
        window.send(.opened(window.id))
    }

    func closed(_ controller: NSWindowController?) {
        guard let controller, let window = windows.removeValue(forKey: ObjectIdentifier(controller)) else { return }
        window.controller = nil
        window.send(.willClose(window.id))
    }

    func changed(_ controller: NSWindowController?) {
        guard interested else { return }
        backend(controller)?.changed()
    }

    func take(_ event: NSEvent, in view: DCMView) -> Bool {
        guard interested || !windows.isEmpty, let window = backend(view.window?.windowController) else { return false }
        return window.take(event, in: view)
    }

    func draw(_ note: Notification) {
        guard interested, let view = note.object as? DCMView, let window = backend(view.window?.windowController),
              let plane = try? window.plane(for: view), let canvas = note.userInfo?["canvas"] as? ROICanvas,
              let context = canvas.modelContext() else { return }
        func number(_ key: String) -> CGFloat { CGFloat((note.userInfo?[key] as? NSNumber)?.doubleValue ?? 0) }
        let scale = number("scaleValue")
        guard scale > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0.5 - number("offsetx"), y: 0.5 - number("offsety"))
        for runtime in IsiXPluginHost.shared.runtimes { runtime.drawMPR(window.id, plane: plane, in: context) }
    }
}

@MainActor final class PluginMPRWindow: IsiXMPRBackend {
    let id = UUID()
    weak var controller: NSWindowController?
    var announced = false
    private var pending = false
    private var pressed = false
    private var taken = false
    private var releasing = false
    private weak var pressedView: DCMView?
    private weak var downEvent: NSEvent?

    init(_ controller: NSWindowController) { self.controller = controller }

    func send(_ event: IsiXMPREvent) {
        for runtime in IsiXPluginHost.shared.runtimes { runtime.deliverMPR(event) }
    }

    func changed() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, controller != nil, pending else { return }
            pending = false
            send(.planesChanged(id))
        }
    }

    private struct Scene {
        let kind: IsiXMPRSnapshot.Kind
        let viewer: ViewerController
        let phase: Int
        let views: [DCMView?]
        let projection: IsiXMPRPlane.Projection
        let thickness: Double?
    }

    private func scene() throws -> Scene {
        func projection(_ mode: Int32) -> IsiXMPRPlane.Projection {
            switch mode {
            case 1: .maximum
            case 2: .minimum
            case 3: .mean
            default: .composite
            }
        }
        if let m = controller as? MPRController, let viewer = m.viewer() {
            return Scene(kind: .oblique, viewer: viewer, phase: Int(m.curMovieIndex),
                         views: [m.mprView1, m.mprView2, m.mprView3], projection: projection(m.clippingRangeMode),
                         thickness: nil)
        }
        if let m = controller as? CPRController, let viewer = m.viewer() {
            return Scene(kind: .curved, viewer: viewer, phase: Int(m.curMovieIndex),
                         views: [m.mprView1, m.mprView2, m.mprView3], projection: projection(m.clippingRangeMode),
                         thickness: nil)
        }
        if let m = controller as? OrthogonalMPRViewer, let viewer = m.viewer(), let c = m.controller {
            let mode: IsiXMPRPlane.Projection
            switch c.thickSlabMode() {
            case 1: mode = .mean
            case 2: mode = .maximum
            case 3: mode = .minimum
            case 4, 5: mode = .composite
            default: mode = .slice
            }
            let count = Int(c.thickSlab())
            let thickness = count > 1 ? c.slabScale()?.thickness(requested: count) : nil
            return Scene(kind: .orthogonal, viewer: viewer, phase: Int(m.curMovieIndex()),
                         views: [c.originalView(), c.xReslicedView(), c.yReslicedView()],
                         projection: count > 1 ? mode : .slice, thickness: thickness)
        }
        throw IsiXPluginError.viewerClosed
    }

    private func plane(_ scene: Scene, index: Int) -> IsiXMPRPlane? {
        guard let view = scene.views[index], let (pix, grid) = ViewerMaskLayers.reconstructionPlane(for: view) else { return nil }
        var geometry = IsiXViewerAdapter.geometry(of: pix)
        geometry.imagePosition = IsiXVector3(grid.origin)
        geometry.rowDirection = IsiXVector3(grid.rowDirection)
        geometry.columnDirection = IsiXVector3(grid.columnDirection)
        let adapter = IsiXViewerAdapter(viewer: scene.viewer, identities: IsiXPluginHost.shared.identities)
        let measurements = (view.curRoiList as? [ROI] ?? []).map {
            adapter.snapshot($0, slice: index, phase: scene.phase, pix: pix, geometry: geometry)
        }
        return IsiXMPRPlane(index: index, geometry: geometry, slabThickness: scene.thickness ?? geometry.sliceThickness,
                            projection: scene.projection,
                            isInteractive: !view.isHiddenOrHasHiddenAncestor && view.window != nil && !view.visibleRect.isEmpty,
                            measurements: measurements)
    }

    func plane(for view: DCMView) throws -> IsiXMPRPlane? {
        let scene = try scene()
        guard let index = scene.views.firstIndex(where: { $0 === view }) else { return nil }
        return plane(scene, index: index)
    }

    func snapshot() throws -> IsiXMPRSnapshot {
        let scene = try scene()
        let planes = scene.views.indices.compactMap { plane(scene, index: $0) }
        let center = MPRPositionSync.intersection(planes.map {
            .init(origin: $0.geometry.imagePosition.simdPoint, normal: $0.normal.simdPoint)
        })
        return IsiXMPRSnapshot(kind: scene.kind, source: IsiXPluginHost.shared.identities.id(of: scene.viewer),
                               phase: scene.phase, planes: planes, cross: center.map { IsiXVector3(x: $0.x, y: $0.y, z: $0.z) })
    }

    func redraw(_ index: Int) {
        guard let scene = try? scene(), scene.views.indices.contains(index) else { return }
        scene.views[index]?.needsDisplay = true
    }

    func take(_ event: NSEvent, in view: DCMView) -> Bool {
        let kind: IsiXViewerInput.Kind
        switch event.type {
        case .leftMouseDown:
            if downEvent === event && pressedView === view { return taken }
            downEvent = event
            kind = .mouseDown
        case .leftMouseDragged: kind = .mouseDragged
        case .leftMouseUp: kind = .mouseUp
        default: return false
        }
        guard kind == .mouseDown || pressedView === view else { return false }
        defer {
            if kind == .mouseUp {
                pressed = false
                taken = false
                pressedView = nil
                downEvent = nil
                changed()
            }
        }
        guard let plane = try? plane(for: view), plane.isInteractive else { return taken }
        let p = view.convert(fromNSView2GL: view.convert(event.locationInWindow, from: nil))
        let input = IsiXMPRInput(windowID: id, plane: plane, kind: kind,
                                 location: IsiXPixelPoint(x: p.x - 0.5, y: p.y - 0.5), modifierFlags: event.modifierFlags)
        if kind == .mouseDown { pressed = true; pressedView = view; taken = false }
        releasing = kind == .mouseUp
        defer { releasing = false }
        for runtime in IsiXPluginHost.shared.runtimes where runtime.handleMPRInput(input) {
            if kind == .mouseDown { taken = true }
        }
        return taken
    }

    private func drive(_ update: @escaping @MainActor (NSWindowController) throws -> Void) throws {
        guard let controller else { throw IsiXPluginError.viewerClosed }
        if releasing {
            DispatchQueue.main.async { [weak self] in
                guard let self, !pressed, let controller = self.controller else { return }
                try? update(controller)
            }
            return
        }
        guard !pressed else { throw IsiXPluginError.hostFailure("Release the mouse before moving the planes.") }
        try update(controller)
    }

    func moveCross(to point: IsiXVector3) throws {
        try drive { controller in
            if let m = controller as? MPRController {
                try m.applyPluginPose(point.simdPoint, rotation: nil)
            } else if let m = controller as? OrthogonalMPRViewer {
                m.controller?.move(toAbsolutePosition: [point.x, point.y, point.z])
                _ = m.publishPatientCrosshair()
            } else if let m = controller as? CPRController {
                m.cprView(m.mprView1, setCrossCenter: N3VectorMake(point.x, point.y, point.z))
            }
        }
    }

    func align(_ plane: Int, through points: [IsiXVector3]) throws {
        guard controller != nil else { throw IsiXPluginError.viewerClosed }
        guard controller is MPRController else {
            throw IsiXPluginError.hostFailure("Alignment requires an oblique MPR window.")
        }
        guard points.count == 3, let target = try snapshot().planes.first(where: { $0.index == plane }),
              let rotation = MPRPlaneAlignment.rotation(row: target.geometry.rowDirection.simdPoint,
                                                       column: target.geometry.columnDirection.simdPoint,
                                                       a: points[0].simdPoint, b: points[1].simdPoint, c: points[2].simdPoint)
        else { throw IsiXPluginError.invalidValue("Invalid MPR alignment.") }
        try drive { controller in
            try (controller as? MPRController)?.applyPluginPose(points[0].simdPoint, rotation: rotation)
        }
    }
}

private extension IsiXVector3 {
    init(_ v: SIMD3<Double>) { self.init(x: v.x, y: v.y, z: v.z) }
    var simdPoint: SIMD3<Double> { SIMD3(x, y, z) }
}

extension MPRController {
    fileprivate func applyPluginPose(_ target: SIMD3<Double>, rotation: simd_double3x3?) throws {
        let views = [mprView1, mprView2, mprView3].compactMap { $0 }
        guard !pressInPlane, let center = crossCenter(), let factor = hiddenVRView?.factor(), factor > 0,
              views.count == 3, views.allSatisfy({ $0.camera?.position != nil && $0.camera?.focalPoint != nil && $0.camera?.viewUp != nil })
        else { throw IsiXPluginError.hostFailure("MPR cameras are not ready.") }
        add(toUndoQueue: "mprCamera")
        if let rotation {
            let pivot = center * Double(factor)
            func rotate(_ point: Point3D, around origin: SIMD3<Double>) -> Point3D {
                let v = SIMD3(Double(point.x), Double(point.y), Double(point.z))
                let result = origin + rotation * (v - origin)
                return Point3D.point(withX: Float(result.x), y: Float(result.y), z: Float(result.z))
            }
            for view in views {
                let camera = view.camera!
                camera.position = rotate(camera.position, around: pivot)
                camera.focalPoint = rotate(camera.focalPoint, around: pivot)
                camera.viewUp = rotate(camera.viewUp, around: .zero)
                camera.forceUpdate = true
            }
            for view in views {
                view.restoreCamera()
                view.updateViewMPR(false)
            }
        }
        moveCross(to: target, halfSlice: 0, publish: true)
        computeCrossReferenceLines(nil)
        publishSyncPosition()
        saveRememberedPlanes()
    }
}
