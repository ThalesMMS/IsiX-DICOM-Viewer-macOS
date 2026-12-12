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

/// How the positions of a measure kept in the patient (a length between two
/// images, a path through several) were worked out from the points clicked.
///
/// A point of an image is counted from the corner of the image's first
/// pixel: that pixel's centre is at (0.5, 0.5), and it is the centre the
/// image's position in the patient gives. The measures made before revision
/// `current` counted the point from that position as it stands, so each of
/// their positions lies half a pixel of its image past the point clicked,
/// along the row and along the column. On the images of its own series such
/// a measure drew where it was clicked, the same half pixel taken back; the
/// positions themselves, and what an image of another spacing showed of
/// them, were off.
///
/// The payload of a measure made since says so under `key`. One without it
/// is brought up to date once, when the measure enters a viewer.
public enum ROIPatientPositionRevision {
    /// The payload's entry for the revision; absent before `current`.
    public static let key = "positionRevision"
    /// The revision whose positions are the points clicked.
    public static let current = 2

    /// The directions of the rows and the columns of an image and its pixel
    /// spacing, in millimetres: what half a pixel of it is in the patient.
    public struct Plane: Sendable, Equatable {
        public var orientation: [Double]
        public var spacingX: Double
        public var spacingY: Double

        /// nil unless `orientation` holds six finite values or more and the
        /// spacings are finite and positive.
        public init?(orientation: [Double], spacingX: Double, spacingY: Double) {
            guard orientation.count >= 6, orientation[0..<6].allSatisfy(\.isFinite),
                  spacingX.isFinite, spacingY.isFinite, spacingX > 0, spacingY > 0 else { return nil }
            self.orientation = Array(orientation[0..<6])
            self.spacingX = spacingX
            self.spacingY = spacingY
        }

        /// The plane an endpoint's reference records: `imageOrientationPatient`
        /// and `pixelSpacing`, as numbers of any kind.
        public init?(reference: Any?) {
            guard let reference = reference as? [AnyHashable: Any],
                  let orientation = reference["imageOrientationPatient"] as? [NSNumber],
                  let spacing = reference["pixelSpacing"] as? [NSNumber], spacing.count == 2 else { return nil }
            self.init(orientation: orientation.map(\.doubleValue), spacingX: spacing[0].doubleValue, spacingY: spacing[1].doubleValue)
        }

        /// From the centre of a pixel to its upper-left corner.
        var halfPixelBack: (x: Double, y: Double, z: Double) {
            let u = -0.5 * spacingX, v = -0.5 * spacingY, o = orientation
            return ((u * o[0]).addingProduct(v, o[3]), (u * o[1]).addingProduct(v, o[4]), (u * o[2]).addingProduct(v, o[5]))
        }
    }

    /// Where the points of an image are counted from: the corner of the first
    /// pixel of an image whose first pixel has its centre at `centre`.
    public static func corner(ofFirstPixelCentre centre: (x: Double, y: Double, z: Double), plane: Plane) -> (x: Double, y: Double, z: Double) {
        let back = plane.halfPixelBack
        return (centre.x + back.x, centre.y + back.y, centre.z + back.z)
    }

    /// Whether the positions of `payload` are the points clicked.
    public static func isCurrent(_ payload: [AnyHashable: Any]?) -> Bool {
        let value = payload?[key]
        return ((value as? NSNumber)?.intValue ?? (value as? NSString)?.integerValue ?? 0) >= current
    }

    /// `payload` with its positions taken back to the points clicked, and
    /// marked; nil when it is current already, or when it cannot be brought
    /// up to date yet.
    ///
    /// An end of a length is taken back by the image its reference records,
    /// the one it was placed on, or by `seriesPlane` without one; an end with
    /// neither stays where it is. A path records no image: every vertex was
    /// placed on an image of its series, so all go back by `seriesPlane`, and
    /// the path waits for one.
    public static func upToDate(_ payload: [AnyHashable: Any], seriesPlane: Plane?) -> [AnyHashable: Any]? {
        if isCurrent(payload) { return nil }
        var updated = payload
        if let vertices = payload["points"] as? [Any] {
            guard let seriesPlane else { return nil }
            updated["points"] = vertices.map { moved($0, by: seriesPlane) as Any? ?? $0 }
        } else {
            for (end, reference) in [("a", "referenceA"), ("b", "referenceB")] {
                guard let plane = Plane(reference: payload[reference]) ?? seriesPlane, let position = moved(payload[end], by: plane) else { continue }
                updated[end] = position
            }
        }
        updated[key] = current
        return updated
    }

    /// The position `value` lists, half a pixel of `plane` back; nil unless
    /// it is three finite numbers.
    private static func moved(_ value: Any?, by plane: Plane) -> [Double]? {
        guard let listed = value as? [Any], listed.count == 3 else { return nil }
        let numbers = listed.compactMap { ($0 as? NSNumber)?.doubleValue }
        guard numbers.count == 3, numbers.allSatisfy(\.isFinite) else { return nil }
        let back = plane.halfPixelBack
        return [numbers[0] + back.x, numbers[1] + back.y, numbers[2] + back.z]
    }
}
