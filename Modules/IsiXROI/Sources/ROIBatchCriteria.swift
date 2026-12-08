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

// ROIs taken many at a time: which ROIs of a series a criterion names, and
// what a ROI made from a description must have. A segmentation leaves
// thousands of ROIs over hundreds of images; hiding the ones of an organ or
// removing those of a run is one pass over the lists asked for, told to the
// rest of the application once.

/// Which ROIs of a series a change applies to. Every criterion given must
/// hold; one left nil holds for every ROI.
public struct ROIBatchCriteria: Equatable, Sendable {
    /// The group the ROIs belong to; `ROIGroups.ungrouped` names the ROIs of none.
    public var group: Double?
    public var name: String?
    public var namePrefix: String?
    /// The tools, by their numbers.
    public var tools: Set<Int>?
    /// The images, by index in their time point.
    public var slices: ClosedRange<Int>?
    /// The time point.
    public var phase: Int?
    public var isLocked: Bool?
    public var isHidden: Bool?

    public init(group: Double? = nil, name: String? = nil, namePrefix: String? = nil, tools: Set<Int>? = nil,
                slices: ClosedRange<Int>? = nil, phase: Int? = nil, isLocked: Bool? = nil, isHidden: Bool? = nil) {
        self.group = group
        self.name = name
        self.namePrefix = namePrefix
        self.tools = tools
        self.slices = slices
        self.phase = phase
        self.isLocked = isLocked
        self.isHidden = isHidden
    }

    /// What a ROI is, as far as the criteria look.
    public struct Facts: Equatable, Sendable {
        public var group: Double
        public var name: String
        public var tool: Int
        public var isLocked: Bool
        public var isHidden: Bool

        public init(group: Double, name: String, tool: Int, isLocked: Bool, isHidden: Bool) {
            self.group = group
            self.name = name
            self.tool = tool
            self.isLocked = isLocked
            self.isHidden = isHidden
        }
    }

    /// The time points to look at, among `count`.
    public func phases(among count: Int) -> Range<Int> {
        guard let phase else { return 0..<Swift.max(count, 0) }
        return (0..<count).contains(phase) ? phase..<(phase + 1) : 0..<0
    }

    /// The images to look at, among the `count` of a time point.
    public func slices(among count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        guard let slices else { return 0..<count }
        let lower = Swift.max(slices.lowerBound, 0), upper = Swift.min(slices.upperBound, count - 1)
        return lower <= upper ? lower..<(upper + 1) : 0..<0
    }

    /// Whether the criteria name the image `slice` of the time point `phase`.
    public func includes(phase: Int, slice: Int) -> Bool {
        if let wanted = self.phase, wanted != phase { return false }
        if let slices, !slices.contains(slice) { return false }
        return true
    }

    /// Whether a ROI on an image the criteria name is one of those meant.
    public func matches(_ facts: Facts) -> Bool {
        if let group, facts.group != group { return false }
        if let name, facts.name != name { return false }
        if let namePrefix, !facts.name.hasPrefix(namePrefix) { return false }
        if let tools, !tools.contains(facts.tool) { return false }
        if let isLocked, facts.isLocked != isLocked { return false }
        if let isHidden, facts.isHidden != isHidden { return false }
        return true
    }
}

/// What a ROI made from a description must have.
public enum ROIDraftRules {
    public enum Shape: Equatable, Sendable {
        case point, line, rectangle, oval, polygon, polyline, angle, text
    }

    /// How many points a shape takes: one for a point and for a text (where
    /// its middle goes), two for a length and for the opposite corners of a
    /// rectangle or an oval, three for an angle (its vertex the second), at
    /// least three for a closed polygon and two for an open one.
    public static func pointCount(of shape: Shape) -> ClosedRange<Int> {
        switch shape {
        case .point, .text: return 1...1
        case .line, .rectangle, .oval: return 2...2
        case .angle: return 3...3
        case .polygon: return 3...Int.max
        case .polyline: return 2...Int.max
        }
    }

    /// The count as a sentence says it: "3", or "at least 3".
    public static func pointCountText(of shape: Shape) -> String {
        let needed = pointCount(of: shape)
        return needed.lowerBound == needed.upperBound ? "\(needed.lowerBound)" : "at least \(needed.lowerBound)"
    }

    /// Whether `group` can be the group of ROIs: a number other than that of
    /// the ROIs of no group.
    public static func isGroup(_ group: Double) -> Bool {
        group.isFinite && group != ROIGroups.ungrouped
    }
}
