#!/usr/bin/env python3
"""Exercise the profile window's recalibration and async delivery without AppKit.

Use the actual observer, grid check, task and action state with a synthetic
viewer. Main-actor delivery lets us change a slice deterministically before
the result can be accepted, including a change without a notification.
"""
import subprocess
import tempfile
from pathlib import Path

import private_tmpdir  # noqa: F401

source = (Path(__file__).resolve().parents[1] / "Horos/Sources/ViewerAortaProfile.swift").read_text()


def block(signature, indent=4):
    start = source.index(" " * indent + signature)
    end = source.index("\n" + " " * indent + "}", start)
    return source[start:end + indent + 2] + "\n"


def line(signature):
    start = source.index("    " + signature)
    return source[start:source.index("\n", start) + 1]


swift = r'''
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

extension Notification.Name { static let OsirixRecomputeROI = Self("recomputeROI") }
struct MaskLayer {
    struct Grid { let columnSpacing = 1.0, rowSpacing = 1.0 }
    struct Volume { let slices = 65 }
    struct Label { let value = 1 }
    let key = 1, voxelRevision = 1, placement = 1, id = UUID()
    let grid: Grid? = Grid(), volume = Volume(), labels = [Label()]
}
struct AortaProfile {
    var sections = [0, 1, 2], isReversed = false
    let peak: Int? = 0
    init(layer: MaskLayer, label: Int) throws {}
    mutating func reverse() { sections.reverse(); isReversed.toggle() }
    static func matches(_ label: MaskLayer.Label) -> Bool { true }
}
final class Image {
    let modalityString = "CT", isRGB = false
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0
}
final class ViewerMaskLayers: NSObject {
    let layer = MaskLayer(), images = (0..<65).map { _ in Image() }
    static func existing(for viewer: ViewerMaskLayers) -> ViewerMaskLayers? { viewer }
    func windowWillClose() -> Bool { false }
    func hostLayer(_ id: UUID) -> MaskLayer? { layer }
    func navigationImages(layer: MaskLayer) -> (images: [Image], indices: [Int])? { (images, Array(images.indices)) }
    func recompute() { NotificationCenter.default.post(name: .OsirixRecomputeROI, object: self) }
}
final class ViewerMasksPanel { var viewer: ViewerMaskLayers? = ViewerMaskLayers() }
final class Control {
    var isEnabled = true, active = false, stringValue = "", proposal: Int?
    func reloadData() {}
}
@MainActor final class AortaProfileWindow: NSObject {
    static var current: AortaProfileWindow?
    let layer: MaskLayer, label: Int, panel: ViewerMasksPanel?
    let status = Control(), table = Control(), preview = Control(), convention = Control()
    let undoButton = Control(), applyButton = Control(), actions = [Control(), Control()]
    var selected = 0
    let unavailable = "unavailable"
    var task: Task<Void,Never>?, review: AortaProfile?, previous: AortaProfile?
    var visible = false, presentations = 0
    func showWindow(_ sender: Any?) { visible = true }
    func close() {
        visible = false
        windowWillClose(Notification(name: .init("close")))
    }
    func refresh(_ index: Int) { selected = index; presentations += 1; updateButtons() }
    init(_ panel: ViewerMasksPanel, layer: MaskLayer, label: Int) {
        self.panel = panel
        self.layer = layer
        self.label = label
        super.init()
''' + block("if let viewer = panel.viewer {", 8) + "    }\n" + "".join(block(signature) for signature in (
    "static func open(", "private var source:", "@objc private func recalibrated(", "func windowWillClose(",
    "private func calculate(", "private func updateButtons(", "private func revise(",
    "private func show(", "@objc private func undoReview("
)) + line("@objc private func reverseDirection(") + r'''
    func makeDecision() { revise { _ in } }
    func turn() { reverseDirection(); precondition(undoButton.isEnabled) }
    func undo() { undoReview() }
    var inactive: Bool {
        review == nil && previous == nil && !undoButton.isEnabled && !convention.isEnabled &&
        !applyButton.isEnabled && actions.allSatisfy { !$0.isEnabled }
    }
}

@main struct Probe {
    @MainActor static func main() async {
        let panel = ViewerMasksPanel(), other = ViewerMaskLayers()
        let viewer = panel.viewer!, last = viewer.images.last!
        func open() -> AortaProfileWindow {
            AortaProfileWindow.open(panel, layer: viewer.layer, label: 1)
            return AortaProfileWindow.current!
        }
        let original = open()
        await original.task!.value
        original.makeDecision()
        viewer.recompute()
        precondition(original.visible && original.review != nil && original.undoButton.isEnabled)
        precondition(original.actions.allSatisfy(\.isEnabled))
        // The same section stays selected through a reversal and its undo.
        original.turn()
        precondition(original.review!.sections == [2, 1, 0] && original.selected == 2)
        original.undo()
        precondition(original.review!.sections == [0, 1, 2] && original.selected == 0 && !original.undoButton.isEnabled)
        last.pixelSpacingY = 2
        other.recompute()
        precondition(original.visible)
        viewer.recompute()
        precondition(!original.visible && original.inactive)
        let blocked = open()
        precondition(blocked.task == nil && blocked.inactive && blocked.status.stringValue == blocked.unavailable)
        last.pixelSpacingY = 1
        viewer.recompute()
        let pending = open()
        let cancelled = pending.task!
        last.pixelSpacingX = 2
        viewer.recompute()
        precondition(cancelled.isCancelled && !pending.visible && pending.inactive)
        last.pixelSpacingX = 1
        await cancelled.value
        precondition(pending.presentations == 0)
        let silent = open()
        last.pixelSpacingX = 2
        await silent.task!.value
        precondition(!silent.visible && silent.inactive && silent.presentations == 0)
        last.pixelSpacingX = 1
        let restored = open()
        await restored.task!.value
        precondition(restored.visible && restored.review != nil && restored.actions.allSatisfy(\.isEnabled))
        print("PASS: same scale, other viewer, invalid grid, cancellation, stale delivery and recovery")
    }
}
'''

with tempfile.TemporaryDirectory() as directory:
    folder = Path(directory)
    driver = folder / "Recalibration.swift"
    driver.write_text(swift.lstrip())
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", driver, "-o", folder / "check"],
                   check=True)
    subprocess.run([folder / "check"], check=True)
