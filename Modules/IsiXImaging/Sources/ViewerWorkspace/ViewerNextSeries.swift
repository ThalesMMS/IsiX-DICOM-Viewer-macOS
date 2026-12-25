//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The series of the study that the tiling menu opens into the places no
/// viewer fills.
public enum ViewerNextSeries {

    /// The indexes in `series`, the study's series in their order, of the up to
    /// `count` series to open for the viewer that shows `shown`: those after it,
    /// then from the first one on, without the ones in `displayed`. From the
    /// first one on when `shown` is not in the study's list. Fewer than `count`,
    /// or none, when no more are left.
    public static func indexes<ID: Hashable>(after shown: ID?, in series: [ID], displayed: Set<ID>, count: Int) -> [Int] {
        let start = shown.flatMap { series.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        let order = Array(series.indices[start...]) + Array(series.indices[..<start])
        return Array(order.filter { series[$0] != shown && !displayed.contains(series[$0]) }.prefix(max(count, 0)))
    }
}
