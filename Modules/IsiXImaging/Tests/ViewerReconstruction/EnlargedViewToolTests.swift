//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
@testable import IsiXImaging

@Suite struct EnlargedViewToolTests {
    private let contrast = 0, cross = 8, zoom = 2, length = 5

    /// The tool over the single view and the one after it, with `chosen` taken over the single view.
    private func tools(from tool: Int, choosing chosen: Int? = nil, in rule: inout EnlargedViewTool) -> [Int] {
        let enlarged = rule.enlarging(with: tool) ?? tool
        let used = chosen ?? enlarged
        return [enlarged, rule.returning(with: used) ?? used]
    }

    @Test func theCrossGivesWayToContrastAndComesBack() {
        var rule = EnlargedViewTool(cross: cross, contrast: contrast)
        #expect(tools(from: cross, in: &rule) == [contrast, cross])
        #expect(tools(from: cross, in: &rule) == [contrast, cross])
    }

    @Test func anotherToolStays() {
        var rule = EnlargedViewTool(cross: cross, contrast: contrast)
        for tool in [zoom, length, contrast] { #expect(tools(from: tool, in: &rule) == [tool, tool]) }
        // Contrast chosen by the user is not the one that stood for the cross before.
        #expect(tools(from: cross, in: &rule) == [contrast, cross])
        #expect(tools(from: contrast, in: &rule) == [contrast, contrast])
    }

    @Test func aToolChosenOverTheSingleViewStays() {
        var rule = EnlargedViewTool(cross: cross, contrast: contrast)
        #expect(tools(from: cross, choosing: zoom, in: &rule) == [contrast, zoom])
        #expect(tools(from: zoom, choosing: length, in: &rule) == [zoom, length])
        #expect(tools(from: length, choosing: contrast, in: &rule) == [length, contrast])
        #expect(tools(from: zoom, choosing: cross, in: &rule) == [zoom, cross])
    }

    @Test func viewsThatComeBackWithoutHavingBeenEnlargedKeepTheTool() {
        var rule = EnlargedViewTool(cross: cross, contrast: contrast)
        #expect(rule.returning(with: contrast) == nil)
    }
}
