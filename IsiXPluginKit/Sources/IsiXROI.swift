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

/// Identifies one ROI of a viewer: the same identifier each time the ROI is
/// read, for as long as it exists.
///
/// In an application that knows the `roi.identity` capability the identifier
/// is also the same after the series is saved and opened again, in the same
/// viewer or another: the application keeps it with the ROI, in the ROIs it
/// saves for the series. A plugin keeps `description` (or `rawValue`) in its
/// own data and makes the identifier again with `init(uuidString:)`. A ROI
/// saved by an application without the capability gets its identifier the
/// first time a plugin is told of it, and keeps it once the series is saved.
/// A copy of a ROI is another ROI, with another identifier. See the README
/// for what does not keep an identifier.
public struct IsiXROIID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID

    @_spi(IsiXHost)
    public init(rawValue: UUID) {
        self.rawValue = rawValue
    }

    /// The identifier whose `description` is `uuidString`, as a plugin kept
    /// it; nil when the text is not one. Needs no capability; a plugin that
    /// relies on identifiers kept across sessions declares `roi.identity`.
    public init?(uuidString: String) {
        guard let value = UUID(uuidString: uuidString) else { return nil }
        self.rawValue = value
    }

    public var description: String { rawValue.uuidString }
}

/// A group of ROIs, as the application's own Group command makes one: the
/// ROIs of a group that lie on one image are selected and moved together by
/// the user. A plugin also uses a group to name the ROIs it made, on any
/// number of images, and to change or remove them together
/// (`IsiXROIQuery.group`). The group is saved with each ROI.
public struct IsiXROIGroup: Hashable, Sendable {
    /// The group's number in the application; 0 is no group.
    public let rawValue: Double

    public init(rawValue: Double) {
        self.rawValue = rawValue
    }

    /// A new group, which no ROI belongs to yet.
    public init() {
        self.rawValue = GroupNumbers.shared.next()
    }

    /// No group. In an update it takes the ROI out of its group; in a query
    /// it names the ROIs that belong to none.
    public static let none = IsiXROIGroup(rawValue: 0)
}

/// The numbers of new groups: the moment each was made, as the application
/// numbers its own, and never the same twice in a process.
private final class GroupNumbers: @unchecked Sendable {
    static let shared = GroupNumbers()
    private let lock = NSLock()
    private var last = 0.0

    func next() -> Double {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSinceReferenceDate
        last = now > last ? now : last.nextUp
        return last
    }
}

public enum IsiXROIKind: Hashable, Sendable {
    case point
    /// A straight measurement between two points.
    case line
    case rectangle
    case oval
    /// A closed polygon.
    case polygon
    /// An open polygon.
    case polyline
    case angle
    case text
    /// A painted mask. Create one with `IsiXROIDraft(mask:)` and request a
    /// copy of its pixels with `IsiXViewer.brushMask(of:)` on supported hosts.
    case brush
    case other
    /// A closed outline drawn freehand. Read only: a plugin neither creates
    /// one nor gives it points. Applications before this case say `other`.
    case pencil
}

/// The colour of a ROI: red, green and blue, each from 0 to 1. The
/// application keeps each component with 16 bits, so a colour read back can
/// differ from the one set by less than 1/65535.
public struct IsiXROIColor: Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Whether each component is a finite number from 0 to 1.
    public var isValid: Bool {
        [red, green, blue].allSatisfy { $0.isFinite && (0...1).contains($0) }
    }
}

