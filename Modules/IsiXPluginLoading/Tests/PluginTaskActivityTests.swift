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
import Testing
@testable import IsiXPluginLoading

struct PluginTaskActivityTests {
    private func row(plugin: String = "Segmenter", task: String = "Liver", fraction: Double = 0, indeterminate: Bool = false,
                     message: String? = nil) -> PluginTaskActivity {
        PluginTaskActivity(plugin: plugin, task: task, fraction: fraction, isIndeterminate: indeterminate, message: message)
    }

    @Test func theRowSaysWhoseWorkItIs() {
        #expect(row().title == "Segmenter — Liver")
        #expect(row(task: "  ").title == "Segmenter")
        #expect(row(plugin: "", task: "Liver").title == "Liver")
        // A task the plugin named after itself is not named twice.
        #expect(row(task: "Segmenter: liver").title == "Segmenter: liver")
        #expect(row(task: "segmenter weights").title == "segmenter weights")
    }

    @Test func aTaskThatSaidNothingHasABarWithNoKnownEnd() {
        #expect(row(indeterminate: true).progress == PluginTaskActivity.unknownProgress)
        #expect(row(fraction: 0.4, indeterminate: true).progress == PluginTaskActivity.unknownProgress)
        #expect(row(fraction: .nan).progress == PluginTaskActivity.unknownProgress)
        #expect(PluginTaskActivity.unknownProgress < 0)
    }

    @Test func aFractionFillsTheBarBetweenItsEnds() {
        #expect(row(fraction: 0).progress == 0)
        #expect(row(fraction: 0.25).progress == 0.25)
        #expect(row(fraction: 1).progress == 1)
        #expect(row(fraction: 7).progress == 1)
        #expect(row(fraction: -3).progress == 0)
        #expect(row(fraction: .infinity).progress == 1)
    }

    @Test func theMessageIsOneLine() {
        #expect(row().status == "")
        #expect(row(message: "  Reading slices  ").status == "Reading slices")
        #expect(row(message: "Slice 3 of 40\n  next: 4\r\n").status == "Slice 3 of 40 next: 4")
        #expect(row(message: "\n").status == "")
    }

    @Test func aRowChangesOnlyWhenWhatItShowsChanges() {
        #expect(row(fraction: 0.5, message: "a") == row(fraction: 0.5, message: " a "))
        #expect(row(fraction: 0.5, message: "a") != row(fraction: 0.6, message: "a"))
        #expect(row(fraction: 0.5, message: "a") != row(fraction: 0.5, message: "b"))
        #expect(row(fraction: 0.5) != row(fraction: 0.5, indeterminate: true))
    }

    @Test func cancelReachesThePluginOnce() {
        #expect(!PluginTaskActivity.deliversCancel(rowCancelled: false, alreadyDelivered: false))
        #expect(PluginTaskActivity.deliversCancel(rowCancelled: true, alreadyDelivered: false))
        #expect(!PluginTaskActivity.deliversCancel(rowCancelled: true, alreadyDelivered: true))
        #expect(!PluginTaskActivity.deliversCancel(rowCancelled: false, alreadyDelivered: true))
    }
}
