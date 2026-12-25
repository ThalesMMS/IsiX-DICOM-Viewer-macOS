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

public struct IsiXMPRPlane: Sendable {
    /// Zero-based index within this window. In an orthogonal window the order
    /// is the original, X-resliced and Y-resliced image.
    public let index: Int
    public let geometry: IsiXImageGeometry
    public let slabThickness: Double
    public enum Projection: Sendable { case slice, composite, maximum, minimum, mean }
    public let projection: Projection
    public let isInteractive: Bool
    public let measurements: [IsiXROI]
    public var normal: IsiXVector3 { geometry.normal }

    @_spi(IsiXHost) public init(index: Int, geometry: IsiXImageGeometry, slabThickness: Double,
                               projection: Projection, isInteractive: Bool, measurements: [IsiXROI]) {
        self.index = index
        self.geometry = geometry
        self.slabThickness = slabThickness
        self.projection = projection
        self.isInteractive = isInteractive
        self.measurements = measurements
    }
}

public struct IsiXMPRSnapshot: Sendable {
    public enum Kind: Sendable { case oblique, orthogonal, curved }
    public let kind: Kind
    public let source: IsiXViewerID
    public let phase: Int
    public let planes: [IsiXMPRPlane]
    public let cross: IsiXVector3?

    @_spi(IsiXHost) public init(kind: Kind, source: IsiXViewerID, phase: Int, planes: [IsiXMPRPlane], cross: IsiXVector3?) {
        self.kind = kind
        self.source = source
        self.phase = phase
        self.planes = planes
        self.cross = cross
    }
}

public struct IsiXMPRInput: Sendable {
    public let windowID: UUID
    public let plane: IsiXMPRPlane
    public let kind: IsiXViewerInput.Kind
    public let location: IsiXPixelPoint
    public let modifierFlags: NSEvent.ModifierFlags
    public var patientPoint: IsiXVector3 { plane.geometry.patientPoint(of: location) }

    @_spi(IsiXHost) public init(windowID: UUID, plane: IsiXMPRPlane, kind: IsiXViewerInput.Kind,
                               location: IsiXPixelPoint, modifierFlags: NSEvent.ModifierFlags) {
        self.windowID = windowID
        self.plane = plane
        self.kind = kind
        self.location = location
        self.modifierFlags = modifierFlags
    }
}

public enum IsiXMPREvent: Sendable {
    case opened(UUID)
    case planesChanged(UUID)
    case willClose(UUID)
}

@_spi(IsiXHost) @MainActor public protocol IsiXMPRBackend: AnyObject {
    var id: UUID { get }
    func snapshot() throws -> IsiXMPRSnapshot
    func redraw(_ index: Int)
    func moveCross(to point: IsiXVector3) throws
    func align(_ plane: Int, through points: [IsiXVector3]) throws
}

@MainActor public final class IsiXMPRWindow {
    public let id: UUID
    private let backend: any IsiXMPRBackend
    private weak var context: IsiXPluginContext?

    init(_ backend: any IsiXMPRBackend, context: IsiXPluginContext) {
        id = backend.id
        self.backend = backend
        self.context = context
    }

    public func snapshot() throws -> IsiXMPRSnapshot {
        guard context?.isActive == true else { throw IsiXPluginError.pluginInactive }
        return try backend.snapshot()
    }

    public func setNeedsDisplay(on plane: Int) {
        if context?.isActive == true { backend.redraw(plane) }
    }

    public func addOverlay(on plane: Int, _ draw: @escaping @MainActor (IsiXMPRPlane, CGContext) -> Void) throws -> IsiXObservation {
        guard try snapshot().planes.contains(where: { $0.index == plane }) else {
            throw IsiXPluginError.invalidValue("Unknown MPR plane.")
        }
        guard let registry = context?.observations, let key = registry.addMPR(.overlay(id, plane, draw)) else {
            throw IsiXPluginError.pluginInactive
        }
        setNeedsDisplay(on: plane)
        return IsiXObservation(registry: registry, key: key)
    }