/// A ROI, copied when it was read.
public struct IsiXROI: Hashable, Sendable {
    public var id: IsiXROIID
    public var kind: IsiXROIKind
    public var name: String
    public var comment: String
    public var slice: Int
    public var phase: Int
    /// The ROI's points in pixel units of its image. A rectangle and an oval
    /// have two: opposite corners of their bounding box. A text has one, its
    /// middle, in applications that know `roi.attributes` (none before).
    public var points: [IsiXPixelPoint]
    /// The same points in the patient coordinate system, in millimetres.
    public var patientPoints: [IsiXVector3]
    /// Whether the ROI is selected in its viewer.
    public var isSelected: Bool
    /// Whether the viewer shows the ROI's text box, with its name and measurements.
    public var showsTextBox: Bool
    /// The colour the viewer draws the ROI in: a text ROI's text, a brush
    /// ROI's region, the outline of the others. Nil when the application did
    /// not report it.
    public var color: IsiXROIColor?
    /// The opacity the viewer draws the ROI with, from 0 (transparent) to 1.
    /// Nil when the application did not report it.
    public var opacity: Double?
    /// The group the ROI belongs to; nil when it belongs to none, or the
    /// application did not report it.
    public var group: IsiXROIGroup?
    /// Whether the user can neither move, reshape nor delete the ROI. A
    /// hidden ROI is locked.
    public var isLocked = false
    /// Whether the viewer leaves the ROI out of what it draws; the ROI stays
    /// on its image and is saved with it.
    public var isHidden = false

    @_spi(IsiXHost)
    public init(id: IsiXROIID, kind: IsiXROIKind, name: String, comment: String, slice: Int, phase: Int,
                points: [IsiXPixelPoint], patientPoints: [IsiXVector3], isSelected: Bool = false, showsTextBox: Bool = true,
                color: IsiXROIColor?, opacity: Double?, group: IsiXROIGroup?, isLocked: Bool, isHidden: Bool) {
        self.init(id: id, kind: kind, name: name, comment: comment, slice: slice, phase: phase, points: points,
                  patientPoints: patientPoints, isSelected: isSelected, showsTextBox: showsTextBox, color: color, opacity: opacity)
        self.group = group
        self.isLocked = isLocked
        self.isHidden = isHidden
    }

    @_spi(IsiXHost)
    public init(id: IsiXROIID, kind: IsiXROIKind, name: String, comment: String, slice: Int, phase: Int,
                points: [IsiXPixelPoint], patientPoints: [IsiXVector3], isSelected: Bool = false, showsTextBox: Bool = true) {
        self.init(id: id, kind: kind, name: name, comment: comment, slice: slice, phase: phase, points: points,
                  patientPoints: patientPoints, isSelected: isSelected, showsTextBox: showsTextBox, color: nil, opacity: nil)
    }

    @_spi(IsiXHost)
    public init(id: IsiXROIID, kind: IsiXROIKind, name: String, comment: String, slice: Int, phase: Int,
                points: [IsiXPixelPoint], patientPoints: [IsiXVector3], isSelected: Bool = false, showsTextBox: Bool = true,
                color: IsiXROIColor?, opacity: Double?) {
        self.id = id
        self.kind = kind
        self.name = name
        self.comment = comment
        self.slice = slice
        self.phase = phase
        self.points = points
        self.patientPoints = patientPoints
        self.isSelected = isSelected
        self.showsTextBox = showsTextBox
        self.color = color
        self.opacity = opacity
    }
}

/// Changes to an existing ROI, for `IsiXViewer.updateROI(_:_:)`. A property
/// left nil keeps its value.
public struct IsiXROIUpdate: Hashable, Sendable {
    /// The new points, in pixel units, as many as the ROI's kind takes (see
    /// `IsiXROIDraft`). A rectangle or an oval given `.polygon` as `kind`
    /// becomes the closed polygon of these points, as when the application
    /// rotates one; no other change of kind is accepted.
    public var points: [IsiXPixelPoint]?
    public var kind: IsiXROIKind?
    public var name: String?
    public var comment: String?
    /// Selects or deselects the ROI; other ROIs keep their selection.
    public var isSelected: Bool?
    public var showsTextBox: Bool?
    /// The new colour. Needs the `roi.color` capability.
    public var color: IsiXROIColor?
    /// The new opacity, from 0 (transparent) to 1. Needs the `roi.color`
    /// capability.
    public var opacity: Double?
    /// The group the ROI joins; `IsiXROIGroup.none` takes it out of its
    /// group. Needs the `roi.attributes` capability.
    public var group: IsiXROIGroup?
    /// Locks or unlocks the ROI for the user. A plugin changes a locked ROI
    /// as any other, except its points. Needs the `roi.attributes` capability.
    public var isLocked: Bool?
    /// Hides or shows the ROI. Needs the `roi.attributes` capability.
    public var isHidden: Bool?

