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

/// Coordinates are DICOM patient coordinates in millimetres. On an uncalibrated
/// image the caller instead supplies pixel coordinates in one common plane.
public struct MSKLandmark: Sendable, Equatable {
    public let point: SIMD3<Double>
    public let normal: SIMD3<Double>
    public let calibrated: Bool

    public init(point: SIMD3<Double>, normal: SIMD3<Double>, calibrated: Bool) {
        self.point = point
        self.normal = normal
        self.calibrated = calibrated
    }
}

public struct MSKPrimitive: Sendable, Equatable {
    public enum Kind: Sendable { case segment, line, circle }
    public let kind: Kind
    /// Index of the landmark whose image displays this construction.
    public let host: Int
    /// Endpoints in the host plane. A circle is centred at a and passes through b.
    public let a: SIMD3<Double>
    public let b: SIMD3<Double>
}

/// An unrounded measurement. No interpretation or reference interval is inferred.
public struct MSKResult: Sendable, Equatable {
    public let value: Double
    public let unit: String
    public let calibrated: Bool
    public let primitives: [MSKPrimitive]
}

/// The identifier persists across languages and protocol variants. The title,
/// region, variant, view, method and steps are keys localized by the viewer.
public struct MSKMeasurement: Identifiable, Sendable {
    public let id: String
    public let region: String
    public let title: String
    public let variant: String?
    public let view: String
    public let steps: [String]
    public let method: String
    public let source: String
    /// One example point per prompt, on a unit square with the origin at upper left.
    public let sketch: [CGPoint]

    enum Formula: Sendable {
        case distance, meanHeight, ratio, vertebralSlip, tibialOffset, trochlearDepth
        case vertex, supplement, calcanealPitch, axes, tibialSlope
        case alpha, centerEdge, neckShaft, acetabularVersion, femoralVersion, glenoidVersion

        var count: Int {
            switch self {
            case .distance: 2
            case .ratio, .vertebralSlip, .vertex, .supplement, .calcanealPitch, .glenoidVersion: 3
            case .meanHeight, .tibialOffset, .axes, .acetabularVersion, .femoralVersion: 4
            case .trochlearDepth, .alpha: 5
            case .centerEdge, .neckShaft, .tibialSlope: 6
            }
        }
    }

    let formula: Formula

    /// The nominal unit. Use the result's actual unit when showing or exporting a value.
    public var unit: String {
        switch formula {
        case .distance, .meanHeight, .tibialOffset, .trochlearDepth: "mm"
        case .ratio: ""
        case .vertebralSlip: "%"
        default: "°"
        }
    }

    public var decimals: Int {
        switch unit {
        case "mm": 1
        case "": 2
        default: 0
        }
    }

    public static func named(_ id: String) -> Self? {
        all.first { $0.id == id }
    }

    /// Store each landmark and its example together so reordering a protocol
    /// also reorders its sketch and prompts.
    init(_ id: String, _ region: String, _ title: String, _ formula: Formula,
         variant: String? = nil, view: String, method: String, source: String,
         landmarks: [(String, Double, Double)]) {
        self.id = id
        self.region = region
        self.title = title
        self.formula = formula
        self.variant = variant
        self.view = view
        self.method = method
        self.source = source
        self.steps = landmarks.map { $0.0 }
        self.sketch = landmarks.map { CGPoint(x: $0.1 / 100, y: $0.2 / 100) }
    }
}
