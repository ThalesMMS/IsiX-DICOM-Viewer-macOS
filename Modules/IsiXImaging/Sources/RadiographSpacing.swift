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

public enum RadiographSpacing {
    public static func applies(to modality: String?) -> Bool {
        switch modality?.trimmingCharacters(in: .whitespaces) {
        case "DX", "MG", "IO": true
        default: false
        }
    }

    /// Compare both axes, allowing for rounding in decimal strings.
    public static func isDetectorSpacing(pixel: SIMD2<Double>?, detector: SIMD2<Double>?, calibration: String?) -> Bool {
        guard let pixel else { return detector != nil }
        guard let detector, calibration?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else {
            return false
        }
        return (0..<2).allSatisfy { axis in
            detector[axis] > 0 && abs(pixel[axis] - detector[axis]) <= detector[axis] * 1e-6
        }
    }
}