    // Kept for plugins built against a kit without colour and opacity, and
    // against one without group, lock and hidden state; the last initializer
    // takes the arguments of both and those three.
    @_disfavoredOverload
    public init(points: [IsiXPixelPoint]? = nil, kind: IsiXROIKind? = nil, name: String? = nil, comment: String? = nil,
                isSelected: Bool? = nil, showsTextBox: Bool? = nil) {
        self.init(points: points, kind: kind, name: name, comment: comment, isSelected: isSelected,
                  showsTextBox: showsTextBox, color: nil, opacity: nil)
    }

    @_disfavoredOverload
    public init(points: [IsiXPixelPoint]? = nil, kind: IsiXROIKind? = nil, name: String? = nil, comment: String? = nil,
                isSelected: Bool? = nil, showsTextBox: Bool? = nil, color: IsiXROIColor? = nil, opacity: Double? = nil) {
        self.init(points: points, kind: kind, name: name, comment: comment, isSelected: isSelected, showsTextBox: showsTextBox,
                  color: color, opacity: opacity, group: nil, isLocked: nil, isHidden: nil)
    }

    public init(points: [IsiXPixelPoint]? = nil, kind: IsiXROIKind? = nil, name: String? = nil, comment: String? = nil,
                isSelected: Bool? = nil, showsTextBox: Bool? = nil, color: IsiXROIColor? = nil, opacity: Double? = nil,
                group: IsiXROIGroup? = nil, isLocked: Bool? = nil, isHidden: Bool? = nil) {
        self.points = points
        self.kind = kind
        self.name = name
        self.comment = comment
        self.isSelected = isSelected
        self.showsTextBox = showsTextBox
        self.color = color
        self.opacity = opacity
        self.group = group
        self.isLocked = isLocked
        self.isHidden = isHidden
    }
}

/// Which ROIs of a viewer a call applies to, on every image and phase of
/// its series: `IsiXViewer.rois(matching:)`, `updateROIs(matching:_:)` and
/// `removeROIs(matching:)`. Every criterion given must hold; one left nil
/// holds for every ROI, so a query without any names all the ROIs of the
/// viewer.
public struct IsiXROIQuery: Hashable, Sendable {
    /// These ROIs, by identifier.
    public var ids: Set<IsiXROIID>?
    /// The ROIs of this group; `IsiXROIGroup.none` names those of no group.
    public var group: IsiXROIGroup?
    /// The ROIs with exactly this name.
    public var name: String?
    /// The ROIs whose name begins with this text.
    public var namePrefix: String?
    public var kinds: Set<IsiXROIKind>?
    /// The ROIs on these slices.
    public var slices: ClosedRange<Int>?
    /// The ROIs of this phase.
    public var phase: Int?
    public var isLocked: Bool?
    public var isHidden: Bool?

    public init(ids: Set<IsiXROIID>? = nil, group: IsiXROIGroup? = nil, name: String? = nil, namePrefix: String? = nil,
                kinds: Set<IsiXROIKind>? = nil, slices: ClosedRange<Int>? = nil, phase: Int? = nil,
                isLocked: Bool? = nil, isHidden: Bool? = nil) {
        self.ids = ids
        self.group = group
        self.name = name
        self.namePrefix = namePrefix
        self.kinds = kinds
        self.slices = slices
        self.phase = phase
        self.isLocked = isLocked
        self.isHidden = isHidden
    }

    /// Every ROI of the viewer.
    public static let all = IsiXROIQuery()

    /// Whether `roi`, as it was read, is one of the ROIs the query names.
    public func matches(_ roi: IsiXROI) -> Bool {
        if let ids, !ids.contains(roi.id) { return false }
        if let group, (roi.group ?? .none) != group { return false }
        if let name, roi.name != name { return false }
        if let namePrefix, !roi.name.hasPrefix(namePrefix) { return false }
        if let kinds, !kinds.contains(roi.kind) { return false }
        if let slices, !slices.contains(roi.slice) { return false }
        if let phase, roi.phase != phase { return false }
        if let isLocked, roi.isLocked != isLocked { return false }
        if let isHidden, roi.isHidden != isHidden { return false }
        return true
    }
}

