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

/// Describes the spacing actually used for a measurement. Pixel Spacing
/// alone does not identify the plane in which an object was calibrated.
public enum ImageScaleSource: String, Sendable {
    case pixels = "Pixels"
    case unknown = "Unknown"
    case detector = "Detector"
    case magnification = "Magnification corrected"
    case adjusted = "DICOM adjusted"
    case calibrated = "DICOM calibrated"
    case manual = "Manual"
    case ultrasound = "US"
    case patient = "3D"

    public static func usable(_ x: Double, _ y: Double) -> Bool {
        x.isFinite && y.isFinite && x > 0 && y > 0 && (0.0001...10000).contains(x / y)
    }

    static func resolve(spacing: SIMD2<Double>, hasPixelSpacing: Bool, detector: SIMD2<Double>?,
                        calibration: String?, magnification: Double, ultrasound: Bool) -> Self {
        guard usable(abs(spacing.x), abs(spacing.y)) else { return .pixels }
        if ultrasound { return .ultrasound }
        if magnification > 0 && magnification != 1 && magnification.isFinite { return .magnification }
        if hasPixelSpacing, let calibration,
           ["GEOMETRY", "FIDUCIAL"].contains(calibration.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return .calibrated
        }
        guard let detector, usable(detector.x, detector.y) else { return .unknown }
        if !hasPixelSpacing || RadiographSpacing.isDetectorSpacing(pixel: spacing, detector: detector, calibration: nil) {
            return .detector
        }
        return .adjusted
    }
}

public enum RadiographSpacing {
    /// Modalities whose detector geometry is preserved on radiograph export.
    public static func applies(to modality: String?) -> Bool {
        switch modality?.trimmingCharacters(in: .whitespaces) {
        case "DX", "MG", "IO": true
        default: false
        }
    }

    /// Whether a calibrated Pixel Spacing already holds the magnification,
    /// which must then not divide it again. For RF and XA it does whatever the
    /// position of the image, and for CR as for the detector modalities. CR,
    /// RF and XA are not in `applies(to:)`, which also chooses the storage
    /// class on export.
    static func usesCalibrationForMeasurement(modality: String?, isOriginDefined: Bool) -> Bool {
        switch modality?.trimmingCharacters(in: .whitespaces) {
        case "RF", "XA": true
        case "CR": !isOriginDefined
        default: !isOriginDefined && applies(to: modality)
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
