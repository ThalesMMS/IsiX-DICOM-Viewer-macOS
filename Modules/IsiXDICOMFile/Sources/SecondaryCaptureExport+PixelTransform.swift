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
import IsiXImaging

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
        /// The Patient Orientation (0020,0020) of the image shown, before the
        /// view mirrored or turned it: it follows a series mirrored or turned
        /// in its pixels, which its file knows nothing of. Empty when it cannot
        /// be said any more; nil for that of the source.
        public var shownPatientOrientation: String?
        /// How the image shown was itself mirrored and turned from the
        /// source, in the pixels of its series, before the view did.
        private var shownPlacement = Placement()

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

        /// A mirror left to right, or none, followed by quarter turns clockwise.
        private struct Placement: Equatable {
            var mirrored = false
            var quarterTurns = 0

            /// This, then `next`, whose mirror reverses the turns before it.
            func followed(by next: Placement) -> Placement {
                let turns = next.quarterTurns + (next.mirrored ? 4 - quarterTurns : quarterTurns)
                return Placement(mirrored: mirrored != next.mirrored, quarterTurns: turns % 4)
            }
        }

        /// Where the pixels stand from the source's, for all that moved them:
        /// the series, then the view.
        private var placement: Placement {
            shownPlacement.followed(by: Placement(mirrored: mirrored, quarterTurns: quarterTurns))
        }

        /// Whether the rows run along the source's columns.
        var swapsAxes: Bool { placement.quarterTurns % 2 != 0 }

        /// Says that the image shown is the source's moved by `moves`, one
        /// after the other, in the pixels of its series: its file knows
        /// nothing of them, nor does the view.
        public mutating func showsImage(movedBy moves: [SeriesTransforms.Operation]) {
            shownPlacement = moves.map(PixelTransform.init(of:)).reduce(Placement()) {
                $0.followed(by: Placement(mirrored: $1.mirrored, quarterTurns: $1.quarterTurns))
            }
        }

        /// The pixels of a series that `operation` mirrored or turned.
        public init(of operation: SeriesTransforms.Operation) {
            let rotation: Float = switch operation {
            case .flipHorizontally, .flipVertically: 0
            case .rotate(.clockwise90): 90
            case .rotate(.clockwise180): 180
            case .rotate(.clockwise270): 270
            }
            self.init(xFlipped: operation == .flipHorizontally, yFlipped: operation == .flipVertically, rotation: rotation)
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
            var transform = self
            transform.isDerived = true
            return transform
        }

        /// Whether the rows and columns are those of the image shown, neither
        /// mirrored nor turned by the view, whatever values they hold.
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

        /// Whether these are the source's pixels in its place: moved by
        /// neither the series nor the view, or put back by one after the other.
        public var isIdentity: Bool { placement == Placement() && !isOblique && !isDerived }

        /// These pixels turned a further quarter turn clockwise, as
        /// turnPixels turns them.
        public func turnedClockwise() -> PixelTransform {
            var transform = self
            transform.quarterTurns = (quarterTurns + 1) % 4
            return transform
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
            patientOrientation(value, anatomy: .biped)
        }

        /// The same in the letters of `anatomy`: a quadruped's are the terms of its region.
        public func patientOrientation(_ value: String, anatomy: AnatomicalOrientation) -> String? {
            guard let sides = directions(value, anatomy: anatomy) else { return nil }
            let letters = anatomy.letters(biped: .bipedAttribute)
            return Self.text(sides.rows, letters) + "\\" + Self.text(sides.columns, letters)
        }

        /// The letters at the four edges of these pixels, written in
        /// `letters`, from the source's Patient Orientation `value`: the rows
        /// run to the right edge and the columns to the bottom one. Nil where
        /// `patientOrientation` is, and of rows and columns along one line.
        public func edgeLetters(patientOrientation value: String, anatomy: AnatomicalOrientation,
                                letters: OrientationLetters) -> (left: String, right: String, top: String, bottom: String)? {
            guard let sides = directions(value, anatomy: anatomy) else { return nil }
            let left = sides.rows.map(\.opposite), top = sides.columns.map(\.opposite)
            guard Set(sides.columns) != Set(sides.rows), Set(sides.columns) != Set(left) else { return nil }
            return (Self.text(left, letters), Self.text(sides.rows, letters), Self.text(top, letters), Self.text(sides.columns, letters))
        }

        private func directions(_ value: String, anatomy: AnatomicalOrientation)
            -> (rows: [OrientationLetters.Direction], columns: [OrientationLetters.Direction])? {
            guard !isOblique, !anatomy.incomplete else { return nil }
            let letters = anatomy.letters(biped: .bipedAttribute)
            let parts = value.split(separator: "\\", omittingEmptySubsequences: false)
                .map { letters.directions(of: $0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 2, var rows = parts[0], var columns = parts[1] else { return nil }
            if mirrored { rows = rows.map(\.opposite) }
            for _ in 0..<quarterTurns { (rows, columns) = (columns.map(\.opposite), rows) }
            return (rows, columns)
        }

        private static func text(_ directions: [OrientationLetters.Direction], _ letters: OrientationLetters) -> String {
            directions.map { letters.text(for: $0) }.joined()
        }
    }

    /// The captured plane already contains the mirror, rotation or reformat.
    /// Only a projection without direction cosines needs the transform applied
    /// to its original Patient Orientation (0020,0020) instead: that of the
    /// image shown, which a series mirrored or turned in its pixels does not
    /// have from its file. Nil when the source's is still true.
    public static func movedPatientOrientation(of image: Image, source: Source) -> String? {
        let context = source.anatomicalOrientation ?? AnatomicalOrientation(type: source.anatomicalOrientationType, bodyPart: nil)
        if context != .biped {
            let letters = context.letters()
            let o = image.orientation
            if o.count >= 6, o.prefix(6).allSatisfy(\.isFinite), o.prefix(6).contains(where: { $0 != 0 }) {
                let row = letters.text((o[0], o[1], o[2]), inverted: false)
                let column = letters.text((o[3], o[4], o[5]), inverted: false)
                return row.isEmpty || column.isEmpty ? "" : row + "\\" + column
            }
        }
        guard let value = image.transform.shownPatientOrientation ?? source.patientOrientation else { return nil }
        if image.transform.isUnmoved { return sameSides(value, source.patientOrientation) ? nil : value }
        return image.transform.patientOrientation(value, anatomy: context) ?? ""
    }

    /// Whether two Patient Orientations are one, whatever the spaces and the case each was written with.
    private static func sameSides(_ a: String, _ b: String?) -> Bool {
        func sides(_ value: String) -> [String] {
            value.split(separator: "\\", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        }
        return b.map { sides($0) == sides(a) } ?? false
    }
}
