#!/usr/bin/env python3
"""A review of a liver or vertebral mask outlives the flip of the viewer's stack.

A 3D window opened on a descending series turns the stack of its viewer end for
end. The review finds the image of each slice of its mask by the position, so
it stays open with its corrections, an item still shows its own slice, and the
image on the screen still selects its item. Another series or plane closes it,
and so does the closing of the viewer, and it says so when corrections go with
it. Another phase only suspends it: back in its own phase it has its pieces,
its accepted ones and its undo. It does not depend on the Masks panel's window.

In a viewer that holds as many layers as it can, creating the reviewed one says
so and what to remove, and the review stays open as it was; once a mask that it
does not use is gone, the layer is made.

The actual methods of the review window, of the viewer's mask layers and of the
Masks panel run here, with the segmentation module, over a synthetic stack.
"""
import subprocess
import tempfile
from pathlib import Path

import private_tmpdir  # noqa: F401
from isix_modules import module_flags

SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'


def methods(name, *signatures):
    text = (SOURCES / name).read_text()

    def method(signature):
        start = text.index('\n    ' + signature) + 1
        first = text[start:text.index('\n', start) + 1]
        if first.rstrip().endswith('}'):
            return first
        return text[start:text.index('\n    }\n', start) + 7]
    return ''.join(method(signature) for signature in signatures)


# Up to where the panel centres the image and marks the place.
locate = methods('ViewerMasksPanel.swift', 'func locate(layer: MaskLayer')
LANDED = 'view.curDCM === pix else { return false }\n'
locate = locate[:locate.index(LANDED) + len(LANDED)] + '        return true\n    }\n'

# Up to where the layer is made, in the background.
create = methods('ViewerAnatomyReview.swift', 'private func create(followUp')
STARTED = '        let phase = selectedContrast\n'
create = create[:create.index(STARTED)] + '        started = true\n    }\n'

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

import AppKit
import IsiXImaging
import IsiXSegmentation
import simd

final class DCMPix {
    let tag: Int, pwidth: Int, pheight: Int, fImage: UnsafeMutablePointer<Float>?
    var originX = 0.0, originY = 0.0, originZ: Double, cosines = [1.0, 0, 0, 0, 1, 0, 0, 0, 1]
    let pixelSpacingX = 0.8, pixelSpacingY = 1.0, modalityString: String? = "CT", rescaleType: String? = "HU", calculatedUnit: String? = nil
    let isRGB = false, notAbleToLoadImage = false, missingPixelsReason: String? = nil, slope: Float = 1, offset: Float = -1024
    init(tag: Int, width: Int, height: Int, z: Double) {
        self.tag = tag
        pwidth = width
        pheight = height
        originZ = z
        fImage = .allocate(capacity: width * height)
        fImage?.initialize(repeating: 150 + Float(tag) / 10, count: width * height)
    }
    func orientationDouble(_ values: UnsafeMutablePointer<Double>) { for i in 0..<9 { values[i] = cosines[i] } }
}

@MainActor final class DCMView {
    var curImage = 0, flippedData = false, curWL: Float = 0, curWW: Float = 0
    unowned let viewer: ViewerController
    init(_ viewer: ViewerController) { self.viewer = viewer }
    var curDCM: DCMPix? { viewer.stack[curImage] as? DCMPix }
}

@MainActor final class ViewerController {
    let stack: NSMutableArray
    var phase: Int, key: MaskVolumeKey, closing = false
    lazy var view = DCMView(self)
    init(_ layer: MaskLayer) {
        key = layer.key
        phase = layer.key.phase
        stack = NSMutableArray(array: (0..<layer.volume.slices).map {
            DCMPix(tag: $0, width: layer.volume.columns, height: layer.volume.rows, z: layer.placement!.origins[$0].z)
        })
    }
    func windowWillClose() -> Bool { closing }
    func curMovieIndex() -> Int16 { Int16(phase) }
    func pixList(_ phase: Int) -> NSMutableArray? { stack }
    func imageView() -> DCMView? { view }
    /// What the slice interval does before a 3D window: the stack from its other end, the same image on the screen.
    func reverseStack() {
        for i in 0..<stack.count / 2 { stack.exchangeObject(at: i, withObjectAt: stack.count - 1 - i) }
        view.flippedData.toggle()
        view.curImage = stack.count - 1 - view.curImage
    }
}

