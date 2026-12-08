//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import simd

// A measurement drawn on a reconstructed plane belongs to that plane: the view
// of the plane takes it off the screen when the plane moves, and shows it again
// when the plane comes back. These are the rules of that, without the view and
// without the measurement's class: where a plane is in the patient, when two
// planes are the same one, how a point of one is found on the other, and what
// is kept meanwhile.

/// Where a reconstructed plane is in the patient.
public struct PlaneInPatient: Equatable, Sendable {
    /// The direction of the image's rows, of its columns and the plane's
    /// normal, of length 1.
    public let row: SIMD3<Double>
    public let column: SIMD3<Double>
    public let normal: SIMD3<Double>
    /// Where the plane is along its normal, in mm of the patient: the place
    /// measurements are kept by. It is the image's, taken at the middle of
    /// the slab, which stays where it is when only the slab's thickness
    /// changes. The camera's position does not serve: it is in the units of
    /// the rendered volume, not in mm, and moves with the thickness.
    public let place: Double
    /// How far along the normal the image is: where its points are in the
    /// patient, besides their place on the rows and the columns.
    public let depth: Double
    /// The thickness of the slab the plane shows, in mm.
    public let slabThickness: Double

    /// The sum of the magnitudes of the three components of the normals'
    /// cross product below which two planes are parallel: the sine of their
    /// angle, about 0.06 degrees. Float cosines of a plane turned away and
    /// back differ by a ten-thousandth of that, on any axis.
    public static let parallelMargin = 0.001

    /// The sine of the turn of the rows inside the plane below which the two
    /// images have the same axes: 0.01 degrees.
    public static let axesMargin = 1.75e-4

    /// `cosines` are the 9 of the image (rows, columns, normal) and
    /// `imageOrigin`, in mm, has 3 values. nil when a value is not finite or
    /// a direction has no length: such a plane is nowhere.
    public init?(cosines: [Double], imageOrigin: [Double], slabThickness: Double) {
        guard cosines.count >= 9, imageOrigin.count >= 3 else { return nil }
        func unit(_ i: Int) -> SIMD3<Double>? {
            let v = SIMD3(cosines[i], cosines[i + 1], cosines[i + 2])
            let length = simd_length(v)
            guard length.isFinite, length > 0 else { return nil }
            return v / length
        }
        let origin = SIMD3(imageOrigin[0], imageOrigin[1], imageOrigin[2])
        guard let row = unit(0), let column = unit(3), let normal = unit(6),
              origin.x.isFinite, origin.y.isFinite, origin.z.isFinite else { return nil }
        self.row = row
        self.column = column
        self.normal = normal
        self.depth = simd_dot(origin, normal)
        self.place = self.depth
        self.slabThickness = slabThickness
    }

    private init(row: SIMD3<Double>, column: SIMD3<Double>, normal: SIMD3<Double>, place: Double, depth: Double,
                 slabThickness: Double) {
        self.row = row
        self.column = column
        self.normal = normal
        self.place = place
        self.depth = depth
        self.slabThickness = slabThickness
    }

    /// This plane's image, placed along the normal where `first` is. A
    /// measurement is shown by planes up to half a slab from the one it was
    /// drawn on, and leaves the screen from one of them: kept with that one,
    /// it would be a little further from its own at each return.
    public func anchored(at first: PlaneInPatient) -> PlaneInPatient {
        return PlaneInPatient(row: row, column: column, normal: normal, place: place + offset(of: first), depth: depth,
                              slabThickness: slabThickness)
    }

    /// The plane's distance from the patient's origin, along its normal and
    /// with its sign: with the normal and the slab's thickness, the plane's key.
    public var distance: Double {
        return place
    }

    /// Whether the two planes are parallel, whichever way their normals
    /// point: a plane seen from behind is the same plane, mirrored.
    public func isParallel(to other: PlaneInPatient) -> Bool {
        let cross = simd_cross(normal, other.normal)
        return abs(cross.x) + abs(cross.y) + abs(cross.z) < PlaneInPatient.parallelMargin
    }

    /// How far `other` is from this plane along this plane's normal, in mm
    /// and with its sign. The normal of a parallel plane may point the other
    /// way, and its place is then counted the other way too.
    public func offset(of other: PlaneInPatient) -> Double {
        return other.place * simd_dot(other.normal, normal) - place
    }

    /// Whether this plane, the one on screen, shows what was drawn on `kept`:
    /// the two are parallel and `kept` is less than half this slab's thickness
    /// away. The thickness is the one on screen: what was drawn on a slab of
    /// another thickness comes back where the plane's position does, and a
    /// thick slab shows what was drawn on the planes inside it.
    public func shows(_ kept: PlaneInPatient) -> Bool {
        return isParallel(to: kept) && abs(offset(of: kept)) < slabThickness / 2
    }

    /// The place on the rows and the columns, in mm, of a point of the patient
    /// projected on the plane.
    public func inPlane(_ patient: SIMD3<Double>) -> SIMD2<Double> {
        return SIMD2(simd_dot(patient, row), simd_dot(patient, column))
    }

    /// The point of the patient at a place on the rows and the columns.
    public func patient(_ inPlane: SIMD2<Double>) -> SIMD3<Double> {
        return inPlane.x * row + inPlane.y * column + depth * normal
    }

