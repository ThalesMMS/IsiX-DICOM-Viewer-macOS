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

extension TeachingCasePolicy {
    /// Whether a PET object states what its SUV is computed from. The weight
    /// is left out: the SUV sheet takes the one the user types.
    ///
    /// `root` answers with the value of a tag of the object, and
    /// `administrations` with those of a tag in each item of its
    /// Radiopharmaceutical Information Sequence, empty where it is missing.
    /// A number is read as the viewer reads it, up to what is no part of one:
    /// an object with a malformed dose shows an SUV there, which its copy, left
    /// without the dose, does not.
    public static func hasSUV(_ root: (UInt32) -> String?, administrations: (UInt32) -> [String]) -> Bool {
        func number(_ text: String?) -> Float { ((text ?? "") as NSString).floatValue }
        func states(_ tag: UInt32) -> Bool { root(tag)?.isEmpty == false }
        let doses = administrations(0x00181074)
        guard ["", "BW"].contains(root(0x00541006) ?? ""), doses.count <= 1 else { return false }
        let injected = [0x00181078, 0x00181072].contains { administrations($0).first?.isEmpty == false }
        let acquired = states(0x0008002A) || states(0x00080022) && states(0x00080032)
        return SUVComputation.availability(
            units: root(0x00541001), decayCorrection: root(0x00541102), philipsFactor: number(root(0x70531000)), decayFactor: 1,
            halflife: number(administrations(0x00181075).first), hasInjectionAndAcquisition: injected && acquired,
            dose: number(doses.first), isRGB: root(0x00280004)?.hasPrefix("MONOCHROME") != true).hasSUV
    }
}