/// The jump to a mask, which takes the synchronized viewers along.
@MainActor struct ViewerSlices {
    let viewer: ViewerController
    func show(index: Int, movingOthers: Bool, displays: Bool = true) {
        precondition(movingOthers, "the jump to a mask leaves the synchronized viewers behind")
        // Drawn before it is centred, the slice stayed on screen with the pan of the former one.
        precondition(!displays, "the slice of the mask is drawn before it is centred")
        viewer.view.curImage = viewer.view.flippedData ? viewer.stack.count - 1 - index : index
    }
}

@MainActor final class ViewerMaskLayers {
    struct Target { let columns: Int, rows: Int, slices: [MaskSourceSlice] }
    weak var viewer: ViewerController?
    var layers = [MaskLayer]()
    var hostLayers: [MaskLayer] { layers }
    static var current: ViewerMaskLayers?
    static func existing(for viewer: ViewerController) -> ViewerMaskLayers? { current }
    func hostLayer(_ id: UUID) -> MaskLayer? { layers.first { $0.id == id } }
    func shownVolume(at phase: Int) -> MaskVolumeKey? { viewer?.key.at(phase: phase) }
    static func segmentationTarget(viewer: ViewerController, phase: Int) throws -> Target {
        let images = viewer.stack.compactMap { $0 as? DCMPix }
        return Target(columns: images[0].pwidth, rows: images[0].pheight, slices: images.map {
            MaskSourceSlice(sopInstanceUID: "2.25.\($0.tag + 1)", frameNumber: nil, origin: origin(of: $0), orientation: orientation(of: $0))
        })
    }
''' + methods('ViewerMaskLayers.swift', 'static func images(of layer', 'struct LaidImages', 'private func laidImages(',
              'private static func orientation(of pix', 'private static func origin(of pix',
              'func navigationImages(layer', 'static func samples(of image') \
    + methods('ViewerAnatomyReview.swift', 'static func reviewFrames(', 'private static func shownSlices(') + r'''
}

@MainActor final class ViewerMasksPanel {
    struct Window { let isVisible = false } // Closed: the review goes on without it.
    let window: Window? = Window(), viewer: ViewerController?, masks: ViewerMaskLayers
    init(_ viewer: ViewerController, _ masks: ViewerMaskLayers) { self.viewer = viewer; self.masks = masks }
''' + locate + r'''
}

@MainActor final class ViewerVertebralReview {
    var levelReview: SpineLevels?, corrections = [String: String](), revision = UUID()
    let decision = Control()
    func select(_ piece: AnatomyMaskReview.Piece?) {}
    func update(_ model: AnatomyMaskReview, busy: Bool) {}
''' + methods('ViewerVertebralReview.swift', 'var numberingChanged', 'func assess(') + r'''
}

@MainActor final class Control {
    var stringValue = "", toolTip: String?, state = NSControl.StateValue.off, selectedRow = 0, indexOfSelectedItem = 0, isEnabled = true
    func clear() {}
    func selectItem(withTitle: String) {}
    func selectItem(at: Int) {}
    func selectRowIndexes(_ rows: IndexSet, byExtendingSelection: Bool) { selectedRow = rows.first ?? -1 }
    func scrollRowToVisible(_ row: Int) {}
    func reloadData() {}
}

