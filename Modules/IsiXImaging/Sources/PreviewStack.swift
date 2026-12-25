//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Navigation for one series in the floating database preview.
public struct PreviewStack: Sendable {
    public let count: Int
    public private(set) var position: Int
    private var direction = 1
    private var remainder = 0.0

    public init(count: Int) {
        self.count = max(0, count)
        position = self.count / 2
    }

    /// A mouse notch advances one frame. A precise gesture reports many
    /// small movements, so keep the distance between events, including momentum.
    public mutating func scroll(delta: Double, precise: Bool, began: Bool, reversed: Bool) -> Bool {
        if began || !precise { remainder = 0 }
        guard count > 1, delta.isFinite, delta != 0 else { return false }
        let travel = reversed ? -delta : delta
        let steps: Int
        if precise {
            let pointsPerFrame = 15.0
            remainder += travel / pointsPerFrame
            steps = Int(max(-128, min(128, remainder.rounded(.towardZero))))
            remainder.formTruncatingRemainder(dividingBy: 1)
        } else {
            steps = travel > 0 ? 1 : -1
        }
        let next = (position + steps % count + count) % count
        guard next != position else { return false }
        direction = steps > 0 ? 1 : -1
        position = next
        return true
    }

    /// Keep a small rolling window. Prioritize the next frame, then the
    /// nearest one on the other side so reversing direction is immediate.
    public var neighbors: [Int] {
        guard count > 1 else { return [] }
        var result = [Int]()
        for offset in [1, -1, 2, -2, 3, -3] {
            let index = (position + direction * offset % count + count) % count
            if index != position && !result.contains(index) { result.append(index) }
        }
        return result
    }

    /// Allow progress during continuous scrolling, without flashing an old
    /// result after reversing direction or jumping across the series boundary.
    public func passes(_ index: Int, from shown: Int?) -> Bool {
        guard let shown else { return false }
        return direction > 0 ? shown < index && index < position : shown > index && index > position
    }
}
