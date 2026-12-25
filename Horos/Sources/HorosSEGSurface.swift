//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import simd

/// View kinds that share one surface presentation. ViewerSEGSurface consumes
/// the same mesh for native VTK actors and DCMView plane intersections.
public enum HorosSEGSurfaceView: String, Equatable, CaseIterable {
    case planar
    case mpr
    case volume
    case scout
}

public struct HorosSEGSurfaceOverlay: Equatable {
    public var segmentNumber: UInt16
    public var trackingUID: String
    public var name: String
    public var color: (r: Double, g: Double, b: Double)
    public var opacity: Double
    public var visible: Bool
    public var mesh: ROISurfaceMesh
    /// The mesh as the views take it, made once with it.
    public var transfer: HorosSEGSurfaceMesh
    public var inspection: ROISurfaceInspection
    public var maskVolumeCm3: Double
    public var pinnedLandmarks: [SIMD3<Double>]

    public static func == (lhs: HorosSEGSurfaceOverlay, rhs: HorosSEGSurfaceOverlay) -> Bool {
        lhs.segmentNumber == rhs.segmentNumber
            && lhs.trackingUID == rhs.trackingUID
            && lhs.name == rhs.name
            && lhs.color.r == rhs.color.r && lhs.color.g == rhs.color.g && lhs.color.b == rhs.color.b
            && lhs.opacity == rhs.opacity
            && lhs.visible == rhs.visible
            && lhs.inspection.closed == rhs.inspection.closed
            && lhs.inspection.componentCount == rhs.inspection.componentCount
            && lhs.maskVolumeCm3 == rhs.maskVolumeCm3
            && lhs.pinnedLandmarks == rhs.pinnedLandmarks
    }

    public func appears(in view: HorosSEGSurfaceView) -> Bool {
        switch view {
        case .planar, .mpr, .volume, .scout:
            return visible
        }
    }
}

/// Extract voxel-face meshes from the shared SEG model's binary masks without a
/// second ROI store.
@objc(HorosSEGSurface)
public final class HorosSEGSurface: NSObject {
    @objc public static let usesSharedSEGModel = true
    @objc public static let buildsParallelROIStore = false
    @objc public static let nativeViewerOverlayImplemented = true
    @objc public static let simplificationForcesSphericalTopology = false

    /// Voxel-face meshes match the mask volume exactly; keep a documented
    /// tolerance for later simplification that must not force a sphere.
    public static let volumeToleranceFraction = 0.05

    private struct Corner: Hashable {
        let i: Int
        let j: Int
        let k: Int
    }

    /// Where a segment has voxels, of one reading of its masks.
    private struct Occupancy {
        /// The voxels of each frame.
        var counts: [Int] = []
        /// The rows, the columns and the frames that hold them all.
        var rows = 0..<0, columns = 0..<0, frames = 0..<0

        init(_ segment: DicomSEGSegment, _ geometry: DicomSEGGeometry) {
            let columns = geometry.columns
            for (frame, mask) in segment.frames.prefix(max(0, geometry.frames)).enumerated() {
                var voxels = 0
                mask.withUnsafeBytes { bytes in
                    for row in 0..<geometry.rows {
                        let start = row * columns, end = min(start + columns, bytes.count)
                        var index = start
                        while index < end {
                            if index + 8 <= end, bytes.loadUnaligned(fromByteOffset: index, as: UInt64.self) == 0 {
                                index += 8
                                continue
                            }
                            if bytes[index] > 0 {
                                voxels += 1
                                Self.extend(&self.rows, to: row)
                                Self.extend(&self.columns, to: index - start)
                            }
                            index += 1
                        }
                    }
                }
                counts.append(voxels)
                if voxels > 0 { Self.extend(&frames, to: frame) }
            }
        }

        private static func extend(_ range: inout Range<Int>, to value: Int) {
            range = range.isEmpty ? value..<value + 1 : min(range.lowerBound, value)..<max(range.upperBound, value + 1)
        }
    }