@MainActor final class AnatomyReviewWindow {
    static var active = [UUID: AnatomyReviewWindow]()
    let hostPanel: ViewerMasksPanel, viewer: ViewerController?, layer: MaskLayer, context: MaskLayer?, liver: Bool, compression: ViewerVertebralReview?
    var model: AnatomyMaskReview?, history = [AnatomyMaskReview](), job: Task<Void, Never>?
    var changing = false, currentSlice: Int?, liverFrames: [MaskSourceSlice]?
    let project = Control(), table = Control(), tools = Control(), level = Control(), limitation = Control()
    let axial = Control(), sagittal = Control(), details = Control()
    let message = Control(), apply = Control(), follow = Control(), contrast = Control()
    var heldMessage: String?, editing = [Control]()
    var closed = false, started = false, rendered = [Int]()
    static var told: AnatomyReviewStanding.End?
    init(_ panel: ViewerMasksPanel, _ layer: MaskLayer, _ context: MaskLayer) {
        hostPanel = panel
        viewer = panel.viewer
        self.layer = layer
        self.context = context
        liver = AnatomyMaskReview.kind(of: layer.labels[0]) == .liver
        compression = liver ? nil : ViewerVertebralReview()
        liverFrames = currentLiverFrames
        editing = [table, tools]
        Self.active[layer.id] = self
    }
    func close() { closed = true; Self.active[layer.id] = nil }
    static func tellDiscarded(_ reason: AnatomyReviewStanding.End, layer: String, over viewer: ViewerController?) { told = reason }
    var selectedContrast: AnatomyContrast { .portal }
    func number(_ value: Double) -> String { String(value) }
    func refreshProjection() {}
    func refresh(_ row: Int) { table.selectedRow = row; selectPart() }
    func render(_ part: AnatomyMaskReview.Piece, at slice: Int) { rendered.append(slice) }
    /// One turn of the timer.
    func tick() {
        guard keepsStanding(), let masks = store else { return }
        followViewer(masks)
    }
    func analyze() throws {
        var review = try AnatomyMaskReview(source: layer, label: layer.labels[0], context: context)
        try compression?.assess(&review, masks: store!)
        model = review
        refresh(0)
    }
    func choose(_ row: Int) { table.selectedRow = row; selectPart() }
    func accept() { revise(.accept(true)) }
    func undo() { revert() }
    func make() { createLayer() }
    func brush(_ x: Int, _ y: Int) { tools.indexOfSelectedItem = 1; draw(x, y) }
    var isAligned: Bool { store.map(aligned) ?? false }
    var frames: [MaskSourceSlice]? { currentLiverFrames }
''' + methods('ViewerAnatomyReview.swift', 'private var standing:', 'private var store:', 'private func keepsStanding(',
              'private func endOutOfStep(', 'private func suspend(', 'private func resume(', 'private func updateEditing(',
              'private func discard(', '@objc private func updateActions(', '@objc private func revert(', 'private var currentLiverFrames:', 'private func aligned(',
              'private var selected:', 'private func selectPart(', 'private func sliceShown(', 'private func followViewer(',
              'private func revise(', 'private func draw(', 'private func noRoom(', '@objc private func createLayer(') + create + r'''
}

@MainActor func layer(_ names: [String], width: Int, height: Int, slices: Int, phase: Int, named: Bool = false,
                      value: (Int, Int, Int) -> UInt8) throws -> MaskLayer {
    var bytes = Data(capacity: width * height * slices)
    for z in 0..<slices { for y in 0..<height { for x in 0..<width { bytes.append(value(x, y, z)) } } }
    return try MaskLayer(
        name: "synthetic", key: MaskVolumeKey(studyInstanceUID: "1.1", seriesInstanceUID: "2.25.12", frameOfReferenceUID: "1.3", phase: phase),
        volume: MaskLabelVolume(columns: width, rows: height, slices: slices, storage: .uint8(bytes)),
        labels: names.enumerated().map { MaskLabel(value: $0.offset + 1, name: $0.element, red: 1, green: 0, blue: 0) },
        placement: MaskPlacement(orientation: [1, 0, 0, 0, 1, 0], origins: (0..<slices).map { SIMD3(0, 0, Double($0) * -2) },
                                 columnSpacing: 0.8, rowSpacing: 1),
        sliceImages: named ? (0..<slices).map { MaskSliceImage(sopInstanceUID: "2.25.\($0 + 1)", frameNumber: nil) } : [])
}