/// The pixels of a brush ROI: `width` x `height` values by rows, non-zero
/// inside, whose first value is the pixel at `column`, `row` of the image.
public struct IsiXROIMask: Hashable, Sendable {
    public let width: Int
    public let height: Int
    public let column: Int
    public let row: Int
    public let values: [UInt8]

    /// Throws `IsiXPluginError.invalidROI` when the sizes do not match the values.
    public init(width: Int, height: Int, column: Int = 0, row: Int = 0, values: [UInt8]) throws {
        guard width > 0, height > 0, values.count == width * height else {
            throw IsiXPluginError.invalidROI("A mask of \(width) x \(height) needs \(max(width, 0) * max(height, 0)) values, not \(values.count).")
        }
        self.width = width
        self.height = height
        self.column = column
        self.row = row
        self.values = values
    }

    /// The number of pixels inside.
    public var count: Int { values.reduce(0) { $0 + ($1 != 0 ? 1 : 0) } }
}

/// A ROI to create. Points are in pixel units; a rectangle and an oval take
/// two opposite corners of their bounding box, a point one, a line two, a
/// polygon at least three and a polyline at least two. A brush ROI takes a
/// mask and no points.
///
/// A text takes one point, where its middle goes, and its `name` is the text
/// shown (a `comment` is shown under it). An angle takes three points, its
/// vertex the second. An application from before `roi.attributes` creates
/// neither and throws `unsupportedROIKind` for them.
public struct IsiXROIDraft: Hashable, Sendable {
    public var kind: IsiXROIKind
    public var points: [IsiXPixelPoint]
    public var name: String?
    /// The slice to put the ROI on; the viewer's current slice when nil.
    public var slice: Int?
    /// The phase of a 4D series; the viewer's current phase when nil.
    public var phase: Int?
    /// The pixels of a brush ROI; nil for the other kinds.
    public var mask: IsiXROIMask?
    /// The colour of the ROI; the application's default for its kind when
    /// nil. Needs the `roi.color` capability.
    public var color: IsiXROIColor?
    /// The opacity of the ROI, from 0 (transparent) to 1; the application's
    /// default for its kind when nil. Needs the `roi.color` capability.
    public var opacity: Double?
    /// The ROI's comment. Needs the `roi.attributes` capability.
    public var comment: String?
    /// The group the ROI belongs to; none when nil. Needs the
    /// `roi.attributes` capability.
    public var group: IsiXROIGroup?
    /// Whether the ROI is created locked for the user; not when nil. Needs
    /// the `roi.attributes` capability.
    public var isLocked: Bool?
    /// Whether the ROI is created hidden; not when nil. Needs the
    /// `roi.attributes` capability.
    public var isHidden: Bool?

    // Kept for plugins built against a kit without colour and opacity, and
    // against one without comment, group, lock and hidden state; the last
    // two initializers take the arguments of the others and those four.
    @_disfavoredOverload
    public init(kind: IsiXROIKind, points: [IsiXPixelPoint], name: String? = nil, slice: Int? = nil, phase: Int? = nil) {
        self.init(kind: kind, points: points, name: name, slice: slice, phase: phase, color: nil, opacity: nil)
    }

    @_disfavoredOverload
    public init(mask: IsiXROIMask, name: String? = nil, slice: Int? = nil, phase: Int? = nil) {
        self.init(mask: mask, name: name, slice: slice, phase: phase, color: nil, opacity: nil)
    }

    @_disfavoredOverload
    public init(kind: IsiXROIKind, points: [IsiXPixelPoint], name: String? = nil, slice: Int? = nil, phase: Int? = nil,
                color: IsiXROIColor? = nil, opacity: Double? = nil) {
        self.init(kind: kind, points: points, name: name, slice: slice, phase: phase, color: color, opacity: opacity,
                  comment: nil, group: nil, isLocked: nil, isHidden: nil)
    }