    public static func maskVolumeCm3(segment: DicomSEGSegment, geometry: DicomSEGGeometry) -> Double {
        maskVolumeCm3(Occupancy(segment, geometry), geometry: geometry)
    }

    private static func maskVolumeCm3(_ occupancy: Occupancy, geometry: DicomSEGGeometry) -> Double {
        guard geometry.frames > 0 else { return 0 }
        let areaMm2 = abs(geometry.spacingCol * geometry.spacingRow)
        let col = SIMD3(geometry.orientation[0], geometry.orientation[1], geometry.orientation[2])
        let row = SIMD3(geometry.orientation[3], geometry.orientation[4], geometry.orientation[5])
        let normal = simd_normalize(simd_cross(col, row))
        return occupancy.counts.enumerated().reduce(0) { total, item in
            let depth = abs(simd_dot(normal, frameBoundary(geometry, item.offset + 1)
                                     - frameBoundary(geometry, item.offset)))
            return total + Double(item.element) * areaMm2 * depth / 1000
        }
    }

    public static func extract(segment: DicomSEGSegment, geometry: DicomSEGGeometry) -> ROISurfaceMesh {
        extract(segment: segment, geometry: geometry, within: Occupancy(segment, geometry))
    }

    private static func extract(segment: DicomSEGSegment, geometry: DicomSEGGeometry, within occupancy: Occupancy) -> ROISurfaceMesh {
        var indexOf: [Corner: Int] = [:]
        var vertices: [SIMD3<Double>] = []
        var faces: [(Int, Int, Int)] = []

        func vertex(_ corner: Corner) -> Int {
            if let existing = indexOf[corner] { return existing }
            vertices.append(Self.corner(geometry: geometry, column: corner.i, row: corner.j, frame: corner.k))
            let index = vertices.count - 1
            indexOf[corner] = index
            return index
        }

        func quad(_ a: Corner, _ b: Corner, _ c: Corner, _ d: Corner) {
            let ia = vertex(a), ib = vertex(b), ic = vertex(c), id = vertex(d)
            faces.append((ia, ib, ic))
            faces.append((ia, ic, id))
        }

        /// Of a frame there is none before the first nor after the last.
        func mask<Result>(_ frame: Int, _ body: (UnsafeRawBufferPointer) -> Result) -> Result {
            guard frame >= 0, frame < geometry.frames, frame < segment.frames.count else { return body(UnsafeRawBufferPointer(start: nil, count: 0)) }
            return segment.frames[frame].withUnsafeBytes(body)
        }

        func occupied(_ mask: UnsafeRawBufferPointer, column: Int, row: Int) -> Bool {
            guard row >= 0, row < geometry.rows, column >= 0, column < geometry.columns else { return false }
            let offset = row * geometry.columns + column
            return offset < mask.count && mask[offset] > 0
        }

        func cover(_ k: Int, _ here: UnsafeRawBufferPointer, before: UnsafeRawBufferPointer, after: UnsafeRawBufferPointer) {
            for j in occupancy.rows {
                for i in occupancy.columns {
                    guard occupied(here, column: i, row: j) else { continue }
                    if !occupied(here, column: i + 1, row: j) {
                        quad(Corner(i: i + 1, j: j, k: k),
                             Corner(i: i + 1, j: j + 1, k: k),
                             Corner(i: i + 1, j: j + 1, k: k + 1),
                             Corner(i: i + 1, j: j, k: k + 1))
                    }
                    if !occupied(here, column: i - 1, row: j) {
                        quad(Corner(i: i, j: j, k: k),
                             Corner(i: i, j: j, k: k + 1),
                             Corner(i: i, j: j + 1, k: k + 1),
                             Corner(i: i, j: j + 1, k: k))
                    }
                    if !occupied(here, column: i, row: j + 1) {
                        quad(Corner(i: i, j: j + 1, k: k),
                             Corner(i: i, j: j + 1, k: k + 1),
                             Corner(i: i + 1, j: j + 1, k: k + 1),
                             Corner(i: i + 1, j: j + 1, k: k))
                    }
                    if !occupied(here, column: i, row: j - 1) {
                        quad(Corner(i: i, j: j, k: k),
                             Corner(i: i + 1, j: j, k: k),
                             Corner(i: i + 1, j: j, k: k + 1),
                             Corner(i: i, j: j, k: k + 1))
                    }
                    if !occupied(after, column: i, row: j) {
                        quad(Corner(i: i, j: j, k: k + 1),
                             Corner(i: i + 1, j: j, k: k + 1),
                             Corner(i: i + 1, j: j + 1, k: k + 1),
                             Corner(i: i, j: j + 1, k: k + 1))
                    }
                    if !occupied(before, column: i, row: j) {
                        quad(Corner(i: i, j: j, k: k),
                             Corner(i: i, j: j + 1, k: k),
                             Corner(i: i + 1, j: j + 1, k: k),
                             Corner(i: i + 1, j: j, k: k))
                    }
                }
            }
        }

        for k in occupancy.frames {
            mask(k - 1) { before in mask(k) { here in mask(k + 1) { after in cover(k, here, before: before, after: after) } } }
        }
        return ROISurfaceMesh(vertices: vertices, faces: faces)
    }

