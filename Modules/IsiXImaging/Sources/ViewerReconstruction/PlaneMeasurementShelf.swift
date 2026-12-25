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
    /// The middle of a section across a curve, in the patient: its place. nil
    /// for a plane that is not a section. A section leans as it goes along
    /// its curve, and its distance from the patient's origin says nothing.
    public private(set) var middle: SIMD3<Double>?
    /// The section a measurement was drawn on, by its middle and its normal,
    /// when this one, near it, is the last that showed it.
    private var drawnOn: DrawnOn?

    private struct DrawnOn: Equatable, Sendable {
        let middle: SIMD3<Double>, normal: SIMD3<Double>
    }

    /// The sum of the magnitudes of the three components of the normals'
    /// cross product below which two planes are parallel: the sine of their
    /// angle, about 0.06 degrees. Float cosines of a plane turned away and
    /// back differ by a ten-thousandth of that, on any axis.
    public static let parallelMargin = 0.001

    /// The sine of the turn of the rows inside the plane below which the two
    /// images have the same axes: 0.01 degrees.
    public static let axesMargin = 1.75e-4

    /// The cosine of the lean between two sections of a curve that show the
    /// same measurements: 10 degrees, half a millimeter along a curve of a
    /// radius of 3 mm. A length on one is within 1.5 % of its projection on
    /// the other.
    static let sectionLean = cos(10 * Double.pi / 180)

    /// The sine of the turn inside the section, half a degree, that is taken
    /// for the curve's own torsion when the section moved along it. In place,
    /// any turn is the user's.
    static let sectionTorsion = 0.0087

    /// The thickness given to a section of a curve, which has none: 1 mm, or
    /// the smallest spacing of the volume when it is larger. The sections
    /// less than half of it away show what was drawn on one.
    public static func sectionThickness(smallestSpacing: Double) -> Double {
        return smallestSpacing.isFinite ? max(1, smallestSpacing) : 1
    }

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

    /// This plane as the section of a curve about `middle`, a point of it.
    public func section(about middle: SIMD3<Double>) -> PlaneInPatient {
        var section = self
        section.middle = middle
        section.drawnOn = nil
        return section
    }

    /// The section's image laid on `other`, a section near it: leaned, by the
    /// least turn, until the two are parallel, so that lengths and areas stay
    /// as they are, and brought there along the direction halfway between
    /// their normals. From one point of a curve to another it stays as far
    /// from the curve, and it comes back exactly, which a projection on each
    /// plane does not. `shift` is how far the places on the rows and the
    /// columns went, in mm. A plane that is not a section stays as it is.
    public func laid(on other: PlaneInPatient) -> (plane: PlaneInPatient, shift: SIMD2<Double>) {
        guard let middle, let otherMiddle = other.middle, simd_dot(normal, other.normal) > 0 else { return (self, .zero) }
        let lean = simd_quatd(from: normal, to: other.normal)
        var row = lean.act(self.row), column = lean.act(self.column)
        if simd_distance(middle, otherMiddle) > 1e-6, simd_dot(row, other.row) > 0, simd_dot(column, other.column) > 0,
           abs(simd_dot(row, other.column)) < PlaneInPatient.sectionTorsion, abs(simd_dot(column, other.row)) < PlaneInPatient.sectionTorsion {
            (row, column) = (other.row, other.column)
        }
        let halfway = simd_normalize(normal + other.normal), apart = middle - otherMiddle, along = simd_dot(apart, halfway)
        let laidMiddle = otherMiddle + simd_quatd(from: halfway, to: other.normal).act(apart - along * halfway) + along * other.normal
        let depth = simd_dot(laidMiddle, other.normal)
        var plane = PlaneInPatient(row: row, column: column, normal: other.normal, place: depth, depth: depth, slabThickness: slabThickness)
        plane.middle = laidMiddle
        plane.drawnOn = origin
        return (plane, plane.inPlane(laidMiddle) - inPlane(middle))
    }

    /// This plane's image, placed along the normal where `first` is. A
    /// measurement is shown by planes up to half a slab from the one it was
    /// drawn on, and leaves the screen from one of them: kept with that one,
    /// it would be a little further from its own at each return.
    public func anchored(at first: PlaneInPatient) -> PlaneInPatient {
        if middle != nil, let origin = first.origin {
            var plane = self
            plane.drawnOn = origin
            return plane
        }
        return PlaneInPatient(row: row, column: column, normal: normal, place: place + offset(of: first), depth: depth,
                              slabThickness: slabThickness)
    }

    /// The section measurements of this one were drawn on.
    private var origin: DrawnOn? {
        return drawnOn ?? middle.map { DrawnOn(middle: $0, normal: normal) }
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
    /// thick slab shows what was drawn on the planes inside it. Two sections
    /// of a curve may lean, and the middle of each is as near the other.
    public func shows(_ kept: PlaneInPatient) -> Bool {
        if let middle, let drawn = kept.origin {
            let apart = drawn.middle - middle
            return simd_dot(normal, drawn.normal) > PlaneInPatient.sectionLean && abs(simd_dot(apart, normal)) < slabThickness / 2
                && abs(simd_dot(apart, drawn.normal)) < slabThickness / 2
        }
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

    /// Whether `image`, of another plane, has this one's axes: rows and columns the same
    /// way, neither turned inside the plane nor mirrored. Its points then
    /// only move and scale on this image; otherwise each is placed again.
    public func keepsAxes(of image: PlaneInPatient) -> Bool {
        let kept = image.laid(on: self).plane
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

/// The plane each measurement on screen was drawn on, for as long as it is
/// there. A measurement leaves when the plane on screen no longer shows that
/// one, however small the steps that took it there: judged by the step alone,
/// it went along with a slab scrolled by less than half its thickness at a
/// time, over anatomy nobody measured.
public struct MeasurementAnchors<Item: AnyObject> {
    private struct Anchor {
        weak var item: Item?
        let plane: PlaneInPatient
    }

    private var anchors: [Anchor] = []

    public init() {}

    /// The plane the measurement was drawn on, once the screen's has moved.
    public func plane(of item: Item) -> PlaneInPatient? {
        return anchors.first { $0.item === item }?.plane
    }

    /// The measurement is on screen and was drawn on `plane`.
    public mutating func set(_ plane: PlaneInPatient, for item: Item) {
        anchors.removeAll { $0.item == nil || $0.item === item }
        anchors.append(Anchor(item: item, plane: plane))
    }

    /// Which of the measurements on screen, `items`, leave it as the plane
    /// goes from `previous` to `next`. One without a plane yet was drawn on
    /// `previous`. A plane that is nowhere shows nothing, and what was drawn
    /// on one leaves; so does one that `keepsAxes` says cannot be turned, when
    /// `next` has not the axes of the plane it was drawn on.
    public mutating func leaving(_ items: [Item], from previous: PlaneInPatient?, to next: PlaneInPatient?,
                                 keepsAxes: (Item) -> Bool = { _ in false }) -> [Item] {
        for item in items where plane(of: item) == nil {
            if let previous { set(previous, for: item) }
        }
        return items.filter { item in
            guard let next, let drawn = plane(of: item) else { return true }
            return !next.shows(drawn) || (keepsAxes(item) && !next.keepsAxes(of: drawn))
        }
    }

    /// The measurements left the screen.
    public mutating func forget(_ items: [Item]) {
        anchors.removeAll { anchor in anchor.item == nil || items.contains { $0 === anchor.item } }
    }

    public mutating func removeAll() {
        anchors = []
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
    /// `first` is the plane it was drawn on (MeasurementAnchors), where it
    /// stays, whatever plane showed it last.
    public mutating func keep(_ item: Item, on plane: PlaneInPatient, firstOn first: PlaneInPatient? = nil) {
        if let first, plane.middle != nil || plane.isParallel(to: first) {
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
