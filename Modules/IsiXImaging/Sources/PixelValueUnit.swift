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

/// The unit of an image's values once its modality rescale is applied.
///
/// The reading settles it once, as the image's rescale type, and whatever
/// writes a value or treats Hounsfield values apart asks here what that rescale
/// type means: an ROI label, the median and the description of an ROI, and the
/// crop of the content a series opens on.
public enum PixelValueUnit {
    /// Hounsfield units, as Rescale Type (0028,1054) names them.
    public static let hounsfield = "HU"

    /// The Rescale Type of values that have no unit: "unspecified".
    public static let unspecified = "US"

    /// CT Image Storage, the classic single-frame object.
    static let ctImageStorage = "1.2.840.10008.5.1.4.1.1.2"

    /// What an object says that decides its unit when it states no Rescale Type.
    public struct Description: Equatable, Sendable {
        public var sopClassUID: String?
        /// Image Type (0008,0008), its values joined by a backslash.
        public var imageType: String?
        /// The object states both Rescale Intercept and Rescale Slope.
        public var statesRescale = false
        /// Multi-energy CT Acquisition (0018,9361) is YES.
        public var isMultiEnergy = false

        public init() {}

        public init(sopClassUID: String?, imageType: String?, statesRescale: Bool, isMultiEnergy: Bool) {
            self.sopClassUID = sopClassUID
            self.imageType = imageType
            self.statesRescale = statesRescale
            self.isMultiEnergy = isMultiEnergy
        }
    }

    /// The rescale type to keep for an image: the unit of its values, or
    /// nothing when none is known. Never nil.
    ///
    /// `stated` is the Rescale Type the object states, nil or empty when it
    /// states none. One that says its values are unspecified has no unit,
    /// whatever its kind: the file says they are not Hounsfield.
    ///
    /// A CT Image that states none is in Hounsfield units: the attribute is
    /// required there only when the unit is another one or the acquisition is
    /// multi-energy (PS 3.3 C.8.2.1), and many scanners leave it out. A
    /// localizer is not, nor an object without a rescale to make Hounsfield
    /// values of its stored ones.
    public static func settled(stated: String?, of description: Description) -> String {
        let stated = named(stated ?? "")
        let trimmed = stated.trimmingCharacters(in: .whitespaces)
        if trimmed == unspecified { return "" }
        if !trimmed.isEmpty { return stated }
        return impliesHounsfield(description) ? hounsfield : ""
    }

    /// A stated Rescale Type as the unit it names: the misspelt "houndsfield
    /// unit" some writers use is Hounsfield.
    static func named(_ stated: String) -> String {
        stated.lowercased() == "houndsfield unit" ? hounsfield : stated
    }

    /// Whether an object that states no Rescale Type holds Hounsfield values.
    static func impliesHounsfield(_ description: Description) -> Bool {
        guard description.sopClassUID?.trimmingCharacters(in: .whitespaces) == ctImageStorage,
              description.statesRescale, !description.isMultiEnergy else { return false }
        let imageType = (description.imageType ?? "").split(separator: "\\", omittingEmptySubsequences: false)
        return !imageType.contains { $0.trimmingCharacters(in: .whitespaces).uppercased() == "LOCALIZER" }
    }

    /// The unit to write beside a value of an image whose rescale type is
    /// `rescaleType`: `suv` once the image is converted to SUV, and nothing,
    /// an empty text, when no unit is known.
    ///
    /// `calculated` is the unit of an image whose values are no longer those
    /// the file and the SUV conversion gave: a ratio, a normalized series, a
    /// map of a plugin. It is empty when such values have none, and nil for
    /// any other image, a difference of two CTs included.
    public static func name(rescaleType: String?, suvConverted: Bool, calculated: String? = nil, suv: String = "SUV") -> String {
        calculated ?? (suvConverted ? suv : (rescaleType ?? ""))
    }

    /// The unit as an ROI label writes it right after a value, " HU " or
    /// " SUV ": set off by a space on each side, and only the spaces when no
    /// unit is known, so the value stands alone.
    public static func labelSuffix(rescaleType: String?, suvConverted: Bool, calculated: String? = nil, suv: String = "SUV") -> String {
        " " + name(rescaleType: rescaleType, suvConverted: suvConverted, calculated: calculated, suv: suv) + " "
    }

    /// Whether the values of an image of `modality` whose rescale type is
    /// `rescaleType` are CT numbers in Hounsfield units, where air is -1000
    /// and the scanner's table can be told from the patient. Those of an
    /// image that was `calculated` are only when that is their unit.
    public static func isHounsfieldCT(rescaleType: String?, calculated: String? = nil, modality: String?) -> Bool {
        modality == "CT" && (calculated ?? rescaleType) == hounsfield
    }
}