    public static func inspect(_ mesh: ROISurfaceMesh) -> ROISurfaceInspection {
        let faces = mesh.faces.map { [$0.0, $0.1, $0.2] }
        return ROISurfaceAlgorithm.inspectMesh(points: mesh.vertices, faces: faces)
    }

    public static func eulerCharacteristic(_ mesh: ROISurfaceMesh) -> Int {
        var used = Set<Int>()
        var undirected = Set<UInt64>()
        func pack(_ a: Int, _ b: Int) -> UInt64 {
            let lo = UInt64(min(a, b))
            let hi = UInt64(max(a, b))
            return (hi << 32) | lo
        }
        for (a, b, c) in mesh.faces {
            used.insert(a); used.insert(b); used.insert(c)
            undirected.insert(pack(a, b))
            undirected.insert(pack(b, c))
            undirected.insert(pack(c, a))
        }
        return used.count - undirected.count + mesh.faces.count
    }

    public static func isSpherical(_ mesh: ROISurfaceMesh) -> Bool {
        let inspection = inspect(mesh)
        return inspection.closed && inspection.componentCount == 1 && eulerCharacteristic(mesh) == 2
    }

    /// Weld coincident vertices. Never adds caps or joins disconnected components.
    public static func refine(_ mesh: ROISurfaceMesh, keeping landmarks: [SIMD3<Double>] = []) -> ROISurfaceMesh {
        _ = landmarks
        if simplificationForcesSphericalTopology {
            return mesh
        }
        var indexOf: [String: Int] = [:]
        var vertices: [SIMD3<Double>] = []
        var remap: [Int] = Array(repeating: 0, count: mesh.vertices.count)
        for (old, point) in mesh.vertices.enumerated() {
            let key = String(format: "%.9f,%.9f,%.9f", point.x, point.y, point.z)
            if let existing = indexOf[key] {
                remap[old] = existing
            } else {
                remap[old] = vertices.count
                indexOf[key] = vertices.count
                vertices.append(point)
            }
        }
        let faces = mesh.faces.map { (remap[$0.0], remap[$0.1], remap[$0.2]) }
        return ROISurfaceMesh(vertices: vertices, faces: faces)
    }

    public static func volumeIsCoherent(meshCm3: Double, maskCm3: Double) -> Bool {
        guard meshCm3.isFinite, maskCm3.isFinite else { return false }
        let scale = max(abs(maskCm3), abs(meshCm3), 1e-9)
        return abs(meshCm3 - maskCm3) <= volumeToleranceFraction * scale
    }