@MainActor func review(_ name: String, _ source: MaskLayer, _ context: MaskLayer) throws {
    let liver = AnatomyMaskReview.kind(of: source.labels[0]) == .liver
    func open() throws -> (ViewerController, ViewerMaskLayers, AnatomyReviewWindow) {
        let viewer = ViewerController(source), masks = ViewerMaskLayers()
        masks.viewer = viewer
        masks.layers = [source, context]
        ViewerMaskLayers.current = masks
        let window = AnatomyReviewWindow(ViewerMasksPanel(viewer, masks), source, context)
        precondition(window.isAligned)
        try window.analyze()
        return (viewer, masks, window)
    }
    let (viewer, masks, window) = try open()
    let plane = source.volume.columns * source.volume.rows
    func slice(_ row: Int) -> Int { window.model!.pieces[row].component.representativeIndex / plane }
    let rows = window.model!.pieces.indices
    precondition(rows.count > 1 && Set(rows.map(slice)).count == rows.count)
    window.choose(1)
    window.accept()
    precondition(window.model!.pieces[1].accepted && viewer.view.curDCM!.tag == slice(1))
    let outcomes = window.model!.pieces.map(\.compression), record = try window.model!.output(contrast: .portal, frames: window.frames).record

    viewer.reverseStack()
    let drawn = window.rendered.count
    window.tick()
    precondition(!window.closed && window.isAligned, "\(name): the flip closed the review")
    precondition(window.model!.pieces[1].accepted && window.currentSlice == slice(1) && window.rendered.count == drawn)
    for row in rows {
        window.choose(row)
        precondition(!window.closed && viewer.view.curDCM!.tag == slice(row) && window.rendered.last == slice(row),
                     "\(name): an item leads to the image of another slice")
        window.tick()
        precondition(window.table.selectedRow == row)
    }
    // The viewer moves to the image of another item.
    viewer.view.curImage = viewer.stack.count - 1 - slice(0)
    window.tick()
    precondition(window.table.selectedRow == 0 && window.currentSlice == slice(0))
    precondition(try! window.model!.output(contrast: .portal, frames: window.frames).record == record)

    window.choose(1)
    let before = window.model!.pieces[1].component.indices
    let edge = before.filter { $0 / plane == slice(1) }.min()! % plane
    window.brush(edge % source.volume.columns, edge / source.volume.columns)
    let added = Set(window.model!.pieces[1].component.indices).subtracting(before)
    precondition(!added.isEmpty && added.allSatisfy { $0 / plane == slice(1) }, "\(name): the brush paints another slice")
    precondition(window.model!.pieces.map(\.compression) == outcomes, "\(name): the edit measured other images")
    precondition(liver || outcomes.contains(.candidate))

    // The viewer has as many layers as it can hold: two under review, two not.
    for _ in 0..<2 {
        masks.layers.append(try MaskLayer(name: "another", key: source.key, volume: source.volume, labels: source.labels, placement: source.placement))
    }
    window.make()
    precondition(window.message.stringValue.contains("at most \(MaskLayerStore.maximumLayers) mask layers. Remove one"),
                 "\(name): the limit of layers is not said")
    window.tick()
    precondition(!window.started && !window.closed && window.apply.isEnabled && window.model!.pieces[1].component.indices.count > before.count,
                 "\(name): the review lost its corrections")
    masks.layers.removeLast()
    window.make()
    precondition(window.started, "\(name): no layer is made with room for it")

    // Back to the first order, and then what does close a review.
    viewer.reverseStack()
    window.tick()
    precondition(!window.closed)
    for change in 0..<4 {
        let (viewer, masks, window) = try open()
        if change < 3 { window.choose(1); window.accept() }
        if change < 2 { viewer.reverseStack() }
        AnatomyReviewWindow.told = nil
        switch change {
        case 0: masks.layers.removeFirst()
        case 1: viewer.key = MaskVolumeKey(studyInstanceUID: "1.1", seriesInstanceUID: "2.25.13", frameOfReferenceUID: "1.3", phase: viewer.phase)
        case 2: viewer.closing = true
        default: for case let pix as DCMPix in viewer.stack { pix.cosines = [1, 0, 0, 0, 0, -1, 0, 1, 0] }
        }
        window.tick()
        precondition(window.closed, "\(name): another series or plane, or no layer or viewer, leaves the review open")
        // The last one had no corrections to lose.
        precondition(AnatomyReviewWindow.told == [.sourceChanged, .sourceChanged, .viewerClosed, nil][change],
                     "\(name): the review does not say that it ended with corrections, or why")
    }

    do {
        let (viewer, _, window) = try open()
        window.choose(1)
        window.accept()
        window.message.stringValue = "totals"
        let phase = viewer.phase
        AnatomyReviewWindow.told = nil
        viewer.phase += 1
        // An item chosen before the review noticed the change of phase.
        window.choose(0)
        window.tick()
        precondition(!window.closed && AnatomyReviewWindow.told == nil, "\(name): another phase ends the review")
        precondition(!window.table.isEnabled && !window.tools.isEnabled && !window.apply.isEnabled && !window.contrast.isEnabled &&
                     window.message.stringValue.contains("phase \(phase + 1)"), "\(name): the suspended review does not say why")
        window.accept()
        window.make()
        precondition(!window.started && window.history.count == 1, "\(name): the suspended review was changed")
        viewer.phase = phase
        window.tick()
        precondition(!window.closed && window.table.isEnabled && window.tools.isEnabled && window.apply.isEnabled &&
                     window.contrast.isEnabled && window.message.stringValue == "totals", "\(name): the review did not go on")
        precondition(window.table.selectedRow == 1 && window.currentSlice == slice(1) && window.rendered.last == slice(1),
                     "\(name): the item chosen is not the one of the picture that the brush edits")
        precondition(window.model!.pieces[1].accepted && window.history.count == 1)
        window.undo()
        precondition(!window.closed && !window.model!.pieces[1].accepted && window.history.isEmpty, "\(name): the undo was lost")
    }
    print("PASS: \(name)")
}

