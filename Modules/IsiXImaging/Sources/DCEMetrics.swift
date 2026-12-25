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

/// The same descriptors apply to a single voxel or to a curve of ROI means.
/// Evaluating a descriptor after averaging need not equal averaging its map.
public enum DCEMetric: String, CaseIterable, Sendable {
    case baseline, early, peak, washIn, timeToPeak, washOut, auc, subtraction

    public var unit: String {
        switch self {
        case .baseline, .subtraction: ""
        case .early, .peak, .washOut: "%"
        case .washIn: "%/s"
        case .timeToPeak: "s"
        case .auc: "%·s"
        }
    }
}

/// A value of nil is unavailable. In particular an unknown time axis
/// does not turn a rate per phase into a rate per second.
public struct DCEValues: Sendable {
    fileprivate var baseline, early, peak, washIn, timeToPeak, washOut, auc, subtraction: Double?

    public subscript(_ metric: DCEMetric) -> Double? {
        switch metric {
        case .baseline: baseline
        case .early: early
        case .peak: peak
        case .washIn: washIn
        case .timeToPeak: timeToPeak
        case .washOut: washOut
        case .auc: auc
        case .subtraction: subtraction
        }
    }
}

public struct DCEParameters: Equatable, Sendable {
    /// Indices are zero-based. The baseline covers the first baselineCount phases.
    public let baselineCount, earlyPhase, subtractionPhase: Int
    public let seconds: [Double]?
    private let validClock: Bool

    public init(baselineCount: Int, earlyPhase: Int, subtractionPhase: Int, seconds: [Double]?) {
        self.baselineCount = baselineCount
        self.earlyPhase = earlyPhase
        self.subtractionPhase = subtractionPhase
        self.seconds = seconds
        // Validate once, outside the voxel loop. An irregular but increasing
        // clock is usable: each trapezoid has its own physical width.
        if let seconds {
            self.validClock = seconds.first == 0 && seconds.indices.dropFirst().allSatisfy {
                seconds[$0].isFinite && seconds[$0] > seconds[$0 - 1]
            }
        } else {
            self.validClock = true
        }
    }

    public func valid(for phaseCount: Int) -> Bool {
        (3...256).contains(phaseCount) && baselineCount > 0 && baselineCount < phaseCount &&
            earlyPhase >= baselineCount && earlyPhase < phaseCount &&
            subtractionPhase >= 0 && subtractionPhase < phaseCount &&
            validClock && (seconds == nil || seconds?.count == phaseCount)
    }

    /// One pass, without a per-voxel enhancement array. Equal peaks keep the
    /// first time. Wash-out below the minimum enhancement is indeterminate.
    public func measure(_ signal: [Double]) -> DCEValues {
        guard valid(for: signal.count) else { return DCEValues() }
        var sum = 0.0
        for i in 0..<baselineCount { sum += signal[i] }
        let base = sum / Double(baselineCount)
        guard base.isFinite, base > 0 else { return DCEValues() }

        // Subtract before dividing so that an exact 10% rise (100 to 110)
        // stays at the wash-out boundary instead of rounding above it.
        func enhancement(_ index: Int) -> Double { (signal[index] - base) / base * 100 }
        var previous = enhancement(baselineCount - 1)
        guard previous.isFinite else { return DCEValues() }
        var peak = -Double.infinity
        var peakIndex = baselineCount
        var rise = 0.0
        var integral = 0.0
        for i in baselineCount..<signal.count {
            let next = enhancement(i)
            guard next.isFinite else { return DCEValues() }
            if next > peak { peak = next; peakIndex = i }
            if let seconds {
                let dt = seconds[i] - seconds[i - 1]
                rise = max(rise, (next - previous) / dt)
                if i <= earlyPhase {
                    integral += 0.5 * (max(0, previous) + max(0, next)) * dt
                }
            }
            previous = next
        }
        var result = DCEValues()
        result.baseline = base
        result.early = enhancement(earlyPhase)
        result.peak = peak
        let delta = signal[subtractionPhase] - base
        if delta.isFinite { result.subtraction = delta }
        if peak > 10, signal[peakIndex] > 0 {
            let drop = (signal[peakIndex] - signal[signal.count - 1]) / signal[peakIndex] * 100
            if drop.isFinite { result.washOut = max(0, drop) }
        }
        if let seconds {
            if rise.isFinite { result.washIn = rise }
            result.timeToPeak = seconds[peakIndex] - seconds[baselineCount - 1]
            if integral.isFinite { result.auc = integral }
        }
        return result
    }
}