    public static func overlay(segment: DicomSEGSegment, geometry: DicomSEGGeometry,
                              opacity: Double = 1.0,
                              pinnedLandmarks: [SIMD3<Double>] = []) -> HorosSEGSurfaceOverlay {
        // Its vertices are the corners of the voxels, each made once: there is none to weld.
        let occupancy = Occupancy(segment, geometry)
        let mesh = extract(segment: segment, geometry: geometry, within: occupancy)
        let maskVolume = maskVolumeCm3(occupancy, geometry: geometry)
        return HorosSEGSurfaceOverlay(
            segmentNumber: segment.number,
            trackingUID: segment.trackingUID,
            name: segment.label,
            color: segment.color,
            opacity: opacity,
            visible: segment.visible,
            mesh: mesh,
            transfer: HorosSEGSurfaceMesh(mesh: mesh, maskVolumeCm3: maskVolume),
            inspection: inspect(mesh),
            maskVolumeCm3: maskVolume,
            pinnedLandmarks: pinnedLandmarks)
    }

    /// DICOM positions locate sample centres. Mesh boundaries are halfway
    /// between adjacent planes; edge planes extend by half the nearest spacing.
    private static func frameBoundary(_ geometry: DicomSEGGeometry, _ k: Int) -> SIMD3<Double> {
        func origin(_ index: Int) -> SIMD3<Double> {
            let p = geometry.frameOrigin(index)
            return SIMD3(p[0], p[1], p[2])
        }
        if geometry.frames > 1 {
            if k <= 0 { return origin(0) - (origin(1) - origin(0)) / 2 }
            if k >= geometry.frames {
                return origin(geometry.frames - 1)
                    + (origin(geometry.frames - 1) - origin(geometry.frames - 2)) / 2
            }
            return (origin(k - 1) + origin(k)) / 2
        }
        let col = SIMD3(geometry.orientation[0], geometry.orientation[1], geometry.orientation[2])
        let row = SIMD3(geometry.orientation[3], geometry.orientation[4], geometry.orientation[5])
        return origin(0) + simd_normalize(simd_cross(col, row))
            * (Double(k) - 0.5) * geometry.sliceThickness
    }

    private static func corner(geometry: DicomSEGGeometry, column i: Int, row j: Int, frame k: Int) -> SIMD3<Double> {
        let col = SIMD3(geometry.orientation[0], geometry.orientation[1], geometry.orientation[2])
        let row = SIMD3(geometry.orientation[3], geometry.orientation[4], geometry.orientation[5])
        return frameBoundary(geometry, k)
            + col * ((Double(i) - 0.5) * geometry.spacingCol)
            + row * ((Double(j) - 0.5) * geometry.spacingRow)
    }