@main struct Probe {
    @MainActor static func main() throws {
        for named in [true, false] {
            let lesions = try layer(["liver lesion"], width: 52, height: 42, slices: 26, phase: 3, named: named) { x, y, z in
                (3...7).contains(x) && (8...12).contains(y) && (3...5).contains(z) || (20...26).contains(x) && (20...26).contains(y) && (15...19).contains(z) ? 1 : 0
            }
            let segments = try layer(["liver_segment_3"], width: 52, height: 42, slices: 26, phase: 3) { _, _, _ in 1 }
            try review(named ? "liver lesions" : "liver lesions of a layer that names no image", lesions, segments)
        }
        // Three bodies, the middle one flattened behind its front.
        func body(_ x: Int, _ y: Int, _ z: Int) -> Bool {
            let slot = z / 20, height = slot == 1 && (20...28).contains(y) ? 6 : 12
            return (10..<54).contains(x) && (12..<37).contains(y) && (slot * 20 + 4..<slot * 20 + 4 + height).contains(z)
        }
        let bodies = try layer(["Vertebral body"], width: 64, height: 48, slices: 60, phase: 1) { x, y, z in body(x, y, z) ? 1 : 0 }
        let levels = try layer(["T11 vertebra", "T12 vertebra", "L1 vertebra"], width: 64, height: 48, slices: 60, phase: 1) { x, y, z in
            body(x, y, z) ? UInt8(1 + z / 20) : 0
        }
        try review("vertebral bodies", bodies, levels)
    }
}
'''

with tempfile.TemporaryDirectory() as directory:
    folder = Path(directory)
    target = ['-target', 'arm64-apple-macos15.0']
    probe = folder / 'probe.swift'
    probe.write_text(swift.lstrip())
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', *target, str(probe),
                    *module_flags('IsiXSegmentation', folder / 'modules', target),
                    *module_flags('IsiXImaging', folder / 'modules', target), '-o', str(folder / 'probe')], check=True)
    subprocess.run([folder / 'probe'], check=True)