    @_disfavoredOverload
    public init(mask: IsiXROIMask, name: String? = nil, slice: Int? = nil, phase: Int? = nil,
                color: IsiXROIColor? = nil, opacity: Double? = nil) {
        self.init(mask: mask, name: name, slice: slice, phase: phase, color: color, opacity: opacity,
                  comment: nil, group: nil, isLocked: nil, isHidden: nil)
    }

    public init(kind: IsiXROIKind, points: [IsiXPixelPoint], name: String? = nil, slice: Int? = nil, phase: Int? = nil,
                color: IsiXROIColor? = nil, opacity: Double? = nil, comment: String? = nil, group: IsiXROIGroup? = nil,
                isLocked: Bool? = nil, isHidden: Bool? = nil) {
        self.kind = kind
        self.points = points
        self.name = name
        self.slice = slice
        self.phase = phase
        self.color = color
        self.opacity = opacity
        self.comment = comment
        self.group = group
        self.isLocked = isLocked
        self.isHidden = isHidden
    }

    /// A brush ROI of the pixels of `mask` that are inside the image.
    public init(mask: IsiXROIMask, name: String? = nil, slice: Int? = nil, phase: Int? = nil,
                color: IsiXROIColor? = nil, opacity: Double? = nil, comment: String? = nil, group: IsiXROIGroup? = nil,
                isLocked: Bool? = nil, isHidden: Bool? = nil) {
        self.init(kind: .brush, points: [], name: name, slice: slice, phase: phase, color: color, opacity: opacity,
                  comment: comment, group: group, isLocked: isLocked, isHidden: isHidden)
        self.mask = mask
    }
}

/// Measurements of a ROI on the pixels of its image, computed by the host.
public struct IsiXROIStatistics: Hashable, Sendable {
    public var mean: Double
    public var standardDeviation: Double
    public var minimum: Double
    public var maximum: Double
    public var sum: Double
    /// The enclosed area in square millimetres, for closed shapes.
    public var area: Double?
    /// The length in millimetres, for lines and polylines.
    public var length: Double?

    @_spi(IsiXHost)
    public init(mean: Double, standardDeviation: Double, minimum: Double, maximum: Double, sum: Double,
                area: Double?, length: Double?) {
        self.mean = mean
        self.standardDeviation = standardDeviation
        self.minimum = minimum
        self.maximum = maximum
        self.sum = sum
        self.area = area
        self.length = length
    }
}

/// Measurements of a region over the images of a phase, computed by the
/// host: a set of ROIs (`IsiXViewer.volumeStatistics(of:progress:)`) or one
/// label of a mask layer (`volumeStatistics(ofLabel:inMaskLayer:progress:)`).
///
/// The region's voxels on each image are those the 2D measurement of that
/// image takes; a voxel inside two ROIs of an image counts once. The values
/// are the image's, as `IsiXROIStatistics` measures them, and the deviation is
/// the sample deviation (n - 1). With no voxel every value is zero.
public struct IsiXVolumeStatistics: Hashable, Sendable {
    /// The voxels inside the region that have a value: all of them, unless the
    /// file maps the pixels of a ROI to physical values and leaves some out.
    public var voxelCount: Int
    public var mean: Double
    public var standardDeviation: Double
    public var minimum: Double
    public var maximum: Double
    public var sum: Double
    /// The volume of the whole region in mm³: on each image, its voxels times the
    /// pixel spacing, times the slice spacing of the phase
    /// (`IsiXVolume.sliceSpacing`).
    public var volume: Double

    /// The volume in millilitres (cm³).
    public var volumeInMilliliters: Double { volume / 1000 }

    @_spi(IsiXHost)
    public init(voxelCount: Int, mean: Double, standardDeviation: Double, minimum: Double, maximum: Double, sum: Double,
                volume: Double) {
        self.voxelCount = voxelCount
        self.mean = mean
        self.standardDeviation = standardDeviation
        self.minimum = minimum
        self.maximum = maximum
        self.sum = sum
        self.volume = volume
    }
}