    /// Legacy rasterized ROI masks use the same extractor as SEG. Coordinates
    /// stay in the viewer's local frame; its existing actor transform is retained.
    @objc(meshForBinaryFrames:rows:columns:spacingX:spacingY:frameOffsets:singleFrameThickness:)
    public static func mesh(binaryFrames: [Data], rows: Int, columns: Int,
                            spacingX: Double, spacingY: Double, frameOffsets: [NSNumber],
                            singleFrameThickness: Double) -> HorosSEGSurfaceMesh? {
        guard rows > 0, columns > 0, rows <= Int.max / columns,
              !binaryFrames.isEmpty, binaryFrames.count == frameOffsets.count,
              binaryFrames.allSatisfy({ $0.count == rows * columns }),
              spacingX.isFinite, spacingY.isFinite, spacingX > 0, spacingY > 0,
              frameOffsets.allSatisfy({ $0.doubleValue.isFinite }),
              singleFrameThickness.isFinite, singleFrameThickness > 0 else { return nil }
        let offsets = frameOffsets.map(\.doubleValue)
        if offsets.count > 1 {
            let increasing = offsets[1] > offsets[0]
            guard zip(offsets, offsets.dropFirst()).allSatisfy({
                increasing ? $0 < $1 : $0 > $1
            }) else { return nil }
        }
        let geometry = DicomSEGGeometry(
            rows: rows, columns: columns, frames: binaryFrames.count,
            spacingRow: spacingY, spacingCol: spacingX, sliceThickness: singleFrameThickness,
            origin: [0, 0, offsets[0]], orientation: [1, 0, 0, 0, 1, 0],
            frameOfReferenceUID: "", frameOrigins: offsets.map { [0, 0, $0] })
        let segment = DicomSEGSegment(
            number: 1, label: "", trackingUID: "", color: (1, 1, 1), visible: true,
            kind: .binary, algorithm: "MANUAL", provenance: "legacy-roi-raster",
            referencedSOPInstanceUIDs: [], frames: binaryFrames, maximumFractionalValue: 1)
        let occupancy = Occupancy(segment, geometry)
        return HorosSEGSurfaceMesh(mesh: extract(segment: segment, geometry: geometry, within: occupancy),
                                  maskVolumeCm3: maskVolumeCm3(occupancy, geometry: geometry))
    }

}

/// The planes the surfaces and volumes of a segmentation are computed on: its
/// own and, where it leaves slices out between two of them or has a single
/// one, empty ones.
///
/// An object may omit the frames in which it has no segment (PS 3.3 C.8.20.2).
/// `HorosSEGSurface` puts the boundary of two planes halfway between them, as
/// between neighbouring slices whatever their spacing, so a plane next to an
/// omitted slice would grow to the middle of the gap. An empty plane beside
/// each edge of a gap gives it its own boundary; the slices further in the gap
/// would change nothing, and are not made. For the same reason a single plane
/// goes between two empty ones, on the slices next to its own: it is as deep
/// as the slices are apart, which their thickness is not where they overlap.
struct HorosSEGSurfacePlanes {
    /// The geometry with the empty planes.
    let geometry: DicomSEGGeometry
    /// For each plane of `geometry`, the segmentation's own; nil for an empty one.
    private let own: [Int?]

    /// `sliceOrigins` are the positions of the slices of the series the
    /// segmentation is shown on. The slices omitted are read from them when
    /// every plane of the segmentation is on one, and otherwise deduced from
    /// the distance between its slices. A single plane that is on none has
    /// nothing to deduce it from, and keeps the Slice Thickness.
    init(_ geometry: DicomSEGGeometry, sliceOrigins: [[Double]] = []) {
        let axes = geometry.orientation
        guard geometry.frames > 0, geometry.frameOrigins.count == geometry.frames, axes.count == 6,
              geometry.frameOrigins.allSatisfy({ $0.count == 3 }) else {
            self.geometry = geometry
            own = Array(0..<max(0, geometry.frames))
            return
        }
        let normal = simd_normalize(simd_cross(SIMD3(axes[0], axes[1], axes[2]), SIMD3(axes[3], axes[4], axes[5])))
        func position(_ origin: [Double]) -> Double { simd_dot(SIMD3(origin[0], origin[1], origin[2]), normal) }
        let positions = geometry.frameOrigins.map(position)
        let shown = sliceOrigins.filter { $0.count == 3 && $0.allSatisfy(\.isFinite) }
        let slices = shown.map(position)
        let onSlices = positions.allSatisfy { plane in slices.contains { abs($0 - plane) <= Self.tolerance } }
        let step = Self.step(of: positions, in: geometry)

        var origins = [geometry.frameOrigins[0]], own: [Int?] = [0]
        if geometry.frames == 1, let slice = shown.first(where: { abs(position($0) - positions[0]) <= Self.tolerance }) {
            // Slices across the plane, and not along it, are not its neighbours.
            let steps = shown.map { SIMD3($0[0] - slice[0], $0[1] - slice[1], $0[2] - slice[2]) }
                .filter { abs(simd_dot($0, normal)) > max(Self.tolerance, simd_length($0) / 2) }.map { simd_dot($0, normal) }
            func empty(_ step: Double) -> [Double] { (0..<3).map { origins[0][$0] + normal[$0] * step } }
            let before = steps.filter { $0 < 0 }.max().map(empty), after = steps.filter { $0 > 0 }.min().map(empty)
            if let before { origins.insert(before, at: 0); own.insert(nil, at: 0) }
            if let after { origins.append(after); own.append(nil) }
        }
        for next in 1..<geometry.frames {
            let start = positions[next - 1], gap = positions[next] - start
            // Where the omitted slices next to each plane are, as parts of the gap.
            var omitted: [Double] = []
            if onSlices {
                let within = slices.map { ($0 - start) / gap }.filter {
                    $0 * abs(gap) > Self.tolerance && (1 - $0) * abs(gap) > Self.tolerance
                }
                if let first = within.min(), let last = within.max() { omitted = [first, last] }
            } else if let step, abs(gap) > 1.5 * step {
                let intervals = max(2, (abs(gap) / step).rounded())
                omitted = [1 / intervals, 1 - 1 / intervals]
            }
            if omitted.count == 2, (omitted[1] - omitted[0]) * abs(gap) <= Self.tolerance { omitted.removeLast() }
            for part in omitted {
                origins.append(zip(geometry.frameOrigins[next - 1], geometry.frameOrigins[next]).map { $0 + ($1 - $0) * part })
                own.append(nil)
            }
            origins.append(geometry.frameOrigins[next])
            own.append(next)
        }
        var filled = geometry
        filled.frameOrigins = origins
        filled.frames = origins.count
        self.geometry = filled
        self.own = own
    }