    /// Whether `kept`'s image has this one's axes: rows and columns the same
    /// way, neither turned inside the plane nor mirrored. Its points then
    /// only move and scale on this image; otherwise each is placed again.
    public func keepsAxes(of kept: PlaneInPatient) -> Bool {
        return simd_dot(kept.row, row) > 0 && simd_dot(kept.column, column) > 0
            && abs(simd_dot(kept.row, column)) < PlaneInPatient.axesMargin
            && abs(simd_dot(kept.column, row)) < PlaneInPatient.axesMargin
    }

    /// How far `kept`'s places on the rows and the columns are from this
    /// plane's, for images of the same axes: nothing between planes exactly
    /// parallel, the lean of one on the other otherwise.
    public func inPlaneShift(of kept: PlaneInPatient) -> SIMD2<Double> {
        return inPlane(kept.patient(.zero))
    }
}

/// The pixels of a plane's image: where pixel (0, 0) is on the rows and the
/// columns, in mm, and the size of a pixel.
public struct PlanePixelGrid: Equatable, Sendable {
    public let origin: SIMD2<Double>
    public let spacing: SIMD2<Double>

    /// nil for a pixel without a size, or a value that is not finite.
    public init?(origin: SIMD2<Double>, spacing: SIMD2<Double>) {
        guard origin.x.isFinite, origin.y.isFinite, spacing.x.isFinite, spacing.y.isFinite,
              spacing.x > 0, spacing.y > 0 else { return nil }
        self.origin = origin
        self.spacing = spacing
    }

    public func inPlane(_ pixel: SIMD2<Double>) -> SIMD2<Double> {
        return origin + pixel * spacing
    }

    public func pixel(_ inPlane: SIMD2<Double>) -> SIMD2<Double> {
        return (inPlane - origin) / spacing
    }
}

/// A point drawn on the image of one plane, found on the image of another:
/// through its place in the patient, projected on the plane that shows it now.
public struct PlaneReprojection: Sendable {
    public let kept: PlaneInPatient
    public let keptGrid: PlanePixelGrid
    public let shown: PlaneInPatient
    public let shownGrid: PlanePixelGrid

    public init(from kept: PlaneInPatient, grid keptGrid: PlanePixelGrid, to shown: PlaneInPatient, grid shownGrid: PlanePixelGrid) {
        self.kept = kept
        self.keptGrid = keptGrid
        self.shown = shown
        self.shownGrid = shownGrid
    }

    /// The point of the patient under a pixel of the kept image.
    public func patient(_ pixel: SIMD2<Double>) -> SIMD3<Double> {
        return kept.patient(keptGrid.inPlane(pixel))
    }

    /// The pixel of the shown image over the same point of the patient.
    public func pixel(_ pixel: SIMD2<Double>) -> SIMD2<Double> {
        return shownGrid.pixel(shown.inPlane(patient(pixel)))
    }

    /// Whether one of the pixels lands inside an image of this size.
    public func lands(_ pixels: [SIMD2<Double>], inWidth width: Double, height: Double) -> Bool {
        return pixels.contains { point in
            let landed = pixel(point)
            return landed.x >= 0 && landed.y >= 0 && landed.x <= width && landed.y <= height
        }
    }
}

/// What a plane's view keeps of the measurements it took off the screen, each
/// with the plane it was drawn on, for as long as the volume is the same.
/// Only in memory: nothing here is written with the series.
public struct PlaneMeasurementShelf<Item, Volume: Equatable> {
    public struct Entry {
        public let item: Item
        public let plane: PlaneInPatient
    }

    public private(set) var entries: [Entry] = []
    public private(set) var volume: Volume?

    public init() {}

    public var isEmpty: Bool {
        return entries.isEmpty
    }

    /// Tells the volume the planes cut now. Another volume, or another time
    /// of a 4D series, empties the shelf: what was drawn belongs to the one
    /// it was drawn on. Answers what left, for the caller to let go.
    @discardableResult
    public mutating func show(_ shown: Volume) -> [Entry] {
        if volume == shown { return [] }
        volume = shown
        return removeAll()
    }

    /// Keeps a measurement that leaves the screen, with the plane it was on.
    /// `first` is the plane it came back from, if it did: while the plane it
    /// leaves still shows that one, it stays where it was first drawn.
    public mutating func keep(_ item: Item, on plane: PlaneInPatient, firstOn first: PlaneInPatient? = nil) {
        if let first, plane.shows(first) {
            entries.append(Entry(item: item, plane: plane.anchored(at: first)))
        } else {
            entries.append(Entry(item: item, plane: plane))
        }
    }

    /// Takes off the shelf what `plane` shows, in the order it was kept.
    /// `returns` can leave an entry on the shelf for a later plane: one that
    /// cannot be placed on this image.
    public mutating func take(shownOn plane: PlaneInPatient, where returns: (Entry) -> Bool = { _ in true }) -> [Entry] {
        var taken: [Entry] = []
        var left: [Entry] = []
        for entry in entries {
            if plane.shows(entry.plane) && returns(entry) {
                taken.append(entry)
            } else {
                left.append(entry)
            }
        }
        entries = left
        return taken
    }

    /// Forgets the measurements that match: those put back on the screen by
    /// other means, which must not come back a second time.
    @discardableResult
    public mutating func forget(where matches: (Item) -> Bool) -> [Entry] {
        var forgotten: [Entry] = []
        var left: [Entry] = []
        for entry in entries {
            if matches(entry.item) {
                forgotten.append(entry)
            } else {
                left.append(entry)
            }
        }
        entries = left
        return forgotten
    }

    /// Empties the shelf: the window closes, or its measurements are all deleted.
    @discardableResult
    public mutating func removeAll() -> [Entry] {
        let all = entries
        entries = []
        return all
    }
}
