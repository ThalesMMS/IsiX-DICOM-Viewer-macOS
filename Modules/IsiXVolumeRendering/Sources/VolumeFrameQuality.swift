//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Pixel spacing across rays and sampling along a ray are independent.
/// Refinement can be pending even on the final pixel grid.
public struct VolumeFrameQuality: Equatable, Sendable {
    public private(set) var imageFactor: Double = 1
    public private(set) var stepFactor: Double = 1
    public private(set) var refining = false

    public init() {}

    /// A fused image may contain different grids. Show the coarsest of the
    /// two in each direction. Ignore unavailable and roundoff-only changes.
    public mutating func include(imageDistance: Double, requested: Double, step: Double = 0,
                                 requestedStep: Double = 0, refining: Bool = false) {
        func ratio(_ value: Double, _ reference: Double) -> Double {
            guard reference > 0, value > reference else { return 1 }
            let factor = value / reference
            return factor.isFinite && factor > 1.0001 ? factor : 1
        }
        imageFactor = max(imageFactor, ratio(imageDistance, requested))
        stepFactor = max(stepFactor, ratio(step, requestedStep))
        self.refining = self.refining || refining
    }
}

/// Submission and presentation can overlap. A delayed completion must never
/// replace the quality of a newer drawable already shown on screen.
public struct VolumePresentation {
    public struct Submission: Sendable {
        fileprivate let serial: UInt64
        public let quality: VolumeFrameQuality
    }

    private var submitted: UInt64 = 0
    private var presented: UInt64 = 0
    public private(set) var visible = VolumeFrameQuality()

    public init() {}

    public mutating func submit(_ quality: VolumeFrameQuality) -> Submission {
        submitted += 1
        return Submission(serial: submitted, quality: quality)
    }

    public mutating func present(_ frame: Submission) -> Bool {
        guard frame.serial > presented else { return false }
        presented = frame.serial
        guard frame.quality != visible else { return false }
        visible = frame.quality
        return true
    }
}
