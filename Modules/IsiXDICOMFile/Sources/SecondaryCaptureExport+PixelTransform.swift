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

extension SecondaryCaptureExport {

    /// How the pixels written were mirrored and turned from the source's:
    /// mirrored left to right when `mirrored`, then turned clockwise by
    /// `quarterTurns` quarter turns. A turn by any other angle resamples the
    /// image on a larger grid, on which no row or column is one of the
    /// source's: `isOblique`, as are the pixels of a plane of their own
    /// (`reformatted`). Pixels may also hold other values than the source
    /// image's on its grid: `isDerived`.
    ///
    /// The attributes the source placed in its own rows and columns (the
    /// display shutter, the overlay planes, the letters of Patient
    /// Orientation) do not hold over pixels that were moved: a reader cuts
    /// and draws on the wrong side and names the wrong side of the patient.
    public struct PixelTransform: Equatable, Sendable {
        public private(set) var mirrored: Bool
        /// 0 to 3.
        public private(set) var quarterTurns: Int
        public private(set) var isOblique: Bool
        /// Whether the values are other than the source image's, on its grid
        /// mirrored and turned as said: a thick slab reduced from several
        /// slices (a MIP, a MinIP, a mean) or the image fused with another
        /// series. The letters of Patient Orientation still name their sides;
        /// the shutter and the overlay planes of the one slice that is the
        /// source are not theirs.
        public private(set) var isDerived: Bool

        /// The source's pixels, in place.
        public static let identity = PixelTransform(mirrored: false, quarterTurns: 0, isOblique: false)

        /// Pixels on a plane of their own: a plane reformatted from the
        /// volume (MPR, CPR, a reslice) written over the file of one of the
        /// slices it was made from, or several views laid side by side. None
        /// of their rows or columns is one of the source's, as after an
        /// oblique turn.
        public static let reformatted = PixelTransform(mirrored: false, quarterTurns: 0, isOblique: true)

        init(mirrored: Bool, quarterTurns: Int, isOblique: Bool, isDerived: Bool = false) {
            self.mirrored = mirrored
            self.quarterTurns = (quarterTurns % 4 + 4) % 4
            self.isOblique = isOblique
            self.isDerived = isDerived
        }

        /// What a view shows of the image it is given as its source.
        public enum Content: Sendable {
            /// The source image itself.
            case sourceImage
            /// Other values on the source image's grid: a thick slab, a fusion.
            case derivedImage
            /// A plane of its own: a reformatted plane, several views side by side.
            case ownPlane
        }

        /// The pixels a view exports of `content`, flipped and turned by
        /// `rotation` degrees as the view shows them (`init(xFlipped:yFlipped:rotation:)`).
        public init(xFlipped: Bool, yFlipped: Bool, rotation: Float, showing content: Content) {
            switch content {
            case .sourceImage: self.init(xFlipped: xFlipped, yFlipped: yFlipped, rotation: rotation)
            case .derivedImage: self = PixelTransform(xFlipped: xFlipped, yFlipped: yFlipped, rotation: rotation).derived()
            case .ownPlane: self = .reformatted
            }
        }

        /// The same rows and columns, holding other values than the source image's.
        public func derived() -> PixelTransform {
            PixelTransform(mirrored: mirrored, quarterTurns: quarterTurns, isOblique: isOblique, isDerived: true)
        }

        /// Whether the rows and columns are the source's, neither mirrored
        /// nor turned, whatever values they hold.
        public var isUnmoved: Bool { !mirrored && quarterTurns == 0 && !isOblique }

        /// The pixels of a 2D view flipped and turned by `rotation` degrees, as
        /// the view renders them for an export (DCMPix's rendering, through
        /// ImageRendering.rotatedImage): mirrored left to right for
        /// `xFlipped`, then top to bottom for `yFlipped`, then turned
        /// clockwise by `rotation` degrees, the turn reversed by each mirror.
        /// A mirror top to bottom is one left to right followed by a half
        /// turn.
        public init(xFlipped: Bool, yFlipped: Bool, rotation: Float) {
            let whole = rotation.isFinite && rotation.truncatingRemainder(dividingBy: 90) == 0
            let turns = whole ? Int((rotation / 90).truncatingRemainder(dividingBy: 4)) : 0
            switch (xFlipped, yFlipped) {
            case (false, false): self.init(mirrored: false, quarterTurns: turns, isOblique: !whole)
            case (true, false): self.init(mirrored: true, quarterTurns: -turns, isOblique: !whole)
            case (false, true): self.init(mirrored: true, quarterTurns: 2 - turns, isOblique: !whole)
            case (true, true): self.init(mirrored: false, quarterTurns: 2 + turns, isOblique: !whole)
            }
        }

        public var isIdentity: Bool { self == .identity }

        /// These pixels turned a further quarter turn clockwise, as
        /// turnPixels turns them.
        public func turnedClockwise() -> PixelTransform {
            PixelTransform(mirrored: mirrored, quarterTurns: quarterTurns + 1, isOblique: isOblique, isDerived: isDerived)
        }

        /// The Patient Orientation (0020,0020) of these pixels, from the
        /// source's `value`: the direction of the rows, then of the columns,
        /// each in the letters of a biped's axes (L, R, A, P, H, F), the most
        /// significant first. A mirror left to right reverses the rows; a
        /// quarter turn clockwise makes the rows run against the former
        /// columns and the columns along the former rows. Nil when that
        /// cannot be said exactly: after an oblique turn, or of a value that
        /// is not two such directions.
        public func patientOrientation(_ value: String) -> String? {
            guard !isOblique else { return nil }
            let parts = value.split(separator: "\\", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, var rows = Self.direction(parts[0]), var columns = Self.direction(parts[1]) else {
                return nil
            }
            if mirrored { rows = Self.opposite(rows) }
            for _ in 0..<quarterTurns { (rows, columns) = (Self.opposite(columns), rows) }
            return rows + "\\" + columns
        }

        private static let opposites: [Character: Character] = ["L": "R", "R": "L", "A": "P", "P": "A", "H": "F", "F": "H"]

        /// A direction of a biped: one letter of each axis at most.
        private static func direction(_ text: String) -> String? {
            guard !text.isEmpty else { return nil }
            var axes = Set<Character>()
            for letter in text {
                // An axis is named once, by either of its letters.
                guard let other = opposites[letter], axes.insert(min(letter, other)).inserted else { return nil }
            }
            return text
        }

        private static func opposite(_ direction: String) -> String {
            String(direction.map { opposites[$0] ?? $0 })
        }
    }

    /// The Patient Orientation written over the source's when `image.transform`
    /// moved its pixels; nil when nothing changes: the rows and columns are
    /// the source's (whatever values they hold), or the source has none.
    /// Empty when the letters cannot be said, rather than absent: the
    /// attribute is required, empty if unknown, of an image that no
    /// orientation and position place (a radiograph). The letters of a
    /// quadruped (Anatomical Orientation Type QUADRUPED) name other axes,
    /// which are not turned here.
    public static func movedPatientOrientation(of image: Image, source: Source) -> String? {
        guard !image.transform.isUnmoved, let value = source.patientOrientation else { return nil }
        if source.anatomicalOrientationType?.trimmingCharacters(in: .whitespaces).uppercased() == "QUADRUPED" { return "" }
        return image.transform.patientOrientation(value) ?? ""
    }
}