    /// `segment` on these planes.
    func fill(_ segment: DicomSEGSegment) -> DicomSEGSegment {
        guard own.contains(nil) else { return segment }
        let empty = Data(repeating: 0, count: geometry.rows * geometry.columns)
        var filled = segment
        filled.frames = own.map { plane in
            guard let plane, plane < segment.frames.count else { return empty }
            return segment.frames[plane]
        }
        return filled
    }

    /// Two positions this close, in mm, are one: that of the codec's frames.
    private static let tolerance = 0.05

    /// The distance between consecutive slices: the one stated or else the
    /// Slice Thickness, unless the closest planes are less than twice as far
    /// apart. No slice was left out between those, so theirs is the distance:
    /// slices overlap or are spaced out.
    private static func step(of positions: [Double], in geometry: DicomSEGGeometry) -> Double? {
        let stated = geometry.spacingBetweenSlices.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? geometry.sliceThickness
        guard stated.isFinite, stated > 0 else { return nil }
        let closest = zip(positions, positions.dropFirst()).map { abs($1 - $0) }.min() ?? stated
        return closest > 0 && closest < 2 * stated ? closest : stated
    }
}

/// Surfaces for every segment in a store. Presentation (opacity, pinned
/// landmarks) is keyed by tracking UID so store commands stay the source of
/// name, colour, visibility, duplication and deletion.
@objc(HorosSEGSurfaceSet)
public final class HorosSEGSurfaceSet: NSObject {
    public private(set) var overlays: [HorosSEGSurfaceOverlay] = []
    private weak var store: DicomSEGStore?
    private var landmarks: [String: [SIMD3<Double>]] = [:]
    private var sourceMasks: [String: [Data]] = [:]
    private var geometry: DicomSEGGeometry?
    private let sliceOrigins: [[Double]]

    /// `sliceOrigins`: see `HorosSEGSurfacePlanes`. `made` are the surfaces of
    /// the store's segments when they were made already, for these origins.
    public init(store: DicomSEGStore, sliceOrigins: [[Double]] = [], made: [HorosSEGSurfaceOverlay] = []) {
        self.store = store
        self.sliceOrigins = sliceOrigins
        super.init()
        if !made.isEmpty { keep(made, of: store) }
        reload(from: store)
    }

