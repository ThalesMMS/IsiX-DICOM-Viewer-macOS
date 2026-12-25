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

/// Measurements imported for comparison only. Results files need not
/// identify the DICOM series, so they never replace a local mask or measure.
public struct LungDensityReport: Sendable {
    public let messages: [String]
    public let percentages: [(region: String, value: Double)]

    public init(_ data: Data) throws {
        struct Result: Decodable {
            struct Metric: Decodable {
                let key: String?
                let region: String?
                let unit: String?
                let value: Double?
                enum CodingKeys: CodingKey { case key, region, unit, value }
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    key = try c.decodeIfPresent(String.self, forKey: .key)
                    region = try c.decodeIfPresent(String.self, forKey: .region)
                    unit = try c.decodeIfPresent(String.self, forKey: .unit)
                    value = try? c.decode(Double.self, forKey: .value)
                }
            }
            let analysis: String
            let status: String
            let metrics: [Metric]
            let messages: [String]?
        }
        let result = try JSONDecoder().decode(Result.self, from: data)
        guard result.status == "ok", ["lobar_analysis", "parenchyma"].contains(result.analysis) else {
            throw MaskRegions.Failure.incompatible
        }
        messages = result.messages ?? []
        percentages = result.metrics.compactMap { metric in
            guard metric.key == "LAA950", metric.unit == "%", let region = metric.region,
                  let value = metric.value, (0...100).contains(value) else { return nil }
            return (region: region, value: value)
        }
        if percentages.isEmpty && messages.isEmpty { throw MaskRegions.Failure.empty }
    }
}
