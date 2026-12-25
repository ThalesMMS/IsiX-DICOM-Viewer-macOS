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

/// What measured values are of: the quantity and the unit a mapping gives them.
/// Two with one text can still differ, as the ADC of other b-values does.
public struct QuantitativeScale: Sendable, Equatable {
    let mapping: RealWorldMapping.Scale
    public var quantity: String { mapping.quantity }
    public var unit: String { mapping.unit }
    /// Whether the file maps the samples to it; otherwise they are as stored.
    public var isMapped: Bool { mapping != .stored }
    /// The quantity and the unit, as a label writes them.
    public var text: String { [quantity, unit].filter { !$0.isEmpty }.joined(separator: " ") }
}

/// The samples of a region of one frame, as they are measured.
public struct QuantitativeSamples: Sendable {
    /// One for each pixel of the region, in its order: NaN where the frame has
    /// no value. None when the region is ambiguous.
    public let values: [Double]
    public let requested: Int, ambiguous: Bool
    /// Nil when no pixel has a value.
    public let scale: QuantitativeScale?
}

public struct QuantitativeStatistics: Sendable {
    public let count: Int, requested: Int, ambiguous: Bool
    public let scale: QuantitativeScale?
    public var quantity: String { scale?.quantity ?? "" }
    public var unit: String { scale?.unit ?? "" }
    public let minimum: Double, maximum: Double, mean: Double, total: Double, median: Double
    public let deviation: Double, skewness: Double, kurtosis: Double
}

extension QuantitativeStatistics {
    /// One of these values as text. A stored sample of single precision has the
    /// digits of a Float, 0.1 and not 0.10000000149011612; others keep all theirs.
    public func text(_ value: Double) -> String {
        if scale?.isMapped != true, Double(Float(value)) == value { return String(Float(value)) }
        return String(value)
    }
}

extension QuantitativeFrame {
    /// Use exactly the raster coordinates covered by the region. One that is
    /// ambiguous, or that is of two scales, has no values.
    public func samples(count: Int, location: (Int) -> (x: Int, y: Int)) -> QuantitativeSamples {
        var scale: RealWorldMapping.Scale?
        var values: [Double] = []
        values.reserveCapacity(max(count, 0))
        for i in 0..<max(count, 0) {
            let point = location(i)
            switch reading(x: point.x, y: point.y) {
            case .missing:
                values.append(.nan)
            case let .measured(value, unit) where scale == nil || scale == unit:
                scale = unit
                values.append(value)
            case .ambiguous, .measured:
                return QuantitativeSamples(values: [], requested: count, ambiguous: true, scale: nil)
            }
        }
        return QuantitativeSamples(values: values, requested: count, ambiguous: false,
                                   scale: scale.map(QuantitativeScale.init(mapping:)))
    }

    /// Missing samples contribute to the denominator shown on screen but
    /// never to the mean.
    public func statistics(count: Int, higherMoments: Bool = false,
                           location: (Int) -> (x: Int, y: Int)) -> QuantitativeStatistics {
        let samples = samples(count: count, location: location)
        var values = samples.values.filter { !$0.isNaN }
        guard let scale = samples.scale else {
            return QuantitativeStatistics(count: 0, requested: count, ambiguous: samples.ambiguous, scale: nil,
                                          minimum: .nan, maximum: .nan, mean: .nan, total: .nan, median: .nan,
                                          deviation: .nan, skewness: 0, kurtosis: 0)
        }

        let total = values.reduce(0, +)
        let mean = total.isFinite ? total / Double(values.count) : values.reduce(0) { $0 + $1 / Double(values.count) }
        var squares = 0.0, cubes = 0.0, fourth = 0.0
        for value in values {
            let d = value - mean
            squares += d * d
            if higherMoments {
                cubes += d * d * d
                fourth += d * d * d * d
            }
        }
        let denominator = Double(max(1, values.count - 1))
        let deviation = (squares / denominator).squareRoot()
        let moments = higherMoments && deviation > 0
        values.sort()
        let middle = values.count / 2
        let median = values.count.isMultiple(of: 2) ? values[middle - 1] / 2 + values[middle] / 2 : values[middle]
        return QuantitativeStatistics(count: values.count, requested: count, ambiguous: false, scale: scale,
                                      minimum: values[0], maximum: values[values.count - 1], mean: mean, total: total,
                                      median: median, deviation: deviation,
                                      skewness: moments ? cubes / denominator / pow(deviation, 3) : 0,
                                      kurtosis: moments ? fourth / denominator / pow(deviation, 4) - 3 : 0)
    }
}

/// Whether what was measured apart - on the phases of a series, on its slices,
/// in several regions - can be put together in one curve or one sum, and what
/// the values are of.
public struct QuantitativeAgreement: Sendable {
    public enum Problem: Sendable {
        /// The file gives some of the pixels no single mapping.
        case ambiguous
        /// Not all the values are of one quantity in one unit.
        case differentScales

        public var message: String {
            switch self {
            case .ambiguous:
                return NSLocalizedString("Ambiguous value mapping in the file: the values cannot be measured.", comment: "Why a ROI has no curve, histogram or statistics: the Real World Value Mapping of the image is not usable")
            case .differentScales:
                return NSLocalizedString("Quantities or units differ: the values cannot be measured together.", comment: "Why ROIs of several images have no curve or common statistics")
            }
        }
    }

    public private(set) var problem: Problem?
    /// Nil until a value is added.
    public private(set) var scale: QuantitativeScale?

    public init() {}

    public mutating func add(_ samples: QuantitativeSamples) { add(samples.scale, ambiguous: samples.ambiguous) }
    public mutating func add(_ statistics: QuantitativeStatistics) { add(statistics.scale, ambiguous: statistics.ambiguous) }
    /// The pixels of an image that is measured as it is shown.
    public mutating func addPixels() { add(QuantitativeScale(mapping: .stored), ambiguous: false) }

    private mutating func add(_ added: QuantitativeScale?, ambiguous: Bool) {
        guard problem == nil else { return }
        if ambiguous {
            problem = .ambiguous
        } else if let added {
            if let scale, scale != added { problem = .differentScales }
            scale = added
        }
    }
}
