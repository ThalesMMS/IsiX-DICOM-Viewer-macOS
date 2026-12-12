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