    private func checkDrive() throws {
        guard let context else { throw IsiXPluginError.pluginInactive }
        try context.requireActive()
        try context.requireCapability(.viewerMPRDrive)
    }

    public func moveCross(to point: IsiXVector3) throws {
        try checkDrive()
        guard point.length.isFinite else { throw IsiXPluginError.invalidValue("Invalid MPR point.") }
        try backend.moveCross(to: point)
    }

    public func align(_ plane: Int, through a: IsiXVector3, _ b: IsiXVector3, _ c: IsiXVector3) throws {
        try checkDrive()
        let area = (b - a).cross(c - a).length
        guard (0..<3).contains(plane), area.isFinite, area > 1e-8 else {
            throw IsiXPluginError.invalidValue("Specify a plane and three non-collinear patient points.")
        }
        try backend.align(plane, through: [a, b, c])
    }
}

enum MPRHandler: Sendable {
    case event(@MainActor (IsiXMPREvent) -> Void)
    case input(@MainActor (IsiXMPRInput) -> Bool)
    case overlay(UUID, Int, @MainActor (IsiXMPRPlane, CGContext) -> Void)
}

/// Separate from the v1 viewer backend so older hosts need no new witness.
@_spi(IsiXHost) @MainActor public protocol IsiXCurvedMPRBackend: AnyObject {
    func openCurvedMPR(studyInstanceUID: String, seriesInstanceUID: String, phase: Int,
                       geometry: [IsiXImageGeometry], patientPoints: [IsiXVector3]) throws
}

@objc(IsiXCurvedMPRBridgeV1)
@MainActor private final class CurvedMPRBridge: NSObject {
    @objc static func openCurve(_ request: NSMutableDictionary) {
        guard let context = request["context"] as? IsiXPluginContext,
              let viewer = request["viewer"] as? IsiXViewer else { return }
        do {
            try context.requireActive()
            for capability: IsiXCapability in [.viewerRead, .viewerMPR, .viewerMPRDrive] {
                try context.requireCapability(capability)
            }
            guard let backend = context.host.viewer(withID: viewer.id) else { throw IsiXPluginError.viewerClosed }
            guard let provider = backend as? any IsiXCurvedMPRBackend else { return }
            request["supported"] = true
            if request["query"] as? Bool == true { return }
            guard let study = request["study"] as? String, IsiXDatabase.isValidUID(study),
                  let series = request["series"] as? String, IsiXDatabase.isValidUID(series),
                  let phase = request["phase"] as? Int,
                  let geometry = request["geometry"] as? [IsiXImageGeometry],
                  let points = request["points"] as? [IsiXVector3],
                  let first = geometry.first, let last = geometry.last, geometry.count > 1,
                  first.rows > 0, first.columns > 0, first.rowSpacing > 0, first.columnSpacing > 0,
                  points.count >= 3, Set(points).count == points.count else {
                throw IsiXPluginError.invalidValue("Specify a volume and at least three distinct patient points.")
            }
            let depth = first.distanceFromPlane(last.imagePosition)
            let tolerance = 1e-6
            guard depth.isFinite, abs(depth) > tolerance, points.allSatisfy({ point in
                let pixel = first.pixelPoint(of: point)
                let position = first.distanceFromPlane(point) / depth
                return point.length.isFinite && pixel.x >= -tolerance && pixel.x <= Double(first.columns - 1) + tolerance
                    && pixel.y >= -tolerance && pixel.y <= Double(first.rows - 1) + tolerance
                    && position >= -tolerance && position <= 1 + tolerance
            }) else { throw IsiXPluginError.invalidValue("The centerline must stay inside the source volume.") }
            try provider.openCurvedMPR(studyInstanceUID: study, seriesInstanceUID: series, phase: phase,
                                       geometry: geometry, patientPoints: points)
            request["opened"] = true
        } catch {
            request["error"] = error
        }
    }
}