    /// The surfaces shown and the masks they were made of.
    private func keep(_ surfaces: [HorosSEGSurfaceOverlay], of store: DicomSEGStore) {
        overlays = surfaces
        geometry = store.document.geometry
        sourceMasks = Dictionary(store.document.segments.map { ($0.trackingUID, $0.frames) },
                                 uniquingKeysWith: { first, _ in first })
    }

    public func overlay(segment number: UInt16) -> HorosSEGSurfaceOverlay? {
        overlays.first { $0.segmentNumber == number }
    }

    public func setOpacity(_ opacity: Double, trackingUID: String) {
        guard let store, let segment = store.document.segments.first(where: { $0.trackingUID == trackingUID }) else { return }
        store.setOpacity(opacity, segment: segment.number)
    }

    public func pinLandmark(_ point: SIMD3<Double>, trackingUID: String) {
        var current = landmarks[trackingUID] ?? []
        current.append(point)
        landmarks[trackingUID] = current
    }

    public func reload(from store: DicomSEGStore) {
        self.store = store
        let previous = Dictionary(overlays.map { ($0.trackingUID, $0) }, uniquingKeysWith: { first, _ in first })
        let sameGeometry = geometry == store.document.geometry
        /// The surface already made of the masks of `segment`: its own, or, for
        /// a duplicate, that of the segment whose masks it still shares.
        func made(_ segment: DicomSEGSegment) -> HorosSEGSurfaceOverlay? {
            guard sameGeometry else { return nil }
            if let own = previous[segment.trackingUID] { return sourceMasks[segment.trackingUID] == segment.frames ? own : nil }
            let masks = segment.frames.withUnsafeBufferPointer(\.baseAddress)
            return sourceMasks.first { $0.value.withUnsafeBufferPointer(\.baseAddress) == masks }.flatMap { previous[$0.key] }
        }
        lazy var planes = HorosSEGSurfacePlanes(store.document.geometry, sliceOrigins: sliceOrigins)
        keep(store.document.segments.map { segment in
            if var overlay = made(segment) {
                overlay.trackingUID = segment.trackingUID
                overlay.segmentNumber = segment.number; overlay.name = segment.label
                overlay.color = segment.color; overlay.visible = segment.visible
                overlay.opacity = store.opacity(segment: segment.number)
                overlay.pinnedLandmarks = landmarks[segment.trackingUID] ?? []
                return overlay
            }
            return HorosSEGSurface.overlay(
                segment: planes.fill(segment), geometry: planes.geometry,
                opacity: store.opacity(segment: segment.number),
                pinnedLandmarks: landmarks[segment.trackingUID] ?? [])
        }, of: store)
    }
}

/// Immutable transfer to VTK, retaining double precision and original topology.
/// Buffers contain native-endian xyz Double triples and UInt64 triangle indices.
@objc(HorosSEGSurfaceMesh)
public final class HorosSEGSurfaceMesh: NSObject {
    @objc public let vertices: Data
    @objc public let triangles: Data
    @objc public let maskVolumeCm3: Double
    @objc public let meshVolumeCm3: Double
    @objc public let closed: Bool

    public init(mesh: ROISurfaceMesh, maskVolumeCm3: Double) {
        let positions = mesh.vertices.flatMap { [$0.x, $0.y, $0.z] }
        let indices = mesh.faces.flatMap { [UInt64($0.0), UInt64($0.1), UInt64($0.2)] }
        vertices = positions.withUnsafeBytes { Data($0) }
        triangles = indices.withUnsafeBytes { Data($0) }
        self.maskVolumeCm3 = maskVolumeCm3
        closed = ROISurfaceAlgorithm.isClosed(mesh)
        meshVolumeCm3 = ROISurfaceAlgorithm.volumeCm3(mesh) ?? 0
        super.init()
    }
}