extension IsiXPluginContext {
    private func checkMPR() throws {
        try requireActive()
        try requireCapability(.viewerRead)
        try requireCapability(.viewerMPR)
    }

    public func mprWindows() throws -> [IsiXMPRWindow] {
        try checkMPR()
        return host.mprWindows().map { IsiXMPRWindow($0, context: self) }
    }

    /// Tests the host endpoint and permissions. The source and any existing
    /// path are checked again when opening the reconstruction.
    @_alwaysEmitIntoClient
    public func canOpenCurvedMPR(in viewer: IsiXViewer) -> Bool {
        guard let entry = NSClassFromString("IsiXCurvedMPRBridgeV1") else { return false }
        let method = NSSelectorFromString("openCurve:")
        guard (entry as AnyObject).responds(to: method) else { return false }
        let request = NSMutableDictionary()
        request["context"] = self
        request["viewer"] = viewer
        request["query"] = true
        _ = (entry as AnyObject).perform(method, with: request)
        return request["supported"] as? Bool == true
    }

    /// Opens a reviewed centerline in patient millimetres. Supply the geometry
    /// of every source slice in viewer order for the specified zero-based phase.
    /// An existing path is never replaced. Requires viewer read, MPR and MPR
    /// drive permissions. Returns false when the host lacks this endpoint.
    @_alwaysEmitIntoClient
    public func openCurvedMPR(in viewer: IsiXViewer, studyInstanceUID: String, seriesInstanceUID: String,
                              phase: Int, geometry: [IsiXImageGeometry], patientPoints: [IsiXVector3]) throws -> Bool {
        guard let entry = NSClassFromString("IsiXCurvedMPRBridgeV1") else { return false }
        let method = NSSelectorFromString("openCurve:")
        guard (entry as AnyObject).responds(to: method) else { return false }
        let request = NSMutableDictionary()
        request["context"] = self
        request["viewer"] = viewer
        request["study"] = studyInstanceUID
        request["series"] = seriesInstanceUID
        request["phase"] = phase
        request["geometry"] = geometry
        request["points"] = patientPoints
        _ = (entry as AnyObject).perform(method, with: request)
        if let error = request["error"] as? Error { throw error }
        return request["opened"] as? Bool == true
    }

    public func observeMPR(_ handler: @escaping @MainActor (IsiXMPREvent) -> Void) throws -> IsiXObservation {
        try checkMPR()
        guard let key = observations.addMPR(.event(handler)) else { throw IsiXPluginError.pluginInactive }
        return IsiXObservation(registry: observations, key: key)
    }

    public func interceptMPRInput(_ handler: @escaping @MainActor (IsiXMPRInput) -> Bool) throws -> IsiXObservation {
        try checkMPR()
        guard let key = observations.addMPR(.input(handler)) else { throw IsiXPluginError.pluginInactive }
        return IsiXObservation(registry: observations, key: key)
    }
}

@_spi(IsiXHost) public extension IsiXPluginRuntime {
    var usesMPR: Bool { state == .active && info.capabilities.contains(.viewerMPR) && info.capabilities.contains(.viewerRead) }

    func deliverMPR(_ event: IsiXMPREvent) {
        guard usesMPR else { return }
        for case let .event(handler) in context.observations.mprHandlers { handler(event) }
        if case let .willClose(id) = event { context.observations.closeMPR(id) }
    }

    func handleMPRInput(_ input: IsiXMPRInput) -> Bool {
        guard usesMPR else { return false }
        var taken = false
        for case let .input(handler) in context.observations.mprHandlers where handler(input) { taken = true }
        return taken
    }

    func drawMPR(_ id: UUID, plane: IsiXMPRPlane, in canvas: CGContext) {
        guard usesMPR else { return }
        for case let .overlay(window, index, draw) in context.observations.mprHandlers
            where window == id && index == plane.index {
            canvas.saveGState()
            draw(plane, canvas)
            canvas.restoreGState()
        }
    }
}
